;;;----------------------------------------------------------------------------
;;
;; Direct Native C99 Unboxed Compiler for `(declare (zero-gc-sig ...))`
;; (Type, mangling, formatting, and shared arena helpers live in
;; `_t-c-1/zero-gc-c99-types.scm`.)

;; Returns `(type . c-expr-str)` while appending C statements into `stmts-box`.
;; Also tracks lexical region depth and scratch watermark ceiling for
;; SROA stack lowering and `##with-zero-gc-frame` lexical scratch regions.
(define (zero-gc-c99-emit-expr node vmap loop-ctx decl-env proc-name expected-ty stmts-box bare-f32-only? bctx)

  (define (strip-outer-parens s)
    (let ((n (string-length s)))
      (if (and (>= n 2)
               (char=? (string-ref s 0) #\()
               (char=? (string-ref s (- n 1)) #\)))
          (let lp ((i 1) (depth 1))
            (cond
             ((= i (- n 1))
              (if (= depth 1) (substring s 1 (- n 1)) s))
             ((= depth 0) s)
             (else
              (let ((ch (string-ref s i)))
                (lp (+ i 1)
                    (cond ((char=? ch #\() (+ depth 1))
                          ((char=? ch #\)) (- depth 1))
                          (else depth)))))))
          s)))

  (define (add-stmt! s)
    (set-car! stmts-box (cons s (car stmts-box))))

  (define (emit-sub sub exp-ty)
    (zero-gc-c99-emit-expr sub vmap loop-ctx decl-env proc-name exp-ty stmts-box bare-f32-only? bctx))

  (define (check-f64-allowed! src)
    (if bare-f32-only?
        (compiler-user-error
          src
          "zero-gc bare-metal f32-only target forbids f64 operation in"
          proc-name)))

  ;; All <= 32-bit signed/unsigned integers (s8/u8/s16/u16/s32/u32) fit
  ;; losslessly in signed 64-bit `fixnum`/`s64` (`int64_t`), preventing both
  ;; 32-bit wraparound/UB overflow and C signed-vs-unsigned comparison traps.
  (define (promote-int-ty t1 t2 exp)
    (cond ((or (eq? t1 'u64) (eq? t2 'u64) (eq? exp 'u64)) 'u64)
          ((or (eq? t1 's64) (eq? t2 's64) (eq? exp 's64)) 's64)
          (else 'fixnum)))

  (define (widen-int-hint ty)
    (cond ((eq? ty 'u64) 'u64)
          ((eq? ty 's64) 's64)
          ((eq? ty 'fixnum) 'fixnum)
          ((and ty (zero-gc-c99-int-type? ty)) #f)
          (else ty)))

  (define (int-fits-ty? v ty)
    (declare (generic))
    (case ty
      ((s8)  (and (>= v -128) (<= v 127)))
      ((u8)  (and (>= v 0) (<= v 255)))
      ((s16) (and (>= v -32768) (<= v 32767)))
      ((u16) (and (>= v 0) (<= v 65535)))
      ((s32) (and (>= v -2147483648) (<= v 2147483647)))
      ((u32) (and (>= v 0) (<= v 4294967295)))
      ((s64 fixnum) (and (>= v -9223372036854775808) (<= v 9223372036854775807)))
      ((u64) (and (>= v 0) (<= v 18446744073709551615)))
      (else #f)))

  (define (emit-binop-int op a-node b-node hint src)
    (let* ((safe-hint (widen-int-hint hint))
           (ra (emit-sub a-node safe-hint))
           (rb (emit-sub b-node safe-hint))
           (ty (promote-int-ty (car ra) (car rb) safe-hint))
           (ca (zero-gc-c99-coerce (cdr ra) (car ra) ty src proc-name))
           (cb (zero-gc-c99-coerce (cdr rb) (car rb) ty src proc-name))
           (ut (zero-gc-c99-unsigned-c-type ty))
           (ct (zero-gc-c99-c-type ty)))
      (cons ty
            (string-append "((" ct ")(((" ut ")(" ca ")) " op " ((" ut ")(" cb "))))"))))

  (define (emit-binop-fp op a-node b-node src)
    (let* ((ra (emit-sub a-node (if (eq? expected-ty 'f32) 'f32 'f64)))
           (rb (emit-sub b-node (car ra)))
           (ty (if (and (eq? (car ra) 'f32) (eq? (car rb) 'f32)) 'f32 'f64)))
      (if (eq? ty 'f64) (check-f64-allowed! src))
      (let ((ca (zero-gc-c99-coerce (cdr ra) (car ra) ty src proc-name))
            (cb (zero-gc-c99-coerce (cdr rb) (car rb) ty src proc-name)))
        (cons ty (string-append "((" ca ") " op " (" cb "))")))))

  (define (emit-cmp-fp op a-node b-node src)
    (let* ((ra (emit-sub a-node #f))
           (rb (emit-sub b-node (car ra)))
           (ty (if (and (eq? (car ra) 'f32) (eq? (car rb) 'f32)) 'f32 'f64)))
      (if (eq? ty 'f64) (check-f64-allowed! src))
      (let ((ca (zero-gc-c99-coerce (cdr ra) (car ra) ty src proc-name))
            (cb (zero-gc-c99-coerce (cdr rb) (car rb) ty src proc-name)))
        (cons 'bool (string-append "((" ca ") " op " (" cb "))")))))

  (define (emit-cmp-int op a-node b-node default-ty src)
    (let* ((safe-def (widen-int-hint default-ty))
           (ra (emit-sub a-node safe-def))
           (rb (emit-sub b-node (if (eq? (car ra) 'u64) 'u64 safe-def)))
           (ty (let ((t1 (car ra)) (t2 (car rb)))
                 (if (and (zero-gc-c99-int-type? t1) (eq? t1 t2))
                     t1
                     (promote-int-ty t1 t2 #f))))
           (ca (zero-gc-c99-coerce (cdr ra) (car ra) ty src proc-name))
           (cb (zero-gc-c99-coerce (cdr rb) (car rb) ty src proc-name)))
      (cons 'bool (string-append "((" ca ") " op " (" cb "))"))))

  (define (emit-unary-fp c-fn-f64 c-fn-f32 a-node src)
    (let* ((ra (emit-sub a-node (if (eq? expected-ty 'f32) 'f32 'f64)))
           (ty (if (eq? (car ra) 'f32) 'f32 'f64)))
      (if (eq? ty 'f64) (check-f64-allowed! src))
      (let ((ca (zero-gc-c99-coerce (cdr ra) (car ra) ty src proc-name)))
        (cons ty (string-append (if (eq? ty 'f32) c-fn-f32 c-fn-f64) "(" ca ")")))))

  (cond
    ;; Constants
    ((cst? node)
     (let ((v (cst-val node)))
       (cond ((boolean? v)
              (cons 'bool (if v "1" "0")))
             ((eq? v void-object)
              (cons 'void "0"))
             ((and (integer? v) (exact? v))
              (let ((ty (cond
                          ((and expected-ty
                                (zero-gc-c99-int-type? expected-ty)
                                (int-fits-ty? v expected-ty))
                           expected-ty)
                          ((int-fits-ty? v 'fixnum) 'fixnum)
                          (else 'u64))))
                (cons ty (zero-gc-c99-number->c v ty))))
             ((flonum? v)
              (let ((ty (if (or bare-f32-only? (eq? expected-ty 'f32)) 'f32 'f64)))
                (if (eq? ty 'f64) (check-f64-allowed! (node-source node)))
                (cons ty (zero-gc-c99-number->c v ty))))
             ((zero-gc-c99-homovec-info v)
              (if (f64vector? v) (check-f64-allowed! (node-source node)))
              (zero-gc-c99-intern-rodata-vec! v (node-source node) proc-name))
             (else
              (compiler-user-error
                (node-source node)
                "zero-gc-sig unsupported literal constant in"
                proc-name)))))

    ;; Local variable or immutable `.rodata` `zero-gc-const` reference
    ((ref? node)
     (let* ((var (ref-var node))
            (hit (assq var vmap)))
       (if hit
           (cons (cadr hit) (cddr hit))
           (let ((cd (and (global? var) (zero-gc-c99-const-lookup (var-name var)))))
             (if cd
                 (let ((cty (vector-ref cd 2))
                       (cname (vector-ref cd 3))
                       (clen (vector-ref cd 4)))
                   (if (memq cty '(f64 f64vec))
                       (check-f64-allowed! (node-source node)))
                   (cons (if clen (list 'const cty) cty) cname))
                 (compiler-user-error
                   (node-source node)
                   "zero-gc-sig cannot reference non-local variable:"
                   (symbol->string (var-name var))))))))

    ;; Local variable assignment (`set!`) for mutable scalars & struct values
    ((set? node)
     (let* ((var (set-var node))
            (hit (assq var vmap)))
       (if (not hit)
           (if (and (global? var) (zero-gc-c99-const-lookup (var-name var)))
               (compiler-user-error
                 (node-source node)
                 "zero-gc-sig set! cannot mutate immutable zero-gc-const:"
                 (symbol->string (var-name var)))
               (compiler-user-error
                 (node-source node)
                 "zero-gc-sig set! can only mutate local variable:"
                 (symbol->string (var-name var)))))
       (let ((ty (cadr hit))
             (cname (cddr hit)))
         (if (or (zero-gc-c99-vec-type? ty)
                 (eq? ty 'sroa-rec)
                 (eq? ty 'sroa-values))
             (compiler-user-error
               (node-source node)
               "zero-gc-sig set! requires scalar or struct value variable:"
               (symbol->string (var-name var))))
         (let ((rval (emit-sub (set-val node) ty)))
           (add-stmt!
             (string-append cname " = "
                            (zero-gc-c99-coerce (cdr rval) (car rval) ty (node-source node) proc-name)
                            ";\n"))
           (cons 'void "0")))))

    ;; Conjunction `and` / Disjunction `or`
    ((conj? node)
     (let* ((r-pre (emit-sub (conj-pre node) 'bool))
            (a-stmts (list '()))
            (r-alt (zero-gc-c99-emit-expr (conj-alt node) vmap loop-ctx decl-env proc-name 'bool a-stmts bare-f32-only? bctx))
            (tmp (zero-gc-c99-fresh-tmp "_and")))
       (add-stmt! (string-append "int " tmp " = 0;\n"))
       (add-stmt!
         (string-append "if (" (strip-outer-parens (cdr r-pre)) ") {\n"
                        (apply string-append (reverse (car a-stmts)))
                        tmp " = (" (cdr r-alt) ") ? 1 : 0;\n}\n"))
       (cons 'bool tmp)))

    ((disj? node)
     (let* ((r-pre (emit-sub (disj-pre node) 'bool))
            (a-stmts (list '()))
            (r-alt (zero-gc-c99-emit-expr (disj-alt node) vmap loop-ctx decl-env proc-name 'bool a-stmts bare-f32-only? bctx))
            (tmp (zero-gc-c99-fresh-tmp "_or")))
       (add-stmt! (string-append "int " tmp " = 1;\n"))
       (add-stmt!
         (string-append "if (!(" (cdr r-pre) ")) {\n"
                        (apply string-append (reverse (car a-stmts)))
                        tmp " = (" (cdr r-alt) ") ? 1 : 0;\n}\n"))
       (cons 'bool tmp)))

    ;; Conditional `if` (with C99 `switch` jump-table lowering for integer `case` & loop-range proofs)
    ((tst? node)
     (let ((sw (zero-gc-c99-match-switch-chain node vmap)))
       (if sw
           (zero-gc-c99-emit-switch
             sw vmap loop-ctx decl-env proc-name expected-ty bare-f32-only? bctx (node-source node) add-stmt!)
           (let* ((r-pre (emit-sub (tst-pre node) 'bool))
                  (extra-proofs
                   (zero-gc-c99-extract-bound-proofs
                     (tst-pre node) vmap (vector-ref bctx 1) (vector-ref bctx 2)))
                  (con-bctx
                   (if (null? extra-proofs)
                       bctx
                       (vector (vector-ref bctx 0)
                               (vector-ref bctx 1)
                               (vector-ref bctx 2)
                               (append extra-proofs (vector-ref bctx 3)))))
                  (branch-hint (widen-int-hint expected-ty))
                  (c-stmts (list '()))
                  (a-stmts (list '()))
                  (r-con (zero-gc-c99-emit-expr (tst-con node) vmap loop-ctx decl-env proc-name branch-hint c-stmts bare-f32-only? con-bctx))
                  (con-cont? (eq? (car r-con) 'loop-continue))
                  (r-alt (zero-gc-c99-emit-expr (tst-alt node) vmap loop-ctx decl-env proc-name
                                                (or branch-hint (and (not con-cont?) (widen-int-hint (car r-con))))
                                                a-stmts bare-f32-only? bctx))
                  (alt-cont? (eq? (car r-alt) 'loop-continue))
                  (res-ty (cond ((and con-cont? alt-cont?) 'loop-continue)
                                (con-cont? (or branch-hint (car r-alt)))
                                (alt-cont? (or branch-hint (car r-con)))
                                ((and (zero-gc-c99-int-type? (car r-con))
                                      (zero-gc-c99-int-type? (car r-alt)))
                                 (if (and (eq? (car r-con) (car r-alt)) (not branch-hint))
                                     (car r-con)
                                     (promote-int-ty (car r-con) (car r-alt) branch-hint)))
                                (else (or branch-hint (car r-con))))))
             (cond ((or (eq? res-ty 'void) (eq? res-ty 'loop-continue))
                    (add-stmt!
                      (string-append
                        "if (" (strip-outer-parens (cdr r-pre)) ") {\n"
                        (apply string-append (reverse (car c-stmts)))
                        "} else {\n"
                        (apply string-append (reverse (car a-stmts)))
                        "}\n"))
                    (cons res-ty "0"))
                   ((and (eq? (car r-con) 'sroa-values)
                         (eq? (car r-alt) 'sroa-values)
                         (= (length (cdr r-con)) (length (cdr r-alt))))
                    (let* ((cs (cdr r-con))
                           (as (cdr r-alt))
                           (tmps (map (lambda (c) (cons (car c) (zero-gc-c99-fresh-tmp "_mvif"))) cs)))
                      (for-each
                        (lambda (t)
                          (add-stmt! (string-append (zero-gc-c99-c-type (car t)) " " (cdr t) " = 0;\n")))
                        tmps)
                      (add-stmt!
                        (string-append
                          "if (" (strip-outer-parens (cdr r-pre)) ") {\n"
                          (apply string-append (reverse (car c-stmts)))
                          (apply string-append
                            (map (lambda (t c)
                                   (string-append (cdr t) " = "
                                                  (zero-gc-c99-coerce (cdr c) (car c) (car t) (node-source node) proc-name)
                                                  ";\n"))
                                 tmps cs))
                          "} else {\n"
                          (apply string-append (reverse (car a-stmts)))
                          (apply string-append
                            (map (lambda (t a)
                                   (string-append (cdr t) " = "
                                                  (zero-gc-c99-coerce (cdr a) (car a) (car t) (node-source node) proc-name)
                                                  ";\n"))
                                 tmps as))
                          "}\n"))
                      (cons 'sroa-values tmps)))
                   (else
                    (let ((tmp (zero-gc-c99-fresh-tmp "_t")))
                      (add-stmt! (string-append (zero-gc-c99-c-type res-ty) " " tmp
                                                (if (zero-gc-c99-struct-val? res-ty) " = {0};\n" " = 0;\n")))
                      (add-stmt!
                        (string-append
                          "if (" (strip-outer-parens (cdr r-pre)) ") {\n"
                          (apply string-append (reverse (car c-stmts)))
                          (if con-cont? ""
                              (string-append tmp " = "
                                             (zero-gc-c99-coerce (cdr r-con) (car r-con) res-ty (node-source node) proc-name)
                                             ";\n"))
                          "} else {\n"
                          (apply string-append (reverse (car a-stmts)))
                          (if alt-cont? ""
                              (string-append tmp " = "
                                             (zero-gc-c99-coerce (cdr r-alt) (car r-alt) res-ty (node-source node) proc-name)
                                             ";\n"))
                          "}\n"))
                      (cons res-ty tmp))))))))

    ;; Application: let, begin, named-let loop, primitives, or direct zero-gc-sig calls
    ((app? node)
     (let ((oper (app-oper node))
           (args (app-args node))
           (src  (node-source node)))
       (cond
         ;; Case 1: Named-`let` (`pt-recursive-let`) tail-loop pattern:
         ;;   ((lambda (loop) (loop init...)) (lambda (p...) body))
         ((and (prc? oper)
               (= (length (prc-parms oper)) 1)
               (= (length args) 1)
               (prc? (car args))
               (app? (prc-body oper))
               (ref? (app-oper (prc-body oper)))
               (eq? (ref-var (app-oper (prc-body oper))) (car (prc-parms oper))))
          (let* ((loop-var  (car (prc-parms oper)))
                 (loop-prc  (car args))
                 (loop-ps   (prc-parms loop-prc))
                 (init-args (app-args (prc-body oper)))
                 (init-res  (map (lambda (a) (emit-sub a #f)) init-args))
                 (lv-names  (map (lambda (p) (zero-gc-c99-fresh-tmp "_lv")) loop-ps))
                 (lv-tys    (map car init-res))
                 (lv-map    (append (map (lambda (p t nm) (cons p (cons t nm))) loop-ps lv-tys lv-names)
                                    vmap))
                 (res-ty    (or expected-ty 'fixnum))
                 (res-var   (if (eq? res-ty 'void) #f (zero-gc-c99-fresh-tmp "_lres")))
                 (body-stmts (list '()))
                 (new-loop-ctx (vector loop-var lv-names lv-tys res-var res-ty)))
            ;; Declare and initialize loop state variables (preserving paired `_len` for slice vars)
            (for-each
              (lambda (t nm r)
                (add-stmt! (string-append (zero-gc-c99-c-type t) " " nm " = " (cdr r) "; (void)" nm ";\n"))
                (if (zero-gc-c99-vec-type? t)
                    (add-stmt! (string-append "size_t " nm "_len = " (cdr r) "_len; (void)" nm "_len;\n"))))
              lv-tys lv-names init-res)
            (if res-var
                (add-stmt! (string-append (zero-gc-c99-c-type res-ty) " " res-var
                                          (if (zero-gc-c99-struct-val? res-ty) " = {0};\n" " = 0;\n"))))
            ;; Emit loop body inside `for (;;)` (with ZGC_LOOP_IVDEP when disjoint
            ;; slice annotations and proven loop induction bounds are active)
            (let* ((loop-bctx (zero-gc-c99-extend-loop-bctx
                                loop-var loop-ps init-args lv-names lv-map vmap (prc-body loop-prc) bctx))
                   (ivdep-prefix
                    (if (and (pair? (zero-gc-disjoint-defs decl-env))
                             (pair? (vector-ref loop-bctx 1)))
                        "ZGC_LOOP_IVDEP\n"
                        ""))
                   (r-body (zero-gc-c99-emit-expr (prc-body loop-prc) lv-map new-loop-ctx
                                                  decl-env proc-name res-ty body-stmts bare-f32-only? loop-bctx)))
              (add-stmt!
                (string-append
                  ivdep-prefix
                  (if (string=? ivdep-prefix "") "for (;;) {\n" "for (; 1; ) {\n")
                  (apply string-append (reverse (car body-stmts)))
                  (if (eq? (car r-body) 'loop-continue)
                      ""
                      (string-append
                        (if res-var
                            (string-append res-var " = "
                                           (zero-gc-c99-coerce (cdr r-body) (car r-body) res-ty src proc-name)
                                           ";\n")
                            "")
                        "break;\n"))
                  "}\n"))
              (cons res-ty (or res-var "0")))))

         ;; Case 2: Tail call to enclosing named-`let` loop -> assign temps & `continue;`
         ((and loop-ctx
               (ref? oper)
               (eq? (ref-var oper) (vector-ref loop-ctx 0)))
          (let* ((lv-names (vector-ref loop-ctx 1))
                 (lv-tys   (vector-ref loop-ctx 2))
                 (tmps     (map (lambda (t a)
                                  (let* ((r (emit-sub a t))
                                         (tn (zero-gc-c99-fresh-tmp "_nx")))
                                    (add-stmt!
                                      (string-append (zero-gc-c99-c-type t) " " tn " = "
                                                     (zero-gc-c99-coerce (cdr r) (car r) t src proc-name)
                                                     ";\n"))
                                    (if (zero-gc-c99-vec-type? t)
                                        (add-stmt! (string-append "size_t " tn "_len = " (cdr r) "_len;\n")))
                                    tn))
                                lv-tys args)))
            (for-each
              (lambda (t nm tn)
                (add-stmt! (string-append nm " = " tn ";\n"))
                (if (zero-gc-c99-vec-type? t)
                    (add-stmt! (string-append nm "_len = " tn "_len;\n"))))
              lv-tys lv-names tmps)
            (add-stmt! "continue;\n")
            (cons 'loop-continue "0")))

         ;; Case 3: Immediate `let` / `let*` / `begin` (`((lambda (x ...) body) e ...)`)
         ((prc? oper)
          (let* ((ps (prc-parms oper))
                 (len-acc (list (vector-ref bctx 1)))
                 (mono-acc (list (vector-ref bctx 2)))
                 (new-vmap
                  (let loop ((p-l ps) (a-l args) (vm vmap))
                    (if (null? p-l)
                        vm
                        (let* ((p (car p-l))
                               (an (car a-l))
                               (vlen-t (zero-gc-c99-vec-len-target an vm))
                               (r (emit-sub an #f)))
                          (if (and vlen-t (not (zero-gc-c99-var-mutated? p (prc-body oper))))
                              (set-car! len-acc (cons (cons p vlen-t) (car len-acc))))
                          (if (and (zero-gc-c99-monotonic-step-set? (car mono-acc) an)
                                   (not (zero-gc-c99-var-mutated? p (prc-body oper))))
                              (set-car! mono-acc (cons p (car mono-acc))))
                          (cond ((eq? (car r) 'void)
                                 (loop (cdr p-l) (cdr a-l) vm))
                                ((or (zero-gc-c99-vec-type? (car r))
                                     (eq? (car r) 'sroa-rec)
                                     (and (pair? (car r)) (eq? (caar r) 'sroa-box)))
                                 (loop (cdr p-l) (cdr a-l) (cons (cons p r) vm)))
                                (else
                                 (let ((cname (zero-gc-c99-fresh-tmp "_v")))
                                   (add-stmt!
                                     (string-append (zero-gc-c99-c-type (car r)) " " cname " = " (cdr r) "; (void)" cname ";\n"))
                                   (loop (cdr p-l) (cdr a-l) (cons (cons p (cons (car r) cname)) vm)))))))))
                 (let-bctx (vector (vector-ref bctx 0)
                                   (car len-acc)
                                   (car mono-acc)
                                   (vector-ref bctx 3))))
            (zero-gc-c99-emit-expr (prc-body oper) new-vmap loop-ctx decl-env proc-name expected-ty stmts-box bare-f32-only? let-bctx)))

         ;; Case 4: Primitive or direct `zero-gc-sig` procedure call
         (else
          (let ((pname (zero-gc-c99-oper-name oper)))
            (if (not pname)
                (compiler-user-error src "zero-gc-sig cannot perform indirect call in" proc-name))
            (cond
              ;; Floating-point arithmetic (f64 / f32)
              ((string=? pname "##fl+") (emit-binop-fp "+" (car args) (cadr args) src))
              ((string=? pname "##fl-")
               (if (= (length args) 1)
                   (let ((r (emit-sub (car args) (if (eq? expected-ty 'f32) 'f32 'f64))))
                     (cons (car r) (string-append "(-(" (cdr r) "))")))
                   (emit-binop-fp "-" (car args) (cadr args) src)))
              ((string=? pname "##fl*") (emit-binop-fp "*" (car args) (cadr args) src))
              ((string=? pname "##fl/") (emit-binop-fp "/" (car args) (cadr args) src))
              ((string=? pname "##flabs")   (emit-unary-fp "zgc_fabs" "zgc_fabsf" (car args) src))
              ((string=? pname "##flsqrt")  (emit-unary-fp "zgc_sqrt" "zgc_sqrtf" (car args) src))
              ((string=? pname "##flsin")   (emit-unary-fp "zgc_sin" "zgc_sinf" (car args) src))
              ((string=? pname "##flcos")   (emit-unary-fp "zgc_cos" "zgc_cosf" (car args) src))
              ((string=? pname "##fltan")   (emit-unary-fp "zgc_tan" "zgc_tanf" (car args) src))
              ((string=? pname "##flasin")  (emit-unary-fp "zgc_asin" "zgc_asinf" (car args) src))
              ((string=? pname "##flacos")  (emit-unary-fp "zgc_acos" "zgc_acosf" (car args) src))
              ((string=? pname "##flatan")
               (if (= (length args) 2)
                   (let* ((ra (emit-sub (car args) #f)) (rb (emit-sub (cadr args) (car ra)))
                          (ty (if (and (eq? (car ra) 'f32) (eq? (car rb) 'f32)) 'f32 'f64))
                          (fn (if (eq? ty 'f32) "zgc_atan2f" "zgc_atan2")))
                     (if (eq? ty 'f64) (check-f64-allowed! src))
                     (cons ty (string-append fn "(" (cdr ra) ", " (cdr rb) ")")))
                   (emit-unary-fp "zgc_atan" "zgc_atanf" (car args) src)))
              ((string=? pname "##flhypot")
               (let* ((ra (emit-sub (car args) #f)) (rb (emit-sub (cadr args) (car ra)))
                      (ty (if (and (eq? (car ra) 'f32) (eq? (car rb) 'f32)) 'f32 'f64))
                      (fn (if (eq? ty 'f32) "zgc_hypotf" "zgc_hypot")))
                 (if (eq? ty 'f64) (check-f64-allowed! src))
                 (cons ty (string-append fn "(" (cdr ra) ", " (cdr rb) ")"))))
              ((string=? pname "##flatan2")
               (let* ((ra (emit-sub (car args) #f)) (rb (emit-sub (cadr args) (car ra)))
                      (ty (if (and (eq? (car ra) 'f32) (eq? (car rb) 'f32)) 'f32 'f64))
                      (fn (if (eq? ty 'f32) "zgc_atan2f" "zgc_atan2")))
                 (if (eq? ty 'f64) (check-f64-allowed! src))
                 (cons ty (string-append fn "(" (cdr ra) ", " (cdr rb) ")"))))
              ((or (string=? pname "##flfma") (string=? pname "##fl+*"))
               (let* ((ra (emit-sub (car args) #f))
                      (rb (emit-sub (cadr args) (car ra)))
                      (rc (emit-sub (caddr args) (car ra)))
                      (ty (if (and (eq? (car ra) 'f32) (eq? (car rb) 'f32) (eq? (car rc) 'f32)) 'f32 'f64))
                      (fn (if (eq? ty 'f32) "zgc_fmaf" "zgc_fma")))
                 (if (eq? ty 'f64) (check-f64-allowed! src))
                 (cons ty (string-append fn "(" (cdr ra) ", " (cdr rb) ", " (cdr rc) ")"))))
              ((string=? pname "##flcopysign")
               (let* ((ra (emit-sub (car args) #f)) (rb (emit-sub (cadr args) (car ra)))
                      (ty (if (and (eq? (car ra) 'f32) (eq? (car rb) 'f32)) 'f32 'f64))
                      (fn (if (eq? ty 'f32) "zgc_copysignf" "zgc_copysign")))
                 (if (eq? ty 'f64) (check-f64-allowed! src))
                 (cons ty (string-append fn "(" (cdr ra) ", " (cdr rb) ")"))))
              ((string=? pname "##flexp")   (emit-unary-fp "zgc_exp" "zgc_expf" (car args) src))
              ((string=? pname "##fllog")   (emit-unary-fp "zgc_log" "zgc_logf" (car args) src))
              ((string=? pname "##flfloor") (emit-unary-fp "zgc_floor" "zgc_floorf" (car args) src))
              ((string=? pname "##flceiling") (emit-unary-fp "zgc_ceil" "zgc_ceilf" (car args) src))
              ((string=? pname "##fltruncate") (emit-unary-fp "zgc_trunc" "zgc_truncf" (car args) src))
              ((string=? pname "##flround") (emit-unary-fp "zgc_round" "zgc_roundf" (car args) src))
              ((string=? pname "##flmin")
               (let* ((ra (emit-sub (car args) #f)) (rb (emit-sub (cadr args) (car ra)))
                      (ty (if (and (eq? (car ra) 'f32) (eq? (car rb) 'f32)) 'f32 'f64))
                      (ct (zero-gc-c99-c-type ty))
                      (ta (zero-gc-c99-fresh-tmp "_fma"))
                      (tb (zero-gc-c99-fresh-tmp "_fmb")))
                 (if (eq? ty 'f64) (check-f64-allowed! src))
                 (add-stmt!
                   (string-append ct " " ta " = " (zero-gc-c99-coerce (cdr ra) (car ra) ty src proc-name) ";\n"
                                  ct " " tb " = " (zero-gc-c99-coerce (cdr rb) (car rb) ty src proc-name) ";\n"))
                 (cons ty (string-append "((" ta " < " tb ") ? " ta " : " tb ")"))))
              ((string=? pname "##flmax")
               (let* ((ra (emit-sub (car args) #f)) (rb (emit-sub (cadr args) (car ra)))
                      (ty (if (and (eq? (car ra) 'f32) (eq? (car rb) 'f32)) 'f32 'f64))
                      (ct (zero-gc-c99-c-type ty))
                      (ta (zero-gc-c99-fresh-tmp "_fma"))
                      (tb (zero-gc-c99-fresh-tmp "_fmb")))
                 (if (eq? ty 'f64) (check-f64-allowed! src))
                 (add-stmt!
                   (string-append ct " " ta " = " (zero-gc-c99-coerce (cdr ra) (car ra) ty src proc-name) ";\n"
                                  ct " " tb " = " (zero-gc-c99-coerce (cdr rb) (car rb) ty src proc-name) ";\n"))
                 (cons ty (string-append "((" ta " > " tb ") ? " ta " : " tb ")"))))
              ((string=? pname "##fl<")  (emit-cmp-fp "<"  (car args) (cadr args) src))
              ((string=? pname "##fl<=") (emit-cmp-fp "<=" (car args) (cadr args) src))
              ((string=? pname "##fl>")  (emit-cmp-fp ">"  (car args) (cadr args) src))
              ((string=? pname "##fl>=") (emit-cmp-fp ">=" (car args) (cadr args) src))
              ((string=? pname "##fl=")  (emit-cmp-fp "==" (car args) (cadr args) src))
              ((string=? pname "##flzero?")
               (let ((r (emit-sub (car args) #f))) (cons 'bool (string-append "((" (cdr r) ") == 0.0)"))))
              ((string=? pname "##fixnum->flonum")
               (let* ((r (emit-sub (car args) 'fixnum))
                      (ty (if (eq? expected-ty 'f32) 'f32 'f64)))
                 (if (eq? ty 'f64) (check-f64-allowed! src))
                 (cons ty (string-append "((" (zero-gc-c99-c-type ty) ")(" (cdr r) "))"))))
              ((string=? pname "##flonum->fixnum")
               (let* ((r (emit-sub (car args) #f))
                      (ct (if (eq? (car r) 'f32) "float" "double"))
                      (tf (zero-gc-c99-fresh-tmp "_ff")))
                 (add-stmt! (string-append ct " " tf " = (" ct ")(" (cdr r) ");\n"))
                 (cons 'fixnum
                       (string-append "((" tf " == " tf " && " tf " >= -9223372036854775808.0 && "
                                      tf " < 9223372036854775808.0) ? (intptr_t)" tf " : (intptr_t)0)"))))
              ;; UB-free integer arithmetic (fixnum / s64 / u64 / s32 / u32 / s16 / u16 / s8 / u8)
              ((or (string=? pname "##fx+") (string=? pname "##fxwrap+"))
               (emit-binop-int "+" (car args) (cadr args) (if (and expected-ty (zero-gc-c99-int-type? expected-ty)) expected-ty #f) src))
              ((or (string=? pname "##fx-") (string=? pname "##fxwrap-"))
               (emit-binop-int "-" (car args) (cadr args) (if (and expected-ty (zero-gc-c99-int-type? expected-ty)) expected-ty #f) src))
              ((or (string=? pname "##fx*") (string=? pname "##fxwrap*"))
               (emit-binop-int "*" (car args) (cadr args) (if (and expected-ty (zero-gc-c99-int-type? expected-ty)) expected-ty #f) src))
              ((string=? pname "##fxand")
               (emit-binop-int "&" (car args) (cadr args) (if (and expected-ty (zero-gc-c99-int-type? expected-ty)) expected-ty 'fixnum) src))
              ((string=? pname "##fxior")
               (emit-binop-int "|" (car args) (cadr args) (if (and expected-ty (zero-gc-c99-int-type? expected-ty)) expected-ty 'fixnum) src))
              ((string=? pname "##fxxor")
               (emit-binop-int "^" (car args) (cadr args) (if (and expected-ty (zero-gc-c99-int-type? expected-ty)) expected-ty 'fixnum) src))
              ((or (string=? pname "##fxarithmetic-shift-left") (string=? pname "##fxwraparithmetic-shift-left"))
               (let* ((ra (emit-sub (car args) (or expected-ty 'fixnum)))
                      (rb (emit-sub (cadr args) 'fixnum))
                      (ty (if (zero-gc-c99-int-type? (car ra)) (car ra) 'fixnum))
                      (ut (zero-gc-c99-unsigned-c-type ty))
                      (ct (zero-gc-c99-c-type ty))
                      (mask (case ty ((s64 u64 fixnum) "63u") ((s32 u32) "31u") ((s16 u16) "15u") ((s8 u8) "7u") (else "63u"))))
                 (cons ty (string-append "((" ct ")(((" ut ")(" (cdr ra) ")) << ((unsigned)(" (cdr rb) ") & " mask ")))"))))
              ((string=? pname "##fxarithmetic-shift-right")
               (let* ((ra (emit-sub (car args) (or expected-ty 'fixnum)))
                      (rb (emit-sub (cadr args) 'fixnum))
                      (ty (if (zero-gc-c99-int-type? (car ra)) (car ra) 'fixnum))
                      (ct (zero-gc-c99-c-type ty))
                      (mask (case ty ((s64 u64 fixnum) "63u") ((s32 u32) "31u") ((s16 u16) "15u") ((s8 u8) "7u") (else "63u"))))
                 (cons ty (string-append "((" ct ")(((" ct ")(" (cdr ra) ")) >> ((unsigned)(" (cdr rb) ") & " mask ")))"))))
              ((string=? pname "##fxarithmetic-shift")
               (let* ((ra (emit-sub (car args) (or expected-ty 'fixnum)))
                      (rb (emit-sub (cadr args) 'fixnum))
                      (ty (if (zero-gc-c99-int-type? (car ra)) (car ra) 'fixnum))
                      (ut (zero-gc-c99-unsigned-c-type ty))
                      (ct (zero-gc-c99-c-type ty))
                      (mask (case ty ((s64 u64 fixnum) "63u") ((s32 u32) "31u") ((s16 u16) "15u") ((s8 u8) "7u") (else "63u")))
                      (sv (zero-gc-c99-fresh-tmp "_sh")))
                 (add-stmt! (string-append "intptr_t " sv " = (intptr_t)(" (cdr rb) ");\n"))
                 (cons ty (string-append "(" sv " >= 0 ? ((" ct ")(((" ut ")(" (cdr ra) ")) << ((unsigned)" sv " & " mask "))) : ((" ct ")(((" ct ")(" (cdr ra) ")) >> ((unsigned)(0u - (uintptr_t)" sv ") & " mask "))))"))))
              ((string=? pname "##fx<")  (emit-cmp-int "<"  (car args) (cadr args) 'fixnum src))
              ((string=? pname "##fx<=") (emit-cmp-int "<=" (car args) (cadr args) 'fixnum src))
              ((string=? pname "##fx>")  (emit-cmp-int ">"  (car args) (cadr args) 'fixnum src))
              ((string=? pname "##fx>=") (emit-cmp-int ">=" (car args) (cadr args) 'fixnum src))
              ((string=? pname "##fx=")  (emit-cmp-int "==" (car args) (cadr args) 'fixnum src))
              ((or (string=? pname "##eqv?") (string=? pname "##eq?"))
               (emit-cmp-int "==" (car args) (cadr args) 'fixnum src))
              ((string=? pname "##fxzero?")
               (let ((r (emit-sub (car args) 'fixnum))) (cons 'bool (string-append "((" (cdr r) ") == 0)"))))
              ((string=? pname "##not")
               (let ((r (emit-sub (car args) 'bool))) (cons 'bool (string-append "(!(" (cdr r) "))"))))
              ;; SROA aggregates, slices, wire codecs, Direct-IPC, Stack Structs, or direct callee!
              (else
               (let ((sroa-or-slice-res
                      (zero-gc-c99-try-emit-sroa-or-slice
                        pname args node src vmap loop-ctx decl-env proc-name expected-ty
                        stmts-box bare-f32-only? bctx emit-sub add-stmt! check-f64-allowed!)))
                 (if sroa-or-slice-res
                     sroa-or-slice-res
               (let ((ipc-or-struct-res
                      (zero-gc-c99-try-emit-ipc-or-struct
                        pname args src proc-name emit-sub add-stmt! check-f64-allowed!
                        (node-env node) (vector-ref bctx 3))))
                 (if ipc-or-struct-res
                     ipc-or-struct-res
               (let* ((gsym (string->symbol pname))
                      (local-hit (assq gsym *zero-gc-c99-local-sigs*))
                      (ext-sig (and (not local-hit)
                                    (zero-gc-extern? decl-env gsym)
                                    (zero-gc-sig decl-env gsym)))
                      (callee-sig (if local-hit (cdr local-hit) ext-sig)))
                 (if (not callee-sig)
                     (compiler-user-error
                       src
                       "zero-gc-sig procedure cannot invoke unverified or non-zero-gc-sig callee:"
                       pname
                       "in"
                       proc-name))
                 (if ext-sig
                     (begin
                       (zero-gc-c99-record-extern-sig! pname ext-sig)
                       (zero-gc-bare-record-extern-call! proc-name pname ext-sig))
                     (zero-gc-bare-record-call! proc-name pname))
                 (let* ((callee-uses-arena?
                         (or (and ext-sig #t)
                             (zero-gc-c99-callee-uses-arena? gsym)))
                        (ptys (car callee-sig))
                        (rty  (cdr callee-sig)))
                   (if callee-uses-arena?
                       (set! *zero-gc-c99-cur-has-subcall* #t))
                   (if (not (= (length ptys) (length args)))
                       (compiler-user-error src "zero-gc-sig arity mismatch calling:" pname))
                   (if (or (eq? rty 'f64)
                           (and (zero-gc-c99-mv-ret? rty) (memq 'f64 (cdr rty))))
                       (check-f64-allowed! src))
                   (let* ((c-args
                           (let loop ((ts ptys) (as args) (acc '()))
                             (if (null? ts)
                                 (reverse acc)
                                 (let* ((t (car ts))
                                        (r (emit-sub (car as) t)))
                                   (if (zero-gc-c99-vec-type? t)
                                       (if (not (zero-gc-c99-slice-arg-compatible? (car r) t))
                                           (compiler-user-error src "zero-gc-sig slice type mismatch calling:" pname)
                                           (loop (cdr ts) (cdr as)
                                                 (cons (string-append (cdr r) "_len")
                                                       (cons (cdr r) acc))))
                                       (loop (cdr ts) (cdr as)
                                             (cons (zero-gc-c99-coerce (cdr r) (car r) t src proc-name) acc)))))))
                          (args-joined
                           (if (null? c-args)
                               ""
                               (let join ((xs c-args))
                                 (if (null? (cdr xs))
                                     (car xs)
                                     (string-append (car xs) ", " (join (cdr xs)))))))
                          (callee-fn (zero-gc-c99-fn-name pname callee-sig))
                          (direct-call (string-append callee-fn "(" args-joined ")"))
                          (arena-call (string-append callee-fn "_arena(_zgc_arena_p"
                                                     (if (null? c-args) "" (string-append ", " args-joined))
                                                     ")"))
                          (call-expr (if callee-uses-arena?
                                         (string-append "(_zgc_ext_arena ? " arena-call " : " direct-call ")")
                                         direct-call)))
                     (cond
                       ((eq? rty 'void)
                        (if callee-uses-arena?
                            (add-stmt!
                              (string-append "if (_zgc_ext_arena) { " arena-call "; } else { " direct-call "; }\n"))
                            (add-stmt! (string-append direct-call ";\n")))
                        (cons 'void "0"))
                       ((zero-gc-c99-mv-ret? rty)
                        (let ((mvtmp (zero-gc-c99-fresh-tmp "_mv")))
                          (add-stmt! (string-append (zero-gc-c99-c-type rty) " " mvtmp " = " call-expr ";\n"))
                          (cons 'sroa-values
                                (let loop ((ts (zero-gc-c99-mv-types rty)) (i 0) (acc '()))
                                  (if (null? ts)
                                      (reverse acc)
                                      (loop (cdr ts) (+ i 1)
                                            (cons (cons (car ts) (string-append mvtmp ".v" (number->string i)))
                                                  acc)))))))
                       (else
                        (cons rty call-expr)))))))))))))))))

    (else
     (compiler-user-error
       (node-source node)
       "zero-gc-sig unsupported expression form in"
       proc-name))))
