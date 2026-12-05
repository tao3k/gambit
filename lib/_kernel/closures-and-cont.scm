;;;============================================================================

;;; File: "_kernel/closures-and-cont.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

;;;============================================================================

(define-prim (##make-machine-code-block x)
  ((c-lambda (scheme-object)
             (pointer void)
     #<<end-of-code

     if (___FIXNUMP(___arg1))
       {
         ___return(___alloc_mem_code (___INT(___arg1)));
       }
     else
       {
         int len = ___INT(___U8VECTORLENGTH(___arg1));
         void *mcb = ___alloc_mem_code (len);
         if (mcb != 0)
           memmove (mcb, ___BODY_AS(___arg1,___tU8VECTOR), len);
         ___return(mcb);
       }

end-of-code
)
   x))

(define-prim (##machine-code-block-ref mcb i)
  ((c-lambda ((nonnull-pointer void) int)
             unsigned-int8
     #<<end-of-code

     ___return(___CAST(___U8*,___arg1)[___arg2]);

end-of-code
)
   mcb
   i))

(define-prim (##machine-code-block-set! mcb i byte)
  ((c-lambda ((nonnull-pointer void) int unsigned-int8)
             void
     #<<end-of-code

     ___CAST(___U8*,___arg1)[___arg2] = ___arg3;

end-of-code
)
   mcb
   i
   byte))

(define-prim (##machine-code-block-exec mcb #!optional (arg1 0) (arg2 0) (arg3 0))
  ((c-lambda ((nonnull-pointer void) scheme-object scheme-object scheme-object)
             scheme-object
     #<<end-of-code

     ___make_executable_mem_code (___arg1); /* mark the machine code block as executable */

     ___return(___CAST(___SCMOBJ (*)(___SCMOBJ, ___SCMOBJ, ___SCMOBJ),___arg1)(___arg2, ___arg3, ___arg4));

end-of-code
)
   mcb
   arg1
   arg2
   arg3))

(define-prim (##machine-code-block-fixup mcb fixup-locs fixup-objs)
  ((c-lambda ((nonnull-pointer void) scheme-object scheme-object)
             scheme-object
     #<<end-of-code

     ___return(___machine_code_block_fixup (___ps, ___arg1, ___arg2, ___arg3));

end-of-code
)
   mcb
   fixup-locs
   fixup-objs))

(define-prim (##machine-code-fixup code fixup-locs fixup-objs)
  (##machine-code-block-fixup
   (##make-machine-code-block code)
   fixup-locs
   fixup-objs))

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

(define-prim (##closure-length closure))
(define-prim (##closure-code closure))
(define-prim (##closure-ref closure index))
(define-prim (##closure-set! closure index val))

(define-prim (##subprocedure? proc))

(define-prim (##subprocedure-id proc)
  (##declare (not interrupts-enabled))
  (##c-code
   "___RESULT = ___subprocedure_id (___ARG1);"
   proc))

(define-prim (##subprocedure-parent proc)
  (##declare (not interrupts-enabled))
  (##c-code
   "___RESULT = ___subprocedure_parent (___ARG1);"
   proc))

(define-prim (##subprocedure-nb-parameters proc)
  (##declare (not interrupts-enabled))
  (##c-code
   "___RESULT = ___subprocedure_nb_parameters (___ARG1);"
   proc))

(define-prim (##subprocedure-nb-closed proc)
  (##declare (not interrupts-enabled))
  (##c-code
   "___RESULT = ___subprocedure_nb_closed (___ARG1);"
   proc))

(define-prim (##make-subprocedure parent id)
  (##declare (not interrupts-enabled))
  (##c-code
   "___RESULT = ___make_subprocedure (___ARG1, ___ARG2);"
   parent
   id))

(define-prim (##subprocedure-parent-info proc)
  (##declare (not interrupts-enabled))
  (##c-code
   "___RESULT = ___subprocedure_parent_info (___ARG1);"
   proc))

(define-prim (##subprocedure-parent-name proc)
  (##declare (not interrupts-enabled))
  (##c-code
   "___RESULT = ___subprocedure_parent_name (___ARG1);"
   proc))

;;;----------------------------------------------------------------------------

;;; Continuation objects.

(define-prim (##continuation-frame cont)
  (let ((frame (##c-code "___RESULT = ___CONTINUATIONFRAME(___ARG1);" cont)))
    (if (or (##eq? frame (macro-end-of-cont-marker))
            (##frame? frame))
      frame
      (begin
        (##gc)
        (##continuation-frame cont)))))

(define-prim (##continuation-frame-set! cont frame)
  (macro-continuation-frame-set! cont frame))

(define-prim (##continuation-denv cont)
  (##declare (not interrupts-enabled))
  (macro-continuation-denv cont))

(define-prim (##continuation-denv-set! cont denv)
  (macro-continuation-denv-set! cont denv))

(define-prim (##frame-ret frame)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___RESULT = ___frame_heap_return_label(___BODY_AS(___ARG1,___tFRAME),
                                          ___ps->internal_return,
                                          0);

end-of-code

   frame))

(define-prim (##continuation-ret cont)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ frame = ___CONTINUATION_FRAME_FIELD(___ARG1);

   if (___TESTTYPE(frame, ___tFRAME))
     {
       /* continuation frame is in the heap */

       ___RESULT = ___frame_heap_return_label(___BODY_AS(frame,___tFRAME),
                                              ___ps->internal_return,
                                              0);
     }
   else
     ___RESULT = ___access_raw_continuation_frame(___ps,frame,___RAW_FRAME_RET,___FAL,___FAL);

end-of-code

   cont))

(define-prim (##return-fs return)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ ra = ___ARG1;
   int fs;

   ___RETN_GET_FS(ra,fs)

   ___RESULT = ___FIX(fs);

end-of-code

   return))

(define-prim (##frame-fs frame)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___frame_descriptor descriptor;

   if (!___decode_heap_frame_descriptor(___BODY_AS(___ARG1,___tFRAME),
                                        ___ps->internal_return,
                                        &descriptor))
     descriptor.fs = 0;

   ___RESULT = ___FIX(descriptor.fs);

end-of-code

   frame))

(define-prim (##continuation-fs cont)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ frame = ___CONTINUATION_FRAME_FIELD(___ARG1);

   if (___TESTTYPE(frame, ___tFRAME))
     {
       /* continuation frame is in the heap */

       ___frame_descriptor descriptor;
       if (!___decode_heap_frame_descriptor(___BODY_AS(frame,___tFRAME),
                                            ___ps->internal_return,
                                            &descriptor))
         descriptor.fs = 0;
       ___RESULT = ___FIX(descriptor.fs);
     }
   else
     ___RESULT = ___access_raw_continuation_frame(___ps,frame,___RAW_FRAME_FS,___FAL,___FAL);

end-of-code

   cont))

(define-prim (##frame-link frame)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___frame_descriptor descriptor;

   if (!___decode_heap_frame_descriptor(___BODY_AS(___ARG1,___tFRAME),
                                        ___ps->internal_return,
                                        &descriptor))
     descriptor.link = -1;

   ___RESULT = ___FIX(descriptor.link+1);

end-of-code

   frame))

(define-prim (##continuation-link cont)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ frame = ___CONTINUATION_FRAME_FIELD(___ARG1);

   if (___TESTTYPE(frame, ___tFRAME))
     {
       /* continuation frame is in the heap */

       ___frame_descriptor descriptor;
       if (!___decode_heap_frame_descriptor(___BODY_AS(frame,___tFRAME),
                                            ___ps->internal_return,
                                            &descriptor))
         descriptor.link = -1;
       ___RESULT = ___FIX(descriptor.link+1);
     }
   else
     ___RESULT = ___access_raw_continuation_frame(___ps,frame,___RAW_FRAME_LINK,___FAL,___FAL);

end-of-code

   cont))

(define-prim (##frame-slot-live? frame i)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   int i = ___INT(___ARG2);
   ___frame_descriptor descriptor;

   if (___decode_heap_frame_descriptor(___BODY_AS(___ARG1,___tFRAME),
                                       ___ps->internal_return,
                                       &descriptor))
     ___RESULT = ___BOOLEAN(___frame_slot_live (&descriptor, i));
   else
     ___RESULT = ___FAL;

end-of-code

   frame
   i))

(define-prim (##continuation-slot-live? cont i)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ frame = ___CONTINUATION_FRAME_FIELD(___ARG1);
   int i = ___INT(___ARG2);

   if (___TESTTYPE(frame, ___tFRAME))
     {
       /* continuation frame is in the heap */

       ___frame_descriptor descriptor;
       if (___decode_heap_frame_descriptor(___BODY_AS(frame,___tFRAME),
                                           ___ps->internal_return,
                                           &descriptor))
         ___RESULT = ___BOOLEAN(___frame_slot_live (&descriptor, i));
       else
         ___RESULT = ___FAL;
     }
   else
     ___RESULT = ___access_raw_continuation_frame(___ps,frame,___RAW_FRAME_LIVE,___ARG2,___FAL);

end-of-code

   cont
   i))

(define-prim (##frame-ref frame i)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   int i = ___INT(___ARG2);
   ___WORD *body = ___BODY_AS(___ARG1,___tFRAME);
   ___frame_descriptor descriptor;

   if (___decode_heap_frame_descriptor(body, ___ps->internal_return, &descriptor))
     ___RESULT = *___frame_heap_slot_ptr(body, &descriptor, i);
   else
     ___RESULT = ___FAL;

end-of-code

   frame
   i))

(define-prim (##frame-set! frame i val)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   int i = ___INT(___ARG2);
   ___WORD *body = ___BODY_AS(___ARG1,___tFRAME);
   ___frame_descriptor descriptor;

   if (___decode_heap_frame_descriptor(body, ___ps->internal_return, &descriptor))
     {
       ___WORD *___fslot = ___frame_heap_slot_ptr(body, &descriptor, i);
       ___GC_WRITE_BARRIER(___ps, ___ARG1, ___fslot, ___ARG3);
       ___WORD_STORE_RELAXED(___fslot, ___ARG3);
     }

   ___RESULT = ___VOID;

end-of-code

   frame
   i
   val))

(define-prim (##continuation-ref cont i)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ cont = ___ARG1;
   int i = ___INT(___ARG2);
   ___SCMOBJ frame = ___CONTINUATION_FRAME_FIELD(cont);

   if (___TESTTYPE(frame, ___tFRAME))
     {
       /* continuation frame is in the heap */

       ___WORD *body = ___BODY_AS(frame,___tFRAME);
       ___frame_descriptor descriptor;
       if (___decode_heap_frame_descriptor(body, ___ps->internal_return, &descriptor))
         ___RESULT = *___frame_heap_slot_ptr(body, &descriptor, i);
       else
         ___RESULT = ___FAL;
     }
   else
     ___RESULT = ___access_raw_continuation_frame(___ps,frame,___RAW_FRAME_REF,___ARG2,___FAL);

end-of-code

   cont
   i))

(define-prim (##continuation-set! cont i val)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ cont = ___ARG1;
   int i = ___INT(___ARG2);
   ___SCMOBJ val = ___ARG3;
   ___SCMOBJ frame = ___CONTINUATION_FRAME_FIELD(cont);

   if (___TESTTYPE(frame, ___tFRAME))
     {
       /* continuation frame is in the heap */

       ___WORD *body = ___BODY_AS(frame,___tFRAME);
       ___frame_descriptor descriptor;
       if (___decode_heap_frame_descriptor(body, ___ps->internal_return, &descriptor))
         {
           ___WORD *___fslot = ___frame_heap_slot_ptr(body, &descriptor, i);
           ___GC_WRITE_BARRIER(___ps, frame, ___fslot, val);
           ___WORD_STORE_RELAXED(___fslot, val);
         }
     }
   else
     ___access_raw_continuation_frame(___ps,frame,___RAW_FRAME_SET,___ARG2,val);

   ___RESULT = cont;

end-of-code

   cont
   i
   val))

(define-prim (##make-frame ret)
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ ret;

___POP_ARGS1(ret);

___RETN_GET_FS(ret, n)

n += 1;

___GC_SAVE1(___ps, ret);
___ALLOC_SCMOBJ_INLINE(FRAME, ___WORD, n, 0);
___GC_RESTORE1(___ps, ret);

___INIT_SCMOBJ_INLINE(FRAME, ___WORD, ___UWORD, n, ret);

___RESULT = result;

___PUSH_ARGS1(ret);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-frame ret))
        result)))

(define-prim (##make-continuation frame denv)
  (##declare (not interrupts-enabled))
  (let ((cont
         (##c-code #<<end-of-code

          ___SCMOBJ frame = ___ARG1;
          ___SCMOBJ denv  = ___ARG2;

#ifdef ___GAMBIT_DEV_RESTORE_PROBE
          ___dev_restore_census_other(___ps,___hp,"kernel-continuation-header");
#endif
          ___hp[0]=___MAKE_HD_WORDS(___CONTINUATION_SIZE,___sCONTINUATION);
          ___ADD_SUBTYPED_ELEM(0,frame);
          ___ADD_SUBTYPED_ELEM(1,denv);
#ifdef ___GAMBIT_DEV_RESTORE_PROBE
          ___hp+=___dev_restore_census_direct(___ps,___hp,(___SIZE_TS)(___CONTINUATION_SIZE+1),"kernel-continuation-bump");
#else
          ___hp+=___CONTINUATION_SIZE+1;
#endif
          ___RESULT = ___GET_SUBTYPED(___CONTINUATION_SIZE);

end-of-code

          frame
          denv)))
    (##check-heap)
    cont))

(define-prim (##continuation-copy cont)
  (##declare (not interrupts-enabled))
  (let ((cont-copy
         (##c-code #<<end-of-code

          ___SCMOBJ cont = ___ARG1;
          ___SCMOBJ frame = ___CONTINUATION_FRAME_FIELD(cont);
          ___SCMOBJ denv  = ___CONTINUATION_DENV_FIELD(cont);

#ifdef ___GAMBIT_DEV_RESTORE_PROBE
          ___dev_restore_census_other(___ps,___hp,"kernel-continuation-header");
#endif
          ___hp[0]=___MAKE_HD_WORDS(___CONTINUATION_SIZE,___sCONTINUATION);
          ___ADD_SUBTYPED_ELEM(0,frame);
          ___ADD_SUBTYPED_ELEM(1,denv);
#ifdef ___GAMBIT_DEV_RESTORE_PROBE
          ___hp+=___dev_restore_census_direct(___ps,___hp,(___SIZE_TS)(___CONTINUATION_SIZE+1),"kernel-continuation-bump");
#else
          ___hp+=___CONTINUATION_SIZE+1;
#endif
          ___RESULT = ___GET_SUBTYPED(___CONTINUATION_SIZE);

end-of-code

          cont)))
    (##check-heap)
    cont-copy))

(define-prim (##continuation-next! cont)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

#define DYNAMIC_ENV_BIND_DENV 2

   ___SCMOBJ cont = ___ARG1;
   ___SCMOBJ frame = ___CONTINUATION_FRAME_FIELD(cont);
   ___SCMOBJ denv  = ___CONTINUATION_DENV_FIELD(cont);
   ___SCMOBJ ra;
   ___SCMOBJ *fp, next_frame;
   int fs;
   int link;

   if (___TESTTYPE(frame, ___tFRAME))
     {
       /* continuation frame is in the heap */

       ___frame_descriptor descriptor;

       ra = ___FIELD(FRAME,frame,0);

       fp = ___BODY_AS(frame,___tFRAME);

       if (!___decode_heap_frame_descriptor(fp, ___ps->internal_return, &descriptor))
         {
           ___RESULT = ___FAL;
         }
       else
         {
           if (ra == ___ps->dynamic_env_bind_return)
             denv = *___frame_heap_slot_ptr(fp, &descriptor, DYNAMIC_ENV_BIND_DENV);

           next_frame = *___frame_heap_link_ptr(fp, &descriptor);

           if (next_frame == ___END_OF_CONT_MARKER)
             ___RESULT = ___FAL;
           else
             {
               ___GC_WRITE_BARRIER_ALWAYS(___ps, cont, &___CONTINUATION_FRAME_FIELD(cont));
               ___WORD_STORE_RELAXED(&___CONTINUATION_FRAME_FIELD(cont), next_frame);
               ___GC_WRITE_BARRIER(___ps, cont, &___CONTINUATION_DENV_FIELD(cont), denv);
               ___WORD_STORE_RELAXED(&___CONTINUATION_DENV_FIELD(cont), denv);
               ___RESULT = cont;
             }
         }
     }
   else
     ___RESULT = ___continuation_next_stack(___ps,cont);

end-of-code

   cont))

(define-prim (##continuation-next cont)
  (##declare (not interrupts-enabled))
  (##continuation-next! (##continuation-copy cont)))

(define-prim (##continuation-last cont)
  (let loop ((cont cont))
    (let ((next (##continuation-next cont)))
      (if next
          (loop next)
          cont))))

(define-prim (##gc-stack-watermark-shaded-frames)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
   ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
   ___WORD total = 0;
   int p;
   for (p = 0; p < vm->processor_count; p++)
     {
       ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(p, vm);
       total += ___WORD_LOAD_ACQUIRE(&pps->mem.stack_watermark_shaded_frames_);
     }
   ___RESULT = ___FIX(total);
end-of-code
  ))

(define-prim (##gc-oneshot-continuation-rewinds)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
   ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
   ___WORD total = 0;
   int p;
   for (p = 0; p < vm->processor_count; p++)
     {
       ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(p, vm);
       total += ___WORD_LOAD_ACQUIRE(&pps->mem.oneshot_rewinds_local_);
     }
   ___RESULT = ___FIX(total);
end-of-code
  ))

(define-prim (##continuation-try-rewind-oneshot! sub-k val fallback)
  (##declare (not interrupts-enabled))
  (if (##c-code #<<end-of-code
   extern int ___try_rewind_oneshot_span(___processor_state, ___SCMOBJ, ___SCMOBJ, ___WORD*, ___WORD, ___WORD*, ___WORD**);
   ___SCMOBJ sub_k = ___ARG1;
   ___SCMOBJ val = ___ARG2;
   ___SCMOBJ tc = ___THREAD_CONTROL_STATE_FIELD(___CURRENTTHREAD);
   ___SCMOBJ escape_k = (tc != ___FAL && ___TESTTYPE(tc, ___tSTRUCTURE))
                        ? ___FIELD(STRUCTURE, tc, 5) : ___FAL;
   ___WORD ra;
   ___WORD *new_fp;
   if (escape_k != ___FAL)
     {
       ___GC_WRITE_BARRIER_ALWAYS(___ps, tc, &___FIELD(STRUCTURE, tc, 5));
       ___WORD_STORE_RELAXED(&___FIELD(STRUCTURE, tc, 5), ___FAL);
     }
   if (___try_rewind_oneshot_span(___ps, sub_k, escape_k, ___fp, ___R0, &ra, &new_fp))
     {
       ___SET_FP(new_fp)
       ___SET_R1(val)
       /* Scrub dead GVM argument registers so reclaimed stack-allocated
        * sub_k cannot survive into a subsequent ___POLL -> ___PUSH_REGS frame. */
#if ___NB_GVM_REGS > 2
       ___SET_R2(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 3
       ___SET_R3(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 4
       ___SET_R4(___FIX(0L))
#endif
       ___JUMPEXTPRM(___NOTHING, ra)
     }
   ___RESULT = ___FAL;
end-of-code
       sub-k val)
      (##void)
      (fallback sub-k val)))

(define-prim (##continuation-try-rewind-prompt! pframe escape-k val)
  (##declare (not interrupts-enabled))
  (if (##c-code #<<end-of-code
   extern int ___try_rewind_prompt_span(___processor_state, ___SCMOBJ, ___WORD*, ___WORD**);
   ___SCMOBJ pframe = ___ARG1;
   ___SCMOBJ escape_k = ___ARG2;
   ___SCMOBJ val = ___ARG3;
   ___WORD ra;
   ___WORD *new_fp;
   if (___try_rewind_prompt_span(___ps, escape_k, &ra, &new_fp))
     {
       /* satb_active_ == 0 is already proven by ___try_rewind_prompt_span, so
        * severing pframe->escape_k cannot enqueue escape_k into SATB and ensures
        * zero heap references remain to the rewound stack-allocated continuation. */
       if (pframe != ___FAL && ___TESTTYPE(pframe, ___tSTRUCTURE))
         ___WORD_STORE_RELAXED(&___FIELD(STRUCTURE, pframe, 4), ___FAL);
       ___SET_FP(new_fp)
       ___SET_R1(val)
       /* Scrub dead GVM argument registers (notably ___R2 = escape_k) so the
        * reclaimed stack-allocated continuation cannot be spilled as a live GC
        * root by a subsequent ___POLL -> handler_stack_limit -> ___PUSH_REGS! */
#if ___NB_GVM_REGS > 2
       ___SET_R2(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 3
       ___SET_R3(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 4
       ___SET_R4(___FIX(0L))
#endif
       ___JUMPEXTPRM(___NOTHING, ra)
     }
   ___RESULT = ___FAL;
end-of-code
       pframe escape-k val)
      (##void)
      (##continuation-return escape-k val)))

(define-prim (##tail-call-with-r0 proc a1 a2)
  (##declare (not interrupts-enabled))
  (proc (##c-code "___RESULT = ___R0;") a1 a2))

