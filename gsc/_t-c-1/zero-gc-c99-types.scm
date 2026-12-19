;;;----------------------------------------------------------------------------
;;
;; Type, ABI Mangling, Formatting, and Shared Arena Helpers for `zero-gc-c99`
;;
;; Extracted from `_t-c-1/zero-gc-c99.scm` to keep every compiler slice compact
;; and modular (< 1,000 LOC).

(define *zero-gc-c99-defs* '())          ;; list of `#(name sig c-code export?)`
(define *zero-gc-c99-extern-sigs* '())   ;; list of `(name . sig)` required across modules
(define *zero-gc-c99-local-sigs* '())    ;; alist `(sym . sig)` of local `zero-gc-sig` defs
(define *zero-gc-c99-tmp-counter* 0)
(define *zero-gc-c99-cur-uses-arena* #f) ;; true iff current proc uses Tier 2 arena scratch

(define (zero-gc-c99-reset!)
  (set! *zero-gc-c99-defs* '())
  (set! *zero-gc-c99-extern-sigs* '())
  (set! *zero-gc-c99-local-sigs* '())
  (set! *zero-gc-c99-tmp-counter* 0)
  (set! *zero-gc-c99-cur-uses-arena* #f)
  (zero-gc-bare-reset!))

(define (zero-gc-c99-fresh-tmp prefix)
  (set! *zero-gc-c99-tmp-counter* (+ *zero-gc-c99-tmp-counter* 1))
  (string-append prefix (number->string *zero-gc-c99-tmp-counter*)))

(define (zero-gc-sig-type-code ty)
  (case ty
    ((f64)    "d")
    ((f32)    "f")
    ((s64)    "q")
    ((u64)    "Q")
    ((s32)    "i")
    ((u32)    "I")
    ((fixnum) "w")
    ((bool)   "b")
    ((void)   "v")
    ((f64vec) "D")
    ((f32vec) "F")
    ((s64vec) "S")
    ((u64vec) "U")
    ((u8vec)  "B")
    (else (compiler-internal-error "zero-gc-sig-type-code, unknown type" ty))))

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
  (and (memq ty '(f64vec f32vec s64vec u64vec u8vec)) #t))

(define (zero-gc-c99-vec-elem-type ty)
  (case ty
    ((f64vec) 'f64)
    ((f32vec) 'f32)
    ((s64vec) 's64)
    ((u64vec) 'u64)
    ((u8vec)  'u32)
    (else #f)))

(define (zero-gc-c99-c-type ty)
  (case ty
    ((f64)    "double")
    ((f32)    "float")
    ((s64)    "int64_t")
    ((u64)    "uint64_t")
    ((s32)    "int32_t")
    ((u32)    "uint32_t")
    ((fixnum) "intptr_t")
    ((bool)   "int")
    ((void)   "void")
    ((f64vec) "double *")
    ((f32vec) "float *")
    ((s64vec) "int64_t *")
    ((u64vec) "uint64_t *")
    ((u8vec)  "uint8_t *")
    (else (compiler-internal-error "zero-gc-c99-c-type, unknown type" ty))))

(define (zero-gc-c99-int-type? ty)
  (and (memq ty '(s64 u64 s32 u32 fixnum)) #t))

(define (zero-gc-c99-unsigned-c-type ty)
  (case ty
    ((s64 u64) "uint64_t")
    ((s32 u32) "uint32_t")
    ((fixnum)  "uintptr_t")
    (else "uint64_t")))

(define (zero-gc-c99-sig-equal? s1 s2)
  (and (equal? (car s1) (car s2))
       (eq? (cdr s1) (cdr s2))))

(define (zero-gc-c99-record-extern-sig! name-str sig)
  (let ((key (cons name-str sig)))
    (let loop ((l *zero-gc-c99-extern-sigs*))
      (cond ((null? l)
             (set! *zero-gc-c99-extern-sigs* (cons key *zero-gc-c99-extern-sigs*)))
            ((and (string=? (caar l) name-str)
                  (zero-gc-c99-sig-equal? (cdar l) sig))
             #f)
            (else (loop (cdr l)))))))

(define (zero-gc-c99-format-params param-tys param-names)
  (if (null? param-tys)
      "void"
      (let loop ((ts param-tys) (ns param-names) (acc '()))
        (if (null? ts)
            (let join ((items (reverse acc)))
              (if (null? (cdr items))
                  (car items)
                  (string-append (car items) ", " (join (cdr items)))))
            (let ((ty (car ts))
                  (nm (car ns)))
              (if (zero-gc-c99-vec-type? ty)
                  (loop (cdr ts) (cdr ns)
                        (cons (string-append "size_t " nm "_len")
                              (cons (string-append (zero-gc-c99-c-type ty) " ZGC_RESTRICT " nm) acc)))
                  (loop (cdr ts) (cdr ns)
                        (cons (string-append (zero-gc-c99-c-type ty) " " nm) acc))))))))

(define (zero-gc-c99-format-proto-params param-tys)
  (let loop ((ts param-tys) (i 0) (names '()))
    (if (null? ts)
        (zero-gc-c99-format-params param-tys (reverse names))
        (loop (cdr ts) (+ i 1)
              (cons (string-append "p" (number->string i)) names)))))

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
        ((eq? ty 'fixnum)
         (string-append "((intptr_t)" (number->string (inexact->exact num)) "LL)"))
        (else
         (number->string num))))

(define (zero-gc-c99-coerce expr-str from-ty to-ty src proc-name)
  (cond ((eq? from-ty to-ty) expr-str)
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
  (case ty
    ((f64vec s64vec u64vec) 8)
    ((f32vec)               4)
    ((u8vec)                1)
    (else 0)))

(define (zero-gc-c99-align8 n)
  (let ((r (remainder n 8)))
    (if (= r 0) n (+ n (- 8 r)))))
