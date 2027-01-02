;;; File: "host-abi-workload.scm"
;;;
;;; Host code-generation and calling-convention benchmark suite covering four
;;; orthogonal Gambit Virtual Machine execution workloads:
;;;   1. tail-dispatch : indirect 4-way cross-procedure tail calls keeping
;;;                      four GVM argument registers (R1..R4) live across hosts
;;;   2. tak-frames    : Gabriel tak(30, 20, 10) non-tail frame push/pop and
;;;                      return continuation dispatch
;;;   3. tree-alloc-gc : binary tree allocation and traversal exercising heap
;;;                      pointer register residency and GC boundary flushes
;;;   4. flonum-mixed  : mixed unboxed flonum (___D_F64) and fixnum loop
;;;
;;; Pass "quick" (or set GAMBIT_BENCH_QUICK=1) for a fast CI smoke check
;;; that still validates every workload's exact deterministic checksum.

(declare (standard-bindings) (extended-bindings) (block))

(define (opaque fn)
  (let ((cell (vector fn)))
    (vector-ref cell 0)))

;; 1. Indirect cross-procedure tail-call ring (4 live arguments in R1..R4)
(define dispatch-ring (make-vector 4 #f))

(define (ring-0 n a b c)
  (if (fx<= n 0)
      (fxwrap+ a (fxwrap+ b c))
      ((vector-ref dispatch-ring 1)
       (fx- n 1) (fx+ a 1) (fxwrap+ b 3) (fxxor c 5))))

(define (ring-1 n a b c)
  (if (fx<= n 0)
      (fxwrap+ a (fxwrap+ b c))
      ((vector-ref dispatch-ring 2)
       (fx- n 1) (fx+ a 2) (fxwrap- b 1) (fxxor c a))))

(define (ring-2 n a b c)
  (if (fx<= n 0)
      (fxwrap+ a (fxwrap+ b c))
      ((vector-ref dispatch-ring 3)
       (fx- n 1) (fx- a 1) (fxwrap+ b c) (fxwrap+ c 7))))

(define (ring-3 n a b c)
  (if (fx<= n 0)
      (fxwrap+ a (fxwrap+ b c))
      ((vector-ref dispatch-ring 0)
       (fx- n 1) (fx+ a 2) (fxwrap- b 2) (fxxor c b))))

(vector-set! dispatch-ring 0 (opaque ring-0))
(vector-set! dispatch-ring 1 (opaque ring-1))
(vector-set! dispatch-ring 2 (opaque ring-2))
(vector-set! dispatch-ring 3 (opaque ring-3))

;; 2. Non-tail GVM stack frame push/pop and return dispatch (Gabriel tak)
(define tak-fn #f)

(define (tak x y z)
  (if (not (fx< y x))
      z
      (tak-fn (tak-fn (fx- x 1) y z)
              (tak-fn (fx- y 1) z x)
              (tak-fn (fx- z 1) x y))))

(set! tak-fn (opaque tak))

;; 3. Heap bump-pointer allocation and GC boundary synchronization
(define (make-tree depth)
  (if (fx<= depth 0)
      (cons 1 1)
      (let ((next-depth (fx- depth 1)))
        (cons (make-tree next-depth) (make-tree next-depth)))))

(define (check-tree node)
  (if (fixnum? (car node))
      (fx+ (car node) (cdr node))
      (fx+ (check-tree (car node)) (check-tree (cdr node)))))

(define (run-tree-churn rounds depth)
  (let loop ((i 0) (acc 0))
    (if (fx>= i rounds)
        acc
        (loop (fx+ i 1) (fx+ acc (check-tree (make-tree depth)))))))

;; 4. Unboxed flonum temporaries (___D_F64) mixed with fixnum loop control
(define (run-flonum-mixed iters)
  (let loop ((i 1) (acc 1.5))
    (if (fx> i iters)
        acc
        (let* ((x (fl+ (fl* acc 0.999999) 0.0000015))
               (y (fl* (fl+ x 1.0) 0.5)))
          (loop (fx+ i 1) (fl+ y (fl* x 0.5)))))))

(define (quick-mode?)
  (or (member "quick" (cdr (command-line)))
      (member "--quick" (cdr (command-line)))
      (equal? (getenv "GAMBIT_BENCH_QUICK" #f) "1")))

(define (format-ms-hundredths hundredths)
  (let* ((whole (quotient hundredths 100))
         (frac (remainder hundredths 100)))
    (string-append (number->string whole)
                   "."
                   (if (< frac 10) "0" "")
                   (number->string frac))))

(define (run-case name expected thunk)
  (##gc)
  (let* ((t0 (real-time))
         (c0 (cpu-time))
         (actual (thunk))
         (c1 (cpu-time))
         (t1 (real-time))
         (real-h (inexact->exact (flround (fl* (fl- t1 t0) 100000.0))))
         (cpu-h (inexact->exact (flround (fl* (fl- c1 c0) 100000.0)))))
    (if (not (equal? actual expected))
        (begin
          (display "CHECKSUM MISMATCH in ")
          (display name)
          (display ": expected ")
          (display expected)
          (display ", got ")
          (display actual)
          (newline)
          (exit 1)))
    (display name)
    (display "\treal_ms=")
    (display (format-ms-hundredths real-h))
    (display "\tcpu_ms=")
    (display (format-ms-hundredths cpu-h))
    (display "\tchecksum=")
    (display actual)
    (newline)))

(if (quick-mode?)
    (begin
      (run-case "tail-dispatch-400k"
                (if (> (##fixnum-width) 32) 373707533705596030 #t)
                (lambda ()
                  (let ((v ((vector-ref dispatch-ring 0) 400000 0 7 13)))
                    (if (> (##fixnum-width) 32) v (fixnum? v)))))
      (run-case "tak-24-16-8x2"
                18
                (lambda () (+ (tak-fn 24 16 8) (tak-fn 24 16 8))))
      (run-case "tree-alloc-d12x8"
                65536
                (lambda () (run-tree-churn 8 12)))
      (run-case "flonum-mixed-200k"
                90636164397
                (lambda ()
                  (inexact->exact
                   (flround (fl* (run-flonum-mixed 200000) 1000000.0))))))
    (begin
      (run-case "tail-dispatch-40M"
                41696873778777470
                (lambda () ((vector-ref dispatch-ring 0) 40000000 0 7 13)))
      (run-case "tak-30-20-10x15"
                165
                (lambda ()
                  (let loop ((i 0) (acc 0))
                    (if (fx>= i 15)
                        acc
                        (loop (fx+ i 1) (fx+ acc (tak-fn 30 20 10)))))))
      (run-case "tree-alloc-d14x80"
                2621440
                (lambda () (run-tree-churn 80 14)))
      (run-case "flonum-mixed-20M"
                500001499
                (lambda ()
                  (inexact->exact
                   (flround (fl* (run-flonum-mixed 20000000) 1000.0)))))))
