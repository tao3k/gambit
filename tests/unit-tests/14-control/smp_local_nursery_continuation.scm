(include "#.scm")

;; SMP regression test for per-core local nursery half-flips preserving
;; young objects held strictly in stack frames of suspended continuations
;; (e.g. coroutines / call/cc generators) when processor_count > 1.
;;
;; Flow that exercises the exact invariant:
;;   1. Seed a mature anchor and run (##gc) so the generational collector leaves
;;      FLAT_COPY and enables per-core zero-STW local nursery half-flips.
;;   2. A nested coroutine captures stack-resident continuations `k` while
;;      holding freshly allocated young closures/vectors ONLY in stack frames,
;;      storing `k` only in young boxes (zero off-nursery escape, so
;;      `local_young_escaped_ == 0`).
;;   3. The caller allocates >= 2 local nursery halves of dead young vectors
;;      so half-flips recycle and overwrite the original nursery half.
;;   4. Resuming verifies every closure and vector in the suspended stack
;;      frames was forwarded cleanly and never corrupted.

(define (make-coro producer)
  (let ((state (vector #f #f #f))) ; #(resume caller done)
    (define (yield val)
      (##continuation-capture
       (lambda (k)
         (vector-set! state 0 k)
         (##continuation-return-no-winding (vector-ref state 1) val))))
    (lambda ()
      (if (vector-ref state 2)
          'eof
          (##continuation-capture
           (lambda (k)
             (vector-set! state 1 k)
             (let ((r (vector-ref state 0)))
               (if r
                   (begin
                     (vector-set! state 0 #f)
                     (##continuation-return-no-winding r #f))
                   (begin
                     (producer yield)
                     (vector-set! state 2 #t)
                     (##continuation-return-no-winding (vector-ref state 1) 'eof))))))))))

(define (churn-local-nursery n)
  (let lp ((i 0) (acc 0))
    (if (< i n)
        (let ((v (make-vector 64 (+ i 1000000))))
          (lp (+ i 1) (+ acc (vector-ref v 0))))
        acc)))

(define (check-fns-pure fns expected)
  (let lp ((xs fns) (exp expected))
    (if (pair? xs)
        (let ((fn (car xs)))
          (if (not (procedure? fn))
              (error "corrupted closure in suspended continuation frame" fn))
          (let ((got (fn)))
            (if (not (eqv? got (car exp)))
                (error "corrupted closure value in suspended continuation frame" got (car exp))))
          (lp (cdr xs) (cdr exp)))
        #t)))

(define (make-nested depth fns expected)
  (if (= depth 0)
      (make-coro
       (lambda (yield)
         (let lp ((i 0))
           (if (< i 6)
               (let* ((tag (+ 700 i))
                      (f (lambda () tag))
                      (fns2 (cons f fns))
                      (exp2 (cons tag expected))
                      (payload (vector 'leaf i tag)))
                 (check-fns-pure fns2 exp2)
                 (yield (vector-ref payload 2))
                 (if (not (and (vector? payload)
                               (eq? (vector-ref payload 0) 'leaf)
                               (eqv? (vector-ref payload 1) i)
                               (eqv? (vector-ref payload 2) tag)))
                     (error "corrupted vector in suspended continuation frame" payload))
                 (check-fns-pure fns2 exp2)
                 (lp (+ i 1)))))))
      (make-coro
       (lambda (yield)
         (let* ((tag (* depth 100))
                (f (lambda () tag))
                (fns2 (cons f fns))
                (exp2 (cons tag expected))
                (child (make-nested (- depth 1) fns2 exp2)))
           (let lp ()
             (let ((v (child)))
               (if (not (eq? v 'eof))
                   (begin
                     (churn-local-nursery 1800)
                     (check-fns-pure fns2 exp2)
                     (yield (cons depth v))
                     (check-fns-pure fns2 exp2)
                     (lp))))))))))

;; Establish a mature heap anchor and exit FLAT_COPY via Minor/Full GC so
;; subsequent pure-local rounds execute zero-STW local nursery half-flips.
(let ((anchor (let lp ((i 0) (acc '()))
                (if (< i 4000)
                    (lp (+ i 1) (cons (make-vector 32 i) acc))
                    acc))))
  (##gc)
  (##gc)
  (let lp ((round 0))
    (if (< round 16)
        (let* ((f0 (lambda () 999))
               (root (make-nested 3 (list f0) (list 999)))
               (count 0))
          (let pull ()
            (let ((v (root)))
              (if (not (eq? v 'eof))
                  (begin
                    (churn-local-nursery 1200)
                    (set! count (+ count 1))
                    (pull)))))
          (test-equal 6 count)
          (lp (+ round 1)))))
  (test-equal 4000 (length anchor)))
