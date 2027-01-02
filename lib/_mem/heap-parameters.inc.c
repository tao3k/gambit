/*---------------------------------------------------------------------------*/

#define ___PSTATE_MEM(var) ___ps->mem.var
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var

#define tospace_offset          ___PSTATE_MEM(tospace_offset_)
#define msection_free_list      ___PSTATE_MEM(msection_free_list_)
#define stack_msection          ___PSTATE_MEM(stack_msection_)
#define alloc_stack_start       ___PSTATE_MEM(alloc_stack_start_)
#define alloc_stack_ptr         ___PSTATE_MEM(alloc_stack_ptr_)
#define alloc_stack_limit       ___PSTATE_MEM(alloc_stack_limit_)
#define heap_msection           ___PSTATE_MEM(heap_msection_)
#define alloc_heap_start        ___PSTATE_MEM(alloc_heap_start_)
#define alloc_heap_ptr          ___PSTATE_MEM(alloc_heap_ptr_)
#define alloc_heap_limit        ___PSTATE_MEM(alloc_heap_limit_)
#define alloc_heap_chunk_start  ___PSTATE_MEM(alloc_heap_chunk_start_)
#define alloc_heap_chunk_limit  ___PSTATE_MEM(alloc_heap_chunk_limit_)
#define surv_msection           ___PSTATE_MEM(surv_msection_)
#define surv_heap_start         ___PSTATE_MEM(surv_heap_start_)
#define surv_heap_ptr           ___PSTATE_MEM(surv_heap_ptr_)
#define surv_heap_limit         ___PSTATE_MEM(surv_heap_limit_)
#define surv_heap_chunk_start   ___PSTATE_MEM(surv_heap_chunk_start_)
#define surv_heap_chunk_limit   ___PSTATE_MEM(surv_heap_chunk_limit_)

#ifndef ___SINGLE_THREADED_VMS
#define heap_chunks_to_scan_lock ___PSTATE_MEM(heap_chunks_to_scan_lock_)
#endif

#define heap_chunks_to_scan     ___PSTATE_MEM(heap_chunks_to_scan_)
#define heap_chunks_to_scan_head ___PSTATE_MEM(heap_chunks_to_scan_head_)
#define heap_chunks_to_scan_tail ___PSTATE_MEM(heap_chunks_to_scan_tail_)
#define scan_ptr                ___PSTATE_MEM(scan_ptr_)
#define still_objs_to_scan      ___PSTATE_MEM(still_objs_to_scan_)
#define still_objs              ___PSTATE_MEM(still_objs_)
#define young_still_objs        ___PSTATE_MEM(young_still_objs_)
#define gc_triggered_by_limit   ___PSTATE_MEM(gc_triggered_by_limit_)
#define words_mature_still_objs ___PSTATE_MEM(words_mature_still_objs_)
#define words_young_still_objs  ___PSTATE_MEM(words_young_still_objs_)
#define words_still_objs_deferred ___PSTATE_MEM(words_still_objs_deferred_)
#define bytes_allocated_minus_occupied ___PSTATE_MEM(bytes_allocated_minus_occupied_)
#define rc_head                 ___PSTATE_MEM(rc_head_)
#define traverse_weak_refs      ___PSTATE_MEM(traverse_weak_refs_)
#define nonexecutable_wills     ___PSTATE_MEM(nonexecutable_wills_)
#define executable_wills        ___PSTATE_MEM(executable_wills_)
#define reached_gc_hash_tables  ___PSTATE_MEM(reached_gc_hash_tables_)
/* Special-tagged end sentinel disjoint from idle ___FIX(0) and aligned body*. */
#define ___GCHASHTABLE_LIST_END ___FAL
#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
_Static_assert(___GCHASHTABLE_LIST_END != ___FIX(0),
               "___GCHASHTABLE_LIST_END must be disjoint from idle ___FIX(0)");
#endif
#define words_prev_msections    ___PSTATE_MEM(words_prev_msections_)
#define stack_fudge_used        ___PSTATE_MEM(stack_fudge_used_)
#define heap_fudge_used         ___PSTATE_MEM(heap_fudge_used_)

#ifdef ___DEBUG_GARBAGE_COLLECT
#define reference_location      ___PSTATE_MEM(reference_location_)
#define container_body          ___PSTATE_MEM(container_body_)
#define mark_array_call_line    ___PSTATE_MEM(mark_array_call_line_)
#endif

#define heap_size               ___VMSTATE_MEM(heap_size_)
#define normal_overflow_reserve ___VMSTATE_MEM(normal_overflow_reserve_)
#define overflow_reserve        ___VMSTATE_MEM(overflow_reserve_)
#define occupied_words_movable  ___VMSTATE_MEM(occupied_words_movable_)

static inline ___SIZE_TS gc_occupied_words_still_load_ptr
   ___P((___SIZE_TS *ptr),
        (ptr)
___SIZE_TS *ptr;)
{
#if !defined(___SINGLE_THREADED_VMS) && !defined(___USE_sequential_sync) && \
    !defined(___USE_emulated_sync) && defined(__ATOMIC_RELAXED)
  return __atomic_load_n(ptr, __ATOMIC_RELAXED);
#else
  return *ptr;
#endif
}

#define occupied_words_still \
  gc_occupied_words_still_load_ptr(&___VMSTATE_MEM(occupied_words_still_))

static inline ___SIZE_TS gc_occupied_words_still_load
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  return gc_occupied_words_still_load_ptr(&___vms->mem.occupied_words_still_);
}

static inline void gc_occupied_words_still_store
   ___P((___virtual_machine_state ___vms,
         ___SIZE_TS val),
        (___vms,
         val)
___virtual_machine_state ___vms;
___SIZE_TS val;)
{
#if !defined(___SINGLE_THREADED_VMS) && !defined(___USE_sequential_sync) && \
    !defined(___USE_emulated_sync) && defined(__ATOMIC_RELAXED)
  __atomic_store_n(&___vms->mem.occupied_words_still_, val, __ATOMIC_RELAXED);
#else
  ___vms->mem.occupied_words_still_ = val;
#endif
}

static inline void gc_refresh_occupied_words_still_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int p;
  int np = ___vms->processor_count;
  ___SIZE_TS still = 0;

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
#if !defined(___SINGLE_THREADED_VMS) && !defined(___USE_sequential_sync) && \
    !defined(___USE_emulated_sync) && defined(__ATOMIC_ACQUIRE)
      ___SIZE_TS mat = __atomic_load_n(&ps->mem.words_mature_still_objs_, __ATOMIC_ACQUIRE);
#else
      ___SIZE_TS mat = ps->mem.words_mature_still_objs_;
#endif
      still += mat + ps->mem.words_young_still_objs_;
    }

  gc_occupied_words_still_store (___vms, still);
}
#define the_msections           ___VMSTATE_MEM(the_msections_)
#define alloc_msection          ___VMSTATE_MEM(alloc_msection_)
#define nb_msections_assigned   ___VMSTATE_MEM(nb_msections_assigned_)
#define nb_msections_stacks     ___VMSTATE_MEM(nb_msections_stacks_)
#define target_heap_space_hist  ___VMSTATE_MEM(target_heap_space_hist_)
#define target_heap_space_hist_last ___VMSTATE_MEM(target_heap_space_hist_last_)
#define target_processor_count  ___VMSTATE_MEM(target_processor_count_)

#ifndef ___SINGLE_THREADED_VMS
#define misc_mem_lock           ___VMSTATE_MEM(misc_mem_lock_)
#define alloc_mem_lock          ___VMSTATE_MEM(alloc_mem_lock_)
#define scan_termination_mutex  ___VMSTATE_MEM(scan_termination_mutex_)
#define scan_termination_condvar ___VMSTATE_MEM(scan_termination_condvar_)
#define scan_workers_count      ___VMSTATE_MEM(scan_workers_count_)
#endif

#define nb_gcs                  ___VMSTATE_MEM(nb_gcs_)
#define gc_user_time            ___VMSTATE_MEM(gc_user_time_)
#define gc_sys_time             ___VMSTATE_MEM(gc_sys_time_)
#define gc_real_time            ___VMSTATE_MEM(gc_real_time_)

#define latest_gc_user_time     ___VMSTATE_MEM(latest_gc_user_time_)
#define latest_gc_sys_time      ___VMSTATE_MEM(latest_gc_sys_time_)
#define latest_gc_real_time     ___VMSTATE_MEM(latest_gc_real_time_)
#define latest_gc_heap_size     ___VMSTATE_MEM(latest_gc_heap_size_)
#define latest_gc_alloc         ___VMSTATE_MEM(latest_gc_alloc_)
#define latest_gc_live          ___VMSTATE_MEM(latest_gc_live_)
#define latest_gc_movable       ___VMSTATE_MEM(latest_gc_movable_)
#define latest_gc_still         ___VMSTATE_MEM(latest_gc_still_)

#define custom_msection_alloc   ___VMSTATE_MEM(custom_msection_alloc_)

#define nb_msections_mature     ___VMSTATE_MEM(nb_msections_mature_)
#define nb_msections_survivor   ___VMSTATE_MEM(nb_msections_survivor_)
#define survivor_head           ___VMSTATE_MEM(survivor_head_)
#define young_head              ___VMSTATE_MEM(young_head_)
#define occupied_words_mature_movable ___VMSTATE_MEM(occupied_words_mature_movable_)
#define occupied_words_survivor ___VMSTATE_MEM(occupied_words_survivor_)
#define gc_is_minor             ___VMSTATE_MEM(gc_is_minor_)

/* Collection modes stored in gc_is_minor_. */
#define ___GC_MODE_FULL            0
#define ___GC_MODE_MINOR           1
#define ___GC_MODE_ESCALATE_FULL   2
#define ___GC_MODE_MINOR_EVAC      3
#define ___GC_MODE_FULL_IMMIX      4

/* Orthogonal major-mark bit in base[___STILL_MARK] (bits 0..1 hold gen/dirty). */
#define ___STILL_MAJOR_MARK_BIT    4

/* Leaf subtypes (___sFOREIGN..___sBIGNUM) hold zero Scheme object pointers. */
static inline ___BOOL ___subtype_has_scmobj_ptrs(int subtype)
{
  return subtype < ___sFOREIGN;
}

/* words occupied by this processor by movable objects */

#define words_movable_objs(ps) \
(2*(ps->mem.words_prev_msections_ \
    + (ps->mem.alloc_heap_ptr_ - ps->mem.alloc_heap_start_) \
    + (ps->mem.alloc_stack_start_ - ps->mem.alloc_stack_ptr_)))

/* core-local current-epoch bytes occupied by this processor (excludes mature
 * still_objs_ and global occupied_words_still_ so ___bytes_allocated is exact,
 * core-local, and strictly monotonic across Minor/Full/Concurrent GC). */

#define bytes_occupied(ps) \
(___CAST(___F64,(ps)->mem.words_young_still_objs_ \
                + (ps)->mem.words_still_objs_deferred_ \
                + words_movable_objs(ps)) * ___WS)

/*---------------------------------------------------------------------------*/

#ifdef ___SINGLE_THREADED_VMS

#define ALLOC_MEM_LOCK()
#define ALLOC_MEM_UNLOCK()
#define MISC_MEM_LOCK()
#define MISC_MEM_UNLOCK()

#else

#define ALLOC_MEM_LOCK() ___SPINLOCK_LOCK(alloc_mem_lock)
#define ALLOC_MEM_UNLOCK() ___SPINLOCK_UNLOCK(alloc_mem_lock)
#define MISC_MEM_LOCK() ___SPINLOCK_LOCK(misc_mem_lock)
#define MISC_MEM_UNLOCK() ___SPINLOCK_UNLOCK(misc_mem_lock)

#endif


/*---------------------------------------------------------------------------*/

/*
 * Memory for movable objects (including continuation frames) are
 * allocated in fixed size msections.  Each processor starts off with
 * an msection for its stack (for allocating continuation frames) and
 * an msection for allocating small objects.  Stack allocations are
 * done by decrementing the stack pointer and small objects are
 * allocated by incrementing the heap pointer.  Each msection is
 * divided in two zones of equal size, used as a fromspace and tospace
 * by the garbage collector.  When a processor fills a fromspace, a
 * new msection is obtained from a list of free msections to continue
 * allocating.  The diagram below shows a possible layout of msections
 * for a situation with 3 processors and 12 msections:
 *
 *      sp                                                       hp
 *       v                                                       v
 *   +---+---+-------+  +-----+-+-------+  +----+--+-------+  +--+----+-------+
 * 0 |   |###|       |  |#####| |       |  |####|  |       |  |##|    |       |
 *   +---+---+-------+  +-----+-+-------+  +----+--+-------+  +--+----+-------+
 *
 *    sp                   hp
 *     v                   v
 *   +-+-----+-------+  +--+----+-------+
 * 1 | |#####|       |  |##|    |       |
 *   +-+-----+-------+  +--+----+-------+
 *
 *       sp                                      hp
 *        v                                      v
 *   +----+--+-------+  +----+--+-------+  +-----+-+-------+
 * 2 |    |##|       |  |####|  |       |  |#####| |       |
 *   +----+--+-------+  +----+--+-------+  +-----+-+-------+
 *
 *
 * free list of msections (msections yet to be assigned to processors):
 *   +-------+-------+  +-------+-------+  +-------+-------+
 *   |       |       |  |       |       |  |       |       |
 *   +-------+-------+  +-------+-------+  +-------+-------+
 *
 *
 * In this example, 4 msections are assigned to processor 0.  The first one
 * is being used as a stack to allocate continuation frames.  The other
 * msections of that processor are being used for allocating small objects
 * (two msections are full and the last is not yet full).  There are
 * three msections in the free list of msections.
 *
 * The heap size is defined as the space occupied by still objects and
 * msections at the end of the latest garbage collection.  To determine
 * when to trigger a garbage collection, the memory manager needs to know
 * approximately (but conservatively) how much of the heap is free.  The
 * free heap space is defined as the heap size minus the space of the
 * msections assigned to processors minus the space occupied by still
 * objects minus the overflow reserve.  When an allocation request would
 * cause the free heap space to become negative, a garbage collection is
 * performed first to free space and possibly resize the heap.
 *
 * A given msection can be used for allocating small objects or for
 * allocating continuation frames or for both.  The position of the
 * various pointers is as follows (only the fromspace is shown).
 *
 * Msection only used for allocating movable objects:
 *
 *   <-------------------------- ___MSECTION_SIZE/2 ------------------------->
 *  +----+----+---------------------------------------------------------------+
 *  |obj1|obj2|                                         |<-___MSECTION_FUDGE->|
 *  +----+----+---------------------------------------------------------------+
 *  ^         ^                                         ^                     ^
 *  |         |                                         |                     |
 *  |         alloc_heap_ptr            ___ps->heap_limit      alloc_heap_limit
 *  alloc_heap_start
 *
 * Msection only used for allocating continuation frames:
 *
 *   <-------------------------- ___MSECTION_SIZE/2 ------------------------->
 *  +-----------------------------------------------------------+------+------+
 *  |<-___MSECTION_FUDGE->|                                     |frame2|frame1|
 *  +-----------------------------------------------------------+------+------+
 *  ^                     ^                                     ^             ^
 *  |                     |                                     |             |
 *  alloc_stack_limit     ___ps->stack_limit      alloc_stack_ptr             |
 *                                                            alloc_stack_start
 *
 * Msection used for allocating movable objects and allocating
 * continuation frames:
 *
 *   <-------------------------- ___MSECTION_SIZE/2 ------------------------->
 *  +----+-------------------------------------------------------------+------+
 *  |objs|        |<-___MSECTION_FUDGE->|<-___MSECTION_FUDGE->|        |frames|
 *  +----+-------------------------------------------------------------+------+
 *  ^    ^        ^                     ^                     ^        ^      ^
 *  |    |        |                     |                     |        |      |
 *  |    |        |     alloc_heap_limit alloc_stack_limit    |        |      |
 *  |    |        ___ps->heap_limit          ___ps->stack_limit        |      |
 *  |    alloc_heap_ptr                                  alloc_stack_ptr      |
 *  alloc_heap_start                                          alloc_stack_start
 */

#define compute_heap_size() \
(compute_msection_size(the_msections->nb_sections) + occupied_words_still)

#define compute_msection_size(nb_sections) \
(___CAST(___SIZE_TS,nb_sections) * ___MSECTION_SIZE)

#define compute_parallel_gc_reserve() \
((___VMSTATE_FROM_PSTATE(___ps)->processor_count > 1 && \
  ___GSTATE->setup_params.max_heap == 0 && \
  the_msections->nb_sections > \
    nb_msections_mature + nb_msections_survivor + \
    compute_nb_msections_min(___VMSTATE_FROM_PSTATE(___ps)->processor_count) + \
    gc_smp_nursery_headroom(___VMSTATE_FROM_PSTATE(___ps)->processor_count)) \
 ? compute_msection_size(gc_smp_nursery_headroom(___VMSTATE_FROM_PSTATE(___ps)->processor_count) >> 1) \
 : 0)

#define compute_full_eden_copy_reserve() \
(((___GSTATE->mem.min_heap_explicit != 0 || \
   ___WORD_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.nb_msections_full_eden_) >= 64) && \
  ___WORD_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.nb_msections_full_eden_) > 0) \
 ? compute_msection_size(___WORD_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.nb_msections_full_eden_) >> 2) \
 : 0)

static inline int gc_int_load_relaxed (___VOLATILE int *p)
{
#if defined(__GNUC__) || defined(__clang__)
  return __atomic_load_n (p, __ATOMIC_RELAXED);
#else
  return *p;
#endif
}

static inline void gc_int_store_relaxed (___VOLATILE int *p, int v)
{
#if defined(__GNUC__) || defined(__clang__)
  __atomic_store_n (p, v, __ATOMIC_RELAXED);
#else
  *p = v;
#endif
}

static inline ___BOOL gc_bool_load_relaxed (___VOLATILE ___BOOL *p)
{
#if defined(__GNUC__) || defined(__clang__)
  return __atomic_load_n (p, __ATOMIC_RELAXED);
#else
  return *p;
#endif
}

static inline void gc_bool_store_relaxed (___VOLATILE ___BOOL *p, ___BOOL v)
{
#if defined(__GNUC__) || defined(__clang__)
  __atomic_store_n (p, v, __ATOMIC_RELAXED);
#else
  *p = v;
#endif
}

#define compute_free_msection_pool_words() \
(compute_msection_size(the_msections->nb_sections - gc_int_load_relaxed(&nb_msections_assigned)) \
 - overflow_reserve - compute_parallel_gc_reserve() \
 - compute_full_eden_copy_reserve())

#define compute_free_heap_space_approximately() \
(heap_size - compute_msection_size(gc_int_load_relaxed(&nb_msections_assigned)) \
 - gc_occupied_words_still_load(___VMSTATE_FROM_PSTATE(___ps)) - overflow_reserve - compute_parallel_gc_reserve() \
 - compute_full_eden_copy_reserve())

/* Sealing charges a whole section for each retained half-space and stack,
 * and Tier 2 mutators claim one fresh Eden section per processor (under
 * max_heap > 0, limit the extra post-GC rollover reserve to active mutators,
 * floored at 1, without over-charging idle SMP processors). */
#define compute_free_heap_space_reserve_procs() \
((___GSTATE->setup_params.max_heap > 0 && target_processor_count > 1) \
 ? ((___sync_active_mutator_count(___vms) > 1) ? ___sync_active_mutator_count(___vms) : 0) \
 : target_processor_count)

#define compute_free_heap_space_in_msections(nb_sections) \
(((nb_sections) > nb_msections_assigned + compute_free_heap_space_reserve_procs()) \
 ? compute_msection_size((nb_sections) - nb_msections_assigned - compute_free_heap_space_reserve_procs()) \
 : 0)

#define compute_msection_space(nb_sections) \
(___CAST(___SIZE_TS,nb_sections) * (___MSECTION_SIZE - 2*___MSECTION_FUDGE))

#define compute_nb_msections_needed(words) \
(___CEILING_DIV(words, ___MSECTION_SIZE - 2*___MSECTION_FUDGE))

#define compute_nb_msections_min(processor_count) \
(___MIN_NB_MSECTIONS_PER_PROCESSOR * processor_count)

___HIDDEN void gc_verify_fail
   ___P((const char *phase,
         const char *reason,
         ___WORD detail1,
         ___WORD detail2),
        ());


#define nursery_floor_sections(kib) \
  (2 * ___CAST(int, (((___CAST(___SIZE_TS, (kib)) << (10 - ___LWS)) + \
                      ___MSECTION_SIZE - 1) / ___MSECTION_SIZE)))
