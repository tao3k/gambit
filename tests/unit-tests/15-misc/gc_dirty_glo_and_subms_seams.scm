(include "#.scm")

;;; Unit tests for Generational GC dirty-global remembered set, Beltway
;;; Survivor global retention, Minor-first large-still admission, and
;;; zero-will / zero-weak-table STW phase bypasses.

(define *dg-slot-a* #f)
(define *dg-slot-b* #f)
(define *dg-still*  #f)

(define (make-mature-anchor count)
  (let ((v (make-vector count #f)))
    (let loop ((i 0))
      (when (fx< i count)
        (vector-set! v i (make-vector 32 i))
        (loop (fx+ i 1))))
    v))

(define (young-churn! rounds)
  (let loop ((i 0) (acc 0))
    (if (fx< i rounds)
        (let ((p (cons i (make-vector 8 i))))
          (loop (fx+ i 1) (fx+ acc (car p))))
        acc)))

;; 1. Establish Tier 2 Generational Mature baseline.
(define *dg-anchor* (make-mature-anchor 4096))
(##gc)
(##gc)

;; 2. Direct global stores of young movable and young still objects,
;;    followed by multi-Minor retention without re-mutating the globals
;;    (exercising Beltway Survivor glo_retained_ carryover).
(set! *dg-slot-a* (list 'alpha (cons 101 202) (make-vector 6 77)))
(set! *dg-still*  (make-vector 2048 'young-still-payload))
(vector-set! *dg-still* 1024 (cons 'nested-young 999))

(let loop ((r 0))
  (when (fx< r 6)
    ;; Mutate only *dg-slot-b* on even rounds; *dg-slot-a* and *dg-still*
    ;; remain untouched across all 6 Minor GC cycles.
    (when (fx= (fxand r 1) 0)
      (set! *dg-slot-b* (cons r (list 'beta (fx* r 17)))))
    (young-churn! 35000)
    (test-equal 'alpha (car *dg-slot-a*))
    (test-equal (cons 101 202) (cadr *dg-slot-a*))
    (test-eqv 77 (vector-ref (caddr *dg-slot-a*) 5))
    (test-eqv 'young-still-payload (vector-ref *dg-still* 0))
    (test-equal (cons 'nested-young 999) (vector-ref *dg-still* 1024))
    (loop (fx+ r 1))))

;; 3. Dynamic global mutation via eval/set! (___GLOBALVARSET) and > 64 distinct
;;    dirty globals exercising gc_glo_hints_ overflow fallback and self-healing.
(let ((syms (let mk ((i 0))
              (if (fx< i 90)
                  (cons (string->symbol (string-append "*dg-ovf-" (number->string i) "*"))
                        (mk (fx+ i 1)))
                  '()))))
  (for-each (lambda (s) (eval `(define ,s #f))) syms)
  (##gc)
  (let loop-s ((xs syms) (idx 0))
    (when (pair? xs)
      (##global-var-set! (##make-global-var (car xs)) (cons 'ovf idx))
      (loop-s (cdr xs) (fx+ idx 1))))
  ;; Minor GC #1 drains via overflow fallback; Minor GC #2 recovers O(dirty_glos).
  (young-churn! 40000)
  (young-churn! 40000)
  (let verify-s ((xs syms) (idx 0))
    (when (pair? xs)
      (test-equal (cons 'ovf idx)
                  (##global-var-ref (##make-global-var (car xs))))
      (verify-s (cdr xs) (fx+ idx 1)))))

;; 4. Minor-first large-still admission + zero-will -> active-will + weak table transition.
(let ((large-stills (make-vector 16 #f)))
  (let alloc-loop ((i 0))
    (when (fx< i 16)
      (let ((sv (make-vector 8192 i)))
        (vector-set! sv 0 (cons 'still-head i))
        (vector-set! large-stills i sv))
      (alloc-loop (fx+ i 1))))
  (young-churn! 30000)
  (let chk ((i 0))
    (when (fx< i 16)
      (test-equal (cons 'still-head i)
                  (vector-ref (vector-ref large-stills i) 0))
      (chk (fx+ i 1)))))

(let* ((will-fired #f)
       (wt (make-table test: eq? weak-keys: #t))
       (ephem-key (cons 'ephem 'key))
       (ephem-will-target (vector 'will-target 42))
       (w (make-will ephem-will-target (lambda (obj) (set! will-fired (vector-ref obj 1))))))
  (table-set! wt ephem-key 'ephem-val)
  (table-set! wt *dg-anchor* 'anchor-val)
  (set! ephem-key #f)
  (set! ephem-will-target #f)
  (young-churn! 45000)
  (##gc)
  (young-churn! 1000)
  (test-eqv 42 will-fired)
  (test-eqv 'anchor-val (table-ref wt *dg-anchor* #f))
  (test-assert (not (eq? w #f))))
