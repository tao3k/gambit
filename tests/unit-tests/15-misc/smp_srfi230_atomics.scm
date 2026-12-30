;;; Multi-core SRFI 230 Atomic Operations Conformance, Memory-Order Litmus,
;;; Lock-Free Treiber Stack, and Atomic-Pair Linearizability Stress Test.

(import (srfi 230))

(define (assert-eq expected actual label)
  (if (not (equal? expected actual))
      (error (string-append "SRFI 230 FAIL [" label "]")
             (list 'expected expected 'actual actual))))

(define (assert-true cond label)
  (if (not cond)
      (error (string-append "SRFI 230 FAIL [" label "]"))))

;; 1. Single-threaded API & memory-order conformance
(assert-true (memory-order? (memory-order relaxed)) "mo-relaxed")
(assert-true (memory-order? (memory-order acquire)) "mo-acquire")
(assert-true (memory-order? (memory-order release)) "mo-release")
(assert-true (memory-order? (memory-order acquire-release)) "mo-acq-rel")
(assert-true (memory-order? (memory-order sequentially-consistent)) "mo-seq-cst")
(assert-true (not (memory-order? 'invalid)) "mo-invalid")

(atomic-fence (memory-order sequentially-consistent))

;; 2. Multi-core atomic-fxbox exact contention (fetch-add, fetch-sub, CAS)
(let* ((nthreads 4)
       (iters 5000)
       (sum-box (make-atomic-fxbox 0))
       (cas-box (make-atomic-fxbox 0))
       (bits-box (make-atomic-fxbox 0))
       (threads
        (let loop ((i 0) (acc '()))
          (if (= i nthreads)
              acc
              (let ((tid i))
                (loop (+ i 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let k ((j 0))
                             (if (< j iters)
                                 (begin
                                   (atomic-fxbox+/fetch! sum-box 3 (memory-order relaxed))
                                   (atomic-fxbox-/fetch! sum-box 1 (memory-order relaxed))
                                   (let cas-loop ((cur (atomic-fxbox-ref cas-box (memory-order relaxed))))
                                     (let ((prev (atomic-fxbox-compare-and-swap!
                                                  cas-box cur (+ cur 1) (memory-order acquire-release))))
                                       (if (not (= prev cur))
                                           (cas-loop prev))))
                                   (k (+ j 1)))))
                           (atomic-fxbox-ior/fetch! bits-box (arithmetic-shift 1 tid)
                                                    (memory-order release)))))
                       acc)))))))
  (for-each thread-join! threads)
  (assert-eq (* nthreads iters 2) (atomic-fxbox-ref sum-box) "fxbox-add-sub")
  (assert-eq (* nthreads iters) (atomic-fxbox-ref cas-box) "fxbox-cas")
  (assert-eq (- (arithmetic-shift 1 nthreads) 1) (atomic-fxbox-ref bits-box) "fxbox-ior"))

;; 3. Multi-core Message-Passing (MP) Release/Acquire litmus via atomic-box
(let* ((rounds 4000)
       (payload (make-vector 2 0))
       (flag (make-atomic-box #f))
       (violations (make-atomic-fxbox 0))
       (ack (make-atomic-fxbox 0))
       (producer
        (thread-start!
         (make-thread
          (lambda ()
            (let loop ((r 1))
              (if (<= r rounds)
                  (begin
                    (vector-set! payload 0 r)
                    (vector-set! payload 1 (* r 7))
                    (atomic-box-set! flag r (memory-order release))
                    (let wait ()
                      (if (< (atomic-fxbox-ref ack (memory-order acquire)) r)
                          (begin (thread-yield!) (wait))))
                    (loop (+ r 1)))))))))
       (consumer
        (thread-start!
         (make-thread
          (lambda ()
            (let loop ((r 1))
              (if (<= r rounds)
                  (let spin ()
                    (let ((seen (atomic-box-ref flag (memory-order acquire))))
                      (if (eqv? seen r)
                          (begin
                            (if (or (not (= (vector-ref payload 0) r))
                                    (not (= (vector-ref payload 1) (* r 7))))
                                (atomic-fxbox+/fetch! violations 1))
                            (atomic-fxbox-set! ack r (memory-order release))
                            (loop (+ r 1)))
                          (begin (thread-yield!) (spin))))))))))))
  (thread-join! producer)
  (thread-join! consumer)
  (assert-eq 0 (atomic-fxbox-ref violations) "mp-release-acquire-litmus"))

;; 4. Multi-core Atomic-Flag Spinlock mutual exclusion
(let* ((lock (make-atomic-flag))
       (nthreads 4)
       (iters 2000)
       (shared (vector 0))
       (threads
        (let loop ((i 0) (acc '()))
          (if (= i nthreads)
              acc
              (loop (+ i 1)
                    (cons
                     (thread-start!
                      (make-thread
                       (lambda ()
                         (let k ((j 0))
                           (if (< j iters)
                               (begin
                                 (let acquire ()
                                   (if (atomic-flag-test-and-set! lock (memory-order acquire))
                                       (begin (thread-yield!) (acquire))))
                                 (vector-set! shared 0 (+ (vector-ref shared 0) 1))
                                 (atomic-flag-clear! lock (memory-order release))
                                 (k (+ j 1))))))))
                     acc))))))
  (for-each thread-join! threads)
  (assert-eq (* nthreads iters) (vector-ref shared 0) "flag-spinlock-mutex"))

;; 5. Multi-core Lock-Free Treiber Stack (concurrent push + pop + GC pressure)
(let* ((head (make-atomic-box '()))
       (nthreads 4)
       (per-thread 1500)
       (pushers
        (let loop ((i 0) (acc '()))
          (if (= i nthreads)
              acc
              (let ((base (* i per-thread)))
                (loop (+ i 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let k ((j 0))
                             (if (< j per-thread)
                                 (let ((val (+ base j 1)))
                                   (let push ()
                                     (let* ((old (atomic-box-ref head (memory-order acquire)))
                                            (node (cons val old))
                                            (prev (atomic-box-compare-and-swap!
                                                   head old node (memory-order acquire-release))))
                                       (if (not (eq? prev old))
                                           (push))))
                                   (k (+ j 1))))))))
                       acc)))))))
  (for-each thread-join! pushers)
  ;; Concurrent pop by 4 consumers
  (let* ((total-sum (make-atomic-fxbox 0))
         (total-cnt (make-atomic-fxbox 0))
         (poppers
          (let loop ((i 0) (acc '()))
            (if (= i nthreads)
                acc
                (loop (+ i 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let pop-all ()
                             (let ((old (atomic-box-ref head (memory-order acquire))))
                               (if (pair? old)
                                   (let ((prev (atomic-box-compare-and-swap!
                                                head old (cdr old) (memory-order acquire-release))))
                                     (if (eq? prev old)
                                         (begin
                                           (atomic-fxbox+/fetch! total-sum (car old) (memory-order relaxed))
                                           (atomic-fxbox+/fetch! total-cnt 1 (memory-order relaxed))))
                                     (pop-all))))))))
                       acc))))))
    (for-each thread-join! poppers)
    (let* ((N (* nthreads per-thread))
           (expected-sum (quotient (* N (+ N 1)) 2)))
      (assert-eq N (atomic-fxbox-ref total-cnt) "treiber-stack-count")
      (assert-eq expected-sum (atomic-fxbox-ref total-sum) "treiber-stack-sum")
      (assert-eq '() (atomic-box-ref head) "treiber-stack-empty"))))

;; 6. Multi-core Atomic-Pair linearizability & zero-tearing invariant:
;;    Invariant: (a, b) ALWAYS satisfies b == (* a 10) + 1 across concurrent CAS updates.
(let* ((ap (make-atomic-pair 0 1))
       (nthreads 4)
       (iters 2000)
       (tears (make-atomic-fxbox 0))
       (workers
        (let loop ((i 0) (acc '()))
          (if (= i nthreads)
              acc
              (loop (+ i 1)
                    (cons
                     (thread-start!
                      (make-thread
                       (lambda ()
                         (let k ((j 0))
                           (if (< j iters)
                               (begin
                                 (let cas-step ()
                                   (call-with-values
                                    (lambda () (atomic-pair-ref ap (memory-order acquire)))
                                    (lambda (a b)
                                      (if (not (= b (+ (* a 10) 1)))
                                          (atomic-fxbox+/fetch! tears 1))
                                      (let* ((na (+ a 1))
                                             (nb (+ (* na 10) 1)))
                                        (call-with-values
                                         (lambda ()
                                           (atomic-pair-compare-and-swap!
                                            ap a b na nb (memory-order acquire-release)))
                                         (lambda (oa ob)
                                           (if (not (and (eq? oa a) (eq? ob b)))
                                               (cas-step))))))))
                                 (k (+ j 1))))))))
                     acc))))))
  (for-each thread-join! workers)
  (assert-eq 0 (atomic-fxbox-ref tears) "atomic-pair-zero-tearing")
  (call-with-values
   (lambda () (atomic-pair-ref ap))
   (lambda (final-a final-b)
     (assert-eq (* nthreads iters) final-a "atomic-pair-final-a")
     (assert-eq (+ (* final-a 10) 1) final-b "atomic-pair-final-b"))))

;; 7. Cache-line padded subtypes + DRF-0 relaxed/release atomic-pair & pointer
;;    publication stress (verifies acquire upgrade on internal pair cell and
;;    release upgrade on freshly-allocated heap pointers under TSan).
(let* ((ap (make-padded-atomic-pair (cons 0 1) (cons 1 2)))
       (pbox (make-padded-atomic-box (vector 0 0)))
       (pflag (make-padded-atomic-flag))
       (pfx (make-padded-atomic-fxbox 0))
       (tears (make-padded-atomic-fxbox 0))
       (nthreads 4)
       (iters 1500)
       (workers
        (let loop ((i 0) (acc '()))
          (if (= i nthreads)
              acc
              (let ((tid (+ i 1)))
                (loop (+ i 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let k ((j 0))
                             (if (< j iters)
                                 (begin
                                   (atomic-pair-set! ap (cons tid j) (cons (+ tid 1) (+ j 1)) (memory-order relaxed))
                                   (call-with-values
                                    (lambda () (atomic-pair-ref ap (memory-order relaxed)))
                                    (lambda (a b)
                                      (if (not (and (pair? a) (pair? b)
                                                    (= (+ (car a) 1) (car b))
                                                    (= (+ (cdr a) 1) (cdr b))))
                                          (atomic-fxbox+/fetch! tears 1 (memory-order relaxed)))))
                                   (call-with-values
                                    (lambda () (atomic-pair-swap! ap (cons tid (+ j 10)) (cons (+ tid 1) (+ j 11)) (memory-order release)))
                                    (lambda (oa ob)
                                      (if (not (and (pair? oa) (pair? ob)
                                                    (= (+ (car oa) 1) (car ob))
                                                    (= (+ (cdr oa) 1) (cdr ob))))
                                          (atomic-fxbox+/fetch! tears 1 (memory-order relaxed)))))
                                   (atomic-box-set! pbox (vector tid (* tid 7)) (memory-order relaxed))
                                   (let ((v (atomic-box-ref pbox (memory-order acquire))))
                                     (if (not (and (vector? v) (= (* (vector-ref v 0) 7) (vector-ref v 1))))
                                         (atomic-fxbox+/fetch! tears 1 (memory-order relaxed))))
                                   (atomic-fxbox+/fetch! pfx 1 (memory-order relaxed))
                                   (k (+ j 1))))))))
                       acc)))))))
  (for-each thread-join! workers)
  (assert-true (atomic-flag? pflag) "padded-flag-pred")
  (assert-true (atomic-box? pbox) "padded-box-pred")
  (assert-true (atomic-fxbox? pfx) "padded-fxbox-pred")
  (assert-true (atomic-pair? ap) "padded-pair-pred")
  (assert-eq 0 (atomic-fxbox-ref tears) "padded-relaxed-pair-drf0")
  (assert-eq (* nthreads iters) (atomic-fxbox-ref pfx) "padded-fxbox-count"))

(println "SMP_SRFI230_ATOMICS_PASS")
