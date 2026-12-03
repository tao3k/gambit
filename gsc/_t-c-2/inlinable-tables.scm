;;;----------------------------------------------------------------------------

;; Table of inlinable operations (for 'apply' and 'ifjump' GVM instructions)

(define targ-use-c-rts-char-operations #f)

;; The runtime source annotates the C fragment reached by an existing GVM
;; entry or return label. Keep the label object until numbering is complete.
(define (targ-record-kernel-role code)
  (let* ((prefix "/* gambit:kernel-entry ")
         (start (string-length prefix))
         (end (string-length code)))
    (if (and (> end start) (string=? prefix (substring code 0 start)))
        (let scan ((i start))
          (if (and (< i end)
                   (let ((ch (string-ref code i)))
                     (or (and (char<=? #\a ch) (char<=? ch #\z)) (char=? ch #\_))))
              (scan (+ i 1))
              (let* ((label (and targ-proc-kernel-role-label
                                 (targ-get-lbl targ-proc-kernel-role-label)))
                     (role (substring code start i))
                     (class (if (string=? role "handler_sfun_conv_error")
                                'proc
                                'return)))
                (if (not (and (> i start)
                              (<= (+ i 3) end)
                              (string=? " */" (substring code i (+ i 3)))
                              label
                              (eq? (targ-lbl-val? label) class)
                              (not (memq label (map cdr targ-proc-kernel-roles)))))
                    (compiler-internal-error "invalid kernel entry role" code))
                (set! targ-proc-kernel-roles
                      (cons (cons role label) targ-proc-kernel-roles))))))))

(define (targ-setup-inlinable)

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##type"             (targ-apply-simp-s #f #f #f "TYPE"))
(targ-op "##type-cast"        (targ-apply-simp-u #f #f #f "TYPECAST"))
(targ-op "##subtype"          (targ-apply-simp-u #f #f #f "SUBTYPE"))
(targ-op "##subtype-set!"     (targ-apply-simp-u #f #t #f "SUBTYPESET"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##not"              (targ-ifjump-simp-s #f "FALSEP"))
(targ-op "##boolean?"         (targ-ifjump-simp-s #f "BOOLEANP"))
(targ-op "##null?"            (targ-ifjump-simp-s #f "NULLP"))
(targ-op "##false-or-null?"   (targ-ifjump-simp-s #f "FALSEORNULLP"))
(targ-op "##false-or-void?"   (targ-ifjump-simp-s #f "FALSEORVOIDP"))
(targ-op "##unbound?"         (targ-ifjump-simp-s #f "UNBOUNDP"))
(targ-op "##eq?"              (targ-ifjump-simp-s #f "EQP"))
(targ-op "##possibly-eqv?"    (targ-ifjump-simp-s #f "POSSIBLYEQVP"))
(targ-op "##possibly-equal?"  (targ-ifjump-simp-s #f "POSSIBLYEQUALP"))
(targ-op "##eof-object?"      (targ-ifjump-simp-s #f "EOFP"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##fixnum?"          (targ-ifjump-simp-s #f "FIXNUMP"))
(targ-op "##fixnums?"         (targ-ifjump-fixflonums? #f))
(targ-op "##pair?"            (targ-ifjump-simp-s #f "PAIRP"))
(targ-op "##vector?"          (targ-ifjump-simp-s #f "VECTORP"))
(targ-op "##ratnum?"          (targ-ifjump-simp-s #f "RATNUMP"))
(targ-op "##cpxnum?"          (targ-ifjump-simp-s #f "CPXNUMP"))
(targ-op "##structure?"       (targ-ifjump-simp-s #f "STRUCTUREP"))
(targ-op "##box?"             (targ-ifjump-simp-s #f "BOXP"))
(targ-op "##values?"          (targ-ifjump-simp-s #f "VALUESP"))
(targ-op "##symbol?"          (targ-ifjump-simp-s #f "SYMBOLP"))
(targ-op "##keyword?"         (targ-ifjump-simp-s #f "KEYWORDP"))
(targ-op "##frame?"           (targ-ifjump-simp-s #f "FRAMEP"))
(targ-op "##continuation?"    (targ-ifjump-simp-s #f "CONTINUATIONP"))
(targ-op "##promise?"         (targ-ifjump-simp-s #f "PROMISEP"))
(targ-op "##will?"            (targ-ifjump-simp-s #f "WILLP"))
(targ-op "##procedure?"       (targ-ifjump-simp-s #f "PROCEDUREP"))
(targ-op "##subprocedure?"    (targ-ifjump-simp-s #f "SUBPROCEDUREP"))
(targ-op "##closure?"         (targ-ifjump-simp-s #f "CLOSUREP"))
(targ-op "##return?"          (targ-ifjump-simp-s #f "RETURNP"))
(targ-op "##foreign?"         (targ-ifjump-simp-s #f "FOREIGNP"))
(targ-op "##string?"          (targ-ifjump-simp-s #f "STRINGP"))
(targ-op "##s8vector?"        (targ-ifjump-simp-s #f "S8VECTORP"))
(targ-op "##u8vector?"        (targ-ifjump-simp-s #f "U8VECTORP"))
(targ-op "##s16vector?"       (targ-ifjump-simp-s #f "S16VECTORP"))
(targ-op "##u16vector?"       (targ-ifjump-simp-s #f "U16VECTORP"))
(targ-op "##s32vector?"       (targ-ifjump-simp-s #f "S32VECTORP"))
(targ-op "##u32vector?"       (targ-ifjump-simp-s #f "U32VECTORP"))
(targ-op "##s64vector?"       (targ-ifjump-simp-s #f "S64VECTORP"))
(targ-op "##u64vector?"       (targ-ifjump-simp-s #f "U64VECTORP"))
(targ-op "##f32vector?"       (targ-ifjump-simp-s #f "F32VECTORP"))
(targ-op "##f64vector?"       (targ-ifjump-simp-s #f "F64VECTORP"))
(targ-op "##flonum?"          (targ-ifjump-simp-s #f "FLONUMP"))
(targ-op "##flonums?"         (targ-ifjump-fixflonums? 'flonum))
(targ-op "##iflonum?"         (targ-ifjump-simp-s #f "IFLONUMP"))
(targ-op "##iflonums?"        (targ-ifjump-fixflonums? 'iflonum))
(targ-op "##bignum?"          (targ-ifjump-simp-s #f "BIGNUMP"))
(targ-op "##char?"            (targ-ifjump-simp-s #f "CHARP"))
(targ-op "##number?"          (targ-ifjump-simp-s #f "NUMBERP"))
(targ-op "##complex?"         (targ-ifjump-simp-s #f "COMPLEXP"))
(targ-op "##mutable?"         (targ-ifjump-simp-s #f "MUTABLEP"))

;;the following primitives can't be inlined because they have
;;non-trivial definitions which depend on some configuration
;;information provided by lib/_num.scm:
;;(targ-op "##real?"            (targ-ifjump-simp-s #f "REALP"))
;;(targ-op "##rational?"        (targ-ifjump-simp-s #f "RATIONALP"))
;;(targ-op "##integer?"         (targ-ifjump-simp-s #f "INTEGERP"))
;;(targ-op "##exact?"           (targ-ifjump-simp-s #f "EXACTP"))
;;(targ-op "##inexact?"         (targ-ifjump-simp-s #f "INEXACTP"))

(targ-op "##exact-integer?"     (targ-ifjump-simp-s #f "EXACTINTP"))

;; specific to C backend:

(targ-op "##special?"         (targ-ifjump-simp-s #f "SPECIALP"))
(targ-op "##meroon?"          (targ-ifjump-simp-s #f "MEROONP"))
(targ-op "##jazz?"            (targ-ifjump-simp-s #f "JAZZP"))
(targ-op "##gc-hash-table?"   (targ-ifjump-simp-s #f "GCHASHTABLEP"))
(targ-op "##mem-allocated?"   (targ-ifjump-simp-s #f "MEMALLOCATEDP"))
(targ-op "##subtyped?"        (targ-ifjump-simp-s #f "SUBTYPEDP"))
(targ-op "##subtyped.vector?" (targ-ifjump-simp-u #f "SUBTYPEDVECTORP"))
(targ-op "##subtyped.symbol?" (targ-ifjump-simp-u #f "SUBTYPEDSYMBOLP"))
(targ-op "##subtyped.flonum?" (targ-ifjump-simp-u #f "SUBTYPEDFLONUMP"))
(targ-op "##subtyped.bignum?" (targ-ifjump-simp-u #f "SUBTYPEDBIGNUMP"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##fxmax"          (targ-apply-fold-u #f #f       "FIXPOS" "FIXMAX"))
(targ-op "##fxmin"          (targ-apply-fold-u #f #f       "FIXPOS" "FIXMIN"))

(targ-op "##fxwrap+"        (targ-apply-fold-u #f "FIX_0"  "FIXPOS" "FIXWRAPADD"))
(targ-op "##fx+"            (targ-apply-fold-u #f "FIX_0"  "FIXPOS" "FIXADD"))
(targ-op "##fx+?"           (targ-apply-ifjump #f #f #f "FIXADDP" "FIXADDPCONSTY" "FIXADDPCONSTX" #t))
(targ-op "##fxwrap*"        (targ-apply-fold-u #f "FIX_1"  "FIXPOS" "FIXWRAPMUL"))
(targ-op "##fx*"            (targ-apply-fold-u #f "FIX_1"  "FIXPOS" "FIXMUL"))
(targ-op "##fx*?"           (targ-apply-ifjump #f #f #f "FIXMULP" "FIXMULPCONSTY" "FIXMULPCONSTX" #t))
(targ-op "##fxwrap-"        (targ-apply-fold-u #f #f       "FIXWRAPNEG" "FIXWRAPSUB"))
(targ-op "##fx-"            (targ-apply-fold-u #f #f       "FIXNEG" "FIXSUB"))
(targ-op "##fx-?"           (targ-apply-ifjump #f #f "FIXNEGP" "FIXSUBP" "FIXSUBPCONSTY" "FIXSUBP" #t))
(targ-op "##fxwrapquotient" (targ-apply-fold-u #f #f       #f       "FIXWRAPQUO" "FIXWRAPQUOCONSTY"))
(targ-op "##fxquotient"     (targ-apply-fold-u #f #f       #f       "FIXQUO" "FIXQUOCONSTY"))
(targ-op "##fxremainder"    (targ-apply-fold-u #f #f       #f       "FIXREM" "FIXREMCONSTY"))
(targ-op "##fxmodulo"       (targ-apply-fold-u #f #f       #f       "FIXMOD" "FIXMODCONSTY"))
(targ-op "##fxand"          (targ-apply-fold-u #f "FIX_M1" "FIXPOS" "FIXAND"))
(targ-op "##fxandc1"        (targ-apply-simp-u #f #f       #f       "FIXANDC1"))
(targ-op "##fxandc2"        (targ-apply-simp-u #f #f       #f       "FIXANDC2"))
(targ-op "##fxeqv"          (targ-apply-fold-u #f "FIX_M1" "FIXPOS" "FIXEQV"))
(targ-op "##fxior"          (targ-apply-fold-u #f "FIX_0"  "FIXPOS" "FIXIOR"))
(targ-op "##fxnand"         (targ-apply-simp-u #f #f       #f       "FIXNAND"))
(targ-op "##fxnor"          (targ-apply-simp-u #f #f       #f       "FIXNOR"))
(targ-op "##fxnot"          (targ-apply-simp-u #f #f       #f       "FIXNOT"))
(targ-op "##fxorc1"         (targ-apply-simp-u #f #f       #f       "FIXORC1"))
(targ-op "##fxorc2"         (targ-apply-simp-u #f #f       #f       "FIXORC2"))
(targ-op "##fxxor"          (targ-apply-fold-u #f "FIX_0"  "FIXPOS" "FIXXOR"))
(targ-op "##fxif"           (targ-apply-simp-u #f #f #f "FIXIF"))
(targ-op "##fxbit-count"    (targ-apply-simp-u #f #f #f "FIXBITCOUNT"))
(targ-op "##fxlength"       (targ-apply-simp-u #f #f #f "FIXLENGTH"))
(targ-op "##fxfirst-set-bit"(targ-apply-simp-u #f #f #f "FIXFIRSTSETBIT"))
(targ-op "##fxbit-set?"     (targ-ifjump-simp-u #f "FIXBITSETP"))
(targ-op "##fxwraparithmetic-shift"     (targ-apply-simp-u #f #f #f "FIXWRAPASH"))
(targ-op "##fxwraparithmetic-shift?"    (targ-apply-simp-u #f #f #f "FIXWRAPASHP"))
(targ-op "##fxarithmetic-shift"         (targ-apply-simp-u #f #f #f "FIXASH"))
(targ-op "##fxarithmetic-shift?"        (targ-apply-simp-u #f #f #f "FIXASHP"))
(targ-op "##fxwraparithmetic-shift-left"(targ-apply-simp-u #f #f #f "FIXWRAPASHL"))
(targ-op "##fxwraparithmetic-shift-left?"(targ-apply-simp-u #f #f #f "FIXWRAPASHLP"))
(targ-op "##fxarithmetic-shift-left"    (targ-apply-simp-u #f #f #f "FIXASHL"))
(targ-op "##fxarithmetic-shift-left?"   (targ-apply-simp-u #f #f #f "FIXASHLP"))
(targ-op "##fxarithmetic-shift-right"   (targ-apply-simp-u #f #f #f "FIXASHR"))
(targ-op "##fxarithmetic-shift-right?"  (targ-apply-simp-u #f #f #f "FIXASHRP"))
(targ-op "##fxwraplogical-shift-right"  (targ-apply-simp-u #f #f #f "FIXWRAPLSHR"))
(targ-op "##fxwraplogical-shift-right?" (targ-apply-simp-u #f #f #f "FIXWRAPLSHRP"))
(targ-op "##fxwrapabs"      (targ-apply-simp-u #f #f #f "FIXWRAPABS"))
(targ-op "##fxabs"          (targ-apply-simp-u #f #f #f "FIXABS"))
(targ-op "##fxabs?"         (targ-apply-ifjump #f #f "FIXABSP" #f))
(targ-op "##fxwrapsquare"   (targ-apply-simp-u #f #f #f "FIXWRAPSQUARE"))
(targ-op "##fxsquare"       (targ-apply-simp-u #f #f #f "FIXSQUARE"))
(targ-op "##fxsquare?"      (targ-apply-ifjump #f #f "FIXSQUAREP" #f))

(targ-op "##fxzero?"     (targ-ifjump-simp-u #f "FIXZEROP"))
(targ-op "##fxpositive?" (targ-ifjump-simp-u #f "FIXPOSITIVEP"))
(targ-op "##fxnegative?" (targ-ifjump-simp-u #f "FIXNEGATIVEP"))
(targ-op "##fxodd?"      (targ-ifjump-simp-u #f "FIXODDP"))
(targ-op "##fxeven?"     (targ-ifjump-simp-u #f "FIXEVENP"))
(targ-op "##fx="         (targ-ifjump-fold-u #f "FIXEQ"))
(targ-op "##fx<"         (targ-ifjump-fold-u #f "FIXLT"))
(targ-op "##fx>"         (targ-ifjump-fold-u #f "FIXGT"))
(targ-op "##fx<="        (targ-ifjump-fold-u #f "FIXLE"))
(targ-op "##fx>="        (targ-ifjump-fold-u #f "FIXGE"))

(targ-op "##fixnum-width"     (targ-apply-simp-s #f #f #f "FIXNUM_WIDTH"))
(targ-op "##fixnum-width-neg" (targ-apply-simp-s #f #f #f "FIXNUM_WIDTH_NEG"))
(targ-op "##least-fixnum"     (targ-apply-simp-s #f #f #f "LEAST_FIXNUM"))
(targ-op "##greatest-fixnum"  (targ-apply-simp-s #f #f #f "GREATEST_FIXNUM"))

(targ-op "##max-char-code"  (targ-apply-simp-s #f #f #f "MAXCHARCODE"))
(targ-op "##integer->char"  (targ-apply-simp-u #f #f #f "FIXTOCHR"))
(targ-op "##char->integer"  (targ-apply-simp-u #f #f #f "FIXFROMCHR"))
(targ-op "##flonum->fixnum" (targ-apply-simp-u 'flonum #f #f "F64TOFIX"))
(targ-op "##iflonum->fixnum"(targ-apply-simp-u 'iflonum #f #f "F64TOFIX"))
(targ-op "##fixnum->flonum" (targ-apply-simpflo-u #f "F64FROMFIX"))
(targ-op "##fixnum->flonum-exact?" (targ-ifjump-simp-u #f "F64FROMFIXEXACTP"))

(targ-op "##flonum->string-host"
  (targ-apply-alloc
    (lambda (n) (targ-string-space 50)) ;; account for result of max length 50
    #t ;; proc-safe?
    #f ;; side-effects?
    #f ;; flo-result?
    (targ-apply-simp-generator 'flonum #f "F64TOSTRING")))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##flmax"      (targ-apply-fold-u 'flonum  #f      "F64POS" "F64MAX"))
(targ-op "##iflmax"     (targ-apply-fold-u 'iflonum #f      "F64POS" "F64MAX"))
(targ-op "##flmin"      (targ-apply-fold-u 'flonum  #f      "F64POS" "F64MIN"))
(targ-op "##iflmin"     (targ-apply-fold-u 'iflonum #f      "F64POS" "F64MIN"))

(targ-op "##fl+"        (targ-apply-fold-u 'flonum  "F64_0" "F64POS" "F64ADD"))
(targ-op "##ifl+"       (targ-apply-fold-u 'iflonum "F64_0" "F64POS" "F64ADD"))
(targ-op "##fl*"        (targ-apply-fold-u 'flonum  "F64_1" "F64POS" "F64MUL"))
(targ-op "##ifl*"       (targ-apply-fold-u 'iflonum "F64_1" "F64POS" "F64MUL"))
(targ-op "##fl-"        (targ-apply-fold-u 'flonum  #f      "F64NEG" "F64SUB"))
(targ-op "##ifl-"       (targ-apply-fold-u 'iflonum #f      "F64NEG" "F64SUB"))
(targ-op "##fl/"        (targ-apply-fold-u 'flonum  #f      "F64INV" "F64DIV"))
(targ-op "##ifl/"       (targ-apply-fold-u 'iflonum #f      "F64INV" "F64DIV"))
(targ-op "##flabs"      (targ-apply-simpflo-u 'flonum  "F64ABS"))
(targ-op "##iflabs"     (targ-apply-simpflo-u 'iflonum "F64ABS"))
(targ-op "##flfloor"    (targ-apply-simpflo-u 'flonum  "F64FLOOR"))
(targ-op "##iflfloor"   (targ-apply-simpflo-u 'iflonum "F64FLOOR"))
(targ-op "##flceiling"  (targ-apply-simpflo-u 'flonum  "F64CEILING"))
(targ-op "##iflceiling" (targ-apply-simpflo-u 'iflonum "F64CEILING"))
(targ-op "##fltruncate" (targ-apply-simpflo-u 'flonum  "F64TRUNCATE"))
(targ-op "##ifltruncate"(targ-apply-simpflo-u 'iflonum "F64TRUNCATE"))
(targ-op "##flround"    (targ-apply-simpflo-u 'flonum  "F64ROUND"))
(targ-op "##iflround"   (targ-apply-simpflo-u 'iflonum "F64ROUND"))

(targ-op "##flscalbn"   (targ-apply-flscalbn 'flonum))
(targ-op "##iflscalbn"  (targ-apply-flscalbn 'iflonum))

(targ-op "##flilogb"    (targ-apply-flilogb 'flonum))
(targ-op "##iflilogb"   (targ-apply-flilogb 'iflonum))

(targ-op "##flexp"       (targ-apply-simpflo-u 'flonum  "F64EXP"))
(targ-op "##iflexp"      (targ-apply-simpflo-u 'iflonum "F64EXP"))
(targ-op "##flexpm1"     (targ-apply-simpflo-u 'flonum  "F64EXPM1"))
(targ-op "##iflexpm1"    (targ-apply-simpflo-u 'iflonum "F64EXPM1"))
(targ-op "##fllog"       (targ-apply-simpflo2-u 'flonum  "F64LOG" "F64LOG2"))
(targ-op "##ifllog"      (targ-apply-simpflo2-u 'iflonum "F64LOG" "F64LOG2"))
(targ-op "##fllog1p"     (targ-apply-simpflo-u 'flonum  "F64LOG1P"))
(targ-op "##ifllog1p"    (targ-apply-simpflo-u 'iflonum "F64LOG1P"))
(targ-op "##flsin"       (targ-apply-simpflo-u 'flonum  "F64SIN"))
(targ-op "##iflsin"      (targ-apply-simpflo-u 'iflonum "F64SIN"))
(targ-op "##flcos"       (targ-apply-simpflo-u 'flonum  "F64COS"))
(targ-op "##iflcos"      (targ-apply-simpflo-u 'iflonum "F64COS"))
(targ-op "##fltan"       (targ-apply-simpflo-u 'flonum  "F64TAN"))
(targ-op "##ifltan"      (targ-apply-simpflo-u 'iflonum "F64TAN"))
(targ-op "##flasin"      (targ-apply-simpflo-u 'flonum  "F64ASIN"))
(targ-op "##iflasin"     (targ-apply-simpflo-u 'iflonum "F64ASIN"))
(targ-op "##flacos"      (targ-apply-simpflo-u 'flonum  "F64ACOS"))
(targ-op "##iflacos"     (targ-apply-simpflo-u 'iflonum "F64ACOS"))
(targ-op "##flatan"      (targ-apply-simpflo2-u 'flonum  "F64ATAN" "F64ATAN2"))
(targ-op "##iflatan"     (targ-apply-simpflo2-u 'iflonum "F64ATAN" "F64ATAN2"))
(targ-op "##flsinh"      (targ-apply-simpflo-u 'flonum  "F64SINH"))
(targ-op "##iflsinh"     (targ-apply-simpflo-u 'iflonum "F64SINH"))
(targ-op "##flcosh"      (targ-apply-simpflo-u 'flonum  "F64COSH"))
(targ-op "##iflcosh"     (targ-apply-simpflo-u 'iflonum "F64COSH"))
(targ-op "##fltanh"      (targ-apply-simpflo-u 'flonum  "F64TANH"))
(targ-op "##ifltanh"     (targ-apply-simpflo-u 'iflonum "F64TANH"))
(targ-op "##flasinh"     (targ-apply-simpflo-u 'flonum  "F64ASINH"))
(targ-op "##iflasinh"    (targ-apply-simpflo-u 'iflonum "F64ASINH"))
(targ-op "##flacosh"     (targ-apply-simpflo-u 'flonum  "F64ACOSH"))
(targ-op "##iflacosh"    (targ-apply-simpflo-u 'iflonum "F64ACOSH"))
(targ-op "##flatanh"     (targ-apply-simpflo-u 'flonum  "F64ATANH"))
(targ-op "##iflatanh"    (targ-apply-simpflo-u 'iflonum "F64ATANH"))
(targ-op "##flhypot"     (targ-apply-simpflo-u 'flonum  "F64HYPOT"))
(targ-op "##iflhypot"    (targ-apply-simpflo-u 'iflonum "F64HYPOT"))
(targ-op "##flexpt"      (targ-apply-simpflo-u 'flonum  "F64EXPT"))
(targ-op "##iflexpt"     (targ-apply-simpflo-u 'iflonum "F64EXPT"))
(targ-op "##flsqrt"      (targ-apply-simpflo-u 'flonum  "F64SQRT"))
(targ-op "##iflsqrt"     (targ-apply-simpflo-u 'iflonum "F64SQRT"))
(targ-op "##flsquare"    (targ-apply-simpflo-u 'flonum  "F64SQUARE"))
(targ-op "##iflsquare"   (targ-apply-simpflo-u 'iflonum "F64SQUARE"))
(targ-op "##flcopysign"  (targ-apply-simpflo-u 'flonum  "F64COPYSIGN"))
(targ-op "##iflcopysign" (targ-apply-simpflo-u 'iflonum "F64COPYSIGN"))

(targ-op "##flinteger?"  (targ-ifjump-simp-u 'flonum "F64INTEGERP"))
(targ-op "##iflinteger?" (targ-ifjump-simp-u 'iflonum "F64INTEGERP"))
(targ-op "##flzero?"     (targ-ifjump-simp-u 'flonum "F64ZEROP"))
(targ-op "##iflzero?"    (targ-ifjump-simp-u 'iflonum "F64ZEROP"))
(targ-op "##flpositive?" (targ-ifjump-simp-u 'flonum "F64POSITIVEP"))
(targ-op "##iflpositive?"(targ-ifjump-simp-u 'iflonum "F64POSITIVEP"))
(targ-op "##flnegative?" (targ-ifjump-simp-u 'flonum "F64NEGATIVEP"))
(targ-op "##iflnegative?"(targ-ifjump-simp-u 'iflonum "F64NEGATIVEP"))
(targ-op "##flodd?"      (targ-ifjump-simp-u 'flonum "F64ODDP"))
(targ-op "##iflodd?"     (targ-ifjump-simp-u 'iflonum "F64ODDP"))
(targ-op "##fleven?"     (targ-ifjump-simp-u 'flonum "F64EVENP"))
(targ-op "##ifleven?"    (targ-ifjump-simp-u 'iflonum "F64EVENP"))
(targ-op "##flfinite?"   (targ-ifjump-simp-u 'flonum "F64FINITEP"))
(targ-op "##iflfinite?"  (targ-ifjump-simp-u 'iflonum "F64FINITEP"))
(targ-op "##flinfinite?" (targ-ifjump-simp-u 'flonum "F64INFINITEP"))
(targ-op "##iflinfinite?"(targ-ifjump-simp-u 'iflonum "F64INFINITEP"))
(targ-op "##flnan?"      (targ-ifjump-simp-u 'flonum "F64NANP"))
(targ-op "##iflnan?"     (targ-ifjump-simp-u 'iflonum "F64NANP"))
(targ-op "##fl="         (targ-ifjump-fold-u 'flonum "F64EQ"))
(targ-op "##ifl="        (targ-ifjump-fold-u 'iflonum "F64EQ"))
(targ-op "##fl<"         (targ-ifjump-fold-u 'flonum "F64LT"))
(targ-op "##ifl<"        (targ-ifjump-fold-u 'iflonum "F64LT"))
(targ-op "##fl>"         (targ-ifjump-fold-u 'flonum "F64GT"))
(targ-op "##ifl>"        (targ-ifjump-fold-u 'iflonum "F64GT"))
(targ-op "##fl<="        (targ-ifjump-fold-u 'flonum "F64LE"))
(targ-op "##ifl<="       (targ-ifjump-fold-u 'iflonum "F64LE"))
(targ-op "##fl>="        (targ-ifjump-fold-u 'flonum "F64GE"))
(targ-op "##ifl>="       (targ-ifjump-fold-u 'iflonum "F64GE"))
(targ-op "##fleqv?"      (targ-ifjump-simp-u 'flonum "F64EQV"))
(targ-op "##ifleqv?"     (targ-ifjump-simp-u 'iflonum "F64EQV"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##char=?"           (targ-ifjump-fold-u #f "CHAREQP"))
(targ-op "##char<?"           (targ-ifjump-fold-u #f "CHARLTP"))
(targ-op "##char>?"           (targ-ifjump-fold-u #f "CHARGTP"))
(targ-op "##char<=?"          (targ-ifjump-fold-u #f "CHARLEP"))
(targ-op "##char>=?"          (targ-ifjump-fold-u #f "CHARGEP"))

(if targ-use-c-rts-char-operations
    (begin
      (targ-op "##char-alphabetic?" (targ-ifjump-simp-u #f "CHARALPHABETICP"))
      (targ-op "##char-numeric?"    (targ-ifjump-simp-u #f "CHARNUMERICP"))
      (targ-op "##char-whitespace?" (targ-ifjump-simp-u #f "CHARWHITESPACEP"))
      (targ-op "##char-upper-case?" (targ-ifjump-simp-u #f "CHARUPPERCASEP"))
      (targ-op "##char-lower-case?" (targ-ifjump-simp-u #f "CHARLOWERCASEP"))
      (targ-op "##char-upcase"      (targ-apply-simp-u #f #f #f "CHARUPCASE"))
      (targ-op "##char-downcase"    (targ-apply-simp-u #f #f #f "CHARDOWNCASE"))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##cons"             (targ-apply-cons))
(targ-op "##xcons"            (targ-apply-xcons))
(targ-op "##set-car!"         (targ-apply-simp-u #f #t 1 "SETCAR"))
(targ-op "##set-cdr!"         (targ-apply-simp-u #f #t 1 "SETCDR"))
(targ-op "##car"              (targ-ifjump-apply-u "CAR"))
(targ-op "##cdr"              (targ-ifjump-apply-u "CDR"))
(targ-op "##caar"             (targ-ifjump-apply-u "CAAR"))
(targ-op "##cadr"             (targ-ifjump-apply-u "CADR"))
(targ-op "##cdar"             (targ-ifjump-apply-u "CDAR"))
(targ-op "##cddr"             (targ-ifjump-apply-u "CDDR"))
(targ-op "##caaar"            (targ-ifjump-apply-u "CAAAR"))
(targ-op "##caadr"            (targ-ifjump-apply-u "CAADR"))
(targ-op "##cadar"            (targ-ifjump-apply-u "CADAR"))
(targ-op "##caddr"            (targ-ifjump-apply-u "CADDR"))
(targ-op "##cdaar"            (targ-ifjump-apply-u "CDAAR"))
(targ-op "##cdadr"            (targ-ifjump-apply-u "CDADR"))
(targ-op "##cddar"            (targ-ifjump-apply-u "CDDAR"))
(targ-op "##cdddr"            (targ-ifjump-apply-u "CDDDR"))
(targ-op "##caaaar"           (targ-ifjump-apply-u "CAAAAR"))
(targ-op "##caaadr"           (targ-ifjump-apply-u "CAAADR"))
(targ-op "##caadar"           (targ-ifjump-apply-u "CAADAR"))
(targ-op "##caaddr"           (targ-ifjump-apply-u "CAADDR"))
(targ-op "##cadaar"           (targ-ifjump-apply-u "CADAAR"))
(targ-op "##cadadr"           (targ-ifjump-apply-u "CADADR"))
(targ-op "##caddar"           (targ-ifjump-apply-u "CADDAR"))
(targ-op "##cadddr"           (targ-ifjump-apply-u "CADDDR"))
(targ-op "##cdaaar"           (targ-ifjump-apply-u "CDAAAR"))
(targ-op "##cdaadr"           (targ-ifjump-apply-u "CDAADR"))
(targ-op "##cdadar"           (targ-ifjump-apply-u "CDADAR"))
(targ-op "##cdaddr"           (targ-ifjump-apply-u "CDADDR"))
(targ-op "##cddaar"           (targ-ifjump-apply-u "CDDAAR"))
(targ-op "##cddadr"           (targ-ifjump-apply-u "CDDADR"))
(targ-op "##cdddar"           (targ-ifjump-apply-u "CDDDAR"))
(targ-op "##cddddr"           (targ-ifjump-apply-u "CDDDDR"))

(targ-op "##list"             (targ-apply-list))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##quasi-list"       (targ-apply-list))
(targ-op "##quasi-cons"       (targ-apply-cons))
(targ-op "##quasi-vector"     (targ-apply-vector-s 'vector))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##box"              (targ-apply-box))
(targ-op "##unbox"            (targ-ifjump-apply-u "UNBOX"))
(targ-op "##set-box!"         (targ-apply-simp-u #f #t 1 "SETBOX"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##make-will"          (targ-apply-make-will))
(targ-op "##will-testator"      (targ-ifjump-apply-u "WILLTESTATOR"))
(targ-op "##will-testator-set!" (targ-apply-simp-u #f #t 1 "WILLTESTATORSET"))
(targ-op "##will-action"        (targ-ifjump-apply-u "WILLACTION"))
(targ-op "##will-action-set!"   (targ-apply-simp-u #f #t 1 "WILLACTIONSET"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##foreign-tags"       (targ-ifjump-apply-u "FOREIGNTAGS"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##gc-hash-table-ref"     (targ-apply-simp-u #f #f #f "GCHASHTABLEREF"))
(targ-op "##gc-hash-table-set!"    (targ-apply-simp-u #f #f 0 "GCHASHTABLESET")) ;;TODO: what should be ssb-space?
(targ-op "##gc-hash-table-union!"  (targ-apply-simp-u #f #f 0 "GCHASHTABLEUNION")) ;;TODO: what should be ssb-space?
(targ-op "##gc-hash-table-find!"   (targ-apply-simp-u #f #f 0 "GCHASHTABLEFIND")) ;;TODO: what should be ssb-space?
(targ-op "##gc-hash-table-rehash!" (targ-apply-simp-u #f #f 0 "GCHASHTABLEREHASH")) ;;TODO

(targ-op "##gc-hash-table-length"     (targ-apply-simp-u #f #f #f "GCHASHTABLELENGTH"))
(targ-op "##gc-hash-table-field-ref"  (targ-apply-simp-u #f #f #f "GCHASHTABLEFIELDREF"))
(targ-op "##gc-hash-table-field-set!" (targ-apply-simp-u #f #t 0 "GCHASHTABLEFIELDSET"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##values"           (targ-apply-vector-s 'values))
(targ-op "##values-length"    (targ-apply-simp-u #f #f #f "VALUESLENGTH"))
(targ-op "##values-ref"       (targ-apply-simp-u #f #f #f "VALUESREF"))
(targ-op "##values-set!"      (targ-apply-simp-u #f #t #f "VALUESSET"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##string"           (targ-apply-vector-u 'string))
(targ-op "##make-string-small"      (targ-apply-small-alloc-u 'string "MAKESTRINGSMALL"))
(targ-op "##substring-small"        (targ-apply-small-alloc-u 'string "SUBSTRINGSMALL"))
(targ-op "##string-copy-small"      (targ-apply-small-alloc-u 'string "STRINGCOPYSMALL"))
(targ-op "##string-set-small"       (targ-apply-small-alloc-u 'string "STRINGUPDATESMALL"))
(targ-op "##string-insert-small"    (targ-apply-small-alloc-u 'string "STRINGINSERTSMALL"))
(targ-op "##string-delete-small"    (targ-apply-small-alloc-u 'string "STRINGDELETESMALL"))
(targ-op "##string-length"    (targ-apply-simp-u #f #f #f "STRINGLENGTH"))
(targ-op "##string-ref"       (targ-apply-simp-u #f #f #f "STRINGREF"))
(targ-op "##string-set!"      (targ-apply-simp-u #f #t #f "STRINGSET"))
(targ-op "##string-shrink!"   (targ-apply-simp-u #f #t #f "STRINGSHRINK"))
(targ-op "##string-in-bounds?"(targ-ifjump-simp-u #f "STRINGINBOUNDSP"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##vector"           (targ-apply-vector-s 'vector))
(targ-op "##make-vector-small"      (targ-apply-small-alloc-u 'vector "MAKEVECTORSMALL"))
(targ-op "##subvector-small"        (targ-apply-small-alloc-u 'vector "SUBVECTORSMALL"))
(targ-op "##vector-copy-small"      (targ-apply-small-alloc-u 'vector "VECTORCOPYSMALL"))
(targ-op "##vector-set-small"       (targ-apply-small-alloc-u 'vector "VECTORUPDATESMALL"))
(targ-op "##vector-insert-small"    (targ-apply-small-alloc-u 'vector "VECTORINSERTSMALL"))
(targ-op "##vector-delete-small"    (targ-apply-small-alloc-u 'vector "VECTORDELETESMALL"))
(targ-op "##vector-length"    (targ-apply-simp-u #f #f #f "VECTORLENGTH"))
(targ-op "##vector-ref"       (targ-ifjump-apply-u "VECTORREF"))
(targ-op "##vector-set!"      (targ-apply-simp-u #f #t 1 "VECTORSET"))
(targ-op "##vector-shrink!"   (targ-apply-simp-u #f #t #f "VECTORSHRINK"))
(targ-op "##vector-cas!"      (targ-apply-simp-u #f 'expr 1 "VECTORCAS"))
(targ-op "##vector-in-bounds?"(targ-ifjump-simp-u #f "VECTORINBOUNDSP"))

(targ-op
 "##vector-inc!"
 (targ-setup-inlinable-proc
  #f ;; proc-safe?
  'expr ;; side-effects?
  #f ;; flo-result?
  (lambda (opnds sn)
    (let* ((arg1 (targ-opnd (car opnds)))
           (arg2 (targ-opnd (cadr opnds)))
           (arg3 (targ-opnd (if (= (length opnds) 3)
                                (caddr opnds)
                                (make-obj 1)))))
      (list "VECTORINC" arg1 arg2 arg3)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##s8vector"         (targ-apply-vector-u 's8vector))
(targ-op "##make-s8vector-small"    (targ-apply-small-alloc-u 's8vector "MAKES8VECTORSMALL"))
(targ-op "##subs8vector-small"      (targ-apply-small-alloc-u 's8vector "SUBS8VECTORSMALL"))
(targ-op "##s8vector-copy-small"    (targ-apply-small-alloc-u 's8vector "S8VECTORCOPYSMALL"))
(targ-op "##s8vector-set-small"     (targ-apply-small-alloc-u 's8vector "S8VECTORUPDATESMALL"))
(targ-op "##s8vector-insert-small"  (targ-apply-small-alloc-u 's8vector "S8VECTORINSERTSMALL"))
(targ-op "##s8vector-delete-small"  (targ-apply-small-alloc-u 's8vector "S8VECTORDELETESMALL"))
(targ-op "##s8vector-length"  (targ-apply-simp-u #f #f #f "S8VECTORLENGTH"))
(targ-op "##s8vector-ref"     (targ-apply-simp-u #f #f #f "S8VECTORREF"))
(targ-op "##s8vector-set!"    (targ-apply-simp-u #f #t #f "S8VECTORSET"))
(targ-op "##s8vector-shrink!" (targ-apply-simp-u #f #t #f "S8VECTORSHRINK"))
(targ-op "##s8vector-in-bounds?"(targ-ifjump-simp-u #f "S8VECTORINBOUNDSP"))

(targ-op "##u8vector"         (targ-apply-vector-u 'u8vector))
(targ-op "##make-u8vector-small"    (targ-apply-small-alloc-u 'u8vector "MAKEU8VECTORSMALL"))
(targ-op "##subu8vector-small"      (targ-apply-small-alloc-u 'u8vector "SUBU8VECTORSMALL"))
(targ-op "##u8vector-copy-small"    (targ-apply-small-alloc-u 'u8vector "U8VECTORCOPYSMALL"))
(targ-op "##u8vector-set-small"     (targ-apply-small-alloc-u 'u8vector "U8VECTORUPDATESMALL"))
(targ-op "##u8vector-insert-small"  (targ-apply-small-alloc-u 'u8vector "U8VECTORINSERTSMALL"))
(targ-op "##u8vector-delete-small"  (targ-apply-small-alloc-u 'u8vector "U8VECTORDELETESMALL"))
(targ-op "##u8vector-length"  (targ-apply-simp-u #f #f #f "U8VECTORLENGTH"))
(targ-op "##u8vector-ref"     (targ-apply-simp-u #f #f #f "U8VECTORREF"))
(targ-op "##u8vector-set!"    (targ-apply-simp-u #f #t #f "U8VECTORSET"))
(targ-op "##u8vector-shrink!" (targ-apply-simp-u #f #t #f "U8VECTORSHRINK"))
(targ-op "##u8vector-in-bounds?"(targ-ifjump-simp-u #f "U8VECTORINBOUNDSP"))

(targ-op "##s16vector"        (targ-apply-vector-u 's16vector))
(targ-op "##make-s16vector-small"   (targ-apply-small-alloc-u 's16vector "MAKES16VECTORSMALL"))
(targ-op "##subs16vector-small"     (targ-apply-small-alloc-u 's16vector "SUBS16VECTORSMALL"))
(targ-op "##s16vector-copy-small"   (targ-apply-small-alloc-u 's16vector "S16VECTORCOPYSMALL"))
(targ-op "##s16vector-set-small"    (targ-apply-small-alloc-u 's16vector "S16VECTORUPDATESMALL"))
(targ-op "##s16vector-insert-small" (targ-apply-small-alloc-u 's16vector "S16VECTORINSERTSMALL"))
(targ-op "##s16vector-delete-small" (targ-apply-small-alloc-u 's16vector "S16VECTORDELETESMALL"))
(targ-op "##s16vector-length" (targ-apply-simp-u #f #f #f "S16VECTORLENGTH"))
(targ-op "##s16vector-ref"    (targ-apply-simp-u #f #f #f "S16VECTORREF"))
(targ-op "##s16vector-set!"   (targ-apply-simp-u #f #t #f "S16VECTORSET"))
(targ-op "##s16vector-shrink!"(targ-apply-simp-u #f #t #f "S16VECTORSHRINK"))
(targ-op "##s16vector-in-bounds?"(targ-ifjump-simp-u #f "S16VECTORINBOUNDSP"))

(targ-op "##u16vector"        (targ-apply-vector-u 'u16vector))
(targ-op "##make-u16vector-small"   (targ-apply-small-alloc-u 'u16vector "MAKEU16VECTORSMALL"))
(targ-op "##subu16vector-small"     (targ-apply-small-alloc-u 'u16vector "SUBU16VECTORSMALL"))
(targ-op "##u16vector-copy-small"   (targ-apply-small-alloc-u 'u16vector "U16VECTORCOPYSMALL"))
(targ-op "##u16vector-set-small"    (targ-apply-small-alloc-u 'u16vector "U16VECTORUPDATESMALL"))
(targ-op "##u16vector-insert-small" (targ-apply-small-alloc-u 'u16vector "U16VECTORINSERTSMALL"))
(targ-op "##u16vector-delete-small" (targ-apply-small-alloc-u 'u16vector "U16VECTORDELETESMALL"))
(targ-op "##u16vector-length" (targ-apply-simp-u #f #f #f "U16VECTORLENGTH"))
(targ-op "##u16vector-ref"    (targ-apply-simp-u #f #f #f "U16VECTORREF"))
(targ-op "##u16vector-set!"   (targ-apply-simp-u #f #t #f "U16VECTORSET"))
(targ-op "##u16vector-shrink!"(targ-apply-simp-u #f #t #f "U16VECTORSHRINK"))
(targ-op "##u16vector-in-bounds?"(targ-ifjump-simp-u #f "U16VECTORINBOUNDSP"))

(targ-op "##s32vector"        (targ-apply-vector-u 's32vector))
(targ-op "##make-s32vector-small"   (targ-apply-small-alloc-u 's32vector "MAKES32VECTORSMALL"))
(targ-op "##subs32vector-small"     (targ-apply-small-alloc-u 's32vector "SUBS32VECTORSMALL"))
(targ-op "##s32vector-copy-small"   (targ-apply-small-alloc-u 's32vector "S32VECTORCOPYSMALL"))
(targ-op "##s32vector-set-small"    (targ-apply-small-alloc-u 's32vector "S32VECTORUPDATESMALL"))
(targ-op "##s32vector-insert-small" (targ-apply-small-alloc-u 's32vector "S32VECTORINSERTSMALL"))
(targ-op "##s32vector-delete-small" (targ-apply-small-alloc-u 's32vector "S32VECTORDELETESMALL"))
(targ-op "##s32vector-length" (targ-apply-simp-u #f #f #f "S32VECTORLENGTH"))
(targ-op "##s32vector-ref"    (targ-apply-simpbig-u "S32VECTORREF"))
(targ-op "##s32vector-ref-fixnum"   (targ-apply-simp-u #f #f #f "S32VECTORREFFIX"))
(targ-op "##s32vector-set!"   (targ-apply-simp-u #f #t #f "S32VECTORSET"))
(targ-op "##s32vector-set!-fixnum"  (targ-apply-simp-u #f #t #f "S32VECTORSETFIX"))
(targ-op "##s32vector-shrink!"(targ-apply-simp-u #f #t #f "S32VECTORSHRINK"))
(targ-op "##s32vector-in-bounds?"(targ-ifjump-simp-u #f "S32VECTORINBOUNDSP"))

(targ-op "##u32vector"        (targ-apply-vector-u 'u32vector))
(targ-op "##make-u32vector-small"   (targ-apply-small-alloc-u 'u32vector "MAKEU32VECTORSMALL"))
(targ-op "##subu32vector-small"     (targ-apply-small-alloc-u 'u32vector "SUBU32VECTORSMALL"))
(targ-op "##u32vector-copy-small"   (targ-apply-small-alloc-u 'u32vector "U32VECTORCOPYSMALL"))
(targ-op "##u32vector-set-small"    (targ-apply-small-alloc-u 'u32vector "U32VECTORUPDATESMALL"))
(targ-op "##u32vector-insert-small" (targ-apply-small-alloc-u 'u32vector "U32VECTORINSERTSMALL"))
(targ-op "##u32vector-delete-small" (targ-apply-small-alloc-u 'u32vector "U32VECTORDELETESMALL"))
(targ-op "##u32vector-length" (targ-apply-simp-u #f #f #f "U32VECTORLENGTH"))
(targ-op "##u32vector-ref"    (targ-apply-simpbig-u "U32VECTORREF"))
(targ-op "##u32vector-ref-fixnum"   (targ-apply-simp-u #f #f #f "U32VECTORREFFIX"))
(targ-op "##u32vector-set!"         (targ-apply-simp-u #f #t #f "U32VECTORSET"))
(targ-op "##u32vector-set!-fixnum"  (targ-apply-simp-u #f #t #f "U32VECTORSETFIX"))
(targ-op "##u32vector-shrink!"(targ-apply-simp-u #f #t #f "U32VECTORSHRINK"))
(targ-op "##u32vector-in-bounds?"(targ-ifjump-simp-u #f "U32VECTORINBOUNDSP"))

(targ-op "##s64vector"        (targ-apply-vector-u 's64vector))
(targ-op "##make-s64vector-small"   (targ-apply-small-alloc-u 's64vector "MAKES64VECTORSMALL"))
(targ-op "##subs64vector-small"     (targ-apply-small-alloc-u 's64vector "SUBS64VECTORSMALL"))
(targ-op "##s64vector-copy-small"   (targ-apply-small-alloc-u 's64vector "S64VECTORCOPYSMALL"))
(targ-op "##s64vector-set-small"    (targ-apply-small-alloc-u 's64vector "S64VECTORUPDATESMALL"))
(targ-op "##s64vector-insert-small" (targ-apply-small-alloc-u 's64vector "S64VECTORINSERTSMALL"))
(targ-op "##s64vector-delete-small" (targ-apply-small-alloc-u 's64vector "S64VECTORDELETESMALL"))
(targ-op "##s64vector-length" (targ-apply-simp-u #f #f #f "S64VECTORLENGTH"))
(targ-op "##s64vector-ref"    (targ-apply-simpbig-u "S64VECTORREF"))
(targ-op "##s64vector-ref-fixnum" (targ-apply-simp-u #f #f #f "S64VECTORREFFIX"))
(targ-op "##s64vector-set!"         (targ-apply-simp-u #f #t #f "S64VECTORSET"))
(targ-op "##s64vector-set!-fixnum"  (targ-apply-simp-u #f #t #f "S64VECTORSETFIX"))
(targ-op "##s64vector-shrink!"(targ-apply-simp-u #f #t #f "S64VECTORSHRINK"))
(targ-op "##s64vector-in-bounds?"(targ-ifjump-simp-u #f "S64VECTORINBOUNDSP"))

(targ-op "##u64vector"        (targ-apply-vector-u 'u64vector))
(targ-op "##make-u64vector-small"   (targ-apply-small-alloc-u 'u64vector "MAKEU64VECTORSMALL"))
(targ-op "##subu64vector-small"     (targ-apply-small-alloc-u 'u64vector "SUBU64VECTORSMALL"))
(targ-op "##u64vector-copy-small"   (targ-apply-small-alloc-u 'u64vector "U64VECTORCOPYSMALL"))
(targ-op "##u64vector-set-small"    (targ-apply-small-alloc-u 'u64vector "U64VECTORUPDATESMALL"))
(targ-op "##u64vector-insert-small" (targ-apply-small-alloc-u 'u64vector "U64VECTORINSERTSMALL"))
(targ-op "##u64vector-delete-small" (targ-apply-small-alloc-u 'u64vector "U64VECTORDELETESMALL"))
(targ-op "##u64vector-length" (targ-apply-simp-u #f #f #f "U64VECTORLENGTH"))
(targ-op "##u64vector-ref"    (targ-apply-simpbig-u "U64VECTORREF"))
(targ-op "##u64vector-ref-fixnum" (targ-apply-simp-u #f #f #f "U64VECTORREFFIX"))
(targ-op "##u64vector-set!"         (targ-apply-simp-u #f #t #f "U64VECTORSET"))
(targ-op "##u64vector-set!-fixnum"  (targ-apply-simp-u #f #t #f "U64VECTORSETFIX"))
(targ-op "##u64vector-shrink!"(targ-apply-simp-u #f #t #f "U64VECTORSHRINK"))
(targ-op "##u64vector-in-bounds?"(targ-ifjump-simp-u #f "U64VECTORINBOUNDSP"))

(targ-op "##f32vector"        (targ-apply-vector-u 'f32vector))
(targ-op "##make-f32vector-small"   (targ-apply-small-alloc-u 'f32vector "MAKEF32VECTORSMALL"))
(targ-op "##subf32vector-small"     (targ-apply-small-alloc-u 'f32vector "SUBF32VECTORSMALL"))
(targ-op "##f32vector-copy-small"   (targ-apply-small-alloc-u 'f32vector "F32VECTORCOPYSMALL"))
(targ-op "##f32vector-set-small"    (targ-apply-small-alloc-u 'f32vector "F32VECTORUPDATESMALL"))
(targ-op "##f32vector-insert-small" (targ-apply-small-alloc-u 'f32vector "F32VECTORINSERTSMALL"))
(targ-op "##f32vector-delete-small" (targ-apply-small-alloc-u 'f32vector "F32VECTORDELETESMALL"))
(targ-op "##f32vector-length" (targ-apply-simp-u #f #f #f "F32VECTORLENGTH"))
(targ-op "##f32vector-ref"    (targ-apply-simpflo-u #f "F32VECTORREF"))
(targ-op "##f32vector-set!"   (targ-apply-simpflo3-u "F32VECTORSET"))
(targ-op "##f32vector-shrink!"(targ-apply-simp-u #f #t #f "F32VECTORSHRINK"))
(targ-op "##f32vector-in-bounds?"(targ-ifjump-simp-u #f "F32VECTORINBOUNDSP"))

(targ-op "##f64vector"        (targ-apply-vector-u 'f64vector))
(targ-op "##make-f64vector-small"   (targ-apply-small-alloc-u 'f64vector "MAKEF64VECTORSMALL"))
(targ-op "##subf64vector-small"     (targ-apply-small-alloc-u 'f64vector "SUBF64VECTORSMALL"))
(targ-op "##f64vector-copy-small"   (targ-apply-small-alloc-u 'f64vector "F64VECTORCOPYSMALL"))
(targ-op "##f64vector-set-small"    (targ-apply-small-alloc-u 'f64vector "F64VECTORUPDATESMALL"))
(targ-op "##f64vector-insert-small" (targ-apply-small-alloc-u 'f64vector "F64VECTORINSERTSMALL"))
(targ-op "##f64vector-delete-small" (targ-apply-small-alloc-u 'f64vector "F64VECTORDELETESMALL"))
(targ-op "##f64vector-length" (targ-apply-simp-u #f #f #f "F64VECTORLENGTH"))
(targ-op "##f64vector-ref"    (targ-apply-simpflo-u #f "F64VECTORREF"))
(targ-op "##f64vector-set!"   (targ-apply-simpflo3-u "F64VECTORSET"))
(targ-op "##f64vector-shrink!"(targ-apply-simp-u #f #t #f "F64VECTORSHRINK"))
(targ-op "##f64vector-in-bounds?"(targ-ifjump-simp-u #f "F64VECTORINBOUNDSP"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##bignum.negative?"        (targ-ifjump-simp-u #f "BIGNEGATIVEP"))
(targ-op "##bignum.adigit-length"    (targ-apply-simp-u #f #f #f "BIGALENGTH"))
(targ-op "##bignum.adigit-inc!"      (targ-apply-simp-u #f 'expr #f "BIGAINC"))
(targ-op "##bignum.adigit-dec!"      (targ-apply-simp-u #f 'expr #f "BIGADEC"))
(targ-op "##bignum.adigit-add!"      (targ-apply-simp-u #f 'expr #f "BIGAADD"))
(targ-op "##bignum.adigit-sub!"      (targ-apply-simp-u #f 'expr #f "BIGASUB"))
(targ-op "##bignum.mdigit-length"    (targ-apply-simp-u #f #f #f "BIGMLENGTH"))
(targ-op "##bignum.mdigit-ref"       (targ-apply-simp-u #f #f #f "BIGMREF"))
(targ-op "##bignum.mdigit-set!"      (targ-apply-simp-u #f #t #f "BIGMSET"))
(targ-op "##bignum.mdigit-mul!"      (targ-apply-simp-u #f 'expr #f "BIGMMUL"))
(targ-op "##bignum.mdigit-div!"      (targ-apply-simp-u #f 'expr #f "BIGMDIV"))
(targ-op "##bignum.mdigit-quotient"  (targ-apply-simp-u #f #f #f "BIGMQUO"))
(targ-op "##bignum.mdigit-remainder" (targ-apply-simp-u #f #f #f "BIGMREM"))
(targ-op "##bignum.mdigit-test?"     (targ-ifjump-simp-u #f "BIGMTESTP"))

(targ-op "##bignum.adigit-ones?"     (targ-ifjump-simp-u #f "BIGAONESP"))
(targ-op "##bignum.adigit-="         (targ-ifjump-simp-u #f "BIGAEQP"))
(targ-op "##bignum.adigit-<"         (targ-ifjump-simp-u #f "BIGALESSP"))
(targ-op "##bignum.adigit-zero?"     (targ-ifjump-simp-u #f "BIGAZEROP"))
(targ-op "##bignum.adigit-negative?" (targ-ifjump-simp-u #f "BIGANEGATIVEP"))
(targ-op "##fixnum->bignum"          (targ-apply-simpbig-u "BIGFROMFIX"))
(targ-op "##bignum.adigit-shrink!"   (targ-apply-simp-u #f #t #f "BIGASHRINK"))
(targ-op "##bignum.adigit-copy!"     (targ-apply-simp-u #f #t #f "BIGACOPY"))
(targ-op "##bignum.adigit-cat!"      (targ-apply-simp-u #f #t #f "BIGACAT"))
(targ-op "##bignum.adigit-bitwise-and!"  (targ-apply-simp-u #f #t #f "BIGAAND"))
(targ-op "##bignum.adigit-bitwise-andc1!"(targ-apply-simp-u #f #t #f "BIGAANDC1"))
(targ-op "##bignum.adigit-bitwise-andc2!"(targ-apply-simp-u #f #t #f "BIGAANDC2"))
(targ-op "##bignum.adigit-bitwise-eqv!"  (targ-apply-simp-u #f #t #f "BIGAEQV"))
(targ-op "##bignum.adigit-bitwise-ior!"  (targ-apply-simp-u #f #t #f "BIGAIOR"))
(targ-op "##bignum.adigit-bitwise-nand!" (targ-apply-simp-u #f #t #f "BIGANAND"))
(targ-op "##bignum.adigit-bitwise-nor!"  (targ-apply-simp-u #f #t #f "BIGANOR"))
(targ-op "##bignum.adigit-bitwise-not!"  (targ-apply-simp-u #f #t #f "BIGANOT"))
(targ-op "##bignum.adigit-bitwise-orc1!" (targ-apply-simp-u #f #t #f "BIGAORC1"))
(targ-op "##bignum.adigit-bitwise-orc2!" (targ-apply-simp-u #f #t #f "BIGAORC2"))
(targ-op "##bignum.adigit-bitwise-xor!"  (targ-apply-simp-u #f #t #f "BIGAXOR"))

(targ-op "##bignum.fdigit-length"    (targ-apply-simp-u #f #f #f "BIGFLENGTH"))
(targ-op "##bignum.fdigit-ref"       (targ-apply-simp-u #f #f #f "BIGFREF"))
(targ-op "##bignum.fdigit-set!"      (targ-apply-simp-u #f #t #f "BIGFSET"))

(targ-op "##bignum.adigit-width" (targ-apply-simp-s #f #f #f "BIG_ADIGIT_WIDTH"))
(targ-op "##bignum.mdigit-width" (targ-apply-simp-s #f #f #f "BIG_MDIGIT_WIDTH"))
(targ-op "##bignum.fdigit-width" (targ-apply-simp-s #f #f #f "BIG_FDIGIT_WIDTH"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##ratnum-make"        (targ-apply-ratnum-make))
(targ-op "##ratnum-numerator"   (targ-ifjump-apply-u "RATNUMNUMERATOR"))
(targ-op "##ratnum-denominator" (targ-ifjump-apply-u "RATNUMDENOMINATOR"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##cpxnum-make"        (targ-apply-cpxnum-make))
(targ-op "##cpxnum-real"        (targ-ifjump-apply-u "CPXNUMREAL"))
(targ-op "##cpxnum-imag"        (targ-ifjump-apply-u "CPXNUMIMAG"))
(targ-op "##real-part"          (targ-ifjump-apply-u "REALPART"))
(targ-op "##imag-part"          (targ-ifjump-apply-u "IMAGPART"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##make-uninterned-symbol" (targ-apply-make-symbol))
(targ-op "##symbol-name"        (targ-ifjump-apply-u "SYMBOLNAME"))
(targ-op "##symbol-name-set!"   (targ-apply-simp-u #f #t 1 "SYMBOLNAMESET"))
(targ-op "##symbol-hash"        (targ-ifjump-apply-u "SYMBOLHASH"))
(targ-op "##symbol-hash-set!"   (targ-apply-simp-u #f #t 1 "SYMBOLHASHSET"))
(targ-op "##symbol-interned?"   (targ-ifjump-apply-u "SYMBOLINTERNEDP"))
(targ-op "##symbol->string?"    (targ-apply-ifjump #f #f "SYMBOL2STRINGP" #f))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##make-uninterned-keyword" (targ-apply-make-keyword))
(targ-op "##keyword-name"       (targ-ifjump-apply-u "KEYWORDNAME"))
(targ-op "##keyword-name-set!"  (targ-apply-simp-u #f #t 1 "KEYWORDNAMESET"))
(targ-op "##keyword-hash"       (targ-ifjump-apply-u "KEYWORDHASH"))
(targ-op "##keyword-hash-set!"  (targ-apply-simp-u #f #t 1 "KEYWORDHASHSET"))
(targ-op "##keyword-interned?"  (targ-ifjump-apply-u "KEYWORDINTERNEDP"))
(targ-op "##keyword->string?"   (targ-apply-ifjump #f #f "KEYWORD2STRINGP" #f))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##structure-direct-instance-of?"
         (targ-ifjump-simp-s #f "STRUCTUREDIOP"))
(targ-op "##structure-length"
         (targ-apply-simp-u #f #f #f "STRUCTURELENGTH"))
(targ-op "##structure-type"
         (targ-ifjump-apply-u "STRUCTURETYPE"))
(targ-op "##structure-type-set!"
         (targ-apply-simp-u #f #t 1 "STRUCTURETYPESET"))
(targ-op "##structure"
         (targ-apply-vector-u 'structure))
(targ-op "##unchecked-structure-ref"
         (targ-ifjump-apply-u "UNCHECKEDSTRUCTUREREF"))
(targ-op "##unchecked-structure-set!"
         (targ-apply-simp-u #f #t 1 "UNCHECKEDSTRUCTURESET"))
(targ-op "##unchecked-structure-cas!"
         (targ-apply-simp-u #f 'expr 1 "UNCHECKEDSTRUCTURECAS"))

(targ-op "##type-id"          (targ-apply-simp-u #f #f #f "TYPEID"))
(targ-op "##type-name"        (targ-apply-simp-u #f #f #f "TYPENAME"))
(targ-op "##type-flags"       (targ-apply-simp-u #f #f #f "TYPEFLAGS"))
(targ-op "##type-super"       (targ-apply-simp-u #f #f #f "TYPESUPER"))
(targ-op "##type-fields"      (targ-apply-simp-u #f #f #f "TYPEFIELDS"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##closure-length"   (targ-apply-simp-u #f #f #f "CLOSURELENGTH"))
(targ-op "##closure-code"     (targ-apply-simp-u #f #f #f "CLOSURECODE"))
(targ-op "##closure-ref"      (targ-apply-simp-u #f #f #f "CLOSUREREF"))
(targ-op "##closure-set!"     (targ-apply-simp-u #f #t 1 "CLOSURESET"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##global-var-ref"
         (targ-apply-simp-u #f #f #f "GLOBALVARREF"))
(targ-op "##global-var-primitive-ref"
         (targ-apply-simp-u #f #f #f "GLOBALVARPRIMREF"))
(targ-op "##global-var-set!"
         (targ-apply-simp-u #f #t #f "GLOBALVARSET")) ;;TODO: should ssb-space be #f?
(targ-op "##global-var-primitive-set!"
         (targ-apply-simp-u #f #t #f "GLOBALVARPRIMSET")) ;;TODO: should ssb-space be #f?

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##make-delay-promise" (targ-apply-make-delay-promise))
(targ-op "##promise-state"      (targ-ifjump-apply-u "PROMISESTATE"))
(targ-op "##promise-state-set!" (targ-apply-simp-u #f #t 1 "PROMISESTATESET"))

(targ-op "##force"            (targ-apply-force))
(targ-op "##void"             (targ-apply-simp-s #f #f #f "VOID"))
(targ-op "##eof-object"       (targ-apply-simp-s #f #f #f "EOF"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##identity"         (targ-apply-first-argument))
(targ-op "##first-argument"   (targ-apply-first-argument))
(targ-op "##check-heap-limit" (targ-apply-check-heap-limit))
(targ-op "##poll-point"       (targ-apply-poll-point))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op "##current-thread"   (targ-apply-simp-s #f #f #f "CURRENTTHREAD"))
(targ-op "##current-processor" (targ-apply-simp-s #f #f #f "CURRENTPROCESSOR"))
(targ-op "##current-processor-id" (targ-apply-simp-s #f #f #f "CURRENTPROCESSORID"))
(targ-op "##processor"        (targ-apply-simp-s #f #f #f "PROCESSOR"))
(targ-op "##current-vm"       (targ-apply-simp-s #f #f #f "CURRENTVM"))

(targ-op "##primitive-lock!"    (targ-apply-simp-u #f #t 0 "PRIMITIVELOCK"))
(targ-op "##primitive-trylock!" (targ-ifjump-simp-u #f "PRIMITIVETRYLOCK"))
(targ-op "##primitive-unlock!"  (targ-apply-simp-u #f #t 0 "PRIMITIVEUNLOCK"))

(targ-op "##cpu-cycle-count-start" (targ-apply-cpu-cycle-count #t))
(targ-op "##cpu-cycle-count-end"   (targ-apply-cpu-cycle-count #f))

(targ-op "##object-before?"   (targ-ifjump-simp-s #f "OBJECTBEFOREP"))

(targ-op "##peek-char0?"
         (targ-setup-inlinable-proc-io-fast-path #t "PEEKCHAR0P"))
(targ-op "##peek-char1?"
         (targ-setup-inlinable-proc-io-fast-path #t "PEEKCHAR1P"))

(targ-op "##read-char0?"
         (targ-setup-inlinable-proc-io-fast-path #t "READCHAR0P"))
(targ-op "##read-char1?"
         (targ-setup-inlinable-proc-io-fast-path #t "READCHAR1P"))

(targ-op "##write-char1?"
         (targ-setup-inlinable-proc-io-fast-path #t "WRITECHAR1P"))
(targ-op "##write-char2?"
         (targ-setup-inlinable-proc-io-fast-path #t "WRITECHAR2P"))

(targ-op "##char-input-port?-cached"
         (targ-ifjump-simp-s #f "CHARINPUTPORTPCACHED"))

(targ-op "##char-output-port?-cached"
         (targ-ifjump-simp-s #f "CHAROUTPUTPORTPCACHED"))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(targ-op
  "##c-code"
  (lambda (prim)
    (proc-obj-inlinable?-set! prim (lambda (env) #t))
    (proc-obj-inline-set!
      prim
      (lambda (opnds loc sn)
        (targ-use-all-res)
        (let ((n (length opnds)))
          (if (= n 0)
            (compiler-error
              "\"##c-code\" needs at least one argument")
            (let ((code (car opnds))
                  (args (map (lambda (opnd) (targ-opnd opnd))
                             (cdr opnds))))
              (if (and (obj? code)
                       (string? (obj-val code)))
                (let loop ((i (- n 1))
                           (rev-args (reverse args))
                           (lst1 (list "{ " c-id-prefix "SCMOBJ "
                                       c-id-prefix "RESULT;"
                                       #\newline
                                       (obj-val code)
                                       #\newline))
                           (lst2 (list #\newline
                                       "}")))
                  (if (null? rev-args)
                    (begin
                      (targ-record-kernel-role (obj-val code))
                      (targ-emit (cons 'opaque-c lst1))
                      (if loc
                        (targ-emit (targ-loc loc '("RESULT"))))
                      (targ-emit (cons 'opaque-c (reverse lst2))))
                    (let ((arg (car rev-args)))
                      (loop (- i 1)
                            (cdr rev-args)
                            (append
                              (list "#define " c-id-prefix "ARG" i " " arg
                                    #\newline)
                              lst1)
                            (append
                              (list #\newline
                                    i "ARG" c-id-prefix "#undef ")
                              lst2)))))
                (compiler-error
                  "Argument 1 of \"##c-code\" must be a string constant")))))))))

)

(targ-setup-inlinable)

;;;----------------------------------------------------------------------------

;; Table of jump-inlinable operations (for 'jump' GVM instructions)

(define (targ-setup-jump-inlinable)

(targ-jump-inline "##thread-save!"
  (lambda (nb-args poll? safe?)
    (and (< 0 nb-args)
         (< nb-args 5)
         (let ((fs (frame-size targ-proc-exit-frame)))
           (targ-end-of-block-checks poll? fs)
           (targ-emit (targ-adjust-stack fs))
           (targ-finish-write-group)
           (targ-emit-jump-inline "THREAD_SAVE" safe? nb-args)
           (targ-rd-fp)
           (targ-wr-fp)
           (targ-rd-reg 0)
           (targ-wr-reg 0)
           (targ-wr-reg (+ (targ-nb-arg-regs) 1))
           #t))))

(targ-jump-inline "##thread-restore!"
  (lambda (nb-args poll? safe?)
    (and (< 1 nb-args)
         (< nb-args 6)
         (let ((fs (frame-size targ-proc-exit-frame)))
           (targ-end-of-block-checks poll? fs)
           (targ-emit (targ-adjust-stack fs))
           (targ-finish-write-group)
           (targ-emit-jump-inline "THREAD_RESTORE" safe? nb-args)
           (targ-rd-fp)
           (targ-wr-fp)
           (targ-wr-reg 0)
           (targ-wr-reg (+ (targ-nb-arg-regs) 1))
           #t))))

(targ-jump-inline "##thread-park!"
  (lambda (nb-args poll? safe?)
    (and (< 1 nb-args)
         (< nb-args 6)
         (let ((fs (frame-size targ-proc-exit-frame)))
           (targ-end-of-block-checks poll? fs)
           (targ-emit (targ-adjust-stack fs))
           (targ-finish-write-group)
           (targ-emit-jump-inline "THREAD_PARK" safe? nb-args)
           (targ-rd-fp)
           (targ-wr-fp)
           (targ-wr-reg 0)
           (targ-wr-reg (+ (targ-nb-arg-regs) 1))
           #t))))

(targ-op "##make-continuation"
         (targ-apply-make-continuation))
;;(targ-op "##continuation-frame"
;;         (targ-ifjump-apply-u "CONTINUATIONFRAME"))
(targ-op "##continuation-frame-set!"
         (targ-apply-simp-u #f #t 1 "CONTINUATIONFRAMESET"))
(targ-op "##continuation-denv"
         (targ-ifjump-apply-u "CONTINUATIONDENV"))
(targ-op "##continuation-denv-set!"
         (targ-apply-simp-u #f #t 1 "CONTINUATIONDENVSET"))

(targ-jump-inline "##continuation-capture"
  (lambda (nb-args poll? safe?)
    (and (< 0 nb-args)
         (< nb-args 5)
         (let ((fs (frame-size targ-proc-exit-frame)))
           (targ-end-of-block-checks poll? fs)
           (targ-emit (targ-adjust-stack fs))
           (targ-finish-write-group)
           (targ-emit-jump-inline "CONTINUATION_CAPTURE" safe? nb-args)
           (targ-rd-fp)
           (targ-wr-fp)
           (targ-pop-pcontext (targ-jump-info nb-args))
           (targ-push-pcontext (targ-label-info nb-args #t))
           #t))))

(targ-jump-inline "##continuation-graft-no-winding"
  (lambda (nb-args poll? safe?)
    (and (< 1 nb-args)
         (< nb-args 6)
         (let ((fs (frame-size targ-proc-exit-frame)))
           (targ-end-of-block-checks poll? fs)
           (targ-emit (targ-adjust-stack fs))
           (targ-finish-write-group)
           (targ-emit-jump-inline "CONTINUATION_GRAFT_NO_WINDING" safe? nb-args)
           (targ-rd-fp)
           (targ-wr-fp)
           (targ-pop-pcontext (targ-jump-info nb-args))
           (targ-push-pcontext (targ-label-info (- nb-args 2) #t))
           #t))))

(targ-jump-inline "##continuation-return-no-winding"
  (lambda (nb-args poll? safe?)
    (and (= nb-args 2)
         (let ((fs (frame-size targ-proc-exit-frame)))
           (targ-end-of-block-checks poll? fs)
           (targ-emit (targ-adjust-stack fs))
           (targ-finish-write-group)
           (targ-emit-jump-inline "CONTINUATION_RETURN_NO_WINDING" safe? nb-args)
           (targ-rd-fp)
           (targ-wr-fp)
           (targ-pop-pcontext (targ-jump-info nb-args))
           (targ-wr-reg 0)
           (targ-wr-reg 1)
           #t))))

)

(targ-setup-jump-inlinable)

;;;----------------------------------------------------------------------------
