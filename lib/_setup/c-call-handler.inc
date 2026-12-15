/*---------------------------------------------------------------------------*/

/*
 * Initialization of symbol and keyword tables, and global variables.
 */

___HIDDEN void init_symkey_glo1
   ___P((___mod_or_lnk mol),
        (mol)
___mod_or_lnk mol;)
{
  if (mol->module.kind == ___LINKFILE_KIND)
    {
      ___linkinfo *p1 = mol->linkfile.linkertbl;
      ___FAKEWORD *p2 = mol->linkfile.sym_list;

      while (p1->mol != 0)
        {
          init_symkey_glo1 (p1->mol);
          p1++;
        }

      while (p2 != 0)
        {
          ___SCMOBJ *sym_ptr;
          ___glo_struct *glo;

          sym_ptr = ___CAST(___SCMOBJ*,p2);

          p2 = ___CAST(___FAKEWORD*,sym_ptr[0]);
          glo = ___CAST(___glo_struct*,sym_ptr[___SUBTYPED_BODY+___SYMBOL_GLOBAL]);

          sym_ptr[___SUBTYPED_BODY+___SYMKEY_HASH] = glo->prm; /* move symbol's hash value */
        }
    }
}


___HIDDEN ___SCMOBJ init_symkey_glo2
   ___P((___mod_or_lnk mol),
        (mol)
___mod_or_lnk mol;)
{
  if (mol->module.kind == ___LINKFILE_KIND)
    {
      ___linkinfo *p1 = mol->linkfile.linkertbl;
      ___FAKEWORD *p2 = mol->linkfile.sym_list;
      ___FAKEWORD *p3 = mol->linkfile.key_list;

      while (p1->mol != 0)
        {
          ___SCMOBJ err=init_symkey_glo2(p1->mol);
          if (err!=___FIX(___NO_ERR)) return err;
          p1++;
        }

      while (p2 != 0)
        {
          ___SCMOBJ sym;
          ___SCMOBJ str;
          ___SCMOBJ *sym_ptr;
          ___glo_struct *glo;

          sym_ptr = ___CAST(___SCMOBJ*,p2);

          p2 = ___CAST(___FAKEWORD*,sym_ptr[0]);
          str = align_subtyped (___CAST(___SCMOBJ*,sym_ptr[___SUBTYPED_BODY+___SYMKEY_NAME]));
          glo = ___CAST(___glo_struct*,sym_ptr[___SUBTYPED_BODY+___SYMBOL_GLOBAL]);

          {
            ___SCMOBJ err=___glo_list_add(glo);
            if (err!=___FIX(___NO_ERR)) return err;
          }

          sym_ptr[0] = ___MAKE_HD((___SYMBOL_SIZE<<___LWS),___sSYMBOL,___PERM);

          sym = align_subtyped (sym_ptr);

          ___SYMKEY_NAME_FIELD(sym) = str;
          ___SYMBOL_GLOBAL_FIELD(sym) = ___CAST(___SCMOBJ,glo);

          ___intern_symkey (sym);
        }

      while (p3 != 0)
        {
          ___SCMOBJ key, str;
          ___SCMOBJ *key_ptr;

          key_ptr = ___CAST(___SCMOBJ*,p3);

          p3 = ___CAST(___FAKEWORD*,key_ptr[0]);
          str = align_subtyped (___CAST(___SCMOBJ*,key_ptr[___SUBTYPED_BODY+___SYMKEY_NAME]));

          key_ptr[0] = ___MAKE_HD((___KEYWORD_SIZE<<___LWS),___sKEYWORD,___PERM);

          key = align_subtyped (key_ptr);

          ___SYMKEY_NAME_FIELD(key) = str;
          ___SYMKEY_HASH_FIELD(key) = ___hash_scheme_string (str);

          ___intern_symkey (key);
        }
    }
  return ___FIX(___NO_ERR);
}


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
  ___SCMOBJ ___pc = ___ps->context->pc; \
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
  ___CALL_LABEL_HOST(___ps->context->pc,___ps); \
} while (0)

      CALL_STEP;
      CALL_STEP;
      CALL_STEP;
      CALL_STEP;
      CALL_STEP;
      CALL_STEP;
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
  if (!___lifecycle_enter(___ps)) return ___FIX(___UNKNOWN_ERR);

  ___D_FP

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

  ___ps->context->fp = ___fp;
  ___ps->na = nargs;
  ___ps->context->pc = ___LABEL_ENTRY_GET(proc);
  ___PSSELF = proc;

#ifdef ___USE_PROPER_TAIL_CALL_EXCLUSIVELY_TO_EXIT_HOST

  ___BEGIN_TRY

  ___CALL_LABEL_HOST(___ps->context->pc,___ps);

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
      stack_marker != ___ps->context->fp[___FRAME_SPACE(2)-2]) /*need more unwinding?*/
    { ___lifecycle_leave(___ps); ___throw_error (___PSP ___err); }

  ___ps->context->fp += ___FRAME_SPACE(2);
  ___PSR0 = ___ps->context->fp[-1];

  ___lifecycle_leave(___ps);
  return ___FIX(___NO_ERR);
}


#ifndef ___SINGLE_THREADED_VMS
static void release_startup_activation_root(___processor_state ps, void *root)
{
  ___virtual_machine_state vm=___VMSTATE_FROM_PSTATE(ps);
  ___vm_lifecycle *r=vm->lifecycle;
  ___resize_slot *slot=&r->slots[___PROCESSOR_ID(ps,vm)];
  ___MUTEX_LOCK(r->gate);
  slot->root=0; slot->cell=0;
  ___MUTEX_UNLOCK(r->gate);
  ___return_rc_root(root); ___release_rc(root);
}

static ___SCMOBJ run_startup_root(___processor_state ___ps, void *root,
                                 const ___SCMOBJ *cell)
{
  ___SCMOBJ ___err, temporary;
  ___virtual_machine_state vm=___VMSTATE_FROM_PSTATE(___ps);
  ___vm_lifecycle *life=vm->lifecycle;
  int id=___PROCESSOR_ID(___ps,vm);
  ___resize_launch *launch=&life->launches[id];
  volatile ___SCMOBJ marker=___FAL;
  void *volatile owner=root;
  ___ps->context->r[0]=___GSTATE->handler_break;
  ___BEGIN_TRY
  ___err=___make_sfun_stack_marker_root(___ps,&temporary,cell);
  if (___err==___FIX(___NO_ERR))
    {
      marker=temporary;
      /* The record was created for this exact rooted startup. Public SFUN
       * and ___run entries never acquire this terminal capability. */
      ___activation_record *activation=life->activations[id];
      activation->startup_generation=launch->generation;
      activation->kind=___ACTIVATION_STARTUP;
      release_startup_activation_root(___ps,owner); owner=0;
      ___err=___call(___PSP 0,___VECTORELEM(marker,0),marker);
    }
  ___END_TRY
  ___MUTEX_LOCK(life->gate);
  launch->startup_phase=___STARTUP_RETURNED;
  ___MUTEX_UNLOCK(life->gate);
  if (marker!=___FAL) ___kill_sfun_stack_marker(marker);
  if (owner!=0) release_startup_activation_root(___ps,owner);
  return ___err;
}
#endif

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
  volatile ___SCMOBJ marker=___FAL;
  ___SCMOBJ temporary;
  if (!___lifecycle_enter(___ps)) return ___FIX(___UNKNOWN_ERR);

  ___ps->context->r[0] = ___GSTATE->handler_break;

  ___BEGIN_TRY

  if ((___err = ___make_sfun_stack_marker (___ps, &temporary, thunk))
      == ___FIX(___NO_ERR))
    {
      marker=temporary;
      ___err = ___call (___PSP 0, ___VECTORELEM(marker, 0), marker);
    }

  ___END_TRY

  if (marker!=___FAL) ___kill_sfun_stack_marker(marker);

  ___lifecycle_leave(___ps);
  return ___err;
}


#ifdef ___USE_UNWIND_C_STACK_TO_TRAMPOLINE


___EXP_FUNC(void,___unwind_c_stack_to_trampoline)
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET

  ___THROW (___FIX(___UNWIND_C_STACK_TO_TRAMPOLINE));
}


#endif


#ifdef ___SUPPORT_LOWLEVEL_EXEC


___EXP_FUNC(void,___lowlevel_exec)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  {

#ifdef __GNUC__

  /* Bridge scratch is not another root bank. No safepoint occurs between
   * these assembly loads/stores and the context remains the sole root owner. */
  ___lowlevel_processor_state_struct *bridge =
    &((___aligned_processor_state_struct *)
       ((char *)___ps - offsetof(___aligned_processor_state_struct, pstate)))
       ->aligned_llpstate.llpstate;
  bridge->entry_pc = ___ps->context->pc;

#define BRIDGE_OFFSET(member) \
  ((ptrdiff_t)offsetof(___aligned_processor_state_struct, aligned_llpstate.llpstate.member) - \
   (ptrdiff_t)offsetof(___aligned_processor_state_struct, pstate))
#define LAYOUT_INPUTS \
  [ps_context] "i" (offsetof(___processor_state_struct, context)), \
  [ps_entry_pc] "i" (BRIDGE_OFFSET(entry_pc)), \
  [ps_saved_r1] "i" (BRIDGE_OFFSET(saved_r1)), \
  [ps_return_sp] "i" (BRIDGE_OFFSET(return_sp)), \
  [ps_return_handler] "i" (BRIDGE_OFFSET(return_handler)), \
  [cx_fp] "i" (offsetof(___execution_context, fp)), \
  [cx_hp] "i" (offsetof(___execution_context, hp)), \
  [cx_pc] "i" (offsetof(___execution_context, pc)), \
  [cx_r0] "i" (offsetof(___execution_context, r[0])), \
  [cx_r1] "i" (offsetof(___execution_context, r[1])), \
  [cx_r2] "i" (offsetof(___execution_context, r[2])), \
  [cx_r3] "i" (offsetof(___execution_context, r[3])), \
  [cx_r4] "i" (offsetof(___execution_context, r[4]))
#define PS_CONTEXT PS_MEMBER("ps_context")
#define PS_ENTRY_PC PS_MEMBER("ps_entry_pc")
#define PS_SAVED_R1 PS_MEMBER("ps_saved_r1")
#define PS_RETURN_SP PS_MEMBER("ps_return_sp")
#define PS_RETURN_HANDLER PS_MEMBER("ps_return_handler")

#define PS_FP   CX_FIELD("cx_fp")
#define PS_HP   CX_FIELD("cx_hp")
#define PS_R(n) CX_FIELD("cx_r" n)
#define PS_PC   CX_FIELD("cx_pc")

#if ___tSUBTYPED == 1
#define CONTROL_POINT_TAG "1"
#else
#define CONTROL_POINT_TAG "2"
#endif

#ifdef ___CPU_x86

#ifdef ___CPU_x86_32

#define reg_R0 "edi"
#define reg_R1 "eax"
#define reg_R2 "ebx"
#define reg_R3 "edx"
#define reg_R4 "esi"
#define reg_PS "ecx"
#define reg_FP "esp"
#define reg_HP "ebp"
#define reg_TMP reg_R1
#define reg_SP "esp"
#define PS_MEMBER(member) "%c[" member "](%%" reg_PS ")"
#define CX_FIELD(member) "%c[" member "](%%" reg_TMP ")"

  /*
    GVM       ___________________C_ABI___________________
    r1   eax      return value
    r2   ebx  CS
    ps   ecx
    r3   edx
    sp   esp  CS  stack pointer
    hp   ebp  CS  optionally used as frame pointer
    r4   esi  CS
    r0   edi  CS
  */

#endif

#ifdef ___CPU_x86_64

#define reg_R0 "rdi"
#define reg_R1 "rax"
#define reg_R2 "rbx"
#define reg_R3 "rdx"
#define reg_R4 "rsi"
#define reg_PS "rcx"
#define reg_FP "rsp"
#define reg_HP "rbp"
#define reg_TMP reg_R1
#define reg_SP "rsp"
#define PS_MEMBER(member) "%c[" member "](%%" reg_PS ")"
#define CX_FIELD(member) "%c[" member "](%%" reg_TMP ")"

  /*
    GVM       ___________________C_ABI___________________
    r1   rax      return value 1
    r2   rbx  CS
    ps   rcx      argument 4 to functions
    r3   rdx      argument 3 to functions; return value 2
    sp   rsp  CS  stack pointer
    hp   rbp  CS  optionally used as frame pointer
    r4   rsi      argument 2 to functions
    r0   rdi      argument 1 to functions
         r8       argument 5 to functions
         r9       argument 6 to functions
         r10      static chain pointer of function
         r11      temporary register
         r12  CS
         r13  CS
         r14  CS
         r15  CS  optionally used as GOT base pointer
  */

#endif

  __asm__ __volatile__ (

    "mov  %0, %%" reg_PS "\n\t"

#ifdef ___CPU_x86_64

    /* account for red zone */

    // "add  $-128, %%" reg_SP "\n\t"

#endif

    /* save callee-save registers */

    // "push %%" reg_R0 "\n\t"
    // "push %%" reg_R1 "\n\t"
    // "push %%" reg_R2 "\n\t"
    // "push %%" reg_R3 "\n\t"
    // "push %%" reg_R4 "\n\t"
    // "push %%" reg_HP "\n\t"
    /* "push %%" reg_PS "\n\t" */
    /* "push %%" reg_FP "\n\t" */

    /* setup handler for returning from lowlevel code */

#ifdef ___CPU_x86_32
    "mov  $return_from_lowlevel, %%" reg_TMP "\n\t"
#endif
#ifdef ___CPU_x86_64
    "lea  return_from_lowlevel(%%rip), %%" reg_TMP "\n\t"
#endif
    "mov  %%" reg_TMP ", " PS_RETURN_HANDLER "\n\t"
    "mov  %%" reg_SP ", " PS_RETURN_SP "\n\t"

    "mov  " PS_CONTEXT ", %%" reg_TMP "\n\t"

    /* setup frame pointer and heap pointer registers */

    "mov  " PS_FP ", %%" reg_FP "\n\t"
    "mov  " PS_HP ", %%" reg_HP "\n\t"

    /* setup self register */

    "mov  " PS_R("4") ", %%" reg_R4 "\n\t"

    "mov  " PS_ENTRY_PC ", %%" reg_TMP "\n\t"
#ifdef ___CPU_x86_32
    "cmpl $0x100000,-" CONTROL_POINT_TAG "-2*4(%%" reg_TMP ")\n\t"
    "jl   setup_other_registers\n\t"
    "add  $5, %%" reg_R4 "\n\t"
    "push %%" reg_R4 "\n\t"
    "add  $-5, %%" reg_R4 "\n\t"
#endif
#ifdef ___CPU_x86_64
    "cmpl $0x100000,-" CONTROL_POINT_TAG "-2*8(%%" reg_TMP ")\n\t"
    "jl   setup_other_registers\n\t"
    "add  $3, %%" reg_R4 "\n\t"
    "push %%" reg_R4 "\n\t"
    "add  $-3, %%" reg_R4 "\n\t"
#endif

    "\n"
    "setup_other_registers:\n\t"
    "mov  " PS_CONTEXT ", %%" reg_TMP "\n\t"

    /* setup lowlevel registers from ___ps->context->r[...] */

    "mov  " PS_R("0") ", %%" reg_R0 "\n\t"
    "mov  " PS_R("2") ", %%" reg_R2 "\n\t"
    "mov  " PS_R("3") ", %%" reg_R3 "\n\t"
    "mov  " PS_R("1") ", %%" reg_R1 "\n\t"

    /*
     * set flags according to ___ps->na and jump to lowlevel code at
     * ___ps->context->pc
     */

    "jmp  *" PS_ENTRY_PC "\n\t"

    // "cmpl $0, " PS_NA "\n\t"
    // "je   nargs_0\n\t"
    // "cmpl $1, " PS_NA "\n\t"
    // "je   nargs_1\n\t"
    // "cmpl $2, " PS_NA "\n\t"
    // "je   nargs_2\n\t"
    // "cmpl $3, " PS_NA "\n\t"
    // "je   nargs_3\n\t"
    // "cmpl $4, " PS_NA "\n\t"
    // "je   nargs_4\n\t"

    // "\n"
    // "nargs_in_ps_na:\n\t"
    // /* set flags so these jumps succeed: jae jne jle jno jp  ja  jl  js */
    // "cmp  $0, %%cl\n\t"
    // "jmp  *" PS_PC "\n\t"

    // "\n"
    // "nargs_0:\n\t"
    // /* set flags so these jumps succeed: jb  jne jle jno jp  jbe jl  js */
    // "cmp  $-3, %%cl\n\t"
    // "jmp  *" PS_PC "\n\t"

    // "\n"
    // "nargs_1:\n\t"
    // /* set flags so these jumps succeed: jae je  jle jno jp  jbe jge jns */
    // "cmp  %%cl, %%cl\n\t"
    // "jmp  *" PS_PC "\n\t"

    // "\n"
    // "nargs_2:\n\t"
    // /* set flags so these jumps succeed: jae jne jg  jno jp  ja  jge jns */
    // "cmp  $-123, %%cl\n\t"
    // "jmp  *" PS_PC "\n\t"

    // "\n"
    // "nargs_3:\n\t"
    // /* set flags so these jumps succeed: jae jne jle jo  jp  ja  jl  jns */
    // "cmp  $10, %%cl\n\t"
    // "jmp  *" PS_PC "\n\t"

    // "\n"
    // "nargs_4:\n\t"
    // /* set flags so these jumps succeed: jae jne jle jno jnp ja  jl  js */
    // "cmp  $2, %%cl\n\t"
    // "jmp  *" PS_PC "\n\t"

    "\n"
    "return_from_lowlevel:"
    "\n\t"

    /* recover ___ps->na from flags */

    // "jae  nargs_not_0\n\t"
    // "movl $0, " PS_NA "\n\t"
    // "jmp  nargs_done\n"
    // "nargs_not_0:\n\t"

    // "jne  nargs_not_0_or_1\n\t"
    // "movl $1, " PS_NA "\n\t"
    // "jmp  nargs_done\n"
    // "nargs_not_0_or_1:\n\t"

    // "jle  nargs_not_0_or_1_or_2\n\t"
    // "movl $2, " PS_NA "\n\t"
    // "jmp  nargs_done\n"
    // "nargs_not_0_or_1_or_2:\n\t"

    // "jno  nargs_not_0_or_1_or_2_or_3\n\t"
    // "movl $3, " PS_NA "\n\t"
    // "jmp  nargs_done\n"
    // "nargs_not_0_or_1_or_2_or_3:\n\t"

    // "jp   nargs_done\n\t"
    // "movl $4, " PS_NA "\n\t"

    // "\n"
    // "nargs_done:\n\t"

    /* save lowlevel registers to ___ps->context->r[...] */

    "mov  %%" reg_R1 ", " PS_SAVED_R1 "\n\t"
    "mov  " PS_CONTEXT ", %%" reg_TMP "\n\t"
    "mov  %%" reg_R0 ", " PS_R("0") "\n\t"
    "mov  %%" reg_R2 ", " PS_R("2") "\n\t"
    "mov  %%" reg_R3 ", " PS_R("3") "\n\t"
    "mov  " PS_SAVED_R1 ", %%" reg_R0 "\n\t"
    "mov  %%" reg_R0 ", " PS_R("1") "\n\t"

    /* recover the destination control point in ___ps->context->pc */

    "pop  %%" reg_TMP "\n\t"
    "add  $-3, %%" reg_TMP "\n\t"
    "mov  %%" reg_TMP ", " PS_ENTRY_PC "\n\t"

#ifdef ___CPU_x86_32
    "cmpl $0x100000,-" CONTROL_POINT_TAG "-2*4(%%" reg_TMP ")\n\t"
    "jl   store_self_register\n\t"
    "pop  %%" reg_R4 "\n\t"
    "add  $-3, %%" reg_R4 "\n\t"
#endif
#ifdef ___CPU_x86_64
    "cmpl $0x100000,-" CONTROL_POINT_TAG "-2*8(%%" reg_TMP ")\n\t"
    "jl   store_self_register\n\t"
    "pop  %%" reg_R4 "\n\t"
    "add  $-6, %%" reg_R4 "\n\t"
#endif

    "\n"
    "store_self_register:\n\t"
    "mov  " PS_CONTEXT ", %%" reg_TMP "\n\t"
    "mov  %%" reg_R4 ", " PS_R("4") "\n\t"
    "mov  " PS_ENTRY_PC ", %%" reg_R0 "\n\t"
    "mov  %%" reg_R0 ", " PS_PC "\n\t"

    /* save frame pointer and heap pointer registers */

    "mov  %%" reg_FP ", " PS_FP "\n\t"
    "mov  %%" reg_HP ", " PS_HP "\n\t"

    /* restore callee-save registers */

    "mov  " PS_RETURN_SP ", %%" reg_SP "\n\t"
    /* "pop  %%" reg_FP "\n\t" */
    /* "pop  %%" reg_PS "\n\t" */
    // "pop  %%" reg_HP "\n\t"
    // "pop  %%" reg_R4 "\n\t"
    // "pop  %%" reg_R3 "\n\t"
    // "pop  %%" reg_R2 "\n\t"
    // "pop  %%" reg_R1 "\n\t"
    // "pop  %%" reg_R0 "\n\t"

#ifdef ___CPU_x86_64

    /* account for red zone */

    // "add  $128, %%" reg_SP "\n\t"

#endif

    : /* no outputs */
    : /* inputs */
      "m" (___ps),
      LAYOUT_INPUTS
    : /* clobbers */
      "memory",
      "%" reg_PS,
      "%" reg_TMP,
      "%" reg_R0,
      "%" reg_R1,
      "%" reg_R2,
      "%" reg_R3,
      "%" reg_R4,
      "%" reg_HP
  );

#endif

#ifdef ___CPU_arm

#define reg_R0 "r0"
#define reg_R1 "r1"
#define reg_R2 "r2"
#define reg_R3 "r3"
#define reg_R4 "r4"
#define reg_PS "r5"
#define reg_FP "sp"
#define reg_HP "r6"
#define reg_TMP "r7"
#define reg_SP "sp"
#define reg_LR "lr"
#define PS_MEMBER(member) "[" reg_PS ",#" PS_OFFSET "+%c[" member "]]"
#define CX_FIELD(member) "[" reg_TMP ",#%c[" member "]]"
#define PS_OFFSET "4"

  /*
    GVM       ___________________C_ABI___________________
    r0   r0       parameter 1 and return value
    r1   r1       parameter 2
    r2   r2       parameter 3
    r3   r3       parameter 4
    r4   r4  CS
    ps   r5  CS
    hp   r6  CS
         r7  CS
         r8  CS
         r9  CS
         r10 CS
         r11 CS  frame pointer
         r12     intra-procedure-call scratch register
    sp   r13 CS  stack pointer (sp)
         r14 CS  link register (lr)
         r15 CS  program counter (pc)
  */

  __asm__ __volatile__ (

    "mov  " reg_PS ", %0\n\t"
    "sub  " reg_PS ", #" PS_OFFSET "\n\t"

    /* setup handler for returning from lowlevel code */

    "adr  " reg_TMP ", return_from_lowlevel\n\t"
    "str  " reg_TMP ", " PS_RETURN_HANDLER "\n\t"
    "str  " reg_SP ", " PS_RETURN_SP "\n\t"

    "ldr  " reg_TMP ", " PS_CONTEXT "\n\t"

    /* setup frame pointer and heap pointer registers */

    "ldr  " reg_FP ", " PS_FP "\n\t"
    "ldr  " reg_HP ", " PS_HP "\n\t"

    /* setup self register */

    "ldr  " reg_R4 ", " PS_R("4") "\n\t"

    "\n"
    "setup_other_registers:\n\t"

    /* setup lowlevel registers from ___ps->context->r[...] */

    "ldr  " reg_R0 ", " PS_R("0") "\n\t"
    "ldr  " reg_R1 ", " PS_R("1") "\n\t"
    "ldr  " reg_R2 ", " PS_R("2") "\n\t"
    "ldr  " reg_R3 ", " PS_R("3") "\n\t"

    /*
     * set flags according to ___ps->na and jump to lowlevel code at
     * ___ps->context->pc
     */

    "ldr  pc, " PS_PC "\n\t"

    "\n"
    "return_from_lowlevel:"
    "\n\t"

    "ldr  " reg_TMP ", " PS_CONTEXT "\n\t"

    /* save lowlevel registers to ___ps->context->r[...] */

    "str  " reg_R0 ", " PS_R("0") "\n\t"
    "str  " reg_R1 ", " PS_R("1") "\n\t"
    "str  " reg_R2 ", " PS_R("2") "\n\t"
    "str  " reg_R3 ", " PS_R("3") "\n\t"

    /* recover the destination control point in ___ps->context->pc */

    "sub  " reg_LR ", #4\n\t"
    "str  " reg_LR ", " PS_PC "\n\t"

    "ldr  " reg_TMP ", [" reg_LR ", #-" CONTROL_POINT_TAG "-2*4]\n\t"
    "cmp  " reg_TMP ", #0x100000\n\t"
    "blt  store_self_register\n\t"
    "sub  " reg_R4 ", #(4-" CONTROL_POINT_TAG ")\n\t"

    "\n"
    "store_self_register:\n\t"
    "ldr  " reg_TMP ", " PS_CONTEXT "\n\t"
    "str  " reg_R4 ", " PS_R("4") "\n\t"

    /* save frame pointer and heap pointer registers */

    "str  " reg_FP ", " PS_FP "\n\t"
    "str  " reg_HP ", " PS_HP "\n\t"

    /* restore callee-save registers */

    "ldr  " reg_SP ", " PS_RETURN_SP "\n\t"

    : /* no outputs */
    : /* inputs */
      "r" (___ps),
      LAYOUT_INPUTS
    : /* clobbers */
      "memory",
      reg_PS,
      reg_TMP,
      reg_R0,
      reg_R1,
      reg_R2,
      reg_R3,
      reg_R4,
      reg_HP,
      reg_LR
  );

#endif

#ifdef ___CPU_riscv

#define reg_R0 "s2"
#define reg_R1 "s3"
#define reg_R2 "s4"
#define reg_R3 "s5"
#define reg_R4 "s6"
#define reg_PS "s10"
#define reg_FP "sp"
#define reg_HP "s11"
#define reg_TMP0 "s7"
#define reg_TMP1 "s8"
#define reg_SP "sp"
#define reg_RA "ra" /* XXX */

/* XXX */
#if __riscv_xlen == 64
#define PS_OFFSET "8"
#define PS_MEMBER(member) PS_OFFSET "+%c[" member "](" reg_PS ")"
#define CX_FIELD(member) "%c[" member "](" reg_TMP0 ")"
#else
#define PS_OFFSET "4"
#define PS_MEMBER(member) PS_OFFSET "+%c[" member "](" reg_PS ")"
#define CX_FIELD(member) "%c[" member "](" reg_TMP0 ")"
#endif

  /*
     TODO
  */

  __asm__ __volatile__ (

    "mv " reg_PS ", %0\n\t"
    "addi " reg_PS ", " reg_PS ", -" PS_OFFSET "\n\t"

    /* setup handler for returning from lowlevel code */

    "la " reg_TMP0 ", return_from_lowlevel\n\t" // XXX
#if __riscv_xlen == 64
    "sd " reg_TMP0 ", " PS_RETURN_HANDLER "\n\t"
    "sd " reg_SP ", " PS_RETURN_SP "\n\t"
#else
    "sw " reg_TMP0 ", " PS_RETURN_HANDLER "\n\t"
    "sw " reg_SP ", " PS_RETURN_SP "\n\t"
#endif

#if __riscv_xlen == 64
    "ld " reg_TMP0 ", " PS_CONTEXT "\n\t"
#else
    "lw " reg_TMP0 ", " PS_CONTEXT "\n\t"
#endif

    /* setup frame pointer and heap pointer registers */

#if __riscv_xlen == 64
    "ld " reg_FP ", " PS_FP "\n\t"
    "ld " reg_HP ", " PS_HP "\n\t"
#else
    "lw " reg_FP ", " PS_FP "\n\t"
    "lw " reg_HP ", " PS_HP "\n\t"
#endif

    /* setup self register */

#if __riscv_xlen == 64
    "ld " reg_R4 ", " PS_R("4") "\n\t"
#else
    "lw " reg_R4 ", " PS_R("4") "\n\t"
#endif

    "\n"
    "setup_other_registers:\n\t"

    /* setup lowlevel registers from ___ps->context->r[...] */

#if __riscv_xlen == 64
    "ld " reg_R0 ", " PS_R("0") "\n\t"
    "ld " reg_R1 ", " PS_R("1") "\n\t"
    "ld " reg_R2 ", " PS_R("2") "\n\t"
    "ld " reg_R3 ", " PS_R("3") "\n\t"
#else
    "lw " reg_R0 ", " PS_R("0") "\n\t"
    "lw " reg_R1 ", " PS_R("1") "\n\t"
    "lw " reg_R2 ", " PS_R("2") "\n\t"
    "lw " reg_R3 ", " PS_R("3") "\n\t"
#endif

    /*
     * set flags according to ___ps->na and jump to lowlevel code at
     * ___ps->context->pc
     */

#if __riscv_xlen == 64
    "ld " reg_TMP0 ", " PS_PC "\n\t"
#else
    "lw " reg_TMP0 ", " PS_PC "\n\t"
#endif
    "jr " reg_TMP0 "\n\t"

    "\n"
    "return_from_lowlevel:"
    "\n\t"

#if __riscv_xlen == 64
    "ld " reg_TMP0 ", " PS_CONTEXT "\n\t"
#else
    "lw " reg_TMP0 ", " PS_CONTEXT "\n\t"
#endif

    /* save lowlevel registers to ___ps->context->r[...] */

#if __riscv_xlen == 64
    "sd " reg_R0 ", " PS_R("0") "\n\t"
    "sd " reg_R1 ", " PS_R("1") "\n\t"
    "sd " reg_R2 ", " PS_R("2") "\n\t"
    "sd " reg_R3 ", " PS_R("3") "\n\t"
#else
    "sw " reg_R0 ", " PS_R("0") "\n\t"
    "sw " reg_R1 ", " PS_R("1") "\n\t"
    "sw " reg_R2 ", " PS_R("2") "\n\t"
    "sw " reg_R3 ", " PS_R("3") "\n\t"
#endif

    /* recover the destination control point in ___ps->context->pc */

    "addi " reg_RA ", " reg_RA ", -" PS_OFFSET "+" CONTROL_POINT_TAG "\n\t" /* XXX */
#if __riscv_xlen == 64
    "sd " reg_RA ", " PS_PC "\n\t"
#else
    "sw " reg_RA ", " PS_PC "\n\t"
#endif

    /* XXX */
#if __riscv_xlen == 64
    "ld " reg_TMP0 ", -" CONTROL_POINT_TAG "-(2*8)(" reg_RA ")\n\t"
#else
    "lw " reg_TMP0 ", -" CONTROL_POINT_TAG "-(2*4)(" reg_RA ")\n\t"
#endif
    "li " reg_TMP1 ", 0x100000\n\t"
    "blt " reg_TMP0 ", " reg_TMP1 ", store_self_register\n\t"
    "addi " reg_R4 ", " reg_R4 ", -" PS_OFFSET "+" CONTROL_POINT_TAG "\n\t" /* XXX */

    "\n"
    "store_self_register:\n\t"
#if __riscv_xlen == 64
    "ld " reg_TMP0 ", " PS_CONTEXT "\n\t"
#else
    "lw " reg_TMP0 ", " PS_CONTEXT "\n\t"
#endif

#if __riscv_xlen == 64
    "sd " reg_R4 ", " PS_R("4") "\n\t"
#else
    "sw " reg_R4 ", " PS_R("4") "\n\t"
#endif

    /* save frame pointer and heap pointer registers */

#if __riscv_xlen == 64
    "sd " reg_FP ", " PS_FP "\n\t"
    "sd " reg_HP ", " PS_HP "\n\t"
#else
    "sw " reg_FP ", " PS_FP "\n\t"
    "sw " reg_HP ", " PS_HP "\n\t"
#endif

    /* restore callee-save registers */

#if __riscv_xlen == 64
    "ld " reg_SP ", " PS_RETURN_SP "\n\t"
#else
    "lw " reg_SP ", " PS_RETURN_SP "\n\t"
#endif

    : /* no outputs */
    : /* inputs */
      "r" (___ps),
      LAYOUT_INPUTS
    : /* clobbers */
      "memory",
      reg_PS,
      reg_TMP0,
      reg_TMP1,
      reg_R0,
      reg_R1,
      reg_R2,
      reg_R3,
      reg_R4,
      reg_HP,
      reg_RA
  );

#endif

#endif

  }

  {
    ___WORD ___pc = ___ps->context->pc;
    ___EXIT_HOST();
  }
}


#endif


___SCMOBJ ___machine_code_block_fixup
   ___P((___processor_state ___ps,
         void *mcb,
         ___SCMOBJ fixup_locs,
         ___SCMOBJ fixup_objs),
        (___ps,
         mcb,
         fixup_locs,
         fixup_objs)
___processor_state ___ps;
void *mcb;
___SCMOBJ fixup_locs;
___SCMOBJ fixup_objs;)
{
#ifdef ___SUPPORT_LOWLEVEL_EXEC

  ___WORD code = ___CAST(___WORD,mcb);
  ___U8 *ptr = ___CAST(___U8*,___BODY_AS(fixup_locs,___tSUBTYPED));
  ___WORD pos = 0;
  ___U8 loc;
  ___WORD val = ___FAL;

  while ((loc = *ptr++) != 0)
    {
      if (loc < 2)
        pos += 127;
      else
        {
          ___WORD fixup_pos = pos + (loc>>1) - 1;
          ___WORD x;
          int op;
          ___WORD arg;

          switch (loc & 1)
            {
            case 0:
              x = *___CAST(___S32*,code+fixup_pos);
              break;

            case 1:
              x = *___CAST(___WORD*,code+fixup_pos);
              break;
            }

          op = x & 0xff;
          arg = x >> 8;

          switch (op & 0x0f)
            {
            case 0:
              val = arg;
              break;

            case 1:
              val = code + fixup_pos + arg;
              break;

            case 2:
              val = ___VECTORREF(fixup_objs, ___FIX(arg));
              break;

            case 3:
            case 4:
              /* An unbounded writable cell alias cannot carry a VM/source
               * lease or the primitive override selection. Reject this old
               * CPU fixup before executing any partially patched code. The
               * C backend uses the guarded value interfaces instead. */
              ___propagate_error(___PSP ___FIX(___UNIMPL_ERR));
              return ___FAL;

            case 5:
              switch (arg)
                {
                case 0:
                  val = ___CAST(___WORD, ___lowlevel_exec);
                  break;
                }
              break;
            }

          switch (loc & 1)
            {
            case 0:
              switch (op >> 4)
                {
                case 0:
                  *___CAST(___S32*,code+fixup_pos) = val;
                  pos = fixup_pos + sizeof(___S32);
                  break;

                case 1:
                  {
                    /* fixup movw/movt THUMB2 pair on ARM */

                    ___S16 *ptr = ___CAST(___S16*,code+fixup_pos-4);
                    ___S16 movw0 = ptr[0];
                    ___S16 movw1 = ptr[1];

                    /* generate the movw instruction */
                    ptr[0] = movw0
                             + ((val >> 12) & 0x000f)  /* bits 12 to 15 */
                             + ((val >> 1) & 0x0400);  /* bit 11 */
                    ptr[1] = movw1
                             + (val & 0x00ff)  /* bits 0 to 7 */
                             + ((val << 4) & 0x7000);  /* bits 8 to 10 */

                    /* generate the movt instruction */
                    val = val >> 16;
                    ptr[2] = movw0 + 0x0080
                             + ((val >> 12) & 0x000f)  /* bits 12 to 15 */
                             + ((val >> 1) & 0x0400);  /* bit 11 */
                    ptr[3] = movw1
                             + (val & 0x00ff)  /* bits 0 to 7 */
                             + ((val << 4) & 0x7000);  /* bits 8 to 10 */

                    pos = fixup_pos + sizeof(___S32);
                    break;
                  }

                case 2:
                  {
                    /* fixup lui/addi pair on 32-bit RISC-V */

                    ___S32 *ptr = ___CAST(___S32*,code+fixup_pos-4);
                    ___S32 opcode = ptr[0] & 0x7f; /* opcode for lui */
                    ___S32 rd = ptr[0] & 0xf80;

                    ptr[0] = opcode + rd + (val & 0xfffff000); /* lui */
                    ptr[1] = (opcode - 0x24) + rd + (rd << 8) + (val << 20); /* XXX addi */

                    pos = fixup_pos + sizeof(___S32);
                    break;
                  }
                }
              break;

            case 1:
              switch (op >> 4)
                {
                case 0:
                  *___CAST(___WORD*,code+fixup_pos) = val;
                  pos = fixup_pos + sizeof(___WORD);
                  break;

                case 2:
                  {
                    /* fixup jal/ld pair on 64-bit RISC-V */

                    ___S32 *ptr = ___CAST(___S32*,code+fixup_pos-8);

                    ptr[3] = ptr[1]; /* ld */
                    ptr[2] = val >> 32;
                    ptr[1] = val;

                    pos = fixup_pos + sizeof(___WORD);
                    break;
                  }
                }
              break;
            }
        }
    }

  return val;

#else

  return ___FAL;

#endif
}


/*
 * In the following functions, proc points to a label structure
 * (___label_struct) that was either created by the C backend or the
 * CPU backend.  If the host field of the label structure is equal to
 * ___lowlevel_exec then it was created by the CPU backend and the
 * word just before the host field is a pointer to the parent intro
 * structure.
 */

#define ___LOWLEVEL_LABEL(lbl) \
(___LABEL_HOST_GET(lbl) == ___lowlevel_exec)

#define ___LOWLEVEL_LABEL_PARENT_GET(lbl) *___SUBTYPED_TO(lbl,___LABEL_HOST-1)
#define ___LOWLEVEL_LABEL_NEXT_GET(lbl) *___SUBTYPED_TO(lbl,___LABEL_HOST-2)
#define ___LOWLEVEL_LABEL_NBLBLS_GET(lbl) *___SUBTYPED_TO(lbl,___LABEL_HOST-3)
#define ___LOWLEVEL_LABEL_INFO_GET(lbl) *___SUBTYPED_TO(lbl,___LABEL_HOST-4)
#define ___LOWLEVEL_LABEL_NAME_GET(lbl) *___SUBTYPED_TO(lbl,___LABEL_HOST-5)


___HIDDEN ___SCMOBJ ___subprocedure_parent_intro
   ___P((___SCMOBJ proc),
        (proc)
___SCMOBJ proc;)
{
  ___SCMOBJ probe = proc;

  do
    {
      probe -= ___LABEL_SIZE * ___WS;
    } while (!___TESTSUBTYPETAG(probe, ___sVECTOR));

  return probe;
}


___SCMOBJ ___make_subprocedure
   ___P((___SCMOBJ proc,
         ___SCMOBJ id),
        (proc,
         id)
___SCMOBJ proc;
___SCMOBJ id;)
{
#ifdef ___SUPPORT_LOWLEVEL_EXEC

  if (___LOWLEVEL_LABEL(proc))
    {
      ___SCMOBJ probe = ___LOWLEVEL_LABEL_PARENT_GET(proc);

      if (___FIXLT(id, ___FIX(0)) ||
          ___FIXGE(id, ___LOWLEVEL_LABEL_NBLBLS_GET(probe)))
        return ___FAL;

      while (___FIXGT(id, ___FIX(0)))
        {
          probe = ___LOWLEVEL_LABEL_NEXT_GET(probe);
          id = ___FIXSUB(id, ___FIX(1));
        }

      return probe;
    }

#endif

  {
    ___SCMOBJ intro = ___subprocedure_parent_intro (proc);

    if (___FIXLT(id, ___FIX(0)) ||
        ___FIXGE(id, ___FIX(___HD_FIELDS(___SUBTYPED_HEADER(intro)))))
      return ___FAL;

    return intro + (___INT(id)+1) * ___LABEL_SIZE * ___WS;
  }
}


___SCMOBJ ___subprocedure_id
   ___P((___SCMOBJ proc),
        (proc)
___SCMOBJ proc;)
{
#ifdef ___SUPPORT_LOWLEVEL_EXEC

  if (___LOWLEVEL_LABEL(proc))
    {
      ___SCMOBJ probe = ___LOWLEVEL_LABEL_PARENT_GET(proc);
      ___SCMOBJ id = ___FIX(0);

      while (!___EQP(proc, probe))
        {
          probe = ___LOWLEVEL_LABEL_NEXT_GET(probe);
          id = ___FIXADD(id, ___FIX(1));
        }

      return id;
    }

#endif

  return ___FIX((proc - ___subprocedure_parent_intro (proc)) / (___LABEL_SIZE * ___WS) - 1);
}


___SCMOBJ ___subprocedure_parent
   ___P((___SCMOBJ proc),
        (proc)
___SCMOBJ proc;)
{
  return ___make_subprocedure (proc, ___FIX(0));
}


___SCMOBJ ___subprocedure_parent_info
   ___P((___SCMOBJ proc),
        (proc)
___SCMOBJ proc;)
{
#ifdef ___SUPPORT_LOWLEVEL_EXEC

  if (___LOWLEVEL_LABEL(proc))
    return ___LOWLEVEL_LABEL_INFO_GET(___LOWLEVEL_LABEL_PARENT_GET(proc));

#endif

  return ___LABEL_INFO_GET(___subprocedure_parent_intro (proc));
}


___SCMOBJ ___subprocedure_parent_name
   ___P((___SCMOBJ proc),
        (proc)
___SCMOBJ proc;)
{
#ifdef ___SUPPORT_LOWLEVEL_EXEC

  if (___LOWLEVEL_LABEL(proc))
    return ___LOWLEVEL_LABEL_NAME_GET(___LOWLEVEL_LABEL_PARENT_GET(proc));

#endif

  return ___LABEL_NAME_GET(___subprocedure_parent_intro (proc));
}


___SCMOBJ ___subprocedure_nb_parameters
   ___P((___SCMOBJ proc),
        (proc)
___SCMOBJ proc;)
{
   return ___FIX(___PRD_NBPARMS(___SUBTYPED_HEADER(proc)));
}


___SCMOBJ ___subprocedure_nb_closed
   ___P((___SCMOBJ proc),
        (proc)
___SCMOBJ proc;)
{
  return ___FIX(___PRD_NBCLOSED(___SUBTYPED_HEADER(proc)));
}


#ifdef ___USE_print_source_location


void ___print_source_location
   ___P((___source_location *loc),
        (loc)
___source_location *loc;)
{
  ___printf ("%s:%d:", loc->file, loc->line);
}


#endif


#ifdef ___DEBUG_CTRL_FLOW_HISTORY


void ___print_ctrl_flow_history_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  int i;

  for (i=0; i<___CTRL_FLOW_HISTORY_LENGTH; i++)
    {
      ___source_location *loc =
        &___ps->ctrl_flow_history[(___ps->ctrl_flow_history_index+i) %
                                  ___CTRL_FLOW_HISTORY_LENGTH];
      if (loc->line > 0)
        {
          ___print_source_location (loc);
          ___printf ("\n");
        }
    }
}


void ___print_ctrl_flow_history_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int i;

  ___printf ("Most recent control-flow history:\n");

  for (i=0; i<___vms->processor_count; i++)
    {
      ___printf ("\nP%d:\n", i);
      ___print_ctrl_flow_history_pstate (___PSTATE_FROM_PROCESSOR_ID(i,___vms));
    }
}


void ___print_ctrl_flow_history ___PVOID
{
  ___print_ctrl_flow_history_vmstate (___VMSTATE);
}


void ___print_ctrl_flow_last_seen_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___source_location *loc =
    &___ps->ctrl_flow_history[(___ps->ctrl_flow_history_index+___CTRL_FLOW_HISTORY_LENGTH-1) %
                              ___CTRL_FLOW_HISTORY_LENGTH];

  if (loc->line > 0)
    ___print_source_location (loc);
  else
      ___printf ("unknown");

  ___printf ("\n");
}


void ___print_ctrl_flow_last_seen_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int i;

  ___printf ("Control-flow last seen:\n");

  for (i=0; i<___vms->processor_count; i++)
    {
      ___printf ("P%d: ", i);
      ___print_ctrl_flow_last_seen_pstate (___PSTATE_FROM_PROCESSOR_ID(i,___vms));
    }
}


void ___print_ctrl_flow_last_seen ___PVOID
{
  ___print_ctrl_flow_last_seen_vmstate (___VMSTATE);
}


#endif


#ifdef ___DEBUG_HOST_CHANGES

___EXP_FUNC(void,___register_host_entry)
   ___P((___PSD
         ___WORD start,
         char *module_name,
         char *file,
         int line),
        (___PSV
         start,
         module_name,
         file,
         line)
___PSDKR
___WORD start;
char *module_name;
char *file;
int line;)
{
  ___PSGET
  ___SCMOBJ sym;
  ___source_location loc;

  loc.file = file;
  loc.line = line;

  ___print_source_location (&loc);

  ___printf (" ");

  if ((sym = ___find_global_var_bound_to (___ps->context->pc)) != ___NUL ||
      (sym = ___find_global_var_bound_to (start)) != ___NUL)
    {
      ___SCMOBJ name = ___SYMKEY_NAME_FIELD(sym);
      int i;
      for (i=0; i<___INT(___STRINGLENGTH(name)); i++)
        ___printf ("%c", ___ORD(___STRINGREF(name,___FIX(i))));
    }
  else
    {
      ___printf ("|%s| host=0x%08x", module_name, start);
    }

  if (start == ___ps->context->pc)
    ___printf ("\n");
  else
    ___printf (" (subprocedure %d)\n",
               ___CAST(___label_struct*,___ps->context->pc) -
               ___CAST(___label_struct*,start));

}

#endif


