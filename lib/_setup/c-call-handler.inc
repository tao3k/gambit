/*---------------------------------------------------------------------------*/

/*
 * C to Scheme call handler.
 */


#ifndef ___USE_PROPER_TAIL_CALL_EXCLUSIVELY_TO_EXIT_HOST

#ifdef EMSCRIPTEN

/*
 * The trampoline function must not be inlined into the ___call
 * function when using emscripten because the fact that ___call uses
 * setjmp will slow down the indirect calls.
 */

__attribute__((noinline))

#endif

void ___trampoline
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  for (;;)
    {

#ifdef ___DEBUG_TRAMPOLINE

#define CALL_STEP_DEBUG \
do { \
  ___SCMOBJ ___pc = ___ps->pc; \
  ___SCMOBJ sym = ___subprocedure_parent_name (___pc); \
  printf ("___pc = "); \
  if (sym == ___FAL) { \
    printf ("???\n"); \
  } else { \
    ___SCMOBJ name = ___SYMKEY_NAME_FIELD(sym); \
    int i; \
    for (i=0; i<___INT(___STRINGLENGTH(name)); i++) \
      printf ("%c", ___ORD(___STRINGREF(name,___FIX(i)))); \
    printf ("\n"); \
  } \
  fflush (stdout); \
} while (0)

#else

#define CALL_STEP_DEBUG

#endif

#define CALL_STEP \
do { \
  CALL_STEP_DEBUG; \
  ___LABEL_HOST_GET(___ps->pc)(___HOST_PROC_PARAMS_PS); \
} while (0)

      /* unrolling twice seems to be optimal */
      CALL_STEP;
      CALL_STEP;
    }
}

#endif


___EXP_FUNC(___SCMOBJ,___call)
   ___P((___PSD
         ___WORD nargs,
         ___SCMOBJ proc,
         ___SCMOBJ stack_marker),
        (___PSV
         nargs,
         proc,
         stack_marker)
___PSDKR
___WORD nargs;
___SCMOBJ proc;
___SCMOBJ stack_marker;)
{
  ___PSGET
  ___SCMOBJ ___err;

  ___D_FP

  if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
    ___zero_gc_region_trap (___ps, ___ZERO_GC_VIOLATION_TRAP);
  if (___EXPECT_FALSE(___ps->zero_gc_region_depth_ > 0))
    {
      ___ps->zero_gc_violations_++;
      return ___FIX(___UNKNOWN_ERR);
    }

  /*
   * The C function which has called ___call() has put the arguments
   * of the Scheme procedure on the stack above ___fp as shown in the
   * 'on entry' picture below.  The free space under arg1 is for a
   * continuation frame that performs the return of control from
   * Scheme to C.  This frame is set up by ___call() before the
   * destination Scheme procedure is invoked.  The frame is accessed
   * by the return_to_c handler (in "_kernel.scm") which is invoked
   * when the called procedure returns.  The frame contains a heap
   * allocated 'stack marker', allocated by the caller, which
   * indicates the destination Scheme procedure and if it is still possible
   * to return to the caller (i.e. its activation frame is still on
   * the C stack).  The caller will store #f in the stack marker so
   * that any subsequent attempt to return to that invocation of the
   * caller will be detected and trigger an error.
   *
   *
   *            ON ENTRY:          JUST BEFORE JUMPING TO THE SCHEME PROCEDURE:
   *
   *              STACK                         STACK             HEAP
   *          |     ^      |                |     ^      |
   *          |     |      |                |     |      |
   *          |            |                |            |
   *          |            |                |            |
   *          |   arg N    |                |   arg N    |
   *          |    ...     |       ___fp -->|    ...     |
   *          |   arg 1    |                |   arg 1    |
   *          +------------+                +------------+
   *          |  RESERVED  |                |  RESERVED  |    stack marker
   *          | <PADDING>  |                | <PADDING>  |   +------------+
   *          | undefined  |                |     ---------->|    HEAD    |
   *          | undefined  |                | return adr |   | procedure  |
   *          +------------+                +------------+   +------------+
   * ___fp -->|  RESERVED  |                |  RESERVED  |
   *          |    ...     |                |    ...     |
   *          +------------+                +------------+
   *          |            |                |            |
   */

  ___LD_ARG_REGS /* declare and load GVM argument registers from ___ps */

  ___SET_FP(___PSFP)

  ___fp[-1] = ___PSR0;      /* create a frame with the same format as the */
  ___fp[-2] = stack_marker; /* one created for the return to C handler    */
                            /* in "_kernel.scm"                           */

  ___fp -= ___FRAME_SPACE(2) + nargs; /* move ___fp to point to last arg */

  ___POP_ARGS_IN_REGS(nargs) /* load arguments into appropriate registers */

  ___ST_ARG_REGS /* write back GVM argument registers to ___ps */

  ___PSR0 = ___GSTATE->handler_return_to_c;

  ___ps->fp = ___fp;
  ___ps->na = nargs;
  ___ps->pc = ___LABEL_ENTRY_GET(proc);
  ___PSSELF = proc;

#ifdef ___USE_PROPER_TAIL_CALL_EXCLUSIVELY_TO_EXIT_HOST

  ___BEGIN_TRY

  ___LABEL_HOST_GET(___ps->pc)(___HOST_PROC_PARAMS_PS);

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

  if (___err != ___FIX(___UNWIND_C_STACK) ||
      stack_marker != ___ps->fp[___FRAME_SPACE(2)-2]) /*need more unwinding?*/
    ___throw_error (___PSP ___err);

  ___ps->fp += ___FRAME_SPACE(2);
  ___PSR0 = ___ps->fp[-1];

  return ___FIX(___NO_ERR);
}


___EXP_FUNC(___SCMOBJ,___run)
   ___P((___PSD
         ___SCMOBJ thunk),
        (___PSV
         thunk)
___PSDKR
___SCMOBJ thunk;)
{
  ___PSGET
  ___SCMOBJ ___err;
  ___SCMOBJ marker;

  ___ps->r[0] = ___GSTATE->handler_break;

  ___BEGIN_TRY

  if ((___err = ___make_sfun_stack_marker (___ps, &marker, thunk))
      == ___FIX(___NO_ERR))
    {
#ifndef ___SINGLE_THREADED_VMS
      ___SCMOBJ prev_marker = ___ps->os_thread.data_scmobj;
      ___ps->os_thread.data_scmobj = marker;
#endif
      ___err = ___call (___PSP 0, ___VECTORELEM(marker, 0), marker);
#ifndef ___SINGLE_THREADED_VMS
      ___ps->os_thread.data_scmobj = prev_marker;
#endif
      ___kill_sfun_stack_marker (marker);
    }

  ___END_TRY

  return ___err;
}


#ifdef ___USE_UNWIND_C_STACK_TO_TRAMPOLINE


___EXP_FUNC(void ___HOST_ABI,___unwind_c_stack_to_trampoline)
   ___P((___HOST_PROC_PARAMS_ANSI),
        (___HOST_PROC_PARAMS_ID)
___HOST_PROC_PARAMS_KR)
{
  ___HOST_PROC_PARAMS_CB

  ___THROW (___FIX(___UNWIND_C_STACK_TO_TRAMPOLINE));
}


#endif


