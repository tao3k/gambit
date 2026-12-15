;;;----------------------------------------------------------------------------

(define-prim (##search-setup-file
              rpath
              root
              #!optional
              (alt-name (macro-absent-obj)))

  (define (try-open fn)
    (##with-exception-handler
      (lambda (exn)
        #f)
      (lambda ()
        (##open-input-file fn))))

  (define (rpath-join p lst)
    (if (##pair? lst)
        (rpath-join
          (##path-expand p (##car lst))
          (##cdr lst))
        p))

  (define (parent-directory dir)
    (##path-directory
      (##path-strip-trailing-directory-separator
        dir)))

  (macro-force-vars (rpath root alt-name)
    (let ((name (if (##eq? alt-name (macro-absent-obj))
                  "_setup_.scm"
                  alt-name)))

      (let loop ((dir (if (##pair? rpath)
                          (rpath-join (##car rpath) (##cdr rpath))
                          "")))
        (let ((fn (##path-expand name (##path-expand dir root))))
          (let ((port (try-open fn)))
            (if port
              (##vector fn port)
              (and
                (##fx< 0 (##string-length dir))
                (loop (parent-directory dir))))))))))

(define-prim (##extend-aliases-from-rpath rpath root)

  (define (read-setup-file-from-port port)
    (let ((ret (##read-all-as-a-begin-expr-from-port
                  port
                  (##current-readtable)
                  ##wrap-datum
                  ##unwrap-datum #f #t)))
      (and (##vector? ret)
           (##vector-ref ret 1))))

  (let* ((result
          (##search-setup-file rpath root))
         (comp-ctx
          (##compilation-ctx))
         (module-aliases
          (if comp-ctx
              (macro-compilation-ctx-module-aliases comp-ctx)
              '())))
    (if (##vector? result)
        (let* ((port (##vector-ref result 1))
               (src (read-setup-file-from-port port)))
          (##deconstruct-call
           src
           -1
           (lambda srcs
             (##append
              module-aliases
              (##fold
               (lambda (decl-src base)
                 (let ((decl (##source-strip decl-src)))
                   (and (##pair? decl)
                        (case (##source-strip (##car decl))
                          ((##define-module-alias define-module-alias)
                           (##extend-module-aliases
                            (##validate-define-module-alias decl-src)
                            base))

                          (else base)))))
               '()
               srcs)))))
        module-aliases)))

(define-prim (##make-pattern-module-alias in-modref out-modref)
  (lambda (modref)
    (let* ((in-host (macro-modref-host in-modref))
           (in-tag (macro-modref-tag in-modref))
           (in-rpath (macro-modref-rpath in-modref))
           (out-host (macro-modref-host out-modref))
           (out-tag (macro-modref-tag out-modref))
           (out-rpath (macro-modref-rpath out-modref)))

      (if (and (##not out-host) out-tag (##null? out-rpath)
               (##not in-tag) (##pair? in-rpath)
               (##equal? (macro-modref-host modref) in-host)
               (##equal? (macro-modref-rpath modref) in-rpath))

          (macro-make-modref
           in-host
           out-tag
           in-rpath)

          (and (##equal? (macro-modref-host modref) in-host)
               (if in-tag
                   (##equal? (macro-modref-tag modref) in-tag)
                   #t)
               (let loop ((spath (##reverse (macro-modref-rpath modref)))
                          (ipath (##reverse in-rpath)))
                 (if (##pair? ipath)
                     (and (##pair? spath)
                          (##string=? (##car spath) (##car ipath))
                          (loop (##cdr spath) (##cdr ipath)))
                     ;; spath prefix matches so append rest of spath to alias
                     (let ((rpath (##append (##reverse spath) out-rpath)))
                       (and (##pair? rpath)
                            (macro-make-modref
                             out-host
                             (or out-tag (macro-modref-tag modref))
                             rpath))))))))))

(define (##apply-module-alias modref module-alias)
  (module-alias modref))

;;;----------------------------------------------------------------------------

;;; validate the define-module-alias and return the alias

(define-prim (##validate-define-module-alias src)

  (define (ill-formed-define-module-alias)
    (##raise-expression-parsing-exception
     'ill-formed-define-module-alias
     src))

  (define (module-alias->modref alias allow-empty-path?)
    (cond
      ((or (##symbol? alias)
           (##pair? alias))
       (let ((modref (##parse-module-ref alias allow-empty-path?)))
         (if (macro-modref? modref)
             modref
             (ill-formed-define-module-alias))))
      (else
        (ill-formed-define-module-alias))))

  (##deconstruct-call
    src
    3
    (lambda (in-src out-src)
      (let* ((in (##desourcify in-src))
             (out (##desourcify out-src))
             (in-modref (module-alias->modref in #f))
             (out-modref (module-alias->modref out #t)))
        (##make-pattern-module-alias in-modref out-modref)))))

(define-prim (##parse-define-module-alias src)

  (##compilation-module-aliases-add!
   (##validate-define-module-alias src))

  (##expand-source-template
   src
   `(##begin)))

(define-runtime-syntax ##define-module-alias
  ##parse-define-module-alias)

(define-runtime-syntax define-module-alias
  (##make-alias-syntax '##define-module-alias))

;;;----------------------------------------------------------------------------

(define-prim (##find-mod-info src arg-src)
  (let ((modref (##parse-module-ref arg-src)))
    (if (##not modref)

        (##raise-ill-formed-special-form src)

        (let* ((relative-to-path
                (##source-path src))

               (rpath
                (if (##not relative-to-path)
                    '()
                    (##table-ref (##compilation-scope);;TODO: deprecated interface
                                 '##modref-path
                                 '())))

               (root
                ;; TODO: make this depend on the modref of the current code
                (if (##not relative-to-path)
                    (##current-directory)
                    (##table-ref (##compilation-scope);;TODO: deprecated interface
                                 '##module-root
                                 (##path-directory relative-to-path))))

               (module-aliases
                (##extend-aliases-from-rpath rpath root))

               (final-modref
                (let loop1 ((mod modref))
                  (let loop2 ((mod mod)
                              (rest module-aliases))
                    (if (##pair? rest)
                        (let ((m (##apply-module-alias mod (##car rest))))
                          (if m
                              (loop1 m)
                              (loop2 mod
                                     (##cdr rest))))
                        mod)))))

          (##values (##search-or-else-install-module final-modref)
                    (##string->symbol (##modref->string final-modref)))))))

(define-runtime-syntax ##import
  (lambda (src)
    (##deconstruct-call
     src
     2
     (lambda (arg-src)
       (##call-with-values
        (lambda ()
          (##find-mod-info src arg-src))
        (lambda (mod-info module-ref)
          (if (##not mod-info)
              (##raise-expression-parsing-exception
               'module-not-found
               src
               (##desourcify arg-src))
              (let ((sharp-path
                     (##path-normalize
                      (##path-expand (##string-append
                                      (##vector-ref mod-info 1)
                                      "#"
                                      ".scm" #;(##car (##vector-ref mod-info 2)))
                                     (##vector-ref mod-info 0))
                      #f))
                    (port
                     (##vector-ref mod-info 4)))
                (if port
                    (##close-port port))
                `(##begin
                  ,@(if (##file-exists? sharp-path)
                        `((##include ,sharp-path))
                        `())
                  (##demand-module ,module-ref))))))))))

;;;----------------------------------------------------------------------------

(define (##gsi-option-update args)
  ((##eval '(##let ()
              (##demand-module _pkg)
              _pkg#gsi-option-update))
   args))

(define (##gsi-option-install args)
  ((##eval '(##let ()
              (##demand-module _pkg)
              _pkg#gsi-option-install))
   args))

(define (##gsi-option-uninstall args)
  ((##eval '(##let ()
              (##demand-module _pkg)
              _pkg#gsi-option-uninstall))
   args))

(define ##gsi-option-handlers
 (##list (##cons 'update  ##gsi-option-update)
         (##cons 'uninstall ##gsi-option-uninstall)
         (##cons 'install ##gsi-option-install)))

;;;----------------------------------------------------------------------------

;;; Accelerate syntax transformations.

(##include "~~lib/gambit/prim/boolean#.scm")
(##include "~~lib/gambit/prim/exception#.scm")
(##include "~~lib/gambit/prim/list#.scm")
(##include "~~lib/gambit/prim/number#.scm")
(##include "~~lib/gambit/prim/string#.scm")
(##include "~~lib/gambit/prim/symbol#.scm")
(##include "~~lib/gambit/prim/vector#.scm")

(##namespace ("##" eq? equal?))

(##include "~~lib/_syntax-xform.scm")
(##include "~~lib/_syntax-case-xform.scm")
(##include "~~lib/_syntax-rules-xform.scm")

(##include "~~lib/_syntax.scm")

(define (syn#define-syntax-form-transformer src)
  (syntax-case src ()
    ((_ id fn)
     #'(##define-syntax id
         (##lambda (##src)
;;           (##include "~~lib/_syntax.scm")
           (fn ##src))))))

(define-runtime-syntax define-syntax
  (lambda (src)
    (let ((locat (##source-locat src)))
      (##make-source
       (##cons (##make-source '##define-syntax locat)
               (##cdr (##source-code src)))
       locat))))

(define-runtime-syntax syntax
  (lambda (src)
    (syn#syntax-form-transformer src '())))

(define-runtime-syntax syntax-case
  (lambda (src)
    (syn#syntax-case-form-transformer src)))

(define-runtime-syntax syntax-rules
  (lambda (src)
    (syn#syntax-rules-form-transformer src)))

;;;============================================================================
