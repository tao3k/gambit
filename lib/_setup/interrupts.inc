/*---------------------------------------------------------------------------*/

/*
 * Interrupt handling.
 */


/*
 * '___raise_interrupt_pstate (___ps, code)' is called when an
 * interrupt has occured.  At some later point in time, the Gambit
 * kernel will cause the Scheme procedure ##interrupt-handler to be
 * called with a single integer argument indicating which interrupt
 * has been received.  Interrupt codes are defined in "gambit.h".
 * Currently, the following codes are defined:
 *
 *   ___INTR_SYNC_OP     a synchronous op. over all processors is requested
 *   ___INTR_TERMINATE   a termination of the process is requested
 *   ___INTR_HEARTBEAT   heartbeat time interval has elapsed
 *   ___INTR_USER        user has interrupted the program (e.g. ctrl-C)
 *   ___INTR_GC          a garbage collection has finished
 *   ___INTR_OTHER       some other interrupt is requested
 */

static void raise_interrupt_pstate_open
   ___P((___processor_state ___ps,
         int code),
        (___ps,
         code)
___processor_state ___ps;
int code;)
{
  /*
   * Note: ___raise_interrupt_pstate may be called before the
   * processor state is initialized.  As a consequence, the
   * interrupt(s) received before the initialization of the processor
   * state will be ignored.
   */

#ifdef CALL_GC_FREQUENTLY
  if (code != ___INTR_USER)
    return;
#endif

  ___WORD_STORE_RELEASE(&___ps->intr_flag[code], ___FIX(1)<<code);
  /* Dekker Store-Load fence: publish intr_flag[code] before checking
   * intr_enabled/intr_mask so a concurrent ___enable_interrupts_pstate or
   * ___INTERRUPT_MASK_SET cannot miss this interrupt on TSO/PSO/ARM64. */
  ___SHARED_MEMORY_BARRIER();
  if (___INTERRUPT_REQ(___FIX(1)<<code))
    {
      ___STACK_TRIP_ON();
      ___SHARED_MEMORY_BARRIER(); /* make sure write happens promptly */
      ___device_select_abort (___ps); /* abort ___device_select if waiting */
    }
}


___EXP_FUNC(void,___raise_interrupt_pstate)
   ___P((___processor_state ps, int code),(ps,code)
___processor_state ps;
int code;)
{
  ___virtual_machine_state vm;
  int id;
  if(!ps || code<0 || code>=___NB_INTRS)return;
  vm=___VMSTATE_FROM_PSTATE(ps);
  if(!vm->lifecycle)return;
  if(!___lifecycle_members_begin(vm)) {
    ___lifecycle_interrupt_pending(vm,code);return;
  }
  id=___PROCESSOR_ID(ps,vm);
  if(id>=0 && id<vm->processor_count)raise_interrupt_pstate_open(ps,code);
  ___lifecycle_members_end(vm);
}

___EXP_FUNC(void,___raise_interrupt_vmstate)
   ___P((___virtual_machine_state ___vms,
         int code),
        (___vms,
         code)
___virtual_machine_state ___vms;
int code;)
{
  int i;

  if(code<0 || code>=___NB_INTRS || !___vms->lifecycle)return;
  if(!___lifecycle_members_begin(___vms)) {
    ___lifecycle_interrupt_pending(___vms,code);return;
  }
  for (i=___vms->processor_count-1; i>=0; i--)
    raise_interrupt_pstate_open (___PSTATE_FROM_PROCESSOR_ID(i,___vms), code);
  ___lifecycle_members_end(___vms);
}


___EXP_FUNC(void,___raise_interrupt)
   ___P((int code),
        (code)
int code;)
{
  vm_registry_interrupt(code);
}


___EXP_FUNC(void,___init_procedural_interrupt)
   ___P((void *intr,
         ___SCMOBJ (*execute_fn) ___P((void *self, ___SCMOBJ op),())),
        (intr,
         execute_fn)
void *intr;
___SCMOBJ (*execute_fn) ();)
{
  ___procedural_interrupt_header *h =
    ___CAST(___procedural_interrupt_header*, intr);

  h->execute_fn = execute_fn;
}


___HIDDEN ___SCMOBJ release_procedural_interrupt
   ___P((void *intr),
        (intr)
void *intr;)
{
  ___procedural_interrupt_header *h =
    ___CAST(___procedural_interrupt_header*, intr);

  return h->execute_fn (intr, ___FAL);
}


___HIDDEN ___SCMOBJ service_procedural_interrupts_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SCMOBJ err = ___FIX(___NO_ERR);
  ___procedural_interrupt_header *probe;

  ___MUTEX_LOCK(___ps->procedural_interrupts_mut);

  while ((probe = ___ps->procedural_interrupts_head) != NULL)
    {
      ___procedural_interrupt_header *next = probe->next;

      ___ps->procedural_interrupts_head = next;

      if (next == NULL)
        ___ps->procedural_interrupts_tail = NULL;

      ___SHARED_MEMORY_BARRIER(); /* make sure write happens promptly */

      ___MUTEX_UNLOCK(___ps->procedural_interrupts_mut);

      if ((err = probe->execute_fn (___CAST(void*, probe), ___TRU))
          != ___FIX(___NO_ERR))
        break;

      ___MUTEX_LOCK(___ps->procedural_interrupts_mut);
    }

  ___MUTEX_UNLOCK(___ps->procedural_interrupts_mut);

  return err;
}


___EXP_FUNC(___SCMOBJ,___service_interrupts_pstate)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SCMOBJ result = ___FAL;
  ___WORD ___temp;

  ___STACK_TRIP_OFF();
  /* Dekker Store-Load fence: make ___STACK_TRIP_OFF visible before reading
   * intr_flag[] so a concurrent ___raise_interrupt_pstate cannot have its
   * ___STACK_TRIP_ON wiped out on TSO/PSO/ARM64. */
  ___SHARED_MEMORY_BARRIER();

  ___temp = ___INT(___INTERRUPT_AFTER_MASKING(___INTERRUPT_FLAGS()));

  if (___temp != 0)
    {
      /* choose the lowest interrupt (first bit set of ___temp) */
      int code = ___FFS_WORD_TEMP()-1;

      if (code < ___INTR_OTHER ||
          service_procedural_interrupts_pstate (___ps) == ___FIX(___NO_ERR))
        {
          ___WORD_STORE_RELEASE(&___ps->intr_flag[code], ___FIX(0));

          result = ___FIX(code);

          /* check if there are other unserviced interrupts */
          if ((___temp & ~(1<<code)) != ___FIX(0))
            ___STACK_TRIP_ON();
        }
      else
        {
          /* call service_procedural_interrupts_pstate again soon */
          ___STACK_TRIP_ON();
        }
    }

  return result;
}


___EXP_FUNC(void,___refresh_interrupts_pstate)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___STACK_TRIP_OFF();
  ___SHARED_MEMORY_BARRIER();
  ___STACK_TRIP_ON_IF_INTERRUPT_REQ();
}


___EXP_FUNC(void,___raise_high_level_interrupt_pstate)
   ___P((___processor_state ___ps,
         ___SCMOBJ intr),
        (___ps,
         intr)
___processor_state ___ps;
___SCMOBJ intr;)
{
  ___SCMOBJ ps = ___PROCESSOR_SCMOBJ(___ps);
  ___SCMOBJ tail;

  ___PRIMLOCK(ps,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

  tail = ___PROCESSOR_INTERRUPTS_TAIL_FIELD(ps);

  ___FIELD(VECTOR,intr,0) = ___NUL;

  ___PROCESSOR_INTERRUPTS_TAIL_FIELD(ps) = intr;

  if (tail == ___NUL)
    ___WORD_STORE_RELEASE(&___PROCESSOR_INTERRUPTS_HEAD_FIELD(ps), intr);
  else
    {
      /* ___ps is the target processor (possibly remote); never touch its
       * per-processor card hint log or SATB buffer from another core. */
      ___gc_write_barrier_slot_vm(___VMSTATE_FROM_PSTATE(___ps),
                                  tail,
                                  &___FIELD(VECTOR,tail,0));
      ___WORD_STORE_RELAXED(&___FIELD(VECTOR,tail,0), intr);
    }

  ___SHARED_MEMORY_BARRIER(); /* make sure write happens promptly */

  ___PRIMUNLOCK(ps,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

  ___raise_interrupt_pstate (___ps, ___INTR_OTHER);
}


___EXP_FUNC(___SCMOBJ,___get_next_high_level_interrupt_pstate)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SCMOBJ ps = ___PROCESSOR_SCMOBJ(___ps);
  ___SCMOBJ intr;

  ___PRIMLOCK(ps,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

  intr = ___PROCESSOR_INTERRUPTS_HEAD_FIELD(ps);

  if (intr != ___NUL)
    {
      ___SCMOBJ next = ___VECTORELEM(intr, 0);

      ___PROCESSOR_INTERRUPTS_HEAD_FIELD(ps) = next;

      if (next == ___NUL)
        ___PROCESSOR_INTERRUPTS_TAIL_FIELD(ps) = ___NUL;

      /* Transfer a detached node, not a borrowed suffix of this queue.
       * The receiver may re-route it into a thread's interrupt queue. */
      ___FIELD(VECTOR,intr,0) = ___NUL;

      ___SHARED_MEMORY_BARRIER(); /* make sure write happens promptly */
    }

  ___PRIMUNLOCK(ps,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

  return intr;
}


___EXP_FUNC(void,___disable_interrupts_pstate)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  /* Disable all interrupts except ___INTR_SYNC_OP */
  ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, &___ps->intr_enabled),
                        ___FIX(1<<___INTR_SYNC_OP));

  ___refresh_interrupts_pstate (___ps);
}


___EXP_FUNC(void,___enable_interrupts_pstate)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  /* Enable all interrupts */
  ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, &___ps->intr_enabled),
                        ___FIX((1<<___NB_INTRS)-1));

  ___refresh_interrupts_pstate (___ps);
}


___HIDDEN void setup_interrupts_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  int i;

  /* Disable all interrupts except ___INTR_SYNC_OP */
  ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, &___ps->intr_enabled),
                        ___FIX(1<<___INTR_SYNC_OP));

  /* Mask no interrupts */
  ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, &___ps->intr_mask),
                        ___FIX(0));

  /* None of the interrupts are requested */
  for (i=0; i<___NB_INTRS; i++)
    ___WORD_STORE_RELEASE(&___ps->intr_flag[i], ___FIX(0));

  /* Initialize empty queue of procedural interrupts */
  ___ps->procedural_interrupts_head = NULL;
  ___ps->procedural_interrupts_tail = NULL;
  ___MUTEX_INIT(___ps->procedural_interrupts_mut);
}


___EXP_FUNC(void,___raise_procedural_interrupt_pstate)
   ___P((___processor_state ___ps,
         void *intr),
        (___ps,
         intr)
___processor_state ___ps;
void *intr;)
{
  ___procedural_interrupt_header *h =
    ___CAST(___procedural_interrupt_header*, intr);
  ___procedural_interrupt_header *tail;

  h->next = NULL;

  ___MUTEX_LOCK(___ps->procedural_interrupts_mut);

  tail = ___ps->procedural_interrupts_tail;

  ___ps->procedural_interrupts_tail = h;

  if (tail == NULL)
    ___ps->procedural_interrupts_head = h;
  else
    tail->next = h;

  ___MUTEX_UNLOCK(___ps->procedural_interrupts_mut);

  ___raise_interrupt_pstate (___ps, ___INTR_OTHER);
}


___HIDDEN void cleanup_interrupts_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___procedural_interrupt_header *probe;

  ___MUTEX_LOCK(___ps->procedural_interrupts_mut);

  probe = ___ps->procedural_interrupts_head;

  while (probe != NULL)
    {
      ___procedural_interrupt_header *next = probe->next;
      release_procedural_interrupt (___CAST(void*,probe));
      probe = next;
    }

  ___ps->procedural_interrupts_head = NULL;
  ___ps->procedural_interrupts_tail = NULL;

  ___MUTEX_UNLOCK(___ps->procedural_interrupts_mut);
}


___HIDDEN void setup_processor_scmobj_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  int i;
  ___SCMOBJ p = ___PROCESSOR_SCMOBJ(___ps);

  ___SUBTYPED_HEADER_SET(p, ___MAKE_HD((___PROCESSOR_SIZE<<___LWS),___sSTRUCTURE,___PERM));

  for (i=0; i<___PROCESSOR_SIZE; i++)
    ___FIELD(STRUCTURE,p,i) = ___FAL;

  /*
   * Setup primitive lock in locked state (the processor will be
   * unlocked in _thread.scm).
   */

  ___FIELD(STRUCTURE,p,___OBJ_LOCK1) = ___FIX(0);
  ___FIELD(STRUCTURE,p,___OBJ_LOCK2) = ___FIX(0);

  ___PRIMLOCK(p,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))
}


___HIDDEN void setup_vm_scmobj_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int i;
  ___SCMOBJ vm = ___VM_SCMOBJ(___vms);

  ___SUBTYPED_HEADER_SET(vm, ___MAKE_HD((___VM_SIZE<<___LWS),___sSTRUCTURE,___PERM));

  for (i=0; i<___VM_SIZE; i++)
    ___FIELD(STRUCTURE,vm,i) = ___FAL;

  /*
   * Setup primitive lock in locked state (the VM will be
   * unlocked in _thread.scm).
   */

  ___FIELD(STRUCTURE,vm,___OBJ_LOCK1) = ___FIX(0);
  ___FIELD(STRUCTURE,vm,___OBJ_LOCK2) = ___FIX(0);

  ___PRIMLOCK(vm,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))
}


