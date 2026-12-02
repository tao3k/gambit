;;;============================================================================

;;; File: "core.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================
;;; 1. Prompts & Abort Handlers

(define t1 (make-continuation-prompt-tag 't1))
(define t2 (make-continuation-prompt-tag 't2))

(test-equal #t (continuation-prompt-tag? t1))
(test-equal #t (continuation-prompt-tag? (default-continuation-prompt-tag)))
(test-equal #f (continuation-prompt-tag? 'not-a-tag))
(test-equal #f (continuation-prompt-available? t1))

;; Normal return (single and multiple values)
(test-equal 42
  (call-with-continuation-prompt
   (lambda ()
     (test-equal #t (continuation-prompt-available? t1))
     42)
   t1))

(test-equal '(1 2 3)
  (call-with-values
    (lambda ()
      (call-with-continuation-prompt
       (lambda () (values 1 2 3))
       t1))
    list))

;; Abort to custom prompt handler
(test-equal '(aborted 10 20)
  (call-with-continuation-prompt
   (lambda ()
     (+ 1 (abort-current-continuation t1 10 20)))
   t1
   (lambda (a b) (list 'aborted a b))))

;; Nested prompts: abort to outer skips inner
(test-equal 'outer-caught
  (call-with-continuation-prompt
   (lambda ()
     (call-with-continuation-prompt
      (lambda ()
        (abort-current-continuation t1 'outer-caught))
      t2
      (lambda (x) 'inner-wrong)))
   t1
   (lambda (x) x)))

;; Prompt is removed before handler runs
(test-equal #f
  (call-with-continuation-prompt
   (lambda () (abort-current-continuation t1))
   t1
   (lambda () (continuation-prompt-available? t1))))

;;;============================================================================
;;; 2. Composable & Non-Composable Delimited Continuations

;; Composable continuation invoked once and multiple times
(test-equal 113
  (+ 1 (call-with-continuation-prompt
        (lambda ()
          (+ 2 (call-with-composable-continuation
                (lambda (k)
                  (abort-current-continuation
                   t1
                   (lambda () (+ 10 (k 100)))))
                t1)))
        t1)))

(test-equal 35
  (+ 1 (call-with-continuation-prompt
        (lambda ()
          (+ 2 (call-with-composable-continuation
                (lambda (k)
                  (abort-current-continuation
                   t1
                   (lambda () (+ (k 10) (k 20)))))
                t1)))
        t1)))

;; Composable continuation with multiple values
(test-equal 30
  (call-with-continuation-prompt
   (lambda ()
     (call-with-values
       (lambda ()
         (call-with-composable-continuation
          (lambda (k)
            (abort-current-continuation
             t1
             (lambda () (k 10 20))))
          t1))
       +))
   t1))

;; Nested composable continuation across two prompts
(test-equal 1110
  (call-with-continuation-prompt
   (lambda ()
     (+ 1000
        (call-with-continuation-prompt
         (lambda ()
           (+ 100
              (call-with-composable-continuation
               (lambda (k)
                 (abort-current-continuation
                  t1
                  (lambda () (k 10))))
               t1)))
         t2)))
   t1))

;; Non-composable continuation
(test-equal 1077
  (call-with-continuation-prompt
   (lambda ()
     (+ 1000
        (call-with-non-composable-continuation
         (lambda (k)
           (+ 2000 (k 77)))
         t1)))
   t1))

;;;============================================================================
;;; 3. Continuation Barriers

(define (raises-error? thunk)
  (with-exception-catcher
   (lambda (e) #t)
   (lambda () (thunk) #f)))

;; Capturing composable continuation across a barrier must raise
(test-equal #t
  (call-with-continuation-prompt
   (lambda ()
     (call-with-continuation-barrier
      (lambda ()
        (raises-error?
         (lambda ()
           (call-with-composable-continuation (lambda (k) (k 1)) t1))))))
   t1))

;; Aborting OUT of a barrier to an enclosing prompt is allowed
(test-equal 'escaped-barrier
  (call-with-continuation-prompt
   (lambda ()
     (call-with-continuation-barrier
      (lambda ()
        (abort-current-continuation t1 'escaped-barrier))))
   t1
   (lambda (v) v)))

;; Jumping INTO a barrier via a captured continuation from outside must raise
(define captured-inside-barrier #f)
(call-with-continuation-prompt
 (lambda ()
   (call-with-continuation-barrier
    (lambda ()
      (call-with-non-composable-continuation
       (lambda (k) (set! captured-inside-barrier k) 'ok)
       t1))))
 t1)
(test-equal #t
  (call-with-continuation-prompt
   (lambda ()
     (raises-error? (lambda () (captured-inside-barrier 'bad))))
   t1))

;;;============================================================================
;;; 4. Atomic One-Shot Continuations (call/1cc & promotion)

;; Single invocation succeeds; second raises
(define saved-1cc #f)
(define r1cc
  (call-with-continuation-prompt
   (lambda ()
     (+ 10 (call-with-one-shot-composable-continuation
            (lambda (k)
              (set! saved-1cc k)
              (test-equal #t (one-shot-continuation? k))
              (test-equal #f (one-shot-continuation-consumed? k))
              (abort-current-continuation t1 (lambda () (k 5))))
            t1)))
   t1))
(test-equal 15 r1cc)
(test-equal #t (one-shot-continuation-consumed? saved-1cc))
(test-equal #t (raises-error? (lambda () (saved-1cc 6))))
;; Promoting an already-consumed one-shot continuation must raise
(test-equal #t (raises-error? (lambda () (promote-one-shot-continuation! saved-1cc))))

;; Promoting BEFORE consumption allows multi-shot invocation
(define r-promo
  (call-with-continuation-prompt
   (lambda ()
     (+ 1 (call-with-one-shot-composable-continuation
           (lambda (k)
             (promote-one-shot-continuation! k)
             (abort-current-continuation t1 (lambda () (+ (k 10) (k 20)))))
           t1)))
   t1))
(test-equal 32 r-promo)

;; call/1cc basic test
(define c1-saved #f)
(test-equal 99
  (call-with-continuation-prompt
   (lambda ()
     (call/1cc
      (lambda (k)
        (set! c1-saved k)
        (k 99))
      t1))
   t1))
(test-equal #t (one-shot-continuation-consumed? c1-saved))
(test-equal #t (raises-error? (lambda () (c1-saved 100))))

;;;============================================================================
;;; 5. Continuation Marks

(test-equal '(2 1)
  (with-continuation-mark 'k 1
    (let ((inner
           (with-continuation-mark 'k 2
             (continuation-mark-set->list (current-continuation-marks) 'k))))
      inner)))

(test-equal 2
  (with-continuation-mark 'k 1
    (with-continuation-mark 'k 2
      (continuation-mark-set-first (current-continuation-marks) 'k))))

(test-equal 'default-val
  (continuation-mark-set-first (current-continuation-marks) 'missing 'default-val))

(test-equal 'imm-val
  (with-continuation-mark 'm 'imm-val
    (call-with-immediate-continuation-mark 'm (lambda (v) v) 'none)))

;; Non-tail nested marks keep 2 distinct frames
(test-equal (list (vector 'b #f) (vector #f 'a))
  (with-continuation-mark 'y 'a
    (let ((res
           (with-continuation-mark 'x 'b
             (continuation-mark-set->list* (current-continuation-marks) '(x y) #f))))
      res)))

;; Tail-nested marks merge into a SINGLE frame (Racket CS ICFP '20 / SRFI 226)
(test-equal (list (vector 'b 'a))
  (with-continuation-mark 'y 'a
    (with-continuation-mark 'x 'b
      (continuation-mark-set->list* (current-continuation-marks) '(x y) #f))))

;; 100,000-iteration tail-recursive with-continuation-mark in O(1) stack space!
(test-equal '(99999)
  (let loop ((i 0))
    (if (fx= i 100000)
        (continuation-mark-set->list (current-continuation-marks) 'tail-k)
        (with-continuation-mark 'tail-k i
          (loop (fx+ i 1))))))

;; Deep 30-frame composable continuation exercising Chez 4 KiB multi-frame chunk restore
(test-equal 465
  (call-with-continuation-prompt
   (lambda ()
     (let deep ((n 30))
       (if (fx= n 0)
           (call-with-composable-continuation
            (lambda (k)
              (abort-current-continuation t1 (lambda () (k 0))))
            t1)
           (fx+ n (deep (fx- n 1))))))
   t1))

;; Marks are delimited by prompt tag
(test-equal '(inner)
  (with-continuation-mark 'scope 'outer
    (call-with-continuation-prompt
     (lambda ()
       (with-continuation-mark 'scope 'inner
         (continuation-mark-set->list (current-continuation-marks t1) 'scope)))
     t1)))

;;;============================================================================
;;; 6. Shift / Reset

(test-equal 112
  (reset (+ 2 (shift k (+ 10 (k 100))))))

(test-equal '(1 2 3)
  (reset
   (let ((x (shift k (cons 1 (k '())))))
     (let ((y (shift k (cons 2 (k '())))))
       (cons 3 '())))))

(test-equal 120
  ;; Multi-shot shift/reset
  (reset
   (* 10 (shift k (+ (k 5) (k 7))))))

;;;============================================================================
;;; 7. Opaque Tags & Mark Keys, Default `#f` Handler, Inspection,
;;;    `call-in-continuation` / `call-in` / `return-to`, `unwind-protect`,
;;;    `reset-at` / `shift-at`

(let ()
  ;; Opaque prompt tags and mark keys
  (let ((pt-a (make-continuation-prompt-tag 'same))
        (pt-b (make-continuation-prompt-tag 'same))
        (pt-d (make-continuation-prompt-tag 'default))
        (mk-a (make-continuation-mark-key 'same))
        (mk-b (make-continuation-mark-key 'same)))
    (test-equal #t (equal? pt-a pt-a))
    (test-equal #f (equal? pt-a pt-b))
    (test-equal #f (equal? pt-d (default-continuation-prompt-tag)))
    (test-equal #f (equal? (make-continuation-prompt-tag)
                           (make-continuation-prompt-tag)))
    (test-equal #t (continuation-mark-key? mk-a))
    (test-equal #f (continuation-mark-key? 'not-a-key))
    (test-equal #t (equal? mk-a mk-a))
    (test-equal #f (equal? mk-a mk-b))
    (test-equal #f (equal? (make-continuation-mark-key)
                           (make-continuation-mark-key))))

  ;; `#f` abort handler selects the default abort handler
  (let ((tag (make-continuation-prompt-tag 'default-abort)))
    (test-equal 27
      (call-with-continuation-prompt
       (lambda ()
         (abort-current-continuation
          tag
          (lambda ()
            (abort-current-continuation tag (lambda () 27)))))
       tag
       #f))
    (test-equal #t
      (with-exception-catcher
       (lambda (e) (error-exception? e))
       (lambda ()
         (call-with-continuation-prompt (lambda () 1) tag 123)
         #f))))

  ;; Continuation inspection & delimited `continuation-prompt-available?`
  (let* ((ta (make-continuation-prompt-tag 'inspect-a))
         (tb (make-continuation-prompt-tag 'inspect-b))
         (kc (call-with-continuation-prompt
              (lambda () (call-with-composable-continuation values ta))
              ta))
         (k1c (call-with-continuation-prompt
               (lambda () (call-with-one-shot-composable-continuation values ta))
               ta))
         (kn (call-with-continuation-prompt
              (lambda () (call-with-non-composable-continuation values ta))
              ta))
         (k1n (call-with-continuation-prompt
               (lambda () (call/1cc values ta))
               ta))
         (kn-nested (call-with-continuation-prompt
                     (lambda ()
                       (call-with-continuation-prompt
                        (lambda () (call-with-non-composable-continuation values ta))
                        tb))
                     ta)))
    (test-equal #t (continuation? kc))
    (test-equal #f (non-composable-continuation? kc))
    (test-equal #t (continuation? k1c))
    (test-equal #f (non-composable-continuation? k1c))
    (test-equal #t (continuation? kn))
    (test-equal #t (non-composable-continuation? kn))
    (test-equal #t (continuation? k1n))
    (test-equal #t (non-composable-continuation? k1n))
    (test-equal #f (continuation? values))
    (test-equal #f (non-composable-continuation? values))
    (test-equal #t (continuation-prompt-available? ta kn))
    (test-equal #t (continuation-prompt-available? ta k1n))
    (test-equal #f (continuation-prompt-available? tb kn))
    (test-equal #f (continuation-prompt-available? ta kc))
    (test-equal #t (continuation-prompt-available? ta kn-nested))
    (test-equal #t (continuation-prompt-available? tb kn-nested))
    ;; Consumed one-shot non-composable continuation reports no available prompts
    (test-equal 'done (call-with-continuation-prompt (lambda () (k1n 'done)) ta))
    (test-equal #f (continuation-prompt-available? ta k1n)))

  ;; `call-in-continuation` with arguments, `call-in`, and `return-to`
  (let ((tag (make-continuation-prompt-tag 'call-in-args)))
    (test-equal 42
      (call-with-continuation-prompt
       (lambda ()
         (call-with-non-composable-continuation
          (lambda (k) (call-in-continuation k + 20 22))
          tag))
       tag))
    (test-equal 15
      (call-with-continuation-prompt
       (lambda ()
         (call-with-non-composable-continuation
          (lambda (k) (call-in-continuation k + 1 2 3 4 5))
          tag))
       tag))
    (test-equal 142
      (let ((c #f))
        (call-with-continuation-prompt
         (lambda ()
           (+ 100 (call-with-composable-continuation (lambda (k) (set! c k) 0) tag)))
         tag)
        (call-in-continuation c + 20 22)))
    (test-equal 30
      (call-with-continuation-prompt
       (lambda ()
         (call/1cc (lambda (k) (call-in-continuation k * 5 6)) tag))
       tag))
    (test-equal 99
      (call-with-continuation-prompt
       (lambda ()
         (call-with-non-composable-continuation
          (lambda (k) (call-in k + 40 59))
          tag))
       tag))
    (let ((kc (call-with-continuation-prompt
               (lambda () (call-with-composable-continuation values tag))
               tag)))
      (test-equal #t
        (with-exception-catcher
         (lambda (e) (error-exception? e))
         (lambda () (call-in kc values 1) #f)))
      (test-equal #t
        (with-exception-catcher
         (lambda (e) (error-exception? e))
         (lambda () (return-to kc 1) #f))))
    (test-equal '()
      (call-with-values
       (lambda ()
         (call-with-continuation-prompt
          (lambda () (call-with-non-composable-continuation (lambda (k) (return-to k)) tag))
          tag))
       list))
    (test-equal 77
      (call-with-continuation-prompt
       (lambda () (call-with-non-composable-continuation (lambda (k) (return-to k 77)) tag))
       tag))
    (test-equal '(1 2 3 4 5)
      (call-with-values
       (lambda ()
         (call-with-continuation-prompt
          (lambda () (call-with-non-composable-continuation (lambda (k) (return-to k 1 2 3 4 5)) tag))
          tag))
       list)))

  ;; `unwind-protect`, `reset-at`, and `shift-at`
  (let ((log '())
        (tag (make-continuation-prompt-tag 'up-tag)))
    (test-equal '(10 20)
      (call-with-values
       (lambda ()
         (unwind-protect (values 10 20)
           (set! log (cons 'normal-cleanup log))))
       list))
    (test-equal '(normal-cleanup) log)
    (set! log '())
    (test-equal 'aborted
      (call-with-continuation-prompt
       (lambda ()
         (unwind-protect
           (abort-current-continuation tag 'aborted)
           (set! log (cons 'abort-cleanup log))))
       tag
       (lambda (v) v)))
    (test-equal '(abort-cleanup) log)
    (test-equal #t
      (with-exception-catcher
       (lambda (e) (error-exception? e))
       (lambda ()
         (call-with-continuation-prompt
          (lambda ()
            (unwind-protect
              (call-with-composable-continuation (lambda (k) k) tag)
              (set! log (cons 'barrier-cleanup log))))
          tag)
         #f)))
    (let ((ta (make-continuation-prompt-tag 'sr-a))
          (tb (make-continuation-prompt-tag 'sr-b))
          (evals 0))
      (test-equal 15
        (reset-at ta
          (+ 1 (shift-at (begin (set! evals (+ evals 1)) ta) k (k (k 13))))))
      (test-equal 1 evals)
      (test-equal '(a b 10)
        (reset-at ta
          (cons 'a
                (reset-at tb
                  (cons 'b
                        (shift-at ta k (k (list 10))))))))))

  ;; One-shot condition type, lifecycle state predicates, and strict capture
  (let* ((ta (make-continuation-prompt-tag 'os-a))
         (tb (make-continuation-prompt-tag 'os-b))
         (kc #f)
         (kn #f))
    (call-with-continuation-prompt
     (lambda ()
       (+ 1 (call-with-one-shot-composable-continuation
             (lambda (k) (set! kc k) 0)
             ta)))
     ta)
    (call-with-continuation-prompt
     (lambda ()
       (call-with-one-shot-non-composable-continuation
        (lambda (k) (set! kn k) 'init)
        ta))
     ta)
    (test-equal #t (one-shot-composable-continuation? kc))
    (test-equal #f (one-shot-non-composable-continuation? kc))
    (test-equal #f (one-shot-composable-continuation? kn))
    (test-equal #t (one-shot-non-composable-continuation? kn))
    (test-equal 'live (one-shot-continuation-state kc))
    (test-equal #f (one-shot-continuation-promoted? kc))
    (test-equal #f (one-shot-continuation-state values))
    ;; Strict custom-tag prompt check on call-with-one-shot-non-composable-continuation
    (test-equal #t
      (with-exception-catcher
       (lambda (e) (error-exception? e))
       (lambda ()
         (call-with-one-shot-non-composable-continuation (lambda (k) k) tb)
         #f)))
    ;; Consuming kc transitions live -> consumed and raises consumed-continuation-error?
    ;; with the exact consumed continuation attached.
    (test-equal 10 (kc 9))
    (test-equal 'consumed (one-shot-continuation-state kc))
    (test-equal #t
      (with-exception-catcher
       (lambda (e) (and (consumed-continuation-error? e)
                        (eq? (consumed-continuation-error-continuation e) kc)))
       (lambda () (kc 1) #f)))
    (test-equal #t
      (with-exception-catcher
       (lambda (e) (and (consumed-continuation-error? e)
                        (eq? (consumed-continuation-error-continuation e) kc)))
       (lambda () (promote-one-shot-continuation! kc) #f)))
    (test-equal '()
      (continuation-mark-set->list (continuation-marks kc ta) 'mk))
    (test-equal '()
      (continuation-mark-set->list (one-shot-continuation-marks kc ta) 'mk))
    (test-equal #f (one-shot-continuation-prompt-available? ta kc))
    ;; Promoting kn transitions live -> promoted
    (test-equal #t (promote-one-shot-continuation! kn))
    (test-equal 'promoted (one-shot-continuation-state kn))
    (test-equal #t (one-shot-continuation-promoted? kn))
    (test-equal #f (one-shot-continuation-consumed? kn))
    (test-equal 55 (call-with-continuation-prompt (lambda () (kn 55)) ta))))

;; Native one-shot tail invocation & inspection procedures
;; (`call-in-one-shot-continuation`, `call-in-one-shot`, `return-to-one-shot`,
;; `one-shot-continuation-marks`, `one-shot-continuation-prompt-available?`)
(let ((t-out (make-continuation-prompt-tag 'os-native-out))
      (t-in  (make-continuation-prompt-tag 'os-native-in))
      (kc #f)
      (kn #f)
      (km #f))
  (call-with-continuation-prompt
   (lambda ()
     (with-continuation-mark 'k 'outer
       (call-with-continuation-prompt
        (lambda ()
          (with-continuation-mark 'k 'inner
            (+ 10 (call-with-one-shot-composable-continuation
                   (lambda (k) (set! kc k) 0)
                   t-out))))
        t-in)))
   t-out)
  (call-with-continuation-prompt
   (lambda ()
     (call-with-one-shot-non-composable-continuation
      (lambda (k) (set! kn k) 0)
      t-out))
   t-out)
  (call-with-continuation-prompt
   (lambda ()
     (call-with-composable-continuation (lambda (k) (set! km k) 0) t-out))
   t-out)
  ;; Type checks reject regular multi-shot continuations without consuming anything
  (test-equal #t (raises-error? (lambda () (call-in-one-shot-continuation km values 1))))
  (test-equal #t (raises-error? (lambda () (call-in-one-shot km values 1))))
  (test-equal #t (raises-error? (lambda () (return-to-one-shot km 1))))
  (test-equal #t (raises-error? (lambda () (one-shot-continuation-marks km t-out))))
  (test-equal #t (raises-error? (lambda () (one-shot-continuation-prompt-available? t-out km))))
  ;; Pre-CAS non-destructive rejection of composable one-shot by call-in-one-shot / return-to-one-shot
  (test-equal #t (raises-error? (lambda () (call-in-one-shot kc values 1))))
  (test-equal #t (raises-error? (lambda () (return-to-one-shot kc 1))))
  (test-equal 'live (one-shot-continuation-state kc))
  ;; Live inspection respects intermediate prompt boundary t-in
  (test-equal '(inner) (continuation-mark-set->list (one-shot-continuation-marks kc t-in) 'k))
  (test-equal '(inner outer) (continuation-mark-set->list (one-shot-continuation-marks kc t-out) 'k))
  (test-equal #t (one-shot-continuation-prompt-available? t-in kc))
  (test-equal #f (one-shot-continuation-prompt-available? t-out kc))
  (test-equal #t (one-shot-continuation-prompt-available? t-out kn))
  ;; Tail-position evaluation consumes kc and kn cleanly
  (test-equal 52 (call-in-one-shot-continuation kc + 20 22))
  (test-equal 'consumed (one-shot-continuation-state kc))
  (test-equal '() (continuation-mark-set->list (one-shot-continuation-marks kc t-in) 'k))
  (test-equal #f (one-shot-continuation-prompt-available? t-in kc))
  (test-equal #t
    (with-exception-catcher
     (lambda (e) (and (consumed-continuation-error? e)
                      (eq? (consumed-continuation-error-continuation e) kc)))
     (lambda () (call-in-one-shot-continuation kc values 1) #f)))
  (test-equal 99
    (call-with-continuation-prompt
     (lambda () (return-to-one-shot kn 99))
     t-out))
  (test-equal 'consumed (one-shot-continuation-state kn))
  (test-equal #f (one-shot-continuation-prompt-available? t-out kn))
  (test-equal #t
    (with-exception-catcher
     (lambda (e) (and (consumed-continuation-error? e)
                      (eq? (consumed-continuation-error-continuation e) kn)))
     (lambda () (call-in-one-shot kn values 1) #f))))

;; 12-core SMP torn-free concurrent inspection vs. consumption (nested prompt marks)
(let ((nthreads (max 4 (##current-vm-processor-count)))
      (all-ok? #t))
  (let rloop ((r 0))
    (if (fx< r 60)
        (let ((t-out (make-continuation-prompt-tag 'smp-torn-out))
              (t-in  (make-continuation-prompt-tag 'smp-torn-in))
              (saved #f)
              (go    (make-atomic-fxbox 0))
              (bad   (make-atomic-fxbox 0)))
          (call-with-continuation-prompt
           (lambda ()
             (with-continuation-mark 'k 'outer
               (call-with-continuation-prompt
                (lambda ()
                  (with-continuation-mark 'k 'inner
                    (begin
                      (call-with-one-shot-composable-continuation
                       (lambda (k) (set! saved k) 'cap)
                       t-out)
                      'ok)))
                t-in)))
           t-out)
          (let* ((consumer
                  (make-thread
                   (lambda ()
                     (let spin ()
                       (if (fx= (atomic-fxbox-ref go) 0)
                           (begin (thread-yield!) (spin))))
                     (saved))))
                 (observers
                  (let loop ((i 0) (acc '()))
                    (if (fx= i (fx- nthreads 1))
                        acc
                        (let ((th (make-thread
                                   (lambda ()
                                     (let spin ()
                                       (if (fx= (atomic-fxbox-ref go) 0)
                                           (begin (thread-yield!) (spin))))
                                     (with-exception-catcher
                                      (lambda (e) (atomic-fxbox+/fetch! bad 1))
                                      (lambda ()
                                        (let* ((ms (one-shot-continuation-marks saved t-in))
                                               (lst (continuation-mark-set->list ms 'k))
                                               (ms2 (continuation-marks saved t-in))
                                               (lst2 (continuation-mark-set->list ms2 'k))
                                               (pa (one-shot-continuation-prompt-available? t-in saved)))
                                          ;; Must NEVER see torn '(inner outer)!
                                          (if (not (and (or (equal? lst '(inner)) (null? lst))
                                                        (or (equal? lst2 '(inner)) (null? lst2))
                                                        (boolean? pa)))
                                              (atomic-fxbox+/fetch! bad 1)))))))))
                          (thread-start! th)
                          (loop (fx+ i 1) (cons th acc)))))))
            (thread-start! consumer)
            (atomic-fxbox-set! go 1)
            (thread-join! consumer)
            (for-each thread-join! observers)
            (if (not (and (fx= (atomic-fxbox-ref bad) 0)
                          (eq? (one-shot-continuation-state saved) 'consumed)
                          (null? (continuation-mark-set->list (one-shot-continuation-marks saved t-in) 'k))
                          (not (one-shot-continuation-prompt-available? t-in saved))))
                (set! all-ok? #f))
            (rloop (fx+ r 1))))))
  (test-equal #t all-ok?))

;; Cross-GC mature prompt-frame & one-shot cell reclaim + SATB stress
(let ((acc 0)
      (retained '()))
  (let loop ((i 0))
    (if (fx< i 50)
        (let ((t (make-continuation-prompt-tag 'mature-reclaim))
              (saved #f))
          (let ((v (call-with-continuation-prompt
                    (lambda ()
                      ;; Promote live prompt frame into mature heap before normal return
                      (if (fx= (fxmodulo i 5) 0) (##gc))
                      (fx+ 1 (call-with-one-shot-composable-continuation
                              (lambda (k) (set! saved k) 0)
                              t)))
                    t)))
            (set! acc (fx+ acc v))
            ;; Promote live one-shot cell into mature heap before consumption
            (if (fx= (fxmodulo i 3) 0) (##gc))
            (set! acc (fx+ acc (saved i)))
            (set! retained (cons saved retained))
            (loop (fx+ i 1))))))
  (##gc)
  (test-equal 1325 acc)
  (test-equal 50 (length retained))
  (test-equal 'consumed (one-shot-continuation-state (car retained))))

;;;============================================================================

;;;============================================================================
