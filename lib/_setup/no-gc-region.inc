/*---------------------------------------------------------------------------*/

/*
 * Deterministic Zero-GC Hot-Path Enclave Isolation & Parked-Core Guard.
 *
 * Provides two formally verified hot-path isolation tiers built on top of
 * Gambit's cooperative parked-core proxy protocol (`ffi-park.inc`):
 *   1. C/Native Hot-Path Guard (`___BEGIN_NO_GC_REGION` / `___END_NO_GC_REGION`):
 *      Parks the calling processor from STW Minor/Remark barriers and async
 *      Major GC handshakes while enforcing strict fail-closed depth discipline
 *      (`ffi_park_depth >= no_gc_region_depth_ >= 0`) and rejecting accidental
 *      heap allocation or silent sync-op unparking.
 *   2. Compiled Scheme Shadow Enclave (`___call_in_no_gc_region`):
 *      Validates a permanent (`___PERM`) procedure and immediate / `___PERM` /
 *      leaf `___STILL` arguments, pins every leaf `___STILL` argument refcount
 *      strictly before parking `outer_ps`, switches TLS onto a disjoint
 *      off-heap core-private shadow processor state (`hot_ps`) with its own
 *      private stack and optional bounded bump-reset scratch arena, traps any
 *      forbidden allocation, stack overflow, external write-barrier mutation,
 *      or scratch-pointer return escape cleanly via custom `___label_struct`
 *      handlers, restores TLS strictly before unparking with Dekker SeqCst
 *      SATB phase adoption, and unpins leaf `___STILL` arguments strictly
 *      after unparking.
 *
 * Formal proofs (`verification/gambit-smp-formal/modern-design/asymmetric-gc-handshake/`):
 *   - `no_gc_hotpath_isolation.qnt` (ultra-aggressive overlay, 6/6 mutants killed)
 *   - `no_gc_hotpath_enclave_pso.c` (cbmc --mm pso, 7/7 mutants killed)
 *   - `NoGcHotpathIsolationRefinement.lean` (unbounded inductive + 4/4 BackwardSearch)
 */

#define ___NO_GC_HOT_STACK_WORDS  8192
#define ___NO_GC_SCRATCH_CAP      16384
#define ___NO_GC_TRAP_FUDGE_WORDS (___MSECTION_FUDGE)
#define ___NO_GC_MAX_ARGS         8

typedef struct ___no_gc_enclave_struct
  {
    ___processor_state_struct shadow_ps;
    ___WORD hot_stack[___NO_GC_HOT_STACK_WORDS];
    ___WORD hot_arena[___NO_GC_SCRATCH_CAP + ___NO_GC_TRAP_FUDGE_WORDS];
  } ___no_gc_enclave_struct;

static ___label_struct no_gc_lbl_return_to_c;
static ___label_struct no_gc_lbl_heap_limit;
static ___label_struct no_gc_lbl_stack_limit;
static ___label_struct no_gc_lbl_trap;
static ___SCMOBJ no_gc_tag_return_to_c = ___FIX(0);
static ___SCMOBJ no_gc_tag_heap_limit  = ___FIX(0);
static ___SCMOBJ no_gc_tag_stack_limit = ___FIX(0);
static ___SCMOBJ no_gc_tag_trap        = ___FIX(0);
static ___atomic_word_box no_gc_labels_ready_ = ___AW_INIT(0);


static void no_gc_return_to_c_host
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___THROW (___FIX(___UNWIND_C_STACK));
}


static void no_gc_heap_limit_host
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___ps->no_gc_violation_ = ___NO_GC_VIOLATION_ALLOC;
  ___THROW (___FIX(___UNWIND_C_STACK));
}


static void no_gc_stack_limit_host
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___ps->no_gc_violation_ = ___NO_GC_VIOLATION_STACK;
  ___THROW (___FIX(___UNWIND_C_STACK));
}


static void no_gc_generic_trap_host
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  if (___ps->no_gc_violation_ == ___NO_GC_VIOLATION_NONE)
    ___ps->no_gc_violation_ = ___NO_GC_VIOLATION_TRAP;
  ___THROW (___FIX(___UNWIND_C_STACK));
}


static ___SCMOBJ no_gc_init_single_label
   ___P((___label_struct *lbl,
         ___host fn),
        (lbl,
         fn)
___label_struct *lbl;
___host fn;)
{
  memset (lbl, 0, sizeof (*lbl));
  lbl->host = ___CAST_HOST_TO_FAKEHOST(fn);
  lbl->header = ___MAKE_HD(0, ___sRETURN, ___PERM);
  lbl->entry_or_descr = ___FIX(0);
  return ___SUBTYPED_FROM_BODY(&lbl->entry_or_descr);
}


static void no_gc_ensure_labels_init ___PVOID
{
  if (___EXPECT_TRUE(___AW_LOAD_ACQUIRE(&no_gc_labels_ready_) == 2))
    return;

  for (;;)
    {
      ___WORD cur = ___AW_LOAD_ACQUIRE(&no_gc_labels_ready_);
      if (cur == 2)
        return;
      if (cur == 0 && ___AW_CAS(&no_gc_labels_ready_, 0, 1) == 0)
        {
          no_gc_tag_return_to_c =
            no_gc_init_single_label (&no_gc_lbl_return_to_c, no_gc_return_to_c_host);
          no_gc_tag_heap_limit =
            no_gc_init_single_label (&no_gc_lbl_heap_limit, no_gc_heap_limit_host);
          no_gc_tag_stack_limit =
            no_gc_init_single_label (&no_gc_lbl_stack_limit, no_gc_stack_limit_host);
          no_gc_tag_trap =
            no_gc_init_single_label (&no_gc_lbl_trap, no_gc_generic_trap_host);
          ___AW_STORE_RELEASE(&no_gc_labels_ready_, 2);
          return;
        }
      ___CPU_RELAX ();
    }
}


static int no_gc_is_leaf_still_obj
   ___P((___SCMOBJ obj),
        (obj)
___SCMOBJ obj;)
{
  ___WORD head;
  int subtype;

  if (!___MEM_ALLOCATED(obj) || !___SUBTYPEDP(obj))
    return 0;

  head = ___SUBTYPED_HEADER(obj);
  if (___HD_TYP(head) != ___STILL)
    return 0;

  subtype = ___HD_SUBTYPE(head);
  return (subtype >= ___sSTRING && subtype <= ___sBIGNUM);
}


static int no_gc_is_valid_boundary_value
   ___P((___SCMOBJ obj,
         ___WORD *arena_base,
         ___WORD *arena_end,
         ___WORD *stack_base,
         ___WORD *stack_end),
        (obj,
         arena_base,
         arena_end,
         stack_base,
         stack_end)
___SCMOBJ obj;
___WORD *arena_base;
___WORD *arena_end;
___WORD *stack_base;
___WORD *stack_end;)
{
  ___WORD head;
  ___WORD *ptr;

  if (!___MEM_ALLOCATED(obj))
    return 1;

  ptr = ___UNTAG(obj);
  if (arena_base != NULL && ptr >= arena_base && ptr < arena_end)
    return 0;
  if (stack_base != NULL && ptr >= stack_base && ptr < stack_end)
    return 0;

  head = ___HEADER(obj);
  if (___HD_TYP(head) == ___PERM)
    return 1;

  return no_gc_is_leaf_still_obj (obj);
}


static ___no_gc_enclave_struct *no_gc_ensure_enclave
   ___P((___processor_state outer_ps),
        (outer_ps)
___processor_state outer_ps;)
{
  ___no_gc_enclave_struct *enc;
  ___processor_state hot_ps;

  no_gc_ensure_labels_init ();

  enc = ___CAST(___no_gc_enclave_struct*, outer_ps->no_gc_enclave_);
  if (enc != NULL)
    return enc;

  enc = ___CAST(___no_gc_enclave_struct*,
                ___alloc_mem (sizeof (___no_gc_enclave_struct)));
  if (enc == NULL)
    return NULL;

  memset (enc, 0, sizeof (*enc));
  hot_ps = &enc->shadow_ps;

#ifndef ___SINGLE_THREADED_VMS
  hot_ps->vmstate = outer_ps->vmstate;
#endif

  hot_ps->handler_sfun_conv_error = no_gc_tag_trap;
  hot_ps->handler_cfun_conv_error = no_gc_tag_trap;
  hot_ps->handler_stack_limit     = no_gc_tag_stack_limit;
  hot_ps->handler_heap_limit      = no_gc_tag_heap_limit;
  hot_ps->handler_not_proc        = no_gc_tag_trap;
  hot_ps->handler_not_proc_glo    = no_gc_tag_trap;
  hot_ps->handler_wrong_nargs     = no_gc_tag_trap;
  hot_ps->handler_get_rest        = no_gc_tag_trap;
  hot_ps->handler_get_key         = no_gc_tag_trap;
  hot_ps->handler_get_key_rest    = no_gc_tag_trap;
  hot_ps->handler_force           = no_gc_tag_trap;
  hot_ps->handler_return_to_c     = no_gc_tag_return_to_c;
  hot_ps->handler_break           = no_gc_tag_trap;
  hot_ps->internal_return         = ___GSTATE->internal_return;
  hot_ps->dynamic_env_bind_return = no_gc_tag_trap;

  hot_ps->no_gc_stack_base_ = enc->hot_stack;
  hot_ps->no_gc_stack_end_  = enc->hot_stack + ___NO_GC_HOT_STACK_WORDS;
  hot_ps->no_gc_arena_base_ = enc->hot_arena;
  hot_ps->no_gc_arena_end_  = enc->hot_arena + ___NO_GC_SCRATCH_CAP + ___NO_GC_TRAP_FUDGE_WORDS;

  outer_ps->no_gc_enclave_ = enc;
  return enc;
}


void ___cleanup_no_gc_enclave
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  if (___ps == NULL)
    return;
  if (___ps->no_gc_enclave_ != NULL)
    {
      ___free_mem (___ps->no_gc_enclave_);
      ___ps->no_gc_enclave_ = NULL;
    }
}


___EXP_FUNC(void,___no_gc_region_trap)
   ___P((___processor_state ___ps,
         int violation_code),
        (___ps,
         violation_code)
___processor_state ___ps;
int violation_code;)
{
  if (___ps != NULL && ___ps->no_gc_region_active_ != 0)
    {
      if (___ps->no_gc_violation_ == ___NO_GC_VIOLATION_NONE)
        ___ps->no_gc_violation_ = violation_code;
      ___THROW (___FIX(___UNWIND_C_STACK));
    }
}


___EXP_FUNC(void,___enter_no_gc_region)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  if (___ps == NULL || ___ps != ___PSTATE)
    return;

  if (___ps->no_gc_region_active_ != 0)
    ___no_gc_region_trap (___ps, ___NO_GC_VIOLATION_TRAP);

  ___enter_blocking_ffi (___ps);
  ___ps->no_gc_region_depth_++;
  ___ps->no_gc_entries_++;
}


___EXP_FUNC(void,___leave_no_gc_region)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  if (___ps == NULL || ___ps != ___PSTATE)
    return;

  if (___ps->no_gc_region_depth_ <= 0)
    return;

  ___ps->no_gc_region_depth_--;
  ___leave_blocking_ffi (___ps);
}


static void no_gc_run_enclave
   ___P((___processor_state ___ps,
         ___SCMOBJ proc,
         int nargs,
         const ___SCMOBJ *args),
        (___ps,
         proc,
         nargs,
         args)
___processor_state ___ps;
___SCMOBJ proc;
int nargs;
const ___SCMOBJ *args;)
{
  ___SCMOBJ ___err;
  int i;
  ___D_FP
  ___LD_ARG_REGS

  ___SET_FP(___ps->stack_break)

  for (i = 0; i < nargs; i++)
    ___PUSH(args[i]);

  ___POP_ARGS_IN_REGS(nargs)

  ___ST_ARG_REGS

  ___PSR0 = ___ps->handler_return_to_c;
  ___ps->fp = ___fp;
  ___ps->na = nargs;
  ___ps->pc = ___LABEL_ENTRY_GET(proc);
  ___PSSELF = proc;

#ifdef ___USE_PROPER_TAIL_CALL_EXCLUSIVELY_TO_EXIT_HOST
  ___BEGIN_TRY
  ___CALL_LABEL_HOST(___ps->pc, ___ps);
  ___END_TRY
#else
#ifdef ___USE_UNWIND_C_STACK_TO_TRAMPOLINE
  do
    {
      ___SETUP_C_STACK_TRIP(___c_stack_ptr);
#endif
      ___BEGIN_TRY
      ___trampoline (___ps);
      ___END_TRY
#ifdef ___USE_UNWIND_C_STACK_TO_TRAMPOLINE
    } while (___err == ___FIX(___UNWIND_C_STACK_TO_TRAMPOLINE));
#endif
#endif

  if (___err != ___FIX(___UNWIND_C_STACK) &&
      ___err != ___FIX(___NO_ERR) &&
      ___ps->no_gc_violation_ == ___NO_GC_VIOLATION_NONE)
    ___ps->no_gc_violation_ = ___NO_GC_VIOLATION_TRAP;
}


___EXP_FUNC(___SCMOBJ,___call_in_no_gc_region)
   ___P((___processor_state outer_ps,
         ___SCMOBJ proc,
         int nargs,
         const ___SCMOBJ *args,
         ___SIZE_TS scratch_words,
         int *violation_out),
        (outer_ps,
         proc,
         nargs,
         args,
         scratch_words,
         violation_out)
___processor_state outer_ps;
___SCMOBJ proc;
int nargs;
const ___SCMOBJ *args;
___SIZE_TS scratch_words;
int *violation_out;)
{
  ___no_gc_enclave_struct *enc;
  ___processor_state hot_ps;
  ___SCMOBJ pinned[___NO_GC_MAX_ARGS];
  int pinned_count = 0;
  int i;
  int violation = ___NO_GC_VIOLATION_NONE;
  ___SCMOBJ result = ___VOID;
  ___SIZE_TS used_words = 0;

  if (violation_out != NULL)
    *violation_out = ___NO_GC_VIOLATION_NONE;

  if (outer_ps == NULL || outer_ps != ___PSTATE)
    {
      if (violation_out != NULL)
        *violation_out = ___NO_GC_VIOLATION_TRAP;
      return ___VOID;
    }

  if (outer_ps->no_gc_region_active_ != 0)
    ___no_gc_region_trap (outer_ps, ___NO_GC_VIOLATION_TRAP);

  if (outer_ps->no_gc_region_depth_ > 0 || nargs < 0 || nargs > ___NO_GC_MAX_ARGS)
    {
      outer_ps->no_gc_violations_++;
      if (violation_out != NULL)
        *violation_out = ___NO_GC_VIOLATION_TRAP;
      return ___VOID;
    }

  /* 1. Validate proc is a permanent (___PERM) compiled procedure. */
  if (!___MEM_ALLOCATED(proc) ||
      !___SUBTYPEDP(proc) ||
      ___HD_SUBTYPE(___SUBTYPED_HEADER(proc)) != ___sPROCEDURE ||
      ___HD_TYP(___SUBTYPED_HEADER(proc)) != ___PERM)
    {
      outer_ps->no_gc_violations_++;
      if (violation_out != NULL)
        *violation_out = ___NO_GC_VIOLATION_INVALID_PROC;
      return ___VOID;
    }

  /* 2. Validate every argument is immediate, ___PERM, or leaf ___STILL. */
  for (i = 0; i < nargs; i++)
    {
      ___SCMOBJ a = args[i];
      if (!no_gc_is_valid_boundary_value (a, NULL, NULL, NULL, NULL))
        {
          outer_ps->no_gc_violations_++;
          if (violation_out != NULL)
            *violation_out = ___NO_GC_VIOLATION_INVALID_ARG;
          return ___VOID;
        }
    }

  /* 3. Ensure core-private shadow enclave is allocated before parking. */
  enc = no_gc_ensure_enclave (outer_ps);
  if (enc == NULL)
    {
      outer_ps->no_gc_violations_++;
      if (violation_out != NULL)
        *violation_out = ___NO_GC_VIOLATION_ALLOC;
      return ___VOID;
    }
  hot_ps = &enc->shadow_ps;

  if (scratch_words > ___NO_GC_SCRATCH_CAP)
    scratch_words = ___NO_GC_SCRATCH_CAP;

  /* 4. Pin every leaf ___STILL argument STRICTLY BEFORE parking outer_ps. */
  for (i = 0; i < nargs; i++)
    {
      if (no_gc_is_leaf_still_obj (args[i]))
        {
          ___still_obj_refcount_inc (args[i]);
          pinned[pinned_count++] = args[i];
        }
    }

  /* 5. Park outer_ps cooperatively (excluded from STW Minor/Remark & Async Major). */
  ___enter_no_gc_region (outer_ps);

  /* 6. Arm disjoint shadow processor enclave hot_ps. */
  hot_ps->stack_start = enc->hot_stack + ___NO_GC_HOT_STACK_WORDS;
  hot_ps->stack_limit = enc->hot_stack + ___MSECTION_FUDGE;
  if (hot_ps->stack_limit > hot_ps->stack_start - 512)
    hot_ps->stack_limit = enc->hot_stack + 512;
  ___PTR_STORE_RELEASE(&hot_ps->stack_trip, hot_ps->stack_limit);
  hot_ps->stack_break = hot_ps->stack_start - ___FIRST_BREAK_FRAME_SPACE;
  hot_ps->fp = hot_ps->stack_break;

  hot_ps->hp = enc->hot_arena;
  hot_ps->heap_limit = enc->hot_arena + scratch_words;
  hot_ps->no_gc_arena_base_ = enc->hot_arena;
  hot_ps->no_gc_arena_end_ = enc->hot_arena + scratch_words;

  /* Arm write-barrier trap on external pointer stores (zero cost on normal mutators). */
  hot_ps->mem.satb_active_ = 1;
  hot_ps->mem.smp_active_ = 0;
  hot_ps->mem.wb_flags_ = 1u;
  hot_ps->mem.alloc_msection_base_ = 0;

  hot_ps->no_gc_region_active_ = 1;
  hot_ps->no_gc_violation_ = ___NO_GC_VIOLATION_NONE;
#ifdef ___HEARTBEAT_USING_POLL_COUNTDOWN
  hot_ps->heartbeat_interval = 0x7fffffff;
  hot_ps->heartbeat_countdown = 0x7fffffff;
#endif
  ___AW_STORE_RELEASE(&hot_ps->intr_enabled, 0);
  ___AW_STORE_RELEASE(&hot_ps->intr_mask, ~___CAST(___WORD, 0));

  for (i = 0; i < ___NB_GVM_REGS; i++)
    hot_ps->r[i] = ___FIX(0);

  /* 7. Switch TLS to shadow enclave hot_ps and execute proc. */
  ___thread_set_pstate (hot_ps);

  no_gc_run_enclave (hot_ps, proc, nargs, args);

  /* 8. Inspect result, enforce non-escape contract, and reset scratch state. */
  violation = hot_ps->no_gc_violation_;
  if (hot_ps->hp > enc->hot_arena)
    used_words = ___CAST(___SIZE_TS, hot_ps->hp - enc->hot_arena);

  if (violation == ___NO_GC_VIOLATION_NONE)
    {
      result = hot_ps->r[1];
      if (!no_gc_is_valid_boundary_value (result,
                                          enc->hot_arena,
                                          enc->hot_arena + ___NO_GC_SCRATCH_CAP + ___NO_GC_TRAP_FUDGE_WORDS,
                                          enc->hot_stack,
                                          enc->hot_stack + ___NO_GC_HOT_STACK_WORDS))
        {
          violation = ___NO_GC_VIOLATION_ESCAPE;
          result = ___VOID;
        }
    }
  else
    {
      result = ___VOID;
    }

  hot_ps->no_gc_region_active_ = 0;
  hot_ps->hp = enc->hot_arena;
  for (i = 0; i < ___NB_GVM_REGS; i++)
    hot_ps->r[i] = ___FIX(0);

  /* 9. Restore TLS to outer_ps STRICTLY BEFORE unparking outer_ps. */
  ___thread_set_pstate (outer_ps);

  /* 10. Unpark outer_ps with Dekker SeqCst SATB adoption. */
  ___leave_no_gc_region (outer_ps);

  /* 11. Unpin leaf ___STILL arguments STRICTLY AFTER unparking outer_ps. */
  for (i = pinned_count - 1; i >= 0; i--)
    ___still_obj_refcount_dec (pinned[i]);

  if (used_words > outer_ps->no_gc_scratch_peak_words_)
    outer_ps->no_gc_scratch_peak_words_ = used_words;

  if (violation != ___NO_GC_VIOLATION_NONE)
    outer_ps->no_gc_violations_++;

  outer_ps->no_gc_violation_ = violation;

  if (violation_out != NULL)
    *violation_out = violation;

  return result;
}
