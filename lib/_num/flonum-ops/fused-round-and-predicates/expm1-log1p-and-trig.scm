(define-prim (##flexpm1 x))
(define-prim (##iflexpm1 x))

(define-prim-flonum (flexpm1 x)
  (##flexpm1 x))

(define-prim (##fllog x #!optional (y (macro-absent-obj)))
  (if (##eq? y (macro-absent-obj))
      (##fllog x)
      (##fllog x y)))

(define-prim (##ifllog x #!optional (y (macro-absent-obj)))
  (if (##eq? y (macro-absent-obj))
      (##ifllog x)
      (##ifllog x y)))

(define-prim (fllog x #!optional (y (macro-absent-obj)))
  (macro-force-vars (x y)
    (macro-check-flonum x 1 (fllog x y)
      (if (##eq? y (macro-absent-obj))
          (##fllog x)
          (macro-check-flonum y 2 (fllog x y)
            (##fllog x y))))))

(define-prim (##fllog1p x))
(define-prim (##ifllog1p x))

(define-prim-flonum (fllog1p x)
  (##fllog1p x))

(define-prim (##flsin x))
(define-prim (##iflsin x)
  (##flsin x))

(define-prim-flonum (flsin x)
  (##flsin x))

(define-prim (##flcos x))
(define-prim (##iflcos x))

(define-prim-flonum (flcos x)
  (##flcos x))

(define-prim (##fltan x))
(define-prim (##ifltan x))

(define-prim-flonum (fltan x)
  (##fltan x))

(define-prim (##flasin x))
(define-prim (##iflasin x))

(define-prim-flonum (flasin x)
  (##flasin x))

(define-prim (##flacos x))
(define-prim (##iflacos x))

(define-prim-flonum (flacos x)
  (##flacos x))

(define-prim (##flatan x #!optional (y (macro-absent-obj)))
  (if (##eq? y (macro-absent-obj))
      (##flatan x)
      (##flatan x y)))

(define-prim (##iflatan x #!optional (y (macro-absent-obj)))
  (if (##eq? y (macro-absent-obj))
      (##iflatan x)
      (##iflatan x y)))

(define-prim (flatan x #!optional (y (macro-absent-obj)))
  (macro-force-vars (x y)
    (macro-check-flonum x 1 (flatan x y)
      (if (##eq? y (macro-absent-obj))
          (##flatan x)
          (macro-check-flonum y 2 (flatan x y)
            (##flatan x y))))))

(define-prim (##flsinh x))
(define-prim (##iflsinh x))

(define-prim-flonum (flsinh x)
  (##flsinh x))

(define-prim (##flcosh x))
(define-prim (##iflcosh x))

(define-prim-flonum (flcosh x)
  (##flcosh x))

(define-prim (##fltanh x))
(define-prim (##ifltanh x))

(define-prim-flonum (fltanh x)
  (##fltanh x))

(define-prim (##flasinh x))
(define-prim (##iflasinh x))

(define-prim-flonum (flasinh x)
  (##flasinh x))

(define-prim (##flacosh x))
(define-prim (##iflacosh x))

(define-prim-flonum (flacosh x)
  (##flacosh x))

