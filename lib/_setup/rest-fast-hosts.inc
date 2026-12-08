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
      ___EXT(___unwind_c_stack_to_trampoline)(___PSANC((ps))); \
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

___CONC_ALWAYS_INLINE ___SCMOBJ ___rest_fast_build_pairs_init(
    ___WORD **hp_io,
    ___WORD **fp_io,
    ___WORD i,
    ___SCMOBJ tail)
{
  ___SCMOBJ rest_param_list = tail;
  if (i > 0)
    {
      ___WORD *hp_cur = *hp_io;
      ___WORD *fp_cur = *fp_io;
      ___WORD const pair_hd = ___MAKE_HD_WORDS(___PAIR_SIZE, ___sPAIR);
      ___WORD pairs2 = i >> 1;
      ___WORD *const hp_end = hp_cur + pairs2 * (2 * (___PAIR_SIZE + ___PAIR_BODY));
      while (hp_cur < hp_end)
        {
          const uint64_t ref_off_b =
            ___CAST(uint64_t, (___REFERENCE_TO_BODY + ___PAIR_SIZE) * ___WS);
          const uint64_t pw_b =
            ___CAST(uint64_t, (___PAIR_SIZE + ___PAIR_BODY) * ___WS);
          ___SCMOBJ const car0 = *fp_cur++;
          ___SCMOBJ const car1 = *fp_cur++;
          uint64_t hp_u = ___CAST(uint64_t, ___CAST(___UWORD, hp_cur));
          uint64_t p0_u = ___conc_rest_pair_tag_addr(
            hp_u + pw_b, ref_off_b, ___CAST(uint64_t, ___tPAIR));
          uint64_t p1_u = ___conc_rest_pair_tag_addr(
            hp_u + (pw_b << 1), ref_off_b, ___CAST(uint64_t, ___tPAIR));
#if (defined(__GNUC__) || defined(__clang__)) && !defined(CBMC)
          /* Keep tagged pair pointers decoupled from the raw heap-cursor IV so
           * ARM64 codegen emits 3 aligned 16-byte stp stores per 2-pair step. */
          __asm__("" : "+r"(p0_u), "+r"(p1_u));
#endif
          ___SCMOBJ const p0 = ___CAST(___SCMOBJ, ___CAST(___UWORD, p0_u));
          hp_cur[0] = pair_hd;
          hp_cur[___PAIR_CDR + ___PAIR_BODY] = rest_param_list;
          hp_cur[___PAIR_CAR + ___PAIR_BODY] = car0;
          hp_cur[___PAIR_SIZE + ___PAIR_BODY] = pair_hd;
          hp_cur[___PAIR_SIZE + ___PAIR_BODY + ___PAIR_CDR + ___PAIR_BODY] = p0;
          hp_cur[___PAIR_SIZE + ___PAIR_BODY + ___PAIR_CAR + ___PAIR_BODY] = car1;
          hp_cur += 2 * (___PAIR_SIZE + ___PAIR_BODY);
          rest_param_list = ___CAST(___SCMOBJ, ___CAST(___UWORD, p1_u));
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

___CONC_ALWAYS_INLINE ___SCMOBJ ___rest_fast_build_pairs(
    ___WORD **hp_io,
    ___WORD **fp_io,
    ___WORD i)
{
  return ___rest_fast_build_pairs_init(hp_io, fp_io, i, ___NUL);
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
          /* Every descriptor entry `kdp[j * 2]` is a keyword; a non-keyword
           * terminates keyword scanning immediately without scanning `kdp`. */
          if (!___KEYWORDP(key))
            break;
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

#if defined(__GNUC__) && !defined(__clang__)
#define ___REST_FAST_NO_VEC __attribute__((optimize("no-tree-vectorize")))
#else
#define ___REST_FAST_NO_VEC
#endif

/* Outlined slow/small rest-parameter handler so `___H_fast_handler_get_rest`
 * stays a compact straight-line zero-spill leaf on the hot `tail3` path. */
#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline)) void ___REST_FAST_NO_VEC ___rest_fast_get_rest_slow(___processor_state ___ps)
#else
static void ___REST_FAST_NO_VEC ___rest_fast_get_rest_slow(___processor_state ___ps)
#endif
{
  ___REST_FAST_DECL_CSTACK
  ___execution_context *ctx = ___ps->context;
  ___SCMOBJ target = ___ps->temp1;
  ___WORD na = ___ps->na;
  ___WORD *hp_cur = __builtin_expect(ctx != 0, 1) ? ctx->hp : 0;
  ___WORD *fp_cur = __builtin_expect(ctx != 0, 1) ? ctx->fp : 0;
  ___WORD np = ___PRD_NBPARMS(___SUBTYPED_HEADER(target));
  unsigned int mode = ___conc_rest_direct_mode(
    ___CAST(int64_t, na), ___CAST(int64_t, np), ___CAST(int64_t, ___NB_ARG_REGS));

  if (__builtin_expect(mode < 3u && ___rest_hooks_gate_closed() && ctx != 0, 1))
    {
      ___WORD i = na - np + 1;
#if ___NB_ARG_REGS == 3
      if (mode == 1u)
        {
          /* All-in-registers zero-push path (`na <= 3 && np <= 3 && i < 3`):
           * `fp` is completely untouched and `r[1..np-1]` remain in place. */
          if (__builtin_expect(hp_cur != 0, 1))
            {
              ___UWORD words = ___CAST(___UWORD,
                                 ___conc_rest_grant_words(
                                   ___CAST(int64_t, i),
                                   ___CAST(int64_t, np),
                                   ___CAST(int64_t, ___VECTOR_BODY)));
              ___UWORD hd = ___CAST(___UWORD, hp_cur) - ___ps->heap_fast_lo_b;
              if (__builtin_expect(
                    hd < ___ps->heap_fast_bytes &&
                    (___ps->heap_fast_bytes - hd) >= (words << ___LWS), 1))
                {
                  ___SCMOBJ rest_param_list = ___NUL;
                  if (i > 0)
                    {
                      ___WORD const pair_hd = ___MAKE_HD_WORDS(___PAIR_SIZE, ___sPAIR);
                      ___WORD const pw = ___PAIR_SIZE + ___PAIR_BODY;
                      hp_cur[0] = pair_hd;
                      hp_cur[___PAIR_CDR + ___PAIR_BODY] = ___NUL;
                      hp_cur[___PAIR_CAR + ___PAIR_BODY] = ctx->r[na];
                      hp_cur += pw;
                      rest_param_list = ___PAIR_FROM_END(hp_cur);
                      if (i == 2)
                        {
                          hp_cur[0] = pair_hd;
                          hp_cur[___PAIR_CDR + ___PAIR_BODY] = rest_param_list;
                          hp_cur[___PAIR_CAR + ___PAIR_BODY] = ctx->r[na - 1];
                          hp_cur += pw;
                          rest_param_list = ___PAIR_FROM_END(hp_cur);
                        }
                      ctx->hp = hp_cur;
                    }
                  ctx->r[np] = rest_param_list;
                  ___ps->na = -1;
                  ctx->pc = target;
                  ___REST_FAST_EXIT(target, ___ps);
                  return;
                }
            }
        }
      else
#endif
        {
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
    }

  {
    ___SCMOBJ fb = ___fast_rest_fallback_lbl[0];
    ctx->pc = fb;
    ___REST_FAST_EXIT(fb, ___ps);
  }
}

static void ___REST_FAST_NO_VEC ___H_fast_handler_get_rest(___processor_state ___ps)
{
#if ___NB_ARG_REGS == 3
  ___REST_FAST_DECL_CSTACK
  ___execution_context *ctx = ___ps->context;
  ___SCMOBJ target = ___ps->temp1;
  ___WORD na = ___ps->na;
  ___WORD *hp_cur = __builtin_expect(ctx != 0, 1) ? ctx->hp : 0;
  ___WORD *fp_cur = __builtin_expect(ctx != 0, 1) ? ctx->fp : 0;
  ___WORD np = ___PRD_NBPARMS(___SUBTYPED_HEADER(target));

  if (__builtin_expect(
        ___conc_rest_tail3_fast_eligible_tight(
          ___CAST(int64_t, na), ___CAST(int64_t, np), UINT64_C(1023)) &&
        ___rest_hooks_gate_closed() && fp_cur != 0, 1))
    {
      ___WORD i = na - np + 1;
      ___UWORD words = ___CAST(___UWORD,
                         ___conc_rest_grant_words(
                           ___CAST(int64_t, i),
                           ___CAST(int64_t, np),
                           ___CAST(int64_t, ___VECTOR_BODY)));
      if (__builtin_expect(
            ___conc_rest_heap_window_ok(
              ___CAST(uint64_t, ___CAST(___UWORD, hp_cur)),
              ___CAST(uint64_t, ___ps->heap_fast_lo_b),
              ___CAST(uint64_t, ___ps->heap_fast_bytes),
              ___CAST(uint64_t, words << ___LWS)), 1))
        {
          ___WORD const pair_hd = ___MAKE_HD_WORDS(___PAIR_SIZE, ___sPAIR);
          ___WORD const pw = ___PAIR_SIZE + ___PAIR_BODY;
          const uint64_t ref_off_b =
            ___CAST(uint64_t, (___REFERENCE_TO_BODY + ___PAIR_SIZE) * ___WS);
          const uint64_t pw_b = ___CAST(uint64_t, pw * ___WS);
          uint64_t hp_u = ___CAST(uint64_t, ___CAST(___UWORD, hp_cur));
          uint64_t p0_u = ___conc_rest_pair_tag_addr(
            hp_u + pw_b, ref_off_b, ___CAST(uint64_t, ___tPAIR));
          uint64_t p1_u = ___conc_rest_pair_tag_addr(
            hp_u + (pw_b << 1), ref_off_b, ___CAST(uint64_t, ___tPAIR));
          uint64_t p2_u = ___conc_rest_pair_tag_addr(
            hp_u + pw_b * UINT64_C(3), ref_off_b, ___CAST(uint64_t, ___tPAIR));
          ___SCMOBJ const r1 = ctx->r[1];
          ___SCMOBJ const r2 = ctx->r[2];
          ___SCMOBJ const r3 = ctx->r[3];
#if (defined(__GNUC__) || defined(__clang__)) && !defined(CBMC)
          __asm__("" : "+r"(p0_u), "+r"(p1_u), "+r"(p2_u));
#endif
          ___SCMOBJ const p0 = ___CAST(___SCMOBJ, ___CAST(___UWORD, p0_u));
          ___SCMOBJ const p1 = ___CAST(___SCMOBJ, ___CAST(___UWORD, p1_u));
          ___SCMOBJ const p2 = ___CAST(___SCMOBJ, ___CAST(___UWORD, p2_u));
          ___SCMOBJ rest_param_list;
          hp_cur[0] = pair_hd;
          hp_cur[___PAIR_CDR + ___PAIR_BODY] = ___NUL;
          hp_cur[___PAIR_CAR + ___PAIR_BODY] = r3;
          hp_cur[pw] = pair_hd;
          hp_cur[pw + ___PAIR_CDR + ___PAIR_BODY] = p0;
          hp_cur[pw + ___PAIR_CAR + ___PAIR_BODY] = r2;
          hp_cur[2 * pw] = pair_hd;
          hp_cur[2 * pw + ___PAIR_CDR + ___PAIR_BODY] = p1;
          hp_cur[2 * pw + ___PAIR_CAR + ___PAIR_BODY] = r1;
          hp_cur += 3 * pw;
          rest_param_list = ___rest_fast_build_pairs_init(&hp_cur, &fp_cur, i - 3, p2);
          if (np >= 3)
            {
              ctx->r[3] = rest_param_list;
              ctx->r[2] = fp_cur[0];
              ctx->r[1] = fp_cur[1];
              fp_cur += 2;
            }
          else if (np == 2)
            {
              ctx->r[2] = rest_param_list;
              ctx->r[1] = *fp_cur++;
            }
          else
            {
              ctx->r[1] = rest_param_list;
            }
          ctx->hp = hp_cur;
          ctx->fp = fp_cur;
          ___ps->na = -1;
          ctx->pc = target;
          ___REST_FAST_EXIT(target, ___ps);
          return;
        }
    }
#endif
  ___rest_fast_get_rest_slow(___ps);
}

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

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline)) void ___REST_FAST_NO_VEC ___rest_fast_get_key_rest_wide(___processor_state ___ps)
#else
static void ___REST_FAST_NO_VEC ___rest_fast_get_key_rest_wide(___processor_state ___ps)
#endif
{
  ___REST_FAST_DECL_CSTACK
  ___execution_context *ctx = ___ps->context;
  ___WORD np = ___PRD_NBPARMS(___SUBTYPED_HEADER(___ps->temp1));
  ___WORD na = ___ps->na;
  ___WORD nb_req_opt = ___ps->temp2;
  ___WORD nb_key = (np - 1) - nb_req_opt;
  ___WORD k = na - nb_req_opt;
  ___WORD *fp_orig = ctx->fp;
  ___WORD *hp_cur = ctx->hp;
  ___WORD pre_slots = ___CAST(___WORD,
                        ___conc_rest_prepush_slots(
                          ___CAST(int64_t, na),
                          ___CAST(int64_t, ___NB_ARG_REGS),
                          ___CAST(int64_t, nb_key + 1)));
  ___UWORD upfront_words = ___CAST(___UWORD,
                             ___conc_key_rest_upfront_words(
                               ___CAST(int64_t, k),
                               ___CAST(int64_t, np),
                               ___CAST(int64_t, ___VECTOR_BODY)));
  ___UWORD sd = ___CAST(___UWORD, fp_orig) - ___ps->stack_fast_floor_b;
  ___UWORD hd = ___CAST(___UWORD, hp_cur) - ___ps->heap_fast_lo_b;
  if (__builtin_expect(fp_orig != 0 && hp_cur != 0 &&
                       sd < ___ps->stack_fast_limit_b &&
                       sd >= (___CAST(___UWORD, pre_slots) << ___LWS) &&
                       hd < ___ps->heap_fast_bytes &&
                       (___ps->heap_fast_bytes - hd) >= (upfront_words << ___LWS), 1))
    {
      ___WORD dsssl_flag = ___ps->temp4;
      ___SCMOBJ *key_vals = ___ps->mem.rest_key_inline_;
      const ___WORD *kdp = ___BODY_AS(___ps->temp3, ___tVECTOR);
      ___WORD *fp_cur = ___rest_fast_push_regs(ctx->r, fp_orig, na);
      ___WORD fnk = ___rest_fast_parse_key_small(fp_cur, k, kdp, nb_key, key_vals, dsssl_flag != 0);
      if (__builtin_expect(fnk >= 0, 1))
        {
          ___WORD i;
          if (!dsssl_flag)
            i = fnk;
          else
            {
#ifdef ___REJECT_ILLEGAL_DSSSL_PARAMETER_LIST
              if (__builtin_expect((k & 1) != 0 || fnk != 0, 0))
                goto fallback;
#endif
              i = k;
            }
          {
            ___WORD j = k - i;
            ___SCMOBJ rest_param_list = ___rest_fast_build_pairs(&hp_cur, &fp_cur, i);
            fp_cur += j;
#if ___NB_ARG_REGS == 3
            {
              ___WORD push_keys = ___CAST(___WORD,
                                    ___conc_key_rest_direct_push_count(
                                      ___CAST(int64_t, nb_key), 3));
              ___WORD idx_k;
              for (idx_k = 0; idx_k < push_keys; idx_k++)
                *--fp_cur = key_vals[idx_k];
              if (__builtin_expect(nb_key >= 2, 1))
                {
                  ctx->r[1] = key_vals[nb_key - 2];
                  ctx->r[2] = key_vals[nb_key - 1];
                  ctx->r[3] = rest_param_list;
                }
              else if (nb_req_opt == 0)
                {
                  ctx->r[1] = key_vals[0];
                  ctx->r[2] = rest_param_list;
                }
              else
                {
                  ctx->r[1] = *fp_cur++;
                  ctx->r[2] = key_vals[0];
                  ctx->r[3] = rest_param_list;
                }
            }
#else
            {
              ___SCMOBJ *kv = key_vals;
              ___WORD rem = nb_key;
              do
                {
                  *--fp_cur = *kv++;
                }
              while (--rem > 0);
              *--fp_cur = rest_param_list;
              fp_cur = ___rest_fast_pop_regs(ctx->r, fp_cur, np);
            }
#endif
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

#ifdef ___REJECT_ILLEGAL_DSSSL_PARAMETER_LIST
fallback:
#endif
  {
    ___SCMOBJ fb = ___fast_rest_fallback_lbl[2];
    ctx->pc = fb;
    ___REST_FAST_EXIT(fb, ___ps);
  }
}

#if ___NB_ARG_REGS == 3
/* Outlined cold finish tail-helper for register-direct zero-push key+rest:
 * handles default keyword reload (miss_mask != 0) and nb_key == 1 register
 * layout via an 8-register tail-branch so ___H_fast_handler_get_key_rest
 * stays a compact zero-call, zero-spill fast host. */
#if defined(__GNUC__) || defined(__clang__)
static __attribute__((noinline)) void ___REST_FAST_NO_VEC ___rest_fast_key_rest_finish_cold
#else
static void ___REST_FAST_NO_VEC ___rest_fast_key_rest_finish_cold
#endif
   (___processor_state ___ps,
    ___WORD *hp_cur,
    ___WORD *fp_cur,
    ___SCMOBJ kv0,
    ___SCMOBJ kv1,
    ___SCMOBJ rest_param_list,
    unsigned int seen_mask,
    ___WORD nb_key)
{
  ___REST_FAST_DECL_CSTACK
  ___execution_context *ctx = ___ps->context;
  unsigned int miss_mask = ___conc_key_rest_default_reload_mask(
    seen_mask, ___CAST(int64_t, nb_key));
  if (miss_mask != 0u)
    {
      const ___WORD *kdp_def = ___BODY_AS(
        ___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(&___ps->temp3)),
        ___tVECTOR);
      if ((miss_mask & 1u) != 0u)
        kv0 = kdp_def[1];
      if ((miss_mask & 2u) != 0u)
        kv1 = kdp_def[3];
    }
  if (nb_key == 2)
    {
      ctx->r[1] = kv0;
      ctx->r[2] = kv1;
      ctx->r[3] = rest_param_list;
    }
  else
    {
      ___WORD req_opt_cold = ___WORD_LOAD_RELAXED(&___ps->temp2);
      unsigned int layout = ___conc_key_rest_finish_layout(
        ___CAST(int64_t, nb_key),
        ___CAST(int64_t, req_opt_cold));
      if (layout == 1u)
        {
          ctx->r[1] = kv0;
          ctx->r[2] = rest_param_list;
        }
      else
        {
          ctx->r[1] = *fp_cur++;
          ctx->r[2] = kv0;
          ctx->r[3] = rest_param_list;
        }
    }
  {
    ___SCMOBJ target = ___ps->temp1;
    ctx->hp = hp_cur;
    ctx->fp = fp_cur;
    ___ps->na = -1;
    ctx->pc = target;
    ___REST_FAST_EXIT(target, ___ps);
  }
}

/* Outlined zero-push tail-3 pair-builder for early positional termination in
 * ___H_fast_handler_get_key_rest (7 register args via packed meta). Uses
 * decoupled tagged pair addresses for aligned 16-byte stores and tail-branches
 * to ___rest_fast_key_rest_finish_cold when defaults or nb_key == 1 apply. */
#if defined(__GNUC__) || defined(__clang__)
static __attribute__((noinline)) void ___REST_FAST_NO_VEC ___rest_fast_key_rest_tail3_cold
#else
static void ___REST_FAST_NO_VEC ___rest_fast_key_rest_tail3_cold
#endif
   (___processor_state ___ps,
    ___WORD *hp_cur,
    ___WORD *fp_cur,
    ___SCMOBJ kv0,
    ___SCMOBJ kv1,
    ___WORD rem_stk,
    uint64_t meta)
{
  ___REST_FAST_DECL_CSTACK
  ___execution_context *ctx = ___ps->context;
  ___WORD const pair_hd = ___MAKE_HD_WORDS(___PAIR_SIZE, ___sPAIR);
  ___WORD const pw = ___PAIR_SIZE + ___PAIR_BODY;
  const uint64_t ref_off_b =
    ___CAST(uint64_t, (___REFERENCE_TO_BODY + ___PAIR_SIZE) * ___WS);
  const uint64_t pw_b = ___CAST(uint64_t, pw * ___WS);
  uint64_t hp_u = ___CAST(uint64_t, ___CAST(___UWORD, hp_cur));
  uint64_t p0_u = ___conc_rest_pair_tag_addr(
    hp_u + pw_b, ref_off_b, ___CAST(uint64_t, ___tPAIR));
  uint64_t p1_u = ___conc_rest_pair_tag_addr(
    hp_u + (pw_b << 1), ref_off_b, ___CAST(uint64_t, ___tPAIR));
  uint64_t p2_u = ___conc_rest_pair_tag_addr(
    hp_u + pw_b * UINT64_C(3), ref_off_b, ___CAST(uint64_t, ___tPAIR));
  ___SCMOBJ const r1 = ctx->r[1];
  ___SCMOBJ const r2 = ctx->r[2];
  ___SCMOBJ const r3 = ctx->r[3];
#if (defined(__GNUC__) || defined(__clang__)) && !defined(CBMC)
  __asm__("" : "+r"(p0_u), "+r"(p1_u), "+r"(p2_u));
#endif
  ___SCMOBJ const p0 = ___CAST(___SCMOBJ, ___CAST(___UWORD, p0_u));
  ___SCMOBJ const p1 = ___CAST(___SCMOBJ, ___CAST(___UWORD, p1_u));
  ___SCMOBJ const p2 = ___CAST(___SCMOBJ, ___CAST(___UWORD, p2_u));
  ___WORD m = ___CAST(___WORD, ___conc_key_rest_meta_m(meta));
  unsigned int seen_mask = ___conc_key_rest_meta_seen(meta);
  ___WORD nb_key = ___CAST(___WORD, ___conc_key_rest_meta_nb_key(meta));
  ___SCMOBJ rest_param_list;

  hp_cur[0] = pair_hd;
  hp_cur[___PAIR_CDR + ___PAIR_BODY] = ___NUL;
  hp_cur[___PAIR_CAR + ___PAIR_BODY] = r3;
  hp_cur[pw] = pair_hd;
  hp_cur[pw + ___PAIR_CDR + ___PAIR_BODY] = p0;
  hp_cur[pw + ___PAIR_CAR + ___PAIR_BODY] = r2;
  hp_cur[2 * pw] = pair_hd;
  hp_cur[2 * pw + ___PAIR_CDR + ___PAIR_BODY] = p1;
  hp_cur[2 * pw + ___PAIR_CAR + ___PAIR_BODY] = r1;
  hp_cur += 3 * pw;
  rest_param_list = ___rest_fast_build_pairs_init(&hp_cur, &fp_cur, rem_stk, p2);
  fp_cur += (m - rem_stk);

  if (__builtin_expect(!___conc_key_rest_fast2_complete(
                         seen_mask, ___CAST(int64_t, nb_key)), 1))
    {
      ___rest_fast_key_rest_finish_cold(
        ___ps, hp_cur, fp_cur, kv0, kv1, rest_param_list, seen_mask, nb_key);
      return;
    }
  {
    ___SCMOBJ target = ___ps->temp1;
    ctx->r[1] = kv0;
    ctx->r[2] = kv1;
    ctx->r[3] = rest_param_list;
    ctx->hp = hp_cur;
    ctx->fp = fp_cur;
    ___ps->na = -1;
    ctx->pc = target;
    ___REST_FAST_EXIT(target, ___ps);
  }
}

/* Outlined even-m (odd k >= 3) register-pair (r1, r2) + trailing single-pair
 * r3 handler for ___H_fast_handler_get_key_rest (8 register args via packed
 * meta), keeping the hot odd-m fallthrough straight-line and zero-spill. */
#if defined(__GNUC__) || defined(__clang__)
static __attribute__((noinline)) void ___REST_FAST_NO_VEC ___rest_fast_key_rest_even_cold
#else
static void ___REST_FAST_NO_VEC ___rest_fast_key_rest_even_cold
#endif
   (___processor_state ___ps,
    ___WORD *hp_cur,
    ___WORD *fp_cur,
    ___SCMOBJ kv0,
    ___SCMOBJ kv1,
    ___SCMOBJ kw0,
    ___SCMOBJ kw1,
    uint64_t meta)
{
  ___REST_FAST_DECL_CSTACK
  ___WORD ___temp;
  ___execution_context *ctx = ___ps->context;
  ___WORD m = ___CAST(___WORD, ___conc_key_rest_meta_m(meta));
  unsigned int seen_mask = ___conc_key_rest_meta_seen(meta);
  ___WORD nb_key = ___CAST(___WORD, ___conc_key_rest_meta_nb_key(meta));
  ___SCMOBJ r1 = ctx->r[1];
  int rslot = ___conc_key_rest_reg2_match_sentinel(
                ___CAST(uint64_t, ___CAST(___UWORD, r1)),
                ___CAST(uint64_t, ___CAST(___UWORD, kw0)),
                ___CAST(uint64_t, ___CAST(___UWORD, kw1)));
  if (rslot == 0)
    {
      unsigned int fbit = ___conc_key_rest_slot_first_bit(seen_mask, 0);
      if (__builtin_expect(fbit != 0u, 1))
        {
          seen_mask |= fbit;
          kv0 = ctx->r[2];
        }
    }
  else if (rslot == 1)
    {
      unsigned int fbit = ___conc_key_rest_slot_first_bit(seen_mask, 1);
      if (__builtin_expect(fbit != 0u, 1))
        {
          seen_mask |= fbit;
          kv1 = ctx->r[2];
        }
    }
  else if (!___KEYWORDP(r1))
    {
      ___rest_fast_key_rest_tail3_cold(___ps, hp_cur, fp_cur, kv0, kv1, 0, meta);
      return;
    }
  else
    {
      ___SCMOBJ fb = ___fast_rest_fallback_lbl[2];
      ctx->pc = fb;
      ___REST_FAST_EXIT(fb, ___ps);
      return;
    }
  {
    ___WORD const pair_hd = ___MAKE_HD_WORDS(___PAIR_SIZE, ___sPAIR);
    ___WORD const pw = ___PAIR_SIZE + ___PAIR_BODY;
    const uint64_t ref_off_b =
      ___CAST(uint64_t, (___REFERENCE_TO_BODY + ___PAIR_SIZE) * ___WS);
    const uint64_t pw_b = ___CAST(uint64_t, pw * ___WS);
    uint64_t hp_u = ___CAST(uint64_t, ___CAST(___UWORD, hp_cur));
    uint64_t p0_u = ___conc_rest_pair_tag_addr(
      hp_u + pw_b, ref_off_b, ___CAST(uint64_t, ___tPAIR));
    ___SCMOBJ const r3 = ctx->r[3];
#if (defined(__GNUC__) || defined(__clang__)) && !defined(CBMC)
    __asm__("" : "+r"(p0_u));
#endif
    ___SCMOBJ const rest_param_list = ___CAST(___SCMOBJ, ___CAST(___UWORD, p0_u));
    hp_cur[0] = pair_hd;
    hp_cur[___PAIR_CDR + ___PAIR_BODY] = ___NUL;
    hp_cur[___PAIR_CAR + ___PAIR_BODY] = r3;
    hp_cur += pw;
    fp_cur += m;
    if (__builtin_expect(!___conc_key_rest_fast2_complete(
                           seen_mask, ___CAST(int64_t, nb_key)), 0))
      {
        ___rest_fast_key_rest_finish_cold(
          ___ps, hp_cur, fp_cur, kv0, kv1, rest_param_list, seen_mask, nb_key);
        return;
      }
    {
      ___SCMOBJ target = ___ps->temp1;
      ctx->r[1] = kv0;
      ctx->r[2] = kv1;
      ctx->r[3] = rest_param_list;
      ctx->hp = hp_cur;
      ctx->fp = fp_cur;
      ___ps->na = -1;
      ctx->pc = target;
      ___REST_FAST_EXIT(target, ___ps);
    }
  }
}
#endif

static void ___REST_FAST_NO_VEC ___H_fast_handler_get_key_rest(___processor_state ___ps)
{
  ___REST_FAST_DECL_CSTACK
  ___execution_context *ctx = ___ps->context;
  ___SCMOBJ target = ___ps->temp1;
  ___WORD na = ___ps->na;
  ___WORD nb_req_opt = ___ps->temp2;
  ___WORD *fp_early = __builtin_expect(ctx != 0, 1) ? ctx->fp : 0;
  ___WORD *hp_early = __builtin_expect(ctx != 0, 1) ? ctx->hp : 0;
  ___WORD np = ___PRD_NBPARMS(___SUBTYPED_HEADER(target));
  ___WORD dsssl_flag = ___ps->temp4;
  unsigned int dmode = ___conc_key_rest_dispatch_mode(
    ___CAST(int64_t, na),
    ___CAST(int64_t, nb_req_opt),
    ___CAST(int64_t, np),
    ___CAST(int64_t, dsssl_flag),
    ___CAST(int64_t, ___REST_KEY_SMALL_CAP),
    UINT64_C(1023));

  if (__builtin_expect(dmode != 0u && ___rest_hooks_gate_closed() && ctx != 0, 1))
    {
#if ___NB_ARG_REGS == 3
      if (__builtin_expect(dmode == 2u, 1))
        {
          ___WORD nb_key = (np - 1) - nb_req_opt;
          ___WORD k = na - nb_req_opt;
          {
            /* Register-direct zero-push path (`nb_key in {1,2}`, `k >= 3`,
               * `dsssl_flag == 0`): `fp` strictly rises by `m = k - 3`, so no
               * stack-limit check or push/reload of `r[1..3]` is required. */
              ___WORD *fp_cur = fp_early;
              ___WORD *hp_cur = hp_early;
              ___UWORD upfront_words = ___CAST(___UWORD,
                                         ___conc_key_rest_upfront_words(
                                           ___CAST(int64_t, k),
                                           ___CAST(int64_t, np),
                                           ___CAST(int64_t, ___VECTOR_BODY)));
              if (__builtin_expect(
                    fp_cur != 0 &&
                    ___conc_rest_heap_window_ok(
                      ___CAST(uint64_t, ___CAST(___UWORD, hp_cur)),
                      ___CAST(uint64_t, ___ps->heap_fast_lo_b),
                      ___CAST(uint64_t, ___ps->heap_fast_bytes),
                      ___CAST(uint64_t, upfront_words << ___LWS)), 1))
                {
                  ___WORD ___temp;
                  ___SCMOBJ kw0;
                  ___SCMOBJ kw1;
                  {
                    const ___WORD *kdp_init = ___BODY_AS(___ps->temp3, ___tVECTOR);
                    kw0 = kdp_init[0];
                    kw1 = (nb_key == 2) ? kdp_init[2] : kw0;
                  }
                  ___SCMOBJ kv0 = ___FAL;
                  ___SCMOBJ kv1 = ___FAL;
                  unsigned int seen_mask = 0u;
                  ___WORD m = ___CAST(___WORD,
                                ___conc_key_rest_zeropush_stk_words(
                                  ___CAST(int64_t, k), 3));
                  ___WORD rem_stk = m;
                  ___WORD const pair_hd = ___MAKE_HD_WORDS(___PAIR_SIZE, ___sPAIR);
                  ___WORD const pw = ___PAIR_SIZE + ___PAIR_BODY;
                  ___SCMOBJ rest_param_list;

                  while (rem_stk >= 2)
                    {
                      ___SCMOBJ key = fp_cur[rem_stk - 1];
                      int slot = ___conc_key_rest_reg2_match_sentinel(
                                   ___CAST(uint64_t, ___CAST(___UWORD, key)),
                                   ___CAST(uint64_t, ___CAST(___UWORD, kw0)),
                                   ___CAST(uint64_t, ___CAST(___UWORD, kw1)));
                      if (slot == 0)
                        {
                          if (__builtin_expect((seen_mask & 1u) == 0u, 1))
                            {
                              seen_mask |= 1u;
                              kv0 = fp_cur[rem_stk - 2];
                            }
                        }
                      else if (slot == 1)
                        {
                          if (__builtin_expect((seen_mask & 2u) == 0u, 1))
                            {
                              seen_mask |= 2u;
                              kv1 = fp_cur[rem_stk - 2];
                            }
                        }
                      else
                        {
                          if (!___KEYWORDP(key))
                            goto build_tail3_zp;
                          goto fallback;
                        }
                      rem_stk -= 2;
                    }

                  if (__builtin_expect(
                        !___conc_key_rest_is_odd_stk(___CAST(int64_t, rem_stk)), 0))
                    {
                      ___rest_fast_key_rest_even_cold(
                        ___ps, hp_cur, fp_cur, kv0, kv1, kw0, kw1,
                        ___conc_key_rest_pack_meta(
                          ___CAST(int64_t, m), seen_mask, ___CAST(int64_t, nb_key)));
                      return;
                    }
                  {
                    /* Odd m (even k >= 4): straddle pair (fp_cur[0], r1). */
                    ___SCMOBJ skey = fp_cur[0];
                    ___SCMOBJ r2;
                    int sslot = ___conc_key_rest_reg2_match_sentinel(
                                  ___CAST(uint64_t, ___CAST(___UWORD, skey)),
                                  ___CAST(uint64_t, ___CAST(___UWORD, kw0)),
                                  ___CAST(uint64_t, ___CAST(___UWORD, kw1)));
                    if (sslot == 0)
                      {
                        unsigned int fbit = ___conc_key_rest_slot_first_bit(seen_mask, 0);
                        if (__builtin_expect(fbit != 0u, 1))
                          {
                            seen_mask |= fbit;
                            kv0 = ctx->r[1];
                          }
                      }
                    else if (sslot == 1)
                      {
                        unsigned int fbit = ___conc_key_rest_slot_first_bit(seen_mask, 1);
                        if (__builtin_expect(fbit != 0u, 1))
                          {
                            seen_mask |= fbit;
                            kv1 = ctx->r[1];
                          }
                      }
                    else if (!___KEYWORDP(skey))
                      {
                        rem_stk = 1;
                        goto build_tail3_zp;
                      }
                    else
                      goto fallback;

                    /* Final register pair (r2, r3): non-subtyped low tags cannot
                     * match subtyped keyword descriptors or any keyword object,
                     * skipping both kw compares and header load on rest tails. */
                    r2 = ctx->r[2];
                    if (___conc_key_rest_non_subtyped_tag(
                          (uint64_t)___CAST(___UWORD, r2),
                          (uint64_t)((___CAST(___UWORD, 1) << ___TB) - ___CAST(___UWORD, 1)),
                          (uint64_t)___tSUBTYPED))
                      goto build_pair2_r2_r3_zp;
                    {
                      int rslot = ___conc_key_rest_reg2_match_sentinel(
                                    ___CAST(uint64_t, ___CAST(___UWORD, r2)),
                                    ___CAST(uint64_t, ___CAST(___UWORD, kw0)),
                                    ___CAST(uint64_t, ___CAST(___UWORD, kw1)));
                      if (rslot == 0)
                        {
                          unsigned int fbit = ___conc_key_rest_slot_first_bit(seen_mask, 0);
                          if (__builtin_expect(fbit != 0u, 1))
                            {
                              seen_mask |= fbit;
                              kv0 = ctx->r[3];
                            }
                          rest_param_list = ___NUL;
                        }
                      else if (rslot == 1)
                        {
                          unsigned int fbit = ___conc_key_rest_slot_first_bit(seen_mask, 1);
                          if (__builtin_expect(fbit != 0u, 1))
                            {
                              seen_mask |= fbit;
                              kv1 = ctx->r[3];
                            }
                          rest_param_list = ___NUL;
                        }
                      else if (!___KEYWORDP(r2))
                        {
build_pair2_r2_r3_zp:
                          {
                            const uint64_t ref_off_b =
                              ___CAST(uint64_t, (___REFERENCE_TO_BODY + ___PAIR_SIZE) * ___WS);
                            const uint64_t pw_b = ___CAST(uint64_t, pw * ___WS);
                            uint64_t hp_u = ___CAST(uint64_t, ___CAST(___UWORD, hp_cur));
                            uint64_t p0_u = ___conc_rest_pair_tag_addr(
                              hp_u + pw_b, ref_off_b, ___CAST(uint64_t, ___tPAIR));
                            uint64_t p1_u = ___conc_rest_pair_tag_addr(
                              hp_u + (pw_b << 1), ref_off_b, ___CAST(uint64_t, ___tPAIR));
                            ___SCMOBJ const r3 = ctx->r[3];
#if (defined(__GNUC__) || defined(__clang__)) && !defined(CBMC)
                            __asm__("" : "+r"(p0_u), "+r"(p1_u));
#endif
                            ___SCMOBJ const p0 = ___CAST(___SCMOBJ, ___CAST(___UWORD, p0_u));
                            ___SCMOBJ const p1 = ___CAST(___SCMOBJ, ___CAST(___UWORD, p1_u));
                            hp_cur[0] = pair_hd;
                            hp_cur[___PAIR_CDR + ___PAIR_BODY] = ___NUL;
                            hp_cur[___PAIR_CAR + ___PAIR_BODY] = r3;
                            hp_cur[pw] = pair_hd;
                            hp_cur[pw + ___PAIR_CDR + ___PAIR_BODY] = p0;
                            hp_cur[pw + ___PAIR_CAR + ___PAIR_BODY] = r2;
                            hp_cur += 2 * pw;
                            rest_param_list = p1;
                          }
                        }
                      else
                        goto fallback;
                    }
                    fp_cur += m;
                  }
                  goto finish_zp;

build_tail3_zp:
                  ___rest_fast_key_rest_tail3_cold(
                    ___ps, hp_cur, fp_cur, kv0, kv1, rem_stk,
                    ___conc_key_rest_pack_meta(
                      ___CAST(int64_t, m), seen_mask, ___CAST(int64_t, nb_key)));
                  return;

finish_zp:
                  if (__builtin_expect(
                        !___conc_key_rest_fast2_complete(
                          seen_mask, ___CAST(int64_t, nb_key)), 0))
                    {
                      ___rest_fast_key_rest_finish_cold(
                        ___ps, hp_cur, fp_cur, kv0, kv1, rest_param_list,
                        seen_mask, nb_key);
                      return;
                    }
                  {
                    ctx->r[1] = kv0;
                    ctx->r[2] = kv1;
                    ctx->r[3] = rest_param_list;
                    ctx->hp = hp_cur;
                    ctx->fp = fp_cur;
                    ___ps->na = -1;
                    ctx->pc = target;
                    ___REST_FAST_EXIT(target, ___ps);
                    return;
                  }
                }
              goto fallback;
            }
        }
#endif
      ___rest_fast_get_key_rest_wide(___ps);
      return;
    }

fallback:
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
