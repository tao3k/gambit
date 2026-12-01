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

