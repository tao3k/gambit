
(define-prim (##type-id type)
  (##unchecked-structure-ref type 1 ##type-type ##type-id))

(define-prim (##type-name type)
  (##unchecked-structure-ref type 2 ##type-type ##type-name))

(define-prim (##type-flags type)
  (##unchecked-structure-ref type 3 ##type-type ##type-flags))

(define-prim (##type-super type)
  (##unchecked-structure-ref type 4 ##type-type ##type-super))

(define-prim (##type-fields type)
  (##unchecked-structure-ref type 5 ##type-type ##type-fields))

(define-prim (##structure-direct-instance-of? obj type-id)
  (and (##structure? obj)
       (##eq? (##type-id (##structure-type obj))
              type-id)))

(define-prim (##structure-instance-of? obj type-id)
  (and (##structure? obj)
       (let loop ((c (##structure-type obj)))
         (if (##eq? (##type-id c) type-id)
           #t
           (let ((super (##type-super c)))
             (and super
                  (loop super)))))))

(define-prim (##type? obj)
  (##structure-instance-of? obj (##type-id ##type-type)))

(define-prim (##structure-type obj)
  (##unchecked-structure-ref obj 0 #f #f))

(define-prim (##structure-type-set! obj type)
  (##unchecked-structure-set! obj type i #f #f))

(define-prim (##make-structure type len)
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ type_;
___SCMOBJ len;

___POP_ARGS2(type_, len);

n = ___INT(len);

___GC_SAVE1(___ps, type_);
___ALLOC_SCMOBJ_INLINE(STRUCTURE, ___WORD, n, 0);
___GC_RESTORE1(___ps, type_);

___INIT_SCMOBJ_INLINE(STRUCTURE, ___WORD, ___UWORD, n, type_);

___RESULT = result;

___PUSH_ARGS2(type_, len);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-structure type len))
        result)))

(define-prim (##structure-length obj))
