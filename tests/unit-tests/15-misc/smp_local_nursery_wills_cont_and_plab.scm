(include "#.scm")

;; Regression coverage for:
;;   1. Mature wills on processor 0 never disabling zero-STW local nursery
;;      while newly allocated young wills still escape cleanly via ___MAKEWILL.
;;   2. Pure-local continuations / frames (including heap break-frame next link
;;      in [old_lo, old_hi)) surviving repeated zero-STW local nursery flips.
;;   3. Multi-core concurrent PLAB tail claiming after Immix dead-section sweep
;;      without double-claim corruption.
;;   4. SMP mature->mature sticky hot-card stores never poisoning pure-local cores.

;; 1. Mature wills + young will allocation under SMP churn.
(let ((anchor (cons 'mature-testator 'keep))
      (executed (box 0)))
  (let ((w-mature (make-will anchor (lambda (obj) (set-box! executed (fx+ (unbox executed) 1))))))
    (##gc) ;; promote anchor + w-mature to mature space
    ;; Now run 8 parallel threads doing pure-local allocation churn + mature->mature
    ;; writes while Core 0 still holds w-mature in nonexecutable_wills_.
    (let* ((shared-mature (make-vector 16 'init))
           (mature-val (cons 'm1 'm2))
           (_ (##gc))
           (gc0 (inexact->exact (f64vector-ref (##process-statistics) 6)))
           (threads
            (let lp ((k 0) (acc '()))
              (if (fx= k 7)
                  acc
                  (lp (fx+ k 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let work ((i 0) (sum 0))
                             (if (fx< i 150000)
                                 (let ((p (cons i (fx+ i 1))))
                                   ;; Mature->mature writes that would previously trip sticky poison:
                                   (vector-set! shared-mature (fxand i 15) mature-val)
                                   (work (fx+ i 1) (fx+ sum (car p))))
                                 sum)))))
                       acc))))))
      ;; Caller (Core 0, holding mature will!) also runs pure-local churn:
      (let work0 ((i 0) (sum 0))
        (if (fx< i 150000)
            (let ((p (cons i (fx+ i 1))))
              (vector-set! shared-mature (fxand i 15) mature-val)
              (work0 (fx+ i 1) (fx+ sum (car p))))
            (test-equal sum (quotient (* 149999 150000) 2))))
      (for-each
       (lambda (t)
         (test-equal (thread-join! t) (quotient (* 149999 150000) 2)))
       threads)
      ;; Verify newly allocated young will STILL triggers escape & fires properly.
      (let ((ephemeral (cons 'young-testator 'die)))
        (make-will ephemeral (lambda (obj) (set-box! executed (fx+ (unbox executed) 1))))
        (set! ephemeral #f))
      (##gc)
      (##gc)
      (##gc-finalize!)
      (test-assert (fx>= (unbox executed) 1))
      (test-equal (car anchor) 'mature-testator)
      (test-equal (vector-ref shared-mature 0) mature-val)
      (test-assert (will? w-mature))
      (test-assert (fx>= gc0 0)))))

;; 2. Pure-local continuation capture & invocation under SMP local nursery churn.
(let ()
  (define (run-cont-churn n)
    (let lp ((i 0) (acc 0))
      (if (fx< i n)
          (let ((v (call-with-current-continuation
                    (lambda (k)
                      (let ((tmp (list i (fx+ i 1) (fx+ i 2) (fx+ i 3))))
                        (k (car tmp)))))))
            (lp (fx+ i 1) (fx+ acc v)))
          acc)))
  (let ((threads
         (let lp ((k 0) (acc '()))
           (if (fx= k 7)
               acc
               (lp (fx+ k 1)
                   (cons (thread-start! (make-thread (lambda () (run-cont-churn 25000))))
                         acc))))))
    (test-equal (run-cont-churn 25000) (quotient (* 24999 25000) 2))
    (for-each
     (lambda (t)
       (test-equal (thread-join! t) (quotient (* 24999 25000) 2)))
     threads)))

;; 3. Multi-core PLAB promotion storm after Immix dead mature section sweep.
(let ((burst (make-vector 2000 #f)))
  (let fill ((i 0))
    (when (fx< i 2000)
      (vector-set! burst i (make-vector 512 i))
      (fill (fx+ i 1))))
  (##gc)
  (##gc)
  ;; Drop burst so Concurrent Immix Sweep unlinks dead mature sections to tail.
  (set! burst #f)
  (##gc)
  (##gc)
  ;; Now 8 threads simultaneously build medium-lived trees forcing concurrent PLAB claims.
  (let ((threads
         (let lp ((k 0) (acc '()))
           (if (fx= k 7)
               acc
               (lp (fx+ k 1)
                   (cons
                    (thread-start!
                     (make-thread
                      (lambda ()
                        (let outer ((r 0) (chk 0))
                          (if (fx< r 6)
                              (let ((v (make-vector 4000 #f)))
                                (let inner ((i 0))
                                  (when (fx< i 4000)
                                    (vector-set! v i (cons r i))
                                    (inner (fx+ i 1))))
                                (outer (fx+ r 1) (fx+ chk (cdr (vector-ref v 3999)))))
                              chk)))))
                    acc))))))
    (for-each (lambda (t) (test-equal (thread-join! t) (* 6 3999))) threads)))

;; 4. Core-private thread denv/cache1..3 zero-STW local nursery exemption:
;;    parameterize + with-output-to-string under 8-core churn + concurrent Major GC.
(let ((p1 (make-parameter 0))
      (p2 (make-parameter 'init))
      (p3 (make-parameter #f))
      (p4 (make-parameter "s")))
  (##gc)
  (let* ((threads
          (let lp ((k 0) (acc '()))
            (if (fx= k 7)
                acc
                (lp (fx+ k 1)
                    (cons
                     (thread-start!
                      (make-thread
                       (lambda ()
                         (let work ((i 0) (acc 0))
                           (if (fx< i 20000)
                               (let ((v (parameterize ((p1 (cons i k))
                                                       (p2 (list i (fx+ i 1)))
                                                       (p3 (vector i k))
                                                       (p4 (number->string i)))
                                          (let ((s (with-output-to-string
                                                    ""
                                                    (lambda ()
                                                      (display (car (p1)))
                                                      (display ":")
                                                      (display (p4))))))
                                            (fx+ (car (p1))
                                                 (fx+ (cadr (p2))
                                                      (fx+ (vector-ref (p3) 0)
                                                           (string-length s))))))))
                                 (work (fx+ i 1) (fx+ acc v)))
                               acc)))))
                     acc))))))
    ;; Also run a concurrent Major GC storm thread on the 8th thread to stress
    ;; IM_SYNC1 handshake escape of local_private_dirty_!
    (let ((storm
           (thread-start!
            (make-thread
             (lambda ()
               (let lp ((r 0))
                 (when (fx< r 40)
                   (let ((v (make-vector 2048 #f)))
                     (let fill ((j 0))
                       (when (fx< j 2048)
                         (vector-set! v j (cons r j))
                         (fill (fx+ j 1)))))
                   (lp (fx+ r 1)))))))))
      (thread-join! storm)
      (for-each (lambda (t) (test-assert (fx> (thread-join! t) 0))) threads))))

;; 5. Core-private SRFI-226 control-state (tc, win-slots, mark-slots) zero-STW
;;    exemption, call-in-initial-continuation swap, and concurrent Major GC.
(import (srfi 226))
(let ((mk (make-continuation-mark-key 'opt4-key))
      (pt (make-continuation-prompt-tag 'opt4-prompt)))
  (##gc)
  (let* ((threads
          (let lp ((k 0) (acc '()))
            (if (fx= k 7)
                acc
                (lp (fx+ k 1)
                    (cons
                     (thread-start!
                      (make-thread
                       (lambda ()
                         (let work ((i 0) (sum 0))
                           (if (fx< i 15000)
                               (let ((res
                                      (call-with-continuation-prompt
                                       (lambda ()
                                         (with-continuation-mark mk (cons i k)
                                           (let ((cur (current-continuation-marks pt)))
                                             (let ((v (car (continuation-mark-set-first cur mk))))
                                               (if (fx= (fxand i 7) 0)
                                                   (abort-current-continuation pt (lambda () (fx+ v 1)))
                                                   (fx+ v 1))))))
                                       pt
                                       (lambda (th) (th)))))
                                 ;; Periodically exercise call-in-initial-continuation swap
                                 (when (fx= (fxand i 4095) 0)
                                   (test-equal
                                    (call-in-initial-continuation
                                     (lambda ()
                                       (with-continuation-mark mk (cons 'inner i)
                                         (cdr (continuation-mark-set-first
                                               (current-continuation-marks) mk)))))
                                    i))
                                 (work (fx+ i 1) (fx+ sum res)))
                               sum)))))
                     acc))))))
    (for-each
     (lambda (t)
       (test-equal (thread-join! t)
                   (fx+ (quotient (* 14999 15000) 2) 15000)))
     threads)))
