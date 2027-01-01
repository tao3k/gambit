;;;----------------------------------------------------------------------------
;;
;; Zero-GC Declaration Parsers & Query Helpers (`_ptree1/zero-gc-decls.scm`)
;;
;; Extracted from `_ptree1/parse-tree-core.scm` to keep every modular compiler
;; slice compact (< 1,000 LOC).

(define (zero-gc? env) ; true iff procedure is statically verified zero-GC
  (declaration-value zero-gc-sym #f #f env))

(define (zero-gc-bare? env) ; true iff module emits freestanding C99 static-arena profile
  (or (declaration-value zero-gc-bare-sym #f #f env)
      (declaration-value zero-gc-bare-f32-sym #f #f env)
      (declaration-value zero-gc-bare-reentrant-sym #f #f env)))

(define (zero-gc-bare-f32? env) ; true iff freestanding C99 forbids f64 (e.g. Cortex-M4F)
  (declaration-value zero-gc-bare-f32-sym #f #f env))

(define (zero-gc-bare-reentrant? env) ; true iff freestanding C99 forbids mutable static scratch buffers
  (declaration-value zero-gc-bare-reentrant-sym #f #f env))

(define (zero-gc-extern? env sym) ; true iff external global sym is declared zero-GC
  (declaration-value zero-gc-extern-sym sym #f env))

(define (zero-gc-export? env sym) ; true iff top-level sym exports a zero-GC linker witness
  (declaration-value zero-gc-export-sym sym #f env))

(define zero-gc-sig-valid-base-vec-types
  '(f64vec f32vec s64vec u64vec s32vec u32vec s16vec u16vec u8vec))

(define zero-gc-sig-valid-param-types
  '(f64 f32 s64 u64 s32 u32 s16 u16 s8 u8 fixnum bool
    f64vec f32vec s64vec u64vec s32vec u32vec s16vec u16vec u8vec))

(define zero-gc-sig-valid-ret-types
  '(f64 f32 s64 u64 s32 u32 s16 u16 s8 u8 fixnum bool void))

(define zero-gc-sig-valid-mv-elem-types
  '(f64 f32 s64 u64 s32 u32 s16 u16 s8 u8 fixnum bool))

(define (zero-gc-sig-valid-const-vec? x)
  (and (pair? x)
       (eq? (car x) 'const)
       (pair? (cdr x))
       (null? (cddr x))
       (and (memq (cadr x) zero-gc-sig-valid-base-vec-types) #t)))

(define (zero-gc-sig-valid-mv-ret? x)
  (and (pair? x)
       (eq? (car x) 'values)
       (let ((ts (cdr x)))
         (and (pair? ts)
              (pair? (cdr ts))
              (<= (length ts) 8)
              (let loop ((l ts))
                (or (null? l)
                    (and (memq (car l) zero-gc-sig-valid-mv-elem-types)
                         (loop (cdr l)))))))))

(define (zero-gc-sig-valid-struct-val? x)
  (and (pair? x)
       (eq? (car x) 'struct)
       (pair? (cdr x))
       (null? (cddr x))
       (symbol? (cadr x))))

(define (zero-gc-sig-valid-struct-ref? x)
  (and (pair? x)
       (eq? (car x) 'struct-ref)
       (pair? (cdr x))
       (null? (cddr x))
       (symbol? (cadr x))))

(define (zero-gc-sig-valid-struct-slice? x)
  (and (pair? x)
       (eq? (car x) 'struct-slice)
       (pair? (cdr x))
       (null? (cddr x))
       (symbol? (cadr x))))

(define (zero-gc-sig-valid-array-field? x)
  (and (pair? x)
       (eq? (car x) 'array)
       (pair? (cdr x))
       (pair? (cddr x))
       (null? (cdddr x))
       (or (memq (cadr x) zero-gc-sig-valid-mv-elem-types)
           (zero-gc-sig-valid-struct-val? (cadr x)))
       (integer? (caddr x))
       (exact? (caddr x))
       (>= (caddr x) 1)
       (<= (caddr x) 64)))

(define (zero-gc-sig-valid-struct-field-type? x)
  (or (memq x zero-gc-sig-valid-mv-elem-types)
      (zero-gc-sig-valid-struct-val? x)
      (zero-gc-sig-valid-array-field? x)))

(define (parse-zero-gc-struct-entry entry-src)
  (let ((entry (source->expression entry-src)))
    (if (not (and (pair? entry) (symbol? (car entry)) (pair? (cdr entry))))
        (pt-syntax-error entry-src "Ill-formed zero-gc-struct entry: expected (name (field type) ...)")
        (let ((sname (car entry))
              (fields (cdr entry)))
          (if (> (length fields) 16)
              (pt-syntax-error entry-src "zero-gc-struct exceeds maximum 16 fields"))
          (let loop ((fs fields) (seen '()) (acc '()))
            (if (null? fs)
                (cons sname (reverse acc))
                (let ((f (car fs)))
                  (if (not (and (pair? f) (symbol? (car f))
                                (pair? (cdr f)) (null? (cddr f))
                                (zero-gc-sig-valid-struct-field-type? (cadr f))))
                      (pt-syntax-error entry-src "Ill-formed zero-gc-struct field: expected (field scalar | (struct T) | (array scalar|(struct T) N))")
                      (if (memq (car f) seen)
                          (pt-syntax-error entry-src "Duplicate field name in zero-gc-struct")
                          (loop (cdr fs) (cons (car f) seen) (cons (cons (car f) (cadr f)) acc)))))))))))

(define (zero-gc-struct-defs env)
  (let loop ((lst (env-decl-ref env)) (acc '()))
    (if (pair? lst)
        (let ((d (car lst)))
          (if (eq? (car d) zero-gc-struct-sym)
              (loop (cdr lst) (append (cdr d) acc))
              (loop (cdr lst) acc)))
        acc)))

(define (zero-gc-bare-imports env)
  (let loop ((lst (env-decl-ref env)) (acc '()))
    (if (pair? lst)
        (let ((d (car lst)))
          (if (eq? (car d) zero-gc-bare-import-sym)
              (loop (cdr lst) (append (cdr d) acc))
              (loop (cdr lst) acc)))
        acc)))

(define (parse-zero-gc-const-entry entry-src)
  (let ((entry (source->expression entry-src)))
    (if (not (and (pair? entry)
                  (symbol? (car entry))
                  (pair? (cdr entry))
                  (null? (cddr entry))
                  (or (memq (cadr entry) zero-gc-sig-valid-mv-elem-types)
                      (memq (cadr entry) zero-gc-sig-valid-base-vec-types))))
        (pt-syntax-error entry-src "Ill-formed zero-gc-const entry: expected (name scalar-or-vec-type)")
        (cons (car entry) (cadr entry)))))

(define (zero-gc-const-defs env)
  (let loop ((lst (env-decl-ref env)) (acc '()))
    (if (pair? lst)
        (let ((d (car lst)))
          (if (eq? (car d) zero-gc-const-sym)
              (loop (cdr lst) (append (cdr d) acc))
              (loop (cdr lst) acc)))
        acc)))

(define (parse-zero-gc-disjoint-entry entry-src)
  (let ((entry (source->expression entry-src)))
    (if (not (and (pair? entry)
                  (symbol? (car entry))
                  (pair? (cdr entry))
                  (pair? (cddr entry))
                  (let loop ((ps (cdr entry)))
                    (or (null? ps)
                        (and (symbol? (car ps))
                             (loop (cdr ps)))))))
        (pt-syntax-error entry-src "Ill-formed zero-gc-disjoint entry: expected (fn-name param1 param2 ...)")
        (cons (car entry) (cdr entry)))))

(define (zero-gc-disjoint-defs env)
  (let loop ((lst (env-decl-ref env)) (acc '()))
    (if (pair? lst)
        (let ((d (car lst)))
          (if (eq? (car d) zero-gc-disjoint-sym)
              (loop (cdr lst) (append (cdr d) acc))
              (loop (cdr lst) acc)))
        acc)))

(define (zero-gc-max-stack env)
  (let loop ((lst (env-decl-ref env)))
    (if (pair? lst)
        (let ((d (car lst)))
          (if (eq? (car d) zero-gc-max-stack-sym)
              (cdr d)
              (loop (cdr lst))))
        #f)))

(define (parse-zero-gc-sig-entry entry-src)
  (let ((entry (source->expression entry-src)))
    (if (not (and (pair? entry) (symbol? (car entry))))
        (pt-syntax-error entry-src "Ill-formed zero-gc-sig entry: expected (name arg-type ... -> ret-type)")
        (let ((full-name (car entry)))
          (let loop ((rest (cdr entry)) (params '()))
            (cond ((null? rest)
                   (pt-syntax-error entry-src "zero-gc-sig entry missing '-> ret-type'"))
                  ((eq? (car rest) '->)
                   (if (and (pair? (cdr rest))
                            (null? (cddr rest))
                            (or (memq (cadr rest) zero-gc-sig-valid-ret-types)
                                (zero-gc-sig-valid-mv-ret? (cadr rest))
                                (zero-gc-sig-valid-struct-val? (cadr rest))))
                       (cons full-name (cons (reverse params) (cadr rest)))
                       (pt-syntax-error entry-src "Ill-formed zero-gc-sig return type")))
                  ((or (memq (car rest) zero-gc-sig-valid-param-types)
                       (zero-gc-sig-valid-const-vec? (car rest))
                       (zero-gc-sig-valid-struct-val? (car rest))
                       (zero-gc-sig-valid-struct-ref? (car rest))
                       (zero-gc-sig-valid-struct-slice? (car rest)))
                   (loop (cdr rest) (cons (car rest) params)))
                  (else
                   (pt-syntax-error entry-src "Unknown zero-gc-sig parameter type"))))))))

(define (zero-gc-sig env sym) ; returns `(param-types . ret-type)` or `#f`
  (let loop ((lst (env-decl-ref env)))
    (if (pair? lst)
        (let ((d (car lst)))
          (if (eq? (car d) zero-gc-sig-sym)
              (let ((hit (assq sym (cdr d))))
                (if hit
                    (cdr hit)
                    (loop (cdr lst))))
              (loop (cdr lst))))
        #f)))
