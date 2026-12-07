
(define (targ-link extension? inputs output linker-name warnings?)
  (with-exception-handling
    (lambda ()
      (let* ((root
               (path-strip-extension output))
             (name
               (or linker-name
                   (path-strip-directory root)))
             (input-mods
               (map targ-get-mod inputs))
             (input-mods-and-flags
               (append-lists (map targ-mod-mods-and-flags input-mods)))
             (supply-modules
              (targ-set-of
               (append-lists (map targ-mod-supply-modules input-mods))))
             (demand-modules
              (targ-set-of
               (append-lists (map targ-mod-demand-modules input-mods))))
             (sym-rsrc
               (targ-union-list-of-rsrc
                 (map targ-mod-sym-rsrc input-mods)))
             (key-rsrc
               (targ-union-list-of-rsrc
                 (map targ-mod-key-rsrc input-mods)))
             (glo-rsrc
               (targ-union-list-of-rsrc
                 (map targ-mod-glo-rsrc input-mods))))

        (define (combine-meta-info input-mods)
          (let loop ((lst input-mods)
                     (last-script-line #f)
                     (rev-ld-options-prelude '())
                     (rev-ld-options '())
                     (rev-pkg-config '())
                     (rev-pkg-config-path '()))
            (if (pair? lst)
                (let ((module-meta-info
                       (targ-mod-meta-info (car lst))))

                  (define (get key)
                    (and (pair? module-meta-info)
                         (assq key module-meta-info)))

                  (let ((script-line
                         (cond ((get 'script-line)
                                =>
                                (lambda (pair)
                                  (let ((x (cdr pair)))
                                    (if (pair? x) (car x) x))))
                               (else
                                #f)))
                        (ld-options-prelude
                         (cond ((get 'ld-options-prelude)
                                =>
                                cdr)
                               (else
                                '())))
                        (ld-options
                         (cond ((get 'ld-options)
                                =>
                                cdr)
                               (else
                                '())))
                        (pkg-config
                         (cond ((get 'pkg-config)
                                =>
                                cdr)
                               (else
                                '())))
                        (pkg-config-path
                         (cond ((get 'pkg-config-path)
                                =>
                                cdr)
                               (else
                                '()))))
                    (loop (cdr lst)
                          (or script-line
                              last-script-line)
                          (append (reverse ld-options-prelude)
                                  rev-ld-options-prelude)
                          (append (reverse ld-options)
                                  rev-ld-options)
                          (append (reverse pkg-config)
                                  rev-pkg-config)
                          (append (reverse pkg-config-path)
                                  rev-pkg-config-path))))
                (append (if last-script-line
                            (list (list 'script-line last-script-line))
                            '())
                        (if (pair? rev-ld-options-prelude)
                            (list (cons 'ld-options-prelude
                                        (reverse rev-ld-options-prelude)))
                            '())
                        (if (pair? rev-ld-options)
                            (list (cons 'ld-options
                                        (reverse rev-ld-options)))
                            '())
                        (if (pair? rev-pkg-config)
                            (list (cons 'pkg-config
                                        (reverse rev-pkg-config)))
                            '())
                        (if (pair? rev-pkg-config-path)
                            (list (cons 'pkg-config-path
                                        (reverse rev-pkg-config-path)))
                            '())))))

        (targ-link-aux
          extension?
          output
          name
          supply-modules
          demand-modules
          input-mods-and-flags
          (if extension?
            (list (list (targ-mod-name (car input-mods))))
            '())
          (if extension?
            (append-lists (map targ-mod-mods-and-flags (cdr input-mods)))
            input-mods-and-flags)
          (if extension?
            (targ-mod-sym-rsrc (car input-mods))
            '())
          (if extension?
            (targ-mod-key-rsrc (car input-mods))
            '())
          (if extension?
            (targ-mod-glo-rsrc (car input-mods))
            '())
          sym-rsrc
          key-rsrc
          glo-rsrc
          (combine-meta-info input-mods)
          warnings?)

        output))))

(define (targ-make-mod name
                       supply-modules
                       demand-modules
                       mods-and-flags
                       sym-rsrc
                       key-rsrc
                       glo-rsrc
                       meta-info)
  (vector name
          supply-modules
          demand-modules
          mods-and-flags
          sym-rsrc
          key-rsrc
          glo-rsrc
          meta-info))

(define (targ-mod-name module-info)
  (vector-ref module-info 0))

(define (targ-mod-supply-modules module-info)
  (vector-ref module-info 1))

(define (targ-mod-demand-modules module-info)
  (vector-ref module-info 2))

(define (targ-mod-mods-and-flags module-info)
  (vector-ref module-info 3))

(define (targ-mod-sym-rsrc module-info)
  (vector-ref module-info 4))

(define (targ-mod-key-rsrc module-info)
  (vector-ref module-info 5))

(define (targ-mod-glo-rsrc module-info)
  (vector-ref module-info 6))

(define (targ-mod-meta-info module-info)
  (vector-ref module-info 7))

(define targ-generated-c-file-first-line
  (string-append "#ifdef " c-id-prefix "LINKER_INFO"))

(define (targ-get-mod file-and-flags-and-link-info)
  (let ((file (car file-and-flags-and-link-info))
        (flags (cadr file-and-flags-and-link-info))
        (link-info (list->vector (caddr file-and-flags-and-link-info))))

    (define (combine-flags flags1 flags2)
      (append flags1 flags2))

    (let* ((name (vector-ref link-info 2))
           (supply-modules (vector-ref link-info 3))
           (demand-modules (vector-ref link-info 4))
           (mods (map (lambda (x)
                        (cons (car x) (combine-flags flags (cdr x))))
                      (vector-ref link-info 5)))
           (syms (vector-ref link-info 6))
           (keys (vector-ref link-info 7))
           (glos-supplied-and-demanded (vector-ref link-info 8))
           (glos-supplied-and-not-demanded (vector-ref link-info 9))
           (glos-not-supplied (vector-ref link-info 10))
           (meta-info (vector-ref link-info 11)))
      (targ-make-mod
       name
       supply-modules
       demand-modules
       mods
       (map (lambda (sym)
              (targ-make-rsrc sym '() '()))
            syms)
       (map (lambda (key)
              (targ-make-rsrc key '() '()))
            keys)
       (targ-union-rsrc
        (map (lambda (glo)
               (targ-make-rsrc glo (list file) (list file)))
             glos-supplied-and-demanded)
        (targ-union-rsrc
         (map (lambda (glo)
                (targ-make-rsrc glo '() (list file)))
              glos-supplied-and-not-demanded)
         (map (lambda (glo)
                (targ-make-rsrc glo (list file) '()))
              glos-not-supplied)))
       meta-info))))

