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

(define-prim (##make-vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___GC_SAVE1(___ps, fill);
___ALLOC_SCMOBJ_INLINE(VECTOR, ___WORD, n, 0);
___GC_RESTORE1(___ps, fill);

if (fill == ___ABSENT) fill = ___FIX(0);

___INIT_SCMOBJ_INLINE(VECTOR, ___WORD, ___UWORD, n, fill);

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-vector k fill))
        result)))

(define-prim (##make-string k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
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
          (##make-string k fill))
        result)))

(define-prim (##make-u8vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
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
          (##make-u8vector k fill))
        result)))

(macro-if-s8vector
(define-prim (##make-s8vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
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
          (##make-s8vector k fill))
        result))))

(macro-if-u16vector
(define-prim (##make-u16vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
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
          (##make-u16vector k fill))
        result))))

(macro-if-s16vector
(define-prim (##make-s16vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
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
          (##make-s16vector k fill))
        result))))

(macro-if-u32vector
(define-prim (##make-u32vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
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
          (##make-u32vector k fill))
        result))))

(macro-if-s32vector
(define-prim (##make-s32vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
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
          (##make-s32vector k fill))
        result))))

(macro-if-u64vector
(define-prim (##make-u64vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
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
          (##make-u64vector k fill))
        result))))

(macro-if-s64vector
(define-prim (##make-s64vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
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
          (##make-s64vector k fill))
        result))))

(macro-if-f32vector
(define-prim (##make-f32vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___GC_SAVE1(___ps, fill);
___ALLOC_SCMOBJ_INLINE(F32VECTOR, ___F32, n, 0);
___GC_RESTORE1(___ps, fill);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE_FLOAT(F32VECTOR, ___F32, n, ___F64UNBOX(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-f32vector k fill))
        result))))

(define-prim (##make-f64vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___GC_SAVE1(___ps, fill);
___ALLOC_SCMOBJ_INLINE(F64VECTOR, ___F64, n, 1); /* align to 64 bits */
___GC_RESTORE1(___ps, fill);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE_FLOAT(F64VECTOR, ___F64, n, ___F64UNBOX(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-f64vector k fill))
        result)))

(define-prim (##make-values k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___GC_SAVE1(___ps, fill);
___ALLOC_SCMOBJ_INLINE(BOXVALUES, ___WORD, n, 0);
___GC_RESTORE1(___ps, fill);

if (fill == ___ABSENT) fill = ___FIX(0);

___INIT_SCMOBJ_INLINE(BOXVALUES, ___WORD, ___UWORD, n, fill);

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-values k fill))
        result)))

