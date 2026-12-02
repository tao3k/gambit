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
static const char ___num_dec_pairs[200] =
  \"0001020304050607080910111213141516171819\"
  \"2021222324252627282930313233343536373839\"
  \"4041424344454647484950515253545556575859\"
  \"6061626364656667686970717273747576777879\"
  \"8081828384858687888990919293949596979899\";
#if (defined(__STDC_VERSION__) && __STDC_VERSION__ >= 199901L) || defined(__GNUC__) || defined(__clang__)
static inline int ___num_format_fixnum_dec(char *buf, ___WORD x, int force_sign)
#else
static int ___num_format_fixnum_dec(char *buf, ___WORD x, int force_sign)
#endif
{
  int neg = (x < 0);
  ___UWORD u = neg ? (___CAST(___UWORD, -(x + 1)) + 1u) : ___CAST(___UWORD, x);
  int pos = 24;
  while (u >= 100u)
    {
      ___UWORD q = u / 100u;
      unsigned int r = ___CAST(unsigned int, u - q * 100u);
      u = q;
      pos -= 2;
      buf[pos] = ___num_dec_pairs[r * 2u];
      buf[pos + 1] = ___num_dec_pairs[r * 2u + 1u];
    }
  if (u >= 10u)
    {
      unsigned int r = ___CAST(unsigned int, u);
      pos -= 2;
      buf[pos] = ___num_dec_pairs[r * 2u];
      buf[pos + 1] = ___num_dec_pairs[r * 2u + 1u];
    }
  else
    buf[--pos] = ___CAST(char, '0' + u);
  if (neg)
    buf[--pos] = '-';
  else if (force_sign)
    buf[--pos] = '+';
  return pos;
}" procedure-host)
  (##define-macro (macro-fixnum->string-base10-fast x force-sign?)
    `(##c-code
      "#if !defined(___GAMBIT_DEV_RESTORE_PROBE) && !defined(___GAMBIT_REST_OBSERVATION) && !defined(___USE_HANDLES)
       {
         char buf[24];
         int pos = ___num_format_fixnum_dec(buf, ___INT(___ARG1), (___ARG2 != ___FAL));
         ___SIZE_TS len = 24 - pos;
         ___SIZE_TS bytes = len << ___LCS;
         ___SIZE_TS body_words = ___WORDS(bytes);
         ___SIZE_TS total_words = body_words + ___SUBTYPED_BODY;
         ___UWORD hp_u = ___CAST(___UWORD, ___hp);
         ___UWORD lim_u = ___CAST(___UWORD, ___ps->heap_limit);
         if (___EXPECT_TRUE(hp_u < lim_u &&
                            (lim_u - hp_u) >= (___CAST(___UWORD, total_words) * ___WS)))
           {
             ___WORD *p = ___hp;
             ___WORD *body = p + ___SUBTYPED_BODY;
             const unsigned char *src = ___CAST(const unsigned char *, buf + pos);
             const unsigned char *end = ___CAST(const unsigned char *, buf + 24);
             ___WORD_STORE_RELAXED(&p[0], ___MAKE_HD_BYTES(___CAST(___UWORD, bytes), ___sSTRING));
             if (body_words > 0)
               body[body_words - 1] = 0;
#if ___CS == 4
             {
               ___U32 *dst = ___CAST(___U32 *, body);
               do { *dst++ = ___CAST(___U32, *src++); } while (src < end);
             }
#elif ___CS == 2
             {
               ___U16 *dst = ___CAST(___U16 *, body);
               do { *dst++ = ___CAST(___U16, *src++); } while (src < end);
             }
#else
             {
               ___U8 *dst = ___CAST(___U8 *, body);
               do { *dst++ = ___CAST(___U8, *src++); } while (src < end);
             }
#endif
             ___hp = p + total_words;
             ___RESULT = ___SUBTYPED_FROM_START(p);
           }
         else
           ___RESULT = ___FAL;
       }
#else
       ___RESULT = ___FAL;
#endif"
      ,x ,force-sign?))
  (##define-macro (macro-min-bignum-adigits) 1)
  (##define-macro (use-fast-bignum-algorithms) #t))

 ((js)
  (##define-macro (macro-fixnum->string-base10-fast x force-sign?) #f)
  (##define-macro (macro-min-bignum-adigits) 3)
  ;; Set this to minimize code size, but js is fast enough to benefit
  ;; from fast bignum algorithms.
  (##define-macro (use-fast-bignum-algorithms) #f))

 (else
  (##define-macro (macro-fixnum->string-base10-fast x force-sign?) #f)
  (##define-macro (macro-min-bignum-adigits) 3)
  (##define-macro (use-fast-bignum-algorithms) #f)))

(define-prim (##use-fast-bignum-algorithms?)
  (use-fast-bignum-algorithms))

(##declare (mostly-fixnum))

