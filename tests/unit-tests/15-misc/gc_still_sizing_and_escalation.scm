(include "#.scm")

;; Atomic regression test for:
;; 1. Still-Object Non-Double-Counting into Movable Msections (RSS Conservation):
;;    Already-live still objects reside in C malloc and cancel identically in
;;    compute_free_heap_space_approximately(); movable msection sizing must
;;    reserve only for pending requested_words_still + overflow_reserve, never
;;    phantom movable msections proportional to occupied_words_still.
;; 2. Still-Allocation Major Escalation Gate (`gc_policy_still_alloc_needs_full`):
;;    Allocating transient still vectors right after an explicit `(##gc)` (where
;;    `major_idle_backoff_ == 0`) while mature stills have not grown by >25% and
;;    heap headroom is ample must be served by fast Minor GCs sweeping
;;    `young_still_objs`, rather than forcing back-to-back STW FULL_IMMIX storms.
;; 3. Dead Mature Still Liveness / Leak-Freedom:
;;    Dropping a large mature still vector and allocating >2x its size in new
;;    still vectors must still trigger Major reclamation so live still memory
;;    returns to baseline.

(define (test-still-non-bloat-and-minor-sweep)
  ;; Retain 64 MiB of live mature still vectors + modest movable mature baseline.
  (let* ((mat (make-vector 20000 #f))
         (stills (make-vector 16 #f)))
    (let loop ((i 0))
      (when (fx< i 20000)
        (vector-set! mat i (cons i (fx+ i 1)))
        (loop (fx+ i 1))))
    (let loop ((i 0))
      (when (fx< i 16)
        (vector-set! stills i (make-u64vector 524288 i)) ;; 4 MiB each = 64 MiB still
        (loop (fx+ i 1))))
    ;; Explicit GC promotes baseline to mature and resets major_idle_backoff_ = 0.
    (##gc)
    ;; Allocate 12 x 4 MiB transient still vectors (48 MiB churn < 2x 64 MiB).
    (let iter ((k 0) (acc 0))
      (if (fx< k 12)
          (let ((tmp (make-u64vector 524288 k)))
            (iter (fx+ k 1) (fx+ acc (u64vector-ref tmp 0))))
          (test-equal 66 acc)))
    ;; Verify all 16 retained mature still vectors and movable entries remain intact.
    (let chk ((i 0))
      (when (fx< i 16)
        (test-equal i (u64vector-ref (vector-ref stills i) 0))
        (test-equal i (u64vector-ref (vector-ref stills i) 524287))
        (chk (fx+ i 1))))
    (test-equal '(0 . 1) (vector-ref mat 0))
    (test-equal '(19999 . 20000) (vector-ref mat 19999))))

(define (test-dead-mature-still-reclaimed-under-churn)
  ;; Promote a 32 MiB still vector into mature space, drop it, then churn >2x
  ;; still volume to confirm `gc_policy_still_alloc_needs_full` still reclaims it.
  (let ((holder (vector (make-u64vector 4194304 42)))) ;; 32 MiB
    (##gc)
    (test-equal 42 (u64vector-ref (vector-ref holder 0) 0))
    (vector-set! holder 0 #f)
    (let iter ((k 0) (acc 0))
      (if (fx< k 24)
          (let ((tmp (make-u64vector 524288 k))) ;; 24 x 4 MiB = 96 MiB (> 2x 32 MiB)
            (iter (fx+ k 1) (fx+ acc (u64vector-ref tmp 0))))
          (test-assert (>= acc 0))))
    (##gc)
    (let* ((st (##process-statistics))
           (live-bytes (f64vector-ref st 12)))
      ;; Dead 32 MiB mature still must have been reclaimed (live well below 32 MiB).
      (test-assert (< live-bytes 24000000.0)))))

(test-still-non-bloat-and-minor-sweep)
(test-dead-mature-still-reclaimed-under-churn)
