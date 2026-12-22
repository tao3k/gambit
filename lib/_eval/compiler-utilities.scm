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

(define (##include-file-as-a-begin-expr src)

  (define (include-file fn-src ci?)
    (let* ((filename-src (##sourcify fn-src src))
           (filename (##source-code filename-src)))
      (if (##string? filename)

          (let* ((relative-to-path
                  (##source-path src))
                 (path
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
                (##vector-ref x 1)))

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

(define (##default-module-aliases-set! x)
  (set! ##default-module-aliases x))

(define (##extend-module-aliases alias module-aliases)
  (##cons alias module-aliases))

(define (##make-meta-info)
  (##make-table-aux 0 (macro-absent-obj) #f #f ##eq?))

(define (##meta-info->alist meta-info)
  (##table->list meta-info)) ;; TODO: sort the list

(define (##meta-info-add! meta-info key val)
  (##table-set! meta-info key (##meta-info-combine! meta-info key val)))

(define (##meta-info-combine! meta-info key val)
  (case key
    ((script-line)
     ;; just keep the last value
     (##list val))
    ((cc-options ld-options ld-options-prelude pkg-config pkg-config-path)
     ;; the meta-info is an ordered-set
     (##add-to-set-ordered! (##table-ref meta-info key '()) val))
    (else
     ;; the default is to accumulate all the meta-info in a list
     (##add-to-tail! (##table-ref meta-info key '()) val))))

(define (##add-to-tail! lst obj)
  (if (##pair? lst)
      (begin
        (##set-cdr! (##last-pair lst) (##list obj))
        lst)
      (##list obj)))

(define (##add-to-set-ordered! ordered-set obj)
  (if (##pair? ordered-set)
      (let loop ((lst ordered-set))
        (if (##not (##equal? (##car lst) obj))
            (let ((rest (##cdr lst)))
              (if (##pair? rest)
                  (loop rest)
                  (begin
                    ;; obj not in ordered set, so add it at end of list
                    (##set-cdr! lst (##list obj))
                    ordered-set)))
            ordered-set)) ;; obj already in the ordered set
      (##list obj))) ;; ordered set was empty, so create singleton set

(define (##compilation-module-ref-set! module-ref)
  (let ((ctx (##compilation-ctx)))
    (if (##not ctx)
        (##raise-not-in-compilation-context-exception
         ##compilation-module-ref-set!
         module-ref)
        (macro-compilation-ctx-module-ref-set! ctx module-ref))))

