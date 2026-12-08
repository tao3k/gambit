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

