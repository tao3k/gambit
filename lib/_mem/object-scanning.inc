#ifdef ___USE_SCAN_NO_FAST_PATH

#define scan_and_advance(ptr, head) scan_no_fast_path(ptr, head)

#else

#define scan_and_advance(ptr, head) \
do { \
  if ((head) == ___MAKE_HD_WORDS(___PAIR_SIZE,___sPAIR)) \
    { \
      mark_array (___PSP (ptr)+2, ___PAIR_SIZE-1); \
      ptr += ___PAIR_SIZE+1; \
    } \
  else \
    scan_no_fast_path(ptr, head); \
} while (0)

#endif


___HIDDEN void setup_still_objs_to_scan
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___WORD *base = ___CAST(___WORD*,still_objs);
  ___WORD *to_scan = 0;

  while (base != 0)
    {
      if (base[___STILL_REFCOUNT] == 0)
        base[___STILL_MARK] = -1;
      else
        {
          base[___STILL_MARK] = ___CAST(___WORD,to_scan);
          to_scan = base;
        }
      base = ___CAST(___WORD*,base[___STILL_LINK]);
    }

  still_objs_to_scan = ___CAST(___WORD,to_scan);
}


___HIDDEN void scan_still_objs_to_scan
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___WORD *base;

  while ((base = ___CAST(___WORD*,still_objs_to_scan)) != 0)
    {
      ___WORD *body = base + ___STILL_BODY;
      still_objs_to_scan = base[___STILL_MARK];
      scan (___PSP body, body[-1]);
    }
}


___HIDDEN void scan_complete_heap_chunk
   ___P((___PSD
         ___WORD *start),
        (___PSV
         start)
___PSDKR
___WORD *start;)
{
  ___PSGET
  ___WORD *ptr = start;
  ___WORD head;

#ifdef ENABLE_GC_ACTLOG_SCAN_COMPLETE_HEAP_CHUNK
  ___ACTLOG_BEGIN_PS(scan_complete_heap_chunk,_);
#endif

  while (!___TESTTYPE(head = *ptr, ___FORW)) /* not end of complete chunk? */
    {
      scan_and_advance(ptr, head); /* note: this advances ptr */
    }

#ifdef ENABLE_GC_ACTLOG_SCAN_COMPLETE_HEAP_CHUNK
  ___ACTLOG_END_PS();
#endif
}


___HIDDEN void scan_movable_objs_to_scan
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET

  /*

    SITUATION #1: scanning a complete chunk

     chunk 1  chunk 2   chunk 3   incomplete chunk
    +-------+---------+---------+------------------+-----
    |L      |L        |L        |L                 |
    +-------+---------+---------+------------------+-----
                 ^                                  ^
          scan_ptr                                  alloc_heap_ptr


    SITUATION #2: scanning the incomplete chunk

     chunk 1  chunk 2   chunk 3   incomplete chunk
    +-------+---------+---------+------------------+-----
    |L      |L        |L        |L                 |
    +-------+---------+---------+------------------+-----
                                         ^          ^
                                  scan_ptr          alloc_heap_ptr


    SITUATION #3: done scanning all movable objects

     chunk 1  chunk 2   chunk 3   incomplete chunk
    +-------+---------+---------+------------------+-----
    |L      |L        |L        |L                 |
    +-------+---------+---------+------------------+-----
                                                    ^
                                            scan_ptr alloc_heap_ptr

     L = link to next chunk tagged with ___FORW

   */

  ___WORD *ptr = scan_ptr;
  ___VOLATILE ___WORD *hcsh;

  while (ptr != alloc_heap_ptr) /* SITUATION #1 or #2 ? */
    {
      ___WORD head;
      while (!___TESTTYPE(head = *ptr, ___FORW)) /* not end of complete chunk? */
        {
          scan_and_advance(ptr, head); /* note: this advances ptr */
          if (ptr == alloc_heap_ptr) /* end of incomplete chunk? */
            {
              /* SITUATION #3, done scanning all movable objects */
              scan_ptr = ptr;
              return;
            }
        }

      scan_ptr = ptr; /* remember where scan ended */

      /*
       * SITUATION #1, at end of complete chunk.
       */

#ifndef ___SINGLE_THREADED_VMS
      ___SPINLOCK_LOCK(heap_chunks_to_scan_lock);
#endif

      while ((hcsh=heap_chunks_to_scan_head) != heap_chunks_to_scan_tail)
        {
          /*
           * Get the next complete heap chunk from heap chunk FIFO and
           * scan it.
           */

          ptr = ___UNTAG_AS(*hcsh, ___FORW);

          heap_chunks_to_scan_head = ptr;

          ___SHARED_MEMORY_BARRIER(); /* share heap_chunks_to_scan_head */

#ifndef ___SINGLE_THREADED_VMS
          ___SPINLOCK_UNLOCK(heap_chunks_to_scan_lock);
#endif

          scan_complete_heap_chunk (___PSP ptr+1);

#ifndef ___SINGLE_THREADED_VMS
          ___SPINLOCK_LOCK(heap_chunks_to_scan_lock);
#endif
        }

#ifndef ___SINGLE_THREADED_VMS
      ___SPINLOCK_UNLOCK(heap_chunks_to_scan_lock);
#endif

      /*
       * Scan the incomplete heap chunk currently being created.
       */

      ptr = alloc_heap_chunk_start;

      scan_ptr = ptr;
    }
}


___HIDDEN void free_unmarked_still_objs
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___WORD *last = &still_objs;
  ___WORD *base = ___CAST(___WORD*,*last);
  ___SIZE_TS live_words_still = 0;

  while (base != 0)
    {
      ___WORD link = base[___STILL_LINK];
      if (base[___STILL_MARK] == -1)
        {
          ___WORD head = base[___STILL_BODY-1];
          if (___HD_SUBTYPE(head) == ___sFOREIGN)
            ___release_foreign
              (___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY, ___tSUBTYPED));
          free_mem_aligned_heap (base);
        }
      else
        {
          live_words_still += base[___STILL_LENGTH];
          *last = ___CAST(___WORD,base);
          last = base + ___STILL_LINK;
        }
      base = ___CAST(___WORD*,link);
    }

  *last = 0;

  words_still_objs = live_words_still;
  words_still_objs_deferred = 0;

  /*
   * In principle the occupied_words_still could be updated here but
   * this would require acquiring a lock, so instead the
   * occupied_words_still will be recomputed from all of the
   * processor's words_still_objs when computing the space occupied by
   * live objects prior to resizing the heap.
   */
}


___HIDDEN void free_still_objs
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___WORD *base = ___CAST(___WORD*,still_objs);

  still_objs = 0;

  while (base != 0)
    {
      ___WORD link = base[___STILL_LINK];
      ___WORD head = base[___STILL_BODY-1];
      if (___HD_SUBTYPE(head) == ___sFOREIGN)
        ___release_foreign
          (___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY, ___tSUBTYPED));
      free_mem_aligned_heap (base);
      base = ___CAST(___WORD*,link);
    }
}


___HIDDEN ___SIZE_TS max_target_heap_space_in_recent_history
    ___P((___virtual_machine_state ___vms),
         (___vms)
___virtual_machine_state ___vms;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var

  ___SIZE_TS max_target_heap_space = 0;

#if ___TARGET_HEAP_SPACE_HIST_LENGTH > 0

  int i;

  for (i=0; i<___TARGET_HEAP_SPACE_HIST_LENGTH; i++)
    if (target_heap_space_hist[i] > max_target_heap_space)
      max_target_heap_space = target_heap_space_hist[i];

#endif

  return max_target_heap_space;

#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}


___HIDDEN void add_to_target_heap_space_history
    ___P((___virtual_machine_state ___vms,
          ___SIZE_TS target_heap_space),
         (___vms,
          target_heap_space)
___virtual_machine_state ___vms;
___SIZE_TS target_heap_space;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var

#if ___TARGET_HEAP_SPACE_HIST_LENGTH > 0

  target_heap_space_hist_last =
    (target_heap_space_hist_last+1) % ___TARGET_HEAP_SPACE_HIST_LENGTH;

  target_heap_space_hist[target_heap_space_hist_last] = target_heap_space;

#endif

#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}


___HIDDEN ___SIZE_TS adjust_heap
   ___P((___SIZE_TS live),
        (live)
___SIZE_TS live;)
{
  ___SIZE_TS target_heap_space = live;

  if (___GSTATE->setup_params.adjust_heap_hook != 0)
    target_heap_space = ___GSTATE->setup_params.adjust_heap_hook (live);
  else if (___GSTATE->setup_params.live_percent < 100)
    target_heap_space = live / ___GSTATE->setup_params.live_percent * 100;

  SET_MAX(target_heap_space,
          ___CAST(___SIZE_TS,(___GSTATE->setup_params.min_heap >> ___LWS)));

  return target_heap_space;
}


___HIDDEN void prepare_mem_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SIZE_TS avail;
  ___SIZE_TS stack_avail;
  ___SIZE_TS stack_left_before_fudge;
  ___SIZE_TS heap_avail;
  ___SIZE_TS heap_left_before_fudge;

#ifdef ___CALL_GC_FREQUENTLY
  avail = 0;
  ___ps->mem.gc_calls_to_punt_ = 2000;
#else
  avail = compute_free_heap_space_approximately()/2;
  SET_MAX(avail,0);
#endif

  stack_avail = avail/2;
  stack_left_before_fudge = (alloc_stack_ptr - alloc_stack_limit)
                            - ___MSECTION_FUDGE;

  ___ps->fp = alloc_stack_ptr;
  ___ps->stack_limit = alloc_stack_ptr
                       - ((stack_avail < stack_left_before_fudge)
                          ? stack_avail
                          : stack_left_before_fudge);

  heap_avail = avail - stack_avail;
  heap_left_before_fudge = (alloc_heap_limit - alloc_heap_ptr)
                           - ___MSECTION_FUDGE;

  ___ps->hp = alloc_heap_ptr;
  ___ps->heap_limit = alloc_heap_ptr
                      + ((heap_avail < heap_left_before_fudge)
                         ? heap_avail
                         : heap_left_before_fudge);

  /* set stack overflow and interrupt detection limit */

  ___refresh_interrupts_pstate (___ps);

#ifdef ENABLE_CONSISTENCY_CHECKS
  if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1)
    {
      ___WORD *end = ___ps->stack_limit;
      ___WORD *start = end - ___MSECTION_FUDGE;
      if (end > alloc_stack_ptr)
        end = alloc_stack_ptr;
      zap_section (start, end);
      if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) == 3)
        {
          ___printf ("heap_size          = %d\n", heap_size);
          ___printf ("avail              = %d\n", avail);
          ___printf ("stack_avail        = %d\n", stack_avail);
          ___printf ("heap_avail         = %d\n", heap_avail);
          ___printf ("stack_msection     = %p\n", stack_msection);
          ___printf ("heap_msection      = %p\n", heap_msection);
          ___printf ("___ps->stack_start = %p\n", ___ps->stack_start);
          ___printf ("___ps->stack_break = %p\n", ___ps->stack_break);
          ___printf ("___ps->fp          = %p\n", ___ps->fp);
          ___printf ("alloc_stack_ptr    = %p\n", alloc_stack_ptr);
          ___printf ("___ps->stack_limit = %p\n", ___ps->stack_limit);
          ___printf ("alloc_stack_limit  = %p\n", alloc_stack_limit);
          ___printf ("alloc_heap_limit   = %p\n", alloc_heap_limit);
          ___printf ("___ps->heap_limit  = %p\n", ___ps->heap_limit);
          ___printf ("___ps->hp          = %p\n", ___ps->hp);
          ___printf ("alloc_heap_ptr     = %p\n", alloc_heap_ptr);
          ___printf ("alloc_heap_start   = %p\n", alloc_heap_start);
        }
    }
#endif
}


___SCMOBJ ___setup_mem_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___SCMOBJ err;

  /*
   * Setup processor's activity log.
   */

  if ((err = ___setup_actlog_pstate (___ps)) != ___FIX(___NO_ERR))
    return err;

  /*
   * Setup location of tospace.
   */

  tospace_offset = ___PSTATE_FROM_PROCESSOR_ID(0,___vms)->mem.tospace_offset_;

#ifndef ___SINGLE_THREADED_VMS
  ___SPINLOCK_INIT(heap_chunks_to_scan_lock);
#endif

  /*
   * Allocate processor's stack and heap.
   */

  msection_free_list = 0;

  words_prev_msections = 0;

  stack_msection = 0;
  alloc_stack_start = 0;
  alloc_stack_ptr = 0;

  heap_msection = 0;
  alloc_heap_start = 0;
  alloc_heap_ptr = 0;

  next_stack_msection (___ps); /* allocate one msection for stack */
  next_heap_msection (___ps);  /* allocate one msection for local heap */

  /* Setup list of still objects. */

  still_objs = 0;
  words_still_objs = 0;
  words_still_objs_deferred = 0;

  /* Keep track of bytes allocated */

  bytes_allocated_minus_occupied = 0.0;

  /*
   * Setup reference counted memory management.
   */

  setup_rc (___ps);

  /*
   * Create "first break frame" of initial top section.  This first
   * break frame has a null msection link because it is not created
   * due to a stack section overflow (this information is needed by
   * ___stack_overflow_undo_if_possible).
   */

  ___PTR_STORE_RELEASE(&___ps->stack_start, alloc_stack_start);
  alloc_stack_ptr = alloc_stack_start;

  ___FP_ADJFP(alloc_stack_ptr,___FIRST_BREAK_FRAME_SPACE)

  ___FP_SET_STK(alloc_stack_ptr,
                -___BREAK_FRAME_NEXT,
                ___END_OF_CONT_MARKER) /* no next frame */

  ___FORBID_STACK_OVERFLOW_UNDO(alloc_stack_ptr) /* not a stack section overflow */

  ___ps->stack_break = alloc_stack_ptr;

  /*
   * Setup will lists.
   */

  nonexecutable_wills = ___TAG(0,0); /* tagged empty list */
  executable_wills = ___TAG(0,___EXECUTABLE_WILL); /* tagged empty list */

#ifdef ___DEBUG_CTRL_FLOW_HISTORY

  {
    int i;
    ___ps->ctrl_flow_history_index = 0;
    for (i=___CTRL_FLOW_HISTORY_LENGTH-1; i>=0; i--)
      ___ps->ctrl_flow_history[i].line = 0;
  }

#endif

#ifdef ___DEBUG_STACK_LIMIT
  ___ps->poll_location.line = 0;
  ___ps->stack_limit_location.line = 0;
#endif

#ifdef ___DEBUG_HEAP_LIMIT
  ___ps->check_heap_location.line = 0;
  ___ps->heap_limit_location.line = 0;
#endif

#ifdef ___HEARTBEAT_USING_POLL_COUNTDOWN
  ___ps->heartbeat_interval = ___HEARTBEAT_USING_POLL_COUNTDOWN;
  ___ps->heartbeat_countdown = ___ps->heartbeat_interval;
#endif

  prepare_mem_pstate (___ps);

  return err;
}


___SCMOBJ ___setup_mem_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var

  ___SIZE_TS init_heap_size;
  int init_nb_sections;

#ifndef ___SINGLE_THREADED_VMS

  /*
   * Initialize spinlock for VM level memory allocation.
   */

  ___SPINLOCK_INIT(misc_mem_lock);
  ___SPINLOCK_INIT(alloc_mem_lock);

  /*
   * Initialize condition variable to determine end of scan at VM level.
   */

  ___MUTEX_INIT(scan_termination_mutex);
  ___CONDVAR_INIT(scan_termination_condvar);

#endif

#ifndef ___SINGLE_VM

  /* TODO: implement expansion of glos array when number of globals grows beyond 20000 */

  { int n = 20000;
    ___vms->glos = ___CAST(___SCMOBJ*,___ALLOC_MEM(n * sizeof (___SCMOBJ)));
    if (___vms->glos == 0)
      {
#ifndef ___SINGLE_THREADED_VMS
        ___CONDVAR_DESTROY(scan_termination_condvar);
        ___MUTEX_DESTROY(scan_termination_mutex);
        ___SPINLOCK_DESTROY(alloc_mem_lock);
        ___SPINLOCK_DESTROY(misc_mem_lock);
#endif
        return ___FIX(___HEAP_OVERFLOW_ERR);
      }
    while (--n>=0) { ___vms->glos[n] = ___UNB1; }
  }

#endif

  /*
   * It is important to initialize the_msections first so
   * that if the program terminates early the procedure
   * ___cleanup_mem_vmstate will not access dangling pointers.
   */

  the_msections = 0;

  /*
   * Setup location of tospace.
   */

  ___PSTATE_FROM_PROCESSOR_ID(0,___vms)->mem.tospace_offset_ = 0;

  /*
   * Set the overflow reserve so that there is 4 times the space for
   * the rest parameter handler to construct the rest parameter list
   * without having to call the garbage collector.
   */

  normal_overflow_reserve = ___DEFAULT_NORMAL_OVERFLOW_RESERVE;
  overflow_reserve = normal_overflow_reserve;

  /* Setup GC statistics */

  nb_gcs = 0.0;
  gc_user_time = 0.0;
  gc_sys_time = 0.0;
  gc_real_time = 0.0;

  latest_gc_real_time = 0.0;
  latest_gc_heap_size = ___CAST(___F64,heap_size) * ___WS;
  latest_gc_live = 0.0;
  latest_gc_movable = 0.0;
  latest_gc_still = 0.0;

  /* No custom msection allocator */

  custom_msection_alloc = 0;

  /* Allocate msections of VM */

  init_heap_size = ___GSTATE->setup_params.min_heap;

  if (___GSTATE->setup_params.max_heap > 0)
    SET_MIN(init_heap_size, ___GSTATE->setup_params.max_heap);

  init_nb_sections = compute_nb_msections_needed(init_heap_size >> ___LWS);

  SET_MAX(init_nb_sections,
          compute_nb_msections_min(___vms->processor_count));

  if (___GSTATE->setup_params.max_heap == 0 && ___vms->processor_count > 1)
    SET_MAX(init_nb_sections,
            compute_nb_msections_min(___vms->processor_count) +
            compute_nb_msections_needed(normal_overflow_reserve) +
            2 * ___vms->processor_count);

  adjust_msections (&the_msections, init_nb_sections);

  if (the_msections == 0 ||
      the_msections->nb_sections != init_nb_sections)
    return ___FIX(___HEAP_OVERFLOW_ERR);

  occupied_words_movable = 0;
  occupied_words_still = 0;

  nb_msections_assigned = 0;
  nb_msections_stacks   = 0;

#if ___TARGET_HEAP_SPACE_HIST_LENGTH > 0

  {
    int i;

    for (i=0; i<___TARGET_HEAP_SPACE_HIST_LENGTH; i++)
      target_heap_space_hist[i] = 0;

    target_heap_space_hist_last = 0;
  }

#endif

  heap_size = compute_heap_size();

  return ___FIX(___NO_ERR);

#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}


___SCMOBJ ___setup_mem ___PVOID
{
  if (___GSTATE->setup_params.min_heap == 0)
    {
      /*
       * Choose a reasonable minimum heap size.
       *
       * A fraction of the last level data cache size is probably good.
       */

      ___GSTATE->setup_params.min_heap = ___cpu_cache_size (0, 0) / 2;
    }

  SET_MAX(___GSTATE->setup_params.min_heap, ___DEFAULT_MIN_HEAP);

  if (___GSTATE->setup_params.live_percent <= 0 ||
      ___GSTATE->setup_params.live_percent > 100)
    {
      /*
       * Choose a reasonable minimum live percent.
       */

      ___GSTATE->setup_params.live_percent = ___DEFAULT_LIVE_PERCENT;
    }

  /*
   * Setup psections.
   */

#if !defined(___SINGLE_THREADED_VMS) || !defined(___SINGLE_VM)
  ___MUTEX_INIT(___GSTATE->mem.global_mem_lock);
#endif

  ___GSTATE->mem.psections = 0;
  ___GSTATE->mem.palloc_ptr = 0;

  /*
   * Create empty global variable list, symbol table and keyword
   * table.
   */

  ___glo_list_setup ();

  {
    ___SCMOBJ t = alloc_symkey_table_locked (___sSYMBOL, INIT_SYMBOL_TABLE_LENGTH);

    if (___FIXNUMP(t))
      return t;

    ___GSTATE->symbol_table = t;
  }

  {
    ___SCMOBJ t = alloc_symkey_table_locked (___sKEYWORD, INIT_KEYWORD_TABLE_LENGTH);

    if (___FIXNUMP(t))
      return t;

    ___GSTATE->keyword_table = t;
  }

  return ___FIX(___NO_ERR);
}


/*
 * Transfer all per-processor heap ownership lists and accounting from a
 * retiring processor `src_ps` to a surviving processor `dst_ps` (processor 0)
 * at the stop-the-world VM shrink barrier, BEFORE `OP_SET_PROCESSOR_COUNT`
 * releases surviving processors and BEFORE `src_ps` calls `___cleanup_mem_pstate`.
 *
 * Without this handoff, `___cleanup_mem_pstate(src_ps)` would free live
 * `still_objs_` (including `___sFOREIGN` OS devices referenced by surviving
 * ports) and live `rc_head_` blocks, and silently drop `nonexecutable_wills_` /
 * `executable_wills_` and `msection_free_list_`.
 */
void ___transfer_mem_pstate_on_shrink
   ___P((___processor_state dst_ps,
         ___processor_state src_ps),
        (dst_ps,
         src_ps)
___processor_state dst_ps;
___processor_state src_ps;)
{
  if (dst_ps == NULL || src_ps == NULL || dst_ps == src_ps)
    return;

  /* 1. Splice still_objs_ list and still-word accounting onto dst_ps. */
  if (src_ps->mem.still_objs_ != 0)
    {
      ___WORD *base = ___CAST(___WORD*, src_ps->mem.still_objs_);
      while (base[___STILL_LINK] != 0)
        base = ___CAST(___WORD*, base[___STILL_LINK]);
      base[___STILL_LINK] = dst_ps->mem.still_objs_;
      dst_ps->mem.still_objs_ = src_ps->mem.still_objs_;
      src_ps->mem.still_objs_ = 0;
    }
  dst_ps->mem.words_still_objs_ += src_ps->mem.words_still_objs_;
  src_ps->mem.words_still_objs_ = 0;
  dst_ps->mem.words_still_objs_deferred_ += src_ps->mem.words_still_objs_deferred_;
  src_ps->mem.words_still_objs_deferred_ = 0;

  /* 2. Splice reference-counted rc_head_ circular doubly-linked list onto dst_ps. */
  GLOBAL_MEM_LOCK();
  if (src_ps->mem.rc_head_.next != &src_ps->mem.rc_head_)
    {
      ___rc_header *first = src_ps->mem.rc_head_.next;
      ___rc_header *last = src_ps->mem.rc_head_.prev;
      ___rc_header *dst_next = dst_ps->mem.rc_head_.next;

      dst_ps->mem.rc_head_.next = first;
      first->prev = &dst_ps->mem.rc_head_;
      last->next = dst_next;
      dst_next->prev = last;

      src_ps->mem.rc_head_.next = &src_ps->mem.rc_head_;
      src_ps->mem.rc_head_.prev = &src_ps->mem.rc_head_;
    }
  GLOBAL_MEM_UNLOCK();

  /* 3. Splice nonexecutable_wills_ list onto dst_ps (preserving 0 tag). */
  if (___UNTAG(src_ps->mem.nonexecutable_wills_) != 0)
    {
      ___WORD curr = src_ps->mem.nonexecutable_wills_;
      ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(curr));
      while (___UNTAG(___WILL_NEXT_FIELD(will)) != 0)
        {
          curr = ___WILL_NEXT_FIELD(will);
          will = ___SUBTYPED_FROM_START(___UNTAG(curr));
        }
      ___WILL_NEXT_FIELD(will) = dst_ps->mem.nonexecutable_wills_;
      dst_ps->mem.nonexecutable_wills_ = src_ps->mem.nonexecutable_wills_;
      src_ps->mem.nonexecutable_wills_ = ___TAG(0, 0);
    }

  /* 4. Splice executable_wills_ list onto dst_ps (preserving ___EXECUTABLE_WILL tag). */
  if (___UNTAG(src_ps->mem.executable_wills_) != 0)
    {
      ___WORD curr = src_ps->mem.executable_wills_;
      ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(curr));
      while (___UNTAG(___WILL_NEXT_FIELD(will)) != 0)
        {
          curr = ___WILL_NEXT_FIELD(will);
          will = ___SUBTYPED_FROM_START(___UNTAG(curr));
        }
      ___WILL_NEXT_FIELD(will) = dst_ps->mem.executable_wills_;
      dst_ps->mem.executable_wills_ = src_ps->mem.executable_wills_;
      src_ps->mem.executable_wills_ = ___TAG(0, ___EXECUTABLE_WILL);
    }

  /* 5. Splice msection_free_list_ and movable allocation accounting onto dst_ps. */
  if (src_ps->mem.msection_free_list_ != NULL)
    {
      ___msection *ms = src_ps->mem.msection_free_list_;
      while (ms->base[0] != 0)
        ms = ___CAST(___msection*, ms->base[0]);
      ms->base[0] = ___CAST(___WORD, dst_ps->mem.msection_free_list_);
      dst_ps->mem.msection_free_list_ = src_ps->mem.msection_free_list_;
      src_ps->mem.msection_free_list_ = NULL;
    }

  if (src_ps->mem.alloc_heap_ptr_ > src_ps->mem.alloc_heap_start_)
    dst_ps->mem.words_prev_msections_ +=
      ___CAST(___SIZE_TS, src_ps->mem.alloc_heap_ptr_ - src_ps->mem.alloc_heap_start_);
  if (src_ps->mem.alloc_stack_start_ > src_ps->mem.alloc_stack_ptr_)
    dst_ps->mem.words_prev_msections_ +=
      ___CAST(___SIZE_TS, src_ps->mem.alloc_stack_start_ - src_ps->mem.alloc_stack_ptr_);
  dst_ps->mem.words_prev_msections_ += src_ps->mem.words_prev_msections_;
  src_ps->mem.words_prev_msections_ = 0;
  src_ps->mem.alloc_heap_ptr_ = src_ps->mem.alloc_heap_start_;
  src_ps->mem.alloc_stack_ptr_ = src_ps->mem.alloc_stack_start_;

  dst_ps->mem.bytes_allocated_minus_occupied_ += src_ps->mem.bytes_allocated_minus_occupied_;
  src_ps->mem.bytes_allocated_minus_occupied_ = 0.0;
}


void ___cleanup_mem_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  free_still_objs (___ps);
  cleanup_rc (___ps);
}


void ___cleanup_mem_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var

#ifndef ___SINGLE_THREADED_VMS

  /*
   * Destroy spinlock for VM level memory allocation.
   */

  ___SPINLOCK_DESTROY(misc_mem_lock);
  ___SPINLOCK_DESTROY(alloc_mem_lock);

  /*
   * Destroy condition variable to determine end of scan at VM level.
   */

  ___CONDVAR_DESTROY(scan_termination_condvar);
  ___MUTEX_DESTROY(scan_termination_mutex);

#endif

  {
    int i;

    for (i = 0; i < ___vms->processor_count; i++)
      ___cleanup_mem_pstate (___PSTATE_FROM_PROCESSOR_ID(i,___vms));
  }

  free_msections (&the_msections);

#ifndef ___SINGLE_VM

  if (___vms->glos != 0)
    {
      ___FREE_MEM(___vms->glos);
      ___vms->glos = 0;
    }

#endif

#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}


void ___cleanup_mem ___PVOID
{
  free_psections ();
#if !defined(___SINGLE_THREADED_VMS) || !defined(___SINGLE_VM)
  ___MUTEX_DESTROY(___GSTATE->mem.global_mem_lock);
#endif
}


