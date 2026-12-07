;;;----------------------------------------------------------------------------

(define-runtime-syntax six.infix
  (lambda (src) (##deconstruct-call src 2 (lambda (expr) expr))))

(define-runtime-macro (six.!x x)
  `(not ,x))

(define-runtime-macro (six.notx x)
  `(not ,x))

(define-runtime-macro (six.++x x)
  (##infix-update-in-place 'six.++x x 'six.x+y 1 #t))

(define-runtime-macro (six.x++ x)
  (##infix-update-in-place 'six.x++ x 'six.x+y 1 #f))

(define-runtime-macro (six.--x x)
  (##infix-update-in-place 'six.--x x 'six.x-y 1 #t))

(define-runtime-macro (six.x-- x)
  (##infix-update-in-place 'six.x-- x 'six.x-y 1 #f))

(define-runtime-macro (six.~x x)
  `(bitwise-not ,x))

(define-runtime-macro (six.x%y x y)
  `(modulo ,x ,y))

(define-runtime-macro (six.x**y x y)
  `(expt ,x ,y))

(define-runtime-macro (six.x*y x y)
  `(* ,x ,y))

(define-runtime-macro (six.x@y x y)
  `(@ ,x ,y))

(define-runtime-macro (six.*x x)
  (##infix-lvalue-fetch (##list 'six.*x x)))

(define-runtime-macro (six.x//y x y)
  `(floor-quotient ,x ,y))

(define-runtime-macro (six.x/y x y)
  `(/ ,x ,y))

(define-runtime-macro (six.x+y x y)
  `(+ ,x ,y))

(define-runtime-macro (six.+x x)
  `(+ ,x))

(define-runtime-macro (six.x-y x y)
  `(- ,x ,y))

(define-runtime-macro (six.-x x)
  `(- ,x))

(define-runtime-macro (six.x<<y x y)
  `(arithmetic-shift ,x ,y))

(define-runtime-macro (six.x>>y x y)
  `(arithmetic-shift ,x (- ,y)))

(define-runtime-macro (six.x>>>y x y)
  `(bitwise-and 4294967295 (arithmetic-shift ,x (- ,y))))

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

(define-prim (##infix-lvalue-access form-name args x cont)

  (define (err)
    (##ill-formed-special-form form-name args))

  (cond ((##symbol? x)
         (let ((var (##gensym)))
           (cont (lambda (body)
                   body)
                 (lambda ()
                   x)
                 (lambda ()
                   x)
                 (lambda (val)
                   `(set! ,x ,val))
                 (lambda (val)
                   `(set! ,x ,val)))))
        ((##pair? x)
         (let* ((first (##car x))
                (rest (##cdr x)))
           (if (##pair? rest)
               (let* ((second (##car rest))
                      (rest (##cdr rest)))
                 (cond ((##pair? rest)
                        (let* ((third (##car rest))
                               (rest (##cdr rest)))
                          (cond ((##not (##null? rest))
                                 (err))
                                ((##eq? first 'six.index)
                                 (let* ((vect (##gensym))
                                        (index (##gensym)))
                                   (cont (lambda (body)
                                           `(let ((,vect ,second) (,index ,third))
                                              ,body))
                                         (lambda ()
                                           `(vector-ref ,vect ,index))
                                         (lambda ()
                                           `(vector-ref ,second ,third))
                                         (lambda (val)
                                           `(vector-set! ,vect ,index ,val))
                                         (lambda (val)
                                           `(vector-set! ,second ,third ,val)))))
                                ((and (or (##eq? first 'six.arrow)
                                          (##eq? first 'six.dot))
                                      (##infix-id third))
                                 =>
                                 (lambda (id)
                                   (let* ((struct (##gensym))
                                          (mutator
                                           (##string->symbol
                                            (##string-append
                                             (##symbol->string id)
                                             "-set!"))))
                                     (cont (lambda (body)
                                             `(let ((,struct ,second))
                                                ,body))
                                           (lambda ()
                                             `(,id ,struct))
                                           (lambda ()
                                             `(,id ,second))
                                           (lambda (val)
                                             `(,mutator ,struct ,val))
                                           (lambda (val)
                                             `(,mutator ,second ,val))))))
                                (else
                                 (err)))))
                       ((##null? rest)
                        (cond ((##eq? first 'six.*x)
                               (let ((ptr (##gensym)))
                                 (cont (lambda (body)
                                         `(let ((,ptr ,second))
                                            ,body))
                                       (lambda ()
                                         `(,ptr))
                                       (lambda ()
                                         `(,second))
                                       (lambda (val)
                                         `(,ptr ,val))
                                       (lambda (val)
                                         `(,second ,val)))))
                              ((and (##eq? first 'six.identifier)
                                    (##symbol? second))
                               (let ((var (##gensym)))
                                 (cont (lambda (body)
                                         body)
                                       (lambda ()
                                         second)
                                       (lambda ()
                                         second)
                                       (lambda (val)
                                         `(set! ,second ,val))
                                       (lambda (val)
                                         `(set! ,second ,val)))))
                              (else
                               (err))))
                       (else
                        (err))))
               (err))))
        (else
         (err))))
