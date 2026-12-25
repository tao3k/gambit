#ifdef ___DEBUG_HEAP_LIMIT

___BOOL ___heap_limit_debug
   ___P((___PSD
         int line,
         char *file),
        (___PSV
         line,
         file)
___PSDKR
int line;
char *file;)

#else

___BOOL ___heap_limit
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)

#endif
{
  ___PSGET

  /*
   * In a multithreaded VM, the function ___heap_limit can be called
   * concurrently by multiple processors. The VM level memory allocation
   * lock is used to implement a critical section.
   */

  /* Recover processor's stack and heap pointers */

  alloc_stack_ptr = ___ps->fp;
  alloc_heap_ptr  = ___ps->hp;

#ifdef ___DEBUG_HEAP_LIMIT
  ___ps->heap_limit_line = line;
  ___ps->heap_limit_file = file;
#endif

#ifdef ENABLE_CONSISTENCY_CHECKS
  if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1)
    check_fudge_used (___PSPNC);
#endif

  /*
   * Zero-STW per-core local nursery fast-path gate (DLG / Marlow ISMM'11):
   * On multi-processor VMs (processor_count > 1), when this processor's single
   * private young msection has zero off-nursery escapes, request a register-
   * flushed entry into ___garbage_collect so ___gc_try_local_nursery_collect
   * reclaims dead local garbage in-place WITHOUT acquiring ALLOC_MEM_LOCK or
   * pausing sibling processors. On single-processor VMs (p1), using the full
   * multi-section young nursery avoids premature 500 KiB local-flip tenuring
   * with zero sibling pause benefit.
   */
  if (___VMSTATE_FROM_PSTATE(___ps)->processor_count > 1 &&
      ___VMSTATE_FROM_PSTATE(___ps)->mem.gc_tier_ != ___GC_TIER_FLAT_COPY &&
      ___WORD_LOAD_RELAXED(&___ps->mem.local_young_escaped_) == 0 &&
      words_prev_msections == 0 &&
      ___ps->mem.young_still_has_ptrs_ == 0 &&
      words_still_objs_deferred <= (___MSECTION_SIZE >> 1) &&
      heap_msection != 0 &&
      heap_msection != stack_msection &&
      heap_msection->gc_gen == 0 &&
      heap_msection->gc_full_span == 0 &&
      alloc_heap_ptr > alloc_heap_limit - ___MSECTION_FUDGE &&
      ___UNTAG(nonexecutable_wills) == 0)
    {
      ___ps->mem.gc_local_eligible_ = 1;
      gc_triggered_by_limit = 1;
      return 1;
    }

  {
    /*
     * Get a new heap msection.
     */

    ___msection *ms = msection_free_list;

    if (stack_msection != heap_msection &&
        ms != NULL)
      {
        /* we can reuse an existing one */

        msection_free_list = ___CAST(___msection*,ms->base[0]);

        set_heap_msection (___ps, ms);
      }
    else
      {
        /* we need to allocate a new msection */

        ALLOC_MEM_LOCK();

        if (
#ifdef CALL_GC_FREQUENTLY
            --___gc_calls_to_punt >= 0 &&
#endif
            compute_free_heap_space_approximately() >= ___MSECTION_SIZE)
          {
            if (alloc_heap_ptr > alloc_heap_limit - ___MSECTION_FUDGE)
              next_heap_msection_without_locking (___ps);

            ALLOC_MEM_UNLOCK();
          }
        else
          {
            ALLOC_MEM_UNLOCK();

            gc_triggered_by_limit = 1;

            return 1; /* trigger GC */
          }
      }
  }

  prepare_mem_pstate (___ps);

  {
    ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
    ___WORD mphase;
    /* ___heap_limit may be invoked from rest-param handlers before unframed
     * call arguments are popped; pass regs_flushed=0 so IM_SYNC2 defers stack
     * root scanning to ___stack_limit / ___garbage_collect. */
    ___gc_poll_async_major_handshake (___ps, 0);
    mphase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
    if (mphase == ___GC_MAJOR_CONCURRENT_MARK)
      {
        major_mark_step (___ps, major_mutator_mark_budget (___vms));
        if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) == 0)
          (void)major_async_try_initiate_rm (___ps, 0);
      }
    else if (mphase == ___GC_MAJOR_CONCURRENT_SWEEP)
      {
        major_sweep_step (___ps, 4);
        if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_SWEEP &&
            major_sweep_is_complete (___vms))
          (void)major_async_try_finalize_sweep (___ps);
      }
    else if (mphase == ___GC_MAJOR_IDLE && major_async_should_start_im (___vms))
      {
        (void)major_async_try_initiate_im (___ps, 0);
      }
  }

  return 0;
}


/*---------------------------------------------------------------------------*/


___F64 ___bytes_allocated
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET

  /* Recover processor's stack and heap pointers */

  alloc_stack_ptr = ___ps->fp;
  alloc_heap_ptr  = ___ps->hp;

  return bytes_allocated_minus_occupied + bytes_occupied(___ps) +
         ___CAST(___F64, gc_occupied_words_still_load (___VMSTATE_FROM_PSTATE(___ps))) * ___WS;
}


/*---------------------------------------------------------------------------*/
