(define-prim-vector-procedures
  string
  char
  char
  #\nul
  macro-force-vars
  macro-check-char
  macro-check-char-list-char
  macro-test-char
  ##fail-check-char
  define-map-and-for-each
  ##char=?)

;;;----------------------------------------------------------------------------

(define-prim-nary-bool (##string=? str1 str2)
  #t
  #t
  (##string-equal? str1 str2)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (string=? str1 str2)
  #t
  #t
  (##string-equal? str1 str2)
  macro-force-vars
  macro-check-string)

(define-prim (##string<?2 str1 str2)

  (include "~~lib/gambit/prim/prim#.scm") ;; map fx+ to ##fx+, etc

  (and (not (eq? str1 str2))
       (let ((len1 (string-length str1))
             (len2 (string-length str2)))
         (let ((n (fxmin len1 len2)))
           (let loop ((i 0))
             (if (fx< i n)
                 (let ((c1 (string-ref str1 i))
                       (c2 (string-ref str2 i)))
                   (if (char=? c1 c2)
                       (loop (fx+ i 1))
                       (char<? c1 c2)))
                 (fx< n len2)))))))

(define-prim-nary-bool (##string<? str1 str2)
  #t
  #t
  (##string<?2 str1 str2)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (string<? str1 str2)
  #t
  #t
  (##string<?2 str1 str2)
  macro-force-vars
  macro-check-string)

(define-prim-nary-bool (##string>? str1 str2)
  #t
  #t
  (##string<?2 str2 str1)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (string>? str1 str2)
  #t
  #t
  (##string<?2 str2 str1)
  macro-force-vars
  macro-check-string)

(define-prim-nary-bool (##string<=? str1 str2)
  #t
  #t
  (##not (##string<?2 str2 str1))
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (string<=? str1 str2)
  #t
  #t
  (##not (##string<?2 str2 str1))
  macro-force-vars
  macro-check-string)

(define-prim-nary-bool (##string>=? str1 str2)
  #t
  #t
  (##not (##string<?2 str1 str2))
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (string>=? str1 str2)
  #t
  #t
  (##not (##string<?2 str1 str2))
  macro-force-vars
  macro-check-string)

(define-prim (##string-cmp-ci str1 str2)
  (macro-string-cmp-ci str1
                       str2
                       0
                       (##string-length str1)
                       0
                       (##string-length str2)))

(define-prim (##string-ci=?2 str1 str2)
  (or (##eq? str1 str2)
      (##fx= (##string-cmp-ci str1 str2) 0)))

(define-prim-nary-bool (##string-ci=? str1 str2)
  #t
  #t
  (##string-ci=?2 str1 str2)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (string-ci=? str1 str2)
  #t
  #t
  (##string-ci=?2 str1 str2)
  macro-force-vars
  macro-check-string)

(define-prim (##string-ci<?2 str1 str2)
  (and (##not (##eq? str1 str2))
       (##fx< (##string-cmp-ci str1 str2) 0)))

(define-prim-nary-bool (##string-ci<? str1 str2)
  #t
  #t
  (##string-ci<?2 str1 str2)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (string-ci<? str1 str2)
  #t
  #t
  (##string-ci<?2 str1 str2)
  macro-force-vars
  macro-check-string)

(define-prim-nary-bool (##string-ci>? str1 str2)
  #t
  #t
  (##string-ci<?2 str2 str1)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (string-ci>? str1 str2)
  #t
  #t
  (##string-ci<?2 str2 str1)
  macro-force-vars
  macro-check-string)

(define-prim-nary-bool (##string-ci<=? str1 str2)
  #t
  #t
  (##not (##string-ci<?2 str2 str1))
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (string-ci<=? str1 str2)
  #t
  #t
  (##not (##string-ci<?2 str2 str1))
  macro-force-vars
  macro-check-string)

(define-prim-nary-bool (##string-ci>=? str1 str2)
  #t
  #t
  (##not (##string-ci<?2 str1 str2))
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (string-ci>=? str1 str2)
  #t
  #t
  (##not (##string-ci<?2 str1 str2))
  macro-force-vars
  macro-check-string)

(define (##string-upcase str)

  (include "~~lib/gambit/prim/prim#.scm") ;; map fx+ to ##fx+, etc

  (macro-string-upcase str 0 (string-length str)))

(define-prim (string-upcase str)
  (macro-force-vars (str)
    (macro-check-string
      str
      1
      (string-upcase str)
      (##string-upcase str))))

(define (##string-downcase str)

  (include "~~lib/gambit/prim/prim#.scm") ;; map fx+ to ##fx+, etc

  (macro-string-downcase str 0 (string-length str)))

