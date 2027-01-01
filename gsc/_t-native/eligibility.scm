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
        "ADJFP"
        "IF" "END_IF" "GOTO" "IF_GOTO" "DEF_GLBL"
        "IF_NARGS_EQ" "WRONG_NARGS"
        "POLL" "CHECK_HEAP" "CHECK_HEAP_FLO"
        "JUMPRET"
        "JUMPINT" "JUMPINTHOST" "JUMPINTFIXED"
        "JUMPPRM" "JUMPPRMFIXED" "JUMPPRMFIXED_DIRECT"
        "JUMPGLOSAFE" "JUMPGLONOTSAFE" "JUMPGLOFIXED"
        "JUMPGENSAFE" "JUMPGENNOTSAFE" "JUMPCLO"
        "SETCAR" "SETCDR" "SETCAR_INIT" "SETCDR_INIT"
        "VECTORSET" "VECTORSET_INIT" "SETBOX" "UNCHECKEDSTRUCTURESET"
        "BEGIN_ALLOC_VECTOR" "ADD_VECTOR_ELEM" "END_ALLOC_VECTOR"
        "BEGIN_ALLOC_STRUCTURE" "ADD_STRUCTURE_ELEM" "END_ALLOC_STRUCTURE"
        "MAKEVECTORSMALL2"
        "INIT_CLO"
        "SET_NARGS"
        "NOTHING"))
    t))

(define native-supported-exprs
  (let ((t (make-table 'test: equal?)))
    (for-each
      (lambda (k) (table-set! t k #t))
      '("R0" "R1" "R2" "R3" "R4" "STK" "GLO" "PRM" "CLO" "LBL" "PRC"
        "SYM" "KEY" "SUB" "CNS" "FLO" "BIGFIX"
        "FIX" "CHR" "TRU" "FAL" "NUL" "VOID" "EOF"
        "ABSENT" "UNUSED" "DELETED" "UNB1" "UNB2" "OPTIONAL" "KEYOBJ" "REST" "MISSING"
        "FIXNUM_WIDTH" "GET_VECTOR" "GET_STRUCTURE" "GET_SMALL_ALLOC"
        "SET_NARGS" "NOTHING"
        "w0" "w1" "w2" "w3" "w4"
        "F64V1" "F64V2" "F64V3" "F64V4" "F64V5" "F64V6" "F64V7" "F64V8"
        "NOT" "NOTFALSEP" "BOOLEAN" "EQP" "POSSIBLYEQUALP"
        "FIXNUMP" "FIXNUMSP" "FIXNUMSP1" "FIXNUMSP2"
        "FLONUMP" "FLONUMSP" "FLONUMSP1" "FLONUMSP2"
        "IFLONUMSP" "IFLONUMSP1" "IFLONUMSP2"
        "PAIRP" "VECTORP" "MUTABLEP" "VECTORINBOUNDSP" "NULLP"
        "SUBTYPEDP" "PROCEDUREP" "STRUCTUREP" "BOXP" "STRINGP" "SYMBOLP" "CHARP"
        "FIXADD" "FIXSUB" "FIXWRAPADD" "FIXWRAPSUB" "FIXWRAPMUL" "FIXNEG"
        "FIXXOR" "FIXAND" "FIXIOR" "FIXNOT"
        "FIXLT" "FIXLE" "FIXGT" "FIXGE" "FIXEQ" "FIXZEROP" "FIXEVENP" "FIXODDP"
        "FIXADDP_NOTFALSEP" "FIXSUBP_NOTFALSEP"
        "FIXADDPCONSTY_NOTFALSEP" "FIXSUBPCONSTY_NOTFALSEP"
        "FIXADDPCONSTX_NOTFALSEP" "FIXSUBPCONSTX_NOTFALSEP"
        "FIXQUOCONSTY" "FIXREMCONSTY" "FIXQUO" "FIXREM"
        "CONS" "CAR" "CDR" "VECTORREF" "VECTORLENGTH"
        "BOX" "UNBOX" "STRUCTUREREF" "ALLOC_CLO"
        "F64UNBOX" "F64UNBOXI" "F64BOX"
        "F64ADD" "F64SUB" "F64MUL" "F64DIV" "F64NEG" "F64ABS" "F64SQRT"
        "F64ROUND" "F64FINITEP"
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
          (and (table-ref native-supported-exprs h #f)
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
       (string=? (car x) "WRONG_NARGS")))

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
         ;; Validate every statement, balanced IF/END_IF, and IF_NARGS_EQ termination
         (let ((ok? #t)
               (if-depth 0)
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
                              (set! ok? #f)))))))
             code)
           (and ok? (= if-depth 0) (not in-nargs?))))))

(define (native-module-eligible? abi prc-list c-decls c-inits c-objs)
  (and abi
       (eq? (nabi-arch abi) 'arm64)
       (eq? (nabi-obj-fmt abi) 'macho64)
       (nabi-preserve-none? abi)
       (= (nabi-nb-gvm-regs abi) 5)
       (= (nabi-clo-tramp-size abi) 0)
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
