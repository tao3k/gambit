
(define-runtime-macro (six.x<y x y)
  `(< ,x ,y))

(define-runtime-macro (six.x<=y x y)
  `(<= ,x ,y))

(define-runtime-macro (six.x>y x y)
  `(> ,x ,y))

(define-runtime-macro (six.x>=y x y)
  `(>= ,x ,y))

(define-runtime-macro (six.x!=y x y)
  `(not (equal? ,x ,y)))

(define-runtime-macro (six.x==y x y)
  `(equal? ,x ,y))

(define-runtime-macro (six.x!==y x y)
  `(not (eq? ,x ,y)))

(define-runtime-macro (six.x===y x y)
  `(eq? ,x ,y))

(define-runtime-macro (six.xisy x y)
  `(eq? ,x ,y))

(define-runtime-macro (six.xiny x y)
  `(member ,x ,y))

(define-runtime-macro (six.x&y x y)
  `(bitwise-and ,x ,y))

(define-prim (##infix-id x)
  (cond ((##symbol? x)
         x)
        ((##pair? x)
         (let* ((first (##car x))
                (rest (##cdr x)))
           (if (and (##eq? first 'six.identifier)
                    (##pair? rest))
               (let* ((second (##car rest))
                      (rest (##cdr rest)))
                 (if (and (##symbol? second)
                          (##null? rest))
                     second
                     #f))
               #f)))
        (else
         #f)))

(define-runtime-macro (six.&x x)
  (##infix-lvalue-access
   'six.&x
   (##list x)
   x
   (lambda (prepare fetch only-fetch store only-store)
     (let* ((set (##gensym))
            (val (##gensym)))
       (prepare
        `(lambda ,set
           (if (##pair? ,set)
               (let ((,val (##car ,set)))
                 ,(store val)
                 ,val)
               ,(fetch))))))))
