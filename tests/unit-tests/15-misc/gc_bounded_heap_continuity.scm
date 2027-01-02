(include "#.scm")

;;; Unit tests for:
;;;   1. Beltway Survivor (gc_gen == 2, gc_role == 7) -> Evacuated Mature
;;;      (gc_role == 5) pointer rewriting during MINOR_EVAC.
;;;   2. Rolling-window half-live allocation waves under bounded and unbounded
;;;      heaps (exercising FULL_COMPACT word-capacity conservation, Survivor
;;;      backing reserve, tight-cap sparse evacuation, and Tier 2 stack/promo
;;;      disjointness).

(define (make-pair-chain n tag)
  (let loop ((i 0) (acc '()))
    (if (fx< i n)
        (loop (fx+ i 1) (cons (cons tag i) acc))
        acc)))

(define (verify-pair-chain lst n tag)
  (let loop ((cur lst) (expected (fx- n 1)))
    (if (fx< expected 0)
        (null? cur)
        (and (pair? cur)
             (pair? (car cur))
             (fx= (caar cur) tag)
             (fx= (cdar cur) expected)
             (loop (cdr cur) (fx- expected 1))))))

;;; Test 1: Beltway Survivor -> Sparse Mature evacuation pointer rewrite.
;;; Build a sparse mature table (drop 7/8 of slots so surviving mature sections
;;; are queued for MINOR_EVAC), then allocate medium-lived objects referencing
;;; the surviving mature anchors so Survivor cohorts hold direct pointers into
;;; evacuated mature sections across MINOR_EVAC.
(let* ((n-mat 2400)
       (mat-table (make-vector n-mat #f)))
  (let loop ((i 0))
    (when (fx< i n-mat)
      (let ((v (make-vector 256 (fx+ i 100))))
        (vector-set! v 0 (cons 'anchor i))
        (vector-set! v 255 (list 'end i (fx* i 5)))
        (vector-set! mat-table i v))
      (loop (fx+ i 1))))
  ;; Promote mature table.
  (##gc)
  ;; Drop 7 of every 8 entries to create sparse mature sections eligible for MINOR_EVAC.
  (let loop ((i 0))
    (when (fx< i n-mat)
      (unless (fx= (fxand i 7) 0)
        (vector-set! mat-table i #f))
      (loop (fx+ i 1))))
  ;; Allocate medium-lived Survivor ring entries referencing every surviving mature anchor.
  (let* ((n-surv 300)
         (surv-ring (make-vector n-surv #f)))
    (let wave ((w 0))
      (when (fx< w 8)
        (let fill ((j 0))
          (when (fx< j n-surv)
            (let* ((mat-idx (fx* (fxmodulo j (fxquotient n-mat 8)) 8))
                   (anchor (vector-ref mat-table mat-idx))
                   (box (make-vector 64 anchor)))
              (vector-set! box 0 (cons w j))
              (vector-set! box 1 anchor)
              (vector-set! surv-ring j box))
            (fill (fx+ j 1))))
        ;; Allocate enough short-lived churn to trigger natural Minor / Evac GCs.
        (let churn ((k 0) (acc 0))
          (when (fx< k 1500)
            (let ((tmp (make-vector 128 k)))
              (churn (fx+ k 1) (fx+ acc (vector-ref tmp 0))))))
        ;; Verify all Survivor->Mature pointers remain intact after each wave.
        (let chk ((j 0))
          (when (fx< j n-surv)
            (let* ((mat-idx (fx* (fxmodulo j (fxquotient n-mat 8)) 8))
                   (box (vector-ref surv-ring j))
                   (anchor (vector-ref box 1)))
              (test-equal w (car (vector-ref box 0)))
              (test-equal j (cdr (vector-ref box 0)))
              (test-equal (cons 'anchor mat-idx) (vector-ref anchor 0))
              (test-equal (list 'end mat-idx (fx* mat-idx 5)) (vector-ref anchor 255)))
            (chk (fx+ j 1))))
        (wave (fx+ w 1))))))

;;; Test 2: Rolling half-live allocation waves (perm9-like lifetime profile).
;;; Keeps two active cohorts at a time, replacing the older cohort each wave,
;;; exercising Immix hole reuse, Survivor backing reserve, and compaction.
(let ((prev (make-pair-chain 40000 0)))
  (let wave ((w 1))
    (when (fx<= w 10)
      (let ((cur (make-pair-chain 40000 w)))
        (test-assert (verify-pair-chain prev 40000 (fx- w 1)))
        (test-assert (verify-pair-chain cur 40000 w))
        (set! prev cur))
      (wave (fx+ w 1))))
  (test-assert (verify-pair-chain prev 40000 10)))

;;; Test 3: Multi-thread concurrent rolling retention under SMP.
(let* ((n-threads 4)
       (threads
         (let mk ((t 0) (acc '()))
           (if (fx< t n-threads)
               (mk (fx+ t 1)
                   (cons
                     (thread-start!
                       (make-thread
                         (lambda ()
                           (let ((keep (make-pair-chain 12000 (fx+ t 100))))
                             (let iter ((r 0))
                               (when (fx< r 4)
                                 (let ((cur (make-pair-chain 12000 (fx+ (fx* r 10) t))))
                                   (unless (verify-pair-chain cur 12000 (fx+ (fx* r 10) t))
                                     (error "thread chain mismatch"))
                                   (set! keep cur))
                                 (iter (fx+ r 1))))
                             (verify-pair-chain keep 12000 (fx+ 30 t))))))
                     acc))
               acc))))
  (for-each (lambda (th) (test-assert (thread-join! th))) threads))
