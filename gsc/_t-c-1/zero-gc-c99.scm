;;;----------------------------------------------------------------------------
;;
;; Direct Native C99 Unboxed Compiler for `(declare (zero-gc-sig ...))`
;; (Type, mangling, formatting, and shared arena helpers live in
;; `_t-c-1/zero-gc-c99-types.scm`.)

;; Returns `(type . c-expr-str)` while appending C statements into `stmts-box`.
;; Also tracks lexical region depth and scratch watermark ceiling for
;; SROA stack lowering and `##with-zero-gc-frame` lexical scratch regions.
(define (zero-gc-c99-emit-expr node vmap loop-ctx decl-env proc-name expected-ty stmts-box bare-f32-only?)

  (define (add-stmt! s)
    (set-car! stmts-box (cons s (car stmts-box))))

  (define (emit-sub sub exp-ty)
    (zero-gc-c99-emit-expr sub vmap loop-ctx decl-env proc-name exp-ty stmts-box bare-f32-only?))

  (define (emit-sroa-make vec-ty elem-ty len-node fill-node-opt src)
    (if (not (and (cst? len-node)
                  (integer? (cst-val len-node))
                  (exact? (cst-val len-node))
                  (> (cst-val len-node) 0)))
        (compiler-user-error src "zero-gc SROA/scratch vector requires positive compile-time constant length in" proc-name))
    (if (eq? elem-ty 'f64) (check-f64-allowed! src))
    (let* ((n (cst-val len-node))
           (aname (zero-gc-c99-fresh-tmp "_sroa"))
           (elem-ct (zero-gc-c99-c-type elem-ty))
           (fill-c (if fill-node-opt
                       (let ((rf (emit-sub fill-node-opt elem-ty)))
                         (zero-gc-c99-coerce (cdr rf) (car rf) elem-ty src proc-name))
                       (if (memq elem-ty '(f64 f32)) "0.0" "0"))))
      (if (<= n 64)
          ;; Tier 1 SROA: stack-allocated fixed array (0 heap bytes, 0 scratch arena bytes!)
          (begin
            (add-stmt!
              (string-append elem-ct " " aname "[" (number->string n) "];\n"
                             "const size_t " aname "_len = " (number->string n) "u; (void)" aname "_len;\n"
                             "for (size_t _si = 0u; _si < " (number->string n) "u; ++_si) "
                             aname "[_si] = " fill-c ";\n"))
            (cons vec-ty aname))
          ;; Tier 2 Bounded Scratch Frame: allocate from `zgc_bare_arena_t` (zero stack blowup!)
          (let ((bytes (zero-gc-c99-align8 (* n (zero-gc-c99-vec-elem-bytes vec-ty)))))
            (set! *zero-gc-c99-cur-uses-arena* #t)
            (zero-gc-bare-record-local-scratch! proc-name bytes)
            (add-stmt!
              (string-append elem-ct " *" aname " = (" elem-ct " *)zgc_bare_arena_alloc(_zgc_arena_p, "
                             (number->string bytes) "u);\n"
                             "const size_t " aname "_len = " (number->string n) "u; (void)" aname "_len;\n"
                             "if (" aname ") { for (size_t _si = 0u; _si < " (number->string n) "u; ++_si) "
                             aname "[_si] = " fill-c "; }\n"))
            (cons vec-ty aname)))))

  (define (emit-sroa-lit vec-ty elem-ty arg-nodes src)
    (let ((n (length arg-nodes)))
      (if (= n 0)
          (compiler-user-error src "zero-gc SROA vector literal must be non-empty in" proc-name))
      (if (eq? elem-ty 'f64) (check-f64-allowed! src))
      (let* ((aname (zero-gc-c99-fresh-tmp "_sroa"))
             (elem-ct (zero-gc-c99-c-type elem-ty))
             (vals (map (lambda (a)
                          (let ((r (emit-sub a elem-ty)))
                            (zero-gc-c99-coerce (cdr r) (car r) elem-ty src proc-name)))
                        arg-nodes)))
        (add-stmt!
          (string-append
            elem-ct " " aname "[" (number->string n) "] = { "
            (let join ((xs vals))
              (if (null? (cdr xs))
                  (car xs)
                  (string-append (car xs) ", " (join (cdr xs)))))
            " };\n"
            "const size_t " aname "_len = " (number->string n) "u; (void)" aname "_len;\n"))
        (cons vec-ty aname))))

  (define (check-f64-allowed! src)
    (if bare-f32-only?
        (compiler-user-error
          src
          "zero-gc bare-metal f32-only target forbids f64 operation in"
          proc-name)))

  (define (emit-binop-int op a-node b-node ty src)
    (let* ((ra (emit-sub a-node ty))
           (rb (emit-sub b-node ty))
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
    (let* ((ra (emit-sub a-node default-ty))
           (ty (if (zero-gc-c99-int-type? (car ra)) (car ra) default-ty))
           (rb (emit-sub b-node ty))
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
              (let ((ty (if (and expected-ty (zero-gc-c99-int-type? expected-ty))
                            expected-ty
                            'fixnum)))
                (cons ty (zero-gc-c99-number->c v ty))))
             ((flonum? v)
              (let ((ty (if (or bare-f32-only? (eq? expected-ty 'f32)) 'f32 'f64)))
                (if (eq? ty 'f64) (check-f64-allowed! (node-source node)))
                (cons ty (zero-gc-c99-number->c v ty))))
             (else
              (compiler-user-error
                (node-source node)
                "zero-gc-sig unsupported literal constant in"
                proc-name)))))

    ;; Local variable reference
    ((ref? node)
     (let* ((var (ref-var node))
            (hit (assq var vmap)))
       (if hit
           (cons (cadr hit) (cddr hit))
           (compiler-user-error
             (node-source node)
             "zero-gc-sig cannot reference non-local variable:"
             (symbol->string (var-name var))))))

    ;; Conjunction `and` / Disjunction `or`
    ((conj? node)
     (let* ((r-pre (emit-sub (conj-pre node) 'bool))
            (a-stmts (list '()))
            (r-alt (zero-gc-c99-emit-expr (conj-alt node) vmap loop-ctx decl-env proc-name 'bool a-stmts bare-f32-only?))
            (tmp (zero-gc-c99-fresh-tmp "_and")))
       (add-stmt! (string-append "int " tmp " = 0;\n"))
       (add-stmt!
         (string-append "if (" (cdr r-pre) ") {\n"
                        (apply string-append (reverse (car a-stmts)))
                        tmp " = (" (cdr r-alt) ") ? 1 : 0;\n}\n"))
       (cons 'bool tmp)))

    ((disj? node)
     (let* ((r-pre (emit-sub (disj-pre node) 'bool))
            (a-stmts (list '()))
            (r-alt (zero-gc-c99-emit-expr (disj-alt node) vmap loop-ctx decl-env proc-name 'bool a-stmts bare-f32-only?))
            (tmp (zero-gc-c99-fresh-tmp "_or")))
       (add-stmt! (string-append "int " tmp " = 1;\n"))
       (add-stmt!
         (string-append "if (!(" (cdr r-pre) ")) {\n"
                        (apply string-append (reverse (car a-stmts)))
                        tmp " = (" (cdr r-alt) ") ? 1 : 0;\n}\n"))
       (cons 'bool tmp)))

    ;; Conditional `if`
    ((tst? node)
     (let* ((r-pre (emit-sub (tst-pre node) 'bool))
            (c-stmts (list '()))
            (a-stmts (list '()))
            (r-con (zero-gc-c99-emit-expr (tst-con node) vmap loop-ctx decl-env proc-name expected-ty c-stmts bare-f32-only?))
            (con-cont? (eq? (car r-con) 'loop-continue))
            (r-alt (zero-gc-c99-emit-expr (tst-alt node) vmap loop-ctx decl-env proc-name
                                          (or expected-ty (and (not con-cont?) (car r-con)))
                                          a-stmts bare-f32-only?))
            (alt-cont? (eq? (car r-alt) 'loop-continue))
            (res-ty (cond ((and con-cont? alt-cont?) 'loop-continue)
                          (con-cont? (or expected-ty (car r-alt)))
                          (alt-cont? (or expected-ty (car r-con)))
                          (else (or expected-ty (car r-con))))))
       (cond ((or (eq? res-ty 'void) (eq? res-ty 'loop-continue))
              (add-stmt!
                (string-append
                  "if (" (cdr r-pre) ") {\n"
                  (apply string-append (reverse (car c-stmts)))
                  "} else {\n"
                  (apply string-append (reverse (car a-stmts)))
                  "}\n"))
              (cons res-ty "0"))
             (else
              (let ((tmp (zero-gc-c99-fresh-tmp "_t")))
                (add-stmt! (string-append (zero-gc-c99-c-type res-ty) " " tmp " = 0;\n"))
                (add-stmt!
                  (string-append
                    "if (" (cdr r-pre) ") {\n"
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
                (cons res-ty tmp))))))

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
            ;; Declare and initialize loop state variables
            (for-each
              (lambda (t nm r)
                (add-stmt! (string-append (zero-gc-c99-c-type t) " " nm " = " (cdr r) ";\n")))
              lv-tys lv-names init-res)
            (if res-var
                (add-stmt! (string-append (zero-gc-c99-c-type res-ty) " " res-var " = 0;\n")))
            ;; Emit loop body inside `for (;;)`
            (let ((r-body (zero-gc-c99-emit-expr (prc-body loop-prc) lv-map new-loop-ctx
                                                 decl-env proc-name res-ty body-stmts bare-f32-only?)))
              (add-stmt!
                (string-append
                  "for (;;) {\n"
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
                                    tn))
                                lv-tys args)))
            (for-each
              (lambda (nm tn)
                (add-stmt! (string-append nm " = " tn ";\n")))
              lv-names tmps)
            (add-stmt! "continue;\n")
            (cons 'loop-continue "0")))

         ;; Case 3: Immediate `let` / `let*` / `begin` (`((lambda (x ...) body) e ...)`)
         ((prc? oper)
          (let* ((ps (prc-parms oper))
                 (new-vmap
                  (let loop ((p-l ps) (a-l args) (vm vmap))
                    (if (null? p-l)
                        vm
                        (let* ((p (car p-l))
                               (r (emit-sub (car a-l) #f)))
                          (cond ((eq? (car r) 'void)
                                 (loop (cdr p-l) (cdr a-l) vm))
                                ((zero-gc-c99-vec-type? (car r))
                                 (loop (cdr p-l) (cdr a-l) (cons (cons p (cons (car r) (cdr r))) vm)))
                                (else
                                 (let ((cname (zero-gc-c99-fresh-tmp "_v")))
                                   (add-stmt!
                                     (string-append (zero-gc-c99-c-type (car r)) " " cname " = " (cdr r) ";\n"))
                                   (loop (cdr p-l) (cdr a-l) (cons (cons p (cons (car r) cname)) vm))))))))))
            (zero-gc-c99-emit-expr (prc-body oper) new-vmap loop-ctx decl-env proc-name expected-ty stmts-box bare-f32-only?)))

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
              ((string=? pname "##flabs")   (emit-unary-fp "fabs" "fabsf" (car args) src))
              ((string=? pname "##flsqrt")  (emit-unary-fp "sqrt" "sqrtf" (car args) src))
              ((string=? pname "##flsin")   (emit-unary-fp "sin" "sinf" (car args) src))
              ((string=? pname "##flcos")   (emit-unary-fp "cos" "cosf" (car args) src))
              ((string=? pname "##fltan")   (emit-unary-fp "tan" "tanf" (car args) src))
              ((string=? pname "##flatan")  (emit-unary-fp "atan" "atanf" (car args) src))
              ((string=? pname "##flatan2")
               (let* ((ra (emit-sub (car args) #f)) (rb (emit-sub (cadr args) (car ra)))
                      (ty (if (and (eq? (car ra) 'f32) (eq? (car rb) 'f32)) 'f32 'f64))
                      (fn (if (eq? ty 'f32) "atan2f" "atan2")))
                 (if (eq? ty 'f64) (check-f64-allowed! src))
                 (cons ty (string-append fn "(" (cdr ra) ", " (cdr rb) ")"))))
              ((or (string=? pname "##flfma") (string=? pname "##fl+*"))
               (let* ((ra (emit-sub (car args) #f))
                      (rb (emit-sub (cadr args) (car ra)))
                      (rc (emit-sub (caddr args) (car ra)))
                      (ty (if (and (eq? (car ra) 'f32) (eq? (car rb) 'f32) (eq? (car rc) 'f32)) 'f32 'f64))
                      (fn (if (eq? ty 'f32) "fmaf" "fma")))
                 (if (eq? ty 'f64) (check-f64-allowed! src))
                 (cons ty (string-append fn "(" (cdr ra) ", " (cdr rb) ", " (cdr rc) ")"))))
              ((string=? pname "##flcopysign")
               (let* ((ra (emit-sub (car args) #f)) (rb (emit-sub (cadr args) (car ra)))
                      (ty (if (and (eq? (car ra) 'f32) (eq? (car rb) 'f32)) 'f32 'f64))
                      (fn (if (eq? ty 'f32) "copysignf" "copysign")))
                 (if (eq? ty 'f64) (check-f64-allowed! src))
                 (cons ty (string-append fn "(" (cdr ra) ", " (cdr rb) ")"))))
              ((string=? pname "##flexp")   (emit-unary-fp "exp" "expf" (car args) src))
              ((string=? pname "##fllog")   (emit-unary-fp "log" "logf" (car args) src))
              ((string=? pname "##flfloor") (emit-unary-fp "floor" "floorf" (car args) src))
              ((string=? pname "##flceiling") (emit-unary-fp "ceil" "ceilf" (car args) src))
              ((string=? pname "##fltruncate") (emit-unary-fp "trunc" "truncf" (car args) src))
              ((string=? pname "##flround") (emit-unary-fp "round" "roundf" (car args) src))
              ((string=? pname "##flmin")
               (let* ((ra (emit-sub (car args) #f)) (rb (emit-sub (cadr args) (car ra)))
                      (ty (if (and (eq? (car ra) 'f32) (eq? (car rb) 'f32)) 'f32 'f64)))
                 (if (eq? ty 'f64) (check-f64-allowed! src))
                 (cons ty (string-append "((" (cdr ra) ") < (" (cdr rb) ") ? (" (cdr ra) ") : (" (cdr rb) "))"))))
              ((string=? pname "##flmax")
               (let* ((ra (emit-sub (car args) #f)) (rb (emit-sub (cadr args) (car ra)))
                      (ty (if (and (eq? (car ra) 'f32) (eq? (car rb) 'f32)) 'f32 'f64)))
                 (if (eq? ty 'f64) (check-f64-allowed! src))
                 (cons ty (string-append "((" (cdr ra) ") > (" (cdr rb) ") ? (" (cdr ra) ") : (" (cdr rb) "))"))))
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
               (let ((r (emit-sub (car args) #f)))
                 (cons 'fixnum (string-append "((intptr_t)(" (cdr r) "))"))))
              ;; UB-free integer arithmetic (fixnum / s64 / u64 / s32 / u32)
              ((or (string=? pname "##fx+") (string=? pname "##fxwrap+"))
               (let* ((ra (emit-sub (car args) (or expected-ty 'fixnum)))
                      (ty (if (zero-gc-c99-int-type? (car ra)) (car ra) 'fixnum)))
                 (emit-binop-int "+" (car args) (cadr args) ty src)))
              ((or (string=? pname "##fx-") (string=? pname "##fxwrap-"))
               (let* ((ra (emit-sub (car args) (or expected-ty 'fixnum)))
                      (ty (if (zero-gc-c99-int-type? (car ra)) (car ra) 'fixnum)))
                 (emit-binop-int "-" (car args) (cadr args) ty src)))
              ((or (string=? pname "##fx*") (string=? pname "##fxwrap*"))
               (let* ((ra (emit-sub (car args) (or expected-ty 'fixnum)))
                      (ty (if (zero-gc-c99-int-type? (car ra)) (car ra) 'fixnum)))
                 (emit-binop-int "*" (car args) (cadr args) ty src)))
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
                      (ct (zero-gc-c99-c-type ty)))
                 (cons ty (string-append "((" ct ")(((" ut ")(" (cdr ra) ")) << ((unsigned)(" (cdr rb) ") & 63u)))"))))
              ((string=? pname "##fxarithmetic-shift-right")
               (let* ((ra (emit-sub (car args) (or expected-ty 'fixnum)))
                      (rb (emit-sub (cadr args) 'fixnum))
                      (ty (if (zero-gc-c99-int-type? (car ra)) (car ra) 'fixnum))
                      (ct (zero-gc-c99-c-type ty)))
                 (cons ty (string-append "((" ct ")(((" ct ")(" (cdr ra) ")) >> ((unsigned)(" (cdr rb) ") & 63u)))"))))
              ((string=? pname "##fxarithmetic-shift")
               (let* ((ra (emit-sub (car args) (or expected-ty 'fixnum)))
                      (rb (emit-sub (cadr args) 'fixnum))
                      (ty (if (zero-gc-c99-int-type? (car ra)) (car ra) 'fixnum))
                      (ut (zero-gc-c99-unsigned-c-type ty))
                      (ct (zero-gc-c99-c-type ty))
                      (sv (zero-gc-c99-fresh-tmp "_sh")))
                 (add-stmt! (string-append "intptr_t " sv " = (intptr_t)(" (cdr rb) ");\n"))
                 (cons ty (string-append "(" sv " >= 0 ? ((" ct ")(((" ut ")(" (cdr ra) ")) << ((unsigned)" sv " & 63u))) : ((" ct ")(((" ct ")(" (cdr ra) ")) >> ((unsigned)(-" sv ") & 63u))))"))))
              ((string=? pname "##fx<")  (emit-cmp-int "<"  (car args) (cadr args) 'fixnum src))
              ((string=? pname "##fx<=") (emit-cmp-int "<=" (car args) (cadr args) 'fixnum src))
              ((string=? pname "##fx>")  (emit-cmp-int ">"  (car args) (cadr args) 'fixnum src))
              ((string=? pname "##fx>=") (emit-cmp-int ">=" (car args) (cadr args) 'fixnum src))
              ((string=? pname "##fx=")  (emit-cmp-int "==" (car args) (cadr args) 'fixnum src))
              ((string=? pname "##fxzero?")
               (let ((r (emit-sub (car args) 'fixnum))) (cons 'bool (string-append "((" (cdr r) ") == 0)"))))
              ((string=? pname "##not")
               (let ((r (emit-sub (car args) 'bool))) (cons 'bool (string-append "(!(" (cdr r) "))"))))
              ;; SROA stack aggregates and lexical scratch frame (`##with-zero-gc-frame`)
              ((or (string=? pname "##make-f64vector")
                   (string=? pname "##make-f64vector-small"))
               (emit-sroa-make 'f64vec 'f64 (car args) (and (pair? (cdr args)) (cadr args)) src))
              ((or (string=? pname "##make-f32vector")
                   (string=? pname "##make-f32vector-small"))
               (emit-sroa-make 'f32vec 'f32 (car args) (and (pair? (cdr args)) (cadr args)) src))
              ((or (string=? pname "##make-s64vector")
                   (string=? pname "##make-s64vector-small"))
               (emit-sroa-make 's64vec 's64 (car args) (and (pair? (cdr args)) (cadr args)) src))
              ((or (string=? pname "##make-u64vector")
                   (string=? pname "##make-u64vector-small"))
               (emit-sroa-make 'u64vec 'u64 (car args) (and (pair? (cdr args)) (cadr args)) src))
              ((or (string=? pname "##make-u8vector")
                   (string=? pname "##make-u8vector-small"))
               (emit-sroa-make 'u8vec 'u32 (car args) (and (pair? (cdr args)) (cadr args)) src))
              ((string=? pname "##f64vector")
               (emit-sroa-lit 'f64vec 'f64 args src))
              ((string=? pname "##f32vector")
               (emit-sroa-lit 'f32vec 'f32 args src))
              ((string=? pname "##with-zero-gc-frame")
               (if (not (and (= (length args) 1) (prc? (car args)) (null? (prc-parms (car args)))))
                   (compiler-user-error src "with-zero-gc-frame expects a 0-arg thunk in" proc-name))
               (let* ((fstmts (list '()))
                      (arena-before *zero-gc-c99-cur-uses-arena*)
                      (r (zero-gc-c99-emit-expr (prc-body (car args)) vmap loop-ctx
                                                decl-env proc-name expected-ty fstmts bare-f32-only?))
                      (used-arena? (or arena-before *zero-gc-c99-cur-uses-arena*))
                      (shp (if used-arena? (zero-gc-c99-fresh-tmp "_zgc_hp") ""))
                      (hp-save (if used-arena? (string-append "size_t " shp " = _zgc_arena_p->hp;\n") ""))
                      (hp-rest (if used-arena? (string-append "_zgc_arena_p->hp = " shp ";\n") "")))
                 ;; Fail-closed lexical escape check: local stack/scratch slice CANNOT escape frame!
                 (if (zero-gc-c99-vec-type? (car r))
                     (compiler-user-error src "zero-gc escape violation: local stack/scratch slice cannot escape with-zero-gc-frame in" proc-name))
                 (if (or (eq? (car r) 'void) (eq? (car r) 'loop-continue))
                     (begin
                       (add-stmt! (string-append "{\n" hp-save (apply string-append (reverse (car fstmts))) hp-rest "}\n"))
                       r)
                     (let ((ftmp (zero-gc-c99-fresh-tmp "_fr")))
                       (add-stmt! (string-append (zero-gc-c99-c-type (car r)) " " ftmp ";\n"))
                       (add-stmt!
                         (string-append "{\n"
                                        hp-save
                                        (apply string-append (reverse (car fstmts)))
                                        ftmp " = " (cdr r) ";\n"
                                        hp-rest
                                        "}\n"))
                       (cons (car r) ftmp)))))
              ;; Typed slice accessors & mutators (0 heap allocation, full 64-bit s64/u64!)
              ((or (string=? pname "##f64vector-ref")
                   (string=? pname "##f32vector-ref")
                   (string=? pname "##s64vector-ref")
                   (string=? pname "##s64vector-ref-fixnum")
                   (string=? pname "##u64vector-ref")
                   (string=? pname "##u64vector-ref-fixnum")
                   (string=? pname "##u8vector-ref"))
               (let* ((rv (emit-sub (car args) #f))
                      (ri (emit-sub (cadr args) 'fixnum))
                      (ety (zero-gc-c99-vec-elem-type (car rv))))
                 (if (not ety)
                     (compiler-user-error src "zero-gc-sig vector-ref requires typed slice parameter in" proc-name))
                 (if (eq? ety 'f64) (check-f64-allowed! src))
                 (cons ety (string-append "(" (cdr rv) "[" (cdr ri) "])"))))
              ((or (string=? pname "##f64vector-set!")
                   (string=? pname "##f32vector-set!")
                   (string=? pname "##s64vector-set!")
                   (string=? pname "##u64vector-set!")
                   (string=? pname "##u8vector-set!"))
               (let* ((rv (emit-sub (car args) #f))
                      (ri (emit-sub (cadr args) 'fixnum))
                      (ety (zero-gc-c99-vec-elem-type (car rv)))
                      (rval (emit-sub (caddr args) ety)))
                 (if (not ety)
                     (compiler-user-error src "zero-gc-sig vector-set! requires typed slice parameter in" proc-name))
                 (if (eq? ety 'f64) (check-f64-allowed! src))
                 (add-stmt!
                   (string-append (cdr rv) "[" (cdr ri) "] = "
                                  (zero-gc-c99-coerce (cdr rval) (car rval) ety src proc-name)
                                  ";\n"))
                 (cons 'void "0")))
              ((or (string=? pname "##f64vector-length")
                   (string=? pname "##f32vector-length")
                   (string=? pname "##s64vector-length")
                   (string=? pname "##u64vector-length")
                   (string=? pname "##u8vector-length"))
               (let ((rv (emit-sub (car args) #f)))
                 (cons 'fixnum (string-append "((intptr_t)" (cdr rv) "_len)"))))
              ;; Direct call to another local or `zero-gc-extern` `zero-gc-sig` procedure!
              (else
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
                     (zero-gc-c99-record-extern-sig! pname ext-sig)
                     (zero-gc-bare-record-call! proc-name pname))
                 (let ((ptys (car callee-sig))
                       (rty  (cdr callee-sig)))
                   (if (not (= (length ptys) (length args)))
                       (compiler-user-error src "zero-gc-sig arity mismatch calling:" pname))
                   (if (eq? rty 'f64) (check-f64-allowed! src))
                   (let* ((c-args
                           (let loop ((ts ptys) (as args) (acc '()))
                             (if (null? ts)
                                 (reverse acc)
                                 (let* ((t (car ts))
                                        (r (emit-sub (car as) t)))
                                   (if (zero-gc-c99-vec-type? t)
                                       (if (not (eq? (car r) t))
                                           (compiler-user-error src "zero-gc-sig slice type mismatch calling:" pname)
                                           (loop (cdr ts) (cdr as)
                                                 (cons (string-append (cdr r) "_len")
                                                       (cons (cdr r) acc))))
                                       (loop (cdr ts) (cdr as)
                                             (cons (zero-gc-c99-coerce (cdr r) (car r) t src proc-name) acc)))))))
                          (call-str
                           (string-append
                             (zero-gc-c99-fn-name pname callee-sig)
                             "("
                             (if (null? c-args)
                                 ""
                                 (let join ((xs c-args))
                                   (if (null? (cdr xs))
                                       (car xs)
                                       (string-append (car xs) ", " (join (cdr xs))))))
                             ")")))
                     (if (eq? rty 'void)
                         (begin (add-stmt! (string-append call-str ";\n"))
                                (cons 'void "0"))
                         (cons rty call-str))))))))))))

    (else
     (compiler-user-error
       (node-source node)
       "zero-gc-sig unsupported expression form in"
       proc-name))))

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
             (or (eq? rty 'f64) (memq 'f64 ptys) (memq 'f64vec ptys)))
        (compiler-user-error src "zero-gc bare-metal f32-only target forbids f64 signature:" name-str))
    (let* ((pnames (let loop ((ps parms) (i 0) (acc '()))
                     (if (null? ps)
                         (reverse acc)
                         (loop (cdr ps) (+ i 1)
                               (cons (string-append "a" (number->string i)) acc)))))
           (vmap (map (lambda (p t nm) (cons p (cons t nm))) parms ptys pnames))
           (stmts (list '()))
           (reset-arena (set! *zero-gc-c99-cur-uses-arena* #f))
           (body-res (zero-gc-c99-emit-expr (prc-body prc-node) vmap #f (node-env prc-node)
                                            name-str rty stmts bare-f32-only?))
           (uses-arena? *zero-gc-c99-cur-uses-arena*)
           (local-scratch-b (if uses-arena? (max 8 (zero-gc-bare-local-scratch-of name-str)) 0))
           (arena-prologue
            (if uses-arena?
                (string-append
                  "#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L && !defined(ZGC_BARE_FREESTANDING)\n"
                  "static _Thread_local uint8_t _zgc_sbuf[" (number->string local-scratch-b) "u];\n"
                  "#else\n"
                  "static uint8_t _zgc_sbuf[" (number->string local-scratch-b) "u];\n"
                  "#endif\n"
                  "zgc_bare_arena_t _zgc_local_arena;\n"
                  "zgc_bare_arena_init(&_zgc_local_arena, _zgc_sbuf, sizeof(_zgc_sbuf));\n"
                  "zgc_bare_arena_t *_zgc_arena_p = &_zgc_local_arena;\n")
                ""))
           (esc-chk (if (and (zero-gc-c99-vec-type? (car body-res))
                             (not (eq? rty 'void)))
                        (compiler-user-error src "zero-gc escape violation: local stack/scratch slice cannot be returned from:" name-str)))
           (fn-name (zero-gc-c99-fn-name name-str sig))
           (ret-c (if (eq? rty 'void)
                      ""
                      (string-append "return "
                                     (zero-gc-c99-coerce (cdr body-res) (car body-res) rty src name-str)
                                     ";\n")))
           (param-silence
            (apply string-append
              (map (lambda (t nm)
                     (if (zero-gc-c99-vec-type? t)
                         (string-append "(void)" nm "_len;\n")
                         ""))
                   ptys pnames)))
           (c-code
            (string-append
              (zero-gc-c99-c-type rty) " " fn-name "("
              (zero-gc-c99-format-params ptys pnames)
              ") {\n"
              param-silence
              arena-prologue
              (apply string-append (reverse (car stmts)))
              ret-c
              "}\n")))
      (set! *zero-gc-c99-defs*
            (cons (vector name-str sig c-code export?) *zero-gc-c99-defs*)))))

;; Register all top-level `(declare (zero-gc-sig ...))` definitions in `program`.
(define (zero-gc-c99-compile-program! program)
  (zero-gc-c99-reset!)
  ;; Pass 0: Detect `(declare (zero-gc-bare))` / `(declare (zero-gc-bare-f32))`.
  (for-each
    (lambda (ptree)
      (if (zero-gc-bare? (node-env ptree))
          (set! *zero-gc-c99-bare-mode* #t))
      (if (zero-gc-bare-f32? (node-env ptree))
          (set! *zero-gc-c99-bare-f32-mode* #t)))
    program)
  ;; Pass 1: Collect all local `zero-gc-sig` definitions so forward calls resolve cleanly.
  (for-each
    (lambda (ptree)
      (if (def? ptree)
          (let* ((var (def-var ptree))
                 (vsym (var-name var))
                 (rhs (def-val ptree))
                 (sig (or (zero-gc-sig (node-env ptree) vsym)
                          (and (prc? rhs) (zero-gc-sig (node-env rhs) vsym)))))
            (if sig
                (begin
                  (if (not (and (prc? rhs) (zero-gc? (node-env rhs))))
                      (compiler-user-error
                        (node-source ptree)
                        "zero-gc-sig requires procedure to be declared (zero-gc):"
                        (symbol->string vsym)))
                  (set! *zero-gc-c99-local-sigs*
                        (cons (cons vsym sig) *zero-gc-c99-local-sigs*)))
                (if *zero-gc-c99-bare-mode*
                    (compiler-user-error
                      (node-source ptree)
                      "zero-gc-bare requires every top-level definition to declare (zero-gc-sig ...):"
                      (symbol->string vsym)))))))
    program)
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

;; Emit C99 declarations, function bodies, and signature-mangled witnesses into module C output.
(define (targ-dump-zero-gc-c99-decls)
  (if (or (pair? *zero-gc-c99-defs*)
          (pair? *zero-gc-c99-extern-sigs*))
      (begin
        (targ-line)
        (targ-display "#include <stdint.h>") (targ-line)
        (targ-display "#include <stddef.h>") (targ-line)
        (targ-display "#include <math.h>") (targ-line)
        (targ-display "#ifdef __cplusplus") (targ-line)
        (targ-display "extern \"C\" {") (targ-line)
        (targ-display "#endif") (targ-line)
        ;; 1. Extern prototypes & signature-mangled extern witnesses
        (for-each
          (lambda (ext)
            (let* ((nm (car ext))
                   (sig (cdr ext))
                   (fn (zero-gc-c99-fn-name nm sig))
                   (wt (zero-gc-c99-witness-name nm sig)))
              (targ-display "extern ")
              (targ-display (zero-gc-c99-c-type (cdr sig)))
              (targ-display " ")
              (targ-display fn)
              (targ-display "(")
              (targ-display (zero-gc-c99-format-proto-params (car sig)))
              (targ-display ");")
              (targ-line)
              (targ-display "extern const int ")
              (targ-display wt)
              (targ-display ";")
              (targ-line)))
          (reverse *zero-gc-c99-extern-sigs*))
        ;; 2. Forward prototypes for local functions (enables mutual/forward calls)
        (for-each
          (lambda (d)
            (let* ((nm (vector-ref d 0))
                   (sig (vector-ref d 1))
                   (fn (zero-gc-c99-fn-name nm sig))
                   (exp? (vector-ref d 3)))
              (if (not exp?) (targ-display "static "))
              (targ-display (zero-gc-c99-c-type (cdr sig)))
              (targ-display " ")
              (targ-display fn)
              (targ-display "(")
              (targ-display (zero-gc-c99-format-proto-params (car sig)))
              (targ-display ");")
              (targ-line)))
          (reverse *zero-gc-c99-defs*))
        ;; 3. Function bodies & signature-mangled link witnesses
        (for-each
          (lambda (d)
            (let* ((nm (vector-ref d 0))
                   (sig (vector-ref d 1))
                   (code (vector-ref d 2))
                   (exp? (vector-ref d 3))
                   (wt (zero-gc-c99-witness-name nm sig)))
              (if (not exp?) (targ-display "static "))
              (targ-display code)
              (if exp?
                  (begin
                    (targ-display "const int ")
                    (targ-display wt)
                    (targ-display " = 1;")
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
