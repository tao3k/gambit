(univ-define-prim "##fxwraparithmetic-shift" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^fixnum-box
       (^if-expr 'int
                 (^< (^fixnum-unbox arg2) (^int 0))
                 (^>> (^fixnum-unbox arg1) (^- (^fixnum-unbox arg2)))
                 (univ-wrap ctx (^<< (^fixnum-unbox arg1)
                                     (^fixnum-unbox arg2)))))))))

(univ-define-prim "##fxwraparithmetic-shift?" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^if-expr 'scmobj
                (^< (^fixnum-unbox arg2) (^int 0))

                (^if-expr 'scmobj
                          (^> (^- (^fixnum-unbox arg2))
                              (^int (- univ-word-bits univ-tag-bits)))
                          (^obj #f)
                          (^fixnum-box
                           (^>> (^fixnum-unbox arg1) (^- (^fixnum-unbox arg2)))))

                (^if-expr 'scmobj
                          (^> (^fixnum-unbox arg2)
                              (^int (- univ-word-bits univ-tag-bits)))
                          (^obj #f)

                          (^fixnum-box
                           (univ-wrap ctx (^<< (^fixnum-unbox arg1)
                                               (^fixnum-unbox arg2))))))))))

(univ-define-prim "##fxarithmetic-shift" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^fixnum-box
       (^if-expr 'int
                 (^< (^fixnum-unbox arg2) (^int 0))
                 (^>> (^fixnum-unbox arg1) (^- (^fixnum-unbox arg2)))
                 (^<< (^fixnum-unbox arg1) (^fixnum-unbox arg2))))))))

;; TODO: Use a single expression
;; TODO: Maybe test -(univ-word-bits - univ-tag-bits) <= arg2 <= univ-word-bits - univ-tag-bits
(univ-define-prim "##fxarithmetic-shift?" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (^if (^< (^fixnum-unbox arg2) (^int 0))

          (return (^fixnum-box (^>> (^fixnum-unbox arg1)
                                    (^- (^fixnum-unbox arg2)))))

          (^ (^assign (^rts-field-use 'inttemp1)
                      (univ-wrap ctx (^<< (^fixnum-unbox arg1)
                                          (^fixnum-unbox arg2))))
             (return
              (^if-expr 'scmobj
                        (^= (^fixnum-unbox arg1)
                            (^>> (^rts-field-use 'inttemp1) (^fixnum-unbox arg2)))
                        (^fixnum-box (^rts-field-use 'inttemp1))
                        (^obj #f))))))))

(univ-define-prim "##fxwraparithmetic-shift-left" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^if-expr 'scmobj
                (^= (^fixnum-unbox arg2)
                    (^int (- univ-word-bits univ-tag-bits 1)))
                (^obj 0)
                (^fixnum-box (univ-wrap ctx
                                        (^<< (^fixnum-unbox arg1)
                                             (^fixnum-unbox arg2)))))))))

(univ-define-prim "##fxwraparithmetic-shift-left?" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^if-expr 'scmobj
                (^or (^< (^fixnum-unbox arg2)
                         (^int 0))
                     (^> (^fixnum-unbox arg2)
                         (^int (- univ-word-bits univ-tag-bits))))
                (^obj #f)
                (^if-expr 'scmobj
                          (^= (^fixnum-unbox arg2) (^int (- univ-word-bits univ-tag-bits 1)))
                          (^obj 0)
                          (^fixnum-box (univ-wrap ctx
                                                  (^<< (^fixnum-unbox arg1)
                                                       (^fixnum-unbox arg2))))))))))

(univ-define-prim "##fxarithmetic-shift-left" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^fixnum-box (^<< (^fixnum-unbox arg1)
                        (^fixnum-unbox arg2)))))))

(univ-define-prim "##fxarithmetic-shift-left?" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^if-expr 'scmobj
                (^or (^< (^fixnum-unbox arg2) (^int 0))
                (^> (^fixnum-unbox arg2) (^int (- univ-word-bits univ-tag-bits))))
           (^obj #f)
           (^if-expr 'scmobj
                     (^= (^>> (univ-wrap ctx (^<< (^fixnum-unbox arg1) (^fixnum-unbox arg2)))
                              (^fixnum-unbox arg2))
                         (^fixnum-unbox arg1))
                     (^fixnum-box (^<< (^fixnum-unbox arg1) (^fixnum-unbox arg2)))
                     (^obj #f)))))))

(univ-define-prim "##fxarithmetic-shift-right" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^fixnum-box (^>> (^fixnum-unbox arg1) (^fixnum-unbox arg2)))))))

(univ-define-prim "##fxarithmetic-shift-right?" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^if-expr 'scmobj
                (^< (^fixnum-unbox arg2) (^int 0))
                (^obj #f)

                (^fixnum-box
                 (^>> (^fixnum-unbox arg1)
                      (^parens
                       (^if-expr 'int
                                 (^> (^fixnum-unbox arg2)
                                     (^int (- univ-word-bits univ-tag-bits)))
                                 (^int (- univ-word-bits univ-tag-bits))
                                 (^fixnum-unbox arg2))))))))))

(univ-define-prim "##fxwraplogical-shift-right" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^fixnum-box
       (^>> (^parens (^if-expr 'int
                               (^> (^fixnum-unbox arg2) (^int 0))
                               (^bitand (^fixnum-unbox arg1) (^int univ-fixnum-max*2+1))
                               (^fixnum-unbox arg1)))
            (^fixnum-unbox arg2)))))))

(univ-define-prim "##fxwraplogical-shift-right?" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^if-expr 'scmobj
                (^< (^fixnum-unbox arg2) (^int 0))
                (^obj #f)
                (^fixnum-box
                  (^>> (^parens
                        (^if-expr 'int
                                  (^> (^fixnum-unbox arg2) (^int 0))
                                  (^bitand (^fixnum-unbox arg1)
                                           (^int univ-fixnum-max*2+1))
                                  (^fixnum-unbox arg1)))
                       (^parens
                        (^if-expr
                         'int
                         (^> (^fixnum-unbox arg2) (^int (- univ-word-bits univ-tag-bits)))
                         (^int (- univ-word-bits univ-tag-bits))
                         (^fixnum-unbox arg2))))))))))

(univ-define-prim "##fxwrapabs" #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
    (return
     (^if-expr 'scmobj
               (^>= (^fixnum-unbox arg) (^int 0))
               arg
               (^if-expr 'scmobj
                         (^= (^fixnum-unbox arg) (^int univ-fixnum-min))
                         arg
                         (^fixnum-box (^- (^fixnum-unbox arg)))))))))

(univ-define-prim "##fxabs" #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
    (return
     (^if-expr 'scmobj
               (^>= (^fixnum-unbox arg) (^int 0))
               arg
               (^fixnum-box (^- (^fixnum-unbox arg))))))))

(univ-define-prim "##fxabs?" #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
    (return
     (^if-expr 'scmobj
               (^>= (^fixnum-unbox arg) (^int 0))
               arg
               (^if-expr 'scmobj
                         (^= (^fixnum-unbox arg) (^int univ-fixnum-min))
                         (^obj #f)
                         (^fixnum-box (^- (^fixnum-unbox arg)))))))))

(univ-define-prim-bool "##fxzero?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (return (^= (^fixnum-unbox arg1) (^int 0))))))

(univ-define-prim-bool "##fxpositive?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (return (^> (^fixnum-unbox arg1) (^int 0))))))

(univ-define-prim-bool "##fxnegative?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (return (^< (^fixnum-unbox arg1) (^int 0))))))

(univ-define-prim-bool "##fxodd?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (return (^= (^parens (^bitand (^fixnum-unbox arg1) (^int 1)))
                 (^int 1))))))

(univ-define-prim-bool "##fxeven?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (return (^= (^parens (^bitand (^fixnum-unbox arg1) (^int 1)))
                 (^int 0))))))

(univ-define-prim-bool "##fx=" #f
  (univ-fold-left-compare
   (lambda (ctx)           #t)
   (lambda (ctx arg1)      #t)
   (lambda (ctx arg1 arg2) (^= arg1 arg2))
   univ-emit-fixnum-unbox))

(univ-define-prim-bool "##fx<" #f
  (univ-fold-left-compare
   (lambda (ctx)           #t)
   (lambda (ctx arg1)      #t)
   (lambda (ctx arg1 arg2) (^< arg1 arg2))
   univ-emit-fixnum-unbox))

(univ-define-prim-bool "##fx>" #f
  (univ-fold-left-compare
   (lambda (ctx)           #t)
   (lambda (ctx arg1)      #t)
   (lambda (ctx arg1 arg2) (^> arg1 arg2))
   univ-emit-fixnum-unbox))

(univ-define-prim-bool "##fx<=" #f
  (univ-fold-left-compare
   (lambda (ctx)           #t)
   (lambda (ctx arg1)      #t)
   (lambda (ctx arg1 arg2) (^<= arg1 arg2))
   univ-emit-fixnum-unbox))

(univ-define-prim-bool "##fx>=" #f
  (univ-fold-left-compare
   (lambda (ctx)           #t)
   (lambda (ctx arg1)      #t)
   (lambda (ctx arg1 arg2) (^>= arg1 arg2))
   univ-emit-fixnum-unbox))

(univ-define-prim-bool "##char?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (return (^char? arg1)))))

(univ-define-prim "##integer->char" #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^char-box (^chr-fromint (^fixnum-unbox arg)))))))

(univ-define-prim "##char->integer" #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^fixnum-box (^chr-toint (^char-unbox arg)))))))

(univ-define-prim '("##flonum->fixnum" "##iflonum->fixnum") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^fixnum-box (^float-toint (^flonum-unbox arg)))))))

(univ-define-prim "##fixnum->flonum" #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-fromint (^fixnum-unbox arg)))))))

(univ-define-prim-bool "##fixnum->flonum-exact?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return #t))))

;;TODO: make variadic, complete, clean up and test
(univ-define-prim '("##flmax" "##iflmax") #t
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return (^if-expr 'scmobj
                       (^> (^flonum-unbox arg1) (^flonum-unbox arg2))
                       arg1
                       arg2)))))

;;TODO: make variadic, complete, clean up and test
(univ-define-prim '("##flmin" "##iflmin") #t
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return (^if-expr 'scmobj
                       (^< (^flonum-unbox arg1) (^flonum-unbox arg2))
                       arg1
                       arg2)))))

(univ-define-prim '("##fl+" "##ifl+") #f
  (univ-fold-left
   (lambda (ctx)           (^float targ-inexact-+0))
   (lambda (ctx arg1)      arg1)
   (lambda (ctx arg1 arg2) (^+ arg1 arg2))
   univ-emit-flonum-unbox
   univ-emit-flonum-box))

(univ-define-prim '("##fl*" "##ifl*") #f
  (univ-fold-left
   (lambda (ctx)           (^float targ-inexact-+1))
   (lambda (ctx arg1)      arg1)
   (lambda (ctx arg1 arg2) (^* arg1 arg2))
   univ-emit-flonum-unbox
   univ-emit-flonum-box))

(univ-define-prim '("##fl-" "##ifl-") #f
  (univ-fold-left
   #f ;; 0 arguments impossible
   (lambda (ctx arg1)
     (case (target-name (ctx-target ctx))
       ((php)
        (^* arg1 (^int -1)))
       (else
        (^- arg1))))
   (lambda (ctx arg1 arg2)
     (^- arg1 arg2))
   univ-emit-flonum-unbox
   univ-emit-flonum-box))

(univ-define-prim '("##fl/" "##ifl/") #f
  (univ-fold-left
   #f ;; 0 arguments impossible
   (lambda (ctx arg1)      (univ-ieee/ ctx (^float targ-inexact-+1) arg1))
   (lambda (ctx arg1 arg2) (univ-ieee/ ctx arg1 arg2))
   univ-emit-flonum-unbox
   univ-emit-flonum-box))

(define (univ-ieee/ ctx arg1 arg2)
  (case (target-name (ctx-target ctx))

    ((python)
     ;;TODO: cleanup the Python code
     (^if-expr 'f64
               (^= arg2 (^float targ-inexact-+0))
               (^parens
                (^if-expr 'f64
                          (^= arg1 (^float targ-inexact-+0))
                          "float('nan')"
                          (^float-copysign "float('inf')" (^* arg1 arg2))))
               (^/ arg1 arg2)))

    ((php)
     ;;TODO: cleanup the PHP code
     (^if-expr 'f64
               (^= arg2 (^float targ-inexact-+0))
               (^if-expr 'f64
                         (^= arg1 (^float targ-inexact-+0))
                         "NAN"
                         (^if-expr 'f64
                                   (^eq? (^call-prim "strval" (^* arg1 (^float targ-inexact-+0)))
                                         (^call-prim "strval" arg2))
                                   "INF"
                                   "-INF"))
               (^/ arg1 arg2)))

    (else
     (^/ arg1 arg2))))

(univ-define-prim '("##flsquare" "##iflsquare") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^parens (^* (^flonum-unbox arg)
                                       (^flonum-unbox arg))))))))

(univ-define-prim '("##flabs" "##iflabs") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-abs (^flonum-unbox arg)))))))

(univ-define-prim '("##flfloor" "##iflfloor") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-floor (^flonum-unbox arg)))))))

(univ-define-prim '("##flceiling" "##iflceiling") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-ceiling (^flonum-unbox arg)))))))

(univ-define-prim '("##fltruncate" "##ifltruncate") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-truncate (^flonum-unbox arg)))))))

(univ-define-prim '("##flround" "##iflround") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-round-half-to-even (^flonum-unbox arg)))))))

(univ-define-prim '("##flexp" "##iflexp") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-exp (^flonum-unbox arg)))))))

(univ-define-prim '("##fllog" "##ifllog") #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 #!optional (arg2 #f))
     (return
      (^flonum-box
       (if arg2
           (univ-ieee/ ctx
                       (^float-log (^flonum-unbox arg1))
                       (^float-log (^flonum-unbox arg2)))
           (^float-log (^flonum-unbox arg1))))))))

(univ-define-prim '("##flsin" "##iflsin") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-sin (^flonum-unbox arg)))))))

(univ-define-prim '("##flcos" "##iflcos") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-cos (^flonum-unbox arg)))))))

(univ-define-prim '("##fltan" "##ifltan") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-tan (^flonum-unbox arg)))))))

(univ-define-prim '("##flasin" "##iflasin") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-asin (^flonum-unbox arg)))))))

(univ-define-prim '("##flacos" "##iflacos") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-acos (^flonum-unbox arg)))))))

(univ-define-prim '("##flatan" "##iflatan") #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 #!optional (arg2 #f))
     (return
      (^flonum-box
       (if arg2
           (^float-atan2 (^flonum-unbox arg1) (^flonum-unbox arg2))
           (^float-atan (^flonum-unbox arg1))))))))

(univ-define-prim '("##flsinh" "##iflsinh") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-sinh (^flonum-unbox arg)))))))

(univ-define-prim '("##flcosh" "##iflcosh") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-cosh (^flonum-unbox arg)))))))

(univ-define-prim '("##fltanh" "##ifltanh") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-tanh (^flonum-unbox arg)))))))

(univ-define-prim '("##flasinh" "##iflasinh") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-asinh (^flonum-unbox arg)))))))

(univ-define-prim '("##flacosh" "##iflacosh") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-acosh (^flonum-unbox arg)))))))

(univ-define-prim '("##flatanh" "##iflatanh") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-atanh (^flonum-unbox arg)))))))

(univ-define-prim '("##flhypot" "##iflhypot") #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return (^flonum-box (^float-hypot (^flonum-unbox arg1)
                                        (^flonum-unbox arg2)))))))

(univ-define-prim '("##flexpt" "##iflexpt") #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return (^flonum-box (^float-expt (^flonum-unbox arg1) (^flonum-unbox arg2)))))))

(univ-define-prim '("##flsqrt" "##iflsqrt") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-sqrt (^flonum-unbox arg)))))))

(univ-define-prim '("##flcopysign" "##iflcopysign") #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (case (target-name (ctx-target ctx))

       ((python java)
        (return
         (^flonum-box
          (^float-copysign
           (^flonum-unbox arg1)
           (^flonum-unbox arg2)))))

       ((php)
        (return
         (^flonum-box
          ;; arg2 = -0.0 requires a special case
          (^* (^call-prim 'abs (^flonum-unbox arg1))
              (^parens
               (^if-expr 'f64
                         (^> (^flonum-unbox arg2)
                             (^float targ-inexact-+0))
                         (^int 1)
                         (^if-expr 'f64
                                   (^< (^flonum-unbox arg2)
                                       (^float targ-inexact-+0))
                                   (^int -1)
                                   (^if-expr 'f64
                                             (^eq? (^call-prim
                                                    'strval
                                                    (^flonum-unbox arg2))
                                                   (^str "-0"))
                                             (^int -1)
                                             (^int 1)))))))))

       ((go)
        (^ "~~~TODO4:flcopysign~~~"))

       (else
        (return
         (^if-expr 'scmobj
                   (univ-floats-have-same-sign?
                    ctx
                    (^flonum-unbox arg1)
                    (^flonum-unbox arg2))
                   arg1
                   (^flonum-box (^- (^flonum-unbox arg1))))))))))

(univ-define-prim '("##flscalbn" "##iflscalbn") #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return (^flonum-box (^float-scalbn (^flonum-unbox arg1)
                                         (^fixnum-unbox arg2)))))))

(univ-define-prim '("##flilogb" "##iflilogb") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^fixnum-box (^float-ilogb (^flonum-unbox arg)))))))

(univ-define-prim '("##flexpm1" "##iflexpm1") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-expm1 (^flonum-unbox arg)))))))

(univ-define-prim '("##fllog1p" "##ifllog1p") #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^flonum-box (^float-log1p (^flonum-unbox arg)))))))

(univ-define-prim-bool '("##flinteger?" "##iflinteger?") #t
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^float-integer? (^flonum-unbox arg))))))

(univ-define-prim-bool '("##flzero?" "##iflzero?") #t
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^= (^flonum-unbox arg) (^float targ-inexact-+0))))))

(univ-define-prim-bool '("##flpositive?" "##iflpositive?") #t
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^> (^flonum-unbox arg) (^float targ-inexact-+0))))))

(univ-define-prim-bool '("##flnegative?" "##iflnegative?") #t
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^< (^flonum-unbox arg) (^float targ-inexact-+0))))))

(univ-define-prim-bool '("##flodd?" "##iflodd?") #t
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^&& (^float-integer? (^flonum-unbox arg))
                  (^!= (^flonum-unbox arg)
                       (^* (^float targ-inexact-+2)
                           (^float-floor
                            (^parens (^* (^float targ-inexact-+1/2)
                                         (^flonum-unbox arg)))))))))))

(univ-define-prim-bool '("##fleven?" "##ifleven?") #t
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^&& (^float-integer? (^flonum-unbox arg))
                  (^= (^flonum-unbox arg)
                      (^* (^float targ-inexact-+2)
                          (^float-floor
                           (^parens (^* (^float targ-inexact-+1/2)
                                        (^flonum-unbox arg)))))))))))

(univ-define-prim-bool '("##flfinite?" "##iflfinite?") #t
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^float-finite? (^flonum-unbox arg))))))

(univ-define-prim-bool '("##flinfinite?" "##iflinfinite?") #t
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^float-infinite? (^flonum-unbox arg))))))

(univ-define-prim-bool '("##flnan?" "##iflnan?") #t
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^float-nan? (^flonum-unbox arg))))))

(univ-define-prim-bool '("##fl=" "##ifl=") #f
  (univ-fold-left-compare
   (lambda (ctx)           #t)
   (lambda (ctx arg1)      #t)
   (lambda (ctx arg1 arg2) (^= arg1 arg2))
   univ-emit-flonum-unbox))

(univ-define-prim-bool '("##fl<" "##ifl<") #f
  (univ-fold-left-compare
   (lambda (ctx)           #t)
   (lambda (ctx arg1)      #t)
   (lambda (ctx arg1 arg2) (^< arg1 arg2))
   univ-emit-flonum-unbox))

(univ-define-prim-bool '("##fl>" "##ifl>") #f
  (univ-fold-left-compare
   (lambda (ctx)           #t)
   (lambda (ctx arg1)      #t)
   (lambda (ctx arg1 arg2) (^> arg1 arg2))
   univ-emit-flonum-unbox))

