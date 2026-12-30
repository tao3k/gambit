/* File: "_os_dyn/mir-bridge.inc" */

/*
 * Lock-free PC-range lookup and preserve_none / musttail ABI bridge between
 * Production Gambit hosts and standard-C-ABI MIR-JIT dynamic clusters.
 */

#if defined(USE_dlopen) && ___WORD_WIDTH == 64

typedef struct ___gmir_mod_wrapper
  {
    ___module_struct mod;
    void **mir_hosts;
    struct ___gmir_mod_wrapper *next;
  } ___gmir_mod_wrapper;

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

___HIDDEN ___gmir_mod_wrapper *gmir_wrappers_head = 0;
___HIDDEN ___gmir_range_table *volatile gmir_ranges_cur = 0;
___HIDDEN ___gmir_range_table *gmir_ranges_retired = 0;
___HIDDEN volatile ___UWORD gmir_ranges_epoch = 1;

#if ___GMIR_USE_BRIDGE

___HIDDEN void (*gmir_lookup_host (___WORD pc)) (___processor_state)
{
  ___UWORD upc = (___UWORD)pc;
#ifdef ___THREAD_LOCAL_STORAGE_CLASS
  static ___THREAD_LOCAL_STORAGE_CLASS ___UWORD mru_epoch = 0;
  static ___THREAD_LOCAL_STORAGE_CLASS ___UWORD mru_lo = 0;
  static ___THREAD_LOCAL_STORAGE_CLASS ___UWORD mru_hi = 0;
  static ___THREAD_LOCAL_STORAGE_CLASS void **mru_hosts = 0;
  ___UWORD cur_epoch = gmir_ranges_epoch;

  if (___EXPECT_TRUE(mru_epoch == cur_epoch && upc >= mru_lo && upc < mru_hi))
    return (void (*)(___processor_state))
      mru_hosts[(upc - mru_lo) / (___LABEL_SIZE * ___WS)];
#endif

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
              {
#ifdef ___THREAD_LOCAL_STORAGE_CLASS
                mru_epoch = cur_epoch;
                mru_lo = e->lo;
                mru_hi = e->hi;
                mru_hosts = e->hosts;
#endif
                return (void (*)(___processor_state))
                  e->hosts[(upc - e->lo) / (___LABEL_SIZE * ___WS)];
              }
          }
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
  for (;;)
    {
      void (*fn) (___processor_state) = gmir_lookup_host (___ps->pc);
      if (___EXPECT_FALSE(fn == 0))
        break;
      fn (___ps);
      if (___LABEL_HOST_GET(___ps->pc) != ___mir_preserve_none_bridge)
        break;
    }
  ___R_PC
  ___HOST_PROC_PARAMS_R
#ifdef ___USE_PROPER_TAIL_CALL_EXCLUSIVELY_TO_EXIT_HOST
  ___TAIL_CALL_VOID(___LABEL_HOST_GET(___pc)(___HOST_PROC_PARAMS_ID));
#endif
}

#endif /* ___GMIR_USE_BRIDGE */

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

  if (w != 0 && w->mir_hosts != 0)
    {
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
