;;;----------------------------------------------------------------------------
;;
;; Zero-GC Unboxed C99 Compilation Driver, Program Pass, & Witness Emission.
;;
;; Emits native C99 entry points, reentrant `_arena` entry points for Tier-2
;; scratch functions, signature-mangled link witnesses (`___ZGC_VERIFIED_*`),
;; and compile-time scratch-budget witnesses (`___ZGC_SCRATCH_*`).

(define (zero-gc-c99-scratch-witness-name name-str sig)
  (string-append "___ZGC_SCRATCH_" (scheme-id->c-id name-str) "__" (zero-gc-sig-mangle sig)))

;; Extract compile-time constant numeric list from a `zero-gc-const` vector RHS
;; (either a homogeneous vector literal `#f32(...)` or `(##f32vector ...)`).
(define (zero-gc-c99-extract-const-vec rhs ty src name-str)
  (cond
    ((cst? rhs)
     (let ((v (cst-val rhs)))
       (case ty
         ((f64vec) (if (f64vector? v) (f64vector->list v) #f))
         ((f32vec) (if (f32vector? v) (f32vector->list v) #f))
         ((s64vec) (if (s64vector? v) (s64vector->list v) #f))
         ((u64vec) (if (u64vector? v) (u64vector->list v) #f))
         ((s32vec) (if (s32vector? v) (s32vector->list v) #f))
         ((u32vec) (if (u32vector? v) (u32vector->list v) #f))
         ((s16vec) (if (s16vector? v) (s16vector->list v) #f))
         ((u16vec) (if (u16vector? v) (u16vector->list v) #f))
         ((u8vec)  (if (u8vector? v)  (u8vector->list v)  #f))
         (else #f))))
    ((app? rhs)
     (let* ((pname (zero-gc-c99-oper-name (app-oper rhs)))
            (args  (app-args rhs))
            (ok-op?
             (and pname
                  (case ty
                    ((f64vec) (or (string=? pname "##f64vector") (string=? pname "f64vector")))
                    ((f32vec) (or (string=? pname "##f32vector") (string=? pname "f32vector")))
                    ((s64vec) (or (string=? pname "##s64vector") (string=? pname "s64vector")))
                    ((u64vec) (or (string=? pname "##u64vector") (string=? pname "u64vector")))
                    ((s32vec) (or (string=? pname "##s32vector") (string=? pname "s32vector")))
                    ((u32vec) (or (string=? pname "##u32vector") (string=? pname "u32vector")))
                    ((s16vec) (or (string=? pname "##s16vector") (string=? pname "s16vector")))
                    ((u16vec) (or (string=? pname "##u16vector") (string=? pname "u16vector")))
                    ((u8vec)  (or (string=? pname "##u8vector")  (string=? pname "u8vector")))
                    (else #f)))))
       (if (not ok-op?)
           #f
           (let loop ((as args) (acc '()))
             (cond ((null? as) (reverse acc))
                   ((and (cst? (car as)) (number? (cst-val (car as))))
                    (loop (cdr as) (cons (cst-val (car as)) acc)))
                   (else
                    (compiler-user-error src "zero-gc-const array initializer requires compile-time numeric constants:" name-str)))))))
    (else #f)))

;; Compile one `(declare (zero-gc-const (name type)))` top-level definition into
;; immutable `.rodata` Flash storage (0 mutable global RAM; safe under reentrant mode).
(define (zero-gc-c99-compile-const! vsym ty rhs export? bare-f32-only? src)
  (let* ((name-str (symbol->string vsym))
         (cid (scheme-id->c-id name-str))
         (cname (string-append "___ZGC_CONST_" cid))
         (pfx (if export? "const " "static ZGC_BARE_MAYBE_UNUSED const ")))
    (if (and bare-f32-only? (memq ty '(f64 f64vec)))
        (compiler-user-error src "zero-gc bare-metal f32-only target forbids f64 zero-gc-const:" name-str))
    (if (zero-gc-c99-vec-type? ty)
        (let ((elems (zero-gc-c99-extract-const-vec rhs ty src name-str)))
          (if (not (and elems (pair? elems)))
              (compiler-user-error src "zero-gc-const vector requires non-empty constant homogeneous vector initializer:" name-str))
          (let* ((n (length elems))
                 (ety (zero-gc-c99-vec-elem-type ty))
                 (ect (zero-gc-c99-c-type ety))
                 (vals (map (lambda (v) (zero-gc-c99-number->c v ety)) elems))
                 (joined (let join ((xs vals))
                           (if (null? (cdr xs))
                               (car xs)
                               (string-append (car xs) ", " (join (cdr xs))))))
                 (c-decl
                  (string-append
                    pfx ect " " cname "[" (number->string n) "] = { " joined " };\n"
                    "static ZGC_BARE_MAYBE_UNUSED const size_t " cname "_len = " (number->string n) "u;\n")))
            (set! *zero-gc-c99-consts*
                  (cons (vector vsym name-str ty cname n c-decl export? (and (cst? rhs) (cst-val rhs)))
                        *zero-gc-c99-consts*))))
        (if (not (cst? rhs))
            (compiler-user-error src "zero-gc-const scalar requires compile-time literal initializer:" name-str)
            (let* ((v (cst-val rhs))
                   (ok? (cond ((eq? ty 'bool) (boolean? v))
                              ((memq ty '(f64 f32)) (number? v))
                              ((zero-gc-c99-int-type? ty) (and (integer? v) (exact? v)))
                              (else #f))))
              (if (not ok?)
                  (compiler-user-error src "zero-gc-const scalar initializer type mismatch:" name-str))
              (let ((c-decl (string-append pfx (zero-gc-c99-c-type ty) " " cname " = "
                                           (zero-gc-c99-number->c v ty) ";\n")))
                (set! *zero-gc-c99-consts*
                      (cons (vector vsym name-str ty cname #f c-decl export?) *zero-gc-c99-consts*))))))))

;; Compile one top-level `(define (name p...) (declare (zero-gc)) ...)` with a `zero-gc-sig`.
(define (zero-gc-c99-compile-def! name-str sig prc-node export? bare-f32-only?)
  (let* ((parms (prc-parms prc-node))
         (ptys  (car sig))
         (rty   (cdr sig))
         (src   (node-source prc-node)))
    (if (or (prc-rest? prc-node) (prc-keys prc-node) (pair? (prc-opts prc-node)))
        (compiler-user-error src "zero-gc-sig procedure cannot have rest/optional/key parameters:" name-str))
    (if (not (= (length parms) (length ptys)))
        (compiler-user-error src "zero-gc-sig parameter count mismatch for:" name-str))
    (if (and bare-f32-only?
             (or (eq? rty 'f64)
                 (and (zero-gc-c99-mv-ret? rty) (memq 'f64 (cdr rty)))
                 (let loop ((ps ptys))
                   (and (pair? ps)
                        (or (eq? (car ps) 'f64)
                            (eq? (zero-gc-c99-base-vec-type (car ps)) 'f64vec)
                            (loop (cdr ps)))))))
        (compiler-user-error src "zero-gc bare-metal f32-only target forbids f64 signature:" name-str))
    (let* ((pnames (let loop ((ps parms) (i 0) (acc '()))
                     (if (null? ps)
                         (reverse acc)
                         (loop (cdr ps) (+ i 1)
                               (cons (string-append "a" (number->string i)) acc)))))
           (disj-syms (zero-gc-c99-disjoint-params-of (string->symbol name-str)))
           (disj-fs (map (lambda (p) (and (memq (var-name p) disj-syms) #t)) parms))
           (vmap (map (lambda (p t nm) (cons p (cons t nm))) parms ptys pnames))
           (stmts (list '()))
           (reset-arena (begin (set! *zero-gc-c99-cur-uses-arena* #f)
                               (set! *zero-gc-c99-cur-has-subcall* #f)
                               (set! *zero-gc-c99-cur-rty* rty)
                               (zero-gc-c99-sroa-lens-reset!)
                               (for-each
                                 (lambda (cd)
                                   (if (vector-ref cd 4)
                                       (zero-gc-c99-sroa-len-register! (vector-ref cd 3) (vector-ref cd 4))))
                                 *zero-gc-c99-consts*)
                               (zero-gc-bare-add-local-stack!
                                 name-str
                                 (+ (if (eq? rty 'void) 0 (zero-gc-c99-type-size-bytes rty))
                                    (let sloop ((ts ptys) (acc 0))
                                      (if (null? ts)
                                          acc
                                          (sloop (cdr ts) (+ acc (zero-gc-c99-type-size-bytes (car ts))))))))))
           (body-res (zero-gc-c99-emit-expr (prc-body prc-node) vmap #f (node-env prc-node)
                                            name-str rty stmts bare-f32-only?
                                            (vector '() '() '() '())))
           (uses-arena? *zero-gc-c99-cur-uses-arena*)
           (has-subcall? *zero-gc-c99-cur-has-subcall*)
           (needs-arena-body? (or uses-arena? has-subcall?))
           (reentrant-only? *zero-gc-c99-bare-reentrant-mode*)
           (local-scratch-b (if uses-arena? (max 8 (zero-gc-bare-local-scratch-of name-str)) 0))
           (arena-body-prologue
            (if uses-arena?
                (if reentrant-only?
                    (string-append
                      "int _zgc_ext_arena = (_zgc_arena_p != NULL); (void)_zgc_ext_arena;\n"
                      "if (!_zgc_ext_arena) { "
                      (zero-gc-c99-zero-return-stmt rty)
                      " }\n")
                    (string-append
                      "int _zgc_ext_arena = (_zgc_arena_p != NULL); (void)_zgc_ext_arena;\n"
                      "#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L && !defined(ZGC_BARE_FREESTANDING)\n"
                      "static _Thread_local uint8_t _zgc_sbuf[" (number->string local-scratch-b) "u];\n"
                      "#else\n"
                      "static uint8_t _zgc_sbuf[" (number->string local-scratch-b) "u];\n"
                      "#endif\n"
                      "zgc_bare_arena_t _zgc_local_arena;\n"
                      "if (!_zgc_ext_arena) {\n"
                      "  zgc_bare_arena_init(&_zgc_local_arena, _zgc_sbuf, sizeof(_zgc_sbuf));\n"
                      "  _zgc_arena_p = &_zgc_local_arena;\n"
                      "}\n"))
                "int _zgc_ext_arena = (_zgc_arena_p != NULL); (void)_zgc_ext_arena; (void)_zgc_arena_p;\n"))
           (esc-chk (if (and (or (zero-gc-c99-vec-type? (car body-res))
                                 (zero-gc-c99-struct-ref? (car body-res))
                                 (eq? (car body-res) 'sroa-rec)
                                 (and (pair? (car body-res)) (eq? (caar body-res) 'sroa-box))
                                 (and (eq? (car body-res) 'sroa-values)
                                      (not (zero-gc-c99-mv-ret? rty))))
                             (not (eq? rty 'void)))
                        (compiler-user-error src "zero-gc escape violation: local stack/scratch aggregate, struct-ref, or values cannot be returned from:" name-str)))
           (fn-name (zero-gc-c99-fn-name name-str sig))
           (ret-c (cond
                    ((eq? rty 'void) "")
                    ((zero-gc-c99-mv-ret? rty)
                     (if (not (eq? (car body-res) 'sroa-values))
                         (compiler-user-error src "zero-gc-sig multi-value procedure must return (values ...):" name-str))
                     (let ((elems (cdr body-res))
                           (etys  (zero-gc-c99-mv-types rty)))
                       (if (not (= (length elems) (length etys)))
                           (compiler-user-error src "zero-gc-sig multi-value return arity mismatch in:" name-str))
                       (let loop ((es elems) (ts etys) (i 0)
                                  (acc (list (string-append (zero-gc-c99-c-type rty) " _zgc_ret;\n"))))
                         (if (null? es)
                             (apply string-append (reverse (cons "return _zgc_ret;\n" acc)))
                             (let ((e (car es)) (t (car ts)))
                               (if (or (zero-gc-c99-vec-type? (car e))
                                       (eq? (car e) 'sroa-rec)
                                       (eq? (car e) 'sroa-values))
                                   (compiler-user-error src "zero-gc-sig multi-value return element must be scalar in:" name-str))
                               (loop (cdr es) (cdr ts) (+ i 1)
                                     (cons (string-append "_zgc_ret.v" (number->string i) " = "
                                                          (zero-gc-c99-coerce (cdr e) (car e) t src name-str) ";\n")
                                           acc)))))))
                    (else
                     (string-append "return "
                                    (zero-gc-c99-coerce (cdr body-res) (car body-res) rty src name-str)
                                    ";\n"))))
           (param-silence
            (apply string-append
              (map (lambda (t nm)
                     (if (zero-gc-c99-vec-type? t)
                         (string-append "(void)" nm "; (void)" nm "_len;\n")
                         (string-append "(void)" nm ";\n")))
                   ptys pnames)))
           (fmt-params (zero-gc-c99-format-params-ex ptys pnames disj-fs))
           (fmt-args (zero-gc-c99-format-call-args ptys pnames))
           (arena-params
            (if (null? ptys)
                "zgc_bare_arena_t *_zgc_arena_p"
                (string-append "zgc_bare_arena_t *_zgc_arena_p, " fmt-params)))
           (arena-null-args
            (if (null? ptys)
                "NULL"
                (string-append "NULL, " fmt-args)))
           (static-pfx (if export? "" "static ZGC_BARE_MAYBE_UNUSED "))
           (c-code
            (if needs-arena-body?
                (string-append
                  static-pfx (zero-gc-c99-c-type rty) " " fn-name "_arena("
                  arena-params ") {\n"
                  param-silence
                  arena-body-prologue
                  (apply string-append (reverse (car stmts)))
                  ret-c
                  "}\n"
                  static-pfx (zero-gc-c99-c-type rty) " " fn-name "(" fmt-params ") {\n"
                  (if (eq? rty 'void) "" "return ")
                  fn-name "_arena(" arena-null-args ");\n"
                  "}\n")
                (string-append
                  static-pfx (zero-gc-c99-c-type rty) " " fn-name "(" fmt-params ") {\n"
                  param-silence
                  (apply string-append (reverse (car stmts)))
                  ret-c
                  "}\n"
                  static-pfx (zero-gc-c99-c-type rty) " " fn-name "_arena("
                  arena-params ") {\n"
                  "(void)_zgc_arena_p;\n"
                  (if (eq? rty 'void) "" "return ")
                  fn-name "(" fmt-args ");\n"
                  "}\n"))))
      (set! *zero-gc-c99-defs*
            (cons (vector name-str sig c-code export? #t disj-fs) *zero-gc-c99-defs*)))))

;; Pre-scan local `zero-gc-sig` definitions to compute transitive local arena usage
;; so calls to arena-free helpers elide `_zgc_ext_arena` branches statically.
(define (zero-gc-c99-compute-arena-map! local-defs)
  (let ((direct (make-table 'test: eq?))
        (edges  (make-table 'test: eq?)))
    (define (scan-node node cur-sym)
      (cond
        ((app? node)
         (let* ((oper (app-oper node))
                (args (app-args node))
                (pname (zero-gc-c99-oper-name oper)))
           (if pname
               (cond
                 ((or (string=? pname "##make-f64vector")
                      (string=? pname "##make-f64vector-small")
                      (string=? pname "##make-f32vector")
                      (string=? pname "##make-f32vector-small")
                      (string=? pname "##make-s64vector")
                      (string=? pname "##make-s64vector-small")
                      (string=? pname "##make-u64vector")
                      (string=? pname "##make-u64vector-small")
                      (string=? pname "##make-s32vector")
                      (string=? pname "##make-s32vector-small")
                      (string=? pname "##make-u32vector")
                      (string=? pname "##make-u32vector-small")
                      (string=? pname "##make-s16vector")
                      (string=? pname "##make-s16vector-small")
                      (string=? pname "##make-u16vector")
                      (string=? pname "##make-u16vector-small")
                      (string=? pname "##make-u8vector")
                      (string=? pname "##make-u8vector-small")
                      (string=? pname "##make-vector")
                      (string=? pname "make-vector"))
                  (if (and (pair? args) (cst? (car args))
                           (integer? (cst-val (car args)))
                           (> (cst-val (car args)) 64))
                      (table-set! direct cur-sym #t)))
                 (else
                  (let ((gsym (string->symbol pname)))
                    (cond ((assq gsym *zero-gc-c99-local-sigs*)
                           (table-set! edges cur-sym
                                       (cons gsym (table-ref edges cur-sym '()))))
                          ((zero-gc-extern? (node-env node) gsym)
                           (table-set! direct cur-sym #t)))))))
           (scan-node oper cur-sym)
           (for-each (lambda (a) (scan-node a cur-sym)) args)))
        ((prc? node) (scan-node (prc-body node) cur-sym))
        ((tst? node)
         (scan-node (tst-pre node) cur-sym)
         (scan-node (tst-con node) cur-sym)
         (scan-node (tst-alt node) cur-sym))
        ((conj? node)
         (scan-node (conj-pre node) cur-sym)
         (scan-node (conj-alt node) cur-sym))
        ((disj? node)
         (scan-node (disj-pre node) cur-sym)
         (scan-node (disj-alt node) cur-sym))
        ((set? node)
         (scan-node (set-val node) cur-sym))
        (else #f)))
    (for-each (lambda (ld)
                (table-set! direct (car ld) #f)
                (scan-node (cdr ld) (car ld)))
              local-defs)
    (let loop ((changed #t))
      (if changed
          (let ((c #f))
            (for-each
              (lambda (ld)
                (let ((s (car ld)))
                  (if (not (table-ref direct s #f))
                      (if (let chk ((cs (table-ref edges s '())))
                            (and (pair? cs)
                                 (or (table-ref direct (car cs) #f)
                                     (chk (cdr cs)))))
                          (begin (table-set! direct s #t) (set! c #t))))))
              local-defs)
            (loop c))))
    (set! *zero-gc-c99-arena-map*
          (map (lambda (ld) (cons (car ld) (table-ref direct (car ld) #f)))
               local-defs))))

;; Register all top-level `(declare (zero-gc-sig ...))` definitions in `program`.
(define (zero-gc-c99-compile-program! program)
  (zero-gc-c99-reset!)
  ;; Pass 0: Detect `(declare (zero-gc-bare))` / `(declare (zero-gc-bare-f32))`,
  ;; plus all `(declare (zero-gc-struct ...))` and `(declare (zero-gc-bare-import ...))`.
  (for-each
    (lambda (ptree)
      (let ((env (node-env ptree)))
        (if (zero-gc-bare? env)
            (set! *zero-gc-c99-bare-mode* #t))
        (if (zero-gc-bare-f32? env)
            (set! *zero-gc-c99-bare-f32-mode* #t))
        (if (zero-gc-bare-reentrant? env)
            (set! *zero-gc-c99-bare-reentrant-mode* #t))
        (for-each
          (lambda (sd)
            (zero-gc-c99-register-struct! (car sd) (cdr sd)))
          (zero-gc-struct-defs env))
        (for-each
          (lambda (hdr)
            (zero-gc-c99-register-bare-import! hdr))
          (zero-gc-bare-imports env))
        (for-each
          (lambda (cd)
            (zero-gc-c99-register-const-decl! (car cd) (cdr cd)))
          (zero-gc-const-defs env))
        (for-each
          (lambda (dj)
            (zero-gc-c99-register-disjoint! (car dj) (cdr dj)))
          (zero-gc-disjoint-defs env))
        (let ((ms (zero-gc-max-stack env)))
          (if ms (set! *zero-gc-c99-max-stack* ms)))))
    program)
  (if *zero-gc-c99-bare-f32-mode*
      (for-each
        (lambda (sd)
          (for-each
            (lambda (f)
              (let ((fty (cdr f)))
                (if (or (eq? fty 'f64)
                        (and (zero-gc-c99-array-field? fty)
                             (eq? (zero-gc-c99-array-elem-type fty) 'f64)))
                    (compiler-user-error
                      #f
                      "zero-gc bare-metal f32-only target forbids f64 field in struct:"
                      (symbol->string (car sd))))))
            (cdr sd)))
        *zero-gc-c99-structs*))
  ;; Pass 1: Collect all local `zero-gc-sig` definitions so forward calls resolve cleanly.
  (let ((local-defs '()))
    (for-each
      (lambda (ptree)
        (if (def? ptree)
            (let* ((var (def-var ptree))
                   (vsym (var-name var))
                   (rhs (def-val ptree))
                   (const-hit (assq vsym *zero-gc-c99-const-decls*))
                   (sig (or (zero-gc-sig (node-env ptree) vsym)
                            (and (prc? rhs) (zero-gc-sig (node-env rhs) vsym)))))
              (cond
                (const-hit
                 (let ((exp? (or (not (block-compilation? (node-env ptree)))
                                 (zero-gc-export? (node-env ptree) vsym))))
                   (zero-gc-c99-compile-const!
                     vsym (cdr const-hit) rhs exp? *zero-gc-c99-bare-f32-mode* (node-source ptree))))
                (sig
                 (if (not (and (prc? rhs) (zero-gc? (node-env rhs))))
                     (compiler-user-error
                       (node-source ptree)
                       "zero-gc-sig requires procedure to be declared (zero-gc):"
                       (symbol->string vsym)))
                 (set! *zero-gc-c99-local-sigs*
                       (cons (cons vsym sig) *zero-gc-c99-local-sigs*))
                 (set! local-defs (cons (cons vsym rhs) local-defs)))
                (*zero-gc-c99-bare-mode*
                 (compiler-user-error
                   (node-source ptree)
                   "zero-gc-bare requires every top-level definition to declare (zero-gc-sig ...) or (zero-gc-const ...):"
                   (symbol->string vsym)))))))
      program)
    (zero-gc-c99-compute-arena-map! local-defs))
  ;; Pass 2: Compile every collected `zero-gc-sig` procedure to native C99.
  (for-each
    (lambda (ptree)
      (if (def? ptree)
          (let* ((var (def-var ptree))
                 (vsym (var-name var))
                 (hit (assq vsym *zero-gc-c99-local-sigs*)))
            (if hit
                (let* ((rhs (def-val ptree))
                       (sig (cdr hit))
                       (exp? (or (not (block-compilation? (node-env ptree)))
                                 (zero-gc-export? (node-env ptree) vsym)
                                 (zero-gc-export? (node-env rhs) vsym))))
                  (zero-gc-c99-compile-def! (symbol->string vsym) sig rhs exp? *zero-gc-c99-bare-f32-mode*))))))
    program)
  ;; Pass 3: Verify acyclic Call-DAG (in bare-metal mode) and compute exact WC-Scratch bounds.
  (if (pair? *zero-gc-c99-defs*)
      (zero-gc-bare-verify-dag-and-wc-scratch! *zero-gc-c99-bare-mode*)))

;; Emit C99 declarations, function bodies, and signature/scratch witnesses into module C output.
(define (targ-dump-zero-gc-c99-decls)
  (if (or (pair? *zero-gc-c99-defs*)
          (pair? *zero-gc-c99-consts*)
          (pair? *zero-gc-c99-extern-sigs*))
      (begin
        (targ-line)
        (targ-display "#include <stdint.h>") (targ-line)
        (targ-display "#include <stddef.h>") (targ-line)
        (targ-display "#ifndef ZGC_BARE_NO_MATH_H") (targ-line)
        (targ-display "#include <math.h>") (targ-line)
        (targ-display "#endif") (targ-line)
        (targ-display "#ifdef __cplusplus") (targ-line)
        (targ-display "extern \"C\" {") (targ-line)
        (targ-display "#endif") (targ-line)
        ;; 0a. User-declared zero-gc stack value structs (topologically ordered)
        (for-each
          (lambda (sd)
            (targ-display (zero-gc-c99-struct-def-str (car sd) (cdr sd))))
          (zero-gc-c99-ordered-structs))
        ;; 0b. Register-return struct typedefs for `(-> (values ...))` multi-value signatures
        (for-each
          (lambda (mty)
            (targ-display (zero-gc-c99-mv-struct-def-str mty)))
          (zero-gc-c99-collect-mv-ret-types))
        ;; 0c. Immutable Flash `.rodata` constants & LUT arrays (`zero-gc-const`)
        (for-each
          (lambda (cd)
            (targ-display (vector-ref cd 5)))
          (reverse *zero-gc-c99-consts*))
        ;; 1. Extern prototypes & signature-mangled / scratch-budget extern witnesses
        (for-each
          (lambda (ext)
            (let* ((nm (car ext))
                   (sig (cdr ext))
                   (fn (zero-gc-c99-fn-name nm sig))
                   (wt (zero-gc-c99-witness-name nm sig))
                   (sw (zero-gc-c99-scratch-witness-name nm sig)))
              (targ-display "extern ")
              (targ-display (zero-gc-c99-c-type (cdr sig)))
              (targ-display " ")
              (targ-display fn)
              (targ-display "(")
              (targ-display (zero-gc-c99-format-proto-params (car sig)))
              (targ-display ");")
              (targ-line)
              (targ-display "extern ")
              (targ-display (zero-gc-c99-c-type (cdr sig)))
              (targ-display " ")
              (targ-display fn)
              (targ-display "_arena(zgc_bare_arena_t *")
              (if (pair? (car sig))
                  (begin (targ-display ", ") (targ-display (zero-gc-c99-format-proto-params (car sig)))))
              (targ-display ");")
              (targ-line)
              (targ-display "extern const int ")
              (targ-display wt)
              (targ-display ";")
              (targ-line)
              (targ-display "extern const size_t ")
              (targ-display sw)
              (targ-display ";")
              (targ-line)))
          (reverse *zero-gc-c99-extern-sigs*))
        ;; 2. Forward prototypes for local functions (enables mutual/forward calls)
        (for-each
          (lambda (d)
            (let* ((nm (vector-ref d 0))
                   (sig (vector-ref d 1))
                   (fn (zero-gc-c99-fn-name nm sig))
                   (exp? (vector-ref d 3))
                   (uses-arena? (vector-ref d 4))
                   (disj-fs (if (>= (vector-length d) 6) (vector-ref d 5) '()))
                   (proto-ps (zero-gc-c99-format-proto-params-ex (car sig) disj-fs)))
              (if uses-arena?
                  (begin
                    (if (not exp?) (targ-display "static "))
                    (targ-display (zero-gc-c99-c-type (cdr sig)))
                    (targ-display " ")
                    (targ-display fn)
                    (targ-display "_arena(zgc_bare_arena_t *")
                    (if (pair? (car sig))
                        (begin (targ-display ", ") (targ-display proto-ps)))
                    (targ-display ");")
                    (targ-line)))
              (if (not exp?) (targ-display "static "))
              (targ-display (zero-gc-c99-c-type (cdr sig)))
              (targ-display " ")
              (targ-display fn)
              (targ-display "(")
              (targ-display proto-ps)
              (targ-display ");")
              (targ-line)))
          (reverse *zero-gc-c99-defs*))
        ;; 3. Function bodies, signature-mangled witnesses, & WC-Scratch link witnesses
        (for-each
          (lambda (d)
            (let* ((nm (vector-ref d 0))
                   (sig (vector-ref d 1))
                   (code (vector-ref d 2))
                   (exp? (vector-ref d 3))
                   (wt (zero-gc-c99-witness-name nm sig))
                   (sw (zero-gc-c99-scratch-witness-name nm sig))
                   (kw (zero-gc-c99-stack-witness-name nm sig))
                   (wc-b (zero-gc-bare-wc-scratch-of nm))
                   (wc-s (zero-gc-bare-wc-stack-of nm)))
              (targ-display code)
              (if exp?
                  (begin
                    (targ-display "const int ")
                    (targ-display wt)
                    (targ-display " = 1;")
                    (targ-line)
                    (targ-display "const size_t ")
                    (targ-display sw)
                    (targ-display " = ")
                    (targ-display wc-b)
                    (targ-display "u;")
                    (targ-line)
                    (targ-display "const size_t ")
                    (targ-display kw)
                    (targ-display " = ")
                    (targ-display wc-s)
                    (targ-display "u;")
                    (targ-line)))))
          (reverse *zero-gc-c99-defs*))
        (targ-display "#ifdef __cplusplus") (targ-line)
        (targ-display "}") (targ-line)
        (targ-display "#endif") (targ-line)
        (targ-line))))

;; Emit volatile reference to all required signature-mangled extern witnesses in `___init_mod`.
(define (targ-dump-zero-gc-c99-inits)
  (for-each
    (lambda (ext)
      (let ((wt (zero-gc-c99-witness-name (car ext) (cdr ext))))
        (targ-display "(void)*(volatile const int *)&")
        (targ-display wt)
        (targ-display ";")
        (targ-line)))
    (reverse *zero-gc-c99-extern-sigs*)))
