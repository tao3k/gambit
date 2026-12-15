
(define-prim-nary-bool (##fl<= x y)
  #t
  #t
  (##fl<= x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (##ifl<= x y)
  #t
  #t
  (##ifl<= x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (fl<= x y)
  #t
  #t
  (##fl<= x y)
  macro-force-vars
  macro-check-flonum)

(define-prim-nary-bool (##fl>= x y)
  #t
  #t
  (##fl>= x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (##ifl>= x y)
  #t
  #t
  (##ifl>= x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (fl>= x y)
  #t
  #t
  (##fl>= x y)
  macro-force-vars
  macro-check-flonum)

(define-prim (##flinteger? x))
(define-prim (##iflinteger? x))

(define-prim-flonum (flinteger? x)
  (##flinteger? x))

(define-prim (##flzero? x))
(define-prim (##iflzero? x))

(define-prim-flonum (flzero? x)
  (##flzero? x))

(define-prim (##flpositive? x))
(define-prim (##iflpositive? x))

(define-prim-flonum (flpositive? x)
  (##flpositive? x))

(define-prim (##flnegative? x))
(define-prim (##iflnegative? x))

(define-prim-flonum (flnegative? x)
  (##flnegative? x))

(define-prim (##flodd? x))
(define-prim (##iflodd? x))

(define-prim-flonum (flodd? x)

  (define (type-error)
    (##fail-check-integer 1 flodd? x))

  (if (macro-flonum-int? x)
      (##flodd? x)
      (type-error)))

(define-prim (##fleven? x))
(define-prim (##ifleven? x))

(define-prim-flonum (fleven? x)

  (define (type-error)
    (##fail-check-integer 1 fleven? x))

  (if (macro-flonum-int? x)
      (##fleven? x)
      (type-error)))

(define-prim (##flfinite? x))
(define-prim (##iflfinite? x))

(define-prim-flonum (flfinite? x)
  (##flfinite? x))

(define-prim (##flinfinite? x))
(define-prim (##iflinfinite? x))

(define-prim-flonum (flinfinite? x)
  (##flinfinite? x))

(define-prim (##flnan? x))
(define-prim (##iflnan? x))

(define-prim-flonum (flnan? x)
  (##flnan? x))

(define-prim-nary (##flmax x y)
  ()
  x
  (##flmax x y)
  macro-no-force
  macro-no-check)
