/* File: "_os_dyn/mir-bridge.inc" */

/*
 * Lock-free ABI bridge between Production Gambit hosts (preserve_none /
 * musttail) and standard-C-ABI MIR-JIT dynamic clusters.
 *
 * When ___SUPPORT_LABEL_VALUES is active (all GCC/Clang builds), Direct-MIR
 * modules never use computed-goto host_label tables (mod.flags == 0) and
 * setup_module consolidates INTRO name+info into ___LABEL_INFO, leaving the
 * label's host_label word free on every INTRO, RETURN, and non-fixed PROC
 * label.  ___mir_register_module_labels stamps each label's MIR cluster
 * function pointer directly into host_label; fixed-arity PROC labels retain
 * ___mir_preserve_none_bridge for C-side ___LABEL_FIXED_HOST_GET and read
 * their owning cluster pointer from their immediately preceding INTRO label
 * (___FIXED_ENTRY_PC(pc)) on the same cache line.  This eliminates TLS
 * lookups, hash tables, and binary range searches from the bridge hot loop.
 *
 * On builds without ___SUPPORT_LABEL_VALUES, the bridge falls back to a
 * lock-free sorted PC-range table with a per-thread PC cache.
 */

#if defined(USE_dlopen) && ___WORD_WIDTH == 64

typedef struct ___gmir_mod_wrapper
  {
    ___module_struct mod;
    void **mir_hosts;
    ___WORD *cluster_spans;
    void *mod_handle;
    int indexed_lazy;
    struct ___gmir_mod_wrapper *next;
  } ___gmir_mod_wrapper;

___HIDDEN ___gmir_mod_wrapper *gmir_wrappers_head = 0;

#if ___GMIR_USE_BRIDGE

#ifdef ___SUPPORT_LABEL_VALUES

___HIDDEN void gmir_lazy_compile_trampoline (___processor_state ___ps);
___HIDDEN void gmir_lazy_register_locked (___gmir_mod_wrapper *w);
___HIDDEN void gmir_lazy_cleanup_locked ___PVOID;

___HIDDEN void ___HOST_ABI ___mir_preserve_none_bridge
   ___P((___HOST_PROC_PARAMS_ANSI),
        (___HOST_PROC_PARAMS_ID)
___HOST_PROC_PARAMS_KR)
{
  ___V_PC
  ___HOST_PROC_PARAMS_CB
  ___host next_host;
  for (;;)
    {
      ___SCMOBJ pc = ___ps->pc;
#if defined(__GNUC__) || defined(__clang__)
      void *h = ___CAST_VOIDPTR(__atomic_load_n (&___LABEL_HOST_LABEL_GET(pc), __ATOMIC_ACQUIRE));
      if (h == (void *)___mir_preserve_none_bridge)
        h = ___CAST_VOIDPTR(__atomic_load_n (&___LABEL_HOST_LABEL_GET(___FIXED_ENTRY_PC(pc)), __ATOMIC_ACQUIRE));
#else
      void *h = ___CAST_VOIDPTR(___LABEL_HOST_LABEL_GET(pc));
      if (h == (void *)___mir_preserve_none_bridge)
        h = ___CAST_VOIDPTR(___LABEL_HOST_LABEL_GET(___FIXED_ENTRY_PC(pc)));
#endif
      ((void (*) (___processor_state))h) (___ps);
      next_host = ___LABEL_HOST_GET(___ps->pc);
      if (next_host != ___mir_preserve_none_bridge)
        break;
    }
  ___R_PC
  ___HOST_PROC_PARAMS_R
#ifdef ___USE_PROPER_TAIL_CALL_EXCLUSIVELY_TO_EXIT_HOST
  ___TAIL_CALL_VOID(next_host(___HOST_PROC_PARAMS_ID));
#endif
}

#else /* !___SUPPORT_LABEL_VALUES */

typedef struct ___gmir_range_entry
  {
    ___UWORD lo;
    ___UWORD hi;
    void **hosts;
  } ___gmir_range_entry;

typedef struct ___gmir_range_table
  {
    struct ___gmir_range_table *retired_next;
    size_t count;
    ___gmir_range_entry entries[1];
  } ___gmir_range_table;

___HIDDEN ___gmir_range_table *volatile gmir_ranges_cur = 0;
___HIDDEN ___gmir_range_table *gmir_ranges_retired = 0;

___HIDDEN void (*gmir_lookup_host_slow (___UWORD upc)) (___processor_state)
{
#if defined(__GNUC__) || defined(__clang__)
  ___gmir_range_table *tbl = __atomic_load_n (&gmir_ranges_cur, __ATOMIC_ACQUIRE);
#else
  ___gmir_range_table *tbl = gmir_ranges_cur;
#endif
  if (tbl != 0)
    {
      size_t lo = 0;
      size_t hi = tbl->count;
      while (lo < hi)
        {
          size_t mid = lo + ((hi - lo) >> 1);
          ___gmir_range_entry *e = &tbl->entries[mid];
          if (upc < e->lo)
            hi = mid;
          else if (upc >= e->hi)
            lo = mid + 1;
          else
            return (void (*)(___processor_state))
              e->hosts[(upc - e->lo) / (___LABEL_SIZE * ___WS)];
        }
    }
  return 0;
}

___HIDDEN void ___HOST_ABI ___mir_preserve_none_bridge
   ___P((___HOST_PROC_PARAMS_ANSI),
        (___HOST_PROC_PARAMS_ID)
___HOST_PROC_PARAMS_KR)
{
  ___V_PC
  ___HOST_PROC_PARAMS_CB
  ___host next_host = 0;
  for (;;)
    {
      void (*fn) (___processor_state) = gmir_lookup_host_slow ((___UWORD)(___ps->pc));
      if (___EXPECT_FALSE(fn == 0))
        {
          next_host = ___LABEL_HOST_GET(___ps->pc);
          break;
        }
      fn (___ps);
      next_host = ___LABEL_HOST_GET(___ps->pc);
      if (next_host != ___mir_preserve_none_bridge)
        break;
    }
  ___R_PC
  ___HOST_PROC_PARAMS_R
#ifdef ___USE_PROPER_TAIL_CALL_EXCLUSIVELY_TO_EXIT_HOST
  ___TAIL_CALL_VOID(next_host(___HOST_PROC_PARAMS_ID));
#endif
}

#endif /* ___SUPPORT_LABEL_VALUES */

#endif /* ___GMIR_USE_BRIDGE */

___HIDDEN void gmir_bridge_cleanup_locked ___PVOID
{
  ___gmir_mod_wrapper *w;

#if ___GMIR_USE_BRIDGE && !defined(___SUPPORT_LABEL_VALUES)
  {
    ___gmir_range_table *t;
#if defined(__GNUC__) || defined(__clang__)
    t = __atomic_load_n (&gmir_ranges_cur, __ATOMIC_ACQUIRE);
    __atomic_store_n (&gmir_ranges_cur, (___gmir_range_table *)0, __ATOMIC_RELEASE);
#else
    t = gmir_ranges_cur;
    gmir_ranges_cur = 0;
#endif
    if (t != 0)
      ___FREE_MEM(t);

    t = gmir_ranges_retired;
    while (t != 0)
      {
        ___gmir_range_table *next = t->retired_next;
        ___FREE_MEM(t);
        t = next;
      }
    gmir_ranges_retired = 0;
  }
#endif

#if ___GMIR_USE_BRIDGE && defined(___SUPPORT_LABEL_VALUES)
  gmir_lazy_cleanup_locked ();
#endif

  w = gmir_wrappers_head;
  while (w != 0)
    {
      ___gmir_mod_wrapper *next = w->next;
      ___FREE_MEM(w);
      w = next;
    }
  gmir_wrappers_head = 0;
}

#endif /* USE_dlopen && ___WORD_WIDTH == 64 */


void ___mir_register_module_labels
   ___P((___module_struct *module),
        (module)
___module_struct *module;)
{
#if defined(USE_dlopen) && ___WORD_WIDTH == 64 && ___GMIR_USE_BRIDGE
  ___gmir_mod_wrapper *w;

  if (gmir_wrappers_head == 0 || module == 0 || module->lp == 0 || module->lblcount <= 0)
    return;

  GMIR_LOCK ();
  for (w = gmir_wrappers_head; w != 0; w = w->next)
    if (&w->mod == module)
      break;

  if (w != 0 && (w->mir_hosts != 0 || (w->indexed_lazy && w->cluster_spans != 0)))
    {
#ifdef ___SUPPORT_LABEL_VALUES
      int i;
      ___label_struct *ltbl = module->lbltbl;
      if (w->indexed_lazy && w->cluster_spans != 0)
        {
          for (i = 0; i < module->lblcount; i++)
            {
              ___SCMOBJ lbl = ___SUBTYPED_FROM_BODY(&ltbl[i].entry_or_descr);
              if (___TESTHEADERTAG(___SUBTYPED_HEADER(lbl), ___sVECTOR) ||
                  ___CAST_VOIDPTR(___LABEL_HOST_LABEL_GET(lbl)) != (void *)___mir_preserve_none_bridge)
                ___LABEL_HOST_LABEL_SET(lbl,
                                        ___CAST_VOIDPTR_TO_FAKEVOIDPTR((void *)gmir_lazy_compile_trampoline));
            }
          gmir_lazy_register_locked (w);
        }
      else
        {
          for (i = 0; i < module->lblcount; i++)
            {
              ___SCMOBJ lbl = ___SUBTYPED_FROM_BODY(&ltbl[i].entry_or_descr);
              if (___TESTHEADERTAG(___SUBTYPED_HEADER(lbl), ___sVECTOR) ||
                  ___CAST_VOIDPTR(___LABEL_HOST_LABEL_GET(lbl)) != (void *)___mir_preserve_none_bridge)
                ___LABEL_HOST_LABEL_SET(lbl,
                                        ___CAST_VOIDPTR_TO_FAKEVOIDPTR(w->mir_hosts[i]));
            }
        }
#else
      ___UWORD lo = (___UWORD)(*module->lp);
      ___UWORD hi = lo + (___UWORD)module->lblcount * (___LABEL_SIZE * ___WS);
      ___gmir_range_table *old_tbl = gmir_ranges_cur;
      size_t old_n = old_tbl != 0 ? old_tbl->count : 0;
      size_t new_n = old_n + 1;
      ___gmir_range_table *new_tbl = (___gmir_range_table *)___ALLOC_MEM(
        sizeof (___gmir_range_table) + (new_n > 1 ? (new_n - 1) * sizeof (___gmir_range_entry) : 0));

      if (new_tbl != 0)
        {
          size_t i = 0;
          size_t j = 0;
          int inserted = 0;
          new_tbl->retired_next = 0;
          new_tbl->count = new_n;
          while (i < old_n)
            {
              if (!inserted && lo < old_tbl->entries[i].lo)
                {
                  new_tbl->entries[j].lo = lo;
                  new_tbl->entries[j].hi = hi;
                  new_tbl->entries[j].hosts = w->mir_hosts;
                  j++;
                  inserted = 1;
                }
              new_tbl->entries[j++] = old_tbl->entries[i++];
            }
          if (!inserted)
            {
              new_tbl->entries[j].lo = lo;
              new_tbl->entries[j].hi = hi;
              new_tbl->entries[j].hosts = w->mir_hosts;
            }
#if defined(__GNUC__) || defined(__clang__)
          __atomic_store_n (&gmir_ranges_cur, new_tbl, __ATOMIC_RELEASE);
#else
          gmir_ranges_cur = new_tbl;
#endif
          if (old_tbl != 0)
            {
              old_tbl->retired_next = gmir_ranges_retired;
              gmir_ranges_retired = old_tbl;
            }
        }
#endif
    }
  GMIR_UNLOCK ();
#else
  (void)module;
#endif
}

#if ___WORD_WIDTH == 64

___SCMOBJ ___mir_vector_cas
   ___P((___processor_state ___ps,
         ___SCMOBJ v,
         ___SCMOBJ i,
         ___SCMOBJ val,
         ___SCMOBJ oldval),
        (___ps, v, i, val, oldval)
___processor_state ___ps;
___SCMOBJ v;
___SCMOBJ i;
___SCMOBJ val;
___SCMOBJ oldval;)
{
#if ___GENERATIONAL_GC
  return ___gc_slot_cas_barrier(___ps,
                                v,
                                ___FXINDX_WORD(___BODY_AS(v, ___tVECTOR), i),
                                val,
                                oldval,
                                ___gc_store_barrier_trap);
#else
  (void)___ps;
  return ___COMPARE_AND_SWAP_WORD(___FXINDX_WORD(___BODY_AS(v, ___tVECTOR), i),
                                  oldval,
                                  val);
#endif
}

___SCMOBJ ___mir_processor
   ___P((___processor_state ___ps,
         ___SCMOBJ id),
        (___ps, id)
___processor_state ___ps;
___SCMOBJ id;)
{
  return ___PROCESSOR_SCMOBJ(___PSTATE_FROM_PROCESSOR_ID(___INT(id),
                                                         ___VMSTATE_FROM_PSTATE(___ps)));
}

void ___mir_primitive_lock
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___SCMOBJ next,
         ___SCMOBJ current),
        (___ps, obj, next, current)
___processor_state ___ps;
___SCMOBJ obj;
___SCMOBJ next;
___SCMOBJ current;)
{
  (void)___ps;
  (void)obj;
  (void)next;
  (void)current;
  ___PRIMITIVELOCK(obj, next, current)
}

void ___mir_primitive_unlock
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___SCMOBJ next,
         ___SCMOBJ current),
        (___ps, obj, next, current)
___processor_state ___ps;
___SCMOBJ obj;
___SCMOBJ next;
___SCMOBJ current;)
{
  (void)___ps;
  (void)obj;
  (void)next;
  (void)current;
  ___PRIMITIVEUNLOCK(obj, next, current)
}

#endif /* ___WORD_WIDTH == 64 */
