(macro-define-unicode-tables)

;;;----------------------------------------------------------------------------

(define-fail-check-type char 'char)
(define-fail-check-type char-list 'char-list)
(define-fail-check-type char-vector 'char-vector)

(define-prim (##max-char-code)
  #x10ffff)

(define-prim&proc (char? (object object))
  (char? object))

(define-prim-nary-bool (##char=? x y)
  #t
  #t
  (##char=? x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (char=? x y)
  #t
  #t
  (##char=? x y)
  macro-force-vars
  macro-check-char)

(define-prim-nary-bool (##char<? x y)
  #t
  #t
  (##char<? x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (char<? x y)
  #t
  #t
  (##char<? x y)
  macro-force-vars
  macro-check-char)

(define-prim-nary-bool (##char>? x y)
  #t
  #t
  (##char<? y x)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (char>? x y)
  #t
  #t
  (##char<? y x)
  macro-force-vars
  macro-check-char)

(define-prim-nary-bool (##char<=? x y)
  #t
  #t
  (##not (##char<? y x))
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (char<=? x y)
  #t
  #t
  (##not (##char<? y x))
  macro-force-vars
  macro-check-char)

(define-prim-nary-bool (##char>=? x y)
  #t
  #t
  (##not (##char<? x y))
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (char>=? x y)
  #t
  #t
  (##not (##char<? x y))
  macro-force-vars
  macro-check-char)

(##define-macro (macro-char-ci=? x y)
  `(##char=? (##char-foldcase ,x) (##char-foldcase ,y)))

(##define-macro (macro-char-ci<? x y)
  `(##char<? (##char-foldcase ,x) (##char-foldcase ,y)))

(define-prim-nary-bool (##char-ci=? x y)
  #t
  #t
  (macro-char-ci=? x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (char-ci=? x y)
  #t
  #t
  (macro-char-ci=? x y)
  macro-force-vars
  macro-check-char)

(define-prim-nary-bool (##char-ci<? x y)
  #t
  #t
  (macro-char-ci<? x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (char-ci<? x y)
  #t
  #t
  (macro-char-ci<? x y)
  macro-force-vars
  macro-check-char)

(define-prim-nary-bool (##char-ci>? x y)
  #t
  #t
  (macro-char-ci<? y x)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (char-ci>? x y)
  #t
  #t
  (macro-char-ci<? y x)
  macro-force-vars
  macro-check-char)

(define-prim-nary-bool (##char-ci<=? x y)
  #t
  #t
  (##not (macro-char-ci<? y x))
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (char-ci<=? x y)
  #t
  #t
  (##not (macro-char-ci<? y x))
  macro-force-vars
  macro-check-char)

(define-prim-nary-bool (##char-ci>=? x y)
  #t
  #t
  (##not (macro-char-ci<? x y))
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (char-ci>=? x y)
  #t
  #t
  (##not (macro-char-ci<? x y))
  macro-force-vars
  macro-check-char)

(define-prim&proc (char-alphabetic? (char char))
  (macro-char-alphabetic? char))

(define-prim&proc (char-numeric? (char char))
  (macro-char-numeric? char))

(define-prim&proc (char-whitespace? (char char))
  (macro-char-whitespace? char))

(define-prim&proc (char-upper-case? (char char))
  (macro-char-upper-case? char))

(define-prim&proc (char-lower-case? (char char))
  (macro-char-lower-case? char))

(define-procedure (char->integer (char char))
  (char->integer char))

(define-macro (macro-unicode-surrogate? code)
  `(##fx= #xd800 (##fxand -2048 ,code)))

(define-procedure (integer->char (n (fixnum-range-incl 0 (##max-char-code))))
  (if (macro-unicode-surrogate? n)
      (primitive (raise-range-exception '(1 . n) (%procedure%) n))
      (integer->char n)))

(define-prim&proc (char-upcase (char char))
  (macro-char-upcase char))
