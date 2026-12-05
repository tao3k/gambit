;;;============================================================================

;;; File: "unwind.scm"

;;; (srfi 226) -- Exception Unwind, Transactional dynamic-wind & Raw call/1cc Restore

;;;============================================================================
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

;;; Winding Before-Thunk Exception Routing & Zero-Leak Guard Gating

(let ()
  ;; 1. Non-composable continuation invoked under a new prompt & catcher:
  ;;    a raising target dynamic-wind before-thunk MUST route to the resumer's
  ;;    catcher, never time-traveling back to the original capture-site catcher.
  (let ((pt (make-continuation-prompt-tag 'wg-nc))
        (saved-k #f)
        (first? #t)
        (orig-hits 0))
    (with-exception-catcher
     (lambda (e) (set! orig-hits (fx+ orig-hits 1)) (list 'orig e))
     (lambda ()
       (call-with-continuation-prompt
        (lambda ()
          (dynamic-wind
            (lambda () (if (not first?) (raise 'before-boom-nc)))
            (lambda ()
              (call-with-non-composable-continuation
               (lambda (k) (set! saved-k k) 'cap)
               pt))
            (lambda () #!void)))
        pt)))
    (set! first? #f)
    (test-equal '(resumer before-boom-nc)
      (with-exception-catcher
       (lambda (e) (list 'resumer e))
       (lambda ()
         (call-with-continuation-prompt
          (lambda () (saved-k 'go))
          pt))))
    (test-equal 0 orig-hits))

  ;; 2. Same routing guarantee for delimited call/1cc!
  (let ((pt (make-continuation-prompt-tag 'wg-1cc))
        (saved-k #f)
        (first? #t)
        (orig-hits 0))
    (with-exception-catcher
     (lambda (e) (set! orig-hits (fx+ orig-hits 1)) (list 'orig e))
     (lambda ()
       (call-with-continuation-prompt
        (lambda ()
          (dynamic-wind
            (lambda () (if (not first?) (raise 'before-boom-1cc)))
            (lambda ()
              (call/1cc (lambda (k) (set! saved-k k) 'cap) pt))
            (lambda () #!void)))
        pt)))
    (set! first? #f)
    (test-equal '(resumer before-boom-1cc)
      (with-exception-catcher
       (lambda (e) (list 'resumer e))
       (lambda ()
         (call-with-continuation-prompt
          (lambda () (saved-k 'go))
          pt))))
    (test-equal 0 orig-hits))

  ;; 3. Caller dynamic-wind after-thunk raising during composable replay whose
  ;;    target has zero before-thunks MUST leak 0 frames onto st.mc.
  (let ((pt (make-continuation-prompt-tag 'wg-leak))
        (saved-k #f))
    (call-with-continuation-prompt
     (lambda ()
       (call-with-composable-continuation
        (lambda (k) (set! saved-k k) 'cap)
        pt))
     pt)
    (let ((mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
      (test-equal 'caller-after-boom
        (with-exception-catcher
         (lambda (e) e)
         (lambda ()
           (dynamic-wind
             (lambda () #!void)
             (lambda () (saved-k 'go))
             (lambda () (raise 'caller-after-boom))))))
      (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current))))))

  ;; 4. Two-phase split winding: caller bare dynamic-wind after-thunk raises
  ;;    while target ALSO has a pending before-thunk -> MUST leak 0 frames onto
  ;;    st.mc (guard frame is installed only after caller unwind completes).
  (let ((pt (make-continuation-prompt-tag 'wg-2phase))
        (saved-k #f))
    (call-with-continuation-prompt
     (lambda ()
       (dynamic-wind
         (lambda () #!void)
         (lambda ()
           (call-with-composable-continuation
            (lambda (k) (set! saved-k k) 'cap)
            pt))
         (lambda () #!void)))
     pt)
    (let ((mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
      (test-equal 'two-sided-after-boom
        (with-exception-catcher
         (lambda (e) e)
         (lambda ()
           (dynamic-wind
             (lambda () #!void)
             (lambda () (saved-k 'go))
             (lambda () (raise 'two-sided-after-boom))))))
      (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current))))))

  ;; 5. Deep sibling dynamic-wind tree: exact LCA unwind/wind ordering and
  ;;    resumer exception routing on nested target before-thunk raise.
  (let ((pt (make-continuation-prompt-tag 'wg-lca))
        (saved-k #f)
        (boom? #f)
        (log '()))
    (call-with-continuation-prompt
     (lambda ()
       (dynamic-wind
         (lambda () (set! log (cons 't1-in log)))
         (lambda ()
           (dynamic-wind
             (lambda ()
               (set! log (cons 't2-in log))
               (if boom? (raise 't2-before-boom)))
             (lambda ()
               (call-with-composable-continuation
                (lambda (k) (set! saved-k k) 'cap)
                pt))
             (lambda () (set! log (cons 't2-out log)))))
         (lambda () (set! log (cons 't1-out log)))))
     pt)
    (set! log '())
    (set! boom? #t)
    (let ((mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
      (test-equal '(resumer t2-before-boom)
        (with-exception-catcher
         (lambda (e) (list 'resumer e))
         (lambda ()
           (dynamic-wind
             (lambda () (set! log (cons 'c1-in log)))
             (lambda () (saved-k 'go))
             (lambda () (set! log (cons 'c1-out log)))))))
      (test-equal '(c1-in c1-out t1-in t2-in t1-out) (reverse log))
      (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current))))))

  ;; 6. Transactional exception unwinding: when an escaping with-exception-catcher
  ;;    outside a prompt catches an exception raised inside dynamic-wind, the
  ;;    inner after-thunk MUST observe live enclosing prompt and marks, and
  ;;    aborting to that prompt inside the after-thunk MUST succeed cleanly.
  (let ((pt (make-continuation-prompt-tag 'tx-unwind-1))
        (seen-mark #f)
        (seen-prompt #f)
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (test-equal '(caught tx-boom)
      (with-exception-catcher
       (lambda (e) (list 'caught e))
       (lambda ()
         (call-with-continuation-prompt
          (lambda ()
            (with-continuation-mark 'tx-k 'live-v
              (dynamic-wind
                (lambda () #!void)
                (lambda () (raise 'tx-boom))
                (lambda ()
                  (set! seen-mark (continuation-mark-set-first (current-continuation-marks) 'tx-k))
                  (set! seen-prompt (continuation-prompt-available? pt))))))
          pt))))
    (test-equal 'live-v seen-mark)
    (test-equal #t seen-prompt)
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))

  (let ((pt (make-continuation-prompt-tag 'tx-unwind-abort))
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (test-equal 'recovered-in-after
      (with-exception-catcher
       (lambda (e) (list 'unexpected e))
       (lambda ()
         (call-with-continuation-prompt
          (lambda ()
            (dynamic-wind
              (lambda () #!void)
              (lambda () (raise 'tx-boom-abort))
              (lambda () (abort-current-continuation pt 'recovered-in-after))))
          pt
          (lambda (x) x)))))
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))

  ;; 7. Continuable with-exception-handler outside prompt + inner dynamic-wind:
  ;;    MUST NOT prematurely run after-thunks before returning.
  (let ((pt (make-continuation-prompt-tag 'tx-unwind-cont))
        (after-cnt 0))
    (test-equal '(body (cont sig) 0)
      (with-exception-handler
       (lambda (e) (list 'cont e))
       (lambda ()
         (call-with-continuation-prompt
          (lambda ()
            (dynamic-wind
              (lambda () #!void)
              (lambda () (list 'body (raise 'sig) after-cnt))
              (lambda () (set! after-cnt (fx+ after-cnt 1)))))
          pt))))
    (test-equal 1 after-cnt))

  ;; 8. Bare with-continuation-mark transactional exception unwinding: inner
  ;;    dynamic-wind after-thunks MUST see the enclosing mark (including when
  ;;    the after-thunk itself raises), while outer catchers see it popped.
  (let ((seen1 #f)
        (seen2 #f)
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (test-equal '(boom-mark gone)
      (with-exception-catcher
       (lambda (e)
         (list e (continuation-mark-set-first (current-continuation-marks) 'bare-mk 'gone)))
       (lambda ()
         (with-continuation-mark 'bare-mk 'live-bare-mark
           (dynamic-wind
             (lambda () #!void)
             (lambda () (raise 'boom-mark))
             (lambda ()
               (set! seen1 (continuation-mark-set-first (current-continuation-marks) 'bare-mk))))))))
    (test-equal 'live-bare-mark seen1)
    (test-equal '(boom-in-after gone)
      (with-exception-catcher
       (lambda (e)
         (list e (continuation-mark-set-first (current-continuation-marks) 'bare-mk 'gone)))
       (lambda ()
         (with-continuation-mark 'bare-mk 'live-in-after
           (dynamic-wind
             (lambda () #!void)
             (lambda () (raise 'boom-first))
             (lambda ()
               (set! seen2 (continuation-mark-set-first (current-continuation-marks) 'bare-mk 'missing))
               (raise 'boom-in-after)))))))
    (test-equal 'live-in-after seen2)
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))

  ;; 9. Bare with-continuation-mark wrapping a prompt under with-exception-catcher:
  ;;    MUST preserve the escaping exception-handler chain so inner dynamic-wind
  ;;    after-thunks observe both the outer mark and the inner prompt live.
  (let ((pt (make-continuation-prompt-tag 'bare-mark-prompt-pt))
        (seen-mark #f)
        (seen-prompt #f)
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (test-equal '(caught mark-prompt-boom gone)
      (with-exception-catcher
       (lambda (e)
         (list 'caught e (continuation-mark-set-first (current-continuation-marks) 'outer-mk 'gone)))
       (lambda ()
         (with-continuation-mark 'outer-mk 'live-outer-mark
           (call-with-continuation-prompt
            (lambda ()
              (dynamic-wind
                (lambda () #!void)
                (lambda () (raise 'mark-prompt-boom))
                (lambda ()
                  (set! seen-mark (continuation-mark-set-first (current-continuation-marks) 'outer-mk))
                  (set! seen-prompt (continuation-prompt-available? pt)))))
            pt)))))
    (test-equal 'live-outer-mark seen-mark)
    (test-equal #t seen-prompt)
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))

  ;; 10. Native continuation-barrier linearity across composable replays:
  ;;     replaying a composable continuation inside single or nested barriers
  ;;     MUST NOT duplicate barrier tokens or poison post-barrier captures.
  (let ((pt-out (make-continuation-prompt-tag 'bar-lin-out))
        (pt-in  (make-continuation-prompt-tag 'bar-lin-in))
        (saved #f)
        (b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
    (call-with-continuation-prompt
     (lambda ()
       (fx+ 1 (call-with-composable-continuation (lambda (k) (set! saved k) 0) pt-in)))
     pt-in)
    (test-equal 32
      (call-with-continuation-barrier
       (lambda ()
         (call-with-continuation-barrier
          (lambda () (fx+ (saved 10) (saved 20)))))))
    (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current))))
    (test-equal 77
      (call-with-continuation-prompt
       (lambda ()
         (call-with-continuation-barrier (lambda () (saved 10)))
         (call-with-composable-continuation (lambda (k) (k 77)) pt-out))
       pt-out))
    (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))

  ;; 11. Target dynamic-wind before-thunk during composable replay inside a
  ;;     continuation barrier MUST observe the barrier live (no capture bypass).
  (let ((pt-out (make-continuation-prompt-tag 'bar-bypass-out))
        (pt-in  (make-continuation-prompt-tag 'bar-bypass-in))
        (saved #f)
        (first-run #t)
        (before-res #f)
        (b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
    (call-with-continuation-prompt
     (lambda ()
       (dynamic-wind
         (lambda ()
           (if (not first-run)
               (set! before-res
                 (with-exception-catcher
                  (lambda (e) 'blocked-ok)
                  (lambda ()
                    (call-with-composable-continuation (lambda (k) 'bypassed) pt-out))))))
         (lambda ()
           (set! first-run #f)
           (call-with-composable-continuation (lambda (k) (set! saved k) 'init) pt-in))
         (lambda () #!void)))
     pt-in)
    (call-with-continuation-prompt
     (lambda ()
       (call-with-continuation-barrier
        (lambda () (saved 'go))))
     pt-out)
    (test-equal 'blocked-ok before-res)
    (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))

  ;; 12. Exception raised inside a composable continuation replayed inside a
  ;;     continuation barrier: caught outside leaves 0 leaked barriers; caught
  ;;     inside preserves exact barrier count 1 inside and 0 after exit.
  (let ((pt (make-continuation-prompt-tag 'bar-exc-pt))
        (saved #f)
        (in-k-b #f)
        (b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
    (call-with-continuation-prompt
     (lambda ()
       (dynamic-wind
         (lambda () #!void)
         (lambda () ((call-with-composable-continuation (lambda (k) (set! saved k) (lambda () 0)) pt)))
         (lambda () #!void)))
     pt)
    (test-equal '(caught bar-out-boom 0)
      (with-exception-catcher
       (lambda (e) (list 'caught e (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
       (lambda ()
         (call-with-continuation-barrier
          (lambda ()
            (saved (lambda ()
                     (set! in-k-b (length (srfi/226#%tc-barriers (srfi/226#%tc-current))))
                     (raise 'bar-out-boom))))))))
    (test-equal (fx+ b-before 1) in-k-b)
    (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current))))
    (test-equal (list 'caught-in 'bar-in-boom (fx+ b-before 1))
      (call-with-continuation-barrier
       (lambda ()
         (with-exception-catcher
          (lambda (e) (list 'caught-in e (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
          (lambda () (saved (lambda () (raise 'bar-in-boom))))))))
    (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))

  ;; 13. Bare continuation barrier wrapping a prompt preserves escaping handler
  ;;     chain, inner dynamic-wind visibility, and 0/N multiple return values.
  (let ((pt (make-continuation-prompt-tag 'bar-wrap-pt))
        (seen-prompt #f)
        (seen-b #f)
        (b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
    (test-equal '(caught bar-wrap-boom 0)
      (with-exception-catcher
       (lambda (e) (list 'caught e (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
       (lambda ()
         (call-with-continuation-barrier
          (lambda ()
            (call-with-continuation-prompt
             (lambda ()
               (dynamic-wind
                 (lambda () #!void)
                 (lambda () (raise 'bar-wrap-boom))
                 (lambda ()
                   (set! seen-prompt (continuation-prompt-available? pt))
                   (set! seen-b (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))))
             pt))))))
    (test-equal #t seen-prompt)
    (test-equal (fx+ b-before 1) seen-b)
    (test-equal '() (call-with-values (lambda () (call-with-continuation-barrier (lambda () (values)))) list))
    (test-equal '(1 2 3) (call-with-values (lambda () (call-with-continuation-barrier (lambda () (values 1 2 3)))) list))
    (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))

  ;; 14. call-in-continuation across composable, non-composable, atomic one-shot,
  ;;     and promoted multi-shot continuations: executes thunk in target extent,
  ;;     preserves pre-CAS one-shot validation, multiple values, and winding guards.
  (let ((pt (make-continuation-prompt-tag 'cic-comp-pt))
        (saved #f)
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (call-with-continuation-prompt
     (lambda ()
       (with-continuation-mark 'cic-mk 'in-k
         (with-exception-catcher
          (lambda (e) (list 'caught-in-k e (continuation-mark-set-first (current-continuation-marks) 'cic-mk)))
          (lambda ()
            (call-with-values
             (lambda () (call-with-composable-continuation (lambda (k) (set! saved k) (values 0 0)) pt))
             (lambda (a b) (fx+ a b)))))))
     pt)
    (test-equal 42
      (call-in-continuation
       saved
       (lambda ()
         (if (eq? (continuation-mark-set-first (current-continuation-marks) 'cic-mk) 'in-k)
             (values 12 30)
             (values -1 -1)))))
    (test-equal '(caught-in-k cic-boom in-k)
      (call-in-continuation saved (lambda () (raise 'cic-boom))))
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))

  (let ((pt (make-continuation-prompt-tag 'cic-1cc-pt))
        (saved #f)
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (call-with-continuation-prompt
     (lambda ()
       (let ((v (call/1cc (lambda (k) (set! saved k) 'cap) pt)))
         (if (eq? v 'cap) 'init (list 'got v))))
     pt)
    ;; Rejected call-in-continuation (missing target prompt) MUST NOT burn live one-shot k.
    (test-equal #t
      (with-exception-catcher (lambda (e) #t)
                              (lambda () (call-in-continuation saved (lambda () 1)) #f)))
    (test-equal #f (one-shot-continuation-consumed? saved))
    (test-equal '(got 77)
      (call-with-continuation-prompt
       (lambda () (call-in-continuation saved (lambda () 77)))
       pt))
    (test-equal #t (one-shot-continuation-consumed? saved))
    (test-equal #t
      (with-exception-catcher (lambda (e) #t)
                              (lambda ()
                                (call-with-continuation-prompt
                                 (lambda () (call-in-continuation saved (lambda () 88)))
                                 pt)
                                #f)))
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current))))))
