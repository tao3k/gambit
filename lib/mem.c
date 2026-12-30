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
  ___WORD *fp;
  ___WORD *outer_sb;
  ___WORD ra0;
  ___WORD ra1;
  ___SIZE_TS cont_alloc;
  ___SIZE_TS capture_delta;
  int steps;

#if ___GENERATIONAL_GC
  if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0))
    return 0;
#endif

  if (___EXPECT_FALSE(!___TESTTYPE(cont, ___tCONTINUATION)))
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
  if (___EXPECT_FALSE(___ps->stack_break != expected_sb))
    return 0;

  if (___EXPECT_FALSE(___FP_STK(expected_sb, -___BREAK_FRAME_NEXT) != raw))
    return 0;

  ra0 = ___FP_STK(top, -___FRAME_STACK_RA);
  if (___EXPECT_FALSE(ra0 == ___ps->handler_break || ___FIXNUMP(ra0)))
    return 0;

  fp = top;
  ra1 = ra0;
  outer_sb = 0;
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
          outer_sb = fp;
          break;
        }

      if (___EXPECT_FALSE(___FIXNUMP(ra2)))
        return 0;

      ra1 = ra2;
    }

  if (___EXPECT_FALSE(outer_sb == 0))
    return 0;

  /* Poison the consumed continuation before unwinding stack_break so a second
   * reclaim attempt fails closed even after subsequent stack-slot reuse. */
  ___WORD_STORE_RELEASE(&___CONTINUATION_FRAME_FIELD(cont), ___END_OF_CONT_MARKER);
  ___ps->stack_break = outer_sb;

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

  *ra_out = ra0;
  *new_fp_out = top;
  return 1;
}
