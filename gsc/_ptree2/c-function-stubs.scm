(define (c-function param-typs result-typ proc-name c-defined? scope)
  (let ((proc-val
         (if c-defined?
             (string-append
              c-id-prefix "MLBL(" c-id-prefix "C_LBL_" proc-name ")")
             (string-append
              c-id-prefix "FAL"))))

    (define (make-body set-result-code cleanup?)
      (string-append
       c-id-prefix "BEGIN_SFUN_BODY" nl-str
       (let convert ((numbered-typs (number-from-1 param-typs)))
         (if (null? numbered-typs)
             (string-append
              c-id-prefix
              (cond ((void-type? result-typ)
                     "SFUN_CALL_VOID")
                    ((scmobj-type? result-typ)
                     "SFUN_CALL_SCMOBJ")
                    (else
                     "SFUN_CALL"))
              nl-str)
             (let ((numbered-typ (car numbered-typs)))
               (string-append
                c-id-prefix
                "SFUN_ARG("
                (number->string (cdr numbered-typ))
                ","
                (c-argument #t numbered-typ)
                ")" nl-str
                (convert (cdr numbered-typs))))))
       set-result-code
       c-id-prefix "END_SFUN_BODY" nl-str))

    (add-c-decl
     (c-function-decl param-typs
                      result-typ
                      proc-name
                      scope
                      (c-make-function proc-val
                                       #f
                                       param-typs
                                       result-typ
                                       make-body)))))

(define (fn-param-converter typ)
  (let ((function-c-type (c-type-decl typ "")))
    (cond ((assoc function-c-type c-interface-converters)
           =>
           cdr)
          (else
           (let* ((t
                   (source-code typ))
                  (param-typs
                   (source-code (cadr t)))
                  (result-typ
                   (caddr t))
                  (i
                   c-interface-converter-count)
                  (converter
                   (string-append
                    c-id-prefix
                    "converter"
                    (number->string i))))
             (set! c-interface-converter-count
                   (+ i 1))
             (set! c-interface-converters
                   (cons (cons function-c-type converter)
                         c-interface-converters))
             (c-function
              param-typs
              result-typ
              converter
              #f
              (string-append c-id-prefix "LOCAL"))
             converter)))))

(define (build-c-define param-typs result-typ proc-name scope)
  (c-function param-typs result-typ proc-name #t scope))

(define (strip-param-typs param-typs)
  param-typs) ;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

(define (build-c-lambda param-typs result-typ proc-name)
  (let* ((index
          (number->string c-interface-proc-count))
         (scheme-name
          (string-append (symbol->string c-interface-module-ref) "#" index))
         (c-name
          (string-append c-id-prefix (scheme-id->c-id scheme-name)))
         (arity
          (length param-typs))
         (stripped-param-typs
          (strip-param-typs param-typs)))

    (define (make-body set-result-code cleanup?)
      (string-append
       c-id-prefix
       (if cleanup? "BEGIN_CFUN_BODY_CLEANUP" "BEGIN_CFUN_BODY")
       nl-str
       (c-preproc-define-default-empty
        (string-append c-id-prefix "AT_END")
        (let ((c-id
               (c-result #f #f))
              (indirect-access-result
               (type-accessed-indirectly? result-typ)))

          (define (assign-result result)
            (cond ((void-type? result-typ)
                   (string-append result ";"))
                  (indirect-access-result
                   (if (vector-ref indirect-access-result 1)
                       (string-append
                        c-id-prefix
                        "CFUN_ASSIGN_"
                        (vector-ref indirect-access-result 0)
                        "("
                        (vector-ref indirect-access-result 1)
                        ","
                        c-id "_voidstar,"
                        result
                        ")")
                       (string-append
                        c-id-prefix
                        "CFUN_ASSIGN_"
                        (vector-ref indirect-access-result 0)
                        "("
                        c-id "_voidstar,"
                        result
                        ")")))
                  (else
                   (string-append
                    c-id-prefix
                    "CFUN_ASSIGN("
                    c-id ","
                    result
                    ")"))))

          (if (valid-c-or-c++-function-id? proc-name)

              (string-append
               (assign-result
                (string-append
                 proc-name "("
                 (comma-separated
                  (map c-param-id (number-from-1 stripped-param-typs)))
                 ")"))
               nl-str)

              (let ((end-of-code
                     (string-append c-id-prefix
                                    "return_"
                                    (scheme-id->c-id scheme-name))))
                (if (void-type? result-typ)
                    (c-preproc-define
                     (string-append c-id-prefix "return")
                     ""
                     (string-append
                      "goto " end-of-code)
                     (string-append
                      proc-name nl-str
                      end-of-code ":;" nl-str))
                    (c-preproc-define
                     (string-append c-id-prefix "return")
                     (string-append "(" c-id-prefix "val" ")")
                     (string-append
                      "do { " (assign-result (string-append c-id-prefix "val"))
                      " goto " end-of-code "; } while (0)")
                     (string-append
                      proc-name nl-str
                      end-of-code ":;" nl-str)))))))

       set-result-code
       c-id-prefix
       (if cleanup? "END_CFUN_BODY_CLEANUP" "END_CFUN_BODY")
       nl-str))

    (add-c-proc
     (make-c-proc scheme-name
                  c-name
                  arity
                  (c-make-function #f
                                   c-name
                                   stripped-param-typs
                                   result-typ
                                   make-body)))
    scheme-name))

(define (nonneg-integer->c-id n)

  (declare (generic))

  ;; With the parameters below, n must be in 0..3002032123531 (~41 bit int).

  ;; For n in 0..51 (a lowercase or uppercase ASCII letter) the result is a
  ;; one character string.
  ;;
  ;; For n in 52..259 (which covers the rest of the latin-1 characters) the
  ;; result is a two character string.
  ;;
  ;; For n in 260..3483 the result is a three character string. Etc.

  (define nb-initial 52) ;; upper and lowercase letters
  (define nb-subseq  10) ;; digits 0..9
  (define nb-bicodes  3) ;; integer in 0..9
  (define nb-digits  62) ;; (+ nb-initial nb-subseq)
  (define digits
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

  (define (digit d)
    (string-ref digits d))

  (if (< n nb-initial)
      (string (digit n))
      (let* ((n (- n nb-initial))
             (q (quotient n nb-initial)))
        (if (< q nb-bicodes)
            (string (digit (modulo n nb-initial))
                    (digit (+ q nb-initial)))
            (let ((n (- n (* nb-bicodes nb-initial))))
              (let loop1 ((m n)
                          (len 1))
                (let ((range (* nb-initial (expt nb-digits (- len 1)))))
                  (if (>= m range)
                      (and (< len (- nb-subseq nb-bicodes))
                           (loop1 (- m range)
                                  (+ len 1)))
                      (let loop2 ((i 1)
                                  (n (quotient m nb-initial))
                                  (lst (list (digit (modulo m nb-initial)))))
                        (if (< i len)
                            (loop2 (+ i 1)
                                   (quotient n nb-digits)
                                   (cons (digit (modulo n nb-digits)) lst))
                            (list->string
                             (let ((x (+ len nb-initial nb-bicodes -1)))
                               (reverse (cons (digit x) lst))))))))))))))

(define (char->c-id c)
  (nonneg-integer->c-id
   (let ((n (char->integer c)))
     (if (<= n 90)            ;; #\Z
         (if (>= n 65)        ;; #\A
             (+ n (+ 26 -65)) ;; #\A
             (+ n 52))
         (if (<= n 122)    ;; #\z
             (if (>= n 97) ;; #\a
                 (+ n -97) ;; #\a
                 (+ n 26))
             n)))))

(define (string->c-id str)
  (let loop ((i (- (string-length str) 1)) (lst '()))
    (if (>= i 0)
        (loop (- i 1)
              (cons (char->c-id (string-ref str i)) lst))
        (string-concatenate lst))))

(define (scheme-id->c-id s)
  (let loop1 ((i (- (string-length s) 1)) (lst '()))
    (if (>= i 0)
        (let ((c (string-ref s i)))
          (cond ((char=? c #\_)
                 (loop1 (- i 1) (cons c (cons c lst))))
                ((c-id-subsequent? c)
                 (loop1 (- i 1) (cons c lst)))
                (else
                 (let ((n (character->unicode c)))
                   (if (= n 0)
                       (loop1 (- i 1) (cons #\_ (cons #\0 (cons #\_ lst))))
                       (let loop2 ((n n) (lst (cons #\_ lst)))
                         (if (> n 0)
                             (loop2 (quotient n 16)
                                    (cons (string-ref "0123456789abcdef"
                                                      (modulo n 16))
                                          lst))
                             (loop1 (- i 1) (cons #\_ lst)))))))))
        (list->str lst))))

(define (c-id-initial? c) ; c is one of #\A..#\Z, #\a..#\z, #\_
  (let ((n (character->unicode c)))
    (or (and (>= n 65) (<= n 90))
        (and (>= n 97) (<= n 122))
        (= n 95))))

(define (c-id-subsequent? c) ; c is one of #\A..#\Z, #\a..#\z, #\_, #\0..#\9
  (let ((n (character->unicode c)))
    (or (and (>= n 65) (<= n 90))
        (and (>= n 97) (<= n 122))
        (= n 95)
        (and (>= n 48) (<= n 57)))))

(define (valid-c-id? id type?)
  (let ((n (string-length id)))
    (and (> n 0)
         (c-id-initial? (string-ref id 0))
         (let loop ((i 1) (depth 0))
           (if (< i n)
               (let ((c (string-ref id i)))
                 (cond ((and (< (+ i 2) n)
                             (char=? #\: c)
                             (char=? #\: (string-ref id (+ i 1)))
                             (c-id-initial? (string-ref id (+ i 2))))
                        (loop (+ i 3) depth))
                       ((and type?
                             (< (+ i 1) n)
                             (char=? #\< c)
                             (c-id-initial? (string-ref id (+ i 1))))
                        (loop (+ i 2) (+ depth 1)))
                       ((and (< (+ i 1) n)
                             (char=? #\, c)
                             (c-id-initial? (string-ref id (+ i 1)))
                             (> depth 0))
                        (loop (+ i 2) depth))
                       ((and (char=? #\> c)
                             (> depth 0))
                        (loop (+ i 1) (- depth 1)))
                       ((c-id-subsequent? c)
                        (loop (+ i 1) depth))
                       (else
                        #f)))
               (= depth 0))))))

(define (valid-c-or-c++-function-id? id)
  (valid-c-id? id #f))

(define (valid-c-or-c++-type-id? id)
  (valid-c-id? id #t))

;; Build a native Gambit `c-proc` bridging Scheme / Enclave calls directly to
;; a compiled `___ZGC_FN_<cid>__<sig>` C99 entry point via Gambit's own
;; `c-lambda` / `c-make-function` machinery.
(define (zero-gc-sig-ty->c-lambda-ty ty)
  (make-source
   (case ty
     ((f64)    'double)
     ((f32)    'float)
     ((s64)    'int64)
     ((u64)    'unsigned-int64)
     ((s32)    'int32)
     ((u32)    'unsigned-int32)
     ((s16)    'int16)
     ((u16)    'unsigned-int16)
     ((s8)     'int8)
     ((u8)     'unsigned-int8)
     ((fixnum) 'int64)
     ((bool)   'bool)
     ((void)   'void)
     (else     'scheme-object))
   #f))

(define (zero-gc-slice-base-ty ty)
  (if (and (pair? ty) (eq? (car ty) 'const) (pair? (cdr ty)))
      (cadr ty)
      ty))

(define (zero-gc-slice-elem-c-type ty)
  (case (zero-gc-slice-base-ty ty)
    ((f64vec) "double")
    ((f32vec) "float")
    ((s64vec) "int64_t")
    ((u64vec) "uint64_t")
    ((s32vec) "int32_t")
    ((u32vec) "uint32_t")
    ((s16vec) "int16_t")
    ((u16vec) "uint16_t")
    ((u8vec)  "uint8_t")
    (else #f)))

(define (zero-gc-sig-ret-c-type ty)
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
    (else     "___SCMOBJ")))

(define (zero-gc-c99-make-c-proc scheme-name fn-name sig)
  (let* ((saved-types c-interface-types)
         (ptys (car sig))
         (rty (cdr sig))
         (arity (length ptys))
         (has-vec? (let loop ((ts ptys))
                     (and (pair? ts)
                          (or (and (zero-gc-slice-elem-c-type (car ts)) #t)
                              (loop (cdr ts))))))
         (param-typs (map zero-gc-sig-ty->c-lambda-ty ptys))
         (result-typ (zero-gc-sig-ty->c-lambda-ty rty))
         (c-name (string-append c-id-prefix (scheme-id->c-id scheme-name) "_zgc_c"))
         (proc-body
          (if (not has-vec?)
              fn-name
              (let ((fail-lbl (string-append c-id-prefix "zgc_fail_" (scheme-id->c-id c-name))))
                (let loop ((ts ptys) (i 1) (decls '()) (resolves '()) (unborrows '()) (cargs '()))
                  (if (null? ts)
                      (let ((call-str
                             (string-append
                               fn-name "(" (comma-separated (reverse cargs)) ")"))
                            (unborrow-str (apply string-append (reverse unborrows))))
                        (string-append
                          (apply string-append (reverse decls))
                          (apply string-append (reverse resolves))
                          (if (eq? rty 'void)
                              (string-append
                                call-str ";\n"
                                unborrow-str
                                "___return;\n")
                              (string-append
                                "{\n"
                                (zero-gc-sig-ret-c-type rty) " ___zgc_res = " call-str ";\n"
                                unborrow-str
                                "___return(___zgc_res);\n"
                                "}\n"))
                          fail-lbl ":\n"
                          unborrow-str
                          "if (___ps->zero_gc_region_active_)\n"
                          "  ___EXT(___zero_gc_region_trap)(___ps, 3);\n"
                          "else\n"
                          "  ___err = ___FIX(___INVALID_OP_ERR);\n"
                          (if (eq? rty 'void)
                              "___return;"
                              "___return(0);")))
                      (let* ((ty (car ts))
                             (arg-id (string-append c-id-prefix "arg" (number->string i)))
                             (idx-s (number->string i))
                             (et (zero-gc-slice-elem-c-type ty)))
                        (if et
                            (let ((pvar (string-append "___zgc_p" idx-s))
                                  (lvar (string-append "___zgc_l" idx-s))
                                  (tvar (string-append "___zgc_t" idx-s))
                                  (bty  (zero-gc-slice-base-ty ty)))
                              (loop (cdr ts) (+ i 1)
                                    (cons (string-append
                                            et " *" pvar " = NULL; size_t " lvar " = 0; void *" tvar " = NULL;\n")
                                          decls)
                                    (cons (if (eq? bty 'u16vec)
                                              (string-append
                                                "___ZGC_ENCLAVE_CHECK_SLICE(___ps, " arg-id ");\n"
                                                pvar " = ___ZGC_SLICE_PTR(" arg-id ", " et ");\n"
                                                lvar " = ___ZGC_SLICE_LEN(" arg-id ", " et ");\n"
                                                tvar " = NULL;\n")
                                              (string-append
                                                "___ZGC_RESOLVE_SLICE(___ps, " arg-id ", " et ", "
                                                pvar ", " lvar ", " tvar ", " fail-lbl ");\n"))
                                          resolves)
                                    (cons (string-append
                                            "___ZGC_UNBORROW_SLICE(" tvar ");\n")
                                          unborrows)
                                    (cons lvar (cons pvar cargs))))
                            (loop (cdr ts) (+ i 1) decls resolves unborrows (cons arg-id cargs))))))))))
    (define (make-body set-result-code cleanup?)
      (let* ((c-id (c-result #f #f))
             (assign-result
              (lambda (res)
                (if (void-type? result-typ)
                    (string-append res ";")
                    (string-append c-id-prefix "CFUN_ASSIGN(" c-id "," res ")")))))
        (string-append
         c-id-prefix
         (if cleanup? "BEGIN_CFUN_BODY_CLEANUP" "BEGIN_CFUN_BODY")
         nl-str
         (c-preproc-define-default-empty
          (string-append c-id-prefix "AT_END")
          (if (not has-vec?)
              (string-append
               (assign-result
                (string-append
                 fn-name "("
                 (comma-separated (map c-param-id (number-from-1 param-typs)))
                 ")"))
               nl-str)
              (let ((end-lbl (string-append c-id-prefix "return_" (scheme-id->c-id c-name))))
                (if (void-type? result-typ)
                    (c-preproc-define
                     (string-append c-id-prefix "return")
                     ""
                     (string-append "goto " end-lbl)
                     (string-append proc-body nl-str end-lbl ":;" nl-str))
                    (c-preproc-define
                     (string-append c-id-prefix "return")
                     (string-append "(" c-id-prefix "val" ")")
                     (string-append "do { " (assign-result (string-append c-id-prefix "val"))
                                    " goto " end-lbl "; } while (0)")
                     (string-append proc-body nl-str end-lbl ":;" nl-str))))))
         (if has-vec?
             (string-append "if (___err == ___FIX(___NO_ERR)) {" nl-str set-result-code "}" nl-str)
             set-result-code)
         c-id-prefix
         (if cleanup? "END_CFUN_BODY_CLEANUP" "END_CFUN_BODY")
         nl-str)))
    (set! c-interface-types scheme-to-c-notation)
    (let ((cp (make-c-proc scheme-name
                           c-name
                           arity
                           (c-make-function #f c-name param-typs result-typ make-body))))
      (set! c-interface-types saved-types)
      cp)))

;;;============================================================================
