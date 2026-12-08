;;;============================================================================

;;; File: "_kernel/alloc-c.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

;;;============================================================================

;;;----------------------------------------------------------------------------

;;; Memory allocation.

(define-prim (##still-copy obj)
  (##declare (not interrupts-enabled))
  (let ((o (##c-code #<<end-of-code

___SCMOBJ result;
___WORD head = ___HEADER(___ARG1);
___FRAME_STORE_RA(___R0)
___W_ALL
result = ___EXT(___alloc_scmobj) (___ps, ___HD_SUBTYPE(head), ___HD_BYTES(head));
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
if (!___FIXNUMP(result))
  {
    ___SIZE_TS words = ___HD_WORDS(head);
    ___WORD *body1 = ___BODY(___ARG1);
    ___WORD *body2 = ___BODY(result);
    while (words > 0)
      {
        *body2++ = *body1++;
        words--;
      }
    ___still_obj_refcount_dec (result);
  }
___RESULT = result;

end-of-code

            obj)))
    (if (##fixnum? o)
      (begin
        (##raise-heap-overflow-exception)
        (##still-copy obj))
      o)))

(define-prim (##still-obj-refcount-inc! obj)
  (##declare (not interrupts-enabled))
  (##c-code "___still_obj_refcount_inc (___ARG1); ___RESULT = ___ARG1;" obj))

(define-prim (##still-obj-refcount-dec! obj)
  (##declare (not interrupts-enabled))
  (##c-code "___still_obj_refcount_dec (___ARG1); ___RESULT = ___ARG1;" obj))

;;; Outlined cold slow paths handle still allocations (> ___MSECTION_BIGGEST),
;;; nursery limit GC triggers, dev-restore probes, and heap overflow retries,
;;; keeping the hot ##make-*vector / ##make-string / ##make-values hosts as
;;; zero-call leaf procedures with minimal register pressure.

(define-prim (##make-vector-slow k fill)
  (##declare (not interrupts-enabled) (not inline))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___ALLOC_SCMOBJ_INLINE_SAVE1(VECTOR, ___WORD, n, 0, fill);

if (fill == ___ABSENT) fill = ___FIX(0);

___INIT_SCMOBJ_INLINE(VECTOR, ___WORD, ___UWORD, n, fill);

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-vector-slow k fill))
        result)))

(define-prim (##make-vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ k = ___ARG1;
___SCMOBJ fill = ___ARG2;
___SIZE_TS n = ___INT(k);
___SCMOBJ result;

___ALLOC_SCMOBJ_FAST_ONLY(VECTOR, ___WORD, n, 0);
if (__builtin_expect(result != ___FAL, 1))
  ___init_word_fill(___CAST(___WORD*, ___BODY_AS(result, ___tVECTOR)),
                    n,
                    (fill == ___ABSENT) ? ___FIX(0) : fill);

___RESULT = result;

end-of-code
                 k fill)))
    (if result
        result
        (##make-vector-slow k fill))))

(define-prim (##make-string-slow k fill)
  (##declare (not interrupts-enabled) (not inline))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___ALLOC_SCMOBJ_INLINE(STRING, ___C, n, 0);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE(STRING, ___C, ___C, n, ___ORD(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-string-slow k fill))
        result)))

(define-prim (##make-string k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ k = ___ARG1;
___SCMOBJ fill = ___ARG2;
___SIZE_TS n = ___INT(k);
___SCMOBJ result;

___ALLOC_SCMOBJ_FAST_ONLY(STRING, ___C, n, 0);
if (__builtin_expect(result != ___FAL, 1) && fill != ___ABSENT)
  ___init_char_fill(___CAST(___C*, ___BODY_AS(result, ___tSTRING)),
                    n,
                    ___CAST(___C, ___ORD(fill)));

___RESULT = result;

end-of-code
                 k fill)))
    (if result
        result
        (##make-string-slow k fill))))

(define-prim (##make-u8vector-slow k fill)
  (##declare (not interrupts-enabled) (not inline))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___ALLOC_SCMOBJ_INLINE(U8VECTOR, ___U8, n, 0);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE(U8VECTOR, ___U8, ___U8, n, ___INT(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-u8vector-slow k fill))
        result)))

(define-prim (##make-u8vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ k = ___ARG1;
___SCMOBJ fill = ___ARG2;
___SIZE_TS n = ___INT(k);
___SCMOBJ result;

___ALLOC_SCMOBJ_FAST_ONLY(U8VECTOR, ___U8, n, 0);
if (__builtin_expect(result != ___FAL, 1) && fill != ___ABSENT)
  ___init_u8_fill(___CAST(___U8*, ___BODY_AS(result, ___tU8VECTOR)),
                  n,
                  ___CAST(___U8, ___INT(fill)));

___RESULT = result;

end-of-code
                 k fill)))
    (if result
        result
        (##make-u8vector-slow k fill))))

(macro-if-s8vector
(begin
(define-prim (##make-s8vector-slow k fill)
  (##declare (not interrupts-enabled) (not inline))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___ALLOC_SCMOBJ_INLINE(S8VECTOR, ___S8, n, 0);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE(S8VECTOR, ___S8, ___U8, n, ___INT(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-s8vector-slow k fill))
        result)))

(define-prim (##make-s8vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ k = ___ARG1;
___SCMOBJ fill = ___ARG2;
___SIZE_TS n = ___INT(k);
___SCMOBJ result;

___ALLOC_SCMOBJ_FAST_ONLY(S8VECTOR, ___S8, n, 0);
if (__builtin_expect(result != ___FAL, 1) && fill != ___ABSENT)
  ___init_u8_fill(___CAST(___U8*, ___BODY_AS(result, ___tS8VECTOR)),
                  n,
                  ___CAST(___U8, ___INT(fill)));

___RESULT = result;

end-of-code
                 k fill)))
    (if result
        result
        (##make-s8vector-slow k fill))))))

(macro-if-u16vector
(begin
(define-prim (##make-u16vector-slow k fill)
  (##declare (not interrupts-enabled) (not inline))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___ALLOC_SCMOBJ_INLINE(U16VECTOR, ___U16, n, 0);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE(U16VECTOR, ___U16, ___U16, n, ___INT(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-u16vector-slow k fill))
        result)))

(define-prim (##make-u16vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ k = ___ARG1;
___SCMOBJ fill = ___ARG2;
___SIZE_TS n = ___INT(k);
___SCMOBJ result;

___ALLOC_SCMOBJ_FAST_ONLY(U16VECTOR, ___U16, n, 0);
if (__builtin_expect(result != ___FAL, 1) && fill != ___ABSENT)
  ___init_u16_fill(___CAST(___U16*, ___BODY_AS(result, ___tU16VECTOR)),
                   n,
                   ___CAST(___U16, ___INT(fill)));

___RESULT = result;

end-of-code
                 k fill)))
    (if result
        result
        (##make-u16vector-slow k fill))))))

(macro-if-s16vector
(begin
(define-prim (##make-s16vector-slow k fill)
  (##declare (not interrupts-enabled) (not inline))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___ALLOC_SCMOBJ_INLINE(S16VECTOR, ___S16, n, 0);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE(S16VECTOR, ___S16, ___U16, n, ___INT(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-s16vector-slow k fill))
        result)))

(define-prim (##make-s16vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ k = ___ARG1;
___SCMOBJ fill = ___ARG2;
___SIZE_TS n = ___INT(k);
___SCMOBJ result;

___ALLOC_SCMOBJ_FAST_ONLY(S16VECTOR, ___S16, n, 0);
if (__builtin_expect(result != ___FAL, 1) && fill != ___ABSENT)
  ___init_u16_fill(___CAST(___U16*, ___BODY_AS(result, ___tS16VECTOR)),
                   n,
                   ___CAST(___U16, ___INT(fill)));

___RESULT = result;

end-of-code
                 k fill)))
    (if result
        result
        (##make-s16vector-slow k fill))))))

(macro-if-u32vector
(begin
(define-prim (##make-u32vector-slow k fill)
  (##declare (not interrupts-enabled) (not inline))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___GC_SAVE1(___ps, fill);
___ALLOC_SCMOBJ_INLINE(U32VECTOR, ___U32, n, 0);
___GC_RESTORE1(___ps, fill);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE(U32VECTOR, ___U32, ___U32, n, ___U32UNBOX(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-u32vector-slow k fill))
        result)))

(define-prim (##make-u32vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ k = ___ARG1;
___SCMOBJ fill = ___ARG2;
___SIZE_TS n = ___INT(k);
___SCMOBJ result;

___ALLOC_SCMOBJ_FAST_ONLY(U32VECTOR, ___U32, n, 0);
if (__builtin_expect(result != ___FAL, 1) && fill != ___ABSENT)
  ___init_u32_fill(___CAST(___U32*, ___BODY_AS(result, ___tU32VECTOR)),
                   n,
                   ___U32UNBOX(fill));

___RESULT = result;

end-of-code
                 k fill)))
    (if result
        result
        (##make-u32vector-slow k fill))))))

(macro-if-s32vector
(begin
(define-prim (##make-s32vector-slow k fill)
  (##declare (not interrupts-enabled) (not inline))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___GC_SAVE1(___ps, fill);
___ALLOC_SCMOBJ_INLINE(S32VECTOR, ___S32, n, 0);
___GC_RESTORE1(___ps, fill);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE(S32VECTOR, ___S32, ___U32, n, ___S32UNBOX(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-s32vector-slow k fill))
        result)))

(define-prim (##make-s32vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ k = ___ARG1;
___SCMOBJ fill = ___ARG2;
___SIZE_TS n = ___INT(k);
___SCMOBJ result;

___ALLOC_SCMOBJ_FAST_ONLY(S32VECTOR, ___S32, n, 0);
if (__builtin_expect(result != ___FAL, 1) && fill != ___ABSENT)
  ___init_u32_fill(___CAST(___U32*, ___BODY_AS(result, ___tS32VECTOR)),
                   n,
                   ___CAST(___U32, ___S32UNBOX(fill)));

___RESULT = result;

end-of-code
                 k fill)))
    (if result
        result
        (##make-s32vector-slow k fill))))))

(macro-if-u64vector
(begin
(define-prim (##make-u64vector-slow k fill)
  (##declare (not interrupts-enabled) (not inline))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___GC_SAVE1(___ps, fill);
___ALLOC_SCMOBJ_INLINE(U64VECTOR, ___U64, n, 0);
___GC_RESTORE1(___ps, fill);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE(U64VECTOR, ___U64, ___U64, n, ___U64UNBOX(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-u64vector-slow k fill))
        result)))

(define-prim (##make-u64vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ k = ___ARG1;
___SCMOBJ fill = ___ARG2;
___SIZE_TS n = ___INT(k);
___SCMOBJ result;

___ALLOC_SCMOBJ_FAST_ONLY(U64VECTOR, ___U64, n, 0);
if (__builtin_expect(result != ___FAL, 1) && fill != ___ABSENT)
  ___init_u64_fill(___CAST(___U64*, ___BODY_AS(result, ___tU64VECTOR)),
                   n,
                   ___U64UNBOX(fill));

___RESULT = result;

end-of-code
                 k fill)))
    (if result
        result
        (##make-u64vector-slow k fill))))))

(macro-if-s64vector
(begin
(define-prim (##make-s64vector-slow k fill)
  (##declare (not interrupts-enabled) (not inline))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___GC_SAVE1(___ps, fill);
___ALLOC_SCMOBJ_INLINE(S64VECTOR, ___S64, n, 0);
___GC_RESTORE1(___ps, fill);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE(S64VECTOR, ___S64, ___U64, n, ___S64UNBOX(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-s64vector-slow k fill))
        result)))

(define-prim (##make-s64vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ k = ___ARG1;
___SCMOBJ fill = ___ARG2;
___SIZE_TS n = ___INT(k);
___SCMOBJ result;

___ALLOC_SCMOBJ_FAST_ONLY(S64VECTOR, ___S64, n, 0);
if (__builtin_expect(result != ___FAL, 1) && fill != ___ABSENT)
  ___init_u64_fill(___CAST(___U64*, ___BODY_AS(result, ___tS64VECTOR)),
                   n,
                   ___CAST(___U64, ___S64UNBOX(fill)));

___RESULT = result;

end-of-code
                 k fill)))
    (if result
        result
        (##make-s64vector-slow k fill))))))

(macro-if-f32vector
(begin
(define-prim (##make-f32vector-slow k fill)
  (##declare (not interrupts-enabled) (not inline))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___ALLOC_SCMOBJ_INLINE_SAVE1(F32VECTOR, ___F32, n, 0, fill);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE_FLOAT(F32VECTOR, ___F32, n, ___F64UNBOX(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-f32vector-slow k fill))
        result)))

(define-prim (##make-f32vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ k = ___ARG1;
___SCMOBJ fill = ___ARG2;
___SIZE_TS n = ___INT(k);
___SCMOBJ result;

___ALLOC_SCMOBJ_FAST_ONLY(F32VECTOR, ___F32, n, 0);
if (__builtin_expect(result != ___FAL, 1) && fill != ___ABSENT)
  ___init_f32_fill(___CAST(___F32*, ___BODY_AS(result, ___tF32VECTOR)),
                   n,
                   ___CAST(___F32, ___F64UNBOX(fill)));

___RESULT = result;

end-of-code
                 k fill)))
    (if result
        result
        (##make-f32vector-slow k fill))))))

(define-prim (##make-f64vector-slow k fill)
  (##declare (not interrupts-enabled) (not inline))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___ALLOC_SCMOBJ_INLINE_SAVE1(F64VECTOR, ___F64, n, 1, fill); /* align to 64 bits */

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE_FLOAT(F64VECTOR, ___F64, n, ___F64UNBOX(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-f64vector-slow k fill))
        result)))

(define-prim (##make-f64vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ k = ___ARG1;
___SCMOBJ fill = ___ARG2;
___SIZE_TS n = ___INT(k);
___SCMOBJ result;

___ALLOC_SCMOBJ_FAST_ONLY(F64VECTOR, ___F64, n, 1); /* align to 64 bits */
if (__builtin_expect(result != ___FAL, 1) && fill != ___ABSENT)
  ___init_f64_fill(___CAST(___F64*, ___BODY_AS(result, ___tF64VECTOR)),
                   n,
                   ___F64UNBOX(fill));

___RESULT = result;

end-of-code
                 k fill)))
    (if result
        result
        (##make-f64vector-slow k fill))))

(define-prim (##make-values-slow k fill)
  (##declare (not interrupts-enabled) (not inline))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___ALLOC_SCMOBJ_INLINE_SAVE1(BOXVALUES, ___WORD, n, 0, fill);

if (fill == ___ABSENT) fill = ___FIX(0);

___INIT_SCMOBJ_INLINE(BOXVALUES, ___WORD, ___UWORD, n, fill);

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-values-slow k fill))
        result)))

(define-prim (##make-values k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ k = ___ARG1;
___SCMOBJ fill = ___ARG2;
___SIZE_TS n = ___INT(k);
___SCMOBJ result;

___ALLOC_SCMOBJ_FAST_ONLY(BOXVALUES, ___WORD, n, 0);
if (__builtin_expect(result != ___FAL, 1))
  ___init_word_fill(___CAST(___WORD*, ___BODY_AS(result, ___tBOXVALUES)),
                    n,
                    (fill == ___ABSENT) ? ___FIX(0) : fill);

___RESULT = result;

end-of-code
                 k fill)))
    (if result
        result
        (##make-values-slow k fill))))
