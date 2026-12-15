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

