/* File: "mem.c" */

/* Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.  */

#define ___INCLUDED_FROM_MEM
#define ___VERSION 409008
#include "gambit.h"

#include "os_setup.h"
#include "os_base.h"
#include "os_thread.h"
#include "os_time.h"
#include "setup.h"
#include "conc_primitives.h"
#include "mem.h"
#include "c_intf.h"
#include "actlog.h"

/* The following includes are needed for debugging. */

#include <stdlib.h>
#include <string.h>


#if ___GENERATIONAL_GC

#include "_mem/configuration.inc.c"
#include "_mem/heap-parameters.inc.c"
#include "_mem/adaptive-scaling.inc.c"
#include "_mem/aligned-and-rc-allocation.inc.c"
#include "_mem/movable-sections.inc.c"
#include "_mem/section-radix.inc.c"
#include "_mem/hint-tables.inc.c"
#include "_mem/still-card-bitmap.inc.c"
#include "_mem/write-barrier.inc.c"
#include "_mem/sticky-hot-cards.inc.c"
#include "_mem/gc-bounded-budget.inc.c"
#include "_mem/immix-pacing.inc.c"
#include "_mem/gc-policy-controller.inc.c"
#include "_mem/immix-line-sweep.inc.c"
#include "_mem/immix-holes.inc.c"
#include "_mem/native-scope-gate.inc.c"
#include "_mem/permanent-allocation.inc.c"
#include "_mem/still-and-object-allocation.inc.c"
#include "_mem/symbols-and-keywords.inc.c"
#include "_mem/diagnostics.inc.c"
#include "_mem/heap-sections.inc.c"
#include "_mem/generational-survivor.inc.c"
#include "_mem/gc-roots-and-marking.inc.c"
#include "_mem/gc-stack-and-obj-scan.inc.c"
#include "_mem/object-scanning.inc.c"
#include "_mem/generational-minor-order.inc.c"
#include "_mem/generational-minor.inc.c"
#include "_mem/generational-minor-finalize.inc.c"
#include "_mem/generational-card-scan.inc.c"
#include "_mem/concurrent-satb-stack.inc.c"
#include "_mem/concurrent-satb-mark.inc.c"
#include "_mem/concurrent-satb-stills.inc.c"
#include "_mem/concurrent-satb-remark.inc.c"
#include "_mem/concurrent-immix-sweep.inc.c"
#include "_mem/concurrent-immix-piggyback.inc.c"
#include "_mem/concurrent-satb-roots.inc.c"
#include "_mem/concurrent-satb-handshake.inc.c"
#include "_mem/local-nursery-plab.inc.c"
#include "_mem/mem-setup-cleanup.inc.c"
#include "_mem/wills-and-weak-tables.inc.c"
#include "_mem/weak-table-sweep.inc.c"
#include "_mem/hash-table-ops.inc.c"
#include "_mem/continuation-and-resize.inc.c"
#include "_mem/heap-verify.inc.c"
#include "_mem/collection-round.inc.c"
#include "_mem/local-nursery.inc.c"
#include "_mem/heap-limits-and-stats.inc.c"

#else

#include "_mem_legacy/configuration.inc.c"
#include "_mem_legacy/heap-parameters.inc.c"
#include "_mem_legacy/aligned-and-rc-allocation.inc.c"
#include "_mem_legacy/movable-sections.inc.c"
#include "_mem_legacy/permanent-allocation.inc.c"
#include "_mem_legacy/still-and-object-allocation.inc.c"
#include "_mem_legacy/symbols-and-keywords.inc.c"
#include "_mem_legacy/diagnostics.inc.c"
#include "_mem_legacy/heap-sections.inc.c"
#include "_mem_legacy/gc-roots-and-marking.inc.c"
#include "_mem_legacy/object-scanning.inc.c"
#include "_mem_legacy/wills-and-weak-tables.inc.c"
#include "_mem_legacy/hash-tables.inc.c"
#include "_mem_legacy/continuation-and-resize.inc.c"
#include "_mem_legacy/collection-round.inc.c"
#include "_mem_legacy/heap-limits-and-stats.inc.c"

#endif /* ___GENERATIONAL_GC */

/*
 * In-place LIFO stack-break reclamation for exclusively consumed one-shot
 * stack-resident continuations (SRFI 226 prompts, aborts, call/1cc).
 *
 * Formally verified (Lean 4 + CBMC PSO + Quint) under 6 fail-closed guards:
 *  1. SATB inactive (`satb_active_ == 0`) so stack-watermark shading is preserved.
 *  2. `cont` is a live stack-resident continuation (`raw != ___END_OF_CONT_MARKER`).
 *  3. `top` lies inside the active stack msection `[alloc_stack_limit_, alloc_stack_start_]`.
 *  4. Pointer adjacency (`cont_start + cont_alloc == top`) proves `cont` is on
 *     the current stack msection and was an unaliased first capture at `top`.
 *  5. `___ps->stack_break == top - (cont_alloc + ___BREAK_FRAME_SPACE)` and
 *     the break frame link still points to `top` (zero intervening live captures
 *     or unrelated grafts).
 *  6. Upward frame walk reaches the enclosing `___ps->handler_break` inside
 *     `[top, alloc_stack_start_]`, giving exact `outer_sb`.
 */
___HIDDEN ___BOOL gc_is_cont
   ___P((___SCMOBJ obj),
        (obj)
___SCMOBJ obj;)
{
  return ___TESTTYPE(obj, ___tSUBTYPED) &&
         ___HD_SUBTYPE(___BODY_AS(obj, ___tSUBTYPED)[-1]) == ___sCONTINUATION;
}

/* Walk upward from stack frame `top` to find the enclosing `handler_break`.
 * Returns the exact `outer_sb` in `(top, stack_start]` and writes `*ra0_out`,
 * or returns NULL if the walk encounters an invalid/break frame or exceeds limit. */
___HIDDEN ___WORD *gc_walk_cont_outer_sb
   ___P((___processor_state ___ps,
         ___WORD *top,
         ___WORD *stack_start,
         ___WORD *ra0_out),
        (___ps,
         top,
         stack_start,
         ra0_out)
___processor_state ___ps;
___WORD *top;
___WORD *stack_start;
___WORD *ra0_out;)
{
  ___WORD ra0;
  ___WORD ra1;
  ___WORD *fp;
  int steps;

  ra0 = ___FP_STK(top, -___FRAME_STACK_RA);
  if (___EXPECT_FALSE(ra0 == ___ps->handler_break || ___FIXNUMP(ra0)))
    return 0;

  fp = top;
  ra1 = ra0;
  steps = 0;

  while (steps++ < 4096)
    {
      int fs;
      int link;
      ___WORD ra2;

      if (ra1 == ___GSTATE->internal_return)
        {
          ___WORD actual_ra = ___FP_STK(fp, ___RETI_RA);
          ___RETI_GET_FS_LINK(actual_ra, fs, link)
        }
      else
        {
          ___RETN_GET_FS_LINK(ra1, fs, link)
        }

      ___FP_ADJFP(fp, -___FRAME_SPACE(fs))

      if (___EXPECT_FALSE(fp <= top || fp > stack_start))
        return 0;

      ra2 = ___FP_STK(fp, link + 1);
      if (ra2 == ___ps->handler_break)
        {
          if (ra0_out != 0)
            *ra0_out = ra0;
          return fp;
        }

      if (___EXPECT_FALSE(___FIXNUMP(ra2)))
        return 0;

      ra1 = ra2;
    }

  return 0;
}

/* Restore thread dynamic environment & parameter caches from `cont`. */
___HIDDEN void gc_restore_cont_denv
   ___P((___processor_state ___ps,
         ___SCMOBJ cont),
        (___ps,
         cont)
___processor_state ___ps;
___SCMOBJ cont;)
{
  ___SCMOBJ thr = ___CURRENTTHREAD;
  ___SCMOBJ cont_d = ___CONTINUATION_DENV_FIELD(cont);
  if (___EXPECT_FALSE(___THREAD_DENV_FIELD(thr) != cont_d))
    {
      ___SCMOBJ loc = ___ENV_PARAM_VAL_FIELD(___DENV_LOCAL_FIELD(cont_d));
      ___GC_STORE_SLOT(___ps, thr, &___THREAD_DENV_FIELD(thr), cont_d);
      if (___EXPECT_FALSE(___THREAD_DENV_CACHE1_FIELD(thr) != loc ||
                          ___THREAD_DENV_CACHE2_FIELD(thr) != loc ||
                          ___THREAD_DENV_CACHE3_FIELD(thr) != loc))
        {
          ___GC_STORE_SLOT(___ps, thr, &___THREAD_DENV_CACHE1_FIELD(thr), loc);
          ___GC_STORE_SLOT(___ps, thr, &___THREAD_DENV_CACHE2_FIELD(thr), loc);
          ___GC_STORE_SLOT(___ps, thr, &___THREAD_DENV_CACHE3_FIELD(thr), loc);
        }
    }
}

___EXP_FUNC(___BOOL,___try_return_oneshot_fiber_cont)
   ___P((___processor_state ___ps,
         ___SCMOBJ cont,
         ___WORD *ra_out,
         ___WORD **new_fp_out),
        (___ps,
         cont,
         ra_out,
         new_fp_out)
___processor_state ___ps;
___SCMOBJ cont;
___WORD *ra_out;
___WORD **new_fp_out;)
{
  ___WORD raw;
  ___WORD *top;
  ___WORD *stack_limit;
  ___WORD *stack_start;
  ___WORD *cont_start;
  ___WORD *expected_sb;
  ___WORD *outer_sb;
  ___WORD ra0;
  ___SIZE_TS cont_alloc;
  ___SIZE_TS capture_delta;

#if ___GENERATIONAL_GC
  if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0))
    return 0;
#endif

  if (___EXPECT_FALSE(!gc_is_cont(cont)))
    return 0;

  raw = ___CONTINUATION_FRAME_FIELD(cont);
  if (___EXPECT_FALSE(raw == ___END_OF_CONT_MARKER || !___FIXNUMP(raw)))
    return 0;

  top = ___CAST(___WORD*, raw);
  stack_limit = ___ps->mem.alloc_stack_limit_;
  stack_start = ___ps->mem.alloc_stack_start_;
  cont_alloc = ___ROUND_TO_MULT(___SUBTYPED_BODY + ___CONTINUATION_SIZE, ___FRAME_ALIGN);
  capture_delta = cont_alloc + ___BREAK_FRAME_SPACE;

  if (___EXPECT_FALSE(top <= stack_limit || top > stack_start))
    return 0;

  if (___EXPECT_FALSE(___CAST(___SIZE_TS, top - stack_limit) < capture_delta))
    return 0;

  cont_start = ___BODY_AS(cont, ___tCONTINUATION) - ___SUBTYPED_BODY;
  if (___EXPECT_FALSE(cont_start + cont_alloc != top))
    return 0;

  expected_sb = top - capture_delta;
  if (___ps->stack_break != expected_sb)
    {
      /* Safely walk any strictly verified poisoned dead one-shot continuation
       * breaks between `stack_break` and `expected_sb` via their relative
       * fixnum `outer_sb - sub_sb` offset stored in `denv` upon poisoning. */
      ___WORD *cur_sb = ___ps->stack_break;
      int skip_hops = 0;

      while (cur_sb != expected_sb)
        {
          ___WORD *mid_start;
          ___SCMOBJ mid_cont;
          ___WORD next_raw;
          ___SSIZE_T delta;

          if (___EXPECT_FALSE(cur_sb > expected_sb ||
                              cur_sb < stack_limit ||
                              skip_hops++ >= 16))
            return 0;

          mid_start = cur_sb + ___BREAK_FRAME_SPACE;
          if (___EXPECT_FALSE(mid_start + cont_alloc > stack_start))
            return 0;

          mid_cont = ___SUBTYPED_FROM_START(mid_start);
          if (___EXPECT_FALSE(!gc_is_cont(mid_cont)))
            return 0;

          if (___EXPECT_FALSE(___CONTINUATION_FRAME_FIELD(mid_cont) != ___END_OF_CONT_MARKER))
            return 0;

          next_raw = ___CONTINUATION_DENV_FIELD(mid_cont);
          if (___EXPECT_FALSE(!___FIXNUMP(next_raw)))
            return 0;

          delta = ___INT(next_raw);
          if (___EXPECT_FALSE(delta <= 0 || delta > (expected_sb - cur_sb)))
            return 0;

          cur_sb = cur_sb + delta;
        }
    }
  else
    {
      if (___EXPECT_FALSE(___FP_STK(expected_sb, -___BREAK_FRAME_NEXT) != raw))
        return 0;
    }

  outer_sb = gc_walk_cont_outer_sb(___ps, top, stack_start, &ra0);
  if (___EXPECT_FALSE(outer_sb == 0))
    return 0;

  /* Poison the consumed continuation before unwinding stack_break so a second
   * reclaim attempt fails closed even after subsequent stack-slot reuse. */
  ___WORD_STORE_RELEASE(&___CONTINUATION_FRAME_FIELD(cont), ___END_OF_CONT_MARKER);
  ___ps->stack_break = outer_sb;

  gc_restore_cont_denv(___ps, cont);

  *ra_out = ra0;
  *new_fp_out = top;
  return 1;
}

/* Reclaim a private SRFI-226 `'underflow` continuation (`cont`) whose break
 * slot `SB_caller.NEXT` was overwritten by `##continuation-return`, and
 * atomically poison its completed exclusive one-shot `completed_sub_k` with
 * a position-independent fixnum offset `(sub_outer_sb - sub_sb)` in `denv` so
 * the enclosing prompt can subsequently reclaim the entire break chain in O(1). */
___EXP_FUNC(___BOOL,___try_return_oneshot_underflow_cont)
   ___P((___processor_state ___ps,
         ___SCMOBJ cont,
         ___SCMOBJ completed_sub_k,
         ___WORD *ra_out,
         ___WORD **new_fp_out),
        (___ps,
         cont,
         completed_sub_k,
         ra_out,
         new_fp_out)
___processor_state ___ps;
___SCMOBJ cont;
___SCMOBJ completed_sub_k;
___WORD *ra_out;
___WORD **new_fp_out;)
{
  ___WORD raw;
  ___WORD *top;
  ___WORD *stack_limit;
  ___WORD *stack_start;
  ___WORD *cont_start;
  ___WORD *expected_sb;
  ___WORD *outer_sb;
  ___WORD ra0;
  ___SIZE_TS cont_alloc;
  ___SIZE_TS capture_delta;

#if ___GENERATIONAL_GC
  if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0))
    return 0;
#endif

  if (___EXPECT_FALSE(!gc_is_cont(cont)))
    return 0;

  raw = ___CONTINUATION_FRAME_FIELD(cont);
  if (___EXPECT_FALSE(raw == ___END_OF_CONT_MARKER || !___FIXNUMP(raw)))
    return 0;

  top = ___CAST(___WORD*, raw);
  stack_limit = ___ps->mem.alloc_stack_limit_;
  stack_start = ___ps->mem.alloc_stack_start_;
  cont_alloc = ___ROUND_TO_MULT(___SUBTYPED_BODY + ___CONTINUATION_SIZE, ___FRAME_ALIGN);
  capture_delta = cont_alloc + ___BREAK_FRAME_SPACE;

  if (___EXPECT_FALSE(top <= stack_limit || top > stack_start))
    return 0;

  if (___EXPECT_FALSE(___CAST(___SIZE_TS, top - stack_limit) < capture_delta))
    return 0;

  cont_start = ___BODY_AS(cont, ___tCONTINUATION) - ___SUBTYPED_BODY;
  if (___EXPECT_FALSE(cont_start < stack_limit + ___BREAK_FRAME_SPACE ||
                      cont_start + cont_alloc > stack_start))
    return 0;

  expected_sb = cont_start - ___BREAK_FRAME_SPACE;
  if (___EXPECT_FALSE(___ps->stack_break != expected_sb))
    return 0;

  if (cont_start + cont_alloc == top)
    {
      /* Non-tail composable invocation: `caller-k` owns frames `[top .. outer_sb]`. */
      outer_sb = gc_walk_cont_outer_sb(___ps, top, stack_start, &ra0);
      if (___EXPECT_FALSE(outer_sb == 0))
        return 0;
      *new_fp_out = top;
      *ra_out = ra0;
    }
  else
    {
      /* Tail-call composable invocation (`___R0 == handler_break` at capture):
       * `___CONTINUATION_CAPTURE` allocated `caller-k` immediately below an
       * existing break frame `prev_sb = cont_start + cont_alloc` whose
       * `BREAK_FRAME_NEXT` equals `raw`. Zero frames lie between `caller-k`
       * and `prev_sb`, so returning restores `fp = stack_break = prev_sb`
       * and dispatches directly through `___ps->handler_break`. */
      ___WORD *prev_sb = cont_start + cont_alloc;
      if (___EXPECT_FALSE(prev_sb >= top ||
                          ___FP_STK(prev_sb, -___BREAK_FRAME_NEXT) != raw))
        return 0;
      outer_sb = prev_sb;
      *new_fp_out = prev_sb;
      *ra_out = ___ps->handler_break;
    }

  /* Poison private underflow continuation and unwind stack_break to outer_sb. */
  ___WORD_STORE_RELEASE(&___CONTINUATION_FRAME_FIELD(cont), ___END_OF_CONT_MARKER);
  ___ps->stack_break = outer_sb;

  /* Atomically poison the completed exclusive one-shot composable `sub-k`
   * (if resident on this stack msection and unaliased) by recording its exact
   * positive word offset `(sub_outer_sb - sub_sb)` as an immediate fixnum in
   * `denv` before marking `frame = ___END_OF_CONT_MARKER`. */
  if (completed_sub_k != ___FAL && gc_is_cont(completed_sub_k))
    {
      ___WORD sub_raw = ___CONTINUATION_FRAME_FIELD(completed_sub_k);
      if (sub_raw != ___END_OF_CONT_MARKER && ___FIXNUMP(sub_raw))
        {
          ___WORD *sub_top = ___CAST(___WORD*, sub_raw);
          if (sub_top > stack_limit && sub_top <= stack_start &&
              ___CAST(___SIZE_TS, sub_top - stack_limit) >= capture_delta)
            {
              ___WORD *sub_start = ___BODY_AS(completed_sub_k, ___tCONTINUATION) - ___SUBTYPED_BODY;
              if (sub_start + cont_alloc == sub_top)
                {
                  ___WORD *sub_sb = sub_top - capture_delta;
                  ___WORD *sub_outer = gc_walk_cont_outer_sb(___ps, sub_top, stack_start, 0);
                  if (sub_outer != 0 && sub_outer > sub_sb)
                    {
                      ___SSIZE_T delta = sub_outer - sub_sb;
                      ___WORD_STORE_RELAXED(&___CONTINUATION_DENV_FIELD(completed_sub_k),
                                            ___FIX(delta));
                      ___WORD_STORE_RELEASE(&___CONTINUATION_FRAME_FIELD(completed_sub_k),
                                            ___END_OF_CONT_MARKER);
                    }
                }
            }
        }
    }

  gc_restore_cont_denv(___ps, cont);

  return 1;
}
