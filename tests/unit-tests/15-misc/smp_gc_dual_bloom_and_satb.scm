(include "#.scm")

;; Verify STW-frozen Address-Only Dual Bloom Pre-Filter (mature-block Bloom +
;; mature-still Bloom) & Negative SATB Memoization across 4 SMP cores:
;; 1. Zero false negatives on snapshotted mature movable vectors & mature still
;;    objects (large u8vectors/vectors allocated as ___STILL) when overwritten
;;    during active Concurrent SATB Major GC marking.
;; 2. Heavy cross-core young nursery churn + permanent symbols interleaved with
;;    mature SATB overwrites must never corrupt snapshotted reachability.

(define (make-still-vec tag)
  ;; > ___MSECTION_BIGGEST words forces ___STILL allocation.
  (let ((v (make-vector 2048 tag)))
    (vector-set! v 0 (cons tag 'still-sentinel))
    v))

(define (make-mature-movable tag)
  (let ((v (make-vector 32 tag)))
    (vector-set! v 0 (cons tag 'movable-sentinel))
    v))

(define (test-dual-bloom-zero-false-negatives)
  (let* ((n-holders 64)
         (mov-holders (make-vector n-holders #f))
         (still-holders (make-vector n-holders #f))
         (survivors (make-vector (* 2 n-holders) #f)))
    ;; Populate mature movable and mature still objects and promote them.
    (let loop ((i 0))
      (when (< i n-holders)
        (vector-set! mov-holders i (make-mature-movable i))
        (vector-set! still-holders i (make-still-vec i))
        (loop (+ i 1))))
    (##gc)

    ;; Spawn 4 concurrent threads: 2 threads churn young nurseries & overwrite
    ;; permanent symbols; 2 threads overwrite snapshotted mature movable & still
    ;; pointers while retaining a detached weak-free check or relocating them
    ;; across concurrent SATB cycles.
    (let ((threads
           (map
            (lambda (tid)
              (thread-start!
               (make-thread
                (lambda ()
                  (let loop ((iter 0))
                    (when (< iter 400)
                      ;; Heavy young churn (exercises Bloom negative rejection +
                      ;; negative SATB memoization).
                      (let ((y (make-vector 512 iter)))
                        (vector-set! y 0 'perm-symbol-alpha)
                        (vector-set! y 1 'perm-symbol-beta))
                      (let ((idx (modulo (+ iter (* tid 17)) n-holders)))
                        ;; Overwrite mature movable holder with fresh young obj,
                        ;; then restore into survivors so SATB must keep old alive.
                        (let ((old-m (vector-ref mov-holders idx))
                              (old-s (vector-ref still-holders idx)))
                          (vector-set! mov-holders idx (make-mature-movable idx))
                          (vector-set! still-holders idx (make-still-vec idx))
                          (vector-set! survivors idx old-m)
                          (vector-set! survivors (+ n-holders idx) old-s)))
                      (loop (+ iter 1)))))
                (list 'bloom-worker tid))))
            '(0 1 2 3))))
      (for-each thread-join! threads))

    ;; Force a final GC and verify every retained movable & still object is intact.
    (##gc)
    (let loop ((i 0))
      (when (< i n-holders)
        (let ((m (vector-ref survivors i))
              (s (vector-ref survivors (+ n-holders i))))
          (test-equal 'movable-sentinel (cdr (vector-ref m 0)))
          (test-equal 'still-sentinel (cdr (vector-ref s 0))))
        (loop (+ i 1))))))

(test-dual-bloom-zero-false-negatives)
