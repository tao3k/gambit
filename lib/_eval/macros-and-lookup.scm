(define (##cte-process-declare parent-cte src)
  (let ((decls (##cdr (##desourcify src))))
    (let loop ((cte parent-cte) (decls decls))
      (if (##pair? decls)
          (let ((decl (##car decls)))
            (if (##pair? decl)
                (let ((d (##car decl)))
                  (cond ((and (##eq? d 'proper-tail-calls)
                              (##null? (##cdr decl)))
                         (loop (##cte-decl cte 'proper-tail-calls #t)
                               (##cdr decls)))
                        ((and (##eq? d 'not)
                              (##pair? (##cdr decl))
                              (##eq? (##cadr decl) 'proper-tail-calls)
                              (##null? (##cddr decl)))
                         (loop (##cte-decl cte 'proper-tail-calls #f)
                               (##cdr decls)))
                        (else
                         (loop cte
                               (##cdr decls)))))
                (loop cte
                      (##cdr decls))))
          cte))))

(define (##cte-process-namespace parent-cte src)
  (##check-namespace src)
  (let ((forms (##cdr (##desourcify src))))
    (let loop ((cte parent-cte) (forms forms))
      (if (##pair? forms)
          (let ((form (##car forms)))
            (loop (##cte-add-namespace
                   cte
                   (##car form)
                   (##map (lambda (x)
                            (if (##symbol? x)
                                (##cons x x)
                                (##cons (##car x) (##cadr x))))
                          (##cdr form)))
                  (##cdr forms)))
          cte))))

(define (##cte-get-top-cte cte)
  (if (##cte-top? cte)
      cte
      (##cte-get-top-cte (##cte-parent-cte cte))))

(define (##cte-mutate-top-cte! cte proc)
  (let ((top-cte (##cte-get-top-cte cte)))
    (##cte-top-cte-set! top-cte (proc (##cte-top-cte top-cte)))))

(define (##make-top-cte)
  (let ((top-cte (##cte-top #f)))
    (##cte-top-cte-set! top-cte top-cte)
    top-cte))

(define (##top-cte-add-macro! top-cte name def)

  ;; a new macro is added at the tail with a mutation, because the code
  ;; compiled between two definitions keeps its CTE, so relinking for
  ;; each definition would retain a quadratic amount of memory; a
  ;; redefinition relinks, so code compiled before it keeps the old macro

  (let* ((top (##cte-top-cte top-cte))
         (global-name (##cte-global-macro-name top name)))
    (let loop ((prev-cte top-cte) (cte top))
      (cond ((##cte-top? cte)
             (##cte-parent-cte-set! prev-cte (##cte-macro cte global-name def)))
            ((and (##cte-macro? cte) (##eq? global-name (##cte-macro-name cte)))
             (##cte-top-cte-set! top-cte (##cte-add-macro top global-name def)))
            (else
             (loop cte (##cte-parent-cte cte)))))))

(define (##top-cte-add-macro-no-dups! top-cte name def)

  ;; this could be implemented as (##top-cte-add-macro! top-cte name def)
  ;; but we know that top-cte has no duplicates so just add the macro
  ;; at the tail with a mutation thus avoiding the allocation that
  ;; would be caused by a relinking

  (let* ((cte (##cte-top-cte top-cte))
         (global-name (##cte-global-macro-name cte name)))
    (let loop ((prev-cte top-cte) (cte cte))
      (if (##cte-top? cte)
          (##cte-parent-cte-set! prev-cte (##cte-macro cte global-name def))
          (loop cte (##cte-parent-cte cte))))))

(define (##top-cte-process-declare! top-cte src)
  (##cte-mutate-top-cte!
   top-cte
   (lambda (cte) (##cte-process-declare cte src))))

(define (##top-cte-process-namespace! top-cte src)
  (##cte-mutate-top-cte!
   top-cte
   (lambda (cte) (##cte-process-namespace cte src))))

(define (##top-cte-clone top-cte)
  (let ((new-top-cte (##cte-top #f)))

    (define (clone cte)
      (if (##cte-top? cte)
          new-top-cte
          (##cte-relink cte (clone (##cte-parent-cte cte)))))

    (##cte-top-cte-set! new-top-cte (clone (##cte-top-cte top-cte)))
    new-top-cte))

(define (##cte-lookup cte name)
  (##declare (inlining-limit 500)) ;; inline CTE access procedures
  (let loop1 ((name name) (full? (##full-name? name)) (cte cte) (up 0))
    (if (##cte-top? cte)
        (##vector 'not-found name)
        (let ((parent-cte (##cte-parent-cte cte)))
          (cond ((##cte-frame? cte)
                 (let loop2 ((vars (##cte-frame-vars cte))
                             (over 1))
                   (if (##pair? vars)
                       (let* ((var (##car vars))
                              (vn (if (##var-i? var)
                                      (##var-i-name var)
                                      (##var-c-name var))))
                         (if (and (##eq? name vn)
                                  (##eq? full? (##full-name? vn)))
                             (##vector 'var var up over)
                             (loop2 (##cdr vars)
                                    (##fx+ over 1))))
                       (loop1 name full? parent-cte (##fx+ up 1)))))
                ((##cte-macro? cte)
                 (if (##eq? name (##cte-macro-name cte))
                     (##vector 'macro name (##cte-macro-descr cte))
                     (loop1 name full? parent-cte up)))
                ((and (##not full?) (##cte-namespace? cte))
                 (let ((full-name (##cte-namespace-lookup cte name)))
                   (if full-name
                       (loop1 full-name #t parent-cte up)
                       (loop1 name #f parent-cte up))))
                (else
                 (loop1 name full? parent-cte up)))))))

(define (##cte-global-macro-name cte name)
  (if (##full-name? name)
      name
      (let loop ((cte cte))
        (if (##cte-top? cte)
            name
            (let ((parent-cte (##cte-parent-cte cte)))
              (cond ((##cte-namespace? cte)
                     (let ((full-name (##cte-namespace-lookup cte name)))
                       (or full-name
                           (loop parent-cte))))
                    (else
                     (loop parent-cte))))))))

(define (##cte-namespace-lookup cte name)
  (let ((aliases (##cte-namespace-aliases cte)))
    (if (##null? aliases)
        (##make-full-name (##cte-namespace-prefix cte) name)
        (let ((a (##assq name aliases)))
          (if a
              (##make-full-name (##cte-namespace-prefix cte) (##cdr a))
              #f)))))

(define ##namespace-separators '(#\#))

(define-prim (##namespace-separators-set! x)
  (set! ##namespace-separators x))

(define (##namespace-separator-index str)
  (let loop ((i (##fx- (##string-length str) 1)))
    (if (##fx< i 0)
        -1
        (if (##memv (##string-ref str i) ##namespace-separators)
            i
            (loop (##fx- i 1))))))

(define (##full-name? sym) ;; full name if it contains a namespace separator
  (##fx>= (##namespace-separator-index (##symbol->string sym)) 0))

(define (##namespace-split sym)
  (let* ((str (##symbol->string sym))
         (i (##fx+ 1 (##namespace-separator-index str))))
    (##cons (##substring str 0 i)
            (##string->symbol
             (##substring str i (##string-length str))))))

(define (##make-full-name prefix sym)
  (if (##fx= (##string-length prefix) 0)
      sym
      (##string->symbol (##string-append prefix (##symbol->string sym)))))

(define (##namespace-valid? str)

  ;; non-null name followed by a namespace separator at end is
  ;; valid as is the special prefix ""

  (let ((len (##string-length str)))
    (or (##fx= len 0)
        (and (##not (##fx< len 2))
             (##memq (##string-ref str (##fx- len 1))
                     ##namespace-separators)))))

(define (##var-lookup cte src)
  (let* ((name (##source-code src))
         (ind (##cte-lookup cte name)))
    (case (##vector-ref ind 0)
      ((not-found)
       (let ((var (##vector-ref ind 1)))
         (mk-glo-access src var)))
      ((var)
       (let ((var (##vector-ref ind 1))
             (up (##vector-ref ind 2))
             (over (##vector-ref ind 3)))
         (mk-loc-access src var up over)))
      (else
       (##raise-expression-parsing-exception
        'macro-used-as-variable
        src
        name)))))

(define (##make-macro-descr def-syntax? size expander expander-src)
  (##vector def-syntax? size expander expander-src))

(define (##macro-descr-def-syntax? descr)
  (##vector-ref descr 0))

(define (##macro-descr-size descr)
  (##vector-ref descr 1))

(define (##macro-descr-expander descr)
  (##vector-ref descr 2))

(define (##macro-descr-expander-src descr)
  (##vector-ref descr 3))

(define-prim (##macro-lookup cte name)
  (and (##symbol? name)
       (let ((ind (##cte-lookup cte name)))
         (case (##vector-ref ind 0)
           ((not-found)
            (##vector-ref ind 1))
           ((macro)
            (##vector-ref ind 2))
           (else
            name)))))

(define-prim (##macro-lookup-set! x)
  (set! ##macro-lookup x))

(define-prim (##macro-expand cte src descr)
  (##shape src src (##macro-descr-size descr))
  (##sourcify
   (if (##macro-descr-def-syntax? descr)
       ((##macro-descr-expander descr) src)
       (##apply (##macro-descr-expander descr)
                (##cdr (##desourcify src))))
   src))

(define-prim (##macro-expand-set! x)
  (set! ##macro-expand x))

(define-prim (##macro-descr src def-syntax?)

  (define (err)
    (##raise-expression-parsing-exception
     'ill-formed-macro-transformer
     src))

  (define (make-descr size)
    (let ((expander (##eval-top src ##interaction-cte)))
      (if (##not (##procedure? expander))
          (err)
          (##make-macro-descr def-syntax? size expander src))))

  (if def-syntax?
      (make-descr -1)
      (let ((code (##source-code src)))
        (if (and (##pair? code)
                 (##memq (##source-code (##sourcify (##car code) src))
                         '(##lambda lambda)))
            (begin
              (##shape src src -3)
              (make-descr (##form-size (##sourcify (##cadr code) src))))
            (err)))))

(define-prim (##macro-descr-set! x)
  (set! ##macro-descr x))

(define (##form-size parms-src)
  (let ((parms (##source-code parms-src)))
    (let loop ((lst parms) (n 1))
      (cond ((##pair? lst)
             (let ((parm (##source-code (##sourcify (##car lst) parms-src))))
               (if (##memq parm '(#!optional #!key #!rest))
                   (##fx- 0 n)
                   (loop (##cdr lst)
                         (##fx+ n 1)))))
            ((##null? lst)
             n)
            (else
             (##fx- 0 n))))))

(define (##cte-lookup-decl cte name default-value)
  (##declare (inlining-limit 500)) ;; inline CTE access procedures
  (let loop ((cte cte))
    (if (##cte-top? cte)
        default-value
        (let ((parent-cte (##cte-parent-cte cte)))
          (if (and (##cte-decl? cte)
                   (##eq? name (##cte-decl-name cte)))
              (##cte-decl-value cte)
              (loop parent-cte))))))

(define (##tail-call? cte tail?)
  (and tail?
       (##cte-lookup-decl cte 'proper-tail-calls #t)))

;;;----------------------------------------------------------------------------

;;; Utilities

(define (##self-eval? val)
  (or (##complex? val)
      (##string? val)
      (##char? val)
      (##keyword? val)
      (##memq val
              '(#f
                #t
                #!eof
                #!void
                #!unbound
                #!unbound2
                #!optional
                #!key
                #!rest
                ))
      (##eq? val (macro-missing-argument-obj))
      (##vector? val)
      (##u8vector? val)
      (macro-if-s8vector  (##s8vector? val)  #f)
      (macro-if-u16vector (##u16vector? val) #f)
      (macro-if-s16vector (##s16vector? val) #f)
      (macro-if-u32vector (##u32vector? val) #f)
      (macro-if-s32vector (##s32vector? val) #f)
      (macro-if-u64vector (##u64vector? val) #f)
      (macro-if-s64vector (##s64vector? val) #f)
      (macro-if-f32vector (##f32vector? val) #f)
      (##f64vector? val)))

(define (##variable src)
  (let ((code (##source-code src)))
    (if (##not (##symbol? code))
        (##raise-expression-parsing-exception
         'id-expected
         src))))

(define (##shape src x size)
  (if (##not (##shape? x size))
      (##raise-ill-formed-special-form src)))

(define (##raise-ill-formed-special-form src)
  (##raise-expression-parsing-exception
   'ill-formed-special-form
   src))

(define (##shape? x size)
  (let* ((code (##source-code x))
         (n (##proper-length code)))
    (and n
         (if (##fx< 0 size)
             (##fx= n size)
             (##not (##fx< n (##fx- 0 size)))))))

(define (##proper-length lst)
  (let loop ((lst lst) (n 0))
    (cond ((##pair? lst) (loop (##cdr lst) (##fx+ n 1)))
          ((##null? lst) n)
          (else          #f))))

(define ##include-source-cache #f)

(define (##include-file-as-a-begin-expr src)

  (define (include-file fn-src ci?)
    (let* ((filename-src (##sourcify fn-src src))
           (filename (##source-code filename-src)))
      (if (##string? filename)

          (let* ((relative-to-path
                  (##source-path src))
                 (cache ##include-source-cache))
            (if (and cache
                     relative-to-path
                     (##eq? (##current-readtable) (##cdr cache)))
                (let* ((key (##vector filename relative-to-path ci?))
                       (hit (##table-ref (##car cache) key #f)))
                  (if hit
                      hit
                      (let* ((path
                              (##path-reference filename relative-to-path))
                             (x
                              (##read-all-as-a-begin-expr-from-path
                               path
                               (##current-readtable)
                               ##wrap-datum
                               ##unwrap-datum
                               (if ci? #t '()))))
                        (if (##fixnum? x)
                            (##raise-expression-parsing-exception
                             'cannot-open-file
                             src
                             path)
                            (let ((res (##vector-ref x 1)))
                              (##table-set! (##car cache) key res)
                              res)))))
                (let* ((path
                        (##path-reference filename relative-to-path))
                       (x
                        (##read-all-as-a-begin-expr-from-path
                         path
                         (##current-readtable)
                         ##wrap-datum
                         ##unwrap-datum
                         (if ci? #t '()))))
                  (if (##fixnum? x)
                      (##raise-expression-parsing-exception
                       'cannot-open-file
                       src
                       path)
                      (##vector-ref x 1)))))

          (##raise-expression-parsing-exception
           'filename-expected
           filename-src))))

  (let* ((code (##source-code src))
         (ci? (##eq? (##source-code (##sourcify (##car code) src))
                     '##include-ci))
         (lst (##map (lambda (fn-src) (include-file fn-src ci?))
                     (##cdr code))))
    (if (and (##pair? lst) (##null? (##cdr lst)))
        (##car lst)
        (##make-source
         (##cons '##begin lst)
         (##source-locat src)))))

(define (##read-all-as-a-begin-expr-from-path
         path
         #!optional
         (readtable (##current-readtable))
         (wrap ##wrap-datum)
         (unwrap ##unwrap-datum)
         (case-conversion? '())
         (raise-exception? #t))

  (define (fail)
    (and raise-exception?
         (##fail-check-string 1 open-input-file path)))

  (##make-input-path-psettings
   (##list 'path: path
           'eol-encoding: 'cr-lf)
   fail
   (lambda (psettings)
     (let ((path (macro-psettings-path psettings)))
       (if (##not path)
           (fail)
           (##read-all-as-a-begin-expr-from-psettings
            psettings
            path
            readtable
            wrap
            unwrap
            case-conversion?
            raise-exception?))))))

(define (##read-all-as-a-begin-expr-from-psettings
         psettings
         path-or-settings
         #!optional
         (readtable (##current-readtable))
         (wrap ##wrap-datum)
         (unwrap ##unwrap-datum)
         (case-conversion? '())
         (raise-exception? #t))

  (define (fail)
    (and raise-exception?
         (##fail-check-string-or-settings '(1 . path-or-settings) open-input-file path-or-settings)))

  (let ((path (macro-psettings-path psettings)))
    (if (##not path)
        (fail)
        (##open-file-generic-from-psettings
         psettings
         #f
         (lambda (port resolved-path)
           (if (##fixnum? port)
               port
               (##read-all-as-a-begin-expr-from-port
                port
                readtable
                wrap
                unwrap
                (or (##path->start-syntax path)
                    (macro-readtable-start-syntax readtable))
                #t
                case-conversion?
                raise-exception?)))
         open-input-file
         path-or-settings))))

(define (##path->start-syntax path)
  (let ((x (##assoc (##path-extension path) ##scheme-file-extensions)))
    (and x
         (##cdr x))))

(define (##read-all-as-a-begin-expr-from-port
         port
         #!optional
         (readtable (##current-readtable))
         (wrap ##wrap-datum)
         (unwrap ##unwrap-datum)
         (start-syntax '()) ;; default to readtable start syntax
         (close-port? #t)
         (case-conversion? '()) ;; default to readtable case conversion
         (raise-exception? #t))
  (##with-exception-catcher
   (lambda (exc)
     (if close-port?
         (##close-input-port port))
     (and raise-exception?
          (macro-raise exc)))
   (lambda ()
     (let ((rt
            (##readtable-copy-shallow readtable)))
       (if (##not (##eq? start-syntax '())) ;; do not default to readtable?
           (macro-readtable-start-syntax-set! rt start-syntax))
       (let* ((re
               (##make-readenv port rt wrap unwrap #t case-conversion? #f))
              (head
               (##cons (wrap re '##begin)
                       '())) ;; tail will be replaced with expressions read
              (expr
               (wrap re head))
              (first
               (##read-datum-or-eof re))
              (rest
               (if (##eof-object? first)
                   '()
                   (##read-all re ##read-datum-or-eof))))
         (if close-port?
             (##close-input-port port))
         (if (##not (##eof-object? first))
             (##set-cdr! head
                         (if (##eq? first (##script-marker))
                             rest
                             (##cons first rest))))
         (let* ((sl (macro-readenv-script-line re))
                (script-line (and (##string? sl) sl)))
           (##vector script-line
                     expr
                     (##port-name port))))))))

(define (##read-all-as-a-begin-expr-from-string
         content
         #!optional
         (name #f)
         (line #f)
         (col #f)
         (readtable (##current-readtable))
         (wrap ##wrap-datum)
         (unwrap ##unwrap-datum)
         (start-syntax '()) ;; default to readtable start syntax
         (case-conversion? '()) ;; default to readtable case conversion
         (raise-exception? #t))
  (##call-with-input-string
   content
   (lambda (port)
     (if name
         (##port-name-set! port name))
     (if line
         (##input-port-line-set! port line))
     (if col
         (##input-port-column-set! port col))
     (##read-all-as-a-begin-expr-from-port
      port
      readtable
      wrap
      unwrap
      start-syntax
      case-conversion?
      raise-exception?))))

;;;----------------------------------------------------------------------------

;;; Compiler's main entry

(define-prim (##expand-source src)
  src)

(define-prim (##expand-source-set! x)
  (set! ##expand-source x))

(define (##compile-top top-cte src)
  (##call-with-values
   (lambda ()
     (##compile-in-new-compilation-ctx
      top-cte
      src
      #f
      (lambda (cte src tail?)
        (let ((tail? #f))
          (##comp-top top-cte src tail?)))))
   ##extract-demand-modules))

(define (##compile-inner cte src)
  (##call-with-values
   (lambda ()
     (##compile-in-new-compilation-ctx
      cte
      src
      #f
      (lambda (cte src tail?)
        (macro-gen ##gen-top src
          (##comp-inner
           (##cte-frame-i cte (##list (macro-self-var)))
           src
           tail?)))))
   ##extract-demand-modules))

(define (##extract-demand-modules code comp-ctx)
  (##cons code
          (macro-compilation-ctx-demand-modules comp-ctx)))

(define (##setup-requirements-and-run c rte)
  (##load-modules (##cdr c))
  (macro-code-run (##car c)))

;;;----------------------------------------------------------------------------

;;; Handling of compilation context.

(define ##compilation-scope;;TODO: deprecated interface
  (##make-parameter #f))

(define ##compilation-ctx
  (##make-parameter #f))

(##define-macro (macro-interpreter-target)
  (let ((target (##compilation-target)))
    `'(,target)))

(define (##compile-in-new-compilation-ctx cte src tail? proc)
  (##call-with-values
   (lambda ()
     (##in-new-compilation-ctx
      (macro-interpreter-target)
      (lambda ()
        (proc cte (##expand-source src) tail?))))
   (lambda (code comp-ctx)
     (##values (##convert-source-to-locat! code)
               comp-ctx))))

(define (##convert-source-to-locat! code)

  (define (convert! container code)
    (let ((locat (##source-locat (macro-code-locat code)))) ;; get location
      (if (##locat? locat)
          (let ((new-container (##locat-container locat)))
            (if (##eq? container new-container)
                (convert2! container
                           (let ((start-position (##locat-start-position locat))
                                 (end-position (##locat-end-position locat)))
                             (if end-position
                                 (##cons start-position end-position)
                                 start-position))
                           code)
                (convert2! new-container
                           locat
                           code)))
          (convert2! container #f code))))

  (define (convert2! container locat-or-positions code)
    (macro-code-locat-set! code locat-or-positions)
    (let ((n (macro-code-length code)))
      (let loop ((i 0))
        (if (##fx< i n)
            (let ((x (macro-code-ref code i)))
              (if (macro-is-child-code? x code)
                  (begin
                    (convert! container x)
                    (loop (##fx+ i 1)))))))))

  (convert! #f code)
  code)

(define (##in-new-compilation-ctx target thunk)
  (let* ((comp-scope;;TODO: deprecated interface
          (##make-table-aux 0 (macro-absent-obj) #f #f ##eq?))
         (comp-ctx
          (macro-make-compilation-ctx target))
         (result
          (##parameterize1
           ##compilation-scope;;TODO: deprecated interface
           comp-scope
           (lambda ()
             (##parameterize1
              ##compilation-ctx
              comp-ctx
              thunk)))))
    (##values result
              comp-ctx)))

(define (##compilation-supply-modules-add! module-ref)
  (let ((ctx (##compilation-ctx)))
    (if (##not ctx)
        (##raise-not-in-compilation-context-exception
         ##compilation-supply-modules-add!
         module-ref)
        (macro-compilation-ctx-supply-modules-set!
         ctx
         (##add-to-set-ordered!
          (macro-compilation-ctx-supply-modules ctx)
          module-ref)))))

(define (##compilation-demand-modules-add! module-ref)
  (let ((ctx (##compilation-ctx)))
    (if (##not ctx)
        (##raise-not-in-compilation-context-exception
         ##compilation-demand-modules-add!
         module-ref)
        (macro-compilation-ctx-demand-modules-set!
         ctx
         (##add-to-set-ordered!
          (macro-compilation-ctx-demand-modules ctx)
          module-ref)))))

(define (##compilation-meta-info-add! key val)
  (let ((ctx (##compilation-ctx)))
    (if (##not ctx)
        (##raise-not-in-compilation-context-exception
         ##compilation-meta-info-add!
         key
         val)
        (let ((meta-info (macro-compilation-ctx-meta-info ctx)))
          (##meta-info-add! meta-info key val)))))

(define (##compilation-module-aliases-add! alias)
  (let ((ctx (##compilation-ctx)))
    (if (##not ctx)
        (##raise-not-in-compilation-context-exception
         ##compilation-module-aliases-add!
         alias)
        (let ((module-aliases (macro-compilation-ctx-module-aliases ctx)))
          (macro-compilation-ctx-module-aliases-set!
           ctx
           (##extend-module-aliases alias module-aliases))))))

(define (##compilation-target)
  (let ((ctx (##compilation-ctx)))
    (if (##not ctx)
        (##raise-not-in-compilation-context-exception
         compilation-target)
        (macro-compilation-ctx-target ctx))))

(define (compilation-target)
  (##compilation-target))

(define (##compilation-extra-info)
  (let ((ctx (##compilation-ctx)))
    (if (##not ctx)
        (##raise-not-in-compilation-context-exception
         ##compilation-extra-info)
        (macro-compilation-ctx-extra-info ctx))))

(define (##make-extra-info)
  (##make-table-aux 0 (macro-absent-obj) #f #f ##eq?))

(define (##make-import-cache)
  (##make-table-aux 0 (macro-absent-obj) #f #f ##eq?))

(define ##default-module-aliases '())

