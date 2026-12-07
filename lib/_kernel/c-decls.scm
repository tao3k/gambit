;;;============================================================================

;;; File: "_kernel/c-decls.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

;;;============================================================================

(c-declare #<<c-declare-end

#include "os.h"
#include "os_setup.h"
#include "os_base.h"
#include "os_thread.h"
#include "os_time.h"
#include "os_files.h"
#include "os_dyn.h"
#include "os_tty.h"
#include "os_io.h"
#include "setup.h"
#include "mem.h"
#include "c_intf.h"
#include "conc_primitives.h"

#include "stamp-release.h"
#include "stamp.h"

#ifndef ___STAMP_VERSION
#define ___STAMP_VERSION ___STAMP_RELEASE_VERSION
#endif

#ifndef ___STAMP_YMD
#define ___STAMP_YMD ___STAMP_RELEASE_YMD
#endif

#ifndef ___STAMP_HMS
#define ___STAMP_HMS ___STAMP_RELEASE_HMS
#endif

#ifdef ___GAMBIT_DEV_RESTORE_PROBE
#define ___ALLOC_SCMOBJ_INLINE_SAVE1(type, elem_type, nb_elems, align64, save_var) \
do { \
  if (__builtin_expect((nb_elems) > ___CAST(___WORD, (___LMASK>>___LF) / sizeof (elem_type)), 0)) \
    result = ___FIX(___HEAP_OVERFLOW_ERR); \
  else \
    { \
      ___SIZE_TS bytes = (nb_elems) * sizeof (elem_type); \
      ___SIZE_TS words = ((bytes + (___WS - 1)) >> ___LWS) + ___SUBTYPED_BODY; \
      if (___WS == 4 && (align64)) words++; \
      if (__builtin_expect(words > ___MSECTION_BIGGEST, 0)) \
        { \
          ___GC_SAVE1(___ps, save_var); \
          ___FRAME_STORE_RA(___R0) \
          ___W_ALL \
          result = ___EXT(___alloc_scmobj) (___ps, ___s ## type, bytes); \
          ___R_ALL \
          ___SET_R0(___FRAME_FETCH_RA) \
          ___GC_RESTORE1(___ps, save_var); \
          if (!___FIXNUMP(result)) \
            ___still_obj_refcount_dec (result); \
        } \
      else \
        { \
          ___BOOL overflow = 0; \
          if (__builtin_expect(___hp > ___ps->heap_limit, 0)) \
            { \
              ___GC_SAVE1(___ps, save_var); \
              ___FRAME_STORE_RA(___R0) \
              ___W_ALL \
              overflow = ___heap_limit (___PSPNC) && ___garbage_collect (___PSP 0); \
              ___R_ALL \
              ___SET_R0(___FRAME_FETCH_RA) \
              ___GC_RESTORE1(___ps, save_var); \
            } \
          if (__builtin_expect(overflow, 0)) \
            result = ___FIX(___HEAP_OVERFLOW_ERR); \
          else \
            { \
              if (___WS == 4 && (align64)) \
                { \
                  ___dev_restore_census_other(___ps,___hp,"kernel-inline-align32"); \
                  ___hp = ___CAST(___WORD*, \
                                  ___CAST(___WORD,___hp+(___SUBTYPED_BODY+1))&~7) \
                          - ___SUBTYPED_BODY; \
                  words--; \
                } \
              ___dev_restore_census_other(___ps,___hp,"kernel-inline-header"); \
              ___hp[___SUBTYPED_BODY-1] = ___MAKE_HD_BYTES(bytes, ___s ## type); \
              result = ___TAG(&___hp[___SUBTYPED_BODY-1], ___t ## type); \
              ___hp += ___dev_restore_census_direct(___ps,___hp,(___SIZE_TS)words,"kernel-inline-bump"); \
            } \
        } \
    } \
  } while (0)
#define ___ALLOC_SCMOBJ_INLINE(type, elem_type, nb_elems, align64) \
do { \
  if (__builtin_expect((nb_elems) > ___CAST(___WORD, (___LMASK>>___LF) / sizeof (elem_type)), 0)) \
    result = ___FIX(___HEAP_OVERFLOW_ERR); \
  else \
    { \
      ___SIZE_TS bytes = (nb_elems) * sizeof (elem_type); \
      ___SIZE_TS words = ((bytes + (___WS - 1)) >> ___LWS) + ___SUBTYPED_BODY; \
      if (___WS == 4 && (align64)) words++; \
      if (__builtin_expect(words > ___MSECTION_BIGGEST, 0)) \
        { \
          ___FRAME_STORE_RA(___R0) \
          ___W_ALL \
          result = ___EXT(___alloc_scmobj) (___ps, ___s ## type, bytes); \
          ___R_ALL \
          ___SET_R0(___FRAME_FETCH_RA) \
          if (!___FIXNUMP(result)) \
            ___still_obj_refcount_dec (result); \
        } \
      else \
        { \
          ___BOOL overflow = 0; \
          if (__builtin_expect(___hp > ___ps->heap_limit, 0)) \
            { \
              ___FRAME_STORE_RA(___R0) \
              ___W_ALL \
              overflow = ___heap_limit (___PSPNC) && ___garbage_collect (___PSP 0); \
              ___R_ALL \
              ___SET_R0(___FRAME_FETCH_RA) \
            } \
          if (__builtin_expect(overflow, 0)) \
            result = ___FIX(___HEAP_OVERFLOW_ERR); \
          else \
            { \
              if (___WS == 4 && (align64)) \
                { \
                  ___dev_restore_census_other(___ps,___hp,"kernel-inline-align32"); \
                  ___hp = ___CAST(___WORD*, \
                                  ___CAST(___WORD,___hp+(___SUBTYPED_BODY+1))&~7) \
                          - ___SUBTYPED_BODY; \
                  words--; \
                } \
              ___dev_restore_census_other(___ps,___hp,"kernel-inline-header"); \
              ___hp[___SUBTYPED_BODY-1] = ___MAKE_HD_BYTES(bytes, ___s ## type); \
              result = ___TAG(&___hp[___SUBTYPED_BODY-1], ___t ## type); \
              ___hp += ___dev_restore_census_direct(___ps,___hp,(___SIZE_TS)words,"kernel-inline-bump"); \
            } \
        } \
    } \
  } while (0)
#else
#define ___ALLOC_SCMOBJ_INLINE_SAVE1(type, elem_type, nb_elems, align64, save_var) \
do { \
  if (__builtin_expect((nb_elems) > ___CAST(___WORD, (___LMASK>>___LF) / sizeof (elem_type)), 0)) \
    result = ___FIX(___HEAP_OVERFLOW_ERR); \
  else \
    { \
      ___SIZE_TS bytes = (nb_elems) * sizeof (elem_type); \
      ___SIZE_TS words = ((bytes + (___WS - 1)) >> ___LWS) + ___SUBTYPED_BODY; \
      if (___WS == 4 && (align64)) words++; \
      if (__builtin_expect(words > ___MSECTION_BIGGEST, 0)) \
        { \
          ___GC_SAVE1(___ps, save_var); \
          ___FRAME_STORE_RA(___R0) \
          ___W_ALL \
          result = ___EXT(___alloc_scmobj) (___ps, ___s ## type, bytes); \
          ___R_ALL \
          ___SET_R0(___FRAME_FETCH_RA) \
          ___GC_RESTORE1(___ps, save_var); \
          if (!___FIXNUMP(result)) \
            ___still_obj_refcount_dec (result); \
        } \
      else \
        { \
          ___BOOL overflow = 0; \
          if (__builtin_expect(___hp > ___ps->heap_limit, 0)) \
            { \
              ___GC_SAVE1(___ps, save_var); \
              ___FRAME_STORE_RA(___R0) \
              ___W_ALL \
              overflow = ___heap_limit (___PSPNC) && ___garbage_collect (___PSP 0); \
              ___R_ALL \
              ___SET_R0(___FRAME_FETCH_RA) \
              ___GC_RESTORE1(___ps, save_var); \
            } \
          if (__builtin_expect(overflow, 0)) \
            result = ___FIX(___HEAP_OVERFLOW_ERR); \
          else \
            { \
              if (___WS == 4 && (align64)) \
                { \
                  ___hp = ___CAST(___WORD*, \
                                  ___CAST(___WORD,___hp+(___SUBTYPED_BODY+1))&~7) \
                          - ___SUBTYPED_BODY; \
                  words--; \
                } \
              ___hp[___SUBTYPED_BODY-1] = ___MAKE_HD_BYTES(bytes, ___s ## type); \
              result = ___TAG(&___hp[___SUBTYPED_BODY-1], ___t ## type); \
              ___hp += words; \
            } \
        } \
    } \
  } while (0)
#define ___ALLOC_SCMOBJ_INLINE(type, elem_type, nb_elems, align64) \
do { \
  if (__builtin_expect((nb_elems) > ___CAST(___WORD, (___LMASK>>___LF) / sizeof (elem_type)), 0)) \
    result = ___FIX(___HEAP_OVERFLOW_ERR); \
  else \
    { \
      ___SIZE_TS bytes = (nb_elems) * sizeof (elem_type); \
      ___SIZE_TS words = ((bytes + (___WS - 1)) >> ___LWS) + ___SUBTYPED_BODY; \
      if (___WS == 4 && (align64)) words++; \
      if (__builtin_expect(words > ___MSECTION_BIGGEST, 0)) \
        { \
          ___FRAME_STORE_RA(___R0) \
          ___W_ALL \
          result = ___EXT(___alloc_scmobj) (___ps, ___s ## type, bytes); \
          ___R_ALL \
          ___SET_R0(___FRAME_FETCH_RA) \
          if (!___FIXNUMP(result)) \
            ___still_obj_refcount_dec (result); \
        } \
      else \
        { \
          ___BOOL overflow = 0; \
          if (__builtin_expect(___hp > ___ps->heap_limit, 0)) \
            { \
              ___FRAME_STORE_RA(___R0) \
              ___W_ALL \
              overflow = ___heap_limit (___PSPNC) && ___garbage_collect (___PSP 0); \
              ___R_ALL \
              ___SET_R0(___FRAME_FETCH_RA) \
            } \
          if (__builtin_expect(overflow, 0)) \
            result = ___FIX(___HEAP_OVERFLOW_ERR); \
          else \
            { \
              if (___WS == 4 && (align64)) \
                { \
                  ___hp = ___CAST(___WORD*, \
                                  ___CAST(___WORD,___hp+(___SUBTYPED_BODY+1))&~7) \
                          - ___SUBTYPED_BODY; \
                  words--; \
                } \
              ___hp[___SUBTYPED_BODY-1] = ___MAKE_HD_BYTES(bytes, ___s ## type); \
              result = ___TAG(&___hp[___SUBTYPED_BODY-1], ___t ## type); \
              ___hp += words; \
            } \
        } \
    } \
  } while (0)
#endif

#if defined(__aarch64__) && defined(__ARM_NEON)
#include <arm_neon.h>
#endif

static inline void ___init_f64_fill(___F64 *body, ___SIZE_TS limit, ___F64 f)
{
  uint64_t lim_u = ___CAST(uint64_t, limit);
  ___SIZE_TS q16 = ___CAST(___SIZE_TS, ___conc_vec_fill_chunks16(lim_u));
#if defined(__aarch64__) && defined(__ARM_NEON)
  if (q16 > 0)
    {
      float64x2_t vf = vdupq_n_f64(f);
      do
        {
          vst1q_f64(body,      vf);
          vst1q_f64(body + 2,  vf);
          vst1q_f64(body + 4,  vf);
          vst1q_f64(body + 6,  vf);
          vst1q_f64(body + 8,  vf);
          vst1q_f64(body + 10, vf);
          vst1q_f64(body + 12, vf);
          vst1q_f64(body + 14, vf);
          body += 16;
        }
      while (--q16 > 0);
    }
  if (___conc_vec_fill_has_chunk8(lim_u) != UINT64_C(0))
    {
      float64x2_t vf = vdupq_n_f64(f);
      vst1q_f64(body,     vf);
      vst1q_f64(body + 2, vf);
      vst1q_f64(body + 4, vf);
      vst1q_f64(body + 6, vf);
      body += 8;
    }
#else
  if (q16 > 0)
    {
      do
        {
          body[0] = f;  body[1] = f;  body[2] = f;  body[3] = f;
          body[4] = f;  body[5] = f;  body[6] = f;  body[7] = f;
          body[8] = f;  body[9] = f;  body[10] = f; body[11] = f;
          body[12] = f; body[13] = f; body[14] = f; body[15] = f;
          body += 16;
        }
      while (--q16 > 0);
    }
  if (___conc_vec_fill_has_chunk8(lim_u) != UINT64_C(0))
    {
      body[0] = f; body[1] = f; body[2] = f; body[3] = f;
      body[4] = f; body[5] = f; body[6] = f; body[7] = f;
      body += 8;
    }
#endif
  {
    ___SIZE_TS rem = ___CAST(___SIZE_TS, ___conc_vec_fill_tail8(lim_u));
    while (rem-- > 0)
      *body++ = f;
  }
}

static inline void ___init_f32_fill(___F32 *body, ___SIZE_TS limit, ___F32 f)
{
  ___SIZE_TS i = 0;
#if defined(__aarch64__) && defined(__ARM_NEON)
  float32x4_t vf = vdupq_n_f32(f);
  for (; limit - i >= 16; i += 16)
    {
      vst1q_f32(body + i,      vf);
      vst1q_f32(body + i + 4,  vf);
      vst1q_f32(body + i + 8,  vf);
      vst1q_f32(body + i + 12, vf);
    }
#else
  for (; limit - i >= 8; i += 8)
    {
      body[i]   = f; body[i+1] = f; body[i+2] = f; body[i+3] = f;
      body[i+4] = f; body[i+5] = f; body[i+6] = f; body[i+7] = f;
    }
#endif
  for (; i < limit; i++)
    body[i] = f;
}

static inline void ___init_u64_fill(___U64 *body, ___SIZE_TS limit, ___U64 f)
{
  ___SIZE_TS i = 0;
#if defined(__aarch64__) && defined(__ARM_NEON)
  uint64x2_t vf = vdupq_n_u64(f);
  for (; limit - i >= 8; i += 8)
    {
      vst1q_u64(body + i,     vf);
      vst1q_u64(body + i + 2, vf);
      vst1q_u64(body + i + 4, vf);
      vst1q_u64(body + i + 6, vf);
    }
#else
  for (; limit - i >= 8; i += 8)
    {
      body[i]   = f; body[i+1] = f; body[i+2] = f; body[i+3] = f;
      body[i+4] = f; body[i+5] = f; body[i+6] = f; body[i+7] = f;
    }
#endif
  for (; i < limit; i++)
    body[i] = f;
}

static inline void ___init_u32_fill(___U32 *body, ___SIZE_TS limit, ___U32 f)
{
  ___SIZE_TS i = 0;
#if defined(__aarch64__) && defined(__ARM_NEON)
  uint32x4_t vf = vdupq_n_u32(f);
  for (; limit - i >= 16; i += 16)
    {
      vst1q_u32(body + i,      vf);
      vst1q_u32(body + i + 4,  vf);
      vst1q_u32(body + i + 8,  vf);
      vst1q_u32(body + i + 12, vf);
    }
#else
  for (; limit - i >= 8; i += 8)
    {
      body[i]   = f; body[i+1] = f; body[i+2] = f; body[i+3] = f;
      body[i+4] = f; body[i+5] = f; body[i+6] = f; body[i+7] = f;
    }
#endif
  for (; i < limit; i++)
    body[i] = f;
}

static inline void ___init_u16_fill(___U16 *body, ___SIZE_TS limit, ___U16 f)
{
  ___SIZE_TS i = 0;
#if defined(__aarch64__) && defined(__ARM_NEON)
  uint16x8_t vf = vdupq_n_u16(f);
  for (; limit - i >= 32; i += 32)
    {
      vst1q_u16(body + i,      vf);
      vst1q_u16(body + i + 8,  vf);
      vst1q_u16(body + i + 16, vf);
      vst1q_u16(body + i + 24, vf);
    }
#else
  for (; limit - i >= 8; i += 8)
    {
      body[i]   = f; body[i+1] = f; body[i+2] = f; body[i+3] = f;
      body[i+4] = f; body[i+5] = f; body[i+6] = f; body[i+7] = f;
    }
#endif
  for (; i < limit; i++)
    body[i] = f;
}

static inline void ___init_u8_fill(___U8 *body, ___SIZE_TS limit, ___U8 f)
{
  ___SIZE_TS i = 0;
#if defined(__aarch64__) && defined(__ARM_NEON)
  uint8x16_t vf = vdupq_n_u8(f);
  for (; limit - i >= 64; i += 64)
    {
      vst1q_u8(body + i,      vf);
      vst1q_u8(body + i + 16, vf);
      vst1q_u8(body + i + 32, vf);
      vst1q_u8(body + i + 48, vf);
    }
#else
  for (; limit - i >= 8; i += 8)
    {
      body[i]   = f; body[i+1] = f; body[i+2] = f; body[i+3] = f;
      body[i+4] = f; body[i+5] = f; body[i+6] = f; body[i+7] = f;
    }
#endif
  for (; i < limit; i++)
    body[i] = f;
}

static inline void ___init_word_fill(___WORD *body, ___SIZE_TS limit, ___WORD f)
{
#if ___WS == 8
  ___init_u64_fill(___CAST(___U64*, body), limit, ___CAST(___U64, f));
#else
  ___init_u32_fill(___CAST(___U32*, body), limit, ___CAST(___U32, f));
#endif
}

static inline void ___init_char_fill(___C *body, ___SIZE_TS limit, ___C f)
{
#if ___CS == 4
  ___init_u32_fill(___CAST(___U32*, body), limit, ___CAST(___U32, f));
#elif ___CS == 2
  ___init_u16_fill(___CAST(___U16*, body), limit, ___CAST(___U16, f));
#else
  ___init_u8_fill(___CAST(___U8*, body), limit, ___CAST(___U8, f));
#endif
}

/* Zero-call movable nursery allocation fast path: allocates directly from ___hp
 * when words <= ___MSECTION_BIGGEST and ___hp <= ___ps->heap_limit, otherwise
 * leaves `result = ___FAL` for the outlined slow host (still alloc, GC, probes,
 * or heap overflow). */
#ifdef ___GAMBIT_DEV_RESTORE_PROBE
#define ___ALLOC_SCMOBJ_FAST_ONLY(type, elem_type, nb_elems, align64) \
do { \
  result = ___FAL; \
} while (0)
#else
#define ___ALLOC_SCMOBJ_FAST_ONLY(type, elem_type, nb_elems, align64) \
do { \
  uint64_t ___fast_words = ___conc_alloc_fast_words( \
    ___CAST(int64_t, (nb_elems)), \
    ___CAST(uint64_t, sizeof (elem_type)), \
    ___CAST(uint64_t, ___WS), \
    ___CAST(uint64_t, ___SUBTYPED_BODY), \
    (align64), \
    ___CAST(uint64_t, ___LMASK >> ___LF), \
    ___CAST(uint64_t, ___MSECTION_BIGGEST)); \
  if (__builtin_expect(___fast_words != 0u && ___hp <= ___ps->heap_limit, 1)) \
    { \
      ___SIZE_TS ___bytes = (nb_elems) * sizeof (elem_type); \
      ___SIZE_TS ___words = ___CAST(___SIZE_TS, ___fast_words); \
      if (___WS == 4 && (align64)) \
        { \
          ___hp = ___CAST(___WORD*, \
                          ___CAST(___WORD, ___hp + (___SUBTYPED_BODY + 1)) & ~7) \
                  - ___SUBTYPED_BODY; \
          ___words--; \
        } \
      ___hp[___SUBTYPED_BODY-1] = ___MAKE_HD_BYTES(___bytes, ___s ## type); \
      result = ___TAG(&___hp[___SUBTYPED_BODY-1], ___t ## type); \
      ___hp += ___words; \
    } \
  else \
    result = ___FAL; \
} while (0)
#endif

static inline int ___f64_is_pos_zero(___F64 f)
{
  ___U64 bits;
  memcpy(&bits, &f, sizeof (bits));
  return bits == 0ULL;
}

static inline int ___f32_is_pos_zero(___F32 f)
{
  ___U32 bits;
  memcpy(&bits, &f, sizeof (bits));
  return bits == 0U;
}

#define ___INIT_SCMOBJ_FLOAT_FILL_F32VECTOR ___init_f32_fill
#define ___INIT_SCMOBJ_FLOAT_FILL_F64VECTOR ___init_f64_fill
#define ___INIT_SCMOBJ_FLOAT_IS_POS_ZERO_F32VECTOR ___f32_is_pos_zero
#define ___INIT_SCMOBJ_FLOAT_IS_POS_ZERO_F64VECTOR ___f64_is_pos_zero

#define ___INIT_SCMOBJ_INLINE(type, elem_type, unsigned_elem_type, nb_elems, fill) \
do { \
  if (!___FIXNUMP(result)) \
    { \
      elem_type *body = ___CAST(elem_type*, ___BODY_AS(result,___t ## type)); \
      elem_type f = fill; \
      ___SIZE_TS limit = (nb_elems); \
      if (limit * sizeof (elem_type) > 128 && \
          (sizeof (elem_type) == 1 || \
           ___CAST_U8(f) * (~___CAST(unsigned_elem_type,0)/0xff) == \
           ___CAST(unsigned_elem_type,f))) /* repetition of identical bytes? */ \
        { \
          /* it is usually faster to initialize a large array with memset */ \
          memset(body, ___CAST_U8(f), limit * sizeof (elem_type)); \
        } \
      else \
        { \
          ___SIZE_TS i = 0; \
          for (; limit - i >= 8; i += 8) \
            { \
              body[i]   = f; body[i+1] = f; body[i+2] = f; body[i+3] = f; \
              body[i+4] = f; body[i+5] = f; body[i+6] = f; body[i+7] = f; \
            } \
          for (; i < limit; i++) \
            body[i] = f; \
        } \
    } \
  } while (0)

#define ___INIT_SCMOBJ_INLINE_FLOAT(type, elem_type, nb_elems, fill) \
do { \
  if (!___FIXNUMP(result)) \
    { \
      elem_type *body = ___CAST(elem_type*, ___BODY_AS(result,___t ## type)); \
      elem_type f = fill; \
      ___SIZE_TS limit = (nb_elems); \
      if (limit * sizeof (elem_type) > 128 && \
          ___INIT_SCMOBJ_FLOAT_IS_POS_ZERO_ ## type(f)) /* bit-exact +0.0 */ \
        { \
          /* it is usually faster to initialize a large array with memset */ \
          memset(body, 0, limit * sizeof (elem_type)); \
        } \
      else \
        { \
          ___INIT_SCMOBJ_FLOAT_FILL_ ## type(body, limit, f); \
        } \
    } \
  } while (0)

/* Cold unbounded-arity fallback for keyword parameter parsing (nb_key > 64 or <= 0).
 * Returns fnk >= 0 on success, or -1 if an unknown keyword is rejected. */
#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) ___WORD ___parse_key_args_slow
#else
static ___WORD ___parse_key_args_slow
#endif
   (___WORD *fp_cur,
    ___WORD k,
    const ___WORD *kdp,
    ___WORD nb_key,
    ___SCMOBJ *key_vals,
    int allow_unknown)
{
  ___WORD ___temp;
  ___WORD fnk;
  ___WORD i;
  ___WORD j;

  for (fnk = k - 1; fnk > 0; fnk -= 2)
    if (!___KEYWORDP(___FP_STK(fp_cur, -fnk)))
      break;
  fnk++;

  for (j = nb_key - 1; j >= 0; j--)
    key_vals[j] = kdp[j * 2 + 1];

  for (i = fnk + 1; i <= k; i += 2)
    {
      ___SCMOBJ key = ___FP_STK(fp_cur, -i);
      int found = 0;
      for (j = nb_key - 1; j >= 0; j--)
        if (key == kdp[j * 2])
          {
            key_vals[j] = ___FP_STK(fp_cur, -i + 1);
            found = 1;
            break;
          }
      if (!found && !allow_unknown)
        return -1;
    }

  return fnk;
}

/* Pure zero-call bounded-arity (1..64) keyword argument parser: matches
 * supplied keywords against kdp first (avoiding ___KEYWORDP header loads
 * on hit), preserves left-to-right first-occurrence precedence via a 64-bit
 * seen mask, and fills omitted defaults via ___conc_ctz_u64.
 * Caller guarantees 1 <= nb_key <= 64. Returns fnk >= 0 or -1 on unknown key. */
#if defined(__GNUC__) || defined(__clang__)
static inline __attribute__((always_inline)) ___WORD ___parse_key_args_small
#else
static inline ___WORD ___parse_key_args_small
#endif
   (___WORD *fp_cur,
    ___WORD k,
    const ___WORD *kdp,
    ___WORD nb_key,
    ___SCMOBJ *key_vals,
    int allow_unknown)
{
  ___WORD ___temp;
  ___U64 seen_mask = 0;
  ___U64 all_mask = ___conc_key_all_mask(___CAST(unsigned int, nb_key));
  ___WORD hint = 0;
  ___WORD idx;

  for (idx = k - 1; idx > 0; idx -= 2)
    {
      ___SCMOBJ key = ___FP_STK(fp_cur, -idx);
      ___WORD j;
      if (__builtin_expect(key == kdp[hint * 2], 1))
        {
          j = hint;
        }
      else
        {
          for (j = 0; j < nb_key; j++)
            if (key == kdp[j * 2])
              break;
        }
      if (__builtin_expect(j < nb_key, 1))
        {
          ___U64 bit = ___CAST(___U64, 1) << j;
          if (__builtin_expect((seen_mask & bit) == 0, 1))
            {
              seen_mask |= bit;
              key_vals[j] = ___FP_STK(fp_cur, -idx + 1);
            }
          hint = ___CAST(___WORD, ___conc_key_next_hint(___CAST(unsigned int, j),
                                                        ___CAST(unsigned int, nb_key)));
        }
      else
        {
          if (!___KEYWORDP(key))
            break;
          if (!allow_unknown)
            return -1;
        }
    }

  if (__builtin_expect(seen_mask != all_mask, 0))
    {
      ___U64 missing = all_mask & ~seen_mask;
      while (missing != 0)
        {
          unsigned int j = ___conc_ctz_u64(missing);
          key_vals[j] = kdp[j * 2 + 1];
          missing &= missing - 1;
        }
    }

  return idx + 1;
}

/* Single-pass register-resident keyword argument parser: dispatches 1..64
 * keywords to zero-call ___parse_key_args_small and falls back to
 * ___parse_key_args_slow for unbounded arity. */
#if defined(__GNUC__) || defined(__clang__)
static inline __attribute__((always_inline)) ___WORD ___parse_key_args_fast
#else
static inline ___WORD ___parse_key_args_fast
#endif
   (___WORD *fp_cur,
    ___WORD k,
    const ___WORD *kdp,
    ___WORD nb_key,
    ___SCMOBJ *key_vals,
    int allow_unknown)
{
  if (__builtin_expect(nb_key > 0 && nb_key <= 64, 1))
    return ___parse_key_args_small(fp_cur, k, kdp, nb_key, key_vals, allow_unknown);

  return ___parse_key_args_slow(fp_cur, k, kdp, nb_key, key_vals, allow_unknown);
}

#if !defined(___GAMBIT_REST_OBSERVATION) && !defined(___GAMBIT_DEV_RESTORE_PROBE)
/* Fused-store 2-pair unrolled nursery rest-list builder: writes into the
 * processor-private nursery span admitted by ___rest_fast_grant_fits_gated,
 * using an aligned pointer-endpoint loop so ARM64 emits contiguous STP stores
 * with zero post-loop multiply recomputation. */
static inline ___SCMOBJ ___rest_build_pairs_fast
   (___WORD **hp_io,
    ___WORD **fp_io,
    ___WORD i)
{
  ___SCMOBJ rest_param_list = ___NUL;
  if (i > 0)
    {
      ___WORD *hp_cur = *hp_io;
      ___WORD *fp_cur = *fp_io;
      ___WORD const pair_hd = ___MAKE_HD_WORDS(___PAIR_SIZE, ___sPAIR);
      ___WORD pairs2 = i >> 1;
      ___WORD *const hp_end = hp_cur + pairs2 * (2 * (___PAIR_SIZE + ___PAIR_BODY));
      while (hp_cur < hp_end)
        {
          ___SCMOBJ const car0 = ___FP_POP(fp_cur);
          ___SCMOBJ const car1 = ___FP_POP(fp_cur);
          ___SCMOBJ const p0 = ___PAIR_FROM_END(hp_cur + (___PAIR_SIZE + ___PAIR_BODY));
          ___WORD *const hp_next = hp_cur + 2 * (___PAIR_SIZE + ___PAIR_BODY);
          hp_cur[0] = pair_hd;
          hp_cur[___PAIR_CDR + ___PAIR_BODY] = rest_param_list;
          hp_cur[___PAIR_CAR + ___PAIR_BODY] = car0;
          hp_cur[___PAIR_SIZE + ___PAIR_BODY] = pair_hd;
          hp_cur[___PAIR_SIZE + ___PAIR_BODY + ___PAIR_CDR + ___PAIR_BODY] = p0;
          hp_cur[___PAIR_SIZE + ___PAIR_BODY + ___PAIR_CAR + ___PAIR_BODY] = car1;
          hp_cur = hp_next;
          rest_param_list = ___PAIR_FROM_END(hp_next);
        }
      if (i & 1)
        {
          ___SCMOBJ const car_val = ___FP_POP(fp_cur);
          hp_cur[0] = pair_hd;
          hp_cur[___PAIR_CDR + ___PAIR_BODY] = rest_param_list;
          hp_cur[___PAIR_CAR + ___PAIR_BODY] = car_val;
          hp_cur += ___PAIR_SIZE + ___PAIR_BODY;
          rest_param_list = ___PAIR_FROM_END(hp_cur);
        }
      *hp_io = hp_cur;
      *fp_io = fp_cur;
    }
  return rest_param_list;
}
#endif

c-declare-end
 procedure-host)
