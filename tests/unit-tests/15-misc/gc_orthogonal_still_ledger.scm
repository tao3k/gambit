(include "#.scm")

;;; Orthogonal still-object ledger regression test:
;;;   1. Exact (non-double-counted) and strictly monotonic allocation byte
;;;      accounting across deferred, immediate VM-charged, and GC-triggering
;;;      still allocations and subsequent reclamations.
;;;   2. Immediate post-sweep `latest_gc_still` update and pure-demand
;;;      `resize_heap` sizing (pending `requested_words_still` never pollutes
;;;      post-GC live still statistics).
;;;   3. Interleaved movable msection fills and still bursts without phantom
;;;      free-space drift.

(define *retained-mature-still* #f)

(define (stats-bytes-allocated st) (f64vector-ref st 7))
(define (stats-self-alloc-delta st) (f64vector-ref st 9))
(define (stats-latest-gc-live st) (f64vector-ref st 17))
(define (stats-latest-gc-movable st) (f64vector-ref st 18))
(define (stats-latest-gc-still st) (f64vector-ref st 19))

;; 1. Exact single-charge and strict monotonicity across Minor & Full GCs
(define (test-monotonic-still-bytes-allocated!)
  ;; Pre-size nursery headroom so a 256 KiB still vector takes the fast
  ;; no-GC VM-charge path first, then dies in GC.
  (let ((warm (make-u8vector 1048576 1)))
    (set! *retained-mature-still* warm)
    (##gc)
    (set! *retained-mature-still* #f)
    (##gc))
  (let* ((st0 (##process-statistics))
         (ba0 (stats-bytes-allocated st0))
         (buf (make-u8vector 262144 42))
         (st1 (##process-statistics))
         (ba1 (stats-bytes-allocated st1))
         (delta (- ba1 ba0)))
    (test-eqv (u8vector-ref buf 0) 42)
    (test-eqv (u8vector-ref buf 262143) 42)
    (test-assert (> (stats-self-alloc-delta st0) 0.0))
    (test-assert (> (stats-self-alloc-delta st1) 0.0))
    ;; Must charge ~256 KiB once (never 2x >= 512 KiB).
    (test-assert (>= delta 262144.0))
    (test-assert (< delta 300000.0))
    ;; Drop `buf` and run GC: cumulative bytes_allocated must never go backwards.
    (set! buf #f)
    (##gc)
    (let* ((st2 (##process-statistics))
           (ba2 (stats-bytes-allocated st2)))
      (test-assert (> (stats-self-alloc-delta st2) 0.0))
      (test-assert (>= ba2 ba1)))))

;; 2. Immediate Round-1 post-sweep confirmation & pure-demand resize_heap
(define (test-post-sweep-still-refresh-and-pure-demand!)
  (##gc)
  (let ((base-still (stats-latest-gc-still (##process-statistics))))
    ;; Promote a 4 MiB still bytevector into Mature still_objs_.
    (set! *retained-mature-still* (make-u8vector 4194304 9))
    (##gc)
    (let ((peak-still (stats-latest-gc-still (##process-statistics))))
      (test-assert (>= (- peak-still base-still) 4194304.0))
      ;; Release the 4 MiB mature still and allocate a 16 MiB still vector that
      ;; exceeds free_heap_space, forcing `___garbage_collect(requested_words_still)`
      ;; (`nb_gcs` increments while `requested_words_still == ~2M words`).
      (set! *retained-mature-still* #f)
      (let* ((gcs-before (f64vector-ref (##process-statistics) 6))
             (fresh (make-u8vector 16777216 7))
             (st-after-req (##process-statistics))
             (gcs-after (f64vector-ref st-after-req 6))
             (still-after-req (stats-latest-gc-still st-after-req)))
        (test-eqv (u8vector-ref fresh 16777215) 7)
        (test-assert (> gcs-after gcs-before))
        ;; Pure-demand resize_heap: the pending 16 MiB `requested_words_still`
        ;; must NEVER be baked into `latest_gc_still` (whether Minor or Full GC ran).
        (test-assert (<= still-after-req (+ peak-still 262144.0)))
        (set! fresh #f)
        ;; Single Full GC round must reclaim both and refresh occupied_words_still_ on Round 1.
        (##gc)
        (let ((final-st (##process-statistics)))
          (test-assert (< (- (stats-latest-gc-still final-st) base-still) 262144.0))
          (test-assert (< (abs (- (stats-latest-gc-live final-st)
                                  (+ (stats-latest-gc-movable final-st)
                                     (stats-latest-gc-still final-st))))
                          16.0)))))))

;; 3. Mixed deferred / VM-charged / GC-triggering still + movable churn
(define (test-mixed-still-and-msection-cycling!)
  (let loop ((round 0)
             (prev-ba (stats-bytes-allocated (##process-statistics)))
             (survivors '()))
    (if (fx< round 16)
        (let ((small1 (make-u8vector 1024 (fxmodulo round 251)))
              (small2 (make-string 600 #\a))
              (med    (make-vector 9000 round))
              (big    (make-u8vector 393216 (fxmodulo (fx+ round 13) 251))))
          ;; Churn movable nursery objects alongside still allocations.
          (let mloop ((i 0) (acc 0))
            (if (fx< i 15000)
                (mloop (fx+ i 1) (fx+ acc (car (cons i round))))
                (begin
                  (test-eqv (u8vector-ref small1 1023) (fxmodulo round 251))
                  (test-eqv (string-length small2) 600)
                  (test-eqv (vector-ref med 8999) round)
                  (test-eqv (u8vector-ref big 393215) (fxmodulo (fx+ round 13) 251))
                  (let* ((st (##process-statistics))
                         (ba (stats-bytes-allocated st)))
                    (test-assert (> (stats-self-alloc-delta st) 0.0))
                    (test-assert (>= ba prev-ba))
                    (loop (fx+ round 1)
                          ba
                          (if (fx= (fxmodulo round 4) 0)
                              (cons med survivors)
                              survivors)))))))
        (begin
          (##gc)
          (for-each
           (lambda (v)
             (test-eqv (vector-length v) 9000)
             (test-eqv (vector-ref v 0) (vector-ref v 8999)))
           survivors)))))

(test-monotonic-still-bytes-allocated!)
(test-post-sweep-still-refresh-and-pure-demand!)
(test-mixed-still-and-msection-cycling!)
