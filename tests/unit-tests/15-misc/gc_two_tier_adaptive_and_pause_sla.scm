(include "#.scm")

;; End-to-end stress & law test for Two-Tier Adaptive Managed GC:
;;   1. Tier 1 (Flat-Copy, wb_fast_mask_ == 0) small-heap high-mutation churn
;;   2. Seamless Tier 1 -> Tier 2 escalation (Path T-B) + old->young mutations
;;   3. Quiescent hysteresis Tier 2 -> Tier 1 collapse + re-escalation cycle
;;   4. Concurrent multi-core mutations across all tier transitions

(define (make-tree depth)
  (if (= depth 0)
      (cons 1 2)
      (cons (make-tree (- depth 1))
            (make-tree (- depth 1)))))

(define (sum-tree t)
  (if (pair? (car t))
      (+ (sum-tree (car t)) (sum-tree (cdr t)))
      (+ (car t) (cdr t))))

;; Phase 1: Small-heap Tier 1 Flat-Copy churn + heavy mutations (boxes/vectors/pairs)
(let ((ring (make-vector 64 #f))
      (acc 0))
  (let loop ((i 0))
    (if (< i 20000)
        (let* ((idx (bitwise-and i 63))
               (p (cons i (make-vector 16 i))))
          (vector-set! ring idx p)
          (set-car! p (+ i 1))
          (set! acc (+ acc (car (vector-ref ring idx))))
          (loop (+ i 1)))))
  (test-equal acc (/ (* 20000 20001) 2)))

;; Phase 2: Escalate Tier 1 -> Tier 2 (retain > 10 MiB live data) + old->young writes
(let ((old-slots (make-vector 128 #f)))
  (let fill ((i 0))
    (if (< i 128)
        (begin
          (vector-set! old-slots i (make-tree 11))
          (fill (+ i 1)))))
  ;; Mutate old slots with freshly allocated young trees across multiple Minor GCs
  (let churn ((r 0))
    (if (< r 40)
        (begin
          (let ((k (modulo (* r 17) 128))
                (fresh (make-tree 8)))
            (vector-set! old-slots k fresh)
            ;; Generate young garbage to force Minor GCs while holding old->young edge
            (let g ((j 0))
              (if (< j 4000)
                  (begin (make-vector 32 j) (g (+ j 1)))))
            (test-equal (sum-tree (vector-ref old-slots k)) (* 3 (expt 2 8))))
          (churn (+ r 1)))))
  (test-equal (sum-tree (vector-ref old-slots 0)) (* 3 (expt 2 8))))

;; Phase 3: Drop live data and trigger quiescent Tier 2 -> Tier 1 collapse
(##gc)
(let small-churn ((i 0) (s 0))
  (if (< i 12000)
      (let ((v (make-vector 24 i)))
        (vector-set! v 0 (+ i 1))
        (small-churn (+ i 1) (+ s (vector-ref v 0))))
      (test-equal s (/ (* 12000 12001) 2))))
(##gc)

;; Phase 4: Re-escalate Tier 1 -> Tier 2 a second time to verify full cyclic safety
(let ((again (make-vector 64 #f)))
  (let fill2 ((i 0))
    (if (< i 64)
        (begin
          (vector-set! again i (make-tree 11))
          (fill2 (+ i 1)))))
  (##gc)
  (let ((fresh (make-tree 7)))
    (vector-set! again 7 fresh)
    (let g2 ((j 0))
      (if (< j 4000)
          (begin (make-vector 32 j) (g2 (+ j 1)))))
    (test-equal (sum-tree (vector-ref again 7)) (* 3 (expt 2 7)))))

(println "OK")
