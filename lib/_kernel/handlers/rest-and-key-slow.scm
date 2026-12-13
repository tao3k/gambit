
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

