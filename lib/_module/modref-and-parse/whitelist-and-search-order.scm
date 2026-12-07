;;;----------------------------------------------------------------------------

(define-prim&proc (module-whitelist-reset!)
  (##set-module-whitelist! '()))

(define-prim&proc (module-whitelist-add! source)
  (let ((modref (##parse-module-ref source #t)))
    (if (and modref (macro-modref-host modref))
        (let ((module-whitelist (##get-module-whitelist))
              (modref-str (##modref->string modref)))
          (if (##not (##member modref-str module-whitelist))
              (##set-module-whitelist!
               (##cons modref-str module-whitelist)))
          (##void))
        (error "hosted module reference expected but got" source))))

(define-prim&proc (module-search-order-reset!)
  (##set-module-search-order! '()))

(define-primitive (module-search-order-add! dir)
  (##set-module-search-order! (##cons dir (##get-module-search-order))))

(define-procedure (module-search-order-add! (dir string))
  (##module-search-order-add! dir))

(define-prim (##module-search-directory? str)
  (let ((len (##string-length str)))
    (and (##fx>= len 1)
         (or (##char=? (##string-ref str (##fx- len 1)) #\.)
             (##string=? (##path-strip-directory str) "")))))

;;;----------------------------------------------------------------------------

(define-prim (##modref->string modref #!optional (namespace? #f))
  (let* ((host
          (macro-modref-host modref))
         (tag
          (macro-modref-tag modref))
         (rpath
          (macro-modref-rpath modref))
         (parts
          (##append (if host (##reverse host) '())
                    (##reverse
                     (if tag
                         (##cons (##string-append (##car rpath) "@" tag)
                                 (##cdr rpath))
                         rpath))))
         (name
          (##string-concatenate parts
                                (##string ##module-path-sep))))
    (if namespace?
        (##string-append name "#")
        name)))

