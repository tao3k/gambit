;;;============================================================================

;;; File: "_eval.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

;;;============================================================================

;;(##define-macro (macro-step! leapable? handler-index vars . body) `(let () ,@body)) ;; disable single-stepping

;;;============================================================================

;;; Implementation of exceptions.

(implement-library-type-expression-parsing-exception)

(define-prim (##raise-expression-parsing-exception kind source . parameters)
  (macro-abort
   (macro-make-expression-parsing-exception kind source parameters)))

(implement-library-type-unbound-global-exception)

(define-prim (##raise-unbound-global-exception code rte variable)
  (macro-raise
   (macro-make-unbound-global-exception code rte variable)))

(implement-library-type-not-in-compilation-context-exception)

(define-prim (##raise-not-in-compilation-context-exception proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   #f
   #f
   #f
   (lambda (procedure arguments dummy1 dummy2 dummy3)
     (macro-raise
      (macro-make-not-in-compilation-context-exception
       procedure
       arguments)))))

;;;----------------------------------------------------------------------------

(define (##make-code* code-prc cte src stepper lst n)
  (let ((code (##make-vector (##fx+ (##length lst) (##fx+ n 5)) #f)))
    (##vector-set! code 0 #f)
    (##vector-set! code 1 code-prc)
    (##vector-set! code 2 cte)
    (##vector-set! code 3 src)
    (##vector-set! code 4 stepper)
    (let loop ((i 0) (l lst))
      (if (##pair? l)
          (let ((child (##car l)))
            (##vector-set! child 0 code)
            (macro-code-set! code i child)
            (loop (##fx+ i 1) (##cdr l)))
          code))))

(define (##no-stepper)
  (macro-make-no-stepper))

(define ##current-stepper
  (##make-parameter (##no-stepper)))

;;;----------------------------------------------------------------------------

;;; Structure representing source code.

(define ##source1-marker '#(source1)) ;; source markers
(define ##source2-marker '#(source2))

(define (##make-source code locat)
  (if locat
      (let ((container (##locat-container locat))
            (start-position (##locat-start-position locat))
            (end-position (##locat-end-position locat)))
        (if end-position
            (##vector ##source1-marker
                      code
                      container
                      start-position
                      end-position)
            (##vector ##source1-marker
                      code
                      container
                      start-position)))
      (##vector ##source1-marker
                code
                #f
                #f)))

(define (##sourcify x src)
  (if (##source? x)
      x
      (##sourcify-aux2 x src)))

(define (##sourcify-aux1 code src)
  (##vector ##source1-marker
            code
            (##vector-ref src 2)
            (##vector-ref src 3)))

(define (##sourcify-aux2 code src)
  (##vector ##source2-marker
            code
            (##vector-ref src 2)
            (##vector-ref src 3)))

(define (##sourcify-deep x src)
  (cond ((##not (or (##pair? x) (##vector? x) (##box? x)))
         (##sourcify-aux1 x src))
        ((and (##source? x)
              (let ((c (##source-code x)))
                (##not (or (##pair? c) (##vector? c) (##box? c)))))
         x)
        (else
         (let ((any-shared? #f)
               (visited #f)
               (small (##make-vector 16 #f))
               (small-n 0))

           (define (promote!)
             (let ((t (##make-table-aux 0 (macro-absent-obj) #f #f ##eq?)))
               (let loop ((i (##fx- small-n 1)))
                 (if (##fx>= i 0)
                     (begin
                       (##table-set! t (##vector-ref small i) 1)
                       (loop (##fx- i 1)))))
               (set! visited t)))

           ;; Single-visit sharing/cycle detection: 0=unvisited, 1=seen, 2=shared/cyclic.
           ;; Small trees (<= 16 compound nodes) stay in the inline vector with zero hash allocation.
           (define (visit obj)
             (if visited
                 (let ((s (##table-ref visited obj 0)))
                   (if (##fx= s 0)
                       (begin
                         (##table-set! visited obj 1)
                         #t)
                       (begin
                         (if (##fx= s 1)
                             (begin
                               (##table-set! visited obj 2)
                               (set! any-shared? #t)))
                         #f)))
                 (let loop ((i (##fx- small-n 1)))
                   (if (##fx< i 0)
                       (if (##fx< small-n 16)
                           (begin
                             (##vector-set! small small-n obj)
                             (set! small-n (##fx+ small-n 1))
                             #t)
                           (begin
                             (promote!)
                             (##table-set! visited obj 1)
                             #t))
                       (if (##eq? (##vector-ref small i) obj)
                           (begin
                             (promote!)
                             (##table-set! visited obj 2)
                             (set! any-shared? #t)
                             #f)
                           (loop (##fx- i 1)))))))

           (define (analyze-pair p)
             (and (visit p)
                  (begin
                    (analyze (##car p))
                    (analyze-list (##cdr p)))))

           (define (analyze-list lst)
             (cond ((##pair? lst)
                    (analyze-pair lst))
                   ((##not (##null? lst))
                    (analyze lst))))

           (define (analyze-vector v)
             (and (visit v)
                  (let loop ((i (##fx- (##vector-length v) 1)))
                    (if (##fx>= i 0)
                        (begin
                          (analyze (##vector-ref v i))
                          (loop (##fx- i 1)))))))

           (define (analyze-box b)
             (and (visit b)
                  (analyze (##unbox b))))

           (define (analyze obj)
             (cond ((##source? obj)
                    (and (visit obj)
                         (analyze (##source-code obj))))
                   ((##pair? obj)
                    (analyze-pair obj))
                   ((##vector? obj)
                    (analyze-vector obj))
                   ((##box? obj)
                    (analyze-box obj))))

           ;; Fast zero-hash-table reconstruction when no sharing or cycle exists.
           (define (tree-pair p src)
             (let* ((a (##car p))
                    (d (##cdr p))
                    (sa (tree-walk a src))
                    (sd (tree-list d src)))
               (if (and (##eq? a sa) (##eq? d sd))
                   p
                   (##cons sa sd))))

           (define (tree-list lst src)
             (cond ((##pair? lst)
                    (tree-pair lst src))
                   ((##null? lst)
                    '())
                   (else
                    (tree-walk lst src))))

           (define (tree-vector v src)
             (let* ((len (##vector-length v))
                    (new-v (##make-vector len 0))
                    (same? #t))
               (let loop ((i (##fx- len 1)))
                 (if (##fx< i 0)
                     (if same? v new-v)
                     (let* ((e (##vector-ref v i))
                            (s (tree-walk e src)))
                       (if (##not (##eq? s e))
                           (set! same? #f))
                       (##vector-set! new-v i s)
                       (loop (##fx- i 1)))))))

           (define (tree-box b src)
             (let* ((val (##unbox b))
                    (new-val (tree-walk val src)))
               (if (##eq? new-val val)
                   b
                   (##box new-val))))

           (define (tree-aux obj src)
             (cond ((##pair? obj)
                    (tree-pair obj src))
                   ((##vector? obj)
                    (tree-vector obj src))
                   ((##box? obj)
                    (tree-box obj src))
                   (else
                    obj)))

           (define (tree-walk obj src)
             (if (##source? obj)
                 (let* ((code (##source-code obj))
                        (code2 (tree-aux code obj)))
                   (if (##eq? code2 code)
                       obj
                       (##sourcify-aux1 code2 obj)))
                 (##sourcify-aux1 (tree-aux obj src) src)))

           ;; General sharing/cycle-preserving reconstruction.
           (define (shared-pair p src)
             (let* ((a (##car p))
                    (d (##cdr p))
                    (sa (shared-walk a src))
                    (sd (shared-list d src)))
               (if (and (##eq? a sa) (##eq? d sd))
                   p
                   (##cons sa sd))))

           (define (shared-list lst src)
             (cond ((##pair? lst)
                    (let ((st (##table-ref visited lst 0)))
                      (if (##not (##fixnum? st))
                          (##source-code st)
                          (if (##fx= st 2)
                              (##source-code (shared-walk lst src))
                              (shared-pair lst src)))))
                   ((##null? lst)
                    '())
                   (else
                    (shared-walk lst src))))

           (define (shared-vector v src)
             (let* ((len (##vector-length v))
                    (new-v (##make-vector len 0))
                    (same? #t))
               (let loop ((i (##fx- len 1)))
                 (if (##fx< i 0)
                     (if same? v new-v)
                     (let* ((e (##vector-ref v i))
                            (s (shared-walk e src)))
                       (if (##not (##eq? s e))
                           (set! same? #f))
                       (##vector-set! new-v i s)
                       (loop (##fx- i 1)))))))

           (define (shared-box b src)
             (let* ((val (##unbox b))
                    (new-val (shared-walk val src)))
               (if (##eq? new-val val)
                   b
                   (##box new-val))))

           (define (shared-aux obj src)
             (cond ((##pair? obj)
                    (shared-pair obj src))
                   ((##vector? obj)
                    (shared-vector obj src))
                   ((##box? obj)
                    (shared-box obj src))
                   (else
                    obj)))

           (define (shared-walk obj src)
             (if (##not (or (##pair? obj) (##vector? obj) (##box? obj)))
                 (##sourcify-aux1 obj src)
                 (let ((st (##table-ref visited obj 0)))
                   (if (##not (##fixnum? st))
                       st
                       (if (##source? obj)
                           (let* ((code (##source-code obj))
                                  (st-code
                                   (if (or (##pair? code) (##vector? code) (##box? code))
                                       (##table-ref visited code 0)
                                       0)))
                             (if (##not (##fixnum? st-code))
                                 st-code
                                 (if (or (##fx= st 2) (##fx= st-code 2))
                                     (let ((wrapper (##sourcify-aux1 #f obj)))
                                       (##table-set! visited obj wrapper)
                                       (##table-set! visited code wrapper)
                                       (let ((code2 (shared-aux code obj)))
                                         (##source-code-set! wrapper code2))
                                       wrapper)
                                     (let ((code2 (shared-aux code obj)))
                                       (if (##eq? code2 code)
                                           obj
                                           (##sourcify-aux1 code2 obj))))))
                           (if (##fx= st 2)
                               (let ((wrapper (##sourcify-aux1 #f src)))
                                 (##table-set! visited obj wrapper)
                                 (let ((code2 (shared-aux obj src)))
                                   (##source-code-set! wrapper code2))
                                 wrapper)
                               (let ((code2 (shared-aux obj src)))
                                 (##sourcify-aux1 code2 src))))))))

           (analyze x) ;; determine if there is sharing or cycles

           (if any-shared?
               (shared-walk x src)
               (tree-walk x src))))))

(define (##source? x)
  (and (##vector? x)
       (##fx< 0 (##vector-length x))
       (let ((y (##vector-ref x 0)))
         (and (##vector? y)
              (##fx= 1 (##vector-length y))
              (let ((z (##vector-ref y 0)))
                (or (##eq? z 'source1)
                    (##eq? z 'source2)))))))

(define (##source-code src)
  (##vector-ref src 1))

(define (##source-code-set! src code)
  (##vector-set! src 1 code))

(define (##source-locat src)
  (let ((container (##vector-ref src 2)))
    (if container
        (if (##fx>= (##vector-length src) 5)
            (##make-locat container
                          (##vector-ref src 3)
                          (##vector-ref src 4))
            (##make-locat container
                          (##vector-ref src 3)
                          #f))
        #f)))

(define (##source-path src)
  (let ((locat
         (##source-locat src)))
    (and locat
         (##container->path (##locat-container locat)))))

(define (##source-strip x)
  (if (##source? x)
      (##source-code x)
      x))

(define (##desourcify src)
  (let ((visited (##make-table-aux 0 (macro-absent-obj) #f #f ##eq?)))

    (define (share x)
      (##table-ref visited x #f))

    (define (desourcify-pair p)
      (or (share p)
          (let ((new-p (##cons #f #f)))
            (##table-set! visited p new-p)
            (##set-car! new-p (desourcify (##car p)))
            (##set-cdr! new-p (desourcify-list (##cdr p)))
            new-p)))

    (define (desourcify-list lst)
      (cond ((##pair? lst)
             (desourcify-pair lst))
            ((##null? lst)
             '())
            (else
             (desourcify lst))))

    (define (desourcify-vector v)
      (or (share v)
          (let* ((len (##vector-length v))
                 (new-v (##make-vector len 0)))
            (##table-set! visited v new-v)
            (let loop ((i (##fx- len 1)))
              (if (##fx< i 0)
                  new-v
                  (begin
                    (##vector-set! new-v i (desourcify (##vector-ref v i)))
                    (loop (##fx- i 1))))))))

    (define (desourcify-box b)
      (or (share b)
          (let ((new-b (##box #f)))
            (##table-set! visited b new-b)
            (##set-box! new-b (desourcify (##unbox b)))
            new-b)))

    (define (desourcify src)
      (if (##source? src)
          (let ((code (##source-code src)))
            (if (##eq? (##vector-ref (##vector-ref src 0) 0) 'source2)
                code
                (cond ((##pair? code)
                       (desourcify-list code))
                      ((##vector? code)
                       (desourcify-vector code))
                      ((##box? code)
                       (desourcify-box code))
                      (else
                       code))))
          src))

    (desourcify src)))

(define (##make-alias-syntax alias)
  (lambda (src)
    (let ((locat (##source-locat src)))
      (##make-source
       (##cons (##make-source alias locat)
               (##cdr (##source-code src)))
       locat))))

;;;----------------------------------------------------------------------------

;; A "locat" object represents a source code location.  The location
;; is a 2 or 3 element vector composed of the container of the source code
;; (a file, a text editor window, etc) and one or two positions within that
;; container (a character offset, a line/column index, a text
;; bookmark, an expression, etc). When there are two positions they
;; are the start and end positions of the source code location.
;;
;; Source code location containers and positions can be encoded with
;; any concrete type, except that positions cannot be pairs.  The
;; procedure "##container->path" takes a container object and returns
;; #f if the container does not denote a file, otherwise it returns the
;; absolute path of the file as a string.  The procedure
;; "##container->id" takes a container object and returns a string that
;; can be used to identify the container when it is not a file
;; (e.g. the name of a text editor window).  The procedure
;; "##position->filepos" takes a position object and returns a fixnum
;; encoding the line and column position (see function ##make-filepos).

(define-prim (##readenv->locat re)
  (let ((container
         (or (macro-readenv-container re)
             (let ((c
                    (##port-name->container
                     (##port-name (macro-readenv-port re)))))
               (macro-readenv-container-set! re c)
               c))))
    (##make-locat container
                  (##filepos->position
                   (macro-readenv-filepos re))
                  (and ##locat-with-end-position?
                       (##filepos->position
                        (##readenv-current-filepos re))))))

(define ##locat-with-end-position? #t)

(define-prim (##locat-with-end-position?-set! x)
  (set! ##locat-with-end-position? x))

(define-prim (##make-locat container start-position end-position)
  (if end-position
      (##vector container start-position end-position)
      (##vector container start-position)))

(define-prim (##locat? x)
  (##vector? x))

(define-prim (##locat-container locat)
  (let ((container (##vector-ref locat 0)))
    (if (##source? container)
        (##locat-container (##source-locat container))
        container)))

(define-prim (##locat-start-position locat)
  (let ((container (##vector-ref locat 0)))
    (if (##source? container)
        (##locat-start-position (##source-locat container))
        (##vector-ref locat 1))))

(define-prim (##locat-end-position locat)
  (let ((container (##vector-ref locat 0)))
    (if (##source? container)
        (##locat-end-position (##source-locat container))
        (and (##fx= (##vector-length locat) 3)
             (##vector-ref locat 2)))))

(define-prim (##port-name->container port-name)
  ;; port-name is an arbitrary object and result is an arbitrary object
  (if (##string? port-name)
      (##path->container port-name)
      port-name))

(define ##path->container-hook #f)

(define-prim (##path->container-hook-set! x)
  (set! ##path->container-hook x))

(define-prim (##path->container path)
  ;; path is a string and result is an arbitrary object
  (let ((hook ##path->container-hook))
    (or (and (##procedure? hook)
             (hook path))
        path)))

(define ##container->path-hook #f)

(define-prim (##container->path-hook-set! x)
  (set! ##container->path-hook #f))

(define-prim (##container->path container)
  ;; container is an arbitrary object and result must be a string or #f
  (let ((x
         (let ((hook ##container->path-hook))
           (or (and (##procedure? hook)
                    (hook container))
               container))))
    (cond ((##string? x)
           x)
          (else
           #f))))

(define ##container->id-hook #f)

(define-prim (##container->id-hook-set! x)
  (set! ##container->id-hook x))

(define-prim (##container->id container)
  ;; container is an arbitrary object and result must be a string
  (let ((x
         (let ((hook ##container->id-hook))
           (and (##procedure? hook)
                (hook container)))))
    (cond ((##string? x)
           x)
          (else
           (##object->string container)))))

(define-prim (##position->filepos position)
  (cond ((##fixnum? position)
         position)
        (else
         0)))

(define-prim (##filepos->position filepos)
  filepos)

;;;============================================================================

;;; Compiler

;;;----------------------------------------------------------------------------

;;; Compile time environments

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; Representation of local variables (up and over) and global variables.

(##define-macro (mk-loc-access src var up over) `(##vector ,var ,up ,over))
(##define-macro (loc-access? x) `(##vector? ,x))
(##define-macro (loc-access-var x) `(##vector-ref ,x 0))
(##define-macro (loc-access-up x) `(##vector-ref ,x 1))
(##define-macro (loc-access-over x) `(##vector-ref ,x 2))

(##define-macro (mk-glo-access src id)
  `(##make-global-var ,id))

(##define-macro (glo-access? x)
  `(##not (##vector? ,x)))

(##define-macro (glo-access-ref var)
  `(##global-var-ref ,var))

(##define-macro (glo-access-set! var val)
  `(##global-var-set! ,var ,val))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; Representation of compile time environments

;; There are 4 types of structures in a compile time environment:
;;
;;    top        end of the environment and container for current state
;;    frame      binding context for variables
;;    macro      binding context for a macro
;;    namespace  binding context for a namespace

(define (##cte-top top-cte)
  (##vector top-cte))

(define (##cte-top? cte)
  (##fx= (##vector-length cte) 1))

(define (##cte-top-cte cte)
  (##vector-ref-acquire cte 0))

(define (##cte-top-cte-set! cte new-cte)
  (##vector-set! cte 0 new-cte))

(define (##cte-parent-cte cte)
  (##vector-ref cte 0))

(define (##cte-parent-cte-set! cte new-cte)
  (##vector-set! cte 0 new-cte))

(define (##cte-frame parent-cte vars)
  (##vector parent-cte vars))

(define (##cte-frame? cte)
  (##fx= (##vector-length cte) 2))

(define (##cte-frame-vars cte)
  (##vector-ref cte 1))

(define (##cte-frame-i parent-cte vars)
  (##cte-frame parent-cte
               vars)) ;; equivalent to: (map ##var-i vars)

(define (##var-i name)
  name)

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

(define (##cte-relink cte new-parent-cte)
  (if new-parent-cte
      (cond ((##cte-frame? cte)
             (##cte-frame new-parent-cte
                          (##cte-frame-vars cte)))
            ((##cte-macro? cte)
             (##cte-macro new-parent-cte
                          (##cte-macro-name cte)
                          (##cte-macro-descr cte)))
            ((##cte-decl? cte)
             (##cte-decl new-parent-cte
                         (##cte-decl-name cte)
                         (##cte-decl-value cte)))
            ((##cte-namespace? cte)
             (##cte-namespace new-parent-cte
                              (##cte-namespace-prefix cte)
                              (##cte-namespace-aliases cte))))
      #f))

(define (##cte-add-macro parent-cte name descr)

  (define (replace cte)
    (cond ((##cte-top? cte)
           (##cte-macro cte name descr))
          ((and (##cte-macro? cte) (##eq? name (##cte-macro-name cte)))
           (##cte-macro (##cte-parent-cte cte) name descr))
          (else
           (##cte-relink cte (replace (##cte-parent-cte cte))))))

  (replace parent-cte))

(define (##cte-add-namespace parent-cte prefix aliases)

  (define (replace cte)
    (cond ((##cte-top? cte)
           #f)
          ((##cte-namespace? cte)
           (if (##pair? (##cte-namespace-aliases cte))
               (replace (##cte-parent-cte cte))
               (##cte-namespace (##cte-parent-cte cte) prefix aliases)))
          (else
           #f))) ;; don't go beyond a frame, macro definition or declaration

  (if (##pair? aliases)
      (##cte-namespace parent-cte prefix aliases)
      (or (replace parent-cte)
          (##cte-namespace parent-cte prefix aliases))))

(define (##check-namespace src)
  (let ((code (##source-code src)))
    (let loop1 ((forms (##cdr code)))
      (cond ((##pair? forms)
             (let* ((form-src (##sourcify (##car forms) src))
                    (form (##source-code form-src)))
               (if (##not (##pair? form))
                   (##raise-expression-parsing-exception
                    'ill-formed-namespace
                    form-src)
                   (let* ((space-src (##sourcify (##car form) form-src))
                          (space (##source-code space-src)))
                     (if (##not (##string? space))
                         (##raise-expression-parsing-exception
                          'namespace-prefix-must-be-string
                          space-src)
                         (if (##not (##namespace-valid? space))
                             (##raise-expression-parsing-exception
                              'ill-formed-namespace-prefix
                              space-src)
                             (let loop2 ((lst (##cdr form)))
                               (cond ((##pair? lst)
                                      (let* ((alias-src
                                              (##sourcify (##car lst) form-src))
                                             (alias
                                              (##source-code alias-src)))
                                        (if (##not (or (##symbol? alias)
                                                       (and (##pair? alias)
                                                            (##pair? (##cdr alias))
                                                            (##null? (##cddr alias))
                                                            (##symbol?
                                                             (##source-code
                                                              (##sourcify (##car alias) form-src)))
                                                            (##symbol?
                                                             (##source-code
                                                              (##sourcify (##cadr alias) form-src))))))

                                            (##raise-expression-parsing-exception

                                             'ill-formed-namespace
                                             form-src))
                                        (loop2 (##cdr lst))))
                                     ((##not (##null? lst))
                                      (##raise-expression-parsing-exception
                                       'ill-formed-namespace
                                       form-src))
                                     (else
                                      (loop1 (##cdr forms)))))))))))
            ((##not (##null? forms))
             (##raise-expression-parsing-exception
              'ill-formed-namespace
              src))))))

