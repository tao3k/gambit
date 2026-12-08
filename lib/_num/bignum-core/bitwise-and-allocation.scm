;;; Sets x[i] to x[i] & ~y[j] (accessing x and y as adigits)
(define-prim (##bignum.adigit-bitwise-andc2! x i y j))

;;; Sets x[i] to ~(x[i] ^ y[j]) (accessing x and y as adigits)
(define-prim (##bignum.adigit-bitwise-eqv! x i y j))

;;; Sets x[i] to x[i] | y[j] (accessing x and y as adigits)
(define-prim (##bignum.adigit-bitwise-ior! x i y j))

;;; Sets x[i] to ~(x[i] & y[j]) (accessing x and y as adigits)
(define-prim (##bignum.adigit-bitwise-nand! x i y j))

;;; Sets x[i] to ~(x[i] | y[j]) (accessing x and y as adigits)
(define-prim (##bignum.adigit-bitwise-nor! x i y j))

;;; Sets x[i] to !x[i] (accessing x as adigits)
(define-prim (##bignum.adigit-bitwise-not! x i))

;;; Sets x[i] to ~x[i] | y[j] (accessing x and y as adigits)
(define-prim (##bignum.adigit-bitwise-orc1! x i y j))

;;; Sets x[i] to x[i] | ~y[j] (accessing x and y as adigits)
(define-prim (##bignum.adigit-bitwise-orc2! x i y j))

;;; Sets x[i] to x[i] ^ y[j] (accessing x and y as adigits)
(define-prim (##bignum.adigit-bitwise-xor! x i y j))

(macro-case-target
 ((C)
  ;; fdigit operations

  ;; Returns the number of fdigits in x
  (define-prim (##bignum.fdigit-length x))

  ;; Returns x[i] (accessing x as fdigits)
  (define-prim (##bignum.fdigit-ref x i))

  ;; Sets x[i] to fdigit (accessing x as fdigits)
  (define-prim (##bignum.fdigit-set! x i fdigit))

  ;; adigit operations

  (define ##bignum.adigit-log-width
    (##fx- (##fxlength (##bignum.adigit-width)) 1))

  (define ##bignum.adigit-log-mask
    (##fx- (##bignum.adigit-width) 1))

  ;; Caclulates (fxmodulo x (##bignum.adigit-width))

  (define-prim (##bignum.adigit-mod x)
    (##fxand x ##bignum.adigit-log-mask))

  ;; Assumes that x is either nonnegative or
  ;; a multiple of (##bignum.adigit-width).
  ;; Calculates  (##fxquotient x (##bignum.adigit-width))

  (define-prim (##bignum.adigit-div x)
    (##fxarithmetic-shift-right x ##bignum.adigit-log-width))

  ;; mdigit operations

  (define ##bignum.mdigit-log-width
    (##fx- (##fxlength (##bignum.mdigit-width)) 1))

  (define ##bignum.mdigit-log-mask
    (##fx- (##bignum.mdigit-width) 1))

  ;; Caclulates (fxmodulo x (##bignum.mdigit-width))

  (define-prim (##bignum.mdigit-mod x)
    (##fxand x ##bignum.mdigit-log-mask))

  ;; Assumes that x is either nonnegative or
  ;; a multiple of (##bignum.mdigit-width).
  ;; Calculates  (##fxquotient x (##bignum.mdigit-width))

  (define-prim (##bignum.mdigit-div x)
    (##fxarithmetic-shift-right x ##bignum.mdigit-log-width))


  )

 (else

  ;; fdigit operations

  ;; assumes that mdigits are 14 bits wide and fdigits are
  ;; halves of mdigits

  ;; Returns the number of fdigits in x

  (define-prim (##bignum.fdigit-length x)
    (##fx* (##bignum.adigit-length x) 2))

  ;; Returns x[i] (accessing x as fdigits)
  (define-prim (##bignum.fdigit-ref x i)
    (let ((mdigit (##bignum.mdigit-ref x (##fxquotient i 2))))
      (if (##fxeven? i)
          (##fxand mdigit ##bignum.fdigit-mask)
          (##fxarithmetic-shift-right mdigit (##bignum.fdigit-width)))))

  ;; Sets x[i] to fdigit (accessing x as fdigits)
  (define-prim (##bignum.fdigit-set! x i fdigit)
    (let* ((i/2         (##fxquotient i 2))
           (mdigit      (##bignum.mdigit-ref x i/2))
           (new-mdigit
            (if (##fxeven? i)
                (##fxior (##fxand (##fxnot ##bignum.fdigit-mask)
                                  mdigit)
                         fdigit)
                (##fxior (##fxarithmetic-shift-left fdigit (##bignum.fdigit-width))
                         (##fxand mdigit ##bignum.fdigit-mask)))))
      (##bignum.mdigit-set! x i/2 new-mdigit)))

  ;; adigit operations

  ;; Caclulates (fxmodulo x (##bignum.adigit-width))

  (define-prim (##bignum.adigit-mod x)
    (##fxmodulo x (##bignum.adigit-width)))

  ;; Assumes that x is either nonnegative or
  ;; a multiple of (##bignum.adigit-width).
  ;; Calculates  (##fxquotient x (##bignum.adigit-width))

  (define-prim (##bignum.adigit-div x)
    (##fxquotient x (##bignum.adigit-width)))

  ;; mdigit operations

  ;; Caclulates (fxmodulo x (##bignum.mdigit-width))

  (define-prim (##bignum.mdigit-mod x)
    (##fxmodulo x (##bignum.mdigit-width)))

  ;; Assumes that x is either nonnegative or
  ;; a multiple of (##bignum.mdigit-width).
  ;; Calculates  (##fxquotient x (##bignum.mdigit-width))

  (define-prim (##bignum.mdigit-div x)
    (##fxquotient x (##bignum.mdigit-width)))

  )

 )

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; Operations where arguments are in bignum format

(define-prim (##bignum.make k x complement?)
  (##declare (not interrupts-enabled))
  (let ((v (##c-code #<<end-of-code
___SCMOBJ k;
___SCMOBJ x;
___SCMOBJ complement;
___SIZE_TS i;
___SIZE_TS n;
___SIZE_TS movable_words = 0;
___BOOL still_result = 0;
___SCMOBJ result;
___POP_ARGS3(k,x,complement);
___GC_SAVE3(___ps,k,x,complement);
n = ___INT(k);

if (n < 0 || n > ___CAST(___WORD, ___LMASK>>___LF)/(___BIG_ABASE_WIDTH/8))
  result = ___FIX(___HEAP_OVERFLOW_ERR); /* requested object is too big! */
else
  {
    ___SIZE_TS bytes = n*(___BIG_ABASE_WIDTH/8);
    ___SIZE_TS words = ___WORDS(bytes) + ___SUBTYPED_BODY;

#if ___BIG_ABASE_WIDTH == 64 && ___WS == 4
    words++;
#endif

    if (words > ___MSECTION_BIGGEST)
      {
        ___FRAME_STORE_RA(___R0)
        ___W_ALL
        result = ___EXT(___alloc_scmobj) (___ps, ___sBIGNUM, bytes);
        ___R_ALL
        ___SET_R0(___FRAME_FETCH_RA)
        still_result = !___FIXNUMP(result);
      }
    else
      {
        ___BOOL overflow = 0;
        ___BOOL fits = ___heap_alloc_fits(___ps, ___hp, words);
        ___UWORD cursor = ___CAST(___UWORD, ___hp);
        ___UWORD soft = ___CAST(___UWORD, ___ps->heap_limit);
        if (!fits || cursor > soft ||
            ___CAST(___UWORD,words) > (soft-cursor)/___WS)
          {
            /* The collector sees only the committed cursor and mapped roots. */
            ___FRAME_STORE_RA(___R0)
            ___W_ALL
            if (___heap_limit (___PSPNC) ||
                !___heap_alloc_fits(___ps, ___ps->context->hp, words))
              overflow = ___garbage_collect (___PSP 0);
            ___R_ALL
            ___SET_R0(___FRAME_FETCH_RA)
            fits = !overflow && ___heap_alloc_fits(___ps, ___hp, words);
          }
        if (!fits)
          result = ___FIX(___HEAP_OVERFLOW_ERR);
        else
          {
#if ___BIG_ABASE_WIDTH == 64 && ___WS == 4
            result = ___SUBTYPED_FROM_BODY(___CAST(___WORD,___hp+___SUBTYPED_BODY+1)&~7);
#else
            result = ___SUBTYPED_FROM_START(___hp);
#endif
#ifdef ___GAMBIT_DEV_RESTORE_PROBE
            ___dev_restore_census_other(___ps,___hp,"num-bignum-header");
#endif
            ___SUBTYPED_HEADER_SET(result, ___MAKE_HD_BYTES(___CAST(___UWORD,bytes), ___sBIGNUM));
            movable_words = words;
          }
      }
  }
___GC_RESTORE3(___ps,k,x,complement);
if (!___FIXNUMP(result))
  {
    ___SCMOBJ len;
    if (x == ___FAL)
      len = 0;
    else
      {
        len = ___INT(___BIGALENGTH(x));
        if (len > n)
          len = n;
      }
#if ___BIG_ABASE_WIDTH == 32
    if (complement == ___FAL)
      {
        for (i=0; i<len; i++)
          ___STORE_U32(___BODY_AS(result,___tSUBTYPED),i,
                       ___FETCH_U32(___BODY_AS(x,___tSUBTYPED),i));
        if (x != ___FAL &&
            ___FETCH_S32(___BODY_AS(x,___tSUBTYPED),(i-1)) < 0)
          for (; i<n; i++)
            ___STORE_U32(___BODY_AS(result,___tSUBTYPED),i,___BIG_ABASE_MIN_1);
        else
          for (; i<n; i++)
            ___STORE_U32(___BODY_AS(result,___tSUBTYPED),i,0);
      }
    else
      {
        for (i=0; i<len; i++)
          ___STORE_U32(___BODY_AS(result,___tSUBTYPED),i,
                       ~___FETCH_U32(___BODY_AS(x,___tSUBTYPED),i));
        if (x != ___FAL &&
            ___FETCH_S32(___BODY_AS(x,___tSUBTYPED),(i-1)) < 0)
          for (; i<n; i++)
            ___STORE_U32(___BODY_AS(result,___tSUBTYPED),i,0);
        else
          for (; i<n; i++)
            ___STORE_U32(___BODY_AS(result,___tSUBTYPED),i,___BIG_ABASE_MIN_1);
      }
#else
    if (complement == ___FAL)
      {
        for (i=0; i<len; i++)
          ___STORE_U64(___BODY_AS(result,___tSUBTYPED),i,
                       ___FETCH_U64(___BODY_AS(x,___tSUBTYPED),i));
        if (x != ___FAL &&
            ___FETCH_S64(___BODY_AS(x,___tSUBTYPED),(i-1)) < 0)
          for (; i<n; i++)
            ___STORE_U64(___BODY_AS(result,___tSUBTYPED),i,___BIG_ABASE_MIN_1);
        else
          for (; i<n; i++)
            ___STORE_U64(___BODY_AS(result,___tSUBTYPED),i,0);
      }
    else
      {
        for (i=0; i<len; i++)
          ___STORE_U64(___BODY_AS(result,___tSUBTYPED),i,
                       ~___FETCH_U64(___BODY_AS(x,___tSUBTYPED),i));
        if (x != ___FAL &&
            ___FETCH_S64(___BODY_AS(x,___tSUBTYPED),(i-1)) < 0)
          for (; i<n; i++)
            ___STORE_U64(___BODY_AS(result,___tSUBTYPED),i,0);
        else
          for (; i<n; i++)
            ___STORE_U64(___BODY_AS(result,___tSUBTYPED),i,___BIG_ABASE_MIN_1);
      }
#endif
  }
___RESULT = result;
___PUSH_ARGS3(k,x,complement);
if (movable_words != 0)
  {
#ifdef ___GAMBIT_DEV_RESTORE_PROBE
    ___hp += ___dev_restore_census_direct(___ps,___hp,movable_words,"num-bignum-commit");
#else
    ___hp += movable_words;
#endif
  }
if (still_result)
  ___still_obj_refcount_dec (result);

end-of-code
)))
    (if (##fixnum? v)
        (begin
          (##raise-heap-overflow-exception)
          (##bignum.make k x complement?))
        v)))

