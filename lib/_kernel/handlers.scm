;;;============================================================================

;;; File: "_kernel/handlers.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

;;;============================================================================

;;;----------------------------------------------------------------------------

;;; Kernel handlers.

;; The procedure "##kernel-handlers" is only a container for the kernel
;; handlers.  It must never be called.  The function "___setup" in the
;; file "setup.c" is responsible for setting up the kernel handlers.

(define-prim (##kernel-handlers)

  (##declare (not interrupts-enabled))

  (##c-code #<<end-of-code
/* gambit:kernel-entry handler_sfun_conv_error */

   /*
    * Runtime entry: handler_sfun_conv_error
    *
    * This is the 'Scheme function' conversion error handler.  It is
    * invoked when a data representation conversion error is detected
    * by the C-interface when C is calling a Scheme function.
    */

   ___SCMOBJ handler;

   ___PUSH_ARGS3(___ps->temp1, /* arg 1 = error code, integer */
                 ___ps->temp2, /* arg 2 = error data, #f/string/other */
                 ___VECTORELEM(___ps->temp3, 0)) /* arg 3 = procedure */

   ___COVER_SFUN_CONVERSION_ERROR_HANDLER;

   handler = ___ps->temp4;

   if (___FALSEP(handler))
     ___JUMPPRM(___SET_NARGS(3),
                ___PRMCELL(___G__23__23_raise_2d_sfun_2d_conversion_2d_exception.prm))
   else
     ___JUMPEXTNOTSAFE(___SET_NARGS(3), handler)

end-of-code
)

  (##c-code #<<end-of-code
/* gambit:kernel-entry handler_cfun_conv_error */

   /*
    * Runtime entry: handler_cfun_conv_error
    *
    * This is the 'C function' conversion error handler.  It is invoked
    * when a data representation conversion error is detected by the
    * C-interface when Scheme is calling a C function.
    */

   ___WORD na;
   ___WORD i;
   ___SCMOBJ handler;

   na = ___ps->na;

   /* make space for 3 new arguments (one will replace return address) */

   ___ADJFP((na+1)+2-___FRAME_SPACE(na+1))

   ___SET_R0(___STK(-2)) /* get return address */

   for (i=0; i<na; i++)
     ___SET_STK(-i,___STK(-(i+3))) /* shift arguments up by three */

   ___SET_STK(-(na+2),___ps->temp1) /* arg 1 = error code, integer */
   ___SET_STK(-(na+1),___ps->temp2) /* arg 2 = error data, #f/string/other */
   ___SET_STK(-na,___ps->temp3) /* arg 3 = procedure */

   ___POP_ARGS_IN_REGS(na+3) /* load register arguments */

   ___COVER_CFUN_CONVERSION_ERROR_HANDLER;

   handler = ___ps->temp4;

   if (___FALSEP(handler))
     ___JUMPPRM(___SET_NARGS(na+3),
                ___PRMCELL(___G__23__23_raise_2d_cfun_2d_conversion_2d_exception_2d_nary.prm))
   else
     ___JUMPEXTNOTSAFE(___SET_NARGS(na+3), handler)

end-of-code

   (let () (##declare (not warnings)) (0))) ; create a return point

  (##c-code #<<end-of-code
/* gambit:kernel-entry handler_stack_limit */

   /*
    * Runtime entry: handler_stack_limit
    *
    * This is the stack-limit handler.  It is invoked by the ___POLL(n)
    * macro when the stack limit is reached and when an interrupt is received.
    *
    * This handler checks for which reason it was invoked and dispatches
    * to one of the following procedures:
    *
    *  ##interrupt-handler
    *  ##raise-stack-overflow-exception
    */

   int fs;
   int pending_demand;
   ___SCMOBJ ra;

#ifdef ___HEARTBEAT_USING_POLL_COUNTDOWN

  if (___ps->heartbeat_countdown <= 0)
  {
    ___ps->heartbeat_countdown = ___ps->heartbeat_interval;
    ___raise_interrupt (___INTR_HEARTBEAT);
  }

#endif

   /* Prove the internal return frame before its first store. */

   ra = ___ps->temp1;

   if (!___handler_spill_backed (___ps, ___fp))
     ___group_demand_fail (___ps);

   /* Read the demand while the cursor is still the caller's cursor. */
   pending_demand = ___group_demand_before (___ps, ___fp);

   ___RETI_GET_CFS(ra,fs)

   ___ADJFP(___ROUND_TO_MULT(fs,___FRAME_ALIGN)-fs)

   ___PUSH_REGS /* push all GVM registers (live or not) */
   ___PUSH(ra)  /* push return address */

   ___ADJFP(-___RETI_RA)

   /* GVM registers are now saved in the internal-return frame whose GC map
    * excludes any raw unboxed spill slots; clear live regs before ___W_ALL so
    * mark_registers never scans raw F64 spill bits as Scheme pointers. */
#if ___NB_GVM_REGS > 1
   ___SET_R1(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 2
   ___SET_R2(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 3
   ___SET_R3(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 4
   ___SET_R4(___FIX(0L))
#endif

   ___SET_R0(___ps->internal_return)

   /* check why the handler was called */

   if (___FP_AFTER(___fp,___ps->context->stack_limit)
       || pending_demand==1
       || ___ps->group_demand_active
       || (___ps->heap_limit && ___ps->context->hp>___ps->heap_limit)
       || (___ps->primlock_depth == 0
           && ___EXPECT_FALSE(___WORD_LOAD_RELAXED(&___ps->mem.primlock_gc_deferred_) != 0))
#ifdef ___CALL_GC_FREQUENTLY
       || --___ps->mem.gc_calls_to_punt_ < 0
#endif
      )
     {
       ___BOOL overflow;
       int limit_kind = 0;

       ___COVER_STACK_LIMIT_HANDLER_STACK_LIMIT;

       ___FRAME_STORE_RA(___R0)
       ___W_ALL
       /* The soft stack limit is only a poll. The section still holds
        * frames down to its hard edge, so do not census for that gap. */
       if (___FP_AFTER(___fp,___ps->context->stack_limit) &&
           ___ps->mem.alloc_stack_limit_ &&
           !___FP_AFTER(___fp,___ps->mem.alloc_stack_limit_+___MSECTION_FUDGE))
         ___ps->context->stack_limit=___ps->mem.alloc_stack_limit_+___MSECTION_FUDGE;
       if (pending_demand!=1
           && !___ps->group_demand_active
           && !___FP_AFTER(___fp,___ps->context->stack_limit)
           && !(___ps->primlock_depth == 0
                && ___WORD_LOAD_RELAXED(&___ps->mem.primlock_gc_deferred_) != 0)
           && (!(___ps->heap_limit && ___ps->context->hp>___ps->heap_limit)
               || ___heap_continue_on_free_section(___ps)))
         overflow = 0;
       else
         {
           limit_kind = ___stack_limit (___PSPNC);
           overflow = limit_kind && ___garbage_collect (___PSP 0);
         }
       ___group_demand_after(___ps, overflow);
       ___R_ALL
       ___SET_R0(___FRAME_FETCH_RA)

       if (overflow || ___group_demand_blocked(___ps))
         {
           ___group_demand_retire(___ps);
           ___COVER_STACK_LIMIT_HANDLER_HEAP_OVERFLOW;
           if (limit_kind == 2)
             ___JUMPPRM(___SET_NARGS(0),
                        ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
           else
             ___JUMPPRM(___SET_NARGS(0),
                        ___PRMCELL(___G__23__23_raise_2d_stack_2d_overflow_2d_exception.prm))
         }
     }

   /* A write-group demand is a backing service, not an interrupt poll.
    * Likewise, while a processor holds any primitive spinlock (primlock_depth > 0),
    * dispatching ##interrupt-handler -> ##thread-heartbeat! would self-deadlock on
    * CURRENTPROCESSOR. Returning directly to internal_return preserves critical
    * sections and leaves pending interrupts armed for the next genuine poll. */
   if (pending_demand == 1 || ___ps->group_demand_active || ___ps->primlock_depth > 0)
     {
       ___refresh_interrupts_pstate (___ps);
       ___JUMPEXTPRM(___NOTHING, ___R0)
     }

   /* handle interrupts */

   ___JUMPPRM(___SET_NARGS(0),
              ___PRMCELL(___G__23__23_interrupt_2d_handler.prm))

end-of-code

   (let () (##declare (not warnings)) (0))) ; create a return point

  (##c-code #<<end-of-code
/* gambit:kernel-entry handler_heap_limit */

   /*
    * Runtime entry: handler_heap_limit
    *
    * This is the heap-limit handler.  It is invoked by the ___CHECK_HEAP(n,m)
    * macro when the heap pointer reaches the end of the current msection.
    *
    * This handler simply calls ##check-heap.
    */

   int fs;
   ___SCMOBJ ra;

   /* Prove the internal return frame before its first store. */

   ra = ___ps->temp1;

   if (!___handler_spill_backed (___ps, ___fp))
     ___group_demand_fail (___ps);

   ___RETI_GET_CFS(ra,fs)

   ___ADJFP(___ROUND_TO_MULT(fs,___FRAME_ALIGN)-fs)

   ___PUSH_REGS /* push all GVM registers (live or not) */
   ___PUSH(ra)  /* push return address */

   ___ADJFP(-___RETI_RA)

#if ___NB_GVM_REGS > 1
   ___SET_R1(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 2
   ___SET_R2(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 3
   ___SET_R3(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 4
   ___SET_R4(___FIX(0L))
#endif

   ___SET_R0(___ps->internal_return)

   /* tail call to ##check-heap */

   ___COVER_HEAP_LIMIT_HANDLER_END;

   ___JUMPPRM(___SET_NARGS(0),
              ___PRMCELL(___G__23__23_check_2d_heap.prm))

end-of-code

   (let () (##declare (not warnings)) (0))) ; create a return point

  (##c-code #<<end-of-code
/* gambit:kernel-entry handler_not_proc */

   /*
    * Runtime entry: handler_not_proc
    *
    * This is the call to nonprocedure handler.  It is invoked when
    * there is an attempt to call an object that is not a procedure.
    *
    * This handler simply tail calls ##apply-with-procedure-check-nary
    * (i.e. the continuation will be the same as that of the faulty call).
    * The arguments are the object that was in operator position followed
    * by the arguments of the faulty call.
    */

   ___WORD na;
   ___WORD i;

   na = ___ps->na;

   ___PUSH_ARGS_IN_REGS(na) /* save all arguments that are in registers */
   ___PUSH(___FIX(0))       /* make space for operator */

   for (i=0; i<na; i++)
     ___SET_STK(-i,___STK(-(i+1))) /* shift arguments up by one */

   ___SET_STK(-na,___ps->temp1) /* set operator argument */

   ___POP_ARGS_IN_REGS(na+1) /* load register arguments */

   ___COVER_NONPROC_HANDLER_END;

   ___JUMPPRM(___SET_NARGS(na+1),
              ___PRMCELL(___G__23__23_apply_2d_with_2d_procedure_2d_check_2d_nary.prm))

end-of-code

   (let () (##declare (not warnings)) (0))) ; create a return point

  (##c-code #<<end-of-code
/* gambit:kernel-entry handler_not_proc_glo */

   /*
    * Runtime entry: handler_not_proc_glo
    *
    * This is the call to global nonprocedure handler.  It is invoked
    * when there is an attempt to call an object that is not a procedure
    * that is bound to a global variable.
    *
    * This handler simply tail calls ##apply-global-with-procedure-check-nary
    * or ##apply-with-procedure-check-nary (i.e. the continuation will
    * be the same as that of the faulty call).
    * ##apply-global-with-procedure-check-nary is called when the global
    * variable's name is known (in this case the arguments are the variable's
    * name followed by the arguments of the faulty call).  Otherwise,
    * ##apply-with-procedure-check-nary is called and the arguments are the
    * object that was in operator position followed by the arguments of the
    * faulty call.
    */

   ___WORD na;
   ___WORD i;
   ___SCMOBJ result;
   ___SCMOBJ handler;

   na = ___ps->na;

   ___PUSH_ARGS_IN_REGS(na) /* save all arguments that are in registers */
   ___PUSH(___FIX(0))       /* make space for operator */

   for (i=0; i<na; i++)
     ___SET_STK(-i,___STK(-(i+1))) /* shift arguments up by one */

   result = ___WORD_LOAD_ACQUIRE(&___GLOCELL(___CAST(___glo_struct*,___ps->temp4)->val));
   handler = ___PRMCELL(___G__23__23_apply_2d_with_2d_procedure_2d_check_2d_nary.prm);

#if 0

   i = ___INT(___VECTORLENGTH(___symbol_table)) - 1;

   while (i > 0)
     {
       ___SCMOBJ probe = ___VECTORELEM(___symbol_table, i);

       while (probe != ___NUL)
         {
           if (___CAST(___glo_struct*,___ps->temp4) == ___GLOBALVARSTRUCT(probe))
             {
               ___COVER_GLOBAL_NONPROC_HANDLER_FOUND;
               result = probe;
               handler = ___PRMCELL(___G__23__23_apply_2d_global_2d_with_2d_procedure_2d_check_2d_nary.prm);
               break;
             }
           ___COVER_GLOBAL_NONPROC_HANDLER_NEXT;
           probe = ___SYMKEY_NEXT_FIELD(probe);
         }
       i--;
     }

#endif

   ___SET_STK(-na,result) /* set operator argument */

   ___POP_ARGS_IN_REGS(na+1) /* load register arguments */

   ___COVER_GLOBAL_NONPROC_HANDLER_END;

   ___JUMPPRM(___SET_NARGS(na+1),handler)

end-of-code

   (let () (##declare (not warnings)) (0))) ; create a return point

  (##c-code #<<end-of-code
/* gambit:kernel-entry handler_wrong_nargs */

   /*
    * Runtime entry: handler_wrong_nargs
    *
    * This is the wrong number of arguments handler.  It is invoked when
    * a procedure is called with a number of arguments that it does not
    * accept.
    *
    * This handler simply tail calls
    * ##raise-wrong-number-of-arguments-exception (i.e. the continuation
    * will be the same as that of the faulty call).  The arguments are the
    * object that was in operator position followed by the arguments of
    * the faulty call.
    */

   ___WORD na;
   ___WORD i;

   na = ___ps->na;

   ___PUSH_ARGS_IN_REGS(na) /* save all arguments that are in registers */
   ___PUSH(___FIX(0))       /* make space for operator */

   for (i=0; i<na; i++)
     ___SET_STK(-i,___STK(-(i+1))) /* shift arguments up by one */

   /* ___ps->temp1 points to the entry point of the procedure */

   if (___HD_TYP(___SUBTYPED_HEADER(___ps->temp1)) == ___PERM)
     {
       ___COVER_WRONG_NARGS_HANDLER_NONCLOSURE;
       ___SET_STK(-na,___ps->temp1) /*set operator argument when nonclosure*/
     }
   else
     {
       ___COVER_WRONG_NARGS_HANDLER_CLOSURE;
       ___SET_STK(-na,___SELF) /* set operator argument when closure */
     }

   ___POP_ARGS_IN_REGS(na+1) /* load register arguments */

   ___JUMPPRM(___SET_NARGS(na+1),
              ___PRMCELL(___G__23__23_raise_2d_wrong_2d_number_2d_of_2d_arguments_2d_exception_2d_nary.prm))

end-of-code

   (let () (##declare (not warnings)) (0))) ; create a return point

  (##c-code #<<end-of-code
/* gambit:kernel-entry handler_force */

   /*
    * Runtime entry: handler_force
    *
    * This is the force handler.  It is invoked when a promise is forced.
    */

   ___SCMOBJ ra;
   ___SCMOBJ promise;
   int fs;

   ra = ___ps->temp1;
   promise = ___ps->temp2;

   /* setup internal return continuation frame */

   ___RETI_GET_CFS(ra,fs)

   ___ADJFP(___ROUND_TO_MULT(fs,___FRAME_ALIGN)-fs)

   ___PUSH_REGS /* push all GVM registers (live or not) */
   ___PUSH(ra)  /* push return address */

   ___ADJFP(-___RETI_RA)

#if ___NB_GVM_REGS > 2
   ___SET_R2(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 3
   ___SET_R3(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 4
   ___SET_R4(___FIX(0L))
#endif

   ___SET_R0(___ps->internal_return)

   /* tail call to ##force-out-of-line */

   ___PUSH_ARGS1(promise)

   ___JUMPPRM(___SET_NARGS(1),
              ___PRMCELL(___G__23__23_force_2d_out_2d_of_2d_line.prm))

end-of-code

   (let () (##declare (not warnings)) (0))) ; create a return point

  (let ((stack-marker (##first-argument 0)))
    (##c-code #<<end-of-code
/* gambit:kernel-entry handler_return_to_c */

     /*
      * Runtime entry: handler_return_to_c
      *
      * This is the return to C handler.  It is invoked when control
      * must return to C (i.e. back from the call to ___call).
      *
      * Note that the continuation frame is not removed from the stack (it
      * contains the stack marker which is needed by ___call).
      */

     ___SCMOBJ unwind_destination = ___STK(2-___FRAME_SPACE(2));

#ifndef ___SINGLE_THREADED_VMS

     if (!___FIXEQ(___VECTORELEM(unwind_destination, 1),
                   ___FIX(___PROCESSOR_ID(___ps,___VMSTATE_FROM_PSTATE(___ps)))))
       {
         /* not the same processor that created frame; preserve return value in R1 */
         ___SCMOBJ ret_val = ___R1;
         ___SCMOBJ target_id = ___VECTORELEM(unwind_destination, 1);
         ___COVER_RETURN_TO_C_HANDLER_WRONG_PROCESSOR;
         ___SET_R0(___ps->handler_return_to_c)
         ___PUSH_ARGS2(ret_val, target_id)
         ___JUMPPRM(___SET_NARGS(2),
                    ___PRMCELL(___G__23__23_c_2d_return_2d_on_2d_other_2d_processor.prm))
       }
     else

#endif

     if (___FALSEP(___VECTORELEM(unwind_destination, 0)))
       {
         /* not first return */
         ___COVER_RETURN_TO_C_HANDLER_MULTIPLE_RETURN;
         ___SET_R0(___ps->handler_return_to_c)
         ___JUMPPRM(___SET_NARGS(0),
                    ___PRMCELL(___G__23__23_raise_2d_multiple_2d_c_2d_return_2d_exception.prm))
       }
     else
       {
         ___COVER_RETURN_TO_C_HANDLER_FIRST_RETURN;
         ___FRAME_STORE_RA(___ps->handler_return_to_c)
         ___W_ALL
         ___throw_error (___PSP ___FIX(___UNWIND_C_STACK));  /* jump back inside ___call */
       }

end-of-code

     (let () (##declare (not warnings)) (0))) ; create a return point with a
                                              ; frame having the same format as
                                              ; the one created by ___call
    (##first-argument stack-marker))

  (##c-code #<<end-of-code
/* gambit:kernel-entry handler_break */

   /*
    * Runtime entry: handler_break
    *
    * This is the break handler.  It is invoked when a procedure
    * attempts to return to its caller and the caller's stack frame
    * is not on top of the stack because it has been captured or
    * the frame was created following a stack section overflow.
    *
    * At this point the callee will have cleaned up the stack so that the
    * frame pointer (___fp) points to the break frame.  The break frame
    * contains a pointer to the caller's continuation frame, which
    * contains the address in the caller where control will return (the
    * return address ret_adr1).  The caller's continuation frame can either
    * be in the stack or in the heap.  The two situations are depicted below:
    *
    *              STACK                      STACK              HEAP
    *          |            |             |            |               caller's
    *          +------------+             +------------+    +------------+frame
    *  ___fp ->| call frame ---+  ___fp ->| call frame ---->|    HEAD    |
    *          |<ALIGN PAD> |  |          |<ALIGN PAD> |    |  ret_adr1  |
    *          +------------+  |          +------------+    |  slot fs   |
    *          |     .      |  |          |     .      |    |    ...     |
    *          |     .      |  |          |     .      |    | slot link ----+
    *          |     .      |  |          |     .      |    |    ...     |  |
    *          |     .      |  |          |     .      |    |  slot 1    |  |
    *          +------------+  |          |            |    +------------+  |
    *          |  ret_adr1  |<-+          |            |                    |
    *          |  RESERVED  |             |            |                    |
    * caller's |  slot fs   |             |            |                    |
    * frame    |    ...     |             |            |                    |
    *          |  ret_adr2  |             |            |                    |
    *          |    ...     |             |            |                    |
    *          |  slot 1    |             |     .      |    +------------+  |
    *          +------------+             |     .      |    |    HEAD    |<-+
    *          |  RESERVED  |             |     .      |    |  ret_adr2  |
    *          |    ...     |             |     .      |    |    ...    ----+
    *          +------------+             +------------+    +------------+  |
    *                                                                       V
    *                                                                      ...
    *
    * These cases are distinguished by the tag on the pointer to the
    * caller's frame (i.e. 'call frame').
    *
    * If the break frame was created following a stack section overflow
    * it will be the first of a new stack section.  In this case the break
    * handler simply sets the stack pointer to the caller's frame and
    * resumes execution at the return address in the caller's frame.
    *
    * Otherwise, the break handler puts a copy of the caller's frame on
    * the top of the stack except that the slot 'link' is set to the
    * address of the break handler.  The frame pointer in the break frame
    * is modified so that it points to the frame of the caller's caller.
    * Finally a jump to the return address in the caller's frame (ret_adr1)
    * is performed.  At that point the stack will be in the following state
    * respectively:
    *
    *              STACK                      STACK              HEAP
    *          |            |             |            |
    *          +------------+             +------------+
    *  ___fp ->|  RESERVED  |     ___fp ->|  RESERVED  | ^
    *          |  slot fs   |             |  slot fs   | |
    *          |    ...     |             |    ...     | | ADDED BY BREAK
    *          | break hdlr |             | break hdlr | | HANDLER
    *          |    ...     |             |    ...     | |
    *          |  slot 1    |             |  slot 1    | v
    *          +------------+             +------------+
    *          |new call fr.---+          |new call fr.--+  +------------+
    *          |<ALIGN PAD> |  |          |<ALIGN PAD> | |  |    HEAD    |
    *          +------------+  |          +------------+ |  |  ret_adr1  |
    *          |     .      |  |          |     .      | |  |  slot fs   |
    *          |     .      |  |          |     .      | |  |    ...     |
    *          |     .      |  |          |     .      | |  | slot link ----+
    *          |     .      |  |          |     .      | |  |    ...     |  |
    *          +------------+  |          |            | |  |  slot 1    |  |
    *          |  ret_adr1  |  |          |            | |  +------------+  |
    *          |  RESERVED  |  |          |            | |                  |
    *          |  slot fs   |  |          |            | |                  |
    *          |    ...     |  |          |            | |                  |
    *          |  ret_adr2  |  |          |            | |                  |
    *          |    ...     |  |          |            | |                  |
    *          |  slot 1    |  |          |     .      | |  +------------+  |
    *          +------------+  |          |     .      | +->|    HEAD    |<-+
    *          |  ret_adr2  |<-+          |     .      |    |  ret_adr2  |
    *          |    ...     | (see note)  |     .      |    |    ...    ----+
    *          +------------+             +------------+    +------------+  V
    *                                                                      ...
    *
    * Note that in the first case, the pointer to the caller's frame is
    * normally advanced to the frame following the caller's frame and the
    * return address ret_adr2 is saved in it.  However, if the frame
    * following the caller's frame is a break frame, then the content of
    * that break frame is copied to the topmost break frame.  This
    * ensures that break frames never contain pointers to other break
    * frames which is needed to properly implement tail-calls.
    */

   int fs;
   int link;
   int i;
   ___SCMOBJ *fp;
   ___SCMOBJ ra1;
   ___SCMOBJ ra2;
   ___SCMOBJ cf;

   cf = ___STK(-___BREAK_FRAME_NEXT); /* pointer to caller's frame */

   if (!___TESTTYPE(cf, ___tFRAME))
     {
       /* caller's frame is in the stack */

       /* cf can't be equal to the end of continuation marker */

       fp = ___CAST(___SCMOBJ*,cf);

       ___W_FP
       ra1 = ___stack_overflow_undo_if_possible (___PSPNC);
       ___R_FP

       if (ra1 == ___FAL)
         {
           ___WORD *fp_tmp = ___fp;
           ra1 = ___restore_stack_break_frame (___ps, fp, &fp_tmp);
           ___fp = fp_tmp;
         }
     }
   else
     {
       /* caller's frame is in the heap */

       ___frame_descriptor fd;

       {
         fp = ___BODY_AS(cf,___tFRAME); /* get pointer to frame's body */
         ra1 = fp[___FRAME_RA];
         if (!___decode_heap_frame_descriptor(fp, ___ps->internal_return, &fd))
           ___group_demand_fail(___ps);
         fs = fd.fs;
         link = fd.link;
         if (ra1 == ___ps->internal_return)
           {
             ___COVER_BREAK_HANDLER_HEAP_RETI;
           }
         else
           {
             ___COVER_BREAK_HANDLER_HEAP_RETN;
           }
       }

       {
         extern int ___stack_adjust_fits(___processor_state, ___WORD *, ___SIZE_TS);
         /* Copying the heap frame moves fp by the whole aligned frame.
          * Refuse before the first store when that distance is outside
          * the owned stack span. */
         if (!___stack_adjust_fits(___ps, ___fp,
                                   ___CAST(___SIZE_TS,___FRAME_SPACE(fs))))
           ___group_demand_fail(___ps);
       }

       fp += fs+1; /* get base of frame */

       for (i=fs; i>0; i--)
         ___SET_STK(i,___FP_STK(fp,i))

       ___SET_STK(-___BREAK_FRAME_NEXT,___STK(link+1))
       ___SET_STK(link+1,___ps->handler_break)

       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0))
         {
           ___frame_root_cursor cursor = ___frame_ordinary_root_begin (&fd);
           int first, past;
           while (___frame_root_next_run (&cursor, &first, &past))
             ___EXT(___gc_satb_barrier_range)(___ps, &___STK(past - 1),
                                              ___CAST(___SIZE_TS, past - first));
           ___WORD_STORE_RELAXED(&___ps->mem.stack_watermark_shaded_frames_,
                                 ___ps->mem.stack_watermark_shaded_frames_ + 1);
         }

       ___ADJFP(___FRAME_SPACE(fs))
     }

   ___JUMPEXTPRM(___NOTHING,ra1)

end-of-code

   (let () (##declare (not warnings)) (0))) ; create a return point

  (##c-code #<<end-of-code
/* gambit:kernel-entry internal_return */

   /*
    * Runtime entry: internal_return
    *
    * This is the internal return handler.  It is invoked when an
    * internal return point is returned to.
    *
    * Internal return points are used by the compiler when some routine
    * (e.g.  garbage collector) has to be called but it would be space
    * inefficient to generate the code to construct a normal continuation
    * frame (all the live GVM registers would have to be pushed on the
    * stack).  With internal return points it is not necessary for the
    * caller to save the live GVM registers before the routine is called,
    * and restore the GVM registers when the routine returns.  Instead it
    * is the called routine which saves and restores all the registers.
    *
    * The continuation frame for an internal return point has this layout:
    *
    *              STACK
    *          |            |
    *          +------------+
    *  ___fp ->|  RESERVED  | ^ <-- added to make stack and heap length equal
    *          |<ALIGN PAD> | | <-- words added for alignment of frame
    *          |  ret_adr   | | <-- internal return address (back to caller)
    *          | GVM reg N  | | ADDED BY ROUTINE
    *          |    ...     | |
    *          | GVM reg 0  | |
    *          |<ALIGN PAD> | v <-- to force known offset from ___fp to ret_adr
    *          |  slot fs   | ^
    *          |    ...     | | PUT ON STACK BY CALLER OF ROUTINE
    *          |  slot 1    | v
    *          +------------+
    *          |    ...     |
    */

   int fs;
   ___SCMOBJ ira;
#ifdef ___GAMBIT_REST_OBSERVATION
   ___WORD *gate2_handler_fp = ___fp;
#endif

   /* save result in case we are returning from ##force-out-of-line */

   ___ps->temp2 = ___R1;

   /* make ___fp point to internal return address */

   ___ADJFP(___RETI_RA)

   /* pop return address and all GVM registers */

   ira = ___POP;
   ___POP_REGS

   /* get number of slots put on stack by caller */

   ___RETI_GET_CFS(ira,fs)

   /* adjust ___fp so that slot fs is on top of stack */

   ___ADJFP(fs-___ROUND_TO_MULT(fs,___FRAME_ALIGN))

#ifdef ___GAMBIT_REST_OBSERVATION
   {
     extern void ___gate2_unwound(___processor_state, ___WORD *, ___WORD *, int);
     ___gate2_unwound(___ps, gate2_handler_fp, ___fp, fs);
   }
#endif

   /* The handler published its frame cursor before this pop. Keep the
    * restored caller cursor beside that saved value. */
   {
     extern void ___group_demand_note_return_fp(___processor_state, ___WORD *);
     ___group_demand_note_return_fp(___ps, ___fp);
   }

   /* jump to internal return point */

   ___COVER_INTERNAL_RETURN_HANDLER_END;

   ___JUMPEXTPRM(___NOTHING,ira)

end-of-code

   (let () (##declare (not warnings)) (0))) ; create a return point
)


;; Dedicated physical hosts for the hot rest/keyword parameter handlers.
;; Keeping each handler in its own procedure lets the C compiler size each
;; stack frame and callee-saved register set independently of the cold handlers.

(define-prim (##kernel-handler-get-rest-slow)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   /*
    * Runtime entry: handler_get_rest
    *
    * This is the rest parameter handler.  It is invoked when a
    * rest parameter must be constructed.
    */

   ___WORD np;
   ___WORD na;
   ___WORD i;
   ___SCMOBJ rest_param_list;

   np = ___PRD_NBPARMS(___SUBTYPED_HEADER(___ps->temp1));
   na = ___ps->temp2;
   ___ps->na = na; /* args already pushed by fast host */

   if (na < np-1)
     {
       ___COVER_REST_PARAM_HANDLER_WRONG_NARGS;

       ___PUSH(___FIX(0)) /* make space for operator */

       for (i=0; i<na; i++)
         ___SET_STK(-i,___STK(-(i+1))) /* shift arguments up by one */

       ___SET_STK(-na,___ps->temp1) /* set operator argument */

       ___POP_ARGS_IN_REGS(na+1) /* load register arguments */

       ___JUMPPRM(___SET_NARGS(na+1),
                  ___PRMCELL(___G__23__23_raise_2d_wrong_2d_number_2d_of_2d_arguments_2d_exception_2d_nary.prm))
     }

   rest_param_list = ___NUL;

   i = na - np + 1;

   /* Admission is the complete demand, including np and one vector word.
    * False writes nothing and may recover; the pair loop still emits only i
    * pairs after a true result. */
   /* Publish live cursors only when hooks/observation are active or on slow path. */
   ___BOOL rest_fast = ___rest_hooks_gate_closed();
#if !defined(___GAMBIT_REST_OBSERVATION) && !defined(___GAMBIT_DEV_RESTORE_PROBE)
   if (__builtin_expect(rest_fast &&
                        ___rest_fast_grant_fits_gated(___ps, ___hp, ___fp, i, np, 1, 1), 1))
     {
       ___WORD *hp_cur = ___hp;
       ___WORD *fp_cur = ___fp;
       rest_param_list = ___rest_build_pairs_fast(&hp_cur, &fp_cur, i);
       ___hp = hp_cur;
       ___COVER_REST_PARAM_HANDLER_NO_NEED_TO_GC;
       ___FP_PUSH(fp_cur, rest_param_list)
       ___fp = fp_cur;
       ___POP_ARGS_IN_REGS(np)
       ___JUMPEXTPRM(___SET_NARGS(-1),___ps->temp1)
     }
#endif
   ___activation_record *held = 0;
   ___WORD held_epoch = 0;
#ifdef ___GAMBIT_REST_OBSERVATION
   ___W_HEAP
   ___W_FP
   ___rest_observation_form(1);
#endif
   if (__builtin_expect(!rest_fast, 0))
     {
       ___W_HEAP
       ___W_FP
       ___rest_note_attempt_entry(___ps, ___hp, ___fp);
     }
   if (!___rest_fast_grant_fits_gated(___ps, ___hp, ___fp, i, np, 1, rest_fast))
     {
       ___BOOL overflow;
       ___SCMOBJ repaired=___ps->temp1;
       ___WORD *caller;
       int frame_fs, frame_link;
       rest_fast = 0;
       ___W_HEAP
       ___W_FP

       ___COVER_REST_PARAM_HANDLER_NEED_TO_GC;
       /* Nine words against a ten-word demand, and the hard tail is no
        * larger. Refuse before a root window, collection, extension, or
        * pair store. */
       if (___rest_planted_short() &&
           ___rest_one_word_short(___ps, ___hp, ___fp, i, np, 1) &&
           ___rest_physical_tail_short(___ps, i, np))
         {
           ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 9, i);
           ___rest_disarm_attempt();
           ___JUMPPRM(___SET_NARGS(0),
                      ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
         }
       /* The soft cursor was clipped below this section's owned hard tail,
        * which already holds the complete demand. Publish that edge and admit
        * before any root window, section refill, or pair store. */
       if (!___rest_attempt_blocked() &&
           ___ps->heap_limit &&
           ___ps->mem.alloc_heap_limit_ &&
           (___SIZE_TS)(___ps->mem.alloc_heap_limit_ - ___ps->mem.alloc_heap_start_) > ___MSECTION_FUDGE &&
           ___ps->heap_limit < ___ps->mem.alloc_heap_limit_ - ___MSECTION_FUDGE &&
           !___rest_physical_tail_short(___ps, i, np) &&
           ___rest_publish_owned_soft_edge(___ps, i, np))
         {
           ___R_HEAP
           if (___rest_fast_grant_fits(___ps, ___hp, ___fp, i, np, 1))
             goto rest_ordinary_admitted;
         }
       if (___rest_attempt_blocked())
         {
           ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 1, i);
           ___ADJFP(-na)
           ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
           ___W_FP
           ___rest_disarm_attempt();
           ___JUMPPRM(___SET_NARGS(0),
                      ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
         }
       /* Current heap msection is physically short. When no hooks or planted
        * shorts are active, first attempt processor-local nursery compaction
        * in-place (zero STW, zero heap growth) before consuming a free nursery
        * section or entering root-window custody and global collection. */
       if (!___rest_planted_short() &&
           ___rest_hooks_gate_closed() &&
           ___rest_physical_tail_short(___ps, i, np))
         {
           ___BOOL local_ok;
           ___W_ALL
           local_ok = ___rest_try_local_nursery_gc(
                        ___ps, ___fp, na, ___R0,
                        &___ps->temp1, 0, 0, i, np, 1);
           ___R_ALL
           repaired = ___ps->temp1;
           if (local_ok && ___rest_fast_grant_fits(___ps, ___hp, ___fp, i, np, 1))
             goto rest_ordinary_admitted;
         }
       /* Current heap msection is physically short. First try a zero-growth
        * TLAB refill from already-budgeted free nursery msections (matching
        * ___heap_limit) so rest calls do not force a whole-heap GC per 512 KiB
        * section. Once free nursery sections are exhausted, enter root-window
        * custody and genuine collection. */
       if (!___rest_planted_short() &&
           ___rest_physical_tail_short(___ps, i, np) &&
           ___rest_take_free_section(___ps, i, np, 1))
         {
           ___R_HEAP
           if (___rest_fast_grant_fits(___ps, ___hp, ___fp, i, np, 1))
             goto rest_ordinary_admitted;
         }
       /* Before runtime GC admission is open, grow/extend directly; once
        * admitted, enter root-window custody and collection. */
       if (!___lifecycle_gc_admitted(___ps) &&
           !___rest_planted_short() &&
           ___rest_physical_tail_short(___ps, i, np) &&
           ___rest_extend_interval(___ps, i, np))
         {
           ___R_HEAP
           if (___rest_fast_grant_fits(___ps, ___hp, ___fp, i, np, 1))
             goto rest_ordinary_admitted;
         }
       if (np<1 ||
           !___rest_root_window(___ps, ___fp, ___ps->temp1, na, 0, 0,
                                np-1, 0, i, np, 0, &held, &held_epoch))
         {
           ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 3, i);
           ___ADJFP(-na)
           ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
           ___W_FP
           ___rest_disarm_attempt();
           ___JUMPPRM(___SET_NARGS(0),
                      ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
         }
       if (!___rest_caller_chain(___fp, na, ___R0,
                                 (___ps->mem.alloc_stack_limit_
                                  ? ___ps->mem.alloc_stack_limit_
                                  : ___ps->context->stack_limit),
                                 ___ps->context->stack_break,
                                 ___ps->internal_return))
         {
           /* False is invalid source evidence or an incomplete logical
            * walk. It does not authorize a destination extension. */
           ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 5, i);
           ___ADJFP(-na)
           ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
           ___W_FP
           ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
           ___rest_disarm_attempt();
           ___JUMPPRM(___SET_NARGS(0),
                      ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
         }
       {
           ___WORD *saved_fp=___fp;
           ___WORD *parent=___fp+na;
           ___rest_observation_note_saved_fp(___ps, held, held_epoch, saved_fp, parent);
           ___FP_SET_STK(parent,-___FRAME_STACK_RA,___R0)
           ___fp=parent;
           ___W_ALL
           {
             /* Collection may recover space already assigned. A new
              * section is a later grant, not a reason to skip GC. */
             ___rest_note_before_collect();
             overflow=___garbage_collect(___PSP 0);
           }
           ___R_ALL
           ___SET_R0(___FRAME_FETCH_RA)
           if (!overflow)
             {
               ___W_ALL
               if (___heap_limit(___PSPNC))
                 {
                   ___rest_note_before_collect();
                   overflow=___garbage_collect(___PSP 0);
                 }
               ___R_ALL
               ___SET_R0(___FRAME_FETCH_RA)
             }
           if (overflow ||
               !___rest_stack_slots_fit(___ps, ___fp, na))
             {
               ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 4, i);
               ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
               ___W_FP
               ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
               ___rest_disarm_attempt();
               ___JUMPPRM(___SET_NARGS(0),
                          ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
             }
           ___ADJFP(na)
           ___rest_observation_note_saved_fp(___ps, held, held_epoch, ___fp, ___fp);
           ___rest_observation_note_return_fp(___ps, held, held_epoch, ___fp);
           ___R_HEAP
           ___W_FP
         }
       ___rest_note_attempt_acquired(___ps, ___hp, ___fp);
       if (!___rest_reload_window(___ps, ___fp, held, held_epoch, na, 0, 0,
                                  &repaired))
         {
           /* Root reload failed. This is not a destination shortage. */
           ___rest_note_attempt_view(___ps, held, held_epoch, ___fp);
           ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 6, i);
           ___ADJFP(-na)
           ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
           ___W_FP
           ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
           ___rest_disarm_attempt();
           ___JUMPPRM(___SET_NARGS(0),
                      ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
         }
       if (!___rest_stack_slots_fit(___ps, ___fp, 1))
         {
           /* Stack slots are short. Do not extend the heap. */
           ___rest_note_attempt_view(___ps, held, held_epoch, ___fp);
           ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 7, i);
           ___ADJFP(-na)
           ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
           ___W_FP
           ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
           ___rest_disarm_attempt();
           ___JUMPPRM(___SET_NARGS(0),
                      ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
         }
       if (!___rest_grant_fits(___ps, ___hp, ___fp, i, np, 1))
         {
           /* The returned heap view is still short. Soft quota alone is
            * not a section contest. Only a short physical tail may claim;
            * the same attempt then rechecks the complete grant.
            * One word short of the complete demand is a refusal, not a
            * new section. */
           if (___rest_planted_short() &&
               ___rest_one_word_short(___ps, ___hp, ___fp, i, np, 1) &&
               ___rest_physical_tail_short(___ps, i, np))
             {
               ___rest_note_attempt_view(___ps, held, held_epoch, ___fp);
               ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 9, i);
               ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
               ___rest_disarm_attempt();
               ___JUMPPRM(___SET_NARGS(0),
                          ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
             }
           if (___rest_physical_tail_short(___ps, i, np))
             {
           if (!___rest_extend_interval(___ps, i, np))
             {
               ___rest_note_attempt_view(___ps, held, held_epoch, ___fp);
               ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 2, i);
               ___ADJFP(-na)
               ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
               ___W_FP
               ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
               ___rest_disarm_attempt();
               ___JUMPPRM(___SET_NARGS(0),
                          ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
             }
             }
           else if (!___rest_publish_owned_soft_edge(___ps, i, np))
             {
               ___rest_note_attempt_view(___ps, held, held_epoch, ___fp);
               ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 8, i);
               ___ADJFP(-na)
               ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
               ___W_FP
               ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
               ___rest_disarm_attempt();
               ___JUMPPRM(___SET_NARGS(0),
                          ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
             }
           ___R_HEAP
           if (!___rest_reload_window(___ps, ___fp, held, held_epoch, na, 0, 0,
                                      &repaired) ||
               !___rest_grant_fits(___ps, ___hp, ___fp, i, np, 1))
             {
               ___rest_note_attempt_view(___ps, held, held_epoch, ___fp);
               ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 1, i);
               ___ADJFP(-na)
               ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
               ___W_FP
               ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
               ___rest_disarm_attempt();
               ___JUMPPRM(___SET_NARGS(0),
                          ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
             }
         }
       ___ps->temp1=repaired;
     }

   rest_ordinary_admitted:

   if (held) {
     enum ___rest_status preflight=
       ___rest_ready_preflight(___ps, held, ___FIX(1), held_epoch);
     if (preflight!=___REST_OK && preflight!=___REST_DUPLICATE) {
       ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
       ___rest_disarm_attempt();
       ___JUMPPRM(___SET_NARGS(0),
                  ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
     }
   }

   if (__builtin_expect(!rest_fast && (held != 0 || ___rest_attempt_words != 0), 0))
     {
       ___WORD_FETCH_ADD_RELAXED(&___rest_fallback_pops, (___WORD)i);
       ___WORD_FETCH_ADD_RELAXED(&___rest_fallback_pair_writes, (___WORD)i);
     }
   {
     ___WORD *fp_cur = ___fp;
     while (i > 0)
       {
         rest_param_list = ___CONS(___FP_POP(fp_cur),rest_param_list);
         i--;
       }
     ___fp = fp_cur;
   }

   if (held)
     {
       ___WORD *old_hp = ___hp;
       ___SCMOBJ entered = ___rest_finish_refusal(___ps, held, held_epoch,
                                                  rest_param_list, &old_hp);
       if (entered==0)
         {
           ___rest_disarm_attempt();
           ___JUMPPRM(___SET_NARGS(0),
                      ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
         }
       rest_param_list = entered;
     }

#ifdef ___GAMBIT_REST_OBSERVATION
   {
     extern void ___rest_observation_exact_granted(___processor_state, ___WORD *, ___WORD *);
     ___W_HEAP
     ___W_FP
     ___rest_observation_exact_granted(___ps, ___hp, ___fp);
   }
#endif

   ___COVER_REST_PARAM_HANDLER_NO_NEED_TO_GC;

   ___PUSH(rest_param_list) /* rest parameter is last */

   ___POP_ARGS_IN_REGS(np) /* load register arguments */

   if (__builtin_expect(!rest_fast, 0))
     {
       ___rest_disarm_attempt();
       ___rest_observation_note_body(___ps);
     }
   ___JUMPEXTPRM(___SET_NARGS(-1),___ps->temp1)

end-of-code
))

(define-prim (##kernel-handler-get-key-slow)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   /*
    * Runtime entry: handler_get_key
    *
    * This is the keyword parameter handler.  It is invoked when keyword
    * parameters must be processed.
    */

   ___WORD np;
   ___WORD na;
   ___WORD nb_req_opt;
   ___WORD nb_key;
   ___WORD i;
   ___WORD j;
   ___WORD k;
   ___WORD fnk;
   ___SCMOBJ key_descr;
   ___SCMOBJ *key_vals;

   np = ___PRD_NBPARMS(___SUBTYPED_HEADER(___ps->temp1));
   na = ___ps->temp4;
   ___ps->na = na;
   key_descr = ___ps->temp3;
   nb_req_opt = ___ps->temp2;
   nb_key = np - nb_req_opt; /* args already pushed by fast host */

   k = na - nb_req_opt; /* k = number of arguments that are */
                        /* non-required and non-optional */

   if (k < 0) /* not all required and optional arguments supplied? */
     {
       ___COVER_KEYWORD_PARAM_HANDLER_WRONG_NARGS1;

       wrong_nb_args1:

       ___PUSH(___FIX(0)) /* make space for operator */

       for (i=0; i<na; i++)
         ___SET_STK(-i,___STK(-(i+1))) /* shift arguments up by one */

       ___SET_STK(-na,___ps->temp1) /* set operator argument */

       ___POP_ARGS_IN_REGS(na+1) /* load register arguments */

       ___JUMPPRM(___SET_NARGS(na+1),
                  ___PRMCELL(___G__23__23_raise_2d_wrong_2d_number_2d_of_2d_arguments_2d_exception_2d_nary.prm))
     }

   if (__builtin_expect(nb_key <= ___REST_KEY_SMALL_CAP, 1))
     key_vals = ___ps->mem.rest_key_inline_;
   else
     {
       key_vals = ___rest_key_scratch(___ps, nb_key);
       if (__builtin_expect(key_vals == 0, 0))
         {
           ___ADJFP(-na)
           ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
           ___W_FP
           ___JUMPPRM(___SET_NARGS(0),
                      ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
         }
     }

   {
     ___WORD *fp_cur = ___fp;
     ___WORD *kdp = ___BODY_AS(key_descr, ___tVECTOR);

     fnk = ___parse_key_args_fast(fp_cur, k, kdp, nb_key, key_vals, 0);
     if (__builtin_expect(fnk < 0, 0))
       {
         /* the keyword was not found in the keyword parameter descriptor */

         ___COVER_KEYWORD_PARAM_HANDLER_NOT_FOUND;

         ___PUSH(___FIX(0)) /* make space for operator */

         for (i=0; i<na; i++)
           ___SET_STK(-i,___STK(-(i+1))) /* shift arguments up by one */

         ___SET_STK(-na,___ps->temp1) /* set operator argument */

         ___POP_ARGS_IN_REGS(na+1) /* load register arguments */

         ___JUMPPRM(___SET_NARGS(na+1),
                    ___PRMCELL(___G__23__23_raise_2d_unknown_2d_keyword_2d_argument_2d_exception_2d_nary.prm))
       }
   }

   if (k & 1) /* keyword arguments must come in pairs */
     {
       ___COVER_KEYWORD_PARAM_HANDLER_WRONG_NARGS2;

       goto wrong_nb_args1;
     }

   if (fnk != 0)
     {
       ___COVER_KEYWORD_PARAM_HANDLER_KEYWORD_EXPECTED;

       ___PUSH(___FIX(0)) /* make space for operator */

       for (i=0; i<na; i++)
         ___SET_STK(-i,___STK(-(i+1))) /* shift arguments up by one */

       ___SET_STK(-na,___ps->temp1) /* set operator argument */

       ___POP_ARGS_IN_REGS(na+1) /* load register arguments */

       ___JUMPPRM(___SET_NARGS(na+1),
                  ___PRMCELL(___G__23__23_raise_2d_keyword_2d_expected_2d_exception_2d_nary.prm))
     }

   ___ADJFP(-k) /* remove keyword arguments */

   {
     ___WORD *fp_cur = ___fp;
     for (i=0; i<nb_key; i++) /* push value of all keyword params */
       ___FP_PUSH(fp_cur, key_vals[i])
     ___fp = fp_cur;
   }

   ___POP_ARGS_IN_REGS(np) /* load register arguments */

   ___COVER_KEYWORD_PARAM_HANDLER_END;

   ___JUMPEXTPRM(___SET_NARGS(-1),___ps->temp1)

end-of-code
))

(define-prim (##kernel-handler-get-key-rest-slow)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   /*
    * Runtime entry: handler_get_key_rest
    *
    * This is the keyword and rest parameter handler.  It is invoked when
    * keyword parameters must be processed and a rest parameter must be
    * constructed.
    *
    * After ___PUSH_ARGS_IN_REGS(na) is executed the stack contains
    * all the arguments of the procedure call:
    *
    *              STACK
    *          |            |
    *          +------------+
    *  ___fp ->|   arg_na   |
    *          |    ...     |
    *          |   arg_3    |
    *          |   arg_2    |
    *          |   arg_1    |
    *          +------------+
    *          |    ...     |
    *
    * These arguments will be kept in this location during argument
    * processing.  If the argument processing does not encounter an
    * exceptional situation, the arguments will be overwritten with
    * the formal parameters and the body of the procedure will be
    * jumped to.  If the owned interval cannot hold the remaining pairs,
    * the parameter vector and the keyword stack staging, no fallback
    * store or pop is performed.  The stacked window is rooted,
    * collected, and either retried against a fresh interval or
    * reported as overflow.
    */

   ___WORD np;          /* number of formal parameters */
   ___WORD na;          /* number of arguments of the call */
   ___WORD nb_req_opt;  /* number of required or optional parameters */
   ___WORD nb_key;      /* number of keyword parameters */
   ___WORD i;
   ___WORD j;
   ___WORD k;
   ___WORD fnk;
   ___SCMOBJ key_descr;
   ___SCMOBJ *key_vals;
   ___SCMOBJ rest_param_list;

   np = ___PRD_NBPARMS(___SUBTYPED_HEADER(___ps->temp1));
   {
     ___WORD packed = ___ps->temp2;
     na = ___ps->temp4;
     ___ps->na = na;
     nb_req_opt = ___CAST(___WORD, ___conc_rest_key_unpack_req(___CAST(int64_t, packed)));
     ___ps->temp2 = nb_req_opt;
     ___ps->temp4 = ___CAST(___WORD, ___conc_rest_key_unpack_dsssl(___CAST(int64_t, packed)));
   }
   key_descr = ___ps->temp3;
   nb_key = (np-1) - nb_req_opt; /* args already pushed by fast host */

   k = na - nb_req_opt; /* k = number of arguments that are */
                        /* non-required and non-optional */

   if (k < 0) /* not all required and optional arguments supplied? */
     {
       ___COVER_KEYWORD_REST_PARAM_HANDLER_WRONG_NARGS1;

       wrong_nb_args2:

       ___PUSH(___FIX(0)) /* make space for operator */

       for (i=0; i<na; i++)
         ___SET_STK(-i,___STK(-(i+1))) /* shift arguments up by one */

       ___SET_STK(-na,___ps->temp1) /* set operator argument */

       ___POP_ARGS_IN_REGS(na+1) /* load register arguments */

       ___JUMPPRM(___SET_NARGS(na+1),
                  ___PRMCELL(___G__23__23_raise_2d_wrong_2d_number_2d_of_2d_arguments_2d_exception_2d_nary.prm))
     }

   if (__builtin_expect(nb_key <= ___REST_KEY_SMALL_CAP, 1))
     key_vals = ___ps->mem.rest_key_inline_;
   else
     {
       key_vals = ___rest_key_scratch(___ps, nb_key);
       if (__builtin_expect(key_vals == 0, 0))
         {
           ___ADJFP(-na)
           ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
           ___W_FP
           ___JUMPPRM(___SET_NARGS(0),
                      ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
         }
     }

   {
     ___WORD const dsssl_flag = ___ps->temp4;
     ___WORD *fp_cur = ___fp;
     ___WORD *kdp = ___BODY_AS(key_descr, ___tVECTOR);

     fnk = ___parse_key_args_fast(fp_cur, k, kdp, nb_key, key_vals, dsssl_flag != 0);
     if (__builtin_expect(fnk < 0, 0))
       {
         /* the keyword was not found in the keyword parameter descriptor */

         ___COVER_KEYWORD_REST_PARAM_HANDLER_NOT_FOUND;

         ___PUSH(___FIX(0)) /* make space for operator */

         for (i=0; i<na; i++)
           ___SET_STK(-i,___STK(-(i+1))) /* shift arguments up by one */

         ___SET_STK(-na,___ps->temp1) /* set operator argument */

         ___POP_ARGS_IN_REGS(na+1) /* load register arguments */

         ___JUMPPRM(___SET_NARGS(na+1),
                    ___PRMCELL(___G__23__23_raise_2d_unknown_2d_keyword_2d_argument_2d_exception_2d_nary.prm))
       }
   }

   if (!___ps->temp4) /* not DSSSL style rest parameter? */
     i = fnk;
   else
     {
#ifdef ___REJECT_ILLEGAL_DSSSL_PARAMETER_LIST

       if (k & 1) /* keyword arguments must come in pairs */
         {
           ___COVER_KEYWORD_REST_PARAM_HANDLER_WRONG_NARGS2;

           goto wrong_nb_args2;
         }

       if (fnk != 0)
         {
           ___COVER_KEYWORD_REST_PARAM_HANDLER_KEYWORD_EXPECTED;

           ___PUSH(___FIX(0)) /* make space for operator */

           for (i=0; i<na; i++)
             ___SET_STK(-i,___STK(-(i+1))) /* shift arguments up by one */

           ___SET_STK(-na,___ps->temp1) /* set operator argument */

           ___POP_ARGS_IN_REGS(na+1) /* load register arguments */

           ___JUMPPRM(___SET_NARGS(na+1),
                      ___PRMCELL(___G__23__23_raise_2d_keyword_2d_expected_2d_exception_2d_nary.prm))
         }

#endif

       i = k;
     }

   j = k - i;

   /*
    * here,
    *  i = number of arguments to move to the rest parameter
    *  j = number of non-required and non-optional arguments
    *      that are left after the rest parameter is created.
    */

   rest_param_list = ___NUL;

   ___activation_record *held;
   ___WORD held_epoch;
#ifdef ___GAMBIT_REST_OBSERVATION
   unsigned rest_observation_form = ___ps->temp4 ? 2 : 3;
#endif

   ___BOOL rest_fast = ___rest_hooks_gate_closed();

   {
     ___WORD stack_slots;

     /* Publish live cursors only when hooks/observation are active or on slow path. */
#ifdef ___GAMBIT_REST_OBSERVATION
     ___W_HEAP
     ___W_FP
     ___rest_observation_form(rest_observation_form);
#endif
     if (__builtin_expect(!rest_fast, 0))
       {
         ___W_HEAP
         ___W_FP
         ___rest_note_attempt_entry(___ps, ___hp, ___fp);
       }
     if (__builtin_expect(k <= ___REST_KEY_SMALL_CAP && nb_key <= ___REST_KEY_SMALL_CAP &&
                          j >= 0 && j <= k && nb_key >= 0, 1))
       {
         /* Bounded small-arity sum: j + nb_key + 1 <= 65 cannot overflow ___WORD
          * and keeps hot stack_slots strictly register-resident (no address taken). */
         stack_slots = j + nb_key + 1;
       }
     else
       {
         ___WORD slow_staged = 0;
         ___WORD slow_slots = 0;
         if (!___rest_signed_sum(j, nb_key, &slow_staged) ||
             !___rest_signed_sum(slow_staged, 1, &slow_slots))
           {
             ___W_HEAP
             ___W_FP
             ___rest_disarm_attempt();
             ___JUMPPRM(___SET_NARGS(0),
                        ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
           }
         stack_slots = slow_slots;
       }
#if !defined(___GAMBIT_REST_OBSERVATION) && !defined(___GAMBIT_DEV_RESTORE_PROBE)
     if (__builtin_expect(rest_fast &&
                          ___rest_fast_grant_fits_gated(___ps, ___hp, ___fp, i, np, stack_slots, 1), 1))
       {
         ___WORD *hp_cur = ___hp;
         ___WORD *fp_cur = ___fp;
         rest_param_list = ___rest_build_pairs_fast(&hp_cur, &fp_cur, i);
         ___hp = hp_cur;
         ___FP_ADJFP(fp_cur, -j)
         ___COVER_KEYWORD_REST_PARAM_HANDLER_NO_NEED_TO_GC;
         for (i=0; i<nb_key; i++)
           ___FP_PUSH(fp_cur, key_vals[i])
         ___FP_PUSH(fp_cur, rest_param_list)
         ___fp = fp_cur;
         ___POP_ARGS_IN_REGS(np)
         ___JUMPEXTPRM(___SET_NARGS(-1),___ps->temp1)
       }
#endif
     held = 0;
     held_epoch = 0;
     if (!___rest_fast_grant_fits_gated(___ps, ___hp, ___fp, i, np, stack_slots, rest_fast))
       {
         ___BOOL overflow;
         ___SCMOBJ repaired=___ps->temp1;
         ___WORD *caller;
         int frame_fs, frame_link;
         rest_fast = 0;
         ___W_HEAP
         ___W_FP

         ___COVER_KEYWORD_REST_PARAM_HANDLER_NEED_TO_GC;
         if (___rest_planted_short() &&
             ___rest_one_word_short(___ps, ___hp, ___fp, i, np, stack_slots) &&
             ___rest_physical_tail_short(___ps, i, np))
           {
             ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 9, i);
             ___rest_disarm_attempt();
             ___JUMPPRM(___SET_NARGS(0),
                        ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
           }
         if (!___rest_attempt_blocked() &&
             ___ps->heap_limit &&
             ___ps->mem.alloc_heap_limit_ &&
             (___SIZE_TS)(___ps->mem.alloc_heap_limit_ - ___ps->mem.alloc_heap_start_) > ___MSECTION_FUDGE &&
             ___ps->heap_limit < ___ps->mem.alloc_heap_limit_ - ___MSECTION_FUDGE &&
             !___rest_physical_tail_short(___ps, i, np) &&
             ___rest_publish_owned_soft_edge(___ps, i, np))
           {
             ___R_HEAP
             if (___rest_fast_grant_fits(___ps, ___hp, ___fp, i, np, stack_slots))
               goto rest_keyword_admitted;
           }
         if (___rest_attempt_blocked())
           {
             ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 1, i);
             ___ADJFP(-na)
             ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
             ___W_FP
             ___rest_disarm_attempt();
             ___JUMPPRM(___SET_NARGS(0),
                        ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
           }
         if (!___rest_planted_short() &&
             ___rest_hooks_gate_closed() &&
             ___rest_physical_tail_short(___ps, i, np))
           {
             ___BOOL local_ok;
             ___W_ALL
             local_ok = ___rest_try_local_nursery_gc(
                          ___ps, ___fp, na, ___R0,
                          &___ps->temp1, key_vals, nb_key, i, np, stack_slots);
             ___R_ALL
             repaired = ___ps->temp1;
             if (local_ok && ___rest_fast_grant_fits(___ps, ___hp, ___fp, i, np, stack_slots))
               goto rest_keyword_admitted;
           }
         if (!___rest_planted_short() &&
             ___rest_physical_tail_short(___ps, i, np) &&
             ___rest_take_free_section(___ps, i, np, stack_slots))
           {
             ___R_HEAP
             if (___rest_fast_grant_fits(___ps, ___hp, ___fp, i, np, stack_slots))
               goto rest_keyword_admitted;
           }
         if (!___lifecycle_gc_admitted(___ps) &&
             !___rest_planted_short() &&
             ___rest_physical_tail_short(___ps, i, np) &&
             ___rest_extend_interval(___ps, i, np))
           {
             ___R_HEAP
             if (___rest_fast_grant_fits(___ps, ___hp, ___fp, i, np, stack_slots))
               goto rest_keyword_admitted;
           }
         if (!___rest_root_window(___ps, ___fp, ___ps->temp1, na, nb_key,
                                  key_vals, nb_req_opt, j, i, np, 1,
                                  &held, &held_epoch))
           {
             ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 3, i);
             ___ADJFP(-na)
             ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
             ___W_FP
             ___rest_disarm_attempt();
             ___JUMPPRM(___SET_NARGS(0),
                        ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
           }
         if (!___rest_caller_chain(___fp, na, ___R0,
                                   (___ps->mem.alloc_stack_limit_
                                    ? ___ps->mem.alloc_stack_limit_
                                    : ___ps->context->stack_limit),
                                   ___ps->context->stack_break,
                                   ___ps->internal_return))
           {
             /* False is invalid source evidence or an incomplete logical
              * walk. It does not authorize a destination extension. */
             ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 5, i);
             ___ADJFP(-na)
             ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
             ___W_FP
             ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
             ___rest_disarm_attempt();
             ___JUMPPRM(___SET_NARGS(0),
                        ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
           }
         {
             ___WORD *saved_fp=___fp;
             ___WORD *parent=___fp+na;
             ___rest_observation_note_saved_fp(___ps, held, held_epoch, saved_fp, parent);
             ___FP_SET_STK(parent,-___FRAME_STACK_RA,___R0)
             ___fp=parent;
             ___W_ALL
             {
               ___rest_note_before_collect();
               overflow=___garbage_collect(___PSP 0);
             }
             ___R_ALL
             ___SET_R0(___FRAME_FETCH_RA)
             if (!overflow)
               {
                 ___W_ALL
                 if (___heap_limit(___PSPNC))
                   {
                     ___rest_note_before_collect();
                     overflow=___garbage_collect(___PSP 0);
                   }
                 ___R_ALL
                 ___SET_R0(___FRAME_FETCH_RA)
               }
             if (overflow ||
                 !___rest_stack_slots_fit(___ps, ___fp, na))
               {
                 ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 4, i);
                 ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
                 ___W_FP
                 ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
                 ___rest_disarm_attempt();
                 ___JUMPPRM(___SET_NARGS(0),
                            ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
               }
             ___ADJFP(na)
             ___rest_observation_note_saved_fp(___ps, held, held_epoch, ___fp, ___fp);
             ___rest_observation_note_return_fp(___ps, held, held_epoch, ___fp);
             ___R_HEAP
             ___W_FP
           }
         ___rest_note_attempt_acquired(___ps, ___hp, ___fp);
         if (!___rest_reload_window(___ps, ___fp, held, held_epoch, na,
                                    nb_key, key_vals, &repaired))
           {
             /* Root reload failed. This is not a destination shortage. */
             ___rest_note_attempt_view(___ps, held, held_epoch, ___fp);
             ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 6, i);
             ___ADJFP(-na)
             ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
             ___W_FP
             ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
             ___rest_disarm_attempt();
             ___JUMPPRM(___SET_NARGS(0),
                        ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
           }
         if (!___rest_stack_slots_fit(___ps, ___fp, stack_slots))
           {
             /* Stack slots are short. Do not extend the heap. */
             ___rest_note_attempt_view(___ps, held, held_epoch, ___fp);
             ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 7, i);
             ___ADJFP(-na)
             ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
             ___W_FP
             ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
             ___rest_disarm_attempt();
             ___JUMPPRM(___SET_NARGS(0),
                        ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
           }
         if (!___rest_grant_fits(___ps, ___hp, ___fp, i, np, stack_slots))
           {
             /* The returned heap view is still short. Soft quota alone is
              * not a section contest. Only a short physical tail may claim;
              * the same attempt then rechecks the complete grant.
              * One word short of the complete demand is a refusal, not a
              * new section. */
             if (___rest_planted_short() &&
                 ___rest_one_word_short(___ps, ___hp, ___fp, i, np, stack_slots) &&
                 ___rest_physical_tail_short(___ps, i, np))
               {
                 ___rest_note_attempt_view(___ps, held, held_epoch, ___fp);
                 ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 9, i);
                 ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
                 ___rest_disarm_attempt();
                 ___JUMPPRM(___SET_NARGS(0),
                            ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
               }
             if (___rest_physical_tail_short(___ps, i, np))
               {
             if (!___rest_extend_interval(___ps, i, np))
               {
                 ___rest_note_attempt_view(___ps, held, held_epoch, ___fp);
                 ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 2, i);
                 ___ADJFP(-na)
                 ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
                 ___W_FP
                 ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
                 ___rest_disarm_attempt();
                 ___JUMPPRM(___SET_NARGS(0),
                            ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
               }
               }
             else if (!___rest_publish_owned_soft_edge(___ps, i, np))
               {
                 ___rest_note_attempt_view(___ps, held, held_epoch, ___fp);
                 ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 8, i);
                 ___ADJFP(-na)
                 ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
                 ___W_FP
                 ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
                 ___rest_disarm_attempt();
                 ___JUMPPRM(___SET_NARGS(0),
                            ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
               }
             ___R_HEAP
             if (!___rest_reload_window(___ps, ___fp, held, held_epoch, na,
                                        nb_key, key_vals, &repaired) ||
                 !___rest_grant_fits(___ps, ___hp, ___fp, i, np, stack_slots))
               {
                 ___rest_note_attempt_view(___ps, held, held_epoch, ___fp);
                 ___rest_mark_attempt_cut(___ps, ___hp, ___fp, 1, i);
                 ___ADJFP(-na)
                 ___FP_SET_STK(___fp,-___FRAME_STACK_RA,___R0)
                 ___W_FP
                 ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
                 ___rest_disarm_attempt();
                 ___JUMPPRM(___SET_NARGS(0),
                            ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
               }
           }
         ___ps->temp1=repaired;
       }
   }

   rest_keyword_admitted:

   if (held) {
     enum ___rest_status preflight=
       ___rest_ready_preflight(___ps, held, ___FIX(1), held_epoch);
     if (preflight!=___REST_OK && preflight!=___REST_DUPLICATE) {
       ___rest_activation_cleanup(___ps, held, ___FIX(1), held_epoch);
       ___rest_disarm_attempt();
       ___JUMPPRM(___SET_NARGS(0),
                  ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
     }
   }

   if (__builtin_expect(!rest_fast && (held != 0 || ___rest_attempt_words != 0), 0))
     {
       ___WORD_FETCH_ADD_RELAXED(&___rest_fallback_pops, (___WORD)i);
       ___WORD_FETCH_ADD_RELAXED(&___rest_fallback_pair_writes, (___WORD)i);
     }
   {
     ___WORD *fp_cur = ___fp;
     while (i > 0)
       {
         rest_param_list = ___CONS(___FP_POP(fp_cur),rest_param_list);
         i--;
       }
     ___fp = fp_cur;
   }

   if (held)
     {
       ___WORD *old_hp = ___hp;
       ___SCMOBJ entered = ___rest_finish_refusal(___ps, held, held_epoch,
                                                  rest_param_list, &old_hp);
       if (entered==0)
         {
           ___rest_disarm_attempt();
           ___JUMPPRM(___SET_NARGS(0),
                      ___PRMCELL(___G__23__23_raise_2d_heap_2d_overflow_2d_exception.prm))
         }
       rest_param_list = entered;
     }

#ifdef ___GAMBIT_REST_OBSERVATION
   {
     extern void ___rest_observation_exact_granted(___processor_state, ___WORD *, ___WORD *);
     ___W_HEAP
     ___W_FP
     ___rest_observation_exact_granted(___ps, ___hp, ___fp);
   }
#endif

   ___ADJFP(-j)

   ___COVER_KEYWORD_REST_PARAM_HANDLER_NO_NEED_TO_GC;

   {
     ___WORD *fp_cur = ___fp;
     for (i=0; i<nb_key; i++) /* push value of all keyword params */
       ___FP_PUSH(fp_cur, key_vals[i])

     ___FP_PUSH(fp_cur, rest_param_list) /* rest parameter is last */
     ___fp = fp_cur;
   }

   ___POP_ARGS_IN_REGS(np) /* load register arguments */

   if (__builtin_expect(!rest_fast, 0))
     {
       ___rest_disarm_attempt();
       ___rest_observation_note_body(___ps);
     }
   ___JUMPEXTPRM(___SET_NARGS(-1),___ps->temp1)

end-of-code
))

(define-prim (##kernel-handler-get-rest)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
/* gambit:kernel-entry handler_get_rest */

   ___WORD np = ___PRD_NBPARMS(___SUBTYPED_HEADER(___ps->temp1));
   ___WORD na = ___ps->na;

   ___PUSH_ARGS_IN_REGS(na) /* save all arguments that are in registers */

#if !defined(___GAMBIT_REST_OBSERVATION) && !defined(___GAMBIT_DEV_RESTORE_PROBE)
   if (__builtin_expect(na >= np - 1 && ___rest_hooks_gate_closed(), 1))
     {
       ___WORD i = na - np + 1;
       if (__builtin_expect(___rest_fast_grant_fits_pure(___ps, ___hp, ___fp, i, np, 1, 1), 1))
         {
           ___WORD *hp_cur = ___hp;
           ___WORD *fp_cur = ___fp;
           ___SCMOBJ rest_param_list = ___rest_build_pairs_fast(&hp_cur, &fp_cur, i);
           ___hp = hp_cur;
           ___COVER_REST_PARAM_HANDLER_NO_NEED_TO_GC;
           ___FP_PUSH(fp_cur, rest_param_list)
           ___fp = fp_cur;
           ___POP_ARGS_IN_REGS(np)
           ___JUMPEXTPRM(___SET_NARGS(-1), ___ps->temp1)
         }
     }
#endif
   ___ps->temp2 = na;
   ___JUMPPRM(___SET_NARGS(0),
              ___PRMCELL(___G__23__23_kernel_2d_handler_2d_get_2d_rest_2d_slow.prm))

end-of-code

   (let () (##declare (not warnings)) (0))) ; create a return point
)

(define-prim (##kernel-handler-get-key)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
/* gambit:kernel-entry handler_get_key */

   ___WORD np = ___PRD_NBPARMS(___SUBTYPED_HEADER(___ps->temp1));
   ___WORD na = ___ps->na;
   ___WORD nb_req_opt = ___ps->temp2;
   ___WORD nb_key = np - nb_req_opt;
   ___WORD k = na - nb_req_opt;

   ___PUSH_ARGS_IN_REGS(na) /* save all arguments that are in registers */

   if (__builtin_expect(k >= 0 && (k & 1) == 0 &&
                        nb_key > 0 && nb_key <= ___REST_KEY_SMALL_CAP, 1))
     {
       ___SCMOBJ *key_vals = ___ps->mem.rest_key_inline_;
       ___WORD *fp_cur = ___fp;
       ___WORD *kdp = ___BODY_AS(___ps->temp3, ___tVECTOR);
       ___WORD fnk = ___parse_key_args_small(fp_cur, k, kdp, nb_key, key_vals, 0);
       if (__builtin_expect(fnk == 0, 1))
         {
           ___WORD i;
           ___FP_ADJFP(fp_cur, -k)
           for (i = 0; i < nb_key; i++)
             ___FP_PUSH(fp_cur, key_vals[i])
           ___fp = fp_cur;
           ___POP_ARGS_IN_REGS(np)
           ___COVER_KEYWORD_PARAM_HANDLER_END;
           ___JUMPEXTPRM(___SET_NARGS(-1), ___ps->temp1)
         }
     }
   ___ps->temp4 = na;
   ___JUMPPRM(___SET_NARGS(0),
              ___PRMCELL(___G__23__23_kernel_2d_handler_2d_get_2d_key_2d_slow.prm))

end-of-code

   (let () (##declare (not warnings)) (0))) ; create a return point
)

(define-prim (##kernel-handler-get-key-rest)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
/* gambit:kernel-entry handler_get_key_rest */

   ___WORD np = ___PRD_NBPARMS(___SUBTYPED_HEADER(___ps->temp1));
   ___WORD na = ___ps->na;
   ___WORD nb_req_opt = ___ps->temp2;
   ___WORD dsssl_flag = ___ps->temp4;
   ___WORD nb_key = (np - 1) - nb_req_opt;
   ___WORD k = na - nb_req_opt;

   ___PUSH_ARGS_IN_REGS(na) /* save all arguments that are in registers */

#if !defined(___GAMBIT_REST_OBSERVATION) && !defined(___GAMBIT_DEV_RESTORE_PROBE)
   if (__builtin_expect(k >= 0 && k <= 1024 &&
                        nb_key > 0 && nb_key <= ___REST_KEY_SMALL_CAP &&
                        ___rest_hooks_gate_closed(), 1))
     {
       ___SCMOBJ *key_vals = ___ps->mem.rest_key_inline_;
       ___WORD *fp_cur = ___fp;
       ___WORD *kdp = ___BODY_AS(___ps->temp3, ___tVECTOR);
       ___WORD fnk = ___parse_key_args_small(fp_cur, k, kdp, nb_key, key_vals, dsssl_flag != 0);
       if (__builtin_expect(fnk >= 0, 1))
         {
           ___BOOL dsssl_ok = 1;
           ___WORD i;
           if (!dsssl_flag)
             i = fnk;
           else
             {
#ifdef ___REJECT_ILLEGAL_DSSSL_PARAMETER_LIST
               if ((k & 1) != 0 || fnk != 0)
                 dsssl_ok = 0;
#endif
               i = k;
             }
           if (__builtin_expect(dsssl_ok, 1))
             {
               ___WORD j = k - i;
               ___WORD stack_slots = j + nb_key + 1;
               if (__builtin_expect(___rest_fast_grant_fits_pure(___ps, ___hp, ___fp, i, np, stack_slots, 1), 1))
                 {
                   ___WORD *hp_cur = ___hp;
                   ___SCMOBJ rest_param_list = ___rest_build_pairs_fast(&hp_cur, &fp_cur, i);
                   ___hp = hp_cur;
                   ___FP_ADJFP(fp_cur, -j)
                   ___COVER_KEYWORD_REST_PARAM_HANDLER_NO_NEED_TO_GC;
                   for (i = 0; i < nb_key; i++)
                     ___FP_PUSH(fp_cur, key_vals[i])
                   ___FP_PUSH(fp_cur, rest_param_list)
                   ___fp = fp_cur;
                   ___POP_ARGS_IN_REGS(np)
                   ___JUMPEXTPRM(___SET_NARGS(-1), ___ps->temp1)
                 }
             }
         }
     }
#endif
   ___ps->temp2 = ___CAST(___WORD, ___conc_rest_key_pack(___CAST(int64_t, nb_req_opt), dsssl_flag != 0));
   ___ps->temp4 = na;
   ___JUMPPRM(___SET_NARGS(0),
              ___PRMCELL(___G__23__23_kernel_2d_handler_2d_get_2d_key_2d_rest_2d_slow.prm))

end-of-code

   (let () (##declare (not warnings)) (0))) ; create a return point
)
