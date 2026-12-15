;;;============================================================================

;;; File: "unwind-and-marks.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;; 10. Exception-Unwind Metacontinuation & Continuation-Mark Coherency
;;;     (Single-Thread Exactness + Adaptive-P SMP Torture)

;; 10a. Nested prompt exception unwind: outer prompt -> inner catcher -> inner
;;      prompt + marks -> error. Must pop ONLY inner prompt & inner marks,
;;      preserve outer prompt & outer marks, and execute post-catcher code
;;      EXACTLY once (zero stale-frame time-travel).
(let ((t-outer (make-continuation-prompt-tag 'exn-outer))
      (t-inner (make-continuation-prompt-tag 'exn-inner))
      (after-count 0))
  (let ((res
         (call-with-continuation-prompt
          (lambda ()
            (with-continuation-mark 'outer-mark 'alive
              (let ((v (with-exception-catcher
                        (lambda (e) 'caught-inner)
                        (lambda ()
                          (call-with-continuation-prompt
                           (lambda ()
                             (with-continuation-mark 'inner-mark 'leaked
                               (error "inner-prompt-boom")))
                           t-inner)))))
                (set! after-count (fx+ after-count 1))
                (test-equal #f (continuation-prompt-available? t-inner))
                (test-equal #t (continuation-prompt-available? t-outer))
                (test-equal '() (continuation-mark-set->list (current-continuation-marks) 'inner-mark))
                (test-equal '(alive) (continuation-mark-set->list (current-continuation-marks) 'outer-mark))
                (list 'done v))))
          t-outer)))
    (test-equal '(done caught-inner) res)
    (test-equal 1 after-count)
    (test-equal #f (continuation-prompt-available? t-outer))))

;; 10b. Top-level & nested with-continuation-mark exception unwind (outside any
;;      prompt) + O(1) tail-recursive mark preservation.
(with-exception-catcher
 (lambda (e) 'caught-top-mark)
 (lambda ()
   (with-continuation-mark 'top-leaked 123
     (error "top-mark-boom"))))
(test-equal '() (continuation-mark-set->list (current-continuation-marks) 'top-leaked))

(with-continuation-mark 'outer-k 'ok
  (begin
    (with-exception-catcher
     (lambda (e) 'caught-nested-mark)
     (lambda ()
       (with-continuation-mark 'inner-k 'gone
         (error "nested-mark-boom"))))
    (test-equal '() (continuation-mark-set->list (current-continuation-marks) 'inner-k))
    (test-equal '(ok) (continuation-mark-set->list (current-continuation-marks) 'outer-k))))

;; 10c. Composable continuation captured under one prompt/catcher and replayed
;;      inside a DIFFERENT with-exception-catcher where it throws: exception
;;      must be delivered to the replayer's catcher with zero leaked uframe.
(let ((t-cap (make-continuation-prompt-tag 'cap-exn))
      (t-outer (make-continuation-prompt-tag 'outer-replay-exn))
      (saved-k #f)
      (after-count 0))
  (call-with-continuation-prompt
   (lambda ()
     (let ((x (call-with-composable-continuation
               (lambda (k)
                 (set! saved-k k)
                 (abort-current-continuation t-cap (lambda () 'captured)))
               t-cap)))
       (if (eq? x 'boom)
           (error "replayed-boom")
           (fx+ x 1))))
   t-cap)
  (let ((res
         (call-with-continuation-prompt
          (lambda ()
            (let ((v (with-exception-catcher
                      (lambda (e) (error-exception-message e))
                      (lambda () (saved-k 'boom)))))
              (set! after-count (fx+ after-count 1))
              (list v (saved-k 41))))
          t-outer)))
    (test-equal '("replayed-boom" 42) res)
    (test-equal 1 after-count)))

;; 10d. Adaptive-P SMP concurrent exception-unwind + continuable handler torture
(let* ((num-threads (max 2 (min 12 (##current-vm-processor-count))))
       (rounds 80)
       (ok-count (make-atomic-fxbox 0)))
  (let ((threads
         (let loop ((t 0) (acc '()))
           (if (fx= t num-threads)
               acc
               (loop (fx+ t 1)
                     (cons
                      (thread-start!
                       (make-thread
                        (lambda ()
                          (let ((to (make-continuation-prompt-tag 'smp-to))
                                (ti (make-continuation-prompt-tag 'smp-ti)))
                            (let rloop ((r 0) (good #t))
                              (if (fx< r rounds)
                                  (let ((cnt 0))
                                    (let ((res
                                           (call-with-continuation-prompt
                                            (lambda ()
                                              (let ((v (with-exception-catcher
                                                        (lambda (e) r)
                                                        (lambda ()
                                                          (call-with-continuation-prompt
                                                           (lambda ()
                                                             (with-continuation-mark 'k r
                                                               (error "smp-boom")))
                                                           ti)))))
                                                (set! cnt (fx+ cnt 1))
                                                (and (not (continuation-prompt-available? ti))
                                                     (null? (continuation-mark-set->list
                                                             (current-continuation-marks) 'k))
                                                     (fx= v r))))
                                            to)))
                                      ;; Also exercise continuable with-exception-handler
                                      (let ((cres
                                             (with-exception-handler
                                              (lambda (e) (fx+ e 100))
                                              (lambda ()
                                                (call-with-continuation-prompt
                                                 (lambda () (fx+ (raise r) 1))
                                                 ti)))))
                                        (if (and (fx= t 0) (fx= (fxand r 31) 31)) (##gc))
                                        (rloop (fx+ r 1)
                                               (and good res (fx= cnt 1)
                                                    (fx= cres (fx+ r 101)))))))
                                  (if good (atomic-fxbox+/fetch! ok-count 1))))))))
                      acc))))))
    (for-each thread-join! threads)
    (test-equal num-threads (atomic-fxbox-ref ok-count))))

;;;============================================================================
;;; 11. Transactional Post-dynamic-wind Commit, Captured-Continuation Marks
;;;     Inspection & Zero-Leak One-Shot Slot Clearing (Adaptive-P SMP)

;; 11a. Transactional abort across dynamic-wind: after-thunk must see intact
;;      marks & active prompt; if after-thunk raises caught inside the prompt,
;;      the prompt and marks must remain 100% intact.
(let ((t-a (make-continuation-prompt-tag 'dw-abort-a))
      (t-b (make-continuation-prompt-tag 'dw-abort-b))
      (seen-marks #f)
      (seen-prompt #f))
  (let ((res
         (call-with-continuation-prompt
          (lambda ()
            (with-continuation-mark 'dw-k 'inside-mark
              (dynamic-wind
                (lambda () #!void)
                (lambda () (abort-current-continuation t-a 'aborted-ok))
                (lambda ()
                  (set! seen-marks
                        (continuation-mark-set->list (current-continuation-marks) 'dw-k))
                  (set! seen-prompt (continuation-prompt-available? t-a))))))
          t-a
          (lambda (v) v))))
    (test-equal 'aborted-ok res)
    (test-equal '(inside-mark) seen-marks)
    (test-equal #t seen-prompt)
    (test-equal #f (continuation-prompt-available? t-a)))
  (let ((res2
         (call-with-continuation-prompt
          (lambda ()
            (with-continuation-mark 'dw-k2 'survives
              (with-exception-catcher
               (lambda (e)
                 (list 'caught
                       (continuation-prompt-available? t-b)
                       (continuation-mark-set->list (current-continuation-marks) 'dw-k2)))
               (lambda ()
                 (dynamic-wind
                   (lambda () #!void)
                   (lambda () (abort-current-continuation t-b 'never))
                   (lambda () (error "after-abort-boom")))))))
          t-b
          (lambda (v) (list 'wrong-handler v)))))
    (test-equal '(caught #t (survives)) res2)
    (test-equal #f (continuation-prompt-available? t-b))))

;; 11b. Exact (continuation-marks cont) inspection for composable, noncomp,
;;      call/1cc, and one-shot composable continuations + consumed slot clear
;;      vs promoted multi-shot mark preservation.
(let ((t-m (make-continuation-prompt-tag 'marks-inspect))
      (ck #f) (nk #f) (ok1 #f) (ok-promo #f) (raw-1cc #f))
  (call-with-continuation-prompt
   (lambda ()
     (with-continuation-mark 'mk 'comp-val
       (call-with-composable-continuation (lambda (k) (set! ck k) 'ok) t-m)))
   t-m)
  (call-with-continuation-prompt
   (lambda ()
     (with-continuation-mark 'mk 'noncomp-val
       (call-with-non-composable-continuation (lambda (k) (set! nk k) 'ok) t-m)))
   t-m)
  (call-with-continuation-prompt
   (lambda ()
     (with-continuation-mark 'mk 'oneshot-val
       (call-with-one-shot-composable-continuation (lambda (k) (set! ok1 k) 'ok) t-m)))
   t-m)
  (call-with-continuation-prompt
   (lambda ()
     (with-continuation-mark 'mk 'promo-val
       (call-with-one-shot-composable-continuation (lambda (k) (set! ok-promo k) 'ok) t-m)))
   t-m)
  (with-continuation-mark 'mk 'raw-val
    (call/1cc (lambda (k) (set! raw-1cc k) 'ok) (make-continuation-prompt-tag 'absent)))
  (with-continuation-mark 'mk 'caller-decoy
    (begin
      (test-equal '(comp-val) (continuation-mark-set->list (continuation-marks ck) 'mk))
      (test-equal '(noncomp-val) (continuation-mark-set->list (continuation-marks nk) 'mk))
      (test-equal '(oneshot-val) (continuation-mark-set->list (continuation-marks ok1) 'mk))
      (test-equal '(raw-val) (continuation-mark-set->list (continuation-marks raw-1cc) 'mk))
      ;; Consume ok1 -> slots immediately cleared (zero GC retention leak)
      (ok1 'done)
      (test-equal #t (one-shot-continuation-consumed? ok1))
      (test-equal '() (continuation-mark-set->list (continuation-marks ok1) 'mk))
      ;; Promote ok-promo -> marks preserved across multiple invocations
      (promote-one-shot-continuation! ok-promo)
      (ok-promo 'shot1)
      (ok-promo 'shot2)
      (test-equal '(promo-val) (continuation-mark-set->list (continuation-marks ok-promo) 'mk)))))

;; 11c. Transactional non-composable continuation invocation across dynamic-wind
;;      whose after-thunk raises an exception: prompt and marks stay intact.
(let ((t-nc (make-continuation-prompt-tag 'dw-noncomp))
      (saved-nk #f))
  (let ((res
         (call-with-continuation-prompt
          (lambda ()
            (with-continuation-mark 'nc-k 'alive
              (let ((first? (call-with-non-composable-continuation
                             (lambda (k) (set! saved-nk k) #t)
                             t-nc)))
                (if first?
                    (with-exception-catcher
                     (lambda (e)
                       (list 'caught-nc
                             (continuation-prompt-available? t-nc)
                             (continuation-mark-set->list (current-continuation-marks) 'nc-k)))
                     (lambda ()
                       (dynamic-wind
                         (lambda () #!void)
                         (lambda () (saved-nk #f))
                         (lambda () (error "noncomp-after-boom")))))
                    'jumped))))
          t-nc)))
    (test-equal '(caught-nc #t (alive)) res)
    (test-equal #f (continuation-prompt-available? t-nc))))

;; 11d. Adaptive-P SMP concurrent torture: transactional dynamic-wind aborts
;;      (normal & throwing) + concurrent one-shot clear vs multishot mark reads.
(let* ((num-threads (max 2 (min 12 (##current-vm-processor-count))))
       (rounds 50)
       (ok-count (make-atomic-fxbox 0)))
  (let ((threads
         (let loop ((t 0) (acc '()))
           (if (fx= t num-threads)
               acc
               (loop (fx+ t 1)
                     (cons
                      (thread-start!
                       (make-thread
                        (lambda ()
                          (let ((tg (make-continuation-prompt-tag 'smp-dw)))
                            (let rloop ((r 0) (good #t))
                              (if (fx< r rounds)
                                  (let ((obs-ok #f))
                                    (let ((v1
                                           (call-with-continuation-prompt
                                            (lambda ()
                                              (with-continuation-mark 'sk r
                                                (dynamic-wind
                                                  (lambda () #!void)
                                                  (lambda () (abort-current-continuation tg r))
                                                  (lambda ()
                                                    (set! obs-ok
                                                          (and (continuation-prompt-available? tg)
                                                               (equal? (continuation-mark-set->list
                                                                        (current-continuation-marks) 'sk)
                                                                       (list r))))))))
                                            tg
                                            (lambda (x) x)))
                                          (v2
                                           (call-with-continuation-prompt
                                            (lambda ()
                                              (with-exception-catcher
                                               (lambda (e) (continuation-prompt-available? tg))
                                               (lambda ()
                                                 (dynamic-wind
                                                   (lambda () #!void)
                                                   (lambda () (abort-current-continuation tg 'no))
                                                   (lambda () (error "smp-dw-boom"))))))
                                            tg
                                            (lambda (x) #f))))
                                      ;; One-shot composable with marks + fast reclaim
                                      (let ((k1 #f))
                                        (let ((v3
                                               (call-with-continuation-prompt
                                                (lambda ()
                                                  (fx+ 10
                                                       (call-with-one-shot-composable-continuation
                                                        (lambda (k)
                                                          (set! k1 k)
                                                          (abort-current-continuation tg (lambda () (k r))))
                                                        tg)))
                                                tg)))
                                          (if (and (fx= t 0) (fx= (fxand r 15) 15)) (##gc))
                                          (rloop (fx+ r 1)
                                                 (and good obs-ok (fx= v1 r) v2
                                                      (fx= v3 (fx+ r 10))
                                                      (one-shot-continuation-consumed? k1)
                                                      (not (continuation-prompt-available? tg))))))))
                                  (if good (atomic-fxbox+/fetch! ok-count 1))))))))
                      acc))))))
    (for-each thread-join! threads)
    (test-equal num-threads (atomic-fxbox-ref ok-count))))

;;;============================================================================
;;; Raw call/1cc Transactional Control-State Restore & Public API Guards

;; Raw call/1cc escaping an inner prompt, continuation mark, and barrier must
;; restore outer control state cleanly with zero zombie prompts or marks.
(let ((t-inner (make-continuation-prompt-tag 'raw-inner))
      (t-outer (make-continuation-prompt-tag 'raw-outer))
      (t-absent (make-continuation-prompt-tag 'raw-absent)))
  ;; Top-level raw call/1cc escaping inner prompt + mark + barrier
  (let ((res
         (with-continuation-mark 'scope 'top
           (call/1cc
            (lambda (k)
              (call-with-continuation-prompt
               (lambda ()
                 (with-continuation-mark 'scope 'inner
                   (call-with-continuation-barrier
                    (lambda () (k 'escaped-top)))))
               t-inner
               (lambda (v) (list 'wrong-prompt v))))))))
    (test-equal 'escaped-top res)
    (test-equal #f (continuation-prompt-available? t-inner))
    (test-equal '() (continuation-mark-set->list (current-continuation-marks) 'scope)))

  ;; Raw call/1cc captured inside an outer prompt (with absent tag) escaping an
  ;; inner prompt must discard the inner prompt while preserving the outer one.
  (let ((outer-res
         (call-with-continuation-prompt
          (lambda ()
            (with-continuation-mark 'layer 'outer
              (let ((v (call/1cc
                        (lambda (k)
                          (call-with-continuation-prompt
                           (lambda ()
                             (with-continuation-mark 'layer 'inner
                               (k 'escaped-to-outer)))
                           t-inner))
                        t-absent)))
                (list v
                      (continuation-prompt-available? t-outer)
                      (continuation-prompt-available? t-inner)
                      (continuation-mark-set->list (current-continuation-marks t-outer) 'layer)))))
          t-outer)))
    (test-equal '(escaped-to-outer #t #f (outer)) outer-res)
    (test-equal #f (continuation-prompt-available? t-outer))
    (test-equal #f (continuation-prompt-available? t-inner))))

;; Raw call/1cc escaping across dynamic-wind: after-thunk must observe intact
;; inner prompt and marks; throwing inside after-thunk caught within the inner
;; prompt must keep inner control state completely intact.
(let ((t-dw1 (make-continuation-prompt-tag 'raw-dw-ok))
      (t-dw2 (make-continuation-prompt-tag 'raw-dw-throw))
      (t-abs (make-continuation-prompt-tag 'raw-dw-absent))
      (seen-prompt #f)
      (seen-marks #f))
  (let ((res
         (with-continuation-mark 'dw-raw 'outer
           (call/1cc
            (lambda (k)
              (call-with-continuation-prompt
               (lambda ()
                 (with-continuation-mark 'dw-raw 'inner
                   (dynamic-wind
                     (lambda () #!void)
                     (lambda () (k 'jumped-clean))
                     (lambda ()
                       (set! seen-prompt (continuation-prompt-available? t-dw1))
                       (set! seen-marks
                             (continuation-mark-set->list
                              (current-continuation-marks t-dw1) 'dw-raw))))))
               t-dw1))
            t-abs))))
    (test-equal 'jumped-clean res)
    (test-equal #t seen-prompt)
    (test-equal '(inner) seen-marks)
    (test-equal #f (continuation-prompt-available? t-dw1))
    (test-equal '() (continuation-mark-set->list (current-continuation-marks) 'dw-raw)))

  ;; After-thunk raises inside inner prompt: raw jump is aborted cleanly and
  ;; inner prompt/marks remain intact.
  (let ((res2
         (call/1cc
          (lambda (k)
            (call-with-continuation-prompt
             (lambda ()
               (with-continuation-mark 'dw-raw2 'survives
                 (with-exception-catcher
                  (lambda (e)
                    (list 'caught-after
                          (continuation-prompt-available? t-dw2)
                          (continuation-mark-set->list
                           (current-continuation-marks t-dw2) 'dw-raw2)))
                  (lambda ()
                    (dynamic-wind
                      (lambda () #!void)
                      (lambda () (k 'never-reaches))
                      (lambda () (error "raw-after-boom")))))))
             t-dw2))
          t-abs)))
    (test-equal '(caught-after #t (survives)) res2)
    (test-equal #f (continuation-prompt-available? t-dw2))))

;; Promoted multi-shot raw call/1cc restores captured outer prompt and marks
;; cleanly across repeated replays.
(let ((t-outer (make-continuation-prompt-tag 'raw-promo-outer))
      (t-inner (make-continuation-prompt-tag 'raw-promo-inner))
      (t-abs (make-continuation-prompt-tag 'raw-promo-absent))
      (saved-k #f)
      (replays 0)
      (log '()))
  (call-with-continuation-prompt
   (lambda ()
     (with-continuation-mark 'pm 'outer-mark
       (let ((v (call/1cc
                 (lambda (k)
                   (promote-one-shot-continuation! k)
                   (set! saved-k k)
                   0)
                 t-abs)))
         (set! log
               (cons (list v
                           (continuation-prompt-available? t-outer)
                           (continuation-prompt-available? t-inner)
                           (continuation-mark-set->list
                            (current-continuation-marks t-outer) 'pm))
                     log))
         (if (fx< replays 2)
             (begin
               (set! replays (fx+ replays 1))
               (call-with-continuation-prompt
                (lambda ()
                  (with-continuation-mark 'pm 'inner-zombie
                    (saved-k replays)))
                t-inner))))))
   t-outer)
  (test-equal '((2 #t #f (outer-mark))
                (1 #t #f (outer-mark))
                (0 #t #f (outer-mark)))
              log)
  (test-equal #f (continuation-prompt-available? t-outer))
  (test-equal #f (continuation-prompt-available? t-inner)))

;; Public API argument validation under (declare (not safe)): invalid arguments
;; raise clean Scheme errors without crashing.
(let ((check-err
       (lambda (thunk)
         (with-exception-catcher (lambda (e) #t) (lambda () (thunk) #f)))))
  (test-equal #t (check-err (lambda () (call-with-continuation-prompt 123))))
  (test-equal #t (check-err (lambda () (call-with-continuation-prompt (lambda () 1) 'bad-tag))))
  (test-equal #t (check-err (lambda () (call-with-continuation-prompt (lambda () 1) t1 456))))
  (test-equal #t (check-err (lambda () (continuation-prompt-available? 'bad-tag))))
  (test-equal #t (check-err (lambda () (abort-current-continuation 'bad-tag))))
  (test-equal #t (check-err (lambda () (call-with-continuation-barrier 123))))
  (test-equal #t (check-err (lambda () (call-with-composable-continuation 123))))
  (test-equal #t (check-err (lambda () (call-with-composable-continuation (lambda (k) k) 'bad-tag))))
  (test-equal #t (check-err (lambda () (call-with-non-composable-continuation 123))))
  (test-equal #t (check-err (lambda () (call-with-non-composable-continuation (lambda (k) k) 'bad-tag))))
  (test-equal #t (check-err (lambda () (call/1cc 123))))
  (test-equal #t (check-err (lambda () (call/1cc (lambda (k) k) 'bad-tag))))
  (test-equal #t (check-err (lambda () (call-with-one-shot-composable-continuation 123))))
  (test-equal #t (check-err (lambda () (call-with-one-shot-composable-continuation (lambda (k) k) 'bad-tag))))
  (test-equal #t (check-err (lambda () (current-continuation-marks 'bad-tag))))
  (test-equal #t (check-err (lambda () (continuation-marks #f 'bad-tag))))
  (test-equal #t (check-err (lambda () (continuation-mark-set->list #f 'k 'bad-tag))))
  (test-equal #t (check-err (lambda () (continuation-mark-set->list* #f 123))))
  (test-equal #t (check-err (lambda () (continuation-mark-set->list* #f '(k) #f 'bad-tag))))
  (test-equal #t (check-err (lambda () (continuation-mark-set-first #f 'k #f 'bad-tag))))
  (test-equal #t (check-err (lambda () (call-with-immediate-continuation-mark 'k 123))))
  ;; Default prompt handler rejects non-procedure abort value cleanly
  (test-equal #t
    (check-err
     (lambda ()
       (call-with-continuation-prompt
        (lambda () (abort-current-continuation t1 999))
        t1)))))

;; Adaptive-P SMP torture: concurrent raw call/1cc escapes across prompts,
;; marks, and dynamic-wind (both clean completion and throwing after-thunks)
;; interleaved with GC.
(let* ((num-threads (max 2 (min 12 (##current-vm-processor-count))))
       (rounds 40)
       (ok-count (make-atomic-fxbox 0)))
  (let ((threads
         (let loop ((t 0) (acc '()))
           (if (fx= t num-threads)
               acc
               (loop (fx+ t 1)
                     (cons
                      (thread-start!
                       (make-thread
                        (lambda ()
                          (let ((tg-in (make-continuation-prompt-tag 'smp-raw-in))
                                (tg-abs (make-continuation-prompt-tag 'smp-raw-abs)))
                            (let rloop ((r 0) (good #t))
                              (if (fx< r rounds)
                                  (let ((after-ok #f))
                                    (let ((v1
                                           (call/1cc
                                            (lambda (k)
                                              (call-with-continuation-prompt
                                               (lambda ()
                                                 (with-continuation-mark 'raw-k r
                                                   (dynamic-wind
                                                     (lambda () #!void)
                                                     (lambda () (k r))
                                                     (lambda ()
                                                       (set! after-ok
                                                             (and (continuation-prompt-available? tg-in)
                                                                  (equal? (continuation-mark-set->list
                                                                           (current-continuation-marks tg-in) 'raw-k)
                                                                          (list r))))))))
                                               tg-in))
                                            tg-abs))
                                          (v2
                                           (call/1cc
                                            (lambda (k)
                                              (call-with-continuation-prompt
                                               (lambda ()
                                                 (with-continuation-mark 'raw-k2 r
                                                   (with-exception-catcher
                                                    (lambda (e)
                                                      (and (continuation-prompt-available? tg-in)
                                                           (equal? (continuation-mark-set->list
                                                                    (current-continuation-marks tg-in) 'raw-k2)
                                                                   (list r))))
                                                    (lambda ()
                                                      (dynamic-wind
                                                        (lambda () #!void)
                                                        (lambda () (k #f))
                                                        (lambda () (error "smp-raw-after")))))))
                                               tg-in))
                                            tg-abs)))
                                      (if (and (fx= t 0) (fx= (fxand r 15) 15)) (##gc))
                                      (rloop (fx+ r 1)
                                             (and good after-ok (fx= v1 r) v2
                                                  (not (continuation-prompt-available? tg-in))
                                                  (null? (continuation-mark-set->list
                                                          (current-continuation-marks) 'raw-k))
                                                  (null? (continuation-mark-set->list
                                                          (current-continuation-marks) 'raw-k2))))))
                                  (if good (atomic-fxbox+/fetch! ok-count 1))))))))
                      acc))))))
    (for-each thread-join! threads)
    (test-equal num-threads (atomic-fxbox-ref ok-count))))

;; `with-continuation-marks`, nested prompt mark-set slicing, and
;; `continuation-mark-set->iterator`.
(let ((ta (make-continuation-prompt-tag 'ms-a))
      (tb (make-continuation-prompt-tag 'ms-b))
      (tc (make-continuation-prompt-tag 'ms-c))
      (k1 (make-continuation-mark-key 'k1))
      (k2 (make-continuation-mark-key 'k2)))
  (test-equal '(#(v1-new v2))
    (with-continuation-marks ((k1 'v1) (k2 'v2))
      (with-continuation-mark k1 'v1-new
        (continuation-mark-set->list* #f (list k1 k2)))))
  (test-equal 'v1
    (with-continuation-marks ((k1 'v1) (k2 'v2))
      (call-with-immediate-continuation-mark k1 values)))
  (test-equal 'v2
    (with-continuation-marks ((k1 'v1) (k2 'v2))
      (call-with-immediate-continuation-mark k2 values)))
  (test-equal '(none none)
    (with-continuation-marks ((k1 'v1) (k2 'v2))
      (list (call-with-immediate-continuation-mark k1 values 'none)
            (call-with-immediate-continuation-mark k2 values 'none))))
  (test-equal '(a b)
    (call-with-values
     (lambda () (with-continuation-marks () (values 'a 'b)))
     list))
  (call-with-continuation-prompt
   (lambda ()
     (with-continuation-marks ((k1 'outer1) (k2 'outer2))
       (call-with-continuation-prompt
        (lambda ()
          (with-continuation-mark k1 'inner1
            (let ((ms (current-continuation-marks ta)))
              (test-equal '(inner1 outer1) (continuation-mark-set->list ms k1 ta))
              (test-equal '(inner1)        (continuation-mark-set->list ms k1 tb))
              (test-equal '(inner1 outer1) (continuation-mark-set->list ms k1 tc))
              (test-equal '(#(inner1 none) #(outer1 outer2))
                (continuation-mark-set->list* ms (list k1 k2) 'none ta))
              (test-equal '(#(inner1 none))
                (continuation-mark-set->list* ms (list k1 k2) 'none tb))
              (test-equal 'inner1 (continuation-mark-set-first ms k1 'none tb))
              (test-equal 'none   (continuation-mark-set-first ms k2 'none tb))
              (test-equal 'outer2 (continuation-mark-set-first ms k2 'none ta))
              (let ((it (continuation-mark-set->iterator ms (list k1 k2) 'none ta)))
                (call-with-values it
                  (lambda (v1 it2)
                    (test-equal '#(inner1 none) v1)
                    (call-with-values it2
                      (lambda (v2 it3)
                        (test-equal '#(outer1 outer2) v2)
                        (call-with-values it3
                          (lambda (v3 err-th)
                            (test-equal #f v3)
                            (test-equal #t
                              (with-exception-catcher
                               (lambda (e) (error-exception? e))
                               (lambda () (err-th) #f)))))))))
                (call-with-values it
                  (lambda (v1 _) (test-equal '#(inner1 none) v1)))))))
        tb)))
   ta)
  (let ((captured #f))
    (call-with-continuation-prompt
     (lambda ()
       (with-continuation-mark k1 'outer
         (call-with-continuation-prompt
          (lambda ()
            (with-continuation-mark k1 'inner
              (call-with-composable-continuation (lambda (k) (set! captured k)) ta)))
          tb)))
     ta)
    (let ((ms (continuation-marks captured ta)))
      (test-equal '(inner outer) (continuation-mark-set->list ms k1 ta))
      (test-equal '(inner)       (continuation-mark-set->list ms k1 tb)))))

;; Top-level direct scoped marks & barriers: transactional dynamic-wind unwind,
;; continuable exception restoration, multiple values, tail replacement, and
;; zero-allocation `continuation-mark-set-first` with `#f` + prompt tag stop.
(let ((k1 (make-continuation-mark-key 'top-k1))
      (k2 (make-continuation-mark-key 'top-k2))
      (t1 (make-continuation-prompt-tag 'top-t1))
      (log '()))
  ;; 1. Top-level with-continuation-mark + inner dynamic-wind + escaping exception:
  ;;    mark stays visible inside after-thunk, popped before outer catcher runs.
  (test-equal 'caught
    (with-exception-catcher
     (lambda (e)
       (set! log (cons (list 'catcher e (continuation-mark-set-first #f k1 'none)) log))
       'caught)
     (lambda ()
       (with-continuation-mark k1 'live
         (dynamic-wind
           (lambda () (set! log (cons 'before log)))
           (lambda () (raise 'boom))
           (lambda ()
             (set! log (cons (list 'after (continuation-mark-set-first #f k1 'none)) log))))))))
  (test-equal '((catcher boom none) (after live) before) log)
  (test-equal 'none (continuation-mark-set-first #f k1 'none))

  ;; 2. Top-level with-continuation-mark + continuable with-exception-handler:
  ;;    handler sees clean outer marks; returning restores live mark intact.
  (let ((seen-in-eh #f))
    (test-equal '(resumed . live)
      (with-exception-handler
       (lambda (e)
         (set! seen-in-eh (continuation-mark-set-first #f k1 'outer-none))
         'resumed)
       (lambda ()
         (with-continuation-mark k1 'live
           (let ((v (raise 'ping)))
             (cons v (continuation-mark-set-first #f k1 'missing)))))))
    (test-equal 'outer-none seen-in-eh)
    (test-equal 'none (continuation-mark-set-first #f k1 'none)))

  ;; 3. Top-level with-continuation-mark multiple values & 10,000-deep tail replacement
  (call-with-values
    (lambda () (with-continuation-mark k1 'mv (values 10 20 30)))
    (lambda (a b c) (test-equal '(10 20 30) (list a b c))))
  (test-equal 9999
    (with-continuation-mark k1 0
      (let lp ((i 0))
        (if (< i 10000)
            (with-continuation-mark k1 i (lp (+ i 1)))
            (continuation-mark-set-first #f k1 -1)))))
  (test-equal 'none (continuation-mark-set-first #f k1 'none))

  ;; 4. Top-level call-with-continuation-barrier: escaping exception unwinds inner
  ;;    dynamic-wind before popping barrier, continuable exception preserves barrier,
  ;;    and multiple values pass through intact.
  (let ((blog '()))
    (test-equal 'bcaught
      (with-exception-catcher
       (lambda (e) 'bcaught)
       (lambda ()
         (call-with-continuation-barrier
          (lambda ()
            (dynamic-wind
              (lambda () (set! blog (cons 'b-before blog)))
              (lambda () (raise 'b-boom))
              (lambda () (set! blog (cons 'b-after blog)))))))))
    (test-equal '(b-after b-before) blog))
  (call-with-values
    (lambda () (call-with-continuation-barrier (lambda () (values 1 2))))
    (lambda (a b) (test-equal '(1 2) (list a b))))
  (let ((captured #f))
    (test-equal 'cont-ok
      (with-exception-handler
       (lambda (e) 'cont-ok)
       (lambda ()
         (call-with-continuation-barrier
          (lambda ()
            (let ((r (raise 'c-ping)))
              ;; Barrier must still be live on st.barriers after continuable return
              (call/1cc (lambda (k) (set! captured k) r))))))))
    (test-equal #t
      (with-exception-catcher
       (lambda (e) #t)
       (lambda () (captured 'reenter) #f))))

  ;; 5. Zero-allocation (continuation-mark-set-first #f key default tag) stops at tag prompt
  (with-continuation-mark k1 'outer-v
    (with-continuation-mark k2 'outer-k2
      (call-with-continuation-prompt
       (lambda ()
         (test-equal 'none (continuation-mark-set-first #f k1 'none t1))
         (test-equal 'none (continuation-mark-set-first #f k2 'none t1))
         (with-continuation-mark k1 'inner-v
           (begin
             (test-equal 'inner-v (continuation-mark-set-first #f k1 'none t1))
             (test-equal 'none    (continuation-mark-set-first #f k2 'none t1)))))
       t1))))

;;;----------------------------------------------------------------------------
;;; Direct prompt multi-value returns, direct return-to-one-shot, and
;;; single-pass 0/1-arg call-in-one-shot-continuation

;; 1. Direct prompt return preserves 0/1/2/5 multiple values (top-level & nested).
(let ((t1 (make-continuation-prompt-tag 'mv-outer))
      (t2 (make-continuation-prompt-tag 'mv-inner)))
  (test-equal '()
    (call-with-values
      (lambda () (call-with-continuation-prompt (lambda () (values)) t1))
      list))
  (test-equal '(42)
    (call-with-values
      (lambda () (call-with-continuation-prompt (lambda () 42) t1))
      list))
  (test-equal '(1 2)
    (call-with-values
      (lambda () (call-with-continuation-prompt (lambda () (values 1 2)) t1))
      list))
  (test-equal '(1 2 3 4 5)
    (call-with-values
      (lambda ()
        (call-with-continuation-prompt
         (lambda ()
           (call-with-continuation-prompt
            (lambda () (values 1 2 3 4 5))
            t2))
         t1))
      list)))

;; 2. Direct return-to-one-shot & return-to: 0/1/2/3 values + composable rejection
;;    never burns a live composable one-shot continuation.
(let ((t (make-continuation-prompt-tag 'ret-1shot)))
  (test-equal '()
    (call-with-values
      (lambda ()
        (call-with-continuation-prompt
         (lambda () (call/1cc (lambda (k) (return-to-one-shot k)) t))
         t))
      list))
  (test-equal '(99)
    (call-with-values
      (lambda ()
        (call-with-continuation-prompt
         (lambda () (call/1cc (lambda (k) (return-to-one-shot k 99)) t))
         t))
      list))
  (test-equal '(7 8 9)
    (call-with-values
      (lambda ()
        (call-with-continuation-prompt
         (lambda () (call/1cc (lambda (k) (return-to-one-shot k 7 8 9)) t))
         t))
      list))
  (test-equal '(10 20)
    (call-with-values
      (lambda ()
        (call-with-continuation-prompt
         (lambda () (call/1cc (lambda (k) (return-to k 10 20)) t))
         t))
      list))
  ;; Rejecting composable one-shot in return-to-one-shot must keep it live.
  (test-equal 20
    (call-with-continuation-prompt
     (lambda ()
       (+ 5
          (call-with-one-shot-composable-continuation
           (lambda (k)
             (test-equal #t
               (with-exception-catcher
                (lambda (_) #t)
                (lambda () (return-to-one-shot k 1) #f)))
             (test-equal 'live (one-shot-continuation-state k))
             (k 10))
           t)))
     t)))

;; 3. Single-pass 0/1-arg call-in-one-shot-continuation & call-in-one-shot:
;;    normal, dynamic-wind winding, barrier pre-CAS preservation, & promoted multi-shot.
(let ((t (make-continuation-prompt-tag 'call-in-1shot))
      (log '()))
  (test-equal 14
    (call-with-continuation-prompt
     (lambda ()
       (+ 1
          (call-with-one-shot-composable-continuation
           (lambda (k) (call-in-one-shot-continuation k (lambda (x) (+ x 2)) 10))
           t)))
     t))
  (test-equal 21
    (call-with-continuation-prompt
     (lambda ()
       (call/1cc
        (lambda (k) (call-in-one-shot k (lambda (x) (+ x 1)) 20))
        t))
     t))
  ;; Winding across dynamic-wind inside 1-arg call-in-one-shot
  (test-equal 55
    (call-with-continuation-prompt
     (lambda ()
       (call/1cc
        (lambda (k)
          (dynamic-wind
            (lambda () (set! log (cons 'in log)))
            (lambda () (call-in-one-shot k (lambda (x) (+ x 5)) 50))
            (lambda () (set! log (cons 'out log)))))
        t))
     t))
  (test-equal '(in out) (reverse log))
  ;; Promoted multi-shot call-in-one-shot-continuation invoked twice
  (test-equal 33
    (call-with-continuation-prompt
     (lambda ()
       (+ 1
          (call-with-one-shot-composable-continuation
           (lambda (k)
             (promote-one-shot-continuation! k)
             (+ (call-in-one-shot-continuation k (lambda (x) (+ x 10)) 0)
                (call-in-one-shot-continuation k (lambda (x) (+ x 20)) 0)))
           t)))
     t)))

;;;----------------------------------------------------------------------------
;;; Same-trampoline & cross-trampoline non-composable prompt rebinding coherency

;; 1. Same-trampoline non-composable call/1cc followed by exception escape:
;;    must unwind the active prompt and reach the enclosing catcher cleanly.
(let ((t (make-continuation-prompt-tag 'rebind-same)))
  (test-equal '(caught boom #f)
    (with-exception-catcher
     (lambda (e)
       (list 'caught e (continuation-prompt-available? t)))
     (lambda ()
       (call-with-continuation-prompt
        (lambda ()
          (let ((v (call/1cc (lambda (k) (k 'go)) t)))
            (if (eq? v 'go) (raise 'boom) v)))
        t)))))

;; 2. Cross-trampoline non-composable call/1cc: capture under catcher A,
;;    invoke under catcher B with the same prompt tag, then raise — must unwind
;;    prompt B and reach catcher B (NOT catcher A).
(let ((t (make-continuation-prompt-tag 'rebind-cross))
      (saved-k #f))
  (with-exception-catcher
   (lambda (e) (list 'catcher-A e))
   (lambda ()
     (call-with-continuation-prompt
      (lambda ()
        (let ((v (call/1cc (lambda (k) (set! saved-k k) 'captured) t)))
          (if (eq? v 'raise-now) (raise 'cross-boom) v)))
      t)))
  (test-equal '(catcher-B cross-boom #f)
    (with-exception-catcher
     (lambda (e) (list 'catcher-B e (continuation-prompt-available? t)))
     (lambda ()
       (call-with-continuation-prompt
        (lambda () (saved-k 'raise-now))
        t)))))

;; 3. Nested prompt same-trampoline and cross-trampoline exception unwind.
(let ((t-out (make-continuation-prompt-tag 'rebind-nest-out))
      (t-in  (make-continuation-prompt-tag 'rebind-nest-in))
      (saved-k #f))
  (test-equal '(nested-same #f #f)
    (with-exception-catcher
     (lambda (e)
       (list e
             (continuation-prompt-available? t-out)
             (continuation-prompt-available? t-in)))
     (lambda ()
       (call-with-continuation-prompt
        (lambda ()
          (call-with-continuation-prompt
           (lambda ()
             (let ((v (call/1cc (lambda (k) (k 'go)) t-in)))
               (if (eq? v 'go) (raise 'nested-same) v)))
           t-in))
        t-out))))
  (with-exception-catcher
   (lambda (_) 'wrong-A)
   (lambda ()
     (call-with-continuation-prompt
      (lambda ()
        (call-with-continuation-prompt
         (lambda ()
           (let ((v (call/1cc (lambda (k) (set! saved-k k) 'cap) t-in)))
             (if (eq? v 'boom) (raise 'nested-cross) v)))
         t-in))
      t-out)))
  (test-equal '(catcher-B nested-cross #f #f)
    (with-exception-catcher
     (lambda (e)
       (list 'catcher-B e
             (continuation-prompt-available? t-out)
             (continuation-prompt-available? t-in)))
     (lambda ()
       (call-with-continuation-prompt
        (lambda ()
          (call-with-continuation-prompt
           (lambda () (saved-k 'boom))
           t-in))
        t-out)))))

;;;============================================================================
