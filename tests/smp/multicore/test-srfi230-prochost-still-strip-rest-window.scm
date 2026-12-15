;;; Adversarial SMP regression test for:
;;;   1. SRFI-230 per-procedure host atomics across all memory orders & error paths
;;;   2. Lock-free queue producer-lag contention across segment boundaries
;;;   3. Full-mask and partial-mask mature still-object card-strip GC scanning
;;;      including non-card-aligned tail lengths (`cur_words` clamping)
;;;   4. Tail3 rest and key+rest fast handlers across nursery boundaries

(import (srfi 230) (gambit concurrent))

(declare (standard-bindings) (extended-bindings) (block))

;; 1. SRFI-230 procedure-host concurrent stress & exception integrity
(define (test-srfi230-prochost)
  (let* ((n-threads 8)
         (iters 4000)
         (ctr (make-atomic-fxbox 0))
         (box (make-atomic-box 'init))
         (flag (make-atomic-flag))
         (flag-wins (make-atomic-fxbox 0))
         (threads
          (let loop ((i 0) (acc '()))
            (if (= i n-threads)
                acc
                (loop (+ i 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let lp ((k 0))
                             (when (< k iters)
                               (atomic-fxbox-fetch-add! ctr 3 (memory-order release))
                               (atomic-fxbox-fetch-sub! ctr 1 (memory-order relaxed))
                               (let ((v (atomic-fxbox-ref ctr (memory-order acquire))))
                                 (when (< v 0) (error "negative fxbox")))
                               (let ((v2 (atomic-fxbox-ref ctr)))
                                 (when (< v2 0) (error "negative default-order fxbox")))
                               (when (= (bitwise-and k 31) 0)
                                 (let ((cur (atomic-box-ref box (memory-order acquire))))
                                   (atomic-box-compare-and-swap!
                                    box cur (cons i k) (memory-order acquire-release))))
                               (when (= (bitwise-and k 63) 0)
                                 (when (not (atomic-flag-test-and-set! flag (memory-order acquire-release)))
                                   (atomic-fxbox-fetch-add! flag-wins 1 (memory-order relaxed))
                                   (atomic-flag-clear! flag (memory-order release))))
                               (lp (+ k 1)))))))
                       acc))))))
    (for-each thread-join! threads)
    (let ((final-ctr (atomic-fxbox-ref ctr (memory-order sequentially-consistent)))
          (expected (* n-threads iters 2)))
      (when (not (= final-ctr expected))
        (error "srfi230 ctr mismatch" final-ctr expected)))
    (when (<= (atomic-fxbox-ref flag-wins (memory-order acquire)) 0)
      (error "srfi230 flag-wins zero"))
    ;; Verify invalid order / bad type exceptions still propagate cleanly
    (let ((caught-type #f)
          (caught-order #f))
      (with-exception-catcher
       (lambda (e) (set! caught-type #t))
       (lambda () (atomic-fxbox-ref 123)))
      (with-exception-catcher
       (lambda (e) (set! caught-order #t))
       (lambda () (atomic-fxbox-ref ctr 'invalid-order)))
      (when (not (and caught-type caught-order))
        (error "srfi230 exception propagation failed" caught-type caught-order)))))

;; 2. LFQ producer-lag contention across multiple 448-slot segments
(define (test-lfq-lag-contention)
  (let* ((n-pairs 4)
         (per-prod 4000)
         (q (make-lf-queue))
         (sum-box (make-atomic-fxbox 0))
         (expected (* n-pairs (quotient (* per-prod (+ per-prod 1)) 2)))
         (consumers
          (let loop ((i 0) (acc '()))
            (if (= i n-pairs)
                acc
                (loop (+ i 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let lp ((got 0) (s 0))
                             (if (= got per-prod)
                                 (atomic-fxbox-fetch-add! sum-box s (memory-order release))
                                 (call-with-values
                                     (lambda () (lf-queue-try-dequeue! q))
                                   (lambda (ok? v)
                                     (if ok?
                                         (lp (+ got 1) (+ s (if (pair? v) (car v) v)))
                                         (begin (thread-yield!) (lp got s))))))))))
                       acc)))))
         (producers
          (let loop ((i 0) (acc '()))
            (if (= i n-pairs)
                acc
                (loop (+ i 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let lp ((k 1))
                             (when (<= k per-prod)
                               (lf-queue-enqueue!
                                q (if (= (bitwise-and k 3) 0) (cons k i) k))
                               (lp (+ k 1)))))))
                       acc))))))
    (for-each thread-join! producers)
    (for-each thread-join! consumers)
    (let ((got-sum (atomic-fxbox-ref sum-box (memory-order acquire))))
      (when (not (= got-sum expected))
        (error "lfq sum mismatch" got-sum expected)))))

;; 3. Full-mask & partial-mask mature still-object card strips (incl. odd tail lengths)
(define (test-still-card-strip-gc)
  (let* ((lens '#(4096 4099 8205 517 1024 1029 2048 2051))
         (n (vector-length lens))
         (stills (make-vector n #f)))
    (let init ((i 0))
      (when (< i n)
        (vector-set! stills i (make-vector (vector-ref lens i) 0))
        (init (+ i 1))))
    ;; Promote all still vectors to mature generation
    (##gc)
    (let ((threads
           (let loop ((i 0) (acc '()))
             (if (= i n)
                 acc
                 (loop (+ i 1)
                       (cons
                        (thread-start!
                         (make-thread
                          (lambda ()
                            (let* ((v (vector-ref stills i))
                                   (len (vector-length v)))
                              ;; Round 1: dirty EVERY slot (full-mask strips + clamped tail)
                              (let fill ((k 0))
                                (when (< k len)
                                  (vector-set! v k (vector i k (+ i k)))
                                  (fill (+ k 1))))
                              ;; Allocate young churn to trigger minor GCs
                              (let churn ((c 0) (acc 0))
                                (when (< c 6000)
                                  (let ((tmp (make-vector 16 c)))
                                    (churn (+ c 1) (+ acc (vector-ref tmp 0))))))
                              ;; Round 2: sparse writes (partial-mask ctz strips)
                              (let sparse ((k 0))
                                (when (< k len)
                                  (vector-set! v k (vector i k (+ i k 100000)))
                                  (sparse (+ k 137))))
                              (let churn2 ((c 0) (acc 0))
                                (when (< c 6000)
                                  (let ((tmp (make-vector 16 c)))
                                    (churn2 (+ c 1) (+ acc (vector-ref tmp 0))))))))))
                        acc))))))
      (for-each thread-join! threads))
    ;; Trigger explicit full GC and verify every single mature still element survived intact
    (##gc)
    (let chk-v ((i 0))
      (when (< i n)
        (let* ((v (vector-ref stills i))
               (len (vector-length v)))
          (let chk-k ((k 0))
            (when (< k len)
              (let ((elem (vector-ref v k))
                    (exp-v (if (= (modulo k 137) 0) (+ i k 100000) (+ i k))))
                (when (not (and (vector? elem)
                                (= (vector-ref elem 0) i)
                                (= (vector-ref elem 1) k)
                                (= (vector-ref elem 2) exp-v)))
                  (error "still strip corruption" i k elem exp-v)))
              (chk-k (+ k 1)))))
        (chk-v (+ i 1))))))

;; 4. Variadic rest & key+rest fast handlers across nursery wraps
(define (rest1 . r)
  (let lp ((xs r) (s 0)) (if (pair? xs) (lp (cdr xs) (+ s (car xs))) s)))
(define (rest2 a . r)
  (let lp ((xs r) (s a)) (if (pair? xs) (lp (cdr xs) (+ s (car xs))) s)))
(define (rest3 a b . r)
  (let lp ((xs r) (s (+ a b))) (if (pair? xs) (lp (cdr xs) (+ s (car xs))) s)))
(define (kw-rest-2 a #!key (k1 10) (k2 20) #!rest r)
  (+ a k1 k2 (length r) (apply + r)))
(define (kw-rest-1 a #!key (k1 7) #!rest r)
  (+ a k1 (length r)))

(define (test-rest-and-key-rest-windows)
  (let* ((n-threads 8)
         (iters 15000)
         (threads
          (let loop ((i 0) (acc '()))
            (if (= i n-threads)
                acc
                (loop (+ i 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let lp ((k 0) (s 0))
                             (if (= k iters)
                                 s
                                 (let ((v (+ (rest1 1 2 3 4 5)
                                             (rest2 1 2 3 4 5 6)
                                             (rest3 1 2 3 4 5 6 7 8)
                                             (kw-rest-2 1 k1: 2 k2: 4 9 10)
                                             (kw-rest-2 1 k2: 5 3 4 5)
                                             (kw-rest-1 2 k1: 3 8 9 10))))
                                   (lp (+ k 1) (+ s v))))))))
                       acc))))))
    (let ((vals (map thread-join! threads))
          (exp-one (+ 15 21 36 28 31 8)))
      (for-each
       (lambda (got)
         (when (not (= got (* iters exp-one)))
           (error "rest/key-rest mismatch" got (* iters exp-one))))
       vals))))

(test-srfi230-prochost)
(test-lfq-lag-contention)
(test-still-card-strip-gc)
(test-rest-and-key-rest-windows)
(println "SRFI230_STILL_REST_STRESS_PASS")
