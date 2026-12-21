;;;----------------------------------------------------------------------------
;;
;; Type, ABI Mangling, Formatting, and Shared Arena Helpers for `zero-gc-c99`
;;
;; Extracted from `_t-c-1/zero-gc-c99.scm` to keep every compiler slice compact
;; and modular (< 1,000 LOC).

(define *zero-gc-c99-defs* '())          ;; list of `#(name sig c-code export?)`
(define *zero-gc-c99-extern-sigs* '())   ;; list of `(name . sig)` required across modules
(define *zero-gc-c99-local-sigs* '())    ;; alist `(sym . sig)` of local `zero-gc-sig` defs
(define *zero-gc-c99-arena-map* '())     ;; alist `(sym . bool)` of transitive local arena usage
(define *zero-gc-c99-structs* '())       ;; alist `(sym . ((field . type) ...))` of `zero-gc-struct` defs
(define *zero-gc-c99-consts* '())        ;; list of `#(sym name-str ty cname len-opt c-decl export?)`
(define *zero-gc-c99-const-decls* '())   ;; alist `(sym . ty)` declared via `zero-gc-const`
(define *zero-gc-c99-disjoint-map* '())  ;; alist `(fn-sym . (param-sym ...))`
(define *zero-gc-c99-max-stack* #f)      ;; optional max stack bytes from `zero-gc-max-stack`
(define *zero-gc-c99-bare-imports* '())  ;; list of header path strings from `zero-gc-bare-import`
(define *zero-gc-c99-tmp-counter* 0)
(define *zero-gc-c99-cur-uses-arena* #f) ;; true iff current proc uses Tier 2 arena scratch
(define *zero-gc-c99-cur-has-subcall* #f) ;; true iff current proc calls another zero-gc-sig proc
(define *zero-gc-c99-cur-rty* 'void) ;; return type of current proc (for fail-closed arena trap return)

(define (zero-gc-c99-reset!)
  (set! *zero-gc-c99-defs* '())
  (set! *zero-gc-c99-extern-sigs* '())
  (set! *zero-gc-c99-local-sigs* '())
  (set! *zero-gc-c99-arena-map* '())
  (set! *zero-gc-c99-structs* '())
  (set! *zero-gc-c99-consts* '())
  (set! *zero-gc-c99-const-decls* '())
  (set! *zero-gc-c99-disjoint-map* '())
  (set! *zero-gc-c99-max-stack* #f)
  (set! *zero-gc-c99-bare-imports* '())
  (set! *zero-gc-c99-tmp-counter* 0)
  (set! *zero-gc-c99-cur-uses-arena* #f)
  (set! *zero-gc-c99-cur-has-subcall* #f)
  (set! *zero-gc-c99-cur-rty* 'void)
  (zero-gc-bare-reset!))

(define (zero-gc-c99-fresh-tmp prefix)
  (set! *zero-gc-c99-tmp-counter* (+ *zero-gc-c99-tmp-counter* 1))
  (string-append prefix (number->string *zero-gc-c99-tmp-counter*)))

(define (zero-gc-c99-mv-ret? ty)
  (and (pair? ty) (eq? (car ty) 'values)))

(define (zero-gc-c99-mv-types ty)
  (cdr ty))

(define (zero-gc-c99-struct-val? ty)
  (and (pair? ty) (eq? (car ty) 'struct)))

(define (zero-gc-c99-struct-ref? ty)
  (and (pair? ty) (eq? (car ty) 'struct-ref)))

(define (zero-gc-c99-struct-slice? ty)
  (and (pair? ty) (eq? (car ty) 'struct-slice)))

(define (zero-gc-c99-const-vec? ty)
  (and (pair? ty) (eq? (car ty) 'const) (pair? (cdr ty))))

(define (zero-gc-c99-base-vec-type ty)
  (if (zero-gc-c99-const-vec? ty) (cadr ty) ty))

(define (zero-gc-c99-slice-readonly? ty)
  (zero-gc-c99-const-vec? ty))

(define (zero-gc-c99-const-lookup sym)
  (let loop ((l *zero-gc-c99-consts*))
    (cond ((null? l) #f)
          ((eq? (vector-ref (car l) 0) sym) (car l))
          (else (loop (cdr l))))))

(define (zero-gc-c99-const-lookup-by-obj obj)
  (let loop ((l *zero-gc-c99-consts*))
    (cond ((null? l) #f)
          ((and (>= (vector-length (car l)) 8)
                (eq? (vector-ref (car l) 7) obj))
           (car l))
          (else (loop (cdr l))))))

(define (zero-gc-c99-homovec-info v)
  (cond ((f64vector? v) (cons 'f64vec (f64vector->list v)))
        ((f32vector? v) (cons 'f32vec (f32vector->list v)))
        ((s64vector? v) (cons 's64vec (s64vector->list v)))
        ((u64vector? v) (cons 'u64vec (u64vector->list v)))
        ((s32vector? v) (cons 's32vec (s32vector->list v)))
        ((u32vector? v) (cons 'u32vec (u32vector->list v)))
        ((s16vector? v) (cons 's16vec (s16vector->list v)))
        ((u16vector? v) (cons 'u16vec (u16vector->list v)))
        ((u8vector? v)  (cons 'u8vec  (u8vector->list v)))
        (else #f)))

(define (zero-gc-c99-intern-rodata-vec! v src proc-name)
  (let ((hit (zero-gc-c99-const-lookup-by-obj v)))
    (if hit
        (begin
          (zero-gc-c99-sroa-len-register! (vector-ref hit 3) (vector-ref hit 4))
          (cons (list 'const (vector-ref hit 2)) (vector-ref hit 3)))
        (let ((info (zero-gc-c99-homovec-info v)))
          (if (not (and info (pair? (cdr info))))
              (compiler-user-error src "zero-gc-sig unsupported literal constant in" proc-name))
          (let* ((vty (car info))
                 (elems (cdr info))
                 (n (length elems))
                 (ety (zero-gc-c99-vec-elem-type vty))
                 (ect (zero-gc-c99-c-type ety))
                 (cname (zero-gc-c99-fresh-tmp "___ZGC_LIT_"))
                 (vals (map (lambda (x) (zero-gc-c99-number->c x ety)) elems))
                 (joined (let join ((xs vals))
                           (if (null? (cdr xs))
                               (car xs)
                               (string-append (car xs) ", " (join (cdr xs))))))
                 (c-decl
                  (string-append
                    "static ZGC_BARE_MAYBE_UNUSED const " ect " " cname "[" (number->string n) "] = { " joined " };\n"
                    "static ZGC_BARE_MAYBE_UNUSED const size_t " cname "_len = " (number->string n) "u;\n")))
            (set! *zero-gc-c99-consts*
                  (cons (vector #f cname vty cname n c-decl #f v) *zero-gc-c99-consts*))
            (zero-gc-c99-sroa-len-register! cname n)
            (cons (list 'const vty) cname))))))

(define (zero-gc-c99-register-const-decl! sym ty)
  (if (not (assq sym *zero-gc-c99-const-decls*))
      (set! *zero-gc-c99-const-decls* (cons (cons sym ty) *zero-gc-c99-const-decls*))))

(define (zero-gc-c99-register-disjoint! fn-sym params)
  (let ((hit (assq fn-sym *zero-gc-c99-disjoint-map*)))
    (if hit
        (set-cdr! hit (append params (cdr hit)))
        (set! *zero-gc-c99-disjoint-map*
              (cons (cons fn-sym params) *zero-gc-c99-disjoint-map*)))))

(define (zero-gc-c99-disjoint-params-of fn-sym)
  (let ((hit (assq fn-sym *zero-gc-c99-disjoint-map*)))
    (if hit (cdr hit) '())))

(define (zero-gc-c99-array-field? ty)
  (and (pair? ty) (eq? (car ty) 'array)))

(define (zero-gc-c99-array-elem-type ty)
  (cadr ty))

(define (zero-gc-c99-array-len ty)
  (caddr ty))

(define (zero-gc-c99-struct-name ty)
  (cadr ty))

(define (zero-gc-c99-struct-c-name sym)
  (string-append "zgc_s_" (scheme-id->c-id (symbol->string sym))))

(define (zero-gc-c99-struct-lookup sym)
  (let ((hit (assq sym *zero-gc-c99-structs*)))
    (and hit (cdr hit))))

(define (zero-gc-c99-register-struct! sym fields)
  (if (not (assq sym *zero-gc-c99-structs*))
      (set! *zero-gc-c99-structs* (cons (cons sym fields) *zero-gc-c99-structs*))))

(define (zero-gc-c99-register-bare-import! hdr)
  (let loop ((l *zero-gc-c99-bare-imports*))
    (cond ((null? l)
           (set! *zero-gc-c99-bare-imports* (cons hdr *zero-gc-c99-bare-imports*)))
          ((string=? (car l) hdr) #f)
          (else (loop (cdr l))))))

(define (zero-gc-c99-struct-field-decl f)
  (let ((fname (scheme-id->c-id (symbol->string (car f))))
        (fty (cdr f)))
    (if (zero-gc-c99-array-field? fty)
        (string-append "  " (zero-gc-c99-c-type (zero-gc-c99-array-elem-type fty))
                       " " fname "[" (number->string (zero-gc-c99-array-len fty)) "];\n")
        (string-append "  " (zero-gc-c99-c-type fty) " " fname ";\n"))))

(define (zero-gc-c99-struct-def-str sym fields)
  (let* ((sname (zero-gc-c99-struct-c-name sym))
         (guard (string-append "ZGC_STRUCT_" sname))
         (body (apply string-append (map zero-gc-c99-struct-field-decl fields))))
    (string-append "#ifndef " guard "\n#define " guard " 1\nstruct " sname " {\n"
                   body "};\n#endif\n")))

;; Topologically order `zero-gc-struct` definitions so nested structs are declared
;; before enclosing structs, rejecting recursive cycles and undefined struct fields.
(define (zero-gc-c99-ordered-structs)
  (let ((state (make-table 'test: eq?))
        (ordered '()))
    (define (visit sym)
      (let ((st (table-ref state sym #f)))
        (cond
          ((eq? st 'done) #t)
          ((eq? st 'visiting)
           (compiler-user-error #f "Recursive zero-gc-struct dependency cycle involving:" (symbol->string sym)))
          (else
           (let ((fields (zero-gc-c99-struct-lookup sym)))
             (if (not fields)
                 (compiler-user-error #f "Undefined nested zero-gc-struct:" (symbol->string sym)))
             (table-set! state sym 'visiting)
             (for-each
               (lambda (f)
                 (let ((fty (cdr f)))
                   (cond ((zero-gc-c99-struct-val? fty)
                          (visit (zero-gc-c99-struct-name fty)))
                         ((and (zero-gc-c99-array-field? fty)
                               (zero-gc-c99-struct-val? (zero-gc-c99-array-elem-type fty)))
                          (visit (zero-gc-c99-struct-name (zero-gc-c99-array-elem-type fty)))))))
               fields)
             (table-set! state sym 'done)
             (set! ordered (cons (cons sym fields) ordered)))))))
    (for-each (lambda (sd) (visit (car sd))) (reverse *zero-gc-c99-structs*))
    (reverse ordered)))

(define (zero-gc-c99-mv-struct-name ty)
  (string-append "zgc_mv_"
                 (apply string-append (map zero-gc-sig-type-code (cdr ty)))))

(define (zero-gc-c99-zero-return-stmt rty)
  (cond ((eq? rty 'void) "return;")
        ((or (zero-gc-c99-mv-ret? rty) (zero-gc-c99-struct-val? rty))
         (string-append "{ " (zero-gc-c99-c-type rty) " _z = {0}; return _z; }"))
        (else "return 0;")))

(define (zero-gc-c99-mv-struct-def-str ty)
  (let* ((sname (zero-gc-c99-mv-struct-name ty))
         (guard (string-append "ZGC_MV_STRUCT_" sname))
         (fields
          (let loop ((ts (cdr ty)) (i 0) (acc '()))
            (if (null? ts)
                (apply string-append (reverse acc))
                (loop (cdr ts) (+ i 1)
                      (cons (string-append "  " (zero-gc-c99-c-type (car ts))
                                           " v" (number->string i) ";\n")
                            acc))))))
    (string-append "#ifndef " guard "\n#define " guard " 1\nstruct " sname " {\n"
                   fields "};\n#endif\n")))

(define (zero-gc-c99-collect-mv-ret-types)
  (let ((seen '()))
    (define (add-rty! rty)
      (if (and (zero-gc-c99-mv-ret? rty)
               (not (let loop ((l seen))
                      (and (pair? l)
                           (or (equal? (car l) rty) (loop (cdr l)))))))
          (set! seen (cons rty seen))))
    (for-each (lambda (ext) (add-rty! (cdr (cdr ext)))) (reverse *zero-gc-c99-extern-sigs*))
    (for-each (lambda (d) (add-rty! (cdr (vector-ref d 1)))) (reverse *zero-gc-c99-defs*))
    (reverse seen)))

(define (zero-gc-c99-callee-uses-arena? sym)
  (let ((hit (assq sym *zero-gc-c99-arena-map*)))
    (if hit (cdr hit) #t)))

(define (zero-gc-sig-type-code ty)
  (cond
    ((zero-gc-c99-mv-ret? ty)
     (string-append "V" (apply string-append (map zero-gc-sig-type-code (cdr ty))) "E"))
    ((zero-gc-c99-struct-val? ty)
     (let ((cid (scheme-id->c-id (symbol->string (zero-gc-c99-struct-name ty)))))
       (string-append "T" (number->string (string-length cid)) "_" cid "E")))
    ((zero-gc-c99-struct-ref? ty)
     (let ((cid (scheme-id->c-id (symbol->string (zero-gc-c99-struct-name ty)))))
       (string-append "P" (number->string (string-length cid)) "_" cid "E")))
    ((zero-gc-c99-const-vec? ty)
     (string-append "R" (zero-gc-sig-type-code (cadr ty))))
    ((zero-gc-c99-struct-slice? ty)
     (let ((cid (scheme-id->c-id (symbol->string (zero-gc-c99-struct-name ty)))))
       (string-append "S" (number->string (string-length cid)) "_" cid "E")))
    (else
     (case ty
       ((f64)    "d")
       ((f32)    "f")
       ((s64)    "q")
       ((u64)    "Q")
       ((s32)    "i")
       ((u32)    "I")
       ((s16)    "h")
       ((u16)    "H")
       ((s8)     "c")
       ((u8)     "C")
       ((fixnum) "w")
       ((bool)   "b")
       ((void)   "v")
       ((f64vec) "D")
       ((f32vec) "F")
       ((s64vec) "S")
       ((u64vec) "U")
       ((s32vec) "m")
       ((u32vec) "M")
       ((s16vec) "k")
       ((u16vec) "K")
       ((u8vec)  "B")
       (else (compiler-internal-error "zero-gc-sig-type-code, unknown type" ty))))))

(define (zero-gc-sig-mangle sig)
  (let ((params (car sig))
        (ret    (cdr sig)))
    (string-append
      (if (null? params)
          "v"
          (apply string-append (map zero-gc-sig-type-code params)))
      "_"
      (zero-gc-sig-type-code ret))))

(define (zero-gc-c99-fn-name name-str sig)
  (string-append "___ZGC_FN_"
                 (scheme-id->c-id name-str)
                 "__"
                 (zero-gc-sig-mangle sig)))

(define (zero-gc-c99-witness-name name-str sig)
  (string-append "___ZGC_VERIFIED_"
                 (scheme-id->c-id name-str)
                 "__"
                 (zero-gc-sig-mangle sig)))

(define (zero-gc-c99-vec-type? ty)
  (or (and (memq (zero-gc-c99-base-vec-type ty)
                 '(f64vec f32vec s64vec u64vec s32vec u32vec s16vec u16vec u8vec)) #t)
      (zero-gc-c99-struct-slice? ty)))

(define (zero-gc-c99-vec-elem-type ty)
  (case (zero-gc-c99-base-vec-type ty)
    ((f64vec) 'f64)
    ((f32vec) 'f32)
    ((s64vec) 's64)
    ((u64vec) 'u64)
    ((s32vec) 's32)
    ((u32vec) 'u32)
    ((s16vec) 's16)
    ((u16vec) 'u16)
    ((u8vec)  'u8)
    (else #f)))

(define (zero-gc-c99-c-type ty)
  (cond
    ((zero-gc-c99-mv-ret? ty)
     (string-append "struct " (zero-gc-c99-mv-struct-name ty)))
    ((zero-gc-c99-struct-val? ty)
     (string-append "struct " (zero-gc-c99-struct-c-name (zero-gc-c99-struct-name ty))))
    ((zero-gc-c99-struct-ref? ty)
     (string-append "struct " (zero-gc-c99-struct-c-name (zero-gc-c99-struct-name ty)) " *"))
    ((zero-gc-c99-struct-slice? ty)
     (string-append "struct " (zero-gc-c99-struct-c-name (zero-gc-c99-struct-name ty)) " *"))
    ((zero-gc-c99-const-vec? ty)
     (string-append "const " (zero-gc-c99-c-type (cadr ty))))
    (else
     (case ty
       ((f64)    "double")
       ((f32)    "float")
       ((s64)    "int64_t")
       ((u64)    "uint64_t")
       ((s32)    "int32_t")
       ((u32)    "uint32_t")
       ((s16)    "int16_t")
       ((u16)    "uint16_t")
       ((s8)     "int8_t")
       ((u8)     "uint8_t")
       ((fixnum) "intptr_t")
       ((bool)   "int")
       ((void)   "void")
       ((f64vec) "double *")
       ((f32vec) "float *")
       ((s64vec) "int64_t *")
       ((u64vec) "uint64_t *")
       ((s32vec) "int32_t *")
       ((u32vec) "uint32_t *")
       ((s16vec) "int16_t *")
       ((u16vec) "uint16_t *")
       ((u8vec)  "uint8_t *")
       (else (compiler-internal-error "zero-gc-c99-c-type, unknown type" ty))))))

(define (zero-gc-c99-int-type? ty)
  (and (memq ty '(s64 u64 s32 u32 s16 u16 s8 u8 fixnum)) #t))

(define (zero-gc-c99-unsigned-c-type ty)
  (case ty
    ((s64 u64) "uint64_t")
    ((s32 u32) "uint32_t")
    ((s16 u16) "uint16_t")
    ((s8  u8)  "uint8_t")
    ((fixnum)  "uintptr_t")
    (else "uint64_t")))

(define (zero-gc-c99-sig-equal? s1 s2)
  (and (equal? (car s1) (car s2))
       (equal? (cdr s1) (cdr s2))))

(define (zero-gc-c99-record-extern-sig! name-str sig)
  (let ((key (cons name-str sig)))
    (let loop ((l *zero-gc-c99-extern-sigs*))
      (cond ((null? l)
             (set! *zero-gc-c99-extern-sigs* (cons key *zero-gc-c99-extern-sigs*)))
            ((and (string=? (caar l) name-str)
                  (zero-gc-c99-sig-equal? (cdar l) sig))
             #f)
            (else (loop (cdr l)))))))

;; A slice parameter may safely carry C99 `restrict` ONLY when no other slice
;; parameter in the same signature can legally alias it:
;;   - `u8vec` (`uint8_t *`) may alias any other slice type -> restrict only if unique slice.
;;   - Typed slices (`f64vec`/`f32vec`/`s64vec`/`u64vec`) may alias same-typed slices or
;;     `u8vec` -> restrict only when count(same type) == 1 and count(`u8vec`) == 0.
;; Because this depends solely on `param-tys`, definitions and cross-module extern
;; prototypes remain 100% ABI-identical while preventing C99 UB on in-place aliasing calls.
(define (zero-gc-c99-slice-restrict-safe? ty param-tys)
  (let ((bty (zero-gc-c99-base-vec-type ty)))
    (let loop ((ts param-tys) (same-cnt 0) (u8-cnt 0) (vec-cnt 0))
      (if (null? ts)
          (if (eq? bty 'u8vec)
              (= vec-cnt 1)
              (and (= same-cnt 1) (= u8-cnt 0)))
          (let* ((t (car ts))
                 (bt (zero-gc-c99-base-vec-type t)))
            (loop (cdr ts)
                  (if (equal? bt bty) (+ same-cnt 1) same-cnt)
                  (if (eq? bt 'u8vec) (+ u8-cnt 1) u8-cnt)
                  (if (zero-gc-c99-vec-type? t) (+ vec-cnt 1) vec-cnt)))))))

(define (zero-gc-c99-format-params-ex param-tys param-names disjoint-flags)
  (if (null? param-tys)
      "void"
      (let loop ((ts param-tys) (ns param-names) (ds disjoint-flags) (acc '()))
        (if (null? ts)
            (let join ((items (reverse acc)))
              (if (null? (cdr items))
                  (car items)
                  (string-append (car items) ", " (join (cdr items)))))
            (let ((ty (car ts))
                  (nm (car ns))
                  (disj? (and (pair? ds) (car ds))))
              (if (zero-gc-c99-vec-type? ty)
                  (let ((qual (if (or disj? (zero-gc-c99-slice-restrict-safe? ty param-tys))
                                  " ZGC_RESTRICT "
                                  " ")))
                    (loop (cdr ts) (cdr ns) (if (pair? ds) (cdr ds) '())
                          (cons (string-append "size_t " nm "_len")
                                (cons (string-append (zero-gc-c99-c-type ty) qual nm) acc))))
                  (loop (cdr ts) (cdr ns) (if (pair? ds) (cdr ds) '())
                        (cons (string-append (zero-gc-c99-c-type ty) " " nm) acc))))))))

(define (zero-gc-c99-format-params param-tys param-names)
  (zero-gc-c99-format-params-ex param-tys param-names '()))

(define (zero-gc-c99-format-proto-params-ex param-tys disjoint-flags)
  (let loop ((ts param-tys) (i 0) (names '()))
    (if (null? ts)
        (zero-gc-c99-format-params-ex param-tys (reverse names) disjoint-flags)
        (loop (cdr ts) (+ i 1)
              (cons (string-append "p" (number->string i)) names)))))

(define (zero-gc-c99-format-proto-params param-tys)
  (zero-gc-c99-format-proto-params-ex param-tys '()))

(define (zero-gc-c99-format-call-args param-tys param-names)
  (let loop ((ts param-tys) (ns param-names) (acc '()))
    (if (null? ts)
        (if (null? acc)
            ""
            (let join ((items (reverse acc)))
              (if (null? (cdr items))
                  (car items)
                  (string-append (car items) ", " (join (cdr items))))))
        (let ((ty (car ts))
              (nm (car ns)))
          (if (zero-gc-c99-vec-type? ty)
              (loop (cdr ts) (cdr ns)
                    (cons (string-append nm "_len") (cons nm acc)))
              (loop (cdr ts) (cdr ns) (cons nm acc)))))))

(define (zero-gc-c99-number->c num ty)
  (cond ((eq? ty 'f32)
         (string-append "((float)" (number->string (exact->inexact num)) ")"))
        ((eq? ty 'f64)
         (string-append "((double)" (number->string (exact->inexact num)) ")"))
        ((eq? ty 'u64)
         (string-append "((uint64_t)" (number->string (inexact->exact num)) "ULL)"))
        ((eq? ty 's64)
         (string-append "((int64_t)" (number->string (inexact->exact num)) "LL)"))
        ((eq? ty 'u32)
         (string-append "((uint32_t)" (number->string (inexact->exact num)) "U)"))
        ((eq? ty 's32)
         (string-append "((int32_t)" (number->string (inexact->exact num)) ")"))
        ((eq? ty 'u16)
         (string-append "((uint16_t)" (number->string (inexact->exact num)) "U)"))
        ((eq? ty 's16)
         (string-append "((int16_t)" (number->string (inexact->exact num)) ")"))
        ((eq? ty 'u8)
         (string-append "((uint8_t)" (number->string (inexact->exact num)) "U)"))
        ((eq? ty 's8)
         (string-append "((int8_t)" (number->string (inexact->exact num)) ")"))
        ((eq? ty 'fixnum)
         (string-append "((intptr_t)" (number->string (inexact->exact num)) "LL)"))
        ((eq? ty 'bool)
         (if num "1" "0"))
        (else
         (number->string num))))

(define (zero-gc-c99-coerce expr-str from-ty to-ty src proc-name)
  (cond ((equal? from-ty to-ty) expr-str)
        ((and (eq? to-ty 'void)) expr-str)
        ((and (eq? from-ty 'f64) (eq? to-ty 'f32))
         (string-append "((float)(" expr-str "))"))
        ((and (eq? from-ty 'f32) (eq? to-ty 'f64))
         (string-append "((double)(" expr-str "))"))
        ((and (zero-gc-c99-int-type? from-ty) (zero-gc-c99-int-type? to-ty))
         (string-append "((" (zero-gc-c99-c-type to-ty) ")(" expr-str "))"))
        ((and (eq? from-ty 'bool) (eq? to-ty 'bool)) expr-str)
        (else
         (compiler-user-error
           src
           "zero-gc-sig type mismatch in"
           proc-name))))

;; Extract primitive/callee name string from an `app-oper` node.
(define (zero-gc-c99-oper-name oper)
  (cond ((ref? oper)
         (let ((v (ref-var oper)))
           (if (global? v)
               (symbol->string (var-name v))
               #f)))
        ((and (cst? oper) (proc-obj? (cst-val oper)))
         (proc-obj-name (cst-val oper)))
        (else #f)))

(define (zero-gc-c99-vec-elem-bytes ty)
  (case (zero-gc-c99-base-vec-type ty)
    ((f64vec s64vec u64vec) 8)
    ((f32vec s32vec u32vec) 4)
    ((s16vec u16vec)        2)
    ((u8vec)                1)
    (else 0)))

(define (zero-gc-c99-align8 n)
  (let ((r (remainder n 8)))
    (if (= r 0) n (+ n (- 8 r)))))

;; Conservative static byte size of any scalar, array, or nested `zero-gc-struct`
;; (for compile-time `ZGC_MAX_STACK_BYTES_<fn>` accounting across the Call-DAG).
(define (zero-gc-c99-type-size-bytes ty)
  (cond
    ((zero-gc-c99-array-field? ty)
     (zero-gc-c99-align8
       (* (zero-gc-c99-array-len ty)
          (zero-gc-c99-type-size-bytes (zero-gc-c99-array-elem-type ty)))))
    ((zero-gc-c99-struct-val? ty)
     (let ((fields (zero-gc-c99-struct-lookup (zero-gc-c99-struct-name ty))))
       (if (not fields)
           64
           (zero-gc-c99-align8
             (let loop ((fs fields) (acc 0))
               (if (null? fs)
                   (max 8 acc)
                   (loop (cdr fs)
                         (+ acc (zero-gc-c99-align8 (zero-gc-c99-type-size-bytes (cdar fs)))))))))))
    ((zero-gc-c99-mv-ret? ty)
     (* 8 (length (cdr ty))))
    ((memq ty '(f64 s64 u64 fixnum)) 8)
    ((memq ty '(f32 s32 u32 bool))   4)
    ((memq ty '(s16 u16))            2)
    ((memq ty '(s8 u8))              1)
    ((zero-gc-c99-vec-type? ty)      16)
    (else                            8)))

(define (zero-gc-c99-slice-arg-compatible? from-ty to-ty)
  (or (equal? from-ty to-ty)
      (and (zero-gc-c99-const-vec? to-ty)
           (equal? (zero-gc-c99-base-vec-type from-ty)
                   (zero-gc-c99-base-vec-type to-ty)))))
