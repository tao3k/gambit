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

(define-prim (##infix-lvalue-fetch form)
  (##infix-lvalue-access
   (##car form)
   (##cdr form)
   form
   (lambda (prepare fetch only-fetch store only-store)
     (only-fetch))))

(define-prim (##infix-update-in-place form-name x operator operand2 pre?)
  (##infix-lvalue-access
   form-name
   (if (##eq? operand2 1)
       (##list x)
       (##list x operand2))
   x
   (lambda (prepare fetch only-fetch store only-store)
     (let ((val (##gensym)))
       (prepare
        (if pre?
            `(let ((,val (,operator ,(fetch) ,operand2)))
               ,(store val)
               ,val)
            `(let ((,val ,(fetch)))
               ,(store `(,operator ,val ,operand2))
               ,val)))))))

(define-runtime-macro (six.x^y x y)
  `(bitwise-xor ,x ,y))

(define-runtime-macro (|six.x\|y| x y)
  `(bitwise-ior ,x ,y))

(define-runtime-macro (six.x&&y x y)
  `(and ,x ,y))

(define-runtime-macro (six.xandy x y)
  `(and ,x ,y))

(define-runtime-macro (|six.x\|\|y| x y)
  `(or ,x ,y))

(define-runtime-macro (six.xory x y)
  `(or ,x ,y))

(define-runtime-macro (six.x?y:z x y z)
  `(if ,x ,y ,z))

(define-runtime-macro (six.x:y x y)
  `(cons ,x ,y))

(define-runtime-macro (six.x%=y x y)
  (##infix-update-in-place 'six.x%=y x 'six.x%y y #t))

(define-runtime-macro (six.x&=y x y)
  (##infix-update-in-place 'six.x&=y x 'six.x&y y #t))

(define-runtime-macro (six.x**=y x y)
  (##infix-update-in-place 'six.x**=y x 'six.x**y y #t))

(define-runtime-macro (six.x*=y x y)
  (##infix-update-in-place 'six.x*=y x 'six.x*y y #t))

(define-runtime-macro (six.x@=y x y)
  (##infix-update-in-place 'six.x@=y x 'six.x@y y #t))

(define-runtime-macro (six.x+=y x y)
  (##infix-update-in-place 'six.x+=y x 'six.x+y y #t))

(define-runtime-macro (six.x-=y x y)
  (##infix-update-in-place 'six.x-=y x 'six.x-y y #t))

(define-runtime-macro (six.x//=y x y)
  (##infix-update-in-place 'six.x//=y x 'six.x//y y #t))

(define-runtime-macro (six.x/=y x y)
  (##infix-update-in-place 'six.x/=y x 'six.x/y y #t))

(define-runtime-macro (six.x<<=y x y)
  (##infix-update-in-place 'six.x<<=y x 'six.x<<y y #t))

(define-runtime-macro (six.x=y x y)
  (##infix-lvalue-access
   'six.x=y
   (##list x y)
   x
   (lambda (prepare fetch only-fetch store only-store)
     (let ((val (##gensym)))
       (prepare
        `(let ((,val ,y))
           ,(store val)
           ,val))))))

(define-runtime-macro (six.x>>=y x y)
  (##infix-update-in-place 'six.x>>=y x 'six.x>>y y #t))

(define-runtime-macro (six.x>>>=y x y)
  (##infix-update-in-place 'six.x>>>=y x 'six.x>>>y y #t))

(define-runtime-macro (six.x^=y x y)
  (##infix-update-in-place 'six.x^=y x 'six.x^y y #t))

(define-runtime-macro (|six.x\|=y| x y)
  (##infix-update-in-place '|six.x\|=y| x '|six.x\|y| y #t))

(define-runtime-macro (six.x:=y x y)
  (##infix-lvalue-access
   'six.x:=y
   (##list x y)
   x
   (lambda (prepare fetch only-fetch store only-store)
     (let ((val (##gensym)))
       (prepare
        `(let ((,val ,y))
           ,(store val)
           ,val))))))

(define-runtime-macro (|six.x,y| x y)
  `(begin ,x ,y))

(define-runtime-macro (six.cons expr1 expr2)
  `(cons ,expr1 ,expr2))

(define-runtime-macro (six.list expr1 expr2)
  `(cons ,expr1 ,expr2))

(define-runtime-macro (six.null)
  `'())

(define-runtime-macro (six.new identifier . args)
  (cond ((##infix-id identifier)
         =>
         (lambda (id)
           `(,(##string->symbol
               (##string-append "make-"
                                (##symbol->string id)))
             ,@args)))
        (else
         (##ill-formed-special-form 'six.new (##cons identifier args)))))

(define-runtime-macro (six.call func . args)
  `(,func ,@args))

(define-runtime-macro (six.index expr1 expr2)
  (##infix-lvalue-fetch (##list 'six.index expr1 expr2)))

(define-runtime-macro (six.arrow expr identifier)
  (##infix-lvalue-fetch (##list 'six.arrow expr identifier)))

(define-runtime-macro (six.dot expr identifier)
  (##infix-lvalue-fetch (##list 'six.dot expr identifier)))

(define-runtime-macro (six.literal value)
  `',value)

(define-runtime-macro (six.identifier identifier)
  (##infix-lvalue-fetch (##list 'six.identifier identifier)))

(define-runtime-macro (six.if expr stat1 . stat2)
  `(if ,expr ,stat1 ,@stat2))

(define-runtime-macro (six.while expr stat)
  (let ((loop (gensym)))
    `(let ,loop () (if ,expr (begin ,stat (,loop))))))

(define-runtime-macro (six.do-while stat expr)
  (let ((loop (gensym)))
    `(let ,loop () (begin ,stat (if ,expr (,loop))))))

(define-runtime-macro (six.for stat1 expr2 expr3 stat2)
  (if (and (##pair? stat1)
           (##null? (##cdr stat1))
           (##eq? (##car stat1) 'six.compound))
      (let* ((loop (gensym))
             (body `(begin ,stat2 ,@(if expr3 `(,expr3) '()) (,loop))))
        `(let ,loop ()
              ,(if expr2
                   `(if ,expr2 ,body)
                   body)))
      `(six.compound
        ,stat1
        (six.for (six.compound) ,expr2 ,expr3 ,stat2))))

(define-runtime-macro (six.compound . stats)
  (##infix-compound-expand 'six.compound stats))

(define-runtime-macro (six.procedure-body . stats)
  (##infix-compound-expand 'six.procedure-body stats))

(define-prim (##infix-compound-expand form-name stats)

  (define (expand lst1 lst2 first?)
    (cond ((##pair? lst1)
           (let ((stat (##car lst1)))
             (cond ((and (##pair? stat)
                         (##eq? (##car stat) 'six.define-procedure))
                    (expand (##cdr lst1)
                            (##cons stat lst2)
                            first?))
                   ((##not (##null? lst2))
                    `((let () ,@(##reverse lst2) ,@(expand lst1 '() #t))))
                   ((##infix-variable-binding stat)
                    =>
                    (lambda (binding)
                      `((let (,binding) ,@(expand (##cdr lst1) '() #t)))))
                   ((##null? (##cdr lst1))
                    (if (and (##eq? form-name 'six.procedure-body)
                             (##pair? stat)
                             (##eq? (##car stat) 'six.return))
                        (let ((rest (##cdr stat)))
                          (cond ((##null? rest)
                                 `((void)))
                                ((and (##pair? rest)
                                      (##null? (##cdr rest)))
                                 `(,(##car rest)))
                                (else
                                 `(,stat))))
                        `(,stat)))
                   (else
                    `(,stat ,@(expand (##cdr lst1) '() #f))))))
          (first?
           '((void)))
          (else
           '())))

  (if (##null? stats)
      `(void)
      `(begin ,@(expand stats '() #t))))

(define-runtime-macro (six.define-variable identifier type dims init)
  (cond ((##infix-variable-binding
          `(six.define-variable ,identifier ,type ,dims ,init))
         =>
         (lambda (binding)
           `(define ,@binding)))
        (else
         (##ill-formed-special-form 'six.define-variable
                                    (##list identifier
                                            type
                                            dims
                                            init)))))

(define-prim (##infix-variable-binding form)
  (if (and (##pair? form)
           (##eq? (##car form) 'six.define-variable))
      (let ((rest (##cdr form)))
        (if (##pair? rest)
            (let* ((identifier (##car rest))
                   (rest (##cdr rest)))
              (if (##pair? rest)
                  (let* ((type (##car rest))
                         (rest (##cdr rest)))
                    (if (##pair? rest)
                        (let* ((dims (##car rest))
                               (rest (##cdr rest)))
                          (if (##pair? rest)
                              (let* ((init (##car rest))
                                     (rest (##cdr rest)))
                                (cond ((and (##null? rest)
                                            (##infix-id identifier))
                                       =>
                                       (lambda (id)
                                         `(,id
                                           ,(if (##null? dims)
                                                init
                                                `(six.make-array ,init ,@dims)))))
                                      (else
                                       #f)))
                              #f))
                        #f))
                  #f))
            #f))
      #f))

(define-prim (six.make-array init . dims)
  (if (##pair? dims)

      (let loop1 ((lst dims) (i 2))
        (let ((dim1 (##car lst)))
          (macro-check-index dim1 i (six.make-array init . dims)
            (let* ((array (##make-vector dim1 init))
                   (rest (##cdr lst)))
              (if (##pair? rest)
                  (let loop2 ((j (##fx- dim1 1)))
                    (if (##fx< j 0)
                        array
                        (begin
                          (##vector-set! array j (loop1 rest (##fx+ i 1)))
                          (loop2 (##fx- j 1)))))
                  array)))))

      init))

(define-runtime-macro (six.define-procedure identifier proc)
  `(define ,(##infix-id identifier) ,proc))

(define-runtime-macro (six.procedure type params stat)
  `(lambda ,(##map (lambda (x) (##infix-id (##car x))) params)
     ,stat))

;; There is no predefined semantics for the following infix forms:
;;
;; (define-runtime-macro (six.label identifier stat)
;;   `(void))
;;
;; (define-runtime-macro (six.goto expr)
;;   `(void))
;;
;; (define-runtime-macro (six.switch expr stat)
;;   `(void))
;;
;; (define-runtime-macro (six.case expr stat)
;;   `(void))
;;
;; (define-runtime-macro (six.break)
;;   `(void))
;;
;; (define-runtime-macro (six.continue)
;;   `(void))
;;
;; (define-runtime-macro (six.return . expr)
;;   `(void))
;;
;; (define-runtime-macro (six.clause expr)
;;   `(void))
;;
;; (define-runtime-macro (six.x:-y x y)
;;   `(void))
;;
;; (define-runtime-macro (six.!)
;;   `(void))
;;
;; (define-runtime-macro (six.**x x)
;;   `(void))
;;
;; (define-runtime-macro (six.import x)
;;   `(void))
;;
;; (define-runtime-macro (six.from-import x y)
;;   `(void))
;;
;; (define-runtime-macro (six.from-import-* x)
;;   `(void))
;;
;; (define-runtime-macro (six.xinstanceofy x y)
;;   `(void))
;;
;; (define-runtime-macro (six.typeofx x)
;;   `(void))
;;
;; (define-runtime-macro (six.awaitx x)
;;   `(void))
;;
;; (define-runtime-macro (six.asyncx x)
;;   `(void))
;;
;; (define-runtime-macro (six.yieldx x)
;;   `(void))

;;;----------------------------------------------------------------------------

;;; Object encoding/decoding.

(define-prim (##object->encoding obj)
  (let* ((hi (##type-cast obj (macro-type-fixnum)))
         (lo (##type obj)))
    (##+ (##arithmetic-shift
          (if (##fx< hi 0) (##- hi ##bignum.2*min-fixnum) hi)
          2)
         lo)))

(define-prim (##encoding->object encoding)
  (let* ((hi (##arithmetic-shift encoding -2))
         (lo (##bitwise-and encoding 3))
         (x (if (##fixnum? hi) hi (##+ hi ##bignum.2*min-fixnum))))
    (##type-cast x lo)))

;;;============================================================================
