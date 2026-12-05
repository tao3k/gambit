;;;----------------------------------------------------------------------------
;;
;; Object management

;; These routines are used to keep track of all the Scheme objects and
;; global variables that the compilation module uses.  These objects and
;; variables will have to be created before the module is run (either
;; at compile time, link time or run time).

(define targ-glo-vars #f)  ; table of global variables used
(define targ-lbl-alloc #f) ; label table allocation pointer
(define targ-cns-objs #f)  ; ordered table of pair objects
(define targ-sym-objs #f)  ; table of interned symbol objects
(define targ-key-objs #f)  ; table of interned keyword objects
(define targ-num-objs #f)  ; table of numbers that may be subtyped objects
(define targ-sub-objs #f)  ; ordered table of subtyped objects (vector, ...)
(define targ-prc-objs #f)  ; queue of procedure objects
(define targ-prc-objs-seen #f)    ; table of procedure objects seen
(define targ-prc-objs-to-scan #f) ; queue of procedure objects remaining to scan

(define targ-module-rd-res #f) ; set of resources read from
(define targ-module-wr-res #f) ; set of resources written to

(define targ-fp-cache #f) ; floating point number cache
(define targ-fr-cell #f)  ; cell of floating point region start

(define targ-sharing-table #f) ; table for compacting meta-information

(define targ-unique-name-table #f) ; table for generating unique procedure object names

(define (targ-heap-begin!)
  (set! targ-glo-vars         (make-table 'test: eq?))
  (set! targ-lbl-alloc        0)
  (set! targ-cns-objs         (make-ordered-table eq?))
  (set! targ-sym-objs         (make-table 'test: eq?))
  (set! targ-key-objs         (make-table 'test: eq?))
  (set! targ-num-objs         (make-table 'test: eqv?))
  (set! targ-sub-objs         (make-ordered-table eq?))
  (set! targ-prc-objs         (queue-empty))
  (set! targ-prc-objs-seen    (make-table 'test: eq?))
  (set! targ-prc-objs-to-scan (queue-empty))
  (set! targ-module-rd-res    (make-stretchable-vector #f))
  (set! targ-module-wr-res    (make-stretchable-vector #f))
  (set! targ-fp-cache #f)
  (set! targ-fr-cell #f)
  (set! targ-sharing-table    (make-table))
  (set! targ-unique-name-table (make-table))
  #f)

(define (targ-heap-end!)
  (targ-scan-procedure-end!)
  (set! targ-glo-vars #f)
  (set! targ-lbl-alloc #f)
  (set! targ-cns-objs #f)
  (set! targ-sym-objs #f)
  (set! targ-key-objs #f)
  (set! targ-num-objs #f)
  (set! targ-sub-objs #f)
  (set! targ-prc-objs #f)
  (set! targ-prc-objs-seen #f)
  (set! targ-prc-objs-to-scan #f)
  (set! targ-module-rd-res #f)
  (set! targ-module-wr-res #f)
  (set! targ-fp-cache #f)
  (set! targ-fr-cell #f)
  (set! targ-sharing-table #f)
  (set! targ-unique-name-table #f)
  (set! targ-port #f)
  (set! targ-filename #f)
  (set! targ-current-filename #f)
  (set! targ-source-filename #f)
  #f)

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-use-glo glo supply?)
  (if (symbol-object-interned? glo)
      (let ((x (table-ref targ-glo-vars glo #f)))
        (if x
            (begin
              (if supply?
                  (targ-rsrc-suppliers-set! (cdr x) '(""))
                  (targ-rsrc-demanders-set! (cdr x) '("")))
              (car x))
            (let* ((y (targ-make-cell #f))
                   (name (symbol->string glo))
                   (r (if supply?
                          (targ-make-rsrc name '() '(""))
                          (targ-make-rsrc name '("") '()))))
              (table-set! targ-glo-vars glo (cons y r))
              y)))
      (compiler-error
       "invalid uninterned global variable" glo)))

(define (targ-glo-rsrc g)
  (cddr g))

(define (targ-glo-not-supplied? g)
  (targ-rsrc-not-supplied? (targ-glo-rsrc g)))

(define (targ-glo-supplied? g)
  (targ-rsrc-supplied? (targ-glo-rsrc g)))

(define (targ-make-rsrc name demanders suppliers)
  (vector name demanders suppliers))

(define (targ-rsrc-name r)
  (vector-ref r 0))

(define (targ-rsrc-demanders r)
  (vector-ref r 1))

(define (targ-rsrc-demanders-set! r demanders)
  (vector-set! r 1 demanders))

(define (targ-rsrc-suppliers r)
  (vector-ref r 2))

(define (targ-rsrc-suppliers-set! r suppliers)
  (vector-set! r 2 suppliers))

(define (targ-rsrc-not-demanded? r)
  (null? (targ-rsrc-demanders r)))

(define (targ-rsrc-demanded? r)
  (not (null? (targ-rsrc-demanders r))))

(define (targ-rsrc-not-supplied? r)
  (null? (targ-rsrc-suppliers r)))

(define (targ-rsrc-supplied? r)
  (not (null? (targ-rsrc-suppliers r))))

(define (targ-rsrc-supplied-and-demanded? r)
  (and (targ-rsrc-demanded? r)
       (targ-rsrc-supplied? r)))

(define (targ-rsrc-supplied-and-not-demanded? r)
  (and (targ-rsrc-not-demanded? r)
       (targ-rsrc-supplied? r)))

(define (targ-union-list-of-rsrc list-of-rsrc)
  (let loop ((lst list-of-rsrc) (table '()))
    (if (null? lst)
      table
      (loop (cdr lst)
            (targ-union-rsrc (car lst) table)))))

(define (targ-union-rsrc lst1 lst2)
  (if (null? lst1)
    lst2
    (let* ((r1 (car lst1))
           (r1-name (targ-rsrc-name r1)))
      (if (null? lst2)
        (cons r1 (targ-union-rsrc (cdr lst1) lst2))
        (let* ((r2 (car lst2))
               (r2-name (targ-rsrc-name r2)))
          (cond ((string<? r1-name r2-name)
                 (cons r1 (targ-union-rsrc (cdr lst1) lst2)))
                ((string>? r1-name r2-name)
                 (cons r2 (targ-union-rsrc lst1 (cdr lst2))))
                (else
                 (cons (targ-make-rsrc
                         r1-name
                         (append (targ-rsrc-demanders r1)
                                 (targ-rsrc-demanders r2))
                         (append (targ-rsrc-suppliers r1)
                                 (targ-rsrc-suppliers r2)))
                       (targ-union-rsrc (cdr lst1) (cdr lst2))))))))))

(define (targ-difference-rsrc lst1 lst2)
  (if (null? lst1)
    '()
    (if (null? lst2)
      lst1
      (let* ((r1 (car lst1))
             (r1-name (targ-rsrc-name r1))
             (r2 (car lst2))
             (r2-name (targ-rsrc-name r2)))
        (cond ((string<? r1-name r2-name)
               (cons r1 (targ-difference-rsrc (cdr lst1) lst2)))
              ((string>? r1-name r2-name)
               (targ-difference-rsrc lst1 (cdr lst2)))
              (else
               (targ-difference-rsrc (cdr lst1) (cdr lst2))))))))

(define (targ-validate-rsrc lst)
  (for-each
    (lambda (r)
      (let ((name (targ-rsrc-name r))
            (demanders (targ-rsrc-demanders r))
            (suppliers (targ-rsrc-suppliers r)))

        (if (and all-warnings (> (length suppliers) 1))
          (begin
            (display "*** WARNING -- \"")
            (display name)
            (display "\" is defined more than once,")
            (newline)
            (display "***            defined in: ")
            (write suppliers)
            (newline)))

        (cond ((and (null? suppliers) (not (null? demanders)))
               (display "*** WARNING -- \"")
               (display name)
               (display "\" is not defined,")
               (newline)
               (display "***            referenced in: ")
               (write demanders)
               (newline))
              ((and all-warnings (null? demanders) (not (null? suppliers)))
               (display "*** WARNING -- \"")
               (display name)
               (display "\" is defined but not referenced,")
               (newline)
               (display "***            defined in: ")
               (write suppliers)
               (newline)))))
    lst))

(define (targ-validate-modules supply-modules demand-modules)
  (for-each
   (lambda (mod)
     (if (not (member mod supply-modules))
         (begin
           (display "*** WARNING -- dynamic loading of module ")
           (write mod)
           (newline))))
   demand-modules))

(define all-warnings #t)
(set! all-warnings #f)

(define (targ-use-sym sym)
  (targ-use-sym-key sym targ-sym-objs))

(define (targ-use-key key)
  (targ-use-sym-key key targ-key-objs))

(define (targ-use-sym-key obj obj-table)
  (let ((x (table-ref obj-table obj #f)))
    (or x
        (let ((y (targ-make-cell #f)))
          (table-set! obj-table obj y)
          y))))

(define (targ-sym-rsrc s)
  (targ-make-rsrc (symbol->string (car s)) '() '()))

(define (targ-key-rsrc k)
  (targ-make-rsrc (keyword-object->string (car k)) '() '()))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-use-obj obj)
  (let ((type (targ-obj-type obj)))
    (case type
      ((pair)
       (let ((x (ordered-table-lookup targ-cns-objs obj)))
         (or x
             (let ((y (ordered-table-enter
                       targ-cns-objs
                       obj
                       (lambda (obj i)
                         (list "CNS" i)))))
               (targ-use-obj (car obj))
               (targ-use-obj (cdr obj))
               y))))
      ((subtyped)
       (let ((subtype (targ-obj-subtype obj)))

         (define (use-subtyped-obj obj)
           (let ((x (ordered-table-lookup targ-sub-objs obj)))
             (or x
                 (let ((y (ordered-table-enter
                           targ-sub-objs
                           obj
                           (case subtype
                             ((flonum)
                              (lambda (obj i)
                                (let ((hi-lo-bits (targ-f64->hi-lo-bits obj)))
                                  (list "FLO"
                                        i
                                        (targ-c-hex-u32 (car hi-lo-bits))
                                        (targ-c-hex-u32 (cdr hi-lo-bits))))))
                             ((bigfixnum)
                              (lambda (obj i)
                                (list "BIGFIX" i (targ-c-long-long obj))))
                             (else
                              (lambda (obj i)
                                (list "SUB" i)))))))
                   (case subtype
                     ((symbol)
                      (targ-use-obj (symbol->string obj))
                      (targ-use-obj (symbol-object-hash obj)))
                     ((keyword)
                      (targ-use-obj (keyword-object->string obj))
                      (targ-use-obj (keyword-object-hash obj)))
                     ((vector)
                      (for-each targ-use-obj (vect->list obj)))
                     ((ratnum)
                      (targ-use-obj (targ-numerator obj))
                      (targ-use-obj (targ-denominator obj)))
                     ((cpxnum)
                      (targ-use-obj (targ-real-part obj))
                      (targ-use-obj (targ-imag-part obj)))
                     ((structure)
                      (for-each targ-use-obj (structure->list obj)))
                     ((box)
                      (targ-use-obj (unbox-object obj))))
                   y))))

         (case subtype
           ((procedure)
            (targ-use-prc obj #f))
           ((symbol)
            (if (symbol-object-interned? obj)
                (begin
                  (targ-use-sym obj)
                  (targ-c-id-sym2 (symbol->string obj)))
                (use-subtyped-obj obj)))
           ((keyword)
            (if (keyword-object-interned? obj)
                (begin
                  (targ-use-key obj)
                  (targ-c-id-key2 (keyword-object->string obj)))
                (use-subtyped-obj obj)))
           ((flonum bigfixnum bignum ratnum cpxnum)
            (let ((x (table-ref targ-num-objs obj #f)))
              (use-subtyped-obj
               (or x
                   (begin
                     (table-set! targ-num-objs obj obj)
                     obj)))))
           (else
            (use-subtyped-obj obj)))))
      ((boolean)
       (if (eq? obj #t) '("TRU") '("FAL")))
      ((null)
       '("NUL"))
      ((absent)
       '("ABSENT"))
      ((unused)
       '("UNUSED"))
      ((deleted)
       '("DELETED"))
      ((void)
       '("VOID"))
      ((unbound1)
       '("UNB1"))
      ((unbound2)
       '("UNB2"))
      ((eof)
       '("EOF"))
      ((optional)
       '("OPTIONAL"))
      ((key)
       '("KEYOBJ"))
      ((rest)
       '("REST"))
;;      ((body)
;;       '("BODYOBJ"))
      ((fixnum)
       (list "FIX" (targ-c-long obj)))
      ((char)
       (list "CHR" (targ-c-char obj)))
      (else
       (compiler-internal-error
         "targ-use-obj, unknown object 'obj'" obj)))))

(define (targ-use-prc proc supply?)
  (let* ((name (proc-obj-name proc))
         (p (if (proc-obj-code proc)
              (let ((x (table-ref targ-prc-objs-seen proc #f)))
                (if x
                  (cddr x)
                  (let* ((y (list 'prc (targ-make-cell #f)))
                         (z (cons proc (cons #f y))))
                    (table-set! targ-prc-objs-seen proc z)
                    (queue-put! targ-prc-objs z)
                    (queue-put! targ-prc-objs-to-scan z)
                    y)))
              #f)))
    (if (proc-obj-primitive? proc)
      (begin
        (targ-use-glo (string->symbol name) supply?)
        (or p
            (targ-c-id-prm2 name)))
      p)))

(define (targ-heap-ref-obj obj)

  (define (err)
    (compiler-internal-error
      "targ-heap-ref-obj, object was not scanned 'obj'" obj))

  (let ((type (targ-obj-type obj)))
    (case type
      ((pair)
       (let ((x (ordered-table-lookup targ-cns-objs obj)))
         (if x
           (cons "REF_CNS" (cdr x))
           (err))))
      ((subtyped)
       (let ((subtype (targ-obj-subtype obj)))

         (define (ref-subtyped-obj obj)
           (let ((x (ordered-table-lookup targ-sub-objs obj)))
             (if x
                 (cons (case subtype
                         ((flonum)
                          "REF_FLO")
                         ((bigfixnum)
                          "REF_BIGFIX")
                         (else
                          "REF_SUB"))
                       (cdr x))
                 (err))))

         (case subtype
           ((symbol)
            (if (symbol-object-interned? obj)
                (let ((x (table-ref targ-sym-objs obj #f)))
                  (if x
                      (list "REF_SYM"
                            x
                            (targ-c-id-sym (symbol->string obj))) ;; TODO: remove this useless argument to ___REF_SYM
                      (err)))
                (ref-subtyped-obj obj)))
           ((keyword)
            (if (keyword-object-interned? obj)
                (let ((x (table-ref targ-key-objs obj #f)))
                  (if x
                      (list "REF_KEY"
                            x
                            (targ-c-id-key (keyword-object->string obj))) ;; TODO: remove this useless argument to ___REF_KEY
                      (err)))
                (ref-subtyped-obj obj)))
           ((flonum bigfixnum bignum ratnum cpxnum)
            (let ((x (table-ref targ-num-objs obj #f)))
              (if x
                (ref-subtyped-obj x)
                (err))))
           ((procedure)
            (let ((x (table-ref targ-prc-objs-seen obj #f)))
              (if x
                  (cons "REF_PRC" (cdddr x))
                  (err))))
           (else
            (ref-subtyped-obj obj)))))
      ((boolean)
       (if (eq? obj #t) '("REF_TRU") '("REF_FAL")))
      ((null)
       '("REF_NUL"))
      ((absent)
       '("REF_ABSENT"))
      ((unused)
       '("REF_UNUSED"))
      ((deleted)
       '("REF_DELETED"))
      ((void)
       '("REF_VOID"))
      ((unbound1)
       '("REF_UNB1"))
      ((unbound2)
       '("REF_UNB2"))
      ((eof)
       '("REF_EOF"))
      ((optional)
       '("REF_OPTIONAL"))
      ((key)
       '("REF_KEYOBJ"))
      ((rest)
       '("REF_REST"))
;;      ((body)
;;       '("REF_BODYOBJ"))
      ((fixnum)
       (list "REF_FIX" obj))
      ((char)
       (list "REF_CHR" (targ-c-char obj)))
      (else
       (compiler-internal-error
         "targ-heap-ref-obj, unknown object 'obj'" obj)))))

;;;----------------------------------------------------------------------------

(define (targ-link-info file)
  (let ((in (open-input-file*-preserving-case file)))
    (and in
         (let* ((first-line
                 (read-line* in))
                (info
                 (and (string=? targ-generated-c-file-first-line first-line)
                      (read in))))
           (close-input-port in)
           (and (pair? info)
                (pair? (cdr info))
                (pair? (cadr info))
                (equal? (car info) (compiler-version))
                (equal? (car (cadr info)) (target-name targ-target))
                info)))))

(define (targ-set-of lst)
  (let loop ((lst lst) (result '()))
    (if (null? lst)
        (reverse result)
        (let ((x (car lst)))
          (loop (cdr lst)
                (if (member x result)
                    result
                    (cons x result)))))))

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

