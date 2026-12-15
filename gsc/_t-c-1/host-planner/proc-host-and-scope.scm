
(define (targ-cfg-host-plan? plan)
  (and plan (eq? (vector-ref plan 0) 'cfg)))

;; Internal experiment switch, scoped to one compilation request.
(define targ-indexed-host-layout? (make-parameter #f))
;; Opt-in switch for threshold-based automatic CFG host partitioning (requires
;; computed-goto multi-host builds; off by default for --enable-single-host and MSVC).
(define targ-auto-cfg-host-layout? (make-parameter #f))

(define (targ-plan-procedure-hosts obj #!optional (forced? #t))
  ;; User-authored C can refer to host-local state and labels outside
  ;; the structured edge graph. Ordinary append nodes also carry
  ;; compiler-owned constructs such as DEF_GLBL and remain eligible.
  ;; Symbolic unit-plan fixtures (e.g. frame-spec.scm) pass mock atoms.
  (and (pair? obj)
       (pair? (cdr obj))
       (vector? (cadr obj))
       (let* ((limit (targ-effective-cfg-host-limit))
              (auto-min-blocks (* 2 (targ-adaptive-cfg-base-target limit)))
              (code-vec (vector-ref (cadr obj) 0)))
         (and (or forced? (and (not (= limit 0))
                               (>= (stretchable-vector-length code-vec) auto-min-blocks)))
              (let ((code (stretchable-vector->list code-vec)))
                (and (every? (lambda (node) (not (and (pair? node) (eq? (car node) 'opaque-c)))) code)
                     (if forced?
                         (or (targ-plan-cfg-hosts obj #t)
                             (targ-plan-return-host obj))
                         (targ-plan-cfg-hosts obj #f))))))))

(define (targ-plan-c-scope c-decls c-procs c-inits c-objs)
  ;; Preserve compiler-produced function boundaries instead of conflating
  ;; them with opaque user declarations. A role is provenance, not permission
  ;; to move code across hosts or to ignore callback/root/label dependencies.
  (let loop ((rest c-decls) (decls '()) (functions '()))
    (cond ((null? rest)
           (vector (reverse decls) (reverse functions) c-procs c-inits c-objs))
          ((and (pair? (car rest)) (eq? (caar rest) 'c-function-decl))
           (loop (cdr rest) decls (cons (car rest) functions)))
          (else (loop (cdr rest) (cons (car rest) decls) functions)))))

(define (targ-plan-compilation-unit procs label-count c-decls c-procs c-inits c-objs)
  ;; Compiler-synthesized C interface type-tag and constant-object macros
  ;; (___C_TAG_* / ___C_OBJ_*) are emitted at file scope before all hosts and
  ;; carry no host-local state, so they remain compatible with procedure-host.
  (define (targ-c-tag-obj? x)
    (and (pair? x)
         (string? (car x))
         (let* ((name (car x))
                (len (string-length name))
                (prefix-tag (string-append c-id-prefix "C_TAG_"))
                (prefix-obj (string-append c-id-prefix "C_OBJ_"))
                (len-tag (string-length prefix-tag))
                (len-obj (string-length prefix-obj)))
           (or (and (>= len len-tag)
                    (string=? (substring name 0 len-tag) prefix-tag))
               (and (>= len len-obj)
                    (string=? (substring name 0 len-obj) prefix-obj))))))
  (let* ((scope (targ-plan-c-scope c-decls c-procs c-inits c-objs))
         (raw-decls (vector-ref scope 0))
         ;; The declaration author certifies the complete unit, including raw
         ;; procedure bodies, for whole GVM procedures as physical hosts.
         ;; Outlining individual blocks inside such units is a separate proof.
         (declared? (and (pair? raw-decls)
                         (every? (lambda (x)
                                   (and (pair? x)
                                        (eq? (car x) 'c-procedure-host-decl)
                                        (string? (cdr x))))
                                 raw-decls)
                         (null? c-inits)
                         (every? targ-c-tag-obj? c-objs)
                         (or (null? c-procs) (not targ-inline-c-proc?))))
         (configured? (and (not declared?)
                           (or (pair? c-decls) (pair? c-procs)
                               (pair? c-inits) (pair? c-objs))))
         (forced? (targ-indexed-host-layout?)))
    (vector (if configured? 'configured 'procedures)
            procs
            label-count
            (and (not configured?)
                 (not declared?)
                 (or forced?
                     (targ-auto-cfg-host-layout?)
                     (and (fixnum? targ-active-cfg-host-limit)
                          (not (= targ-active-cfg-host-limit 0))))
                 (let ((placements (make-table 'test: eq?)))
                   (for-each
                    (lambda (proc)
                      (let ((split (targ-plan-procedure-hosts proc forced?)))
                        (if split (table-set! placements proc split))))
                    procs)
                   (and (> (table-length placements) 0) placements)))
            scope)))

(define (targ-report-c-scope unit)
  ;; Reuse the ordinary verbose diagnostic port. Do not put audit comments
  ;; in generated C: adding a line can change user C's __LINE__ expansion.
  (if targ-info-port
      (let ((scope (targ-compilation-unit-c-scope unit)))
        (display "Foreign C scope: declarations=" targ-info-port)
        (display (length (vector-ref scope 0)) targ-info-port)
        (display " out-of-line-functions=" targ-info-port)
        (display (length (vector-ref scope 1)) targ-info-port)
        (display " procedures=" targ-info-port)
        (display (length (vector-ref scope 2)) targ-info-port)
        (display " initializers=" targ-info-port)
        (display (length (vector-ref scope 3)) targ-info-port)
        (display " objects=" targ-info-port)
        (display (length (vector-ref scope 4)) targ-info-port)
        (newline targ-info-port))))

(define (targ-compilation-unit-return-host unit obj)
  (let ((placements (vector-ref unit 3)))
    (and placements (table-ref placements obj #f))))

(define (targ-return-host-name host)
  (list 'append host "_return_host"))

(define (targ-compilation-unit-host-layout unit) (vector-ref unit 0))
(define (targ-compilation-unit-procedures unit) (vector-ref unit 1))
(define (targ-compilation-unit-label-count unit) (vector-ref unit 2))
(define (targ-compilation-unit-c-scope unit) (vector-ref unit 4))

(define (targ-heap-dump filename c-decls c-inits c-objs module-descr linker-name c-procs)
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
         (unit
          (targ-plan-compilation-unit prc-list targ-lbl-alloc
                                      c-decls c-procs c-inits c-objs))
         (prm-list
          (targ-extract-primitives (targ-compilation-unit-procedures unit)))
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
          (vector-ref module-descr 2)))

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
     module-meta-info)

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
    (targ-define-count "SUBCOUNT" (length sub-list))
    (targ-macro-definition '("HOST_LAYOUT")
      (case (targ-compilation-unit-host-layout unit)
        ((procedures) '("HOST_LAYOUT_PROCEDURES"))
        (else '("HOST_LAYOUT_CONFIGURED"))))
    (if (and (vector-ref unit 3) (> (table-length (vector-ref unit 3)) 0))
        (targ-macro-definition '("INDEXED_HOST_ENTRIES") 1))
    (targ-report-c-scope unit)
    (targ-define-count "LBLCOUNT" (targ-compilation-unit-label-count unit))
    (targ-define-count "OFDCOUNT" ofd-count)
    (targ-macro-definition '("MODDESCR") (targ-heap-ref-obj module-descr))
    (targ-display "#include \"gambit.h\"")
    (targ-line)

    (targ-dump-sym-key-glo-comp sym-list key-list glo-list)
    (targ-dump-cns cns-list)
    (targ-dump-sub sub-list)
    (targ-dump-prc unit c-objs c-decls ofd-count)
    (if (not (= (targ-compilation-unit-label-count unit) targ-lbl-alloc))
        (compiler-internal-error "physical host emission added control points"))
    (targ-dump-mod prm-list c-inits sym-list key-list)
    (targ-end-dump)))
