(define-primitive (modref->path modref full? tag?)

  ;;TODO: deprecated (use ##path-join instead)
  (define (join parts dir)
    (if (pair? parts)
      (join (cdr parts)
            (if (string? dir) ;; Avoid trailing '/'
              (path-expand dir (car parts))
              (car parts)))
      dir))

  (let ((host (macro-modref-host modref))
        (tag (macro-modref-tag modref))
        (rpath (macro-modref-rpath modref)))
    (let ((module-name (##last rpath))
          (rest (##butlast rpath)))
      ;; rpath contains at least one element.
      (if full?
        (join host
              (join
                (if (not tag?)
                    (list module-name)
                    (list (string-append "@" (or tag "")) module-name))
                (join rest #f)))
        ;; ignore the rest of rpath.
        (join host
              (if (not tag?)
                  module-name
                  (path-expand
                    (string-append "@" (or tag ""))
                    module-name)))))))

(define (##modref-hosted? modref)
  (##pair? (macro-modref-host modref)))

(define (##modref-force-not-hosted modref)
  (let ((host (macro-modref-host modref))
        (tag (macro-modref-tag modref))
        (rpath (macro-modref-rpath modref)))
    (macro-make-modref
     #f
     tag
     (##append rpath (or host '())))))

(define-prim (##modref->namespace modref)
  (##modref->string modref #t))

(define-prim (##make-module-var modref sym)
  (##make-global-var
   (##string->symbol
    (##string-append (##modref->namespace modref)
                     (##symbol->string sym)))))

(define (##module-var-ref modref sym)
  (##global-var-ref (##make-module-var modref sym)))

(define (##module-var-set! modref sym val)
  (##global-var-set! (##make-module-var modref sym) val))

;;;----------------------------------------------------------------------------

(define ##module-path-sep #\/)

(define-prim (##parse-module-ref
              str-or-src
              #!optional
              (allow-empty-path? #f))
  (let ((x (##parse-module-ref-possibly-relative str-or-src allow-empty-path?)))
    (and x
         (##fx= (##car x) 0)
         (##cdr x))))

