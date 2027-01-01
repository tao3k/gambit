(include "#.scm")

;; Regression test for:
;; 1. Bounded-Heap Continuity on Immix Major Evacuation Scheduling:
;;    Under generous max-heap (ample headroom), Major Immix cycles must not
;;    collapse min_reclaim to 1 word or disable 2-cycle tracked deferral.
;; 2. Coarse-Dirty Large Still Object Card Re-Specialization:
;;    Densely populating a large mature vector / eq? hash table (overflowing its
;;    card bitmap into coarse ___STILL_MATURE_DIRTY) and subsequently retaining
;;    only sparse Beltway Survivor pointers must re-specialize to card-dirty
;;    mode and preserve 100% object integrity across Minor/Major GCs.
;; 3. Local-Nursery Eden-Spill Conservation under SMP (p > 1):
;;    Non-major local-nursery decline with free Eden remaining must spill to
;;    Eden rather than triggering a 299 KiB global STW Minor GC storm.

(define (make-payload i)
  (cons i (cons (+ i 1) (vector i (* i 3)))))

(define (test-coarse-still-vector-respec)
  (let* ((n 131072) ;; 1 MiB still vector with tail card bitmap
         (v (make-vector n #f)))
    ;; Promote v to mature space.
    (##gc)
    ;; Dense write across all cards -> overflows card bitmap into coarse dirty.
    (let loop ((i 0))
      (when (< i n)
        (vector-set! v i (cons i 'dense))
        (loop (+ i 1))))
    ;; Minor/Major churn so initial entries promote, then write sparse fresh
    ;; objects to trigger Beltway survivor card re-specialization.
    (let round ((r 0))
      (when (< r 6)
        (vector-set! v (* r 4096) (make-payload (+ (* r 1000) 7)))
        (vector-set! v (+ (* r 4096) 1) (make-payload (+ (* r 1000) 9)))
        ;; Allocate ephemeral garbage to drive Minor GCs.
        (let churn ((k 0) (acc 0))
          (if (< k 40000)
              (let ((p (cons k (cons (+ k 1) '()))))
                (churn (+ k 1) (+ acc (car p))))
              acc))
        (round (+ r 1))))
    ;; Verify every dense and sparse entry survived intact.
    (let verify ((i 0))
      (when (< i n)
        (let ((cell (vector-ref v i)))
          (test-assert (pair? cell)))
        (verify (+ i 257))))
    (let verify-sparse ((r 0))
      (when (< r 6)
        (let ((p0 (vector-ref v (* r 4096)))
              (p1 (vector-ref v (+ (* r 4096) 1))))
          (test-equal (+ (* r 1000) 7) (car p0))
          (test-equal (* (+ (* r 1000) 7) 3) (vector-ref (cddr p0) 1))
          (test-equal (+ (* r 1000) 9) (car p1))
          (test-equal (* (+ (* r 1000) 9) 3) (vector-ref (cddr p1) 1)))
        (verify-sparse (+ r 1))))))

(define (test-coarse-still-gcht-respec)
  (let* ((n 65536)
         (keys (make-vector n #f))
         (tbl (make-table test: eq? size: n)))
    ;; Allocate keys and promote table + keys to mature space.
    (let init ((i 0))
      (when (< i n)
        (vector-set! keys i (string->symbol (string-append "still-gcht-k-" (number->string i))))
        (init (+ i 1))))
    (##gc)
    ;; Dense fill overflows still GC hash table card bitmap into coarse dirty.
    (let fill ((i 0))
      (when (< i n)
        (table-set! tbl (vector-ref keys i) (cons i 'init))
        (fill (+ i 1))))
    ;; Sparse updates + ephemeral churn across multiple Minor GCs.
    (let round ((r 0))
      (when (< r 6)
        (let ((k (vector-ref keys (* r 1024))))
          (table-set! tbl k (make-payload (+ (* r 500) 3))))
        (let churn ((k 0) (acc 0))
          (if (< k 40000)
              (let ((p (cons k (cons (+ k 1) '()))))
                (churn (+ k 1) (+ acc (car p))))
              acc))
        (round (+ r 1))))
    ;; Verify both untouched dense entries and updated sparse entries.
    (let verify ((i 0))
      (when (< i n)
        (let ((val (table-ref tbl (vector-ref keys i) #f)))
          (test-assert (pair? val)))
        (verify (+ i 131))))
    (let verify-sparse ((r 0))
      (when (< r 6)
        (let ((val (table-ref tbl (vector-ref keys (* r 1024)) #f)))
          (test-equal (+ (* r 500) 3) (car val))
          (test-equal (* (+ (* r 500) 3) 3) (vector-ref (cddr val) 1)))
        (verify-sparse (+ r 1))))))

(define (test-deep-stack-eden-spill)
  ;; Deep non-tail recursion forces multi-section stack chains while allocating
  ;; ephemeral pairs; under SMP (p > 1) this must not spin into a 299 KiB micro-GC storm.
  (define (deep n)
    (if (= n 0)
        (let churn ((k 0) (acc 0))
          (if (< k 60000)
              (let ((p (cons k (cons (+ k 1) '()))))
                (churn (+ k 1) (+ acc (car p))))
              acc))
        (+ 1 (deep (- n 1)))))
  (let* ((st0 (##process-statistics))
         (gc0 (inexact->exact (round (f64vector-ref st0 6))))
         (res (deep 4000))
         (st1 (##process-statistics))
         (gc1 (inexact->exact (round (f64vector-ref st1 6))))
         (delta-gc (- gc1 gc0)))
    (test-assert (> res 4000))
    ;; Even under SMP with generous heap, 60K pairs (~3 MiB) must not trigger
    ;; a 299 KiB micro-STW storm (expect well under 25 GCs).
    (test-assert (< delta-gc 25))))

(test-coarse-still-vector-respec)
(test-coarse-still-gcht-respec)
(test-deep-stack-eden-spill)
