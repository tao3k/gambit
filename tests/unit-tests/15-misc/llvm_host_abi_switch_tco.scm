(include "#.scm")

;;; Stress test for multi-host C switch dispatch (without GNU label values)
;;; and multi-parameter preserve_none + musttail host-procedure calling
;;; conventions:
;;;   1. Deep 4-way mutual tail recursion with 4 live arguments (R1..R4)
;;;      verifying O(1) C stack usage across 2,000,000 cross-host hops.
;;;   2. Indirect closure table dispatch exercising ___EXIT_HOST() and
;;;      ___BEGIN_SW integer switch indexes for both fixed-arity and
;;;      variable-arity (#!optional / rest) procedures.
;;;   3. Unboxed flonum temporaries (___D_F64) mixed with heap allocation
;;;      and explicit GC boundaries across host parameters.
;;;   4. Multi-shot call/cc continuation capture and resume across
;;;      register-pinned host frames.

(declare (standard-bindings) (extended-bindings))

(define (make-opaque-box v)
  (let ((cell (vector v)))
    (vector-ref cell 0)))

(define hop-table (make-vector 4 #f))

(define (hop-a n a b c)
  (if (fx<= n 0)
      (list a b c)
      ((vector-ref hop-table 1)
       (fx- n 1)
       (fx+ a 1)
       (fxwrap+ b a)
       (fxxor c 3))))

(define (hop-b n a b c)
  (if (fx<= n 0)
      (list a b c)
      ((vector-ref hop-table 2)
       (fx- n 1)
       (fx+ a 2)
       (fxwrap+ b 5)
       (fxxor c a))))

(define (hop-c n a b c)
  (if (fx<= n 0)
      (list a b c)
      ((vector-ref hop-table 3)
       (fx- n 1)
       (fx- a 1)
       (fxwrap+ b c)
       (fxwrap+ c 7))))

(define (hop-d n a b c)
  (if (fx<= n 0)
      (list a b c)
      ((vector-ref hop-table 0)
       (fx- n 1)
       (fx+ a 2)
       (fxwrap- b 3)
       (fxxor c b))))

(vector-set! hop-table 0 (make-opaque-box hop-a))
(vector-set! hop-table 1 (make-opaque-box hop-b))
(vector-set! hop-table 2 (make-opaque-box hop-c))
(vector-set! hop-table 3 (make-opaque-box hop-d))

;; 2,000,000 cross-host tail calls (= 500,000 full 4-cycles; net delta on a
;; per 4-cycle is +1 +2 -1 +2 = +4 -> final a = 2,000,000).
(let ((res ((vector-ref hop-table 0) 2000000 0 11 29)))
  (test-eqv 2000000 (car res))
  (test-assert (fixnum? (cadr res)))
  (test-assert (fixnum? (caddr res))))

;; Variable-arity and optional-argument host entries via indirect calls
(define (vararg-accum base #!optional (scale 2) . rest)
  (let loop ((xs rest) (acc (fx* base scale)))
    (if (null? xs)
        acc
        (loop (cdr xs) (fx+ acc (car xs))))))

(let ((fn (make-opaque-box vararg-accum)))
  (test-eqv 14 (fn 7))
  (test-eqv 21 (fn 7 3))
  (test-eqv 31 (fn 7 3 1 2 3 4)))

;; Unboxed flonum locals (___D_F64) + allocation + GC synchronization
(define (flonum-and-gc-step iters seed)
  (let loop ((i 0)
             (acc (exact->inexact seed))
             (keep (list seed)))
    (if (fx>= i iters)
        (cons (inexact->exact (flround acc)) (length keep))
        (let* ((x (fl+ (fl* acc 0.5) (fl* (exact->inexact i) 1.25)))
               (y (fl+ x (flsqrt (fl+ (fl* x x) 1.0))))
               (next-keep (if (fx= (fxmodulo i 250) 0)
                              (begin
                                (##gc)
                                (cons i keep))
                              keep)))
          (loop (fx+ i 1) (fl* y 0.5) next-keep)))))

(let ((r (flonum-and-gc-step 1000 4)))
  (test-assert (integer? (car r)))
  (test-eqv 5 (cdr r)))

;; Multi-shot call/cc capture and re-entry across multi-host frames
(define (continuation-multi-shot-sum)
  (let ((saved-k #f)
        (shots 0)
        (anchor (vector 10 20 30)))
    (let ((v (+ 100
                (call/cc
                 (lambda (k)
                   (set! saved-k k)
                   1))
                (vector-ref anchor 1))))
      (##gc)
      (if (fx< shots 3)
          (begin
            (set! shots (fx+ shots 1))
            (saved-k (fx* shots 10)))
          (list v shots (vector-ref anchor 2))))))

(test-equal '(150 3 30) (continuation-multi-shot-sum))
