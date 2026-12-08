
;;;----------------------------------------------------------------------------

;;; Apply.

(define-prim (##apply proc arg1 . rest)

  (##declare (not inline))

  (define (app proc args)
    (##declare (not interrupts-enabled))
    (##c-code #<<end-of-code

     ___SCMOBJ proc;
     ___SCMOBJ args;
     ___SCMOBJ lst;
     ___WORD na;

     ___POP_ARGS2(proc,args)

     lst = args;
     na = 0;

     while (___PAIRP(lst))
       {
         ___PUSH(___CAR(lst))
         lst = ___CDR(lst);
         na++;

         if (na > ___MAX_NB_ARGS)
           {
             ___ADJFP(-na); /* remove pushed arguments */

             ___PUSH_ARGS2(proc,args)

             ___COVER_APPLY_ARGUMENT_LIMIT;

             ___JUMPPRM(___SET_NARGS(2),
                        ___PRMCELL(___G__23__23_raise_2d_number_2d_of_2d_arguments_2d_limit_2d_exception.prm))
           }
       }

     ___POP_ARGS_IN_REGS(na) /* load register arguments */

     ___COVER_APPLY_ARGUMENT_LIMIT_END;

     ___JUMPEXTNOTSAFE(___SET_NARGS(na),proc)

     ___RESULT = ___FAL; /* avoid a warning that ___RESULT is not set */

end-of-code
))

  (if (##pair? rest)

      (let loop ((prev arg1) (lst rest))
        (let ((temp (##car lst)))
          (##set-car! lst prev)
          (let ((tail (##cdr lst)))
            (if (##pair? tail)
                (loop temp tail)
                (begin
                  (##set-cdr! lst temp)
                  (app proc rest))))))

      (app proc arg1)))

;;;----------------------------------------------------------------------------

;;; Closures and subprocedures.

(define-prim (##closure? proc))

(define-prim (##make-closure code nb-closed)
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ code;
___SCMOBJ nb_closed;

___POP_ARGS2(code, nb_closed);

n = ___INT(nb_closed) + 1;

___GC_SAVE1(___ps, code);
___ALLOC_SCMOBJ_INLINE(PROCEDURE, ___WORD, n, 0);
___GC_RESTORE1(___ps, code);

___INIT_SCMOBJ_INLINE(PROCEDURE, ___WORD, ___UWORD, n, code);

___RESULT = result;

___PUSH_ARGS2(code, nb_closed);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-closure code nb-closed))
        result)))
