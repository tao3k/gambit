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
      ((missing)
       '("MISSING"))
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
      ((missing)
       '("REF_MISSING"))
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
          (let ((dfixed-tbl (make-table 'test: equal?)))
            (let loop ((lst input-mods)
                       (last-script-line #f)
                       (rev-ld-options-prelude '())
                       (rev-ld-options '())
                       (rev-pkg-config '())
                       (rev-pkg-config-path '())
                       (rev-dfixed-keys '()))
              (if (pair? lst)
                  (let* ((mod (car lst))
                         (mod-name (targ-mod-name mod))
                         (module-meta-info (targ-mod-meta-info mod)))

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
                                  '())))
                          (next-dfixed-keys
                           (cond ((get 'direct-fixed-procs)
                                  =>
                                  (lambda (pair)
                                    (let dloop ((specs (cdr pair))
                                                (keys rev-dfixed-keys))
                                      (if (pair? specs)
                                          (let ((spec (car specs)))
                                            (if (and (pair? spec)
                                                     (string? (car spec))
                                                     (pair? (cdr spec))
                                                     (integer? (cadr spec)))
                                                (let* ((pname (car spec))
                                                       (arity (cadr spec))
                                                       (owner
                                                        (if (and (pair? (cddr spec))
                                                                 (string? (caddr spec)))
                                                            (caddr spec)
                                                            mod-name))
                                                       (seen? (table-ref dfixed-tbl pname #f)))
                                                  (table-set! dfixed-tbl
                                                              pname
                                                              (list pname arity owner))
                                                  (dloop (cdr specs)
                                                         (if seen?
                                                             keys
                                                             (cons pname keys))))
                                                (dloop (cdr specs) keys)))
                                          keys))))
                                 (else
                                  rev-dfixed-keys))))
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
                                    rev-pkg-config-path)
                            next-dfixed-keys)))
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
                              '())
                          (if (pair? rev-dfixed-keys)
                              (list (cons 'direct-fixed-procs
                                          (map (lambda (k)
                                                 (table-ref dfixed-tbl k))
                                               (reverse rev-dfixed-keys))))
                              '()))))))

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

;;;----------------------------------------------------------------------------
;;
;; Dumping of objects

;; These routines write out the C code that represents the Scheme objects
;; contained in the compilation module.

(define (targ-proc-direct-fixed-export? obj)
  (let* ((proc (car obj))
         (arity (targ-fixed-arity proc)))
    (and arity
         (proc-obj-primitive? proc)
         (proc-obj-code proc)
         (let ((uname (targ-unique-name proc)))
           (equal? (targ-cell-val (car uname)) "")))))

(define (targ-runtime-direct-fixed-table)
  (let* ((gambit-lnk (path-expand "~~lib/_gambit.c"))
         (lib-dir (path-directory gambit-lnk)))
    (if (and targ-cached-rt-direct-fixed-tbl
             (equal? targ-cached-rt-direct-fixed-key gambit-lnk))
        targ-cached-rt-direct-fixed-tbl
        (let ((lnk-info (targ-link-info gambit-lnk)))
          (if (not lnk-info)
              #f
              (let* ((v (list->vector lnk-info))
                     (mods (vector-ref v 5))
                     (primal-names (map car mods))
                     (lnk-meta (vector-ref v 11))
                     (lnk-df (and (pair? lnk-meta)
                                  (assq 'direct-fixed-procs lnk-meta))))
                ;; Do not reference runtime direct-fixed exports while
                ;; regenerating a primal runtime module itself under parallel
                ;; make phase1.
                (if (and targ-current-module-name
                         (member targ-current-module-name primal-names))
                    #f
                    (let ((tbl (make-table 'test: equal?)))
                      (if lnk-df
                          ;; Installed-safe fast path: read aggregated
                          ;; (name arity owner-mod) metadata directly from
                          ;; ~~lib/_gambit.c without scanning uninstalled
                          ;; sibling lib/_*.c source files.
                          (for-each
                           (lambda (spec)
                             (if (and (pair? spec)
                                      (string? (car spec))
                                      (pair? (cdr spec))
                                      (integer? (cadr spec))
                                      (pair? (cddr spec))
                                      (string? (caddr spec)))
                                 (table-set! tbl
                                             (car spec)
                                             (cons (caddr spec) (cadr spec)))))
                           (cdr lnk-df))
                          ;; Bootstrap fallback when ~~lib/_gambit.c was
                          ;; generated prior to link-file aggregation.
                          (for-each
                           (lambda (m-entry)
                             (let* ((mname (car m-entry))
                                    (mc (path-expand (string-append mname ".c") lib-dir))
                                    (minfo (targ-link-info mc)))
                               (if minfo
                                   (let* ((mv (list->vector minfo))
                                          (meta (vector-ref mv 11))
                                          (df (and (pair? meta)
                                                   (assq 'direct-fixed-procs meta))))
                                     (if df
                                         (for-each
                                          (lambda (spec)
                                            (if (and (pair? spec)
                                                     (string? (car spec))
                                                     (pair? (cdr spec))
                                                     (integer? (cadr spec)))
                                                (table-set! tbl
                                                            (car spec)
                                                            (cons mname (cadr spec)))))
                                          (cdr df)))))))
                           mods))
                      (set! targ-cached-rt-direct-fixed-key gambit-lnk)
                      (set! targ-cached-rt-direct-fixed-tbl tbl)
                      tbl))))))))

(define (targ-demand-direct-fixed-prim proc nb-args)
  (let* ((name (proc-obj-name proc))
         (tbl (targ-runtime-direct-fixed-table))
         (hit (and tbl (table-ref tbl name #f))))
    (and hit
         (= (cdr hit) nb-args)
         (not (and targ-current-module-name
                   (string=? (car hit) targ-current-module-name)))
         (let* ((owner-mod (car hit))
                (key (string-append (number->string (string-length owner-mod))
                                    ":"
                                    owner-mod
                                    ":"
                                    name))
                (gfn (targ-c-id-gfixed owner-mod name)))
           (if (not (table-ref targ-demanded-gfixed key #f))
               (begin
                 (table-set! targ-demanded-gfixed key gfn)
                 (set! targ-demanded-gfixed-list
                       (cons gfn targ-demanded-gfixed-list))))
           gfn))))

(define (targ-heap-dump filename c-decls c-inits c-objs module-descr linker-name)
  (let* ((sym-list
          (targ-sort (table->list targ-sym-objs) symbol->string))
         (key-list
          (targ-sort (table->list targ-key-objs) keyword-object->string))
         (glo-list
          (targ-sort (table->list targ-glo-vars) symbol->string))
         (cns-list
          (ordered-table->list targ-cns-objs))
         (sub-list
          (ordered-table->list targ-sub-objs))
         (prc-list
          (queue->list targ-prc-objs))
         (prm-list
          (targ-extract-primitives prc-list))
         (sym-rsrc
          (map targ-sym-rsrc sym-list))
         (key-rsrc
          (map targ-key-rsrc key-list))
         (glo-rsrc
          (map targ-glo-rsrc glo-list))
         (ofd-count
          (targ-get-ofd-count prc-list))
         (supply-modules
          (vector-ref module-descr 0))
         (demand-modules
          (vector-ref module-descr 1))
         (module-name
          (symbol->string
           (vector-ref supply-modules (- (vector-length supply-modules) 1))))
         (module-meta-info
          (vector-ref module-descr 2))
         (mir-dyn-layout
          (targ-direct-mir-dyn-layout module-meta-info))
         (mir-dyn-eligible
          (if mir-dyn-layout
              (keep (lambda (obj) (targ-proc-mir-eligible? obj mir-dyn-layout))
                    prc-list)
              '()))
         (mir-dyn-active?
          (and mir-dyn-layout
               (targ-module-mir-dyn-eligible?
                mir-dyn-layout module-meta-info
                prc-list mir-dyn-eligible sub-list
                c-decls c-inits c-objs)))
         (mir-layout
          (if mir-dyn-active?
              #f
              (targ-direct-mir-layout module-meta-info)))
         (mir-eligible
          (cond (mir-dyn-active? mir-dyn-eligible)
                (mir-layout
                 (keep (lambda (obj) (targ-proc-mir-eligible? obj mir-layout))
                       prc-list))
                (else '())))
         (mir-data-subs
          (if (and mir-layout (pair? mir-eligible))
              (keep (lambda (x) (targ-sub-mir-data-eligible? x mir-layout))
                    sub-list)
              '()))
         (mir-active?
          (and mir-layout (pair? mir-eligible)))
         (mir-eligible-tbl
          (and (or mir-dyn-active? mir-active?)
               (let ((tbl (make-table 'test: eq?)))
                 (for-each (lambda (obj) (table-set! tbl obj #t)) mir-eligible)
                 tbl)))
         (mir-clusters
          (if (or mir-dyn-active? mir-active?)
              (targ-partition-mir-clusters prc-list mir-eligible-tbl linker-name)
              '()))
         (mir-host-map-tbl
          (and (or mir-dyn-active? mir-active?)
               (let ((tbl (make-table 'test: eq?)))
                 (for-each
                  (lambda (cl)
                    (let ((fn-id (car cl)))
                      (for-each (lambda (obj) (table-set! tbl obj fn-id))
                                (cdr cl))))
                  mir-clusters)
                 tbl)))
         (mir-data-sub-tbl
          (and (pair? mir-data-subs)
               (let ((tbl (make-table 'test: eq?)))
                 (for-each (lambda (x) (table-set! tbl x #t)) mir-data-subs)
                 tbl)))
         (sub-pack-stats
          (targ-sub-pack-stats sub-list mir-data-sub-tbl))
         (sub-packed?
          (>= (vector-ref sub-pack-stats 0) targ-packed-sub-threshold))
         (anchor-weight
          (let ((cns-len (length cns-list)))
            (+ (length sym-list)
               (length key-list)
               (length glo-list)
               (if (>= cns-len targ-packed-cns-threshold)
                   (quotient (+ cns-len 7) 8)
                   cns-len)
               (if sub-packed?
                   (let loop ((lst sub-list) (acc 0))
                     (if (pair? lst)
                         (let* ((x (car lst))
                                (w (targ-sub-obj-weight (car x))))
                           (loop (cdr lst)
                                 (+ acc (if (targ-sub-packable? x mir-data-sub-tbl)
                                            (quotient (+ w 7) 8)
                                            w))))
                         acc))
                   (targ-sub-list-weight sub-list))
               targ-lbl-alloc
               ofd-count)))
         (prc-shards
          (if mir-active?
              (vector prc-list)
              (targ-partition-host-shards
               prc-list
               anchor-weight
               c-decls
               c-inits
               module-meta-info)))
         (nb-shards
          (vector-length prc-shards))
         (sharded?
          (> nb-shards 1))
         (direct-fixed-specs
          (let loop ((lst prc-list) (acc '()))
            (if (pair? lst)
                (let ((obj (car lst)))
                  (loop (cdr lst)
                        (if (targ-proc-direct-fixed-export? obj)
                            (let ((p (car obj)))
                              (cons (list (proc-obj-name p)
                                          (targ-fixed-arity p))
                                    acc))
                            acc)))
                (reverse acc))))
         (meta-with-shards
          (if sharded?
              (append module-meta-info
                      (list (list 'host-shards (number->string nb-shards))))
              module-meta-info))
         (meta-with-dfixed
          (if (pair? direct-fixed-specs)
              (append meta-with-shards
                      (list (cons 'direct-fixed-procs direct-fixed-specs)))
              meta-with-shards))
         (dump-meta-info
          (if mir-active?
              (append meta-with-dfixed
                      (list (list 'direct-mir
                                  (string-append
                                   (number->string (length mir-eligible))
                                   "/"
                                   (number->string (length prc-list))))))
              meta-with-dfixed)))

    (cond
     (*zero-gc-c99-bare-mode*
      (targ-dump-zero-gc-bare-unit filename))
     ((and targ-native-obj-output
           (targ-try-emit-native-obj!
            filename
            module-name
            linker-name
            module-descr
            sym-list
            key-list
            glo-list
            cns-list
            sub-list
            prc-list
            prm-list
            sym-rsrc
            key-rsrc
            glo-rsrc
            dump-meta-info
            c-decls
            c-inits
            c-objs))
      #f)
     (mir-dyn-active?
      (targ-dump-mir-dyn-o1
       targ-direct-mir-dyn-output
       module-name
       linker-name
       module-descr
       module-meta-info
       sym-list
       key-list
       glo-list
       cns-list
       sub-list
       prc-list
       prm-list
       mir-clusters
       mir-host-map-tbl
       ofd-count
       mir-dyn-layout)
      (set! targ-direct-mir-dyn-emitted? #t))
     (else
          (targ-start-dump
           filename
           module-name
           (map symbol->string (vector->list supply-modules))
           (map symbol->string (vector->list demand-modules))
           (list (cons module-name ;; module name
                       '()))       ;; flags
           sym-rsrc
           key-rsrc
           glo-rsrc
           dump-meta-info)

          (targ-dump-module-info
           module-name
           linker-name
           #f
           #f
           module-meta-info)

          (targ-define-count "SYMCOUNT" (length sym-list))
          (targ-define-count "KEYCOUNT" (length key-list))
          (targ-define-count "GLOCOUNT" (length glo-list))
          (targ-define-count "SUPCOUNT" (length (keep targ-glo-supplied? glo-list)))
          (targ-define-count "CNSCOUNT" (length cns-list))
          (if (>= (length cns-list) targ-packed-cns-threshold)
              (targ-define-count "CNS_PACKED" 1))
          (targ-define-count "SUBCOUNT" (length sub-list))
          (if sub-packed?
              (begin
                (targ-define-count "SUB_PACKED" 1)
                (targ-macro-definition '("SUB_PACKED_OBJS") (vector-ref sub-pack-stats 0))
                (targ-macro-definition '("SUB_PACKED_WORDS") (vector-ref sub-pack-stats 2))
                (targ-macro-definition '("SUB_PACKED_STRS") (vector-ref sub-pack-stats 3))
                (targ-macro-definition '("SUB_PACKED_STR_CHARS") (vector-ref sub-pack-stats 4))
                (if (> (vector-ref sub-pack-stats 1) 0)
                    (targ-define-count "SUB_UNPACKED" 1))))
          (targ-define-count "LBLCOUNT" targ-lbl-alloc)
          (targ-define-count "OFDCOUNT" ofd-count)
          (targ-macro-definition '("MODDESCR") (targ-heap-ref-obj module-descr))
          (if targ-c-entries? (targ-define-count "C_ENTRIES" 1))
          (targ-display "#include \"gambit.h\"")
          (targ-line)
          (if (pair? targ-demanded-gfixed-list)
              (for-each
               (lambda (gfn)
                 (targ-code* (list "DECL_GFIXED" gfn)))
               (reverse targ-demanded-gfixed-list)))

          (targ-dump-sym-key-glo-comp sym-list key-list glo-list sharded?)
          (if mir-active?
              (targ-dump-mir-module
               (string-append (path-strip-extension filename) ".mir")
               linker-name
               mir-clusters
               mir-data-subs
               mir-layout))
          (if sharded? (targ-begin-shard-guard 0))
          (targ-dump-cns cns-list)
          (targ-dump-sub sub-list linker-name mir-data-sub-tbl sub-pack-stats)
          (targ-dump-zero-gc-c99-decls)
          (if sharded? (targ-end-shard-guard))
          (targ-dump-prc prc-list prc-shards c-objs c-decls ofd-count linker-name mir-host-map-tbl)
          (if mir-active?
              (begin
                (targ-line)
                (targ-display "#ifdef ")
                (targ-display-no-line-info c-id-prefix)
                (targ-display-no-line-info "GAMBIT_DIRECT_MIR")
                (targ-line)
                (targ-display "void *")
                (targ-display-no-line-info (targ-mir-anchor-id linker-name))
                (targ-display-no-line-info "[5] = { (void *)&")
                (targ-display-no-line-info c-id-prefix)
                (targ-display-no-line-info "lp, ")
                (targ-display-no-line-info
                 (if (pair? cns-list)
                     (string-append "(void *)" c-id-prefix "cnstbl, ")
                     "0, "))
                (targ-display-no-line-info
                 (if (pair? sub-list)
                     (string-append "(void *)" c-id-prefix "subtbl, ")
                     "0, "))
                (targ-display-no-line-info
                 (if (pair? sym-list)
                     (string-append "(void *)" c-id-prefix "symtbl, ")
                     "0, "))
                (targ-display-no-line-info
                 (if (pair? key-list)
                     (string-append "(void *)" c-id-prefix "keytbl };")
                     "0 };"))
                (targ-line)
                (targ-display "#endif /* ")
                (targ-display-no-line-info c-id-prefix)
                (targ-display-no-line-info "GAMBIT_DIRECT_MIR */")
                (targ-line)))
          (if sharded? (targ-begin-shard-guard 0))
          (targ-dump-mod prm-list c-inits sym-list key-list)
          (if sharded? (targ-end-shard-guard))
          (targ-end-dump)))))

(define (targ-link-aux
          extension?
          filename
          name
          supply-modules
          demand-modules
          all-mods-and-flags
          old-mods-and-flags
          new-mods-and-flags
          old-sym-rsrc
          old-key-rsrc
          old-glo-rsrc
          sym-rsrc
          key-rsrc
          glo-rsrc
          linkfile-meta-info
          warnings?)

  (if warnings?
      (begin
        (targ-validate-rsrc glo-rsrc)
        (targ-validate-modules supply-modules demand-modules)))

  (let* ((old-sym-glo-rsrc
          (targ-union-rsrc old-sym-rsrc old-glo-rsrc))
         (new-sym-glo-rsrc
           (targ-difference-rsrc
             (targ-union-rsrc sym-rsrc glo-rsrc)
             old-sym-glo-rsrc))
         (new-key-rsrc
           (targ-difference-rsrc
             key-rsrc
             old-key-rsrc)))

    (targ-start-dump
     filename
     name
     supply-modules
     demand-modules
     all-mods-and-flags
     sym-rsrc
     key-rsrc
     glo-rsrc
     linkfile-meta-info)

    (targ-dump-module-info
     name
     name
     #t
     extension?
     linkfile-meta-info)

    (targ-display "#include \"gambit.h\"")
    (targ-line)

    (targ-dump-linkfile old-mods-and-flags new-mods-and-flags)
    (targ-dump-sym-key-glo-link
      old-sym-glo-rsrc
      old-key-rsrc
      new-sym-glo-rsrc
      new-key-rsrc)
    (targ-end-dump)))

(define (targ-dump-linkfile old-mods-and-flags new-mods-and-flags)
  (targ-dump-section "BEGIN_OLD_LNK" "END_OLD_LNK" #f old-mods-and-flags
    (lambda (i x)
      (targ-code* (list "DEF_OLD_LNK" (targ-linker-id (car x))))))
  (targ-dump-section "BEGIN_NEW_LNK" "END_NEW_LNK" #f new-mods-and-flags
    (lambda (i x)
      (targ-code* (list "DEF_NEW_LNK" (targ-linker-id (car x))))))
  (targ-dump-section "BEGIN_LNK" "END_LNK" #t (append old-mods-and-flags new-mods-and-flags)
    (lambda (i x)
      (targ-code* (list (if (cond ((assq 'preload (cdr x)) => cdr)
                                  (else #t))
                            "DEF_LNK"
                            "DEF_LNK_NOPRELOAD")
                        (targ-linker-id (car x)))))))

(define (targ-start-dump
         filename
         name
         supply-modules
         demand-modules
         mods-and-flags
         sym-rsrc
         key-rsrc
         glo-rsrc
         meta-info)

  (set! targ-port (open-output-file-preserving-case filename))
  (set! targ-line-size 0)
  (set! targ-line-number 1)
  (set! targ-filename filename)
  (set! targ-current-line-number 1)
  (set! targ-current-filename filename)
  (set! targ-source-line-number #f)
  (set! targ-source-filename #f)
  (set! targ-in-macro-definition? #f)

  (targ-display targ-generated-c-file-first-line)
  (targ-line)

  (targ-display "; File: ")
  (targ-display-c-string (path-strip-directory filename))
  (targ-display ", produced by Gambit ")
  (targ-display (compiler-version-string))
  (targ-line)

  (targ-display "(")
  (targ-line)

  (targ-display (compiler-version))
  (targ-line)

  (write-returning-len-without-read-macros (list (target-name targ-target))
                                           targ-port)
  (targ-line)

  (write-returning-len-without-read-macros name
                                           targ-port)
  (targ-line)

  (write-returning-len-without-read-macros supply-modules
                                           targ-port)
  (targ-line)

  (write-returning-len-without-read-macros demand-modules
                                           targ-port)
  (targ-line)

  (write-returning-len-without-read-macros mods-and-flags
                                           targ-port)
  (targ-line)

  (targ-write-rsrc-names 'symbols
                         sym-rsrc)

  (targ-write-rsrc-names 'keywords
                         key-rsrc)

  (targ-write-rsrc-names 'globals-s-d
                         (keep targ-rsrc-supplied-and-demanded? glo-rsrc))

  (targ-write-rsrc-names 'globals-s-nd
                         (keep targ-rsrc-supplied-and-not-demanded? glo-rsrc))

  (targ-write-rsrc-names 'globals-ns
                         (keep targ-rsrc-not-supplied? glo-rsrc))

  (targ-display "( ")
  (targ-write-escaped 'meta-info)
  (targ-line)
  (let loop1 ((lst meta-info))
    (if (pair? lst)
        (let* ((key-attribs (car lst))
               (key (car key-attribs))
               (attribs (cdr key-attribs)))
          (targ-display "(")
          (write-returning-len-without-read-macros key targ-port)
          (if (not (or (pair? attribs) (null? attribs)))
              (begin
                (targ-display " .")
                (set! attribs (list attribs))))
          (targ-line)
          (let loop2 ((attribs attribs))
            (if (pair? attribs)
                (let ((attrib (car attribs)))
                  (targ-display " ")
                  (targ-write-escaped key)
                  (write-returning-len-without-read-macros attrib targ-port)
                  (targ-line)
                  (loop2 (cdr attribs)))))
          (targ-display ")")
          (targ-line)
          (loop1 (cdr lst)))))
  (targ-display ") ")
  (targ-write-escaped 'meta-info)
  (targ-line)

  (targ-display ")")
  (targ-line)

  (targ-display "#else")
  (targ-line))

