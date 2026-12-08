(define-prim-nary-bool (##< x y)
  #t
  #t
  (##<2 x y #f)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (< x y)
  #t
  (if (##real? x) #t '(1))
  (##<2 x y #f)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-real))

(define-prim-nary-bool (##> x y)
  #t
  #t
  (##<2 y x #f)
  macro-no-force
  macro-no-check)

(##define-macro (macro-public-greater2 x y)
  `(if (and (##fixnum? ,x) (##fixnum? ,y))
       (begin
         (##poll-point)
         (##fx< ,y ,x))
       (##<2 ,y ,x #f)))

(define-prim-nary-bool (> x y)
  #t
  (if (##real? x) #t '(1))
  (binary-case (macro-public-greater2 x y) (##<2 y x #f))
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-real))

(define-prim-nary-bool (##<= x y)
  #t
  #t
  (##not (##<2 y x #t))
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (<= x y)
  #t
  (if (##real? x) #t '(1))
  (##not (##<2 y x #t))
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-real))

(define-prim-nary-bool (##>= x y)
  #t
  #t
  (##not (##<2 x y #t))
  macro-no-force
  macro-no-check)

