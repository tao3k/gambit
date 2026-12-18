(include "#.scm")

;;; Unit tests for generational Minor vs Full GC semantics:
;;; - Weak hash tables (weak-keys, weak-values, weak-both) across Minor & Full GC
;;; - Wills with young vs mature testators across Minor & Full GC
;;; - Live mature heap stability under sustained nursery churn

(define (churn-nursery! rounds)
  (let loop ((i 0) (acc 0))
    (if (fx< i rounds)
        (let ((v (vector i (cons i (fx+ i 1)) (make-vector 8 i))))
          (loop (fx+ i 1) (fx+ acc (vector-ref v 0))))
        acc)))

;; 1. Weak tables: dead YOUNG entries reclaimed on Minor GC; live mature entries
;;    survive; dead MATURE entries reclaimed on explicit Full GC.
(let* ((wk-tbl (make-table test: eq? weak-keys: #t))
       (wv-tbl (make-table test: eq? weak-values: #t))
       (wb-tbl (make-table test: eq? weak-keys: #t weak-values: #t))
       (live-m-key (list 'live-mature-key))
       (live-m-val (list 'live-mature-val))
       (drop-m-key-box (box (list 'drop-mature-key)))
       (drop-m-val-box (box (list 'drop-mature-val))))
  (table-set! wk-tbl live-m-key 'keep-k)
  (table-set! wk-tbl (unbox drop-m-key-box) 'drop-k)
  (table-set! wv-tbl 'live-v live-m-val)
  (table-set! wv-tbl 'drop-v (unbox drop-m-val-box))
  (table-set! wb-tbl live-m-key live-m-val)
  (table-set! wb-tbl (unbox drop-m-key-box) (unbox drop-m-val-box))

  ;; Promote all tables and mature entries.
  (##gc)

  ;; Insert unreachable YOUNG weak keys/values into mature weak tables.
  (let loop ((i 0))
    (when (fx< i 64)
      (table-set! wk-tbl (list 'ephemeral-yk i) i)
      (table-set! wv-tbl i (list 'ephemeral-yv i))
      (table-set! wb-tbl (list 'ephemeral-bk i) (list 'ephemeral-bv i))
      (loop (fx+ i 1))))

  ;; Trigger Minor GCs via nursery allocation (no explicit ##gc).
  (churn-nursery! 40000)

  ;; Live mature entries must survive intact.
  (test-eqv 'keep-k (table-ref wk-tbl live-m-key #f))
  (test-assert (eq? live-m-val (table-ref wv-tbl 'live-v #f)))
  (test-assert (eq? live-m-val (table-ref wb-tbl live-m-key #f)))
  ;; Unreachable young weak entries must have been collected by Minor GC.
  (test-assert (fx<= (table-length wk-tbl) 2))
  (test-assert (fx<= (table-length wv-tbl) 2))
  (test-assert (fx<= (table-length wb-tbl) 2))

  ;; Now drop strong references to mature keys/values and run explicit Full GC.
  (set-box! drop-m-key-box #f)
  (set-box! drop-m-val-box #f)
  (##gc)

  (test-eqv 1 (table-length wk-tbl))
  (test-eqv 1 (table-length wv-tbl))
  (test-eqv 1 (table-length wb-tbl))
  (test-eqv 'keep-k (table-ref wk-tbl live-m-key #f))
  (test-assert (eq? live-m-val (table-ref wv-tbl 'live-v #f))))

;; 2. Wills: young dead testator executes during Minor GC; mature dead testator
;;    executes on explicit Full GC.
(let ((young-fired (box 0))
      (mature-fired (box 0))
      (mature-testator-box (box (list 'mature-testator))))
  (make-will (unbox mature-testator-box)
             (lambda (obj)
               (set-box! mature-fired (fx+ (unbox mature-fired) 1))))
  ;; Promote mature testator & will.
  (##gc)
  (test-eqv 0 (unbox mature-fired))

  ;; Register wills on short-lived YOUNG testators.
  (let loop ((i 0))
    (when (fx< i 16)
      (make-will (list 'young-testator i)
                 (lambda (obj)
                   (set-box! young-fired (fx+ (unbox young-fired) 1))))
      (loop (fx+ i 1))))

  ;; Trigger Minor GCs and yield so GC finalizer thread runs executable wills.
  (churn-nursery! 40000)
  (thread-sleep! 0.05)
  (test-assert (fx> (unbox young-fired) 0))
  (test-eqv 0 (unbox mature-fired))

  ;; Drop mature testator and trigger Full GC.
  (set-box! mature-testator-box #f)
  (##gc)
  (thread-sleep! 0.05)
  (test-eqv 1 (unbox mature-fired)))

;; 3. Large mature live set preserved across sustained nursery churn (verifying
;;    automatic Minor GCs keep mature working set intact and fast).
(let* ((n-blocks 256)
       (mature-root (make-vector n-blocks #f)))
  (let loop ((i 0))
    (when (fx< i n-blocks)
      (let ((blk (make-vector 128 i)))
        (vector-set! blk 0 (cons 'blk-id i))
        (vector-set! mature-root i blk))
      (loop (fx+ i 1))))
  (##gc)

  (let ((gc-before (f64vector-ref (##process-statistics) 6)))
    (churn-nursery! 80000)
    (let ((gc-after (f64vector-ref (##process-statistics) 6)))
      (test-assert (> gc-after gc-before))))

  (let loop ((i 0))
    (when (fx< i n-blocks)
      (let ((blk (vector-ref mature-root i)))
        (test-equal (cons 'blk-id i) (vector-ref blk 0))
        (test-eqv i (vector-ref blk 127)))
      (loop (fx+ i 1)))))
