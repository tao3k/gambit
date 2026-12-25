(include "#.scm")

;;; Unit tests for the adaptive 2-step Survivor band (gc_gen == 2) seams:
;;; 1. Cyclic medium-lived sliding-window allocations activating State 1.
;;; 2. Mature movable container -> Survivor card retention across Minor GCs
;;;    and Immix hole reuse.
;;; 3. Large still (> 256 words) vectors and weak/strong eq? hash tables
;;;    retaining pointers to Survivor objects across Minor, Concurrent SATB,
;;;    and Full Immix (##gc) cycles.
;;; 4. In-place vector-shrink! on Survivor objects (___MOVABLE0 filler).
;;; 5. Mature wills with Survivor testators.
;;; 6. Multi-threaded concurrent allocation + remembered-set mutation.

(define (make-medium-batch tag count)
  (let ((v (make-vector count #f)))
    (let loop ((i 0))
      (when (fx< i count)
        (vector-set! v i (list tag i (cons (fx+ tag i) (fx* i 3))))
        (loop (fx+ i 1))))
    v))

(define (verify-medium-batch v tag)
  (let ((n (vector-length v)))
    (let loop ((i 0))
      (if (fx< i n)
          (let ((e (vector-ref v i)))
            (and (pair? e)
                 (eqv? (car e) tag)
                 (eqv? (cadr e) i)
                 (let ((p (caddr e)))
                   (and (pair? p)
                        (eqv? (car p) (fx+ tag i))
                        (eqv? (cdr p) (fx* i 3))))
                 (loop (fx+ i 1))))
          #t))))

(define (churn-young! rounds)
  (let loop ((i 0) (acc 0))
    (if (fx< i rounds)
        (let ((x (cons i (make-vector 8 i))))
          (loop (fx+ i 1) (fx+ acc (car x))))
        acc)))

;; 1. Activate State 1 (high Eden survival >= 1 MiB & >= 25%) via a sliding
;;    window of medium-lived batches, exercising Survivor-to-Mature promotion
;;    and dying-Survivor reclamation alongside Mature->Survivor pointers.
(let* ((mature-anchor (make-vector 32 #f))
       (still-anchor (make-vector 512 #f))
       (weak-ht (make-table test: eq? weak-keys: #t weak-values: #t))
       (strong-ht (make-table test: eq?))
       (weak-vals (make-vector 16 #f))
       (will-fired 0)
       (on-will (lambda (obj) (set! will-fired (fx+ will-fired 1))))
       (wills '())
       (testator-box (box #f))
       (shrink-targets (make-vector 16 #f)))

  ;; Promote mature-anchor and still-anchor into Mature first.
  (##gc)

  ;; Run 5 sliding-window waves of > 1.5 MiB live batches each.
  (let ((prev-batch #f))
    (let wave ((w 1))
      (when (fx<= w 5)
        (let* ((batch (make-medium-batch (fx* w 1000) 24000))
               ;; Fresh still (> 256 words) allocated young and promoted with
               ;; direct references to batch (tests free_unmarked_still_objs).
               (young-still (make-vector 320 #f))
               ;; Survivor-candidate shrinkable vector.
               (sh (make-vector 64 (cons 'sh w)))
               ;; Strongly retained value for weak-keys + weak-values table.
               (wk-val (cons 'wk w)))

          (vector-set! weak-vals w wk-val)
          (vector-set! young-still 0 batch)
          (vector-set! young-still 319 (vector-ref batch 0))
          (vector-set! mature-anchor (fxmodulo w 32) (cons w batch))
          (vector-set! still-anchor (fxmodulo (fx* w 17) 512) batch)
          (vector-set! still-anchor (fx+ 256 (fxmodulo w 256)) young-still)
          (vector-set! shrink-targets (fxmodulo w 16) sh)

          ;; Populate strong and weak eq? tables (backing vector grows to ___STILL).
          (let populate ((k 0))
            (when (fx< k 200)
              (let ((elem (vector-ref batch k)))
                (table-set! weak-ht elem wk-val)
                (table-set! strong-ht elem (cons 'st w)))
              (populate (fx+ k 1))))

          ;; Register a mature will referencing a Survivor-candidate testator
          ;; held via testator-box across Minor GC #1 (without capturing it in on-will).
          (set-box! testator-box (list 'will-testator w (make-vector 6 w)))
          (set! wills (cons (make-will (unbox testator-box) on-will) wills))

          ;; Force a Minor GC so batch/sh/testator enter Survivor (State 1).
          (churn-young! 15000)

          ;; Shrink the Survivor vector in-place (tests ___MOVABLE0 filler).
          (vector-shrink! sh (fx+ 4 (fxmodulo w 19)))
          (vector-set! sh 0 (list 'shrunk-surv w))

          ;; Release Survivor testator so it dies in Survivor/Mature.
          (set-box! testator-box #f)

          ;; Force a second Minor GC (Survivor -> Mature + Mature->Survivor cards).
          (churn-young! 15000)

          ;; Verify all live structures survived intact.
          (test-assert (verify-medium-batch batch (fx* w 1000)))
          (test-equal (list 'shrunk-surv w) (vector-ref sh 0))
          (test-eqv (fx+ 4 (fxmodulo w 19)) (vector-length sh))
          (test-equal (cons 'st w) (table-ref strong-ht (vector-ref batch 0) #f))
          (test-equal (cons 'wk w) (table-ref weak-ht (vector-ref batch 0) #f))
          (test-assert (eq? batch (vector-ref young-still 0)))
          (test-assert (eq? (vector-ref batch 0) (vector-ref young-still 319)))
          (when prev-batch
            (test-assert (verify-medium-batch prev-batch (fx* (fx- w 1) 1000))))

          ;; Drop reference to testator (keep batch as prev-batch for 1 more wave).
          (set! prev-batch batch))
        (wave (fx+ w 1)))))

  ;; Verify explicit (##gc) (FULL_IMMIX with Survivor headroom pre-expansion).
  (##gc)
  (##gc)

  ;; Verify all retained mature anchors and shrunk vectors after Full Immix GC.
  (let check-anchors ((w 1))
    (when (fx<= w 5)
      (let ((entry (vector-ref mature-anchor (fxmodulo w 32))))
        (test-assert (pair? entry))
        (test-eqv w (car entry))
        (test-assert (verify-medium-batch (cdr entry) (fx* w 1000))))
      (let ((sh (vector-ref shrink-targets (fxmodulo w 16))))
        (test-equal (list 'shrunk-surv w) (vector-ref sh 0)))
      (check-anchors (fx+ w 1))))

  ;; Clear mature anchors and verify wills fire cleanly once testators die.
  (vector-fill! mature-anchor #f)
  (vector-fill! still-anchor #f)
  (##gc)
  (##gc)
  (thread-sleep! 0.05)
  (test-assert (fx= (length wills) 5))
  (test-assert (fx>= will-fired 1)))

;; 2. Multi-threaded parallel medium-lived allocation + remembered-set mutation
;;    across Concurrent SATB Major and Adaptive Survivor Minor GCs.
(let* ((n-threads 4)
       (shared (make-vector n-threads #f))
       (threads
        (let loop ((tid 0) (acc '()))
          (if (fx< tid n-threads)
              (let ((t (make-thread
                        (lambda ()
                          (let ((local-mature (make-vector 16 #f)))
                            (let iter ((r 1))
                              (when (fx<= r 3)
                                (let ((b (make-medium-batch (fx+ (fx* tid 10000) r) 8000)))
                                  (vector-set! local-mature (fxmodulo r 16) b)
                                  (vector-set! shared tid b)
                                  (churn-young! 8000)
                                  (unless (verify-medium-batch b (fx+ (fx* tid 10000) r))
                                    (error "survivor batch corrupted" tid r)))
                                (iter (fx+ r 1)))))
                          'ok))))
                (thread-start! t)
                (loop (fx+ tid 1) (cons t acc)))
              acc))))
  (for-each (lambda (t) (test-equal 'ok (thread-join! t))) threads)
  (##gc))
