;;;----------------------------------------------------------------------------
;;
;; Safe-by-Default Bounds Checking, Static Loop-Range Elimination, and
;; C99 `switch` Jump-Table Recognition for `zero-gc-c99`
;; (`_t-c-1/zero-gc-c99-bounds.scm`)
;;
;; Guarantees memory safety for all slice and inline-array indexing under
;; `(declare (safe))` (the default) via single unsigned fail-closed checks
;; `(size_t)idx >= len`, while statically proving and eliding bounds checks
;; for constant in-bounds indices and monotonic `0 <= i < len` loops so
;; GCC auto-vectorizes hot control/DSP loops at full native C speed.

(define *zero-gc-c99-sroa-lens* '()) ;; alist `(cname-str . const-len)` reset per proc

(define (zero-gc-c99-sroa-lens-reset!)
  (set! *zero-gc-c99-sroa-lens* '()))

(define (zero-gc-c99-sroa-len-register! cname n)
  (set! *zero-gc-c99-sroa-lens* (cons (cons cname n) *zero-gc-c99-sroa-lens*)))

(define (zero-gc-c99-sroa-len-lookup cname)
  (let loop ((l *zero-gc-c99-sroa-lens*))
    (cond ((null? l) #f)
          ((string=? (caar l) cname) (cdar l))
          (else (loop (cdr l))))))

(define (zero-gc-c99-const-int-val node)
  (and (cst? node)
       (integer? (cst-val node))
       (exact? (cst-val node))
       (cst-val node)))

;; True iff local variable `var` is mutated anywhere inside `node` via `set!`.
(define (zero-gc-c99-var-mutated? var node)
  (cond
    ((set? node)
     (or (eq? (set-var node) var)
         (zero-gc-c99-var-mutated? var (set-val node))))
    ((app? node)
     (or (zero-gc-c99-var-mutated? var (app-oper node))
         (let loop ((as (app-args node)))
           (and (pair? as)
                (or (zero-gc-c99-var-mutated? var (car as))
                    (loop (cdr as)))))))
    ((tst? node)
     (or (zero-gc-c99-var-mutated? var (tst-pre node))
         (zero-gc-c99-var-mutated? var (tst-con node))
         (zero-gc-c99-var-mutated? var (tst-alt node))))
    ((conj? node)
     (or (zero-gc-c99-var-mutated? var (conj-pre node))
         (zero-gc-c99-var-mutated? var (conj-alt node))))
    ((disj? node)
     (or (zero-gc-c99-var-mutated? var (disj-pre node))
         (zero-gc-c99-var-mutated? var (disj-alt node))))
    ((prc? node)
     (zero-gc-c99-var-mutated? var (prc-body node)))
    (else #f)))

;; True iff `expr` is strictly non-decreasing on any variable in `mono-set`:
;; `v` itself or `(+ v K)` / `(##fx+ v K)` with constant `K >= 0`.
(define (zero-gc-c99-monotonic-step-set? mono-set expr)
  (cond
    ((and (ref? expr) (memq (ref-var expr) mono-set)) #t)
    ((app? expr)
     (let ((pname (zero-gc-c99-oper-name (app-oper expr)))
           (args (app-args expr)))
       (and pname
            (= (length args) 2)
            (or (string=? pname "##fx+")
                (string=? pname "##fxwrap+")
                (string=? pname "+"))
            (let ((a (car args)) (b (cadr args)))
              (or (and (ref? a) (memq (ref-var a) mono-set)
                       (let ((k (zero-gc-c99-const-int-val b))) (and k (>= k 0) (<= k 64))))
                  (and (ref? b) (memq (ref-var b) mono-set)
                       (let ((k (zero-gc-c99-const-int-val a))) (and k (>= k 0) (<= k 64)))))))))
    (else #f)))

;; True iff loop parameter `var` at argument position `pos` is strictly
;; loop-invariant (never mutated via `set!` and every recursive call to
;; `loop-var` in `body-node` passes `(ref var)` unchanged at `pos`).
(define (zero-gc-c99-loop-var-invariant? loop-var var pos body-node)
  (and (not (zero-gc-c99-var-mutated? var body-node))
       (let check ((n body-node))
         (cond
           ((app? n)
            (let ((oper (app-oper n))
                  (args (app-args n)))
              (if (and (ref? oper) (eq? (ref-var oper) loop-var))
                  (and (< pos (length args))
                       (let ((arg (list-ref args pos)))
                         (and (ref? arg) (eq? (ref-var arg) var)))
                       (let loop ((as args))
                         (or (null? as) (and (check (car as)) (loop (cdr as))))))
                  (and (check oper)
                       (let loop ((as args))
                         (or (null? as) (and (check (car as)) (loop (cdr as)))))))))
           ((tst? n) (and (check (tst-pre n)) (check (tst-con n)) (check (tst-alt n))))
           ((conj? n) (and (check (conj-pre n)) (check (conj-alt n))))
           ((disj? n) (and (check (disj-pre n)) (check (disj-alt n))))
           ((prc? n) (check (prc-body n)))
           ((set? n) (check (set-val n)))
           (else #t)))))

;; Verify that every recursive call to `loop-var` in `node` passes a monotonic
;; non-decreasing update at argument position `idx-pos` for `idx-var`, tracking
;; derived monotonic temps across Gambit's unrolled `let` chains (`v1 = i+1`, `v2 = v1+1`).
(define (zero-gc-c99-loop-var-nonneg-invariant? loop-var idx-var idx-pos init-node body-node)
  (let ((init-k (zero-gc-c99-const-int-val init-node)))
    (and init-k
         (>= init-k 0)
         (not (zero-gc-c99-var-mutated? idx-var body-node))
         (let check ((n body-node) (mset (list idx-var)))
           (cond
             ((app? n)
              (let ((oper (app-oper n))
                    (args (app-args n)))
                (cond
                  ((and (ref? oper) (eq? (ref-var oper) loop-var))
                   (and (< idx-pos (length args))
                        (zero-gc-c99-monotonic-step-set? mset (list-ref args idx-pos))))
                  ((prc? oper)
                   (and (let loop ((as args))
                          (or (null? as) (and (check (car as) mset) (loop (cdr as)))))
                        (let ((next-mset
                               (let loop ((ps (prc-parms oper)) (as args) (ms mset))
                                 (if (or (null? ps) (null? as))
                                     ms
                                     (loop (cdr ps) (cdr as)
                                           (if (and (zero-gc-c99-monotonic-step-set? ms (car as))
                                                    (not (zero-gc-c99-var-mutated? (car ps) (prc-body oper))))
                                               (cons (car ps) ms)
                                               ms))))))
                          (check (prc-body oper) next-mset))))
                  (else
                   (and (check oper mset)
                        (let loop ((as args))
                          (or (null? as)
                              (and (check (car as) mset) (loop (cdr as))))))))))
             ((tst? n) (and (check (tst-pre n) mset) (check (tst-con n) mset) (check (tst-alt n) mset)))
             ((conj? n) (and (check (conj-pre n) mset) (check (conj-alt n) mset)))
             ((disj? n) (and (check (disj-pre n) mset) (check (disj-alt n) mset)))
             ((prc? n) (check (prc-body n) mset))
             ((set? n) (check (set-val n) mset))
             (else #t))))))

;; Recognize `(##...vector-length v)` or `(##zero-gc-struct-slice-length v)` -> `v-cname` or `#f`.
(define (zero-gc-c99-vec-len-target node vmap)
  (and (app? node)
       (= (length (app-args node)) 1)
       (let ((pname (zero-gc-c99-oper-name (app-oper node))))
         (and pname
              (or (string=? pname "##f64vector-length")
                  (string=? pname "##f32vector-length")
                  (string=? pname "##s64vector-length")
                  (string=? pname "##u64vector-length")
                  (string=? pname "##u8vector-length")
                  (string=? pname "##vector-length")
                  (string=? pname "vector-length")
                  (string=? pname "##zero-gc-struct-slice-length"))
              (let ((arg (car (app-args node))))
                (and (ref? arg)
                     (let ((hit (assq (ref-var arg) vmap)))
                       (and hit (cddr hit)))))))))

;; Extend bounds context for a named-`let` loop:
;;   1. Propagates `len-vars` through invariant loop params and renamed slice aliases.
;;   2. Registers every monotonic non-decreasing (`>= 0`) loop counter in `mono-vars`.
(define (zero-gc-c99-extend-loop-bctx loop-var loop-ps init-args lv-names lv-map vmap body-node bctx)
  (let* ((loop-len-vars
          (let loop ((ps loop-ps) (inits init-args) (pos 0) (acc (vector-ref bctx 1)))
            (if (null? ps)
                acc
                (let* ((p (car ps))
                       (init-n (car inits))
                       (lv-vec (and (zero-gc-c99-loop-var-invariant? loop-var p pos body-node)
                                    (or (zero-gc-c99-vec-len-target init-n lv-map)
                                        (and (ref? init-n)
                                             (let ((h (assq (ref-var init-n) (vector-ref bctx 1))))
                                               (and h (cdr h))))))))
                  (loop (cdr ps) (cdr inits) (+ pos 1)
                        (if lv-vec (cons (cons p lv-vec) acc) acc))))))
         (alias-len-vars
          (let loop ((ps loop-ps) (inits init-args) (nms lv-names) (pos 0) (acc loop-len-vars))
            (if (null? ps)
                acc
                (let ((p (car ps)) (init-n (car inits)) (nm (car nms)))
                  (if (and (zero-gc-c99-loop-var-invariant? loop-var p pos body-node)
                           (ref? init-n)
                           (assq (ref-var init-n) vmap))
                      (let ((orig-c (cddr (assq (ref-var init-n) vmap))))
                        (loop (cdr ps) (cdr inits) (cdr nms) (+ pos 1)
                              (let remap ((ls acc) (out acc))
                                (if (null? ls)
                                    out
                                    (remap (cdr ls)
                                           (if (string=? (cdar ls) orig-c)
                                               (cons (cons (caar ls) nm) out)
                                               out))))))
                      (loop (cdr ps) (cdr inits) (cdr nms) (+ pos 1) acc))))))
         (new-monos
          (let loop ((ps loop-ps) (inits init-args) (pos 0) (acc (vector-ref bctx 2)))
            (if (null? ps)
                acc
                (loop (cdr ps) (cdr inits) (+ pos 1)
                      (if (zero-gc-c99-loop-var-nonneg-invariant?
                            loop-var (car ps) pos (car inits) body-node)
                          (cons (car ps) acc)
                          acc))))))
    (vector (vector-ref bctx 0)
            alias-len-vars
            new-monos
            (vector-ref bctx 3))))

;; Extract static upper-bound proofs from a conditional predicate `pre-node`
;; for variables already known to be `>= 0` (in `mono-vars`).
;; Returns list of `(var . (vec . v-cname))` or `(var . (const . K))`.
(define (zero-gc-c99-extract-bound-proofs pre-node vmap len-vars mono-vars)
  (cond
    ((conj? pre-node)
     (append (zero-gc-c99-extract-bound-proofs (conj-pre pre-node) vmap len-vars mono-vars)
             (zero-gc-c99-extract-bound-proofs (conj-alt pre-node) vmap len-vars mono-vars)))
    ((app? pre-node)
     (let ((pname (zero-gc-c99-oper-name (app-oper pre-node)))
           (args (app-args pre-node)))
       (if (and pname (= (length args) 2))
           (cond
             ((or (string=? pname "##fx<") (string=? pname "<"))
              (let ((lhs (car args)) (rhs (cadr args)))
                (if (and (ref? lhs) (memq (ref-var lhs) mono-vars))
                    (let ((v (ref-var lhs))
                          (direct-vec (zero-gc-c99-vec-len-target rhs vmap))
                          (const-k (zero-gc-c99-const-int-val rhs)))
                      (cond
                        (direct-vec (list (cons v (cons 'vec direct-vec))))
                        ((and (ref? rhs) (assq (ref-var rhs) len-vars))
                         (list (cons v (cons 'vec (cdr (assq (ref-var rhs) len-vars))))))
                        ((and const-k (> const-k 0))
                         (list (cons v (cons 'const const-k))))
                        (else '())))
                    '())))
             ((or (string=? pname "##fx>") (string=? pname ">"))
              (let ((lhs (car args)) (rhs (cadr args)))
                (if (and (ref? rhs) (memq (ref-var rhs) mono-vars))
                    (let ((v (ref-var rhs))
                          (direct-vec (zero-gc-c99-vec-len-target lhs vmap))
                          (const-k (zero-gc-c99-const-int-val lhs)))
                      (cond
                        (direct-vec (list (cons v (cons 'vec direct-vec))))
                        ((and (ref? lhs) (assq (ref-var lhs) len-vars))
                         (list (cons v (cons 'vec (cdr (assq (ref-var lhs) len-vars))))))
                        ((and const-k (> const-k 0))
                         (list (cons v (cons 'const const-k))))
                        (else '())))
                    '())))
             (else '()))
           '())))
    (else '())))

;; True iff index `idx-node` is statically proven in `[0, len)` for `vec-cname`
;; (or compile-time constant length `const-len-opt`).
(define (zero-gc-c99-index-proven-safe? idx-node vec-cname const-len-opt bounds-ctx)
  (let ((k (zero-gc-c99-const-int-val idx-node)))
    (cond
      ((and k const-len-opt (>= k 0) (< k const-len-opt)) #t)
      ((ref? idx-node)
       (let ((v (ref-var idx-node)))
         (let loop ((bs bounds-ctx))
           (if (null? bs)
               #f
               (let ((b (car bs)))
                 (if (and (eq? (car b) v)
                          (or (and vec-cname (eq? (cadr b) 'vec) (string=? (cddr b) vec-cname))
                              (and const-len-opt (eq? (cadr b) 'const) (<= (cddr b) const-len-opt))))
                     #t
                     (loop (cdr bs))))))))
      (else #f))))

;; Emit a bounds-guarded or statically-proven-safe element read expression.
(define (zero-gc-c99-emit-checked-index-expr
          idx-c idx-node vec-cname len-expr const-len-opt bounds-ctx decl-env add-stmt!)
  (if (or (not (safe? decl-env))
          (zero-gc-c99-index-proven-safe? idx-node vec-cname const-len-opt bounds-ctx))
      idx-c
      (let ((ix (zero-gc-c99-fresh-tmp "_ix")))
        (add-stmt!
          (string-append
            "intptr_t " ix " = (intptr_t)(" idx-c ");\n"
            "if ((size_t)" ix " >= (size_t)(" len-expr ")) { "
            (zero-gc-c99-zero-return-stmt *zero-gc-c99-cur-rty*)
            " }\n"))
        ix)))

;; Emit a bounds-guarded or statically-proven-safe element store statement.
(define (zero-gc-c99-emit-checked-store!
          target-lhs-prefix idx-c rhs-c idx-node vec-cname len-expr const-len-opt bounds-ctx decl-env add-stmt!)
  (if (or (not (safe? decl-env))
          (zero-gc-c99-index-proven-safe? idx-node vec-cname const-len-opt bounds-ctx))
      (add-stmt! (string-append target-lhs-prefix "[" idx-c "] = " rhs-c ";\n"))
      (let ((ix (zero-gc-c99-fresh-tmp "_ix")))
        (add-stmt!
          (string-append
            "intptr_t " ix " = (intptr_t)(" idx-c ");\n"
            "if ((size_t)" ix " < (size_t)(" len-expr ")) { "
            target-lhs-prefix "[(size_t)" ix "] = " rhs-c "; }\n")))))

;;----------------------------------------------------------------------------
;; Integer `case` -> C99 `switch` Jump-Table Recognition
;;
;; Matches Gambit's `pt-case` expansion:
;;   (if (or (##eqv? x k1) (##eqv? x k2)) body1 (if (##eqv? x k3) body2 default))

(define (zero-gc-c99-extract-eqv-cases pre-node target-var-opt)
  (cond
    ((disj? pre-node)
     (let ((r1 (zero-gc-c99-extract-eqv-cases (disj-pre pre-node) target-var-opt)))
       (and r1
            (let ((r2 (zero-gc-c99-extract-eqv-cases (disj-alt pre-node) (car r1))))
              (and r2 (cons (car r1) (append (cdr r1) (cdr r2))))))))
    ((app? pre-node)
     (let ((pname (zero-gc-c99-oper-name (app-oper pre-node)))
           (args (app-args pre-node)))
       (and pname
            (= (length args) 2)
            (or (string=? pname "##eqv?")
                (string=? pname "##eq?")
                (string=? pname "##fx=")
                (string=? pname "="))
            (let ((a (car args)) (b (cadr args)))
              (cond
                ((and (ref? a) (zero-gc-c99-const-int-val b)
                      (or (not target-var-opt) (eq? (ref-var a) target-var-opt)))
                 (cons (ref-var a) (list (zero-gc-c99-const-int-val b))))
                ((and (ref? b) (zero-gc-c99-const-int-val a)
                      (or (not target-var-opt) (eq? (ref-var b) target-var-opt)))
                 (cons (ref-var b) (list (zero-gc-c99-const-int-val a))))
                (else #f))))))
    (else #f)))

;; Returns `#(var clauses default-node)` when `tst-node` is an integer switch chain
;; of >= 2 distinct constant cases on the same integer local var; else `#f`.
(define (zero-gc-c99-match-switch-chain tst-node vmap)
  (let ((first (zero-gc-c99-extract-eqv-cases (tst-pre tst-node) #f)))
    (if (not first)
        #f
        (let* ((svar (car first))
               (hit (assq svar vmap)))
          (if (not (and hit (zero-gc-c99-int-type? (cadr hit))))
              #f
              (let loop ((n tst-node) (seen '()) (clauses '()))
                (if (tst? n)
                    (let ((ex (zero-gc-c99-extract-eqv-cases (tst-pre n) svar)))
                      (if ex
                          (let ((ks (let dedup ((xs (cdr ex)) (acc '()))
                                      (if (null? xs)
                                          (reverse acc)
                                          (if (or (memv (car xs) seen) (memv (car xs) acc))
                                              (dedup (cdr xs) acc)
                                              (dedup (cdr xs) (cons (car xs) acc)))))))
                            (loop (tst-alt n)
                                  (append ks seen)
                                  (cons (cons ks (tst-con n)) clauses)))
                          (and (>= (length clauses) 2)
                               (vector svar (reverse clauses) n))))
                    (and (>= (length clauses) 2)
                         (vector svar (reverse clauses) n)))))))))

;; Emit a C99 `switch ((int64_t)var)` jump table for a matched integer `case` chain.
(define (zero-gc-c99-emit-switch
          sw vmap loop-ctx decl-env proc-name expected-ty bare-f32-only? bctx src add-stmt!)
  (let* ((svar (vector-ref sw 0))
         (clauses (vector-ref sw 1))
         (def-node (vector-ref sw 2))
         (sv-cname (cddr (assq svar vmap)))
         (c-res
          (map (lambda (cl)
                 (let* ((cs (list '()))
                        (r (zero-gc-c99-emit-expr (cdr cl) vmap loop-ctx decl-env proc-name
                                                  expected-ty cs bare-f32-only? bctx)))
                   (vector (car cl) r (reverse (car cs)))))
               clauses))
         (d-stmts (list '()))
         (d-res (zero-gc-c99-emit-expr def-node vmap loop-ctx decl-env proc-name
                                       expected-ty d-stmts bare-f32-only? bctx))
         (res-ty (or expected-ty
                     (let find-ty ((rs (cons d-res (map (lambda (x) (vector-ref x 1)) c-res))))
                       (cond ((null? rs) 'void)
                             ((not (eq? (caar rs) 'loop-continue)) (caar rs))
                             (else (find-ty (cdr rs)))))))
         (tmp (if (or (eq? res-ty 'void) (eq? res-ty 'loop-continue))
                  #f
                  (zero-gc-c99-fresh-tmp "_sw"))))
    (if tmp
        (add-stmt! (string-append (zero-gc-c99-c-type res-ty) " " tmp
                                  (if (zero-gc-c99-struct-val? res-ty) " = {0};\n" " = 0;\n"))))
    (add-stmt!
      (string-append
        "switch ((int64_t)(" sv-cname ")) {\n"
        (apply string-append
          (map (lambda (cv)
                 (let ((ks (vector-ref cv 0))
                       (r  (vector-ref cv 1))
                       (ss (vector-ref cv 2)))
                   (string-append
                     (apply string-append
                       (map (lambda (k) (string-append "case " (number->string k) "LL:\n")) ks))
                     "{\n"
                     (apply string-append ss)
                     (if (and tmp (not (eq? (car r) 'loop-continue)))
                         (string-append tmp " = "
                                        (zero-gc-c99-coerce (cdr r) (car r) res-ty src proc-name)
                                        ";\n")
                         "")
                     "break;\n}\n")))
               c-res))
        "default: {\n"
        (apply string-append (reverse (car d-stmts)))
        (if (and tmp (not (eq? (car d-res) 'loop-continue)))
            (string-append tmp " = "
                           (zero-gc-c99-coerce (cdr d-res) (car d-res) res-ty src proc-name)
                           ";\n")
            "")
        "break;\n}\n}\n"))
    (cons res-ty (or tmp "0"))))
