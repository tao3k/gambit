;;;============================================================================

;;; File: "_num/bignum-mul.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2004-2026 by Brad Lucier, All Rights Reserved.

;;;============================================================================

;;; Bignum multiplication.

(macro-case-target
 ((C)

(define ##mult-inner-loop
  (c-lambda
   (scheme-object scheme-object scheme-object scheme-object scheme-object)
   void
 #<<end-of-code

#if defined(___BIG_ENDIAN)

#if ___BIG_ABASE_WIDTH == 64 && ___BIG_MBASE_WIDTH == 16
#define ___BIG_END_MINT_FLIP(x)((x)^3)
#else
#define ___BIG_END_MINT_FLIP(x)((x)^1)
#endif

#else

#define ___BIG_END_MINT_FLIP(x)(x)

#endif

//void
//mult (___BIGMDIGIT* x, int x_length, ___BIGMDIGIT* y, int y_length, ___BIGMDIGIT* result)
{
 // assumes that the elements of result are initially 0
    ___BIGMDIGIT *x = ___CAST(___BIGMDIGIT*,___BODY_AS(___arg1,___tSUBTYPED));
    int x_length = ___INT(___arg2);
    ___BIGMDIGIT *y = ___CAST(___BIGMDIGIT*,___BODY_AS(___arg3,___tSUBTYPED));
    int y_length = ___INT(___arg4);
    ___BIGMDIGIT *result = ___CAST(___BIGMDIGIT*,___BODY_AS(___arg5,___tSUBTYPED));
    int k;
  for (k = 0; k < y_length; k++) {
    ___BIGMDIGIT multiplier =  y[___BIG_END_MINT_FLIP(k)];
    if (multiplier >  0) {
      int i, j;
      ___BIGMDOUBLEDIGIT carry = 0;
      for (i = 0, j = k; i < x_length; i += 2, j += 2) {
               /* The C backend always has an even number of mdigits
                so we unroll the loop once. */
        ___BIGMDOUBLEDIGIT carry1;
        carry1 =
          carry
          + ((___BIGMDOUBLEDIGIT) result[___BIG_END_MINT_FLIP(j)])
          + ((___BIGMDOUBLEDIGIT) multiplier) * ((___BIGMDOUBLEDIGIT) x[___BIG_END_MINT_FLIP(i)]);
        carry =
          (carry1 >> ___BIG_MBASE_WIDTH)
          + ((___BIGMDOUBLEDIGIT) result[___BIG_END_MINT_FLIP(j+1)])
          + ((___BIGMDOUBLEDIGIT) multiplier) * ((___BIGMDOUBLEDIGIT) x[___BIG_END_MINT_FLIP(i+1)]);
        result[___BIG_END_MINT_FLIP(j)] = (___BIGMDIGIT) carry1;
        result[___BIG_END_MINT_FLIP(j+1)] = (___BIGMDIGIT) carry;
        carry = carry >> ___BIG_MBASE_WIDTH;
      }
      result[___BIG_END_MINT_FLIP(k + x_length)] = (___BIGMDIGIT) carry;
    }
  }
  ___return;
}

end-of-code
))

)
 (else
  (##begin)))

(define-prim (##bignum.* x y)

  (##include "bignum-fft.scm")

  (define (naive-mul x x-length y y-length)  ;; multiplies x by each digit of y
    (let ((result
           (##bignum.make-zeros
            (##fx+ (##bignum.adigit-length x) (##bignum.adigit-length y)))))
      (##declare (not interrupts-enabled))
      ;; We'll assume y-length is smaller than x-length to minimize the
      ;; number of outer loops
      (macro-case-target
       ((C)
        (##mult-inner-loop x x-length y y-length result))
       (else
          (let loop1 ((k 0))
            (if (##fx< k y-length)
                (let ((multiplier (##bignum.mdigit-ref y k)))
                  (if (##fx= multiplier 0)
                      (loop1 (##fx+ k 1))
                      (let loop2 ((i 0)
                                  (j k)
                                  (carry 0))
                        (if (##fx< i x-length)
                            (loop2 (##fx+ i 1)
                                   (##fx+ j 1)
                                   (##bignum.mdigit-mul! result
                                                         j
                                                         x
                                                         i
                                                         multiplier
                                                         carry))
                            (begin
                              (##bignum.mdigit-set! result j carry)
                              (loop1 (##fx+ k 1)))))))))
          ))
      (cleanup x y result)))

  (define (cleanup x y result)

    ;; Both naive-mul and fft-mul do unsigned multiplies, fix that here.

    (define (fix x y result)

      (##declare (not interrupts-enabled))

      (if (##bignum.negative? y)
        (let ((x-length (##bignum.adigit-length x)))
          (let loop ((i 0)
                     (j (##bignum.adigit-length y))
                     (borrow 0))
            (if (##fx< i x-length)
              (loop (##fx+ i 1)
                    (##fx+ j 1)
                    (##bignum.adigit-sub! result j x i borrow)))))))

    (fix x y result)
    (fix y x result)
    (##bignum.normalize! result))

  (define (karatsuba-mul x y)
    ;; x is longer than y
    (let* ((x-length
            (##bignum.adigit-length x))
           (y-length
            (##bignum.adigit-length y))
           (shift-digits
            (##fxarithmetic-shift-right x-length 1))
           (shift-bits
            (##fx* shift-digits (##bignum.adigit-width)))
           (y-high
            (##bignum.arithmetic-shift y (##fx- shift-bits)))
           (y-low
            (##extract-bit-field shift-bits 0 y)))
      (if (##eq? x y)
          (let ((high-term
                 (##* y-high y-high))
                (low-term
                 (##* y-low y-low))
                (mid-term
                 (let ((arg (##- y-high y-low)))
                   (##* arg arg))))
            (##+ (##arithmetic-shift high-term (##fx* shift-bits 2))
                 (##+ (##arithmetic-shift
                       (##+ high-term
                            (##- low-term mid-term))
                       shift-bits)
                      low-term)))
          (let ((x-high
                 (##bignum.arithmetic-shift x (##fx- shift-bits)))
                (x-low
                 (##extract-bit-field shift-bits 0 x)))
            (let ((high-term
                   (##* x-high y-high))
                  (low-term
                   (##* x-low y-low))
                  (mid-term
                   (##* (##- x-high x-low)
                        (##- y-high y-low))))
              (##+ (##arithmetic-shift high-term (##fx* shift-bits 2))
                   (##+ (##arithmetic-shift
                         (##+ high-term
                              (##- low-term mid-term))
                         shift-bits)
                        low-term)))))))

  (define (mul x x-length y y-length)
    ;; the second argument is shorter than the first
    (let ((x-width (##fx* x-length (##bignum.mdigit-width))))
      (cond ((##fx< x-width ##bignum.naive-mul-max-width)
             (naive-mul x x-length y y-length))
            ((or (##not (use-fast-bignum-algorithms))         ;; Use Karatsuba even for very large integers
                 (##fx< x-width ##bignum.fft-mul-min-width)   ;; or if x is small enough
                 (##fx< ##bignum.fft-mul-max-width x-width))  ;; or if x is too large for FFT to work.
             (karatsuba-mul x y))
            (else
             (fft-mul x y)))))

  ;; Certain decisions must be made for multiplication.
  ;; First, if either bignum is small, just do naive mul to avoid
  ;; further overhead.
  ;; This is done in the main body of ##bignum.*.
  ;; Second, if it would help to shift out low-order zeros of an
  ;; argument, do so.  That's done in the main body of ##bignum.*.
  ;; Finally, one must decide whether one is using naive mul, karatsuba, or fft.
  ;; This is done in mul.

  (define (low-bits-to-shift x)
    (let ((size (##integer-length x))
          (low-bits (##first-set-bit x)))
      (if (##fx< size (##fx+ low-bits low-bits))
          ;; At least half the lowest bits are zero
          (##fx* (##bignum.adigit-div low-bits) ;; Shift full adigits.
                 (##bignum.adigit-width))
          0)))

  (let ((x-length (##bignum.mdigit-length x))
        (y-length (##bignum.mdigit-length y)))
    (cond ((or (##fx< x-length 20)
               (##fx< y-length 20))
           ;; Don't bother shifting out low order zero bits,
           ;; just use naive multiplication
           (if (##fx< x-length y-length)
               ;; the second argument is shorter than the first
               (naive-mul y y-length x x-length)
               (naive-mul x x-length y y-length)))
          ;; Both x and y are normalized bignums.
          ;; Shift out low-order zero bits if that will help
          ((##eq? x y)
           (let ((low-bits (low-bits-to-shift x)))
             (if (##fx= low-bits 0)
                 (mul x x-length x x-length)
                 (##arithmetic-shift
                  (##exact-int.square (##bignum.arithmetic-shift x (##fx- low-bits)))
                  (##fx+ low-bits low-bits)))))
          (else
           (let ((x-low-bits (low-bits-to-shift x))
                 (y-low-bits (low-bits-to-shift y)))
             (if (##fx= (##fx+ x-low-bits y-low-bits) 0)
                 (if (##fx< x-length y-length)
                     ;; the second argument is shorter than the first
                     (mul y y-length x x-length)
                     (mul x x-length y y-length))
                 (##arithmetic-shift
                  (##* (##arithmetic-shift x (##fx- x-low-bits))
                       (##arithmetic-shift y (##fx- y-low-bits)))
                  (##fx+ x-low-bits y-low-bits))))))))

(define-prim (##bignum.arithmetic-shift x shift)
  (let* ((bit-shift
          (##bignum.adigit-mod shift))
         (digit-shift
          (##bignum.adigit-div (##fx- shift bit-shift)))
         (x-length
          (##bignum.adigit-length x))
         (result-length
          (##fx+ (##fx+ x-length digit-shift)
                 (if (##fxzero? bit-shift) 0 1))))
    (cond ((##fx< 0 result-length)
           (##bignum.normalize!
            (##bignum.arithmetic-shift-into! x shift (##bignum.make-zeros result-length))))
          ((##bignum.negative? x)
            -1)
          (else
           0))))

(define-prim (##bignum.arithmetic-shift-into! x shift result)

  #|
  Shifts x by shift bits into result.

  Left pads by sign bit as necessary, right pads by zeros as necessary.
  Makes *no* error checks.
  |#

  ;; allocates nothing
  (declare (not interrupts-enabled))

  (let* ((bit-shift
          (##bignum.adigit-mod shift))
         (digit-shift
          (##bignum.adigit-div (##fx- shift bit-shift)))
         (x-length
          (##bignum.adigit-length x))
         (result-length
          (##bignum.adigit-length result))
         (zeros
          ##bignum.adigit-zeros)
         (left-fill
          (if (##bignum.negative? x)
              ##bignum.adigit-ones
              ##bignum.adigit-zeros)))
    (if (##fxzero? bit-shift)
        ;; Copy left-fill into leftmost digits of result as needed.
        (let loop1 ((i (##fx- result-length 1))              ;; index for adigit in result
                    (j (##fx- result-length 1 digit-shift))) ;; index for adigit in x
          (if (and (##fx>= i 0) (##fx>= j x-length))
              (begin (##bignum.adigit-copy! result i left-fill 0)
                     (loop1 (##fx- i 1) (##fx- j 1)))
              ;; Copy the digits from x into result as needed.
              (let loop2 ((i i)
                          (j j))
                (if (and (##fx>= i 0) (##fx>= j 0))
                    (begin (##bignum.adigit-copy! result i x j)
                           (loop2 (##fx- i 1) (##fx- j 1)))
                    ;; copy zero into digits of result as needed.
                    (let loop3 ((i i))
                      (if (##fx>= i 0)
                          (begin (##bignum.adigit-copy! result i zeros 0)
                                 (loop3 (##fx- i 1)))))))))
        (let ()
          ;; copy left-fill into leftmost digits of result as needed,
          ;; then concatenate left-fill with leftmost digit of x if needed.
          (define (loop4 i j)
            (if (and (##fx>= i 0) (##fx>= j x-length))
                (begin (##bignum.adigit-copy! result i left-fill 0)
                       (loop4 (##fx- i 1) (##fx- j 1)))
                (if (##fx>= i 0)
                    (if (##fx= (##fx+ j 1) x-length)
                        (begin (##bignum.adigit-cat! result i left-fill 0 x j bit-shift)
                               (loop5 (##fx- i 1) (##fx- j 1)))
                        (loop5 i j)))))
          ;; concatenate adjacent digits of x into result as needed,
          ;; then concatenate rightmost digit of x with 0 if needed.
          (define (loop5 i j)
            (if (and (##fx>= i 0) (##fx>= j 0))
                (begin (##bignum.adigit-cat! result i x (##fx+ j 1) x j bit-shift)
                       (loop5 (##fx- i 1) (##fx- j 1)))
                (if (##fx>= i 0)
                    (if (##fx= (##fx+ j 1) 0)
                        (begin (##bignum.adigit-cat! result i x 0 zeros 0 bit-shift)
                               (loop6 (##fx- i 1)))
                        (loop6 i)))))
          ;; copy 0 into rightmost digits of x as needed.
          (define (loop6 i)
            (if (##fx>= i 0)
                (begin (##bignum.adigit-copy! result i zeros 0)
                       (loop6 (##fx- i 1)))))

          (loop4 (##fx- result-length 1)                  ;; index for adigit in result
                 (##fx- result-length digit-shift 2))))   ;; index for adigit in x
    ;; return something useful
    result))

