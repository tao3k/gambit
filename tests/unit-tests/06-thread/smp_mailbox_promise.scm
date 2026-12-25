(include "#.scm")

;;; Concurrent lazy mailbox initialization and shared promise forcing under SMP.

;; 1. Lazy mailbox creation race: multiple senders hammer fresh threads before first receive
(define (test-concurrent-lazy-mailbox rounds)
  (let ((n-senders 6)
        (per-sender 40))
    (let loop ((r 0))
      (if (< r rounds)
          (let* ((expected-total (* n-senders per-sender))
                 (expected-sum
                  (* n-senders (quotient (* per-sender (+ per-sender 1)) 2)))
                 (receiver
                  (make-thread
                   (lambda ()
                     (let rloop ((count 0) (acc 0))
                       (if (< count expected-total)
                           (rloop (+ count 1) (+ acc (thread-receive)))
                           acc)))))
                 (senders
                  (map (lambda (_)
                         (make-thread
                          (lambda ()
                            (let sloop ((i 1))
                              (if (<= i per-sender)
                                  (begin
                                    (thread-send receiver i)
                                    (sloop (+ i 1))))))))
                       (make-list n-senders #f))))
            ;; Start senders BEFORE receiver to maximize concurrent lazy mailbox allocation
            (for-each thread-start! senders)
            (thread-start! receiver)
            (for-each thread-join! senders)
            (test-equal expected-sum (thread-join! receiver))
            (loop (+ r 1)))))))

(test-concurrent-lazy-mailbox 15)

;; 2. Concurrent force on shared promises must publish a single consistent result
(define (test-concurrent-promise-force rounds)
  (let ((n-racers 6))
    (let loop ((r 0))
      (if (< r rounds)
          (let* ((box (vector 'uninitialized))
                 (p (delay
                      (let ((tag (cons r (current-thread))))
                        (thread-yield!)
                        tag)))
                 (start-gate (make-mutex))
                 (results (make-vector n-racers #f)))
            (mutex-lock! start-gate)
            (let ((racers
                   (let mk ((i 0) (acc '()))
                     (if (< i n-racers)
                         (mk (+ i 1)
                             (cons
                              (thread-start!
                               (make-thread
                                (lambda ()
                                  (mutex-lock! start-gate)
                                  (mutex-unlock! start-gate)
                                  (vector-set! results i (force p)))))
                              acc))
                         acc))))
              (mutex-unlock! start-gate)
              (for-each thread-join! racers)
              (let ((first (vector-ref results 0)))
                (test-assert (pair? first))
                (test-equal r (car first))
                (let chk ((i 1))
                  (if (< i n-racers)
                      (begin
                        ;; Every racing thread must observe the EXACT same published object
                        (test-eq first (vector-ref results i))
                        (chk (+ i 1))))))
              (loop (+ r 1))))))))

(test-concurrent-promise-force 60)

;; 3. Multi-hop promise chain memoization (root -> middle -> leaf) & O(1) tail space
(define (test-promise-chain-memoization)
  (let* ((calls 0)
         (leaf (delay 42))
         (middle (##make-delay-promise
                  (lambda ()
                    (set! calls (+ calls 1))
                    leaf)))
         (root (##make-delay-promise (lambda () middle))))
    (test-equal 42 (force root))
    (test-equal 42 (force middle))
    (test-equal 1 calls))
  ;; Concurrent racers forcing root and retained intermediate middle
  (let loop ((r 0))
    (if (< r 40)
        (let* ((calls (vector 0))
               (leaf (delay (cons 'chain r)))
               (middle (##make-delay-promise
                        (lambda ()
                          (##vector-inc! calls 0 1)
                          (thread-yield!)
                          leaf)))
               (root (##make-delay-promise (lambda () middle)))
               (gate (make-mutex))
               (out (make-vector 4 #f)))
          (mutex-lock! gate)
          (let ((ts
                 (map (lambda (idx)
                        (thread-start!
                         (make-thread
                          (lambda ()
                            (mutex-lock! gate)
                            (mutex-unlock! gate)
                            (vector-set! out idx
                                         (force (if (even? idx) root middle)))))))
                      '(0 1 2 3))))
            (mutex-unlock! gate)
            (for-each thread-join! ts)
            (let ((v0 (vector-ref out 0)))
              (test-equal (cons 'chain r) v0)
              (test-eq v0 (vector-ref out 1))
              (test-eq v0 (vector-ref out 2))
              (test-eq v0 (vector-ref out 3))
              (test-eq v0 (force middle))
              (test-eq v0 (force root))))
          (loop (+ r 1)))))
  ;; Deep iterative promise chain must preserve O(1) tail space
  (let ((deep (let loop ((n 20000))
                (if (= n 0)
                    (delay 'tail-ok)
                    (##make-delay-promise (lambda () (loop (- n 1))))))))
    (test-eq 'tail-ok (force deep))))

(test-promise-chain-memoization)
