;;;----------------------------------------------------------------------------
;;
;; Dumping of objects

;; These routines write out the C code that represents the Scheme objects
;; contained in the compilation module.

;; The compiler unit plan is made only after semantic scanning has assigned
;; all control points and FrameSpecs. It owns physical host placement, not
;; Scheme control or root analysis. A procedure is the natural physical host
;; for Scheme-only code; no module-size threshold or compiler flag selects it.
;; Embedded C retains the configured layout until its host assumptions have
;; an explicit contract. Lists and FrameSpecs in this private plan are read-only.
;; The first admissible split is a return block with no local edges.
;; The preceding global jump terminates, and POLL names the next entry.
;; Only register moves may precede POLL in the moved block.
(define (targ-plan-return-host obj)
  (let* ((info (cadr obj))
         (code (keep (lambda (x) x) (stretchable-vector->list (vector-ref info 0)))))
    (define (operation x)
      (and (pair? x) (car x)))
    (define (return-label x)
      (and (eq? (operation x) 'label)
           (eq? (targ-lbl-val? (cdr x)) 'return)
           (not (targ-lbl-goto? (cdr x)))
           (cdr x)))
    (let loop ((rest code) (before '()))
      (if (and (pair? rest) (pair? (cdr rest)))
          (let ((label (return-label (car rest))))
            (or (and label
                     (pair? before)
                     (equal? (operation (car before)) "JUMPGLOSAFE")
                     (let scan ((tail (cdr rest)) (block (list (car rest))))
                       (and (pair? tail)
                            (let ((op (operation (car tail))))
                              (cond
                               ((and (eq? op 'set-r)
                                     (member (operation (caddar tail)) '(r "STK")))
                                (scan (cdr tail) (cons (car tail) block)))
                               ((and (equal? op "POLL")
                                     (pair? (cdr tail))
                                     (return-label (cadr tail))
                                     (eq? (cadar tail) (targ-lbl-num (cdadr tail))))
                                (vector label (reverse (cons (car tail) block))
                                        (append (reverse before) (cdr tail))
                                        (cdadr tail)))
                               (else #f))))))
                (loop (cdr rest) (cons (car rest) before))))
          #f))))

;; Automatic contiguous CFG host partitioning for oversized pure-Scheme
;; procedures (proved in CfgHostPartitionRefinement.lean, cfg_host_partition.qnt,
;; and compiled-host/cfg-host-partition/harness.c). Keeps every local glbl jump
;; and possible fallthrough inside one physical C host, pins canonical entry
;; (block 0 & block 1) and any 0-val-lbl dead components to host 0, and caps
;; per-host block count to collapse quadratic GCC SSA/RA memory & compile time.
;; Flag-driven & CFG-adaptive contiguous host partitioning for oversized
;; pure-Scheme procedures (proved in CfgHostPartitionRefinement.lean,
;; cfg_host_partition.qnt, and compiled-host/cfg-host-partition/harness.c).
;; Controlled via `-cfg-host-limit N` (C target semantics-preserving option) or
;; `(targ-cfg-host-limit)` alongside `(targ-auto-cfg-host-layout?)`:
;;   < 0 : adaptive (scales per-host block target from Gambit's -compactness,
;;         dominates largest indivisible component S_max, bounds hosts to
;;         O(sqrt(N)), and requires >= 25% quadratic SSA reduction 4*sum(B^2)<=3*N^2)
;;   = 0 : disabled for automatic partitioning (only splits when forced)
;;   > 0 : explicit per-host block target N (auto-triggers at >= 2*N blocks)
(define targ-cfg-host-limit (make-parameter -1))
(define targ-active-cfg-host-limit #f)

(define (targ-effective-cfg-host-limit)
  (let ((opt (if (fixnum? targ-active-cfg-host-limit)
                 targ-active-cfg-host-limit
                 (targ-cfg-host-limit))))
    (if (fixnum? opt) opt -1)))

(define (targ-adaptive-cfg-base-target limit)
  (if (> limit 0)
      limit
      (let* ((raw-c (targ-compactness))
             (c (if (fixnum? raw-c)
                    (max 0 (min 9 raw-c))
                    targ-default-compactness)))
        (- 448 (* c 32)))))

(define (targ-isqrt n)
  (if (< n 2)
      n
      (let loop ((x (quotient n 2)))
        (let ((nx (quotient (+ x (quotient n x)) 2)))
          (if (>= nx x) x (loop nx))))))

(define (targ-plan-cfg-hosts obj #!optional (forced? #f))
  (let* ((limit (targ-effective-cfg-host-limit))
         (base-target (targ-adaptive-cfg-base-target limit))
         (auto-min-blocks (* 2 base-target))
         (proc (car obj))
         (info (cadr obj))
         (code-vec (vector-ref info 0)))
    (and (or forced? (and (not (= limit 0))
                          (>= (stretchable-vector-length code-vec) auto-min-blocks)))
         (let* ((unique-name (targ-unique-name proc))
                (code (stretchable-vector->list code-vec))
                (val-lbls (vector-ref info 1))
                (blocks
                 (list->vector
                  (let split ((rest code) (block '()) (result '()))
                    (cond ((null? rest) (reverse (cons (reverse block) result)))
                          ((and (pair? (car rest)) (eq? (caar rest) 'label))
                           (split (cdr rest) (list (car rest)) (cons (reverse block) result)))
                          (else (split (cdr rest) (cons (car rest) block) result))))))
                (count (vector-length blocks)))
           (and (or forced? (and (not (= limit 0)) (>= count auto-min-blocks)))
                (let ((parents (make-vector count))
                      (labels (make-table 'test: eq?))
                      (owners (make-table 'test: eq?))
                      (depth 0))
                  (define (find index)
                    (let ((parent (vector-ref parents index)))
                      (if (= index parent) index
                          (let ((root (find parent)))
                            (vector-set! parents index root)
                            root))))
                  (define (join left right)
                    (vector-set! parents (find left) (find right)))
                  (define (visit node index)
                    (if (pair? node)
                        (cond
                         ((eq? (car node) 'glbl)
                          (if (eq? (caddr node) unique-name)
                              (let ((target (table-ref labels (cadr node) #f)))
                                (if target (join index target)))))
                         ((equal? (car node) "JUMPINT") #f)
                         ((memq (car node) '(label line cell)) #f)
                         (else (visit (car node) index) (visit (cdr node) index)))))
                  (define (scan-stmt node index set-last! set-arg-branch!)
                    (if (and (pair? node) (not (memq (car node) '(label line))))
                        (if (eq? (car node) 'seq)
                            (for-each
                             (lambda (sub) (scan-stmt sub index set-last! set-arg-branch!))
                             (cdr node))
                            (begin
                              (visit node index)
                              (let ((op (car node)))
                                (set-last! op)
                                (cond
                                 ((equal? op "IF_NARGS_EQ") (set-arg-branch!))
                                 ((member op '("IF" "BEGIN_SWITCH" "BEGIN_SWITCH_FIXNUM"
                                               "BEGIN_SWITCH_CHAR" "BEGIN_SWITCH_SYMKEY"
                                               "BEGIN_SETUP_CLO" "BEGIN_ALLOC_LIST"))
                                  (set! depth (+ depth 1)))
                                 ((member op '("END_IF" "END_SWITCH" "END_SWITCH_FIXNUM"
                                               "END_SWITCH_CHAR" "END_SWITCH_SYMKEY"
                                               "END_SETUP_CLO" "END_ALLOC_LIST"))
                                  (set! depth (- depth 1)))))))))
                  (define (flatten-blocks indices)
                    (let outer ((rem indices) (acc '()))
                      (if (null? rem)
                          (reverse acc)
                          (let inner ((blk (vector-ref blocks (car rem))) (a acc))
                            (if (null? blk)
                                (outer (cdr rem) a)
                                (inner (cdr blk) (cons (car blk) a)))))))
                  (let initialize ((index 0))
                    (if (< index count)
                        (begin
                          (vector-set! parents index index)
                          (let ((block (vector-ref blocks index)))
                            (if (> index 0)
                                (table-set! labels (targ-lbl-num (cdar block)) index)))
                          (initialize (+ index 1)))))
                  (let connect ((index 0))
                    (if (< index count)
                        (let ((last #f) (argument-branch? #f))
                          (for-each
                           (lambda (node)
                             (scan-stmt node index
                                        (lambda (op) (set! last op))
                                        (lambda () (set! argument-branch? #t))))
                           (vector-ref blocks index))
                          (if (and (< (+ index 1) count)
                                   (or argument-branch?
                                       (not (= depth 0))
                                       (not (member last '("GOTO" "JUMPINT" "JUMPGLOSAFE"
                                                           "JUMPGLONOTSAFE" "JUMPRET"
                                                           "JUMPPRM" "JUMPGENSAFE"
                                                           "JUMPGENNOTSAFE" "JUMPEXTPRM"
                                                           "JUMPEXT")))))
                              (join index (+ index 1)))
                          (connect (+ index 1)))))
                  (and (= depth 0)
                       (let ((comp-blocks (make-table 'test: eqv?))
                             (comp-order '())
                             (val-block-set (make-table 'test: eqv?)))
                         (for-each
                          (lambda (lbl)
                            (let ((bi (table-ref labels (targ-lbl-num lbl) #f)))
                              (if bi (table-set! val-block-set bi #t))))
                          val-lbls)
                         (let collect ((index 0))
                           (if (< index count)
                               (let ((root (find index)))
                                 (if (not (table-ref comp-blocks root #f))
                                     (set! comp-order (cons root comp-order)))
                                 (table-set! comp-blocks root
                                             (cons index (table-ref comp-blocks root '())))
                                 (collect (+ index 1)))))
                         (let* ((ordered-roots (reverse comp-order))
                                (comp-has-val (make-table 'test: eqv?))
                                (comp-size (make-table 'test: eqv?)))
                           (for-each
                            (lambda (r)
                              (let ((idxs (table-ref comp-blocks r '())))
                                (table-set! comp-size r (length idxs))
                                (table-set! comp-has-val r
                                            (let lp ((xs idxs))
                                              (and (pair? xs)
                                                   (or (table-ref val-block-set (car xs) #f)
                                                       (lp (cdr xs))))))))
                            ordered-roots)
                           (let* ((entry-root (find 0))
                                  (val-roots (keep (lambda (r) (table-ref comp-has-val r #f)) ordered-roots))
                                  (non-val-roots (keep (lambda (r) (not (table-ref comp-has-val r #f))) ordered-roots))
                                  (max-hosts (max 2 (targ-isqrt count)))
                                  (target (if (and forced? (< count auto-min-blocks))
                                              (max 1 (quotient (+ count 3) 4))
                                              (max base-target
                                                   (quotient (+ count max-hosts -1) max-hosts)))))
                             (and (>= (length val-roots) 2)
                                  (eqv? (car val-roots) entry-root)
                                  (let pack ((rest (cdr val-roots))
                                             (cur-roots (list (car val-roots)))
                                             (cur-sz (table-ref comp-size (car val-roots)))
                                             (groups '()))
                                    (if (null? rest)
                                        (let* ((raw-groups (reverse (cons (reverse cur-roots) groups)))
                                               (all-groups (cons (append (car raw-groups) non-val-roots)
                                                                 (cdr raw-groups)))
                                               (nb-hosts (length all-groups))
                                               (block-hosts (make-vector count 0))
                                               (bins (make-vector nb-hosts '()))
                                               (host-entries (make-vector nb-hosts '()))
                                               (sum-sq 0))
                                          (and (>= nb-hosts 2)
                                               (begin
                                                 (let assign ((gs all-groups) (h 0))
                                                   (if (pair? gs)
                                                       (begin
                                                         (let ((idxs '()))
                                                           (for-each
                                                            (lambda (r)
                                                              (for-each
                                                               (lambda (b)
                                                                 (vector-set! block-hosts b h)
                                                                 (set! idxs (cons b idxs)))
                                                               (table-ref comp-blocks r '())))
                                                            (car gs))
                                                           (let ((blen (length idxs)))
                                                             (set! sum-sq (+ sum-sq (* blen blen))))
                                                           (vector-set! bins h (sort-list idxs <)))
                                                         (assign (cdr gs) (+ h 1)))))
                                                 ;; Adaptive cost-benefit gate: require >= 25% quadratic
                                                 ;; SSA/RA reduction (4*sum(B_h^2) <= 3*N^2) unless forced.
                                                 (and (or forced? (<= (* 4 sum-sq) (* 3 (* count count))))
                                                      (begin
                                                        (for-each
                                                         (lambda (label)
                                                           (let ((h (vector-ref block-hosts
                                                                                (table-ref labels (targ-lbl-num label)))))
                                                             (vector-set! host-entries h
                                                                          (cons label (vector-ref host-entries h)))))
                                                         val-lbls)
                                                        (let emit-plan ((h 0) (result '()))
                                                          (if (= h nb-hosts)
                                                              (and (every? pair? (map (lambda (host) (vector-ref host 0)) result))
                                                                   (vector 'cfg (reverse result) owners))
                                                              (let* ((indices (vector-ref bins h))
                                                                     (pieces (flatten-blocks indices))
                                                                     (entries (reverse (vector-ref host-entries h))))
                                                                (let bind ((rs entries) (slot 1))
                                                                  (if (pair? rs)
                                                                      (begin
                                                                        (table-set! owners (car rs) (cons h slot))
                                                                        (bind (cdr rs) (+ slot 1)))))
                                                                (emit-plan (+ h 1)
                                                                           (cons (vector entries pieces) result))))))))))
                                        (let* ((r (car rest))
                                               (sz (table-ref comp-size r)))
                                          (if (and (or (>= cur-sz target)
                                                       (> (+ cur-sz sz) target))
                                                   (< (+ (length groups) 2) max-hosts))
                                              (pack (cdr rest) (list r) sz (cons (reverse cur-roots) groups))
                                              (pack (cdr rest) (cons r cur-roots) (+ cur-sz sz) groups))))))))))))))))

(define (targ-cfg-host-name host index)
  (if (= index 0) host
      (list 'append host "_cfg_" (number->string index))))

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

(define (targ-end-dump)
  (targ-line)
  (targ-display "#endif")
  (targ-line)
  (close-output-port targ-port)
  (set! targ-port #f)
  (set! targ-filename #f)
  (set! targ-current-filename #f)
  (set! targ-source-filename #f))

(define (targ-sort lst ->string)
  (sort-list
    lst
    (lambda (x y)
      (string<? (->string (car x)) (->string (car y))))))

(define (targ-write-rsrc-names marker lst)
  (targ-display "( ")
  (targ-write-escaped marker)
  (targ-line)
  (for-each
    (lambda (r)
      (let ((name (targ-rsrc-name r)))
        (write-returning-len-without-read-macros name targ-port)
        (targ-line)))
    lst)
  (targ-display ") ")
  (targ-write-escaped marker)
  (targ-line))

(define (targ-write-escaped obj)
  ;; writes obj so that it can't be part of valid C code (even in a
  ;; C string or mutliline C comment)
  (targ-display "#|*/\"*/\"")
  (write-returning-len-without-read-macros obj targ-port)
  (targ-display "|#"))

