
(define (##var-i? x)
  (##not (##pair? x)))

(define (##var-i-name x)
  x)

(define (##var-c name boxed?)
  (##cons name boxed?))

(define (##var-c? x)
  (##pair? x))

(define (##var-c-name x)
  (##car x))

(define (##var-c-boxed? x)
  (##cdr x))

(define (##cte-macro parent-cte name descr)
  (##vector parent-cte name descr))

(define (##cte-macro? cte)
  (and (##fx= (##vector-length cte) 3)
       (##not (##string? (##vector-ref cte 1))))) ;; distinguish from namespace

(define (##cte-macro-name cte)
  (##vector-ref cte 1))

(define (##cte-macro-descr cte)
  (##vector-ref cte 2))

(define (##cte-decl parent-cte name value)
  (##vector parent-cte name value #f))

(define (##cte-decl? cte)
  (##fx= (##vector-length cte) 4))

(define (##cte-decl-name cte)
  (##vector-ref cte 1))

(define (##cte-decl-value cte)
  (##vector-ref cte 2))

(define (##cte-namespace parent-cte prefix aliases)
  (##vector parent-cte prefix aliases))

(define (##cte-namespace? cte)
  (and (##fx= (##vector-length cte) 3)
       (##string? (##vector-ref cte 1)))) ;; distinguish from macro

(define (##cte-namespace-prefix cte)
  (##vector-ref cte 1))

(define (##cte-namespace-aliases cte)
  (##vector-ref cte 2))

(define (##cte-macro-table parent-cte table)
  (##vector parent-cte table #f #f #f))

(define (##cte-macro-table? cte)
  (##fx= (##vector-length cte) 5))

(define (##cte-macro-table-table cte)
  (##vector-ref cte 1))

;; Open-addressed power-of-2 hash table backed purely by plain Scheme vectors
;; (#(slots count), with slots storing alternating (symbol, descr) pairs and
;; #f in unused key slots). Keeping CTE chains pure Scheme vectors avoids
;; embedding ##table / gc-hash-table objects inside interpreted closures and
;; preserves 100% portability across targets and object->u8vector serdes.
(define (##cte-macro-table-make)
  (##vector (##make-vector 32 #f) 0))
