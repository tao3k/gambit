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
