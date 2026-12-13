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

