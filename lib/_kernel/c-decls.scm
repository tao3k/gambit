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
  ___SIZE_TS i = 0;
#if defined(__aarch64__) && defined(__ARM_NEON)
  float64x2_t vf = vdupq_n_f64(f);
  for (; limit - i >= 8; i += 8)
    {
      vst1q_f64(body + i,     vf);
      vst1q_f64(body + i + 2, vf);
      vst1q_f64(body + i + 4, vf);
      vst1q_f64(body + i + 6, vf);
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

c-declare-end
)
