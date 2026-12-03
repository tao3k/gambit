/*---------------------------------------------------------------------------*/

/*
 * Direct zero-call leaf C hosts for hot rest and keyword argument marshalling.
 *
 * The kernel-role handlers in `_kernel/handlers.scm` carry an unreachable
 * dummy return-point setup (`___group_demand_enter(4)`) so `gsc-boot` records
 * them as `'return` labels. Because that dead block contains two calls inside
 * an `-O1` procedure host, GCC spills all callee-saved registers (`x19..x28`,
 * `x30`, 160-192 B) and runs an indirect computed goto on every rest/keyword
 * call.
 *
 * These direct C hosts run in `setup.c` (`-O3`) with zero calls, zero computed
 * gotos, and pre-push non-mutating bounds checks: any slow/GC/error/probe case
 * delegates directly to the original kernel-role label with `ctx` untouched.
 */

#if !defined(___GAMBIT_REST_OBSERVATION) && \
    !defined(___GAMBIT_DEV_RESTORE_PROBE) && \
    (___NB_ARG_REGS >= 1) && (___NB_ARG_REGS <= 12)

#define ___HAVE_DIRECT_REST_FAST_HOSTS 1

#if defined(___USE_PROPER_TAIL_CALL_EXCLUSIVELY_TO_EXIT_HOST)
#define ___REST_FAST_DECL_CSTACK
#define ___REST_FAST_EXIT(pc, ps) \
  ___TAIL_CALL_VOID(___CALL_LABEL_HOST((pc), (ps)))
#elif defined(___USE_TAIL_CALL_TO_EXIT_HOST)
#define ___REST_FAST_DECL_CSTACK int ___c_stack_ptr;
#define ___REST_FAST_EXIT(pc, ps) \
  do { \
    ___IF_C_STACK_TRIPPED(___c_stack_ptr) \
      ___EXT(___unwind_c_stack_to_trampoline)((ps)); \
    ___TAIL_CALL_VOID(___CALL_LABEL_HOST((pc), (ps))); \
  } while (0)
#else
#define ___REST_FAST_DECL_CSTACK
#define ___REST_FAST_EXIT(pc, ps) ((void)(pc), (void)(ps))
#endif

static ___SCMOBJ ___fast_rest_fallback_lbl[3];

___CONC_ALWAYS_INLINE ___WORD *___rest_fast_push_regs(
    const ___WORD *r,
    ___WORD *fp_cur,
    ___WORD na)
{
#if ___NB_ARG_REGS == 3
  switch (na)
    {
    case 0:
      break;
    case 1:
      *--fp_cur = r[1];
      break;
    case 2:
      *--fp_cur = r[1];
      *--fp_cur = r[2];
      break;
    default:
      *--fp_cur = r[1];
      *--fp_cur = r[2];
      *--fp_cur = r[3];
      break;
    }
#else
  ___WORD k;
  ___WORD lim = (na < ___NB_ARG_REGS) ? na : ___NB_ARG_REGS;
  for (k = 1; k <= lim; k++)
    *--fp_cur = r[k];
#endif
  return fp_cur;
}

___CONC_ALWAYS_INLINE ___WORD *___rest_fast_pop_regs(
    ___WORD *r,
    ___WORD *fp_cur,
    ___WORD np)
{
#if ___NB_ARG_REGS == 3
  switch (np)
    {
    case 0:
      break;
    case 1:
      r[1] = *fp_cur++;
      break;
    case 2:
      r[2] = *fp_cur++;
      r[1] = *fp_cur++;
      break;
    default:
      r[3] = *fp_cur++;
      r[2] = *fp_cur++;
      r[1] = *fp_cur++;
      break;
    }
#else
  ___WORD k;
  ___WORD lim = (np < ___NB_ARG_REGS) ? np : ___NB_ARG_REGS;
  for (k = lim; k >= 1; k--)
    r[k] = *fp_cur++;
#endif
  return fp_cur;
}

___CONC_ALWAYS_INLINE ___SCMOBJ ___rest_fast_build_pairs(
    ___WORD **hp_io,
    ___WORD **fp_io,
    ___WORD i)
{
  ___SCMOBJ rest_param_list = ___NUL;
  if (i > 0)
    {
      ___WORD *hp_cur = *hp_io;
      ___WORD *fp_cur = *fp_io;
      ___WORD const pair_hd = ___MAKE_HD_WORDS(___PAIR_SIZE, ___sPAIR);
      ___WORD pairs2 = i >> 1;
      ___WORD *const hp_end = hp_cur + pairs2 * (2 * (___PAIR_SIZE + ___PAIR_BODY));
      while (hp_cur < hp_end)
        {
          ___SCMOBJ const car0 = *fp_cur++;
          ___SCMOBJ const car1 = *fp_cur++;
          ___SCMOBJ const p0 = ___PAIR_FROM_END(hp_cur + (___PAIR_SIZE + ___PAIR_BODY));
          ___WORD *const hp_next = hp_cur + 2 * (___PAIR_SIZE + ___PAIR_BODY);
          hp_cur[0] = pair_hd;
          hp_cur[___PAIR_CDR + ___PAIR_BODY] = rest_param_list;
          hp_cur[___PAIR_CAR + ___PAIR_BODY] = car0;
          hp_cur[___PAIR_SIZE + ___PAIR_BODY] = pair_hd;
          hp_cur[___PAIR_SIZE + ___PAIR_BODY + ___PAIR_CDR + ___PAIR_BODY] = p0;
          hp_cur[___PAIR_SIZE + ___PAIR_BODY + ___PAIR_CAR + ___PAIR_BODY] = car1;
          hp_cur = hp_next;
          rest_param_list = ___PAIR_FROM_END(hp_next);
        }
      if (i & 1)
        {
          ___SCMOBJ const car_val = *fp_cur++;
          hp_cur[0] = pair_hd;
          hp_cur[___PAIR_CDR + ___PAIR_BODY] = rest_param_list;
          hp_cur[___PAIR_CAR + ___PAIR_BODY] = car_val;
          hp_cur += ___PAIR_SIZE + ___PAIR_BODY;
          rest_param_list = ___PAIR_FROM_END(hp_cur);
        }
      *hp_io = hp_cur;
      *fp_io = fp_cur;
    }
  return rest_param_list;
}

___CONC_ALWAYS_INLINE ___WORD ___rest_fast_parse_key_small(
    ___WORD *fp_cur,
    ___WORD k,
    const ___WORD *kdp,
    ___WORD nb_key,
    ___SCMOBJ *key_vals,
    int allow_unknown)
{
  ___WORD ___temp;
  ___U64 seen_mask = 0;
  ___U64 all_mask = ___conc_key_all_mask(___CAST(unsigned int, nb_key));
  ___WORD hint = 0;
  ___WORD idx;

  for (idx = k - 1; idx > 0; idx -= 2)
    {
      ___SCMOBJ key = fp_cur[idx];
      ___WORD j;
      if (__builtin_expect(key == kdp[hint * 2], 1))
        {
          j = hint;
        }
      else
        {
          for (j = 0; j < nb_key; j++)
            if (key == kdp[j * 2])
              break;
        }
      if (__builtin_expect(j < nb_key, 1))
        {
          ___U64 bit = ___CAST(___U64, 1) << j;
          if (__builtin_expect((seen_mask & bit) == 0, 1))
            {
              seen_mask |= bit;
              key_vals[j] = fp_cur[idx - 1];
            }
          hint = ___CAST(___WORD, ___conc_key_next_hint(___CAST(unsigned int, j),
                                                        ___CAST(unsigned int, nb_key)));
        }
      else
        {
          if (!___KEYWORDP(key))
            break;
          if (!allow_unknown)
            return -1;
        }
    }

  if (__builtin_expect(seen_mask != all_mask, 0))
    {
      ___U64 missing = all_mask & ~seen_mask;
      while (missing != 0)
        {
          unsigned int j = ___conc_ctz_u64(missing);
          key_vals[j] = kdp[j * 2 + 1];
          missing &= missing - 1;
        }
    }

  return idx + 1;
}

static void ___H_fast_handler_get_rest(___processor_state ___ps)
{
  ___REST_FAST_DECL_CSTACK
  ___execution_context *ctx = ___ps->context;
  ___SCMOBJ target = ___ps->temp1;
  ___WORD np = ___PRD_NBPARMS(___SUBTYPED_HEADER(target));
  ___WORD na = ___ps->na;

  if (__builtin_expect(na >= 0 && na >= np - 1 && ___rest_hooks_gate_closed() && ctx != 0, 1))
    {
      ___WORD *hp_cur = ctx->hp;
      ___WORD *fp_cur = ctx->fp;
      ___WORD i = na - np + 1;
      ___WORD pre_slots = ___CAST(___WORD,
                            ___conc_rest_prepush_slots(
                              ___CAST(int64_t, na),
                              ___CAST(int64_t, ___NB_ARG_REGS),
                              1));
      if (__builtin_expect(___rest_fast_grant_fits_pure(___ps, hp_cur, fp_cur, i, np, pre_slots, 1), 1))
        {
          fp_cur = ___rest_fast_push_regs(ctx->r, fp_cur, na);
          ___SCMOBJ rest_param_list = ___rest_fast_build_pairs(&hp_cur, &fp_cur, i);
          *--fp_cur = rest_param_list;
          fp_cur = ___rest_fast_pop_regs(ctx->r, fp_cur, np);
          ctx->hp = hp_cur;
          ctx->fp = fp_cur;
          ___ps->na = -1;
          ctx->pc = target;
          ___REST_FAST_EXIT(target, ___ps);
          return;
        }
    }

  {
    ___SCMOBJ fb = ___fast_rest_fallback_lbl[0];
    ctx->pc = fb;
    ___REST_FAST_EXIT(fb, ___ps);
  }
}

#if defined(__GNUC__) && !defined(__clang__)
#define ___REST_FAST_NO_VEC __attribute__((optimize("no-tree-vectorize")))
#else
#define ___REST_FAST_NO_VEC
#endif

static void ___REST_FAST_NO_VEC ___H_fast_handler_get_key(___processor_state ___ps)
{
  ___REST_FAST_DECL_CSTACK
  ___execution_context *ctx = ___ps->context;
  ___SCMOBJ target = ___ps->temp1;
  ___WORD np = ___PRD_NBPARMS(___SUBTYPED_HEADER(target));
  ___WORD na = ___ps->na;
  ___WORD nb_req_opt = ___ps->temp2;
  ___WORD nb_key = np - nb_req_opt;
  ___WORD k = na - nb_req_opt;

  if (__builtin_expect(na >= 0 && k >= 0 && (k & 1) == 0 &&
                       nb_key > 0 && nb_key <= ___REST_KEY_SMALL_CAP &&
                       ctx != 0, 1))
    {
      ___WORD *fp_cur = ctx->fp;
      ___WORD pre_slots = ___CAST(___WORD,
                            ___conc_rest_prepush_slots(
                              ___CAST(int64_t, na),
                              ___CAST(int64_t, ___NB_ARG_REGS),
                              ___CAST(int64_t, nb_key)));
      ___UWORD sd = ___CAST(___UWORD, fp_cur) - ___ps->stack_fast_floor_b;
      if (__builtin_expect(fp_cur != 0 &&
                           sd < ___ps->stack_fast_limit_b &&
                           sd >= (___CAST(___UWORD, pre_slots) << ___LWS), 1))
        {
          ___SCMOBJ *key_vals = ___ps->mem.rest_key_inline_;
          const ___WORD *kdp = ___BODY_AS(___ps->temp3, ___tVECTOR);
          fp_cur = ___rest_fast_push_regs(ctx->r, fp_cur, na);
          ___WORD fnk = ___rest_fast_parse_key_small(fp_cur, k, kdp, nb_key, key_vals, 0);
          if (__builtin_expect(fnk == 0, 1))
            {
              ___WORD i;
              fp_cur += k;
              for (i = 0; i < nb_key; i++)
                *--fp_cur = key_vals[i];
              fp_cur = ___rest_fast_pop_regs(ctx->r, fp_cur, np);
              ctx->fp = fp_cur;
              ___ps->na = -1;
              ctx->pc = target;
              ___REST_FAST_EXIT(target, ___ps);
              return;
            }
        }
    }

  {
    ___SCMOBJ fb = ___fast_rest_fallback_lbl[1];
    ctx->pc = fb;
    ___REST_FAST_EXIT(fb, ___ps);
  }
}

static void ___REST_FAST_NO_VEC ___H_fast_handler_get_key_rest(___processor_state ___ps)
{
  ___REST_FAST_DECL_CSTACK
  ___execution_context *ctx = ___ps->context;
  ___WORD np = ___PRD_NBPARMS(___SUBTYPED_HEADER(___ps->temp1));
  ___WORD na = ___ps->na;
  ___WORD nb_req_opt = ___ps->temp2;
  ___WORD nb_key = (np - 1) - nb_req_opt;
  ___WORD k = na - nb_req_opt;

  if (__builtin_expect(na >= 0 && k >= 0 && k <= 1024 &&
                       nb_key > 0 && nb_key <= ___REST_KEY_SMALL_CAP &&
                       ___rest_hooks_gate_closed() && ctx != 0, 1))
    {
      ___WORD *fp_orig = ctx->fp;
      ___WORD push_slots = ___CAST(___WORD,
                             ___conc_rest_prepush_slots(
                               ___CAST(int64_t, na),
                               ___CAST(int64_t, ___NB_ARG_REGS),
                               0));
      ___UWORD sd = ___CAST(___UWORD, fp_orig) - ___ps->stack_fast_floor_b;
      if (__builtin_expect(fp_orig != 0 &&
                           sd < ___ps->stack_fast_limit_b &&
                           sd >= (___CAST(___UWORD, push_slots) << ___LWS), 1))
        {
          ___WORD dsssl_flag = ___ps->temp4;
          ___SCMOBJ *key_vals = ___ps->mem.rest_key_inline_;
          const ___WORD *kdp = ___BODY_AS(___ps->temp3, ___tVECTOR);
          ___WORD *fp_cur = ___rest_fast_push_regs(ctx->r, fp_orig, na);
          ___WORD fnk = ___rest_fast_parse_key_small(fp_cur, k, kdp, nb_key, key_vals, dsssl_flag != 0);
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
                  ___WORD *hp_cur = ctx->hp;
                  if (__builtin_expect(___rest_fast_grant_fits_pure(___ps, hp_cur, fp_cur, i, np, stack_slots, 1), 1))
                    {
                      ___SCMOBJ rest_param_list = ___rest_fast_build_pairs(&hp_cur, &fp_cur, i);
                      ___SCMOBJ *kv = key_vals;
                      ___WORD rem = nb_key;
                      fp_cur += j;
                      do
                        {
                          *--fp_cur = *kv++;
                        }
                      while (--rem > 0);
                      *--fp_cur = rest_param_list;
                      fp_cur = ___rest_fast_pop_regs(ctx->r, fp_cur, np);
                      {
                        ___SCMOBJ target = ___ps->temp1;
                        ctx->hp = hp_cur;
                        ctx->fp = fp_cur;
                        ___ps->na = -1;
                        ctx->pc = target;
                        ___REST_FAST_EXIT(target, ___ps);
                        return;
                      }
                    }
                }
            }
        }
    }

  {
    ___SCMOBJ fb = ___fast_rest_fallback_lbl[2];
    ctx->pc = fb;
    ___REST_FAST_EXIT(fb, ___ps);
  }
}

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
#define ___REST_FAST_ALIGN _Alignas(32)
#elif defined(__GNUC__) || defined(__clang__)
#define ___REST_FAST_ALIGN __attribute__((aligned(32)))
#else
#define ___REST_FAST_ALIGN
#endif

#define ___REST_FAST_LBL_INTRO \
  { ___LABEL_PLACEHOLDER1(___CAST_VOIDSTAR_TO_FAKEVOIDSTAR(___REF_FAL)) \
    ___CAST_HOST_TO_FAKEHOST(___CAST(___host, 0)), \
    ___MAKE_HD((1 << ___LWS), ___sVECTOR, ___PERM), \
    ___REF_FAL \
    ___LABEL_PLACEHOLDER2(___CAST_VOIDSTAR_TO_FAKEVOIDSTAR(___REF_FAL)) \
    ___LABEL_ZERO_FILL \
  }

#define ___REST_FAST_LBL_RET(fn, frm) \
  { ___LABEL_PLACEHOLDER1(___CAST(___FAKEVOIDSTAR, ___CAST(___UWORD, 0))) \
    ___CAST_HOST_TO_FAKEHOST(fn), \
    ___MAKE_HD(0, ___sRETURN, ___PERM), \
    frm \
    ___LABEL_PLACEHOLDER2(0) \
    ___LABEL_ZERO_FILL \
  }

static ___REST_FAST_ALIGN ___label_struct ___fast_rest_lbltbl[6] = {
  ___REST_FAST_LBL_INTRO,
  ___REST_FAST_LBL_RET(___H_fast_handler_get_rest, ___IFD(___RETN, 1, 0, 0x1L)),
  ___REST_FAST_LBL_INTRO,
  ___REST_FAST_LBL_RET(___H_fast_handler_get_key, ___IFD(___RETN, 1, 0, 0x1L)),
  ___REST_FAST_LBL_INTRO,
  ___REST_FAST_LBL_RET(___H_fast_handler_get_key_rest, ___IFD(___RETN, 1, 0, 0x1L))
};

static void ___setup_rest_fast_hosts(const ___SCMOBJ *labels)
{
  ___SCMOBJ lbl_rest = ___SUBTYPED_FROM_BODY(&___fast_rest_lbltbl[1].entry_or_descr);
  ___SCMOBJ lbl_key = ___SUBTYPED_FROM_BODY(&___fast_rest_lbltbl[3].entry_or_descr);
  ___SCMOBJ lbl_key_rest = ___SUBTYPED_FROM_BODY(&___fast_rest_lbltbl[5].entry_or_descr);

  ___fast_rest_fallback_lbl[0] = labels[___KERNEL_ROLE_handler_get_rest];
  ___fast_rest_fallback_lbl[1] = labels[___KERNEL_ROLE_handler_get_key];
  ___fast_rest_fallback_lbl[2] = labels[___KERNEL_ROLE_handler_get_key_rest];

  ___GSTATE->handler_get_rest = lbl_rest;
  ___GSTATE->handler_get_key = lbl_key;
  ___GSTATE->handler_get_key_rest = lbl_key_rest;
}

#else

static void ___setup_rest_fast_hosts(const ___SCMOBJ *labels)
{
  (void)labels;
}

#endif
