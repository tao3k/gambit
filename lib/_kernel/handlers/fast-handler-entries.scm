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
