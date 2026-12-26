(include "#.scm")

(declare (extended-bindings))

;; Macro definitions evaluated at top level, and the compile-time
;; environment that interpreted code keeps.

(define (environment)
  (##cte-top-cte ##interaction-cte))

(define (captured-environment proc)
  (##vector-ref (##interp-procedure-code proc) 2))

(define (macro-value cte name) ;; #f if name isn't a macro
  (let ((descr (##macro-lookup cte name)))
    (and (vector? descr)
         ((##macro-descr-expander descr)))))

(define-macro (test-ev expect expr)
  `(test-equal ,expect (eval ',expr)))

;; A new macro doesn't copy the environment.

(let ((before (environment)))
  (eval '(define-macro (dm-a) 1))
  (eval '(define-syntax dm-b (lambda (src) 2)))
  (eval '(begin (define-macro (dm-c) 3) (define-macro (dm-d) '(dm-c))))
  (test-assert (eq? before (environment))))

(test-ev '(1 2 3 3) (list (dm-a) (dm-b) (dm-c) (dm-d)))

;; Code compiled before a redefinition keeps the old macro.

(eval '(define dm-old (lambda () (dm-a))))
(eval '(define-macro (dm-a) 10))
(eval '(define dm-new (lambda () (dm-a))))

(let ((old (eval 'dm-old)) (new (eval 'dm-new)))
  (test-equal 1 (old))
  (test-equal 10 (new))
  (test-equal 1 (macro-value (captured-environment old) 'dm-a))
  (test-equal 10 (macro-value (captured-environment new) 'dm-a)))

(test-ev '(10 2 3 3) (list (dm-a) (dm-b) (dm-c) (dm-d)))

;; New macros can be added after a redefinition.

(let ((before (environment)))
  (eval '(define-macro (dm-e) 5))
  (test-assert (eq? before (environment))))

(test-ev '(10 5) (list (dm-a) (dm-e)))

;; Local macros shadow, and stay local.

(test-ev '(20 10) (list (let () (define-macro (dm-a) 20) (dm-a)) (dm-a)))
(test-ev 6 (let () (define-macro (dm-local) 6) (dm-local)))
(test-equal #f (macro-value (environment) 'dm-local))

;; Macros defined in a namespace.

(eval '(begin
         (##namespace ("dm#" dm-f))
         (define-macro (dm-f) 7)
         (define dm-in-namespace (dm-f))))
(eval (quote (##namespace (""))))
(test-ev '(7 7) (list dm-in-namespace (dm#dm-f)))
(test-equal #f (macro-value (environment) 'dm-f))

;; A clone of the environment, which is what load can use, is separate.

(let ((clone (##top-cte-clone ##interaction-cte)))
  (##eval-top '(define-macro (dm-g) 8) clone)
  (##eval-top '(define-macro (dm-a) 30) clone)
  (test-equal '(8 30) (##eval-top '(list (dm-g) (dm-a)) clone))
  (test-equal #f (macro-value (environment) 'dm-g))
  (eval '(define-macro (dm-h) 9))
  (test-equal #f (macro-value (##cte-top-cte clone) 'dm-h)))

(test-ev 10 (dm-a))
