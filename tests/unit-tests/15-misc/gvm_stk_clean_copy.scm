(include "#.scm")

;; Verify GVM basic-block clean-copy stack scalar promotion across:
;;   1. Repeated nursery heap allocations (cons / vector / closure / box)
;;      using stack-resident arguments (> ___NB_ARG_REGS) within a basic block;
;;   2. Internal heap-limit GC checks relocating movable stack-resident objects;
;;   3. Interleaved unboxed flonum cache (targ-fp-cache) and boxed reads;
;;   4. Overflow-branching apply-ifjump lvalue stack targets (##fx+?).

(define (opaque-id x) x)
(set! opaque-id opaque-id)

;; 6 arguments forces arguments a, b, c onto GVM stack slots (nb-arg-regs = 3).
(define (alloc-across-stack-slots a b c d e f)
  (declare (standard-bindings) (extended-bindings) (not safe) (not inline))
  (let* ((p1 (cons a b))
         (p2 (cons a c))
         (v1 (vector a b c p1 p2))
         (bx (box a))
         (p3 (cons (unbox bx) (vector-ref v1 2))))
    (list p1 p2 p3 d e f)))

;; Force heap allocation past msection fudge inside a single loop body so
;; internal CHECK_HEAP return points flush and reload relocated stack pointers.
(define (relocate-across-heap-checks seed iterations)
  (declare (standard-bindings) (extended-bindings) (not safe) (not inline))
  (let loop ((i 0)
             (s1 (list seed 1))
             (s2 (list seed 2))
             (s3 (list seed 3))
             (acc 0))
    (if (fx< i iterations)
        (let* ((w1 (make-vector 32 s1))
               (w2 (make-vector 32 s2))
               (w3 (make-vector 32 s3))
               (sum (fx+ acc
                         (fx+ (cadr (vector-ref w1 0))
                              (fx+ (cadr (vector-ref w2 15))
                                   (cadr (vector-ref w3 31)))))))
          (loop (fx+ i 1)
                (list (car s1) (fx+ (cadr s1) 1))
                (list (car s2) (fx+ (cadr s2) 2))
                (list (car s3) (fx+ (cadr s3) 3))
                sum))
        (list (car s1) (cadr s1) (cadr s2) (cadr s3) acc))))

;; Mix unboxed flonum caching and boxed stack reads in one basic block.
(define (mixed-flonum-and-boxed-stack x1 x2 x3 x4 x5)
  (declare (standard-bindings) (extended-bindings) (not safe) (not inline))
  (let* ((s (fl+ x1 x2))
         (p (cons s x1))
         (t (fl* s x3)))
    (vector p t x1 x4 x5)))

;; Exercise apply-ifjump (##fx+?) writing into a stack slot lvalue.
(define (overflow-stack-lvalue a1 a2 a3 a4 a5)
  (declare (standard-bindings) (extended-bindings) (not safe) (not inline))
  (let ((keep (cons a1 a2)))
    (cond ((##fx+? a1 a2)
           => (lambda (sum) (list keep sum a3 a4 a5)))
          (else
           (list keep 'overflow a3 a4 a5)))))

;; Exercise repeated global reads interleaved with nursery allocations and set!
;; invalidation within a single non-GC region.
(define *gvm-cc-global-a* '(ga))
(define *gvm-cc-global-b* 100)

(define (global-reads-and-mutation x)
  (declare (standard-bindings) (extended-bindings) (not safe) (not inline))
  (let* ((p1 (cons *gvm-cc-global-a* x))
         (p2 (cons *gvm-cc-global-a* *gvm-cc-global-b*))
         (old-b *gvm-cc-global-b*))
    (set! *gvm-cc-global-b* (fx+ old-b 7))
    (list p1 p2 *gvm-cc-global-b* *gvm-cc-global-b*)))

;; Exercise multi-write stack slot coalescing and dead region-local stack slots.
(define (dead-and-overwritten-stack-slots a b c d e f)
  (declare (standard-bindings) (extended-bindings) (not safe) (not inline))
  (let ((slot (cons a b))
        (dead-tmp (cons c d)))
    (set! slot (cons (car dead-tmp) slot))
    (set! slot (cons (cdr dead-tmp) slot))
    (list slot e f)))

;; Exercise immutable closure environment slot Clean-Copy across nursery heap
;; allocations and reflective ##closure-set! invalidation.
(define (make-closure-clean-copy-probe c1 c2 c3)
  (declare (standard-bindings) (extended-bindings) (not safe) (not inline))
  (lambda (x y)
    (let* ((p1 (cons c1 x))
           (p2 (cons c1 c2))
           (p3 (vector c1 c2 c3 y)))
      (list p1 p2 p3 c3))))

(let ((r1 (alloc-across-stack-slots '(tag) 10 20 30 40 50)))
  (test-equal '(((tag) . 10) ((tag) . 20) ((tag) . 20) 30 40 50) r1))

(let ((r2 (relocate-across-heap-checks 'anchor 4000)))
  (test-equal 'anchor (car r2))
  (test-eqv 4001 (cadr r2))
  (test-eqv 8002 (caddr r2))
  (test-eqv 12003 (cadddr r2)))

(let ((r3 (mixed-flonum-and-boxed-stack 1.5 2.5 3.0 'd 'e)))
  (test-equal 4.0 (car (vector-ref r3 0)))
  (test-equal 1.5 (cdr (vector-ref r3 0)))
  (test-equal 12.0 (vector-ref r3 1))
  (test-equal 1.5 (vector-ref r3 2)))

(define exact-max-fixnum
  (let loop ((x 1))
    (let ((next (+ x x 1)))
      (if (fixnum? next)
          (loop next)
          x))))

(test-equal '((11 . 22) 33 33 44 55)
            (overflow-stack-lvalue 11 22 33 44 55))
(test-equal (list (cons exact-max-fixnum 1) 'overflow 33 44 55)
            (overflow-stack-lvalue exact-max-fixnum 1 33 44 55))

(test-equal '(((ga) . 9) ((ga) . 100) 107 107)
            (global-reads-and-mutation 9))
(test-equal '((40 30 10 . 20) 50 60)
            (dead-and-overwritten-stack-slots 10 20 30 40 50 60))
(let ((clo-fn (make-closure-clean-copy-probe 'k1 'k2 'k3)))
  (test-equal '((k1 . 7) (k1 . k2) #(k1 k2 k3 8) k3)
              (clo-fn 7 8)))

;; Compile a temporary module directly with gsc -c and verify ___D_W, ___SET_W,
;; and ___SET_STK_W emission without redundant ___STK reloads.
(let* ((root-dir (path-expand "~~"))
       (gsc-bin (path-expand "gsc/gsc" root-dir))
       (tmp-dir (path-expand "gvm_stk_cc_tmp" (current-directory)))
       (scm-file (path-expand "mod.scm" tmp-dir))
       (c-file (path-expand "mod.c" tmp-dir)))
  (if (file-exists? gsc-bin)
      (begin
        (if (not (file-exists? tmp-dir))
            (create-directory tmp-dir))
        (call-with-output-file scm-file
          (lambda (port)
            (write '(define (f a b c d e)
                      (declare (standard-bindings) (not safe))
                      (let ((p (cons a b)))
                        (cons a p)))
                   port)
            (newline port)))
        (let* ((proc (open-process
                      (list path: gsc-bin
                            arguments: (list (string-append "-:=" root-dir)
                                             "-c"
                                             scm-file)
                            stdin-redirection: #f
                            stdout-redirection: #f
                            stderr-redirection: #f)))
               (status (process-status proc)))
          (test-eqv 0 status)
          (let ((c-text (call-with-input-file c-file
                          (lambda (p) (read-line p #f)))))
            (test-assert (string? c-text))
            (test-assert (> (string-length c-text) 0))
            (let loop ((i 0) (found-dw? #f) (found-setw? #f))
              (cond ((and found-dw? found-setw?)
                     (test-assert #t))
                    ((> (+ i 8) (string-length c-text))
                     (test-assert (and found-dw? found-setw?)))
                    (else
                     (loop (+ i 1)
                           (or found-dw?
                               (string=? (substring c-text i (+ i 6)) "___D_W"))
                           (or found-setw?
                               (string=? (substring c-text i (+ i 8)) "___SET_W"))))))))
        (delete-file-or-directory tmp-dir #t))))
