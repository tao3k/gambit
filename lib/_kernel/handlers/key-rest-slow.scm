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

