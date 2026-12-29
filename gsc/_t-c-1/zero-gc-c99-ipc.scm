;;;----------------------------------------------------------------------------
;;
;; Zero-GC C99 Direct-IPC & Composable Stack Value Struct Code Generation
;; (`_t-c-1/zero-gc-c99-ipc.scm`)
;;
;; Emits:
;;   1. Inline DRF-0 Direct-IPC primitives (SPSC Ring, SPMC Broadcast, Shared
;;      Slab, Monotonic Clock, CPU Relax, and Zero-Copy Typed Struct Ring /
;;      Broadcast push/pop/publish/read) with ZERO GVM bridge crossings.
;;   2. Composable Stack Value Struct operations (`##zero-gc-struct-make`,
;;      `##zero-gc-struct-ref`, `##zero-gc-struct-set!`, `##zero-gc-struct-addr`,
;;      `##zero-gc-struct-field-addr`, `##zero-gc-struct-array-ref`,
;;      `##zero-gc-struct-array-set!`, `##zero-gc-struct-slice-ref`,
;;      `##zero-gc-struct-slice-set!`, `##zero-gc-struct-slice-length`,
;;      `##zero-gc-struct-slice-elem-addr`) with Safe-by-Default bounds checks.

(define (zero-gc-c99-cst-sym node src proc-name err-msg)
  (if (and (cst? node) (symbol? (cst-val node)))
      (cst-val node)
      (compiler-user-error src err-msg proc-name)))

(define (zero-gc-c99-try-emit-ipc-or-struct
          pname args src proc-name emit-sub add-stmt! check-f64-allowed!
          decl-env bounds-ctx)
  (cond
    ;; Monotonic nanosecond timestamp (u64) & CPU spin-relax hint (void)
    ((string=? pname "##zero-gc-monotonic-ns")
     (if (not (null? args))
         (compiler-user-error src "zero-gc-monotonic-ns expects 0 arguments in" proc-name))
     (cons 'u64 "zgc_monotonic_ns()"))

    ((string=? pname "##zero-gc-cpu-relax")
     (if (not (null? args))
         (compiler-user-error src "zero-gc-cpu-relax expects 0 arguments in" proc-name))
     (add-stmt! "zgc_cpu_relax();\n")
     (cons 'void "0"))

    ;; Direct-IPC SPSC Ring f64 / s64 push & pop (zero GVM, 100% DRF-0)
    ((or (string=? pname "##zero-gc-c99-ring-try-push-f64!")
         (string=? pname "##zero-gc-c99-ring-try-pop-f64!")
         (string=? pname "##zero-gc-c99-ring-try-push-s64!")
         (string=? pname "##zero-gc-c99-ring-try-pop-s64!"))
     (if (not (= (length args) 3))
         (compiler-user-error src "zero-gc-c99 ring IPC op expects (ring vec idx) in" proc-name))
     (let* ((is-f64? (or (string=? pname "##zero-gc-c99-ring-try-push-f64!")
                         (string=? pname "##zero-gc-c99-ring-try-pop-f64!")))
            (expected-vty (if is-f64? 'f64vec 's64vec))
            (cfn (cond ((string=? pname "##zero-gc-c99-ring-try-push-f64!") "zgc_ipc_ring_try_push_f64")
                       ((string=? pname "##zero-gc-c99-ring-try-pop-f64!")  "zgc_ipc_ring_try_pop_f64")
                       ((string=? pname "##zero-gc-c99-ring-try-push-s64!") "zgc_ipc_ring_try_push_s64")
                       (else                                                "zgc_ipc_ring_try_pop_s64")))
            (rr (emit-sub (car args) 'u8vec))
            (rv (emit-sub (cadr args) expected-vty))
            (ri (emit-sub (caddr args) 's64)))
       (if is-f64? (check-f64-allowed! src))
       (if (not (eq? (car rr) 'u8vec))
           (compiler-user-error src "zero-gc-c99 ring IPC op requires u8vec ring handle in" proc-name))
       (if (not (eq? (car rv) expected-vty))
           (compiler-user-error src "zero-gc-c99 ring IPC op payload vector type mismatch in" proc-name))
       (cons 'bool
             (string-append cfn "(" (cdr rr) ", " (cdr rr) "_len, "
                            (cdr rv) ", " (cdr rv) "_len, "
                            (zero-gc-c99-coerce (cdr ri) (car ri) 's64 src proc-name) ")"))))

    ;; Direct-IPC SPSC Ring zero-copy typed struct push & pop
    ((string=? pname "##zero-gc-c99-ring-try-push-struct!")
     (if (not (= (length args) 2))
         (compiler-user-error src "zero-gc-c99-ring-try-push-struct! expects (ring struct-val-or-ref) in" proc-name))
     (let* ((rr (emit-sub (car args) 'u8vec))
            (rs (emit-sub (cadr args) #f))
            (sty (car rs)))
       (if (not (eq? (car rr) 'u8vec))
           (compiler-user-error src "zero-gc-c99-ring-try-push-struct! requires u8vec ring handle in" proc-name))
       (cond
         ((zero-gc-c99-struct-ref? sty)
          (let ((ct (string-append "struct " (zero-gc-c99-struct-c-name (zero-gc-c99-struct-name sty)))))
            (cons 'bool
                  (string-append "zgc_ipc_ring_try_push_bytes(" (cdr rr) ", " (cdr rr) "_len, (const void *)("
                                 (cdr rs) "), sizeof(" ct "))"))))
         ((zero-gc-c99-struct-val? sty)
          (let ((ct (zero-gc-c99-c-type sty))
                (tmp (zero-gc-c99-fresh-tmp "_ipcs")))
            (zero-gc-bare-add-local-stack! proc-name (zero-gc-c99-type-size-bytes sty))
            (add-stmt! (string-append ct " " tmp " = " (cdr rs) ";\n"))
            (cons 'bool
                  (string-append "zgc_ipc_ring_try_push_bytes(" (cdr rr) ", " (cdr rr) "_len, (const void *)&"
                                 tmp ", sizeof(" ct "))"))))
         (else
          (compiler-user-error src "zero-gc-c99-ring-try-push-struct! requires zero-gc-struct value or ref in" proc-name)))))

    ((string=? pname "##zero-gc-c99-ring-try-pop-struct!")
     (if (not (= (length args) 2))
         (compiler-user-error src "zero-gc-c99-ring-try-pop-struct! expects (ring struct-ref) in" proc-name))
     (let* ((rr (emit-sub (car args) 'u8vec))
            (rs (emit-sub (cadr args) #f))
            (sty (car rs)))
       (if (not (eq? (car rr) 'u8vec))
           (compiler-user-error src "zero-gc-c99-ring-try-pop-struct! requires u8vec ring handle in" proc-name))
       (if (not (zero-gc-c99-struct-ref? sty))
           (compiler-user-error src "zero-gc-c99-ring-try-pop-struct! requires struct-ref destination in" proc-name))
       (let ((ct (string-append "struct " (zero-gc-c99-struct-c-name (zero-gc-c99-struct-name sty)))))
         (cons 'bool
               (string-append "zgc_ipc_ring_try_pop_bytes(" (cdr rr) ", " (cdr rr) "_len, (void *)("
                              (cdr rs) "), sizeof(" ct "))")))))

    ;; Direct-IPC SPMC Broadcast f64 publish & wait-free seqlock read
    ((string=? pname "##zero-gc-c99-bcast-publish-f64!")
     (if (not (= (length args) 3))
         (compiler-user-error src "zero-gc-c99-bcast-publish-f64! expects (bcast src-f64vec src-idx) in" proc-name))
     (check-f64-allowed! src)
     (let ((rb (emit-sub (car args) 'u8vec))
           (rv (emit-sub (cadr args) 'f64vec))
           (ri (emit-sub (caddr args) 's64)))
       (if (not (and (eq? (car rb) 'u8vec) (eq? (car rv) 'f64vec)))
           (compiler-user-error src "zero-gc-c99-bcast-publish-f64! requires (u8vec f64vec s64) in" proc-name))
       (cons 'bool
             (string-append "zgc_ipc_bcast_publish_f64(" (cdr rb) ", " (cdr rb) "_len, "
                            (cdr rv) ", " (cdr rv) "_len, "
                            (zero-gc-c99-coerce (cdr ri) (car ri) 's64 src proc-name) ")"))))

    ((string=? pname "##zero-gc-c99-bcast-try-read-f64!")
     (if (not (= (length args) 4))
         (compiler-user-error src "zero-gc-c99-bcast-try-read-f64! expects (bcast cursor-s64vec dst-f64vec dst-idx) in" proc-name))
     (check-f64-allowed! src)
     (let ((rb (emit-sub (car args) 'u8vec))
           (rc (emit-sub (cadr args) 's64vec))
           (rv (emit-sub (caddr args) 'f64vec))
           (ri (emit-sub (cadddr args) 's64)))
       (if (not (and (eq? (car rb) 'u8vec) (eq? (car rc) 's64vec) (eq? (car rv) 'f64vec)))
           (compiler-user-error src "zero-gc-c99-bcast-try-read-f64! requires (u8vec s64vec f64vec s64) in" proc-name))
       (cons 'bool
             (string-append "zgc_ipc_bcast_try_read_f64(" (cdr rb) ", " (cdr rb) "_len, "
                            (cdr rc) ", " (cdr rc) "_len, "
                            (cdr rv) ", " (cdr rv) "_len, "
                            (zero-gc-c99-coerce (cdr ri) (car ri) 's64 src proc-name) ")"))))

    ;; Direct-IPC SPMC Broadcast zero-copy typed struct publish & read
    ((string=? pname "##zero-gc-c99-bcast-publish-struct!")
     (if (not (= (length args) 2))
         (compiler-user-error src "zero-gc-c99-bcast-publish-struct! expects (bcast struct-val-or-ref) in" proc-name))
     (let* ((rb (emit-sub (car args) 'u8vec))
            (rs (emit-sub (cadr args) #f))
            (sty (car rs)))
       (if (not (eq? (car rb) 'u8vec))
           (compiler-user-error src "zero-gc-c99-bcast-publish-struct! requires u8vec bcast handle in" proc-name))
       (cond
         ((zero-gc-c99-struct-ref? sty)
          (let ((ct (string-append "struct " (zero-gc-c99-struct-c-name (zero-gc-c99-struct-name sty)))))
            (cons 'bool
                  (string-append "zgc_ipc_bcast_publish_bytes(" (cdr rb) ", " (cdr rb) "_len, (const void *)("
                                 (cdr rs) "), sizeof(" ct "))"))))
         ((zero-gc-c99-struct-val? sty)
          (let ((ct (zero-gc-c99-c-type sty))
                (tmp (zero-gc-c99-fresh-tmp "_ipcb")))
            (zero-gc-bare-add-local-stack! proc-name (zero-gc-c99-type-size-bytes sty))
            (add-stmt! (string-append ct " " tmp " = " (cdr rs) ";\n"))
            (cons 'bool
                  (string-append "zgc_ipc_bcast_publish_bytes(" (cdr rb) ", " (cdr rb) "_len, (const void *)&"
                                 tmp ", sizeof(" ct "))"))))
         (else
          (compiler-user-error src "zero-gc-c99-bcast-publish-struct! requires zero-gc-struct value or ref in" proc-name)))))

    ((string=? pname "##zero-gc-c99-bcast-try-read-struct!")
     (if (not (= (length args) 3))
         (compiler-user-error src "zero-gc-c99-bcast-try-read-struct! expects (bcast cursor-s64vec struct-ref) in" proc-name))
     (let* ((rb (emit-sub (car args) 'u8vec))
            (rc (emit-sub (cadr args) 's64vec))
            (rs (emit-sub (caddr args) #f))
            (sty (car rs)))
       (if (not (and (eq? (car rb) 'u8vec) (eq? (car rc) 's64vec)))
           (compiler-user-error src "zero-gc-c99-bcast-try-read-struct! requires (u8vec s64vec struct-ref) in" proc-name))
       (if (not (zero-gc-c99-struct-ref? sty))
           (compiler-user-error src "zero-gc-c99-bcast-try-read-struct! requires struct-ref destination in" proc-name))
       (let ((ct (string-append "struct " (zero-gc-c99-struct-c-name (zero-gc-c99-struct-name sty)))))
         (cons 'bool
               (string-append "zgc_ipc_bcast_try_read_bytes(" (cdr rb) ", " (cdr rb) "_len, "
                              (cdr rc) ", " (cdr rc) "_len, (void *)("
                              (cdr rs) "), sizeof(" ct "))")))))

    ;; Direct-IPC Shared Slab generation-validated f64 ref & set!
    ((string=? pname "##zero-gc-c99-slab-f64-ref")
     (if (not (= (length args) 3))
         (compiler-user-error src "zero-gc-c99-slab-f64-ref expects (slab handle idx) in" proc-name))
     (check-f64-allowed! src)
     (let ((rs (emit-sub (car args) 'u8vec))
           (rh (emit-sub (cadr args) 's64))
           (ri (emit-sub (caddr args) 's64)))
       (if (not (eq? (car rs) 'u8vec))
           (compiler-user-error src "zero-gc-c99-slab-f64-ref requires u8vec slab handle in" proc-name))
       (cons 'f64
             (string-append "zgc_ipc_slab_read_f64(" (cdr rs) ", " (cdr rs) "_len, "
                            (zero-gc-c99-coerce (cdr rh) (car rh) 's64 src proc-name) ", "
                            (zero-gc-c99-coerce (cdr ri) (car ri) 's64 src proc-name) ")"))))

    ((string=? pname "##zero-gc-c99-slab-f64-set!")
     (if (not (= (length args) 4))
         (compiler-user-error src "zero-gc-c99-slab-f64-set! expects (slab handle idx val) in" proc-name))
     (check-f64-allowed! src)
     (let ((rs (emit-sub (car args) 'u8vec))
           (rh (emit-sub (cadr args) 's64))
           (ri (emit-sub (caddr args) 's64))
           (rv (emit-sub (cadddr args) 'f64)))
       (if (not (eq? (car rs) 'u8vec))
           (compiler-user-error src "zero-gc-c99-slab-f64-set! requires u8vec slab handle in" proc-name))
       (cons 'bool
             (string-append "zgc_ipc_slab_write_f64(" (cdr rs) ", " (cdr rs) "_len, "
                            (zero-gc-c99-coerce (cdr rh) (car rh) 's64 src proc-name) ", "
                            (zero-gc-c99-coerce (cdr ri) (car ri) 's64 src proc-name) ", "
                            (zero-gc-c99-coerce (cdr rv) (car rv) 'f64 src proc-name) ")"))))

    ;; Composable Stack Value Structs (scalars, nested structs, inline fixed arrays)
    ((string=? pname "##zero-gc-struct-make")
     (if (null? args)
         (compiler-user-error src "zero-gc-struct-make requires struct name and field values in" proc-name))
     (let* ((sname (zero-gc-c99-cst-sym (car args) src proc-name
                                        "zero-gc-struct-make first arg must be quoted struct name in"))
            (fields (zero-gc-c99-struct-lookup sname)))
       (if (not fields)
           (compiler-user-error src "Unknown zero-gc-struct:" (symbol->string sname)))
       (let ((fargs (cdr args)))
         (if (not (= (length fargs) (length fields)))
             (compiler-user-error src "zero-gc-struct-make field count mismatch for:" (symbol->string sname)))
         (let* ((sty (list 'struct sname))
                (tmp (zero-gc-c99-fresh-tmp "_st")))
           (zero-gc-bare-add-local-stack! proc-name (zero-gc-c99-type-size-bytes sty))
           (add-stmt! (string-append (zero-gc-c99-c-type sty) " " tmp ";\n"))
           (let loop ((fs fields) (as fargs))
             (if (pair? fs)
                 (let* ((fname (caar fs))
                        (fcid  (scheme-id->c-id (symbol->string fname)))
                        (fty   (cdar fs)))
                   (cond
                     ((zero-gc-c99-array-field? fty)
                      (let* ((ety (zero-gc-c99-array-elem-type fty))
                             (alen (zero-gc-c99-array-len fty))
                             (r (emit-sub (car as) ety)))
                        (if (eq? ety 'f64) (check-f64-allowed! src))
                        (if (and (zero-gc-c99-vec-type? (car r))
                                 (eq? (zero-gc-c99-vec-elem-type (car r)) ety))
                            (add-stmt!
                              (string-append "for (size_t _ai = 0u; _ai < " (number->string alen)
                                             "u; ++_ai) " tmp "." fcid "[_ai] = (_ai < " (cdr r)
                                             "_len) ? " (cdr r) "[_ai] : 0;\n"))
                            (let ((fill-c (zero-gc-c99-coerce (cdr r) (car r) ety src proc-name)))
                              (add-stmt!
                                (string-append "for (size_t _ai = 0u; _ai < " (number->string alen)
                                               "u; ++_ai) " tmp "." fcid "[_ai] = " fill-c ";\n"))))))
                     (else
                      (let ((r (emit-sub (car as) fty)))
                        (if (eq? fty 'f64) (check-f64-allowed! src))
                        (add-stmt!
                          (string-append tmp "." fcid " = "
                                         (zero-gc-c99-coerce (cdr r) (car r) fty src proc-name) ";\n")))))
                   (loop (cdr fs) (cdr as)))))
           (cons sty tmp)))))

    ((string=? pname "##zero-gc-struct-ref")
     (if (not (= (length args) 2))
         (compiler-user-error src "zero-gc-struct-ref expects (struct-val 'field) in" proc-name))
     (let* ((rs (emit-sub (car args) #f))
            (sty (car rs))
            (fname (zero-gc-c99-cst-sym (cadr args) src proc-name
                                        "zero-gc-struct-ref field must be quoted symbol in")))
       (if (not (or (zero-gc-c99-struct-val? sty) (zero-gc-c99-struct-ref? sty)))
           (compiler-user-error src "zero-gc-struct-ref target must be a zero-gc-struct value or ref in" proc-name))
       (let* ((sname (zero-gc-c99-struct-name sty))
              (fields (zero-gc-c99-struct-lookup sname))
              (fhit (and fields (assq fname fields))))
         (if (not fhit)
             (compiler-user-error src "Unknown zero-gc-struct field:" (symbol->string fname)))
         (if (zero-gc-c99-array-field? (cdr fhit))
             (compiler-user-error src "Use ##zero-gc-struct-array-ref to index inline array field:" (symbol->string fname)))
         (if (eq? (cdr fhit) 'f64) (check-f64-allowed! src))
         (let ((op (if (zero-gc-c99-struct-ref? sty) "->" ".")))
           (cons (cdr fhit)
                 (string-append "(" (cdr rs) op (scheme-id->c-id (symbol->string fname)) ")"))))))

    ((string=? pname "##zero-gc-struct-set!")
     (if (not (= (length args) 3))
         (compiler-user-error src "zero-gc-struct-set! expects (struct-val 'field new-val) in" proc-name))
     (let* ((rs (emit-sub (car args) #f))
            (sty (car rs))
            (fname (zero-gc-c99-cst-sym (cadr args) src proc-name
                                        "zero-gc-struct-set! field must be quoted symbol in")))
       (if (not (or (zero-gc-c99-struct-val? sty) (zero-gc-c99-struct-ref? sty)))
           (compiler-user-error src "zero-gc-struct-set! target must be a zero-gc-struct value or ref in" proc-name))
       (let* ((sname (zero-gc-c99-struct-name sty))
              (fields (zero-gc-c99-struct-lookup sname))
              (fhit (and fields (assq fname fields))))
         (if (not fhit)
             (compiler-user-error src "Unknown zero-gc-struct field:" (symbol->string fname)))
         (if (zero-gc-c99-array-field? (cdr fhit))
             (compiler-user-error src "Use ##zero-gc-struct-array-set! to mutate inline array field:" (symbol->string fname)))
         (let* ((fty (cdr fhit))
                (rv (emit-sub (caddr args) fty))
                (op (if (zero-gc-c99-struct-ref? sty) "->" ".")))
           (if (eq? fty 'f64) (check-f64-allowed! src))
           (add-stmt!
             (string-append (cdr rs) op (scheme-id->c-id (symbol->string fname)) " = "
                            (zero-gc-c99-coerce (cdr rv) (car rv) fty src proc-name) ";\n"))
           (cons 'void "0")))))

    ;; Inline fixed-size array field indexing inside a `zero-gc-struct` (Safe-by-Default)
    ((string=? pname "##zero-gc-struct-array-ref")
     (if (not (= (length args) 3))
         (compiler-user-error src "zero-gc-struct-array-ref expects (struct-val 'field idx) in" proc-name))
     (let* ((rs (emit-sub (car args) #f))
            (sty (car rs))
            (fname (zero-gc-c99-cst-sym (cadr args) src proc-name
                                        "zero-gc-struct-array-ref field must be quoted symbol in"))
            (idx-node (caddr args))
            (ri (emit-sub idx-node 'fixnum)))
       (if (not (or (zero-gc-c99-struct-val? sty) (zero-gc-c99-struct-ref? sty)))
           (compiler-user-error src "zero-gc-struct-array-ref requires zero-gc-struct target in" proc-name))
       (let* ((fields (zero-gc-c99-struct-lookup (zero-gc-c99-struct-name sty)))
              (fhit (and fields (assq fname fields))))
         (if (not (and fhit (zero-gc-c99-array-field? (cdr fhit))))
             (compiler-user-error src "zero-gc-struct-array-ref requires inline array field:" (symbol->string fname)))
         (let* ((ety (zero-gc-c99-array-elem-type (cdr fhit)))
                (alen (zero-gc-c99-array-len (cdr fhit)))
                (op (if (zero-gc-c99-struct-ref? sty) "->" "."))
                (ix-c (zero-gc-c99-emit-checked-index-expr
                        (cdr ri) idx-node #f (string-append (number->string alen) "u")
                        alen bounds-ctx decl-env add-stmt!)))
           (if (eq? ety 'f64) (check-f64-allowed! src))
           (cons ety (string-append "(" (cdr rs) op (scheme-id->c-id (symbol->string fname))
                                    "[" ix-c "])"))))))

    ((string=? pname "##zero-gc-struct-array-set!")
     (if (not (= (length args) 4))
         (compiler-user-error src "zero-gc-struct-array-set! expects (struct-val 'field idx val) in" proc-name))
     (let* ((rs (emit-sub (car args) #f))
            (sty (car rs))
            (fname (zero-gc-c99-cst-sym (cadr args) src proc-name
                                        "zero-gc-struct-array-set! field must be quoted symbol in"))
            (idx-node (caddr args))
            (ri (emit-sub idx-node 'fixnum)))
       (if (not (or (zero-gc-c99-struct-val? sty) (zero-gc-c99-struct-ref? sty)))
           (compiler-user-error src "zero-gc-struct-array-set! requires zero-gc-struct target in" proc-name))
       (let* ((fields (zero-gc-c99-struct-lookup (zero-gc-c99-struct-name sty)))
              (fhit (and fields (assq fname fields))))
         (if (not (and fhit (zero-gc-c99-array-field? (cdr fhit))))
             (compiler-user-error src "zero-gc-struct-array-set! requires inline array field:" (symbol->string fname)))
         (let* ((ety (zero-gc-c99-array-elem-type (cdr fhit)))
                (alen (zero-gc-c99-array-len (cdr fhit)))
                (rv (emit-sub (cadddr args) ety))
                (op (if (zero-gc-c99-struct-ref? sty) "->" ".")))
           (if (eq? ety 'f64) (check-f64-allowed! src))
           (zero-gc-c99-emit-checked-store!
             (string-append (cdr rs) op (scheme-id->c-id (symbol->string fname)))
             (cdr ri)
             (zero-gc-c99-coerce (cdr rv) (car rv) ety src proc-name)
             idx-node #f (string-append (number->string alen) "u")
             alen bounds-ctx decl-env add-stmt!)
           (cons 'void "0")))))

    ;; Strictly lvalue-checked `&var` and nested field address `&var.field`
    ((string=? pname "##zero-gc-struct-addr")
     (if (not (= (length args) 1))
         (compiler-user-error src "zero-gc-struct-addr expects (struct-var) in" proc-name))
     (let* ((arg0 (car args))
            (rs (emit-sub arg0 #f))
            (sty (car rs)))
       (cond ((zero-gc-c99-struct-ref? sty) rs)
             ((and (zero-gc-c99-struct-val? sty) (ref? arg0))
              (cons (list 'struct-ref (zero-gc-c99-struct-name sty))
                    (string-append "(&(" (cdr rs) "))")))
             (else
              (compiler-user-error src "zero-gc-struct-addr requires a local struct variable or struct-ref lvalue in" proc-name)))))

    ((string=? pname "##zero-gc-struct-field-addr")
     (if (not (= (length args) 2))
         (compiler-user-error src "zero-gc-struct-field-addr expects (struct-lvalue 'field) in" proc-name))
     (let* ((arg0 (car args))
            (rs (emit-sub arg0 #f))
            (sty (car rs))
            (fname (zero-gc-c99-cst-sym (cadr args) src proc-name
                                        "zero-gc-struct-field-addr field must be quoted symbol in")))
       (if (not (or (zero-gc-c99-struct-ref? sty)
                    (and (zero-gc-c99-struct-val? sty) (ref? arg0))))
           (compiler-user-error src "zero-gc-struct-field-addr requires local struct lvalue or struct-ref in" proc-name))
       (let* ((fields (zero-gc-c99-struct-lookup (zero-gc-c99-struct-name sty)))
              (fhit (and fields (assq fname fields))))
         (if (not (and fhit (zero-gc-c99-struct-val? (cdr fhit))))
             (compiler-user-error src "zero-gc-struct-field-addr requires nested struct field:" (symbol->string fname)))
         (let ((op (if (zero-gc-c99-struct-ref? sty) "->" ".")))
           (cons (list 'struct-ref (zero-gc-c99-struct-name (cdr fhit)))
                 (string-append "(&(" (cdr rs) op (scheme-id->c-id (symbol->string fname)) "))"))))))

    ;; Bounds-checked pointer to element `idx` of an inline `(array (struct T) N)` field
    ((string=? pname "##zero-gc-struct-array-elem-addr")
     (if (not (= (length args) 3))
         (compiler-user-error src "zero-gc-struct-array-elem-addr expects (struct-lvalue 'field idx) in" proc-name))
     (let* ((arg0 (car args))
            (rs (emit-sub arg0 #f))
            (sty (car rs))
            (fname (zero-gc-c99-cst-sym (cadr args) src proc-name
                                        "zero-gc-struct-array-elem-addr field must be quoted symbol in"))
            (idx-node (caddr args))
            (ri (emit-sub idx-node 'fixnum)))
       (if (not (or (zero-gc-c99-struct-ref? sty)
                    (and (zero-gc-c99-struct-val? sty) (ref? arg0))))
           (compiler-user-error src "zero-gc-struct-array-elem-addr requires local struct lvalue or struct-ref in" proc-name))
       (let* ((fields (zero-gc-c99-struct-lookup (zero-gc-c99-struct-name sty)))
              (fhit (and fields (assq fname fields))))
         (if (not (and fhit
                       (zero-gc-c99-array-field? (cdr fhit))
                       (zero-gc-c99-struct-val? (zero-gc-c99-array-elem-type (cdr fhit)))))
             (compiler-user-error src "zero-gc-struct-array-elem-addr requires (array (struct T) N) field:" (symbol->string fname)))
         (let* ((ety (zero-gc-c99-array-elem-type (cdr fhit)))
                (alen (zero-gc-c99-array-len (cdr fhit)))
                (op (if (zero-gc-c99-struct-ref? sty) "->" "."))
                (ix-c (zero-gc-c99-emit-checked-index-expr
                        (cdr ri) idx-node #f (string-append (number->string alen) "u")
                        alen bounds-ctx decl-env add-stmt!)))
           (cons (list 'struct-ref (zero-gc-c99-struct-name ety))
                 (string-append "(&(" (cdr rs) op (scheme-id->c-id (symbol->string fname))
                                "[" ix-c "]))"))))))

    ;; Typed struct slice `(struct-slice T)` operations (Safe-by-Default bounds checks)
    ((string=? pname "##zero-gc-struct-slice-length")
     (if (not (= (length args) 1))
         (compiler-user-error src "zero-gc-struct-slice-length expects 1 arg in" proc-name))
     (let ((rv (emit-sub (car args) #f)))
       (if (not (zero-gc-c99-struct-slice? (car rv)))
           (compiler-user-error src "zero-gc-struct-slice-length requires struct-slice arg in" proc-name))
       (cons 'fixnum (string-append "((intptr_t)" (cdr rv) "_len)"))))

    ((string=? pname "##zero-gc-struct-slice-ref")
     (if (not (= (length args) 2))
         (compiler-user-error src "zero-gc-struct-slice-ref expects (slice idx) in" proc-name))
     (let* ((rv (emit-sub (car args) #f))
            (idx-node (cadr args))
            (ri (emit-sub idx-node 'fixnum)))
       (if (not (zero-gc-c99-struct-slice? (car rv)))
           (compiler-user-error src "zero-gc-struct-slice-ref requires struct-slice arg in" proc-name))
       (let ((ix-c (zero-gc-c99-emit-checked-index-expr
                     (cdr ri) idx-node (cdr rv) (string-append (cdr rv) "_len")
                     #f bounds-ctx decl-env add-stmt!)))
         (cons (list 'struct (zero-gc-c99-struct-name (car rv)))
               (string-append "(" (cdr rv) "[" ix-c "])")))))

    ((string=? pname "##zero-gc-struct-slice-set!")
     (if (not (= (length args) 3))
         (compiler-user-error src "zero-gc-struct-slice-set! expects (slice idx val) in" proc-name))
     (let* ((rv (emit-sub (car args) #f))
            (idx-node (cadr args))
            (ri (emit-sub idx-node 'fixnum)))
       (if (not (zero-gc-c99-struct-slice? (car rv)))
           (compiler-user-error src "zero-gc-struct-slice-set! requires struct-slice arg in" proc-name))
       (let* ((ety (list 'struct (zero-gc-c99-struct-name (car rv))))
              (rval (emit-sub (caddr args) ety)))
         (zero-gc-c99-emit-checked-store!
           (cdr rv) (cdr ri) (zero-gc-c99-coerce (cdr rval) (car rval) ety src proc-name)
           idx-node (cdr rv) (string-append (cdr rv) "_len")
           #f bounds-ctx decl-env add-stmt!)
         (cons 'void "0"))))

    ((string=? pname "##zero-gc-struct-slice-elem-addr")
     (if (not (= (length args) 2))
         (compiler-user-error src "zero-gc-struct-slice-elem-addr expects (slice idx) in" proc-name))
     (let* ((rv (emit-sub (car args) #f))
            (idx-node (cadr args))
            (ri (emit-sub idx-node 'fixnum)))
       (if (not (zero-gc-c99-struct-slice? (car rv)))
           (compiler-user-error src "zero-gc-struct-slice-elem-addr requires struct-slice arg in" proc-name))
       (let ((ix-c (zero-gc-c99-emit-checked-index-expr
                     (cdr ri) idx-node (cdr rv) (string-append (cdr rv) "_len")
                     #f bounds-ctx decl-env add-stmt!)))
         (cons (list 'struct-ref (zero-gc-c99-struct-name (car rv)))
               (string-append "(&(" (cdr rv) "[" ix-c "]))")))))

    (else #f)))
