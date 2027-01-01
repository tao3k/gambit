;;;============================================================================
;;; File: "_t-native/eligibility.scm"
;;; Exhaustive per-module eligibility check for direct native .o codegen.
;;; Any module with C FFI, unsupported ops, or unsupported ABI falls back
;;; cleanly to the C backend with zero behavioral change.
;;;============================================================================

(define native-supported-stmts
  (let ((t (make-table 'test: equal?)))
    (for-each
      (lambda (k) (table-set! t k #t))
      '("SET_R0" "SET_R1" "SET_R2" "SET_R3" "SET_R4"
        "SET_STK" "SET_STK_W" "SET_W" "SET_GLO" "SET_F64" "SET_CLO"
        "PUSH" "ADJFP" "EXPR"
        "IF" "END_IF" "GOTO" "IF_GOTO" "DEF_GLBL"
        "IF_NARGS_EQ" "WRONG_NARGS" "GET_REST" "GET_KEY" "GET_REST_KEY" "GET_KEY_REST"
        "POLL" "CHECK_HEAP" "CHECK_HEAP_FLO"
        "FORCE1" "FORCE2"
        "JUMPRET"
        "JUMPINT" "JUMPINTHOST" "JUMPINTFIXED"
        "JUMPPRM" "JUMPPRMFIXED" "JUMPPRMFIXED_DIRECT"
        "JUMPGLOSAFE" "JUMPGLONOTSAFE" "JUMPGLOFIXED"
        "JUMPGENSAFE" "JUMPGENNOTSAFE" "JUMPNOTSAFE" "JUMPSAFE" "JUMPCLO"
        "SETCAR" "SETCDR" "SETCAR_INIT" "SETCDR_INIT"
        "VECTORSET" "VECTORSET_INIT" "VALUESSET" "SETBOX" "SETBOX_INIT"
        "UNCHECKEDSTRUCTURESET" "UNCHECKEDSTRUCTURESET_INIT"
        "STRINGSET" "U8VECTORSET" "U16VECTORSET" "F64VECTORSET"
        "CPU_RELAX"
        "BEGIN_ALLOC_VECTOR" "ADD_VECTOR_ELEM" "END_ALLOC_VECTOR"
        "BEGIN_ALLOC_STRUCTURE" "ADD_STRUCTURE_ELEM" "END_ALLOC_STRUCTURE"
        "BEGIN_ALLOC_VALUES" "ADD_VALUES_ELEM" "END_ALLOC_VALUES"
        "BEGIN_ALLOC_LIST" "ADD_LIST_ELEM" "END_ALLOC_LIST"
        "BEGIN_ALLOC_STRING" "ADD_STRING_ELEM" "END_ALLOC_STRING"
        "BEGIN_ALLOC_U8VECTOR" "ADD_U8VECTOR_ELEM" "END_ALLOC_U8VECTOR"
        "MAKEVECTORSMALL1" "MAKEVECTORSMALL2"
        "MAKESTRINGSMALL1" "MAKESTRINGSMALL2"
        "MAKEU8VECTORSMALL1" "MAKEU8VECTORSMALL2"
        "BEGIN_SETUP_CLO" "ADD_CLO_ELEM" "END_SETUP_CLO"
        "INIT_CLO"
        "BEGIN_SWITCH" "SWITCH_CASE_GOTO" "END_SWITCH"
        "BEGIN_SWITCH_FIXNUM" "SWITCH_FIXNUM_CASE_GOTO" "END_SWITCH_FIXNUM"
        "BEGIN_SWITCH_CHAR" "SWITCH_CHAR_CASE_GOTO" "END_SWITCH_CHAR"
        "BEGIN_SWITCH_SYMKEY" "SWITCH_SYMKEY_CASE" "SWITCH_SYMKEY_CASE_GOTO" "END_SWITCH_SYMKEY"
        "SET_NARGS" "NOTHING"))
    t))

(define native-supported-exprs
  (let ((t (make-table 'test: equal?)))
    (for-each
      (lambda (k) (table-set! t k #t))
      '("R0" "R1" "R2" "R3" "R4" "STK" "GLO" "PRM" "CLO" "LBL" "PRC"
        "SYM" "KEY" "SUB" "CNS" "FLO" "BIGFIX"
        "FIX" "CHR" "TRU" "FAL" "NUL" "VOID" "EOF"
        "ABSENT" "UNUSED" "DELETED" "UNB1" "UNB2" "OPTIONAL" "KEYOBJ" "REST" "MISSING"
        "FIXNUM_WIDTH" "GREATEST_FIXNUM" "LEAST_FIXNUM"
        "GET_VECTOR" "GET_STRUCTURE" "GET_VALUES" "GET_LIST"
        "GET_STRING" "GET_U8VECTOR" "GET_SMALL_ALLOC" "FORCE3"
        "SET_NARGS" "NOTHING"
        "w0" "w1" "w2" "w3" "w4"
        "F64V1" "F64V2" "F64V3" "F64V4" "F64V5" "F64V6" "F64V7" "F64V8" "F64_0" "F64_1" "F64POS"
        "NOT" "AND" "NOTFALSEP" "FALSEP" "FALSEORNULLP" "FALSEORVOIDP"
        "BOOLEAN" "BOOLEANP" "UNBOUNDP" "MEMALLOCATEDP"
        "EQP" "NULLP" "EOFP" "POSSIBLYEQVP" "POSSIBLYEQUALP"
        "FIXNUMP" "FIXNUMSP" "FIXNUMSP1" "FIXNUMSP2"
        "FLONUMP" "IFLONUMP" "FLONUMSP" "FLONUMSP1" "FLONUMSP2"
        "IFLONUMSP" "IFLONUMSP1" "IFLONUMSP2"
        "EXACTINTP" "NUMBERP" "PAIRP" "VECTORP" "MUTABLEP"
        "VECTORINBOUNDSP" "STRINGINBOUNDSP" "U8VECTORINBOUNDSP"
        "U16VECTORINBOUNDSP" "F64VECTORINBOUNDSP"
        "SUBTYPEDP" "PROCEDUREP" "STRUCTUREP" "STRUCTUREDIOP"
        "BOXP" "VALUESP" "STRINGP" "SYMBOLP" "KEYWORDP" "SYMKEYP" "CHARP"
        "BIGNUMP" "RATNUMP" "CPXNUMP" "PROMISEP" "CONTINUATIONP"
        "S8VECTORP" "U8VECTORP" "S16VECTORP" "U16VECTORP"
        "S32VECTORP" "U32VECTORP" "S64VECTORP" "U64VECTORP"
        "F32VECTORP" "F64VECTORP"
        "SYMBOL2STRINGP_NOTFALSEP" "KEYWORD2STRINGP_NOTFALSEP"
        "FIXADD" "FIXSUB" "FIXMUL" "FIXSQUARE" "FIXNEG"
        "FIXWRAPADD" "FIXWRAPSUB" "FIXWRAPMUL" "FIXWRAPSQUARE" "FIXWRAPNEG"
        "FIXXOR" "FIXAND" "FIXIOR" "FIXNOT" "FIXMAX" "FIXMIN"
        "FIXQUO" "FIXQUOCONSTY" "FIXWRAPQUO" "FIXWRAPQUOCONSTY"
        "FIXREM" "FIXREMCONSTY" "FIXMOD" "FIXMODCONSTY"
        "FIXADDP" "FIXADDPCONSTY" "FIXADDPCONSTX"
        "FIXSUBP" "FIXSUBPCONSTY" "FIXNEGP" "FIXABSP"
        "FIXMULP" "FIXMULPCONSTY" "FIXMULPCONSTX"
        "FIXASHL" "FIXWRAPASHL" "FIXASHR" "FIXWRAPASHR"
        "FIXASHLP" "FIXWRAPASHLP" "FIXASHRP" "FIXASH" "FIXASHP"
        "FIXFROMCHR" "FIXTOCHR"
        "FIXLT" "FIXLE" "FIXGT" "FIXGE" "FIXEQ"
        "FIXZEROP" "FIXPOSITIVEP" "FIXNEGATIVEP" "FIXEVENP" "FIXODDP"
        "CHAREQP" "CHARLTP" "CHARLEP" "CHARGTP" "CHARGEP"
        "FIXADDP_NOTFALSEP" "FIXADDPCONSTY_NOTFALSEP" "FIXADDPCONSTX_NOTFALSEP"
        "FIXSUBP_NOTFALSEP" "FIXSUBPCONSTY_NOTFALSEP" "FIXSUBPCONSTX_NOTFALSEP"
        "FIXNEGP_NOTFALSEP" "FIXABSP_NOTFALSEP"
        "FIXMULP_NOTFALSEP" "FIXMULPCONSTY_NOTFALSEP" "FIXMULPCONSTX_NOTFALSEP"
        "FIXSQUAREP_NOTFALSEP"
        "CONS" "XCONS" "CAR" "CDR" "CAAR" "CADR" "CDAR" "CDDR"
        "VECTORREF" "VECTORLENGTH" "STRUCTURELENGTH" "VALUESLENGTH" "VALUESREF"
        "STRINGLENGTH" "STRINGREF" "U8VECTORSIZE" "U8VECTORLENGTH" "U8VECTORREF"
        "U16VECTORLENGTH" "U16VECTORREF" "F64VECTORLENGTH" "F64VECTORREF"
        "BOX" "UNBOX" "MAKEDELAYPROMISE" "STRUCTUREREF" "UNCHECKEDSTRUCTUREREF"
        "STRUCTURETYPE" "TYPEID" "TYPENAME" "TYPEFLAGS" "TYPESUPER" "TYPEFIELDS"
        "TYPECAST" "SUBTYPE"
        "RATNUMNUMERATOR" "RATNUMDENOMINATOR" "CPXNUMREAL" "CPXNUMIMAG"
        "CURRENTTHREAD" "GLOBALVARREF" "SYMBOLHASH" "KEYWORDHASH" "ALLOC_CLO"
        "F64UNBOX" "F64UNBOXI" "F64BOX" "F64TOFIX"
        "F64ADD" "F64SUB" "F64MUL" "F64SQUARE" "F64DIV"
        "F64NEG" "F64ABS" "F64SQRT" "F64ROUND"
        "F64LOG" "F64EXPT" "F64COPYSIGN"
        "F64FLOOR" "F64CEILING" "F64TRUNCATE" "F64MIN" "F64MAX"
        "F64FINITEP" "F64INFINITEP" "F64NANP" "F64ZEROP" "F64POSITIVEP" "F64NEGATIVEP"
        "F64INTEGERP" "F64ODDP" "F64EVENP"
        "F64LT" "F64LE" "F64GT" "F64GE" "F64EQ" "F64FROMFIX"))
    t))

(define (native-expr-eligible? x)
  (cond
    ((or (number? x) (string? x) (boolean? x) (null? x)) #t)
    ((pair? x)
     (let ((h (car x)))
       (cond
         ((eq? h 'r) (and (integer? (cdr x)) (>= (cdr x) 0) (<= (cdr x) 4)))
         ((memq h '(c-long c-long-long c-unsigned-long c-hex c-hex-u32 c-char
                    c-string c-id-glo c-id-glo2 c-id-prm2 c-id-sym c-id-sym2
                    c-id-key c-id-key2 c-id-host c-id-gfixed glbl cell prc))
          #t)
         ((string? h)
          (and (or (table-ref native-supported-exprs h #f)
                   (and (null? (cdr x)) (nlow-w-index h))
                   (and (null? (cdr x)) (nlow-f64-index h)))
               (let loop ((args (cdr x)))
                 (or (null? args)
                     (and (native-expr-eligible? (car args))
                          (loop (cdr args)))))))
         (else #f))))
    (else #f)))

(define (native-stmt-eligible? x)
  (cond
    ((or (not x) (char? x)) #t)
    ((not (pair? x)) #f)
    (else
     (let ((h (car x)))
       (cond
         ((memq h '(label line)) #t)
         ((eq? h 'set-r)
          (and (integer? (cadr x)) (>= (cadr x) 0) (<= (cadr x) 4)
               (native-expr-eligible? (caddr x))))
         ((memq h '(seq append))
          (let loop ((xs (cdr x)))
            (or (null? xs)
                (and (native-stmt-eligible? (car xs))
                     (loop (cdr xs))))))
         ((eq? h 'cell)
          (native-stmt-eligible? (targ-cell-val x)))
         ((string? h)
          (cond
            ((string=? h "IF_NARGS_EQ")
             (and (= (length (cdr x)) 2)
                  (native-expr-eligible? (cadr x))
                  (native-stmt-eligible? (caddr x))))
            ((string=? h "BEGIN_SWITCH_SYMKEY")
             (and (= (length (cdr x)) 3)
                  (native-expr-eligible? (cadr x))
                  (integer? (nlow-unwrap (caddr x)))
                  (let ((m (nlow-unwrap (caddr x))))
                    (and (> m 0) (<= m 4096) (= (bitwise-and m (- m 1)) 0)))
                  (pair? (cadddr x))
                  (string? (car (cadddr x)))
                  (member (car (cadddr x)) '("SYMBOLP" "KEYWORDP" "SYMKEYP"))))
            ((table-ref native-supported-stmts h #f)
             (let loop ((args (cdr x)))
               (or (null? args)
                   (and (native-expr-eligible? (car args))
                        (loop (cdr args))))))
            (else #f)))
         (else #f))))))

(define (native-nargs-terminal? x)
  (and (pair? x)
       (string? (car x))
       (let ((h (car x)))
         (or (string=? h "WRONG_NARGS")
             (string=? h "GET_REST")
             (string=? h "GET_KEY")
             (string=? h "GET_REST_KEY")
             (string=? h "GET_KEY_REST")))))

(define (native-proc-eligible? obj)
  (let* ((proc (car obj))
         (info (car (cdr obj)))
         (code (vector-ref info 0))
         (val-lbls (vector-ref info 1))
         (uses-c? (vector-ref info 7)))
    (and (bbs? (proc-obj-code proc))
         (not uses-c?)
         (not (proc-obj-c-name proc))
         (not (proc-obj-zero-gc? proc))
         (let loop ((ls val-lbls))
           (or (null? ls)
               (and (memq (vector-ref (car ls) 2) '(proc return))
                    (loop (cdr ls)))))
         (let ((ok? #t)
               (if-depth 0)
               (sw-depth 0)
               (sw-sk-mod #f)
               (in-nargs? #f))
           (stretchable-vector-for-each
             (lambda (stmt i)
               (if (and ok? stmt)
                   (if (not (native-stmt-eligible? stmt))
                       (set! ok? #f)
                       (cond
                         ((and (pair? stmt) (eq? (car stmt) 'line)) #f)
                         ((and (pair? stmt) (equal? (car stmt) "IF_NARGS_EQ"))
                          (set! in-nargs? #t))
                         (in-nargs?
                          (if (native-nargs-terminal? stmt)
                              (set! in-nargs? #f)
                              (set! ok? #f)))
                         ((and (pair? stmt) (equal? (car stmt) "IF"))
                          (set! if-depth (+ if-depth 1)))
                         ((and (pair? stmt) (equal? (car stmt) "END_IF"))
                          (if (> if-depth 0)
                              (set! if-depth (- if-depth 1))
                              (set! ok? #f)))
                         ((and (pair? stmt) (string? (car stmt))
                               (member (car stmt)
                                       '("BEGIN_SWITCH" "BEGIN_SWITCH_FIXNUM" "BEGIN_SWITCH_CHAR")))
                          (if (= sw-depth 0)
                              (set! sw-depth 1)
                              (set! ok? #f)))
                         ((and (pair? stmt) (string? (car stmt))
                               (member (car stmt)
                                       '("END_SWITCH" "END_SWITCH_FIXNUM" "END_SWITCH_CHAR")))
                          (if (and (= sw-depth 1) (not sw-sk-mod))
                              (set! sw-depth 0)
                              (set! ok? #f)))
                         ((and (pair? stmt) (equal? (car stmt) "BEGIN_SWITCH_SYMKEY"))
                          (if (= sw-depth 0)
                              (begin (set! sw-depth 1)
                                     (set! sw-sk-mod (nlow-unwrap (caddr stmt))))
                              (set! ok? #f)))
                         ((and (pair? stmt) (equal? (car stmt) "SWITCH_SYMKEY_CASE"))
                          (let ((j (nlow-unwrap (cadr stmt))))
                            (if (not (and (= sw-depth 1) sw-sk-mod
                                          (integer? j) (>= j 0) (< j sw-sk-mod)))
                                (set! ok? #f))))
                         ((and (pair? stmt) (equal? (car stmt) "END_SWITCH_SYMKEY"))
                          (if (and (= sw-depth 1) sw-sk-mod)
                              (begin (set! sw-depth 0) (set! sw-sk-mod #f))
                              (set! ok? #f)))))))
             code)
           (and ok? (= if-depth 0) (= sw-depth 0) (not sw-sk-mod) (not in-nargs?))))))

(define (native-module-eligible? abi prc-list c-decls c-inits c-objs)
  (and abi
       (memq (nabi-arch abi) '(arm64 x86-64))
       (memq (nabi-obj-fmt abi) '(macho64 elf64))
       (nabi-preserve-none? abi)
       (= (nabi-nb-gvm-regs abi) 5)
       (= (nabi-clo-tramp-size abi) 0)
       (= (nabi-tb abi) (nabi-tb-fixnum abi))
       (nabi-mem-alloc-bit-ok? abi)
       (= (nabi-t-flonum abi) (- (arithmetic-shift 1 (nabi-tb abi)) 1))
       (null? c-decls)
       (null? c-inits)
       (null? c-objs)
       (pair? prc-list)
       (let loop ((ps prc-list))
         (or (null? ps)
             (and (native-proc-eligible? (car ps))
                  (loop (cdr ps)))))))
