;;;============================================================================

;;; File: "_num/c-decls.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2004-2026 by Brad Lucier, All Rights Reserved.

;;;============================================================================

(macro-case-target
 ((C)
  ;; The raw bignum allocator stays inside its Scheme procedure. The five
  ;; foreign functions use the outlined C interface and own no host labels.
  (c-declare "#include \"mem.h\"
#include \"conc_primitives.h\"
#if defined(__GNUC__) || defined(__clang__)
static inline __attribute__((always_inline)) void ___num_format_fixnum_dec(___WORD *body, unsigned int len, uint64_t u, unsigned int sign_ch)
#elif defined(__STDC_VERSION__) && __STDC_VERSION__ >= 199901L
static inline void ___num_format_fixnum_dec(___WORD *body, unsigned int len, uint64_t u, unsigned int sign_ch)
#else
static void ___num_format_fixnum_dec(___WORD *body, unsigned int len, uint64_t u, unsigned int sign_ch)
#endif
{
#if ___CS == 4
  (void)___conc_format_u64_dec_u32(___CAST(uint32_t *, body), len, u, (uint32_t)sign_ch);
#elif ___CS == 2
  (void)___conc_format_u64_dec_u16(___CAST(uint16_t *, body), len, u, (uint16_t)sign_ch);
#else
  (void)___conc_format_u64_dec_u8(___CAST(uint8_t *, body), len, u, (uint8_t)sign_ch);
#endif
}" procedure-host)
  (##define-macro (macro-fixnum->string-base10-fast x force-sign?)
    `(##c-code
      "#if !defined(___GAMBIT_DEV_RESTORE_PROBE) && !defined(___GAMBIT_REST_OBSERVATION) && !defined(___USE_HANDLES)
       {
         ___WORD x = ___INT(___ARG1);
         int neg = (x < 0);
         uint64_t u = neg ? ((uint64_t)(___CAST(___UWORD, -(x + 1)) + 1u))
                          : (uint64_t)___CAST(___UWORD, x);
         unsigned int sign_ch = neg ? (unsigned int)'-' : ((___ARG2 != ___FAL) ? (unsigned int)'+' : 0u);
         unsigned int len = ___conc_u64_digits10(u) + (sign_ch != 0u ? 1u : 0u);
         ___SIZE_TS bytes = (___SIZE_TS)len << ___LCS;
         ___SIZE_TS body_words = ___WORDS(bytes);
         ___SIZE_TS total_words = body_words + ___SUBTYPED_BODY;
         ___UWORD hp_u = ___CAST(___UWORD, ___hp);
         ___UWORD lim_u = ___CAST(___UWORD, ___ps->heap_limit);
         if (___EXPECT_TRUE(hp_u < lim_u &&
                            (lim_u - hp_u) >= (___CAST(___UWORD, total_words) * ___WS)))
           {
             ___WORD *p = ___hp;
             ___WORD *body = p + ___SUBTYPED_BODY;
             ___WORD_STORE_RELAXED(&p[0], ___MAKE_HD_BYTES(___CAST(___UWORD, bytes), ___sSTRING));
             body[body_words - 1] = 0;
             ___num_format_fixnum_dec(body, len, u, sign_ch);
             ___hp = p + total_words;
             ___RESULT = ___SUBTYPED_FROM_START(p);
           }
         else
           ___RESULT = ___ARG1;
       }
#else
       ___RESULT = ___ARG1;
#endif"
      ,x ,force-sign?))
  (##define-macro (macro-min-bignum-adigits) 1)
  (##define-macro (use-fast-bignum-algorithms) #t))

 ((js)
  (##define-macro (macro-fixnum->string-base10-fast x force-sign?) x)
  (##define-macro (macro-min-bignum-adigits) 3)
  ;; Set this to minimize code size, but js is fast enough to benefit
  ;; from fast bignum algorithms.
  (##define-macro (use-fast-bignum-algorithms) #f))

 (else
  (##define-macro (macro-fixnum->string-base10-fast x force-sign?) x)
  (##define-macro (macro-min-bignum-adigits) 3)
  (##define-macro (use-fast-bignum-algorithms) #f)))

(define-prim (##use-fast-bignum-algorithms?)
  (use-fast-bignum-algorithms))

(##declare (mostly-fixnum))

