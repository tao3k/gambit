#line 4689 ___MEM_SOURCE_FILE
___HIDDEN void mark_registers(___collector_worker *work, ___execution_context *source)
{

#ifdef ENABLE_CONSISTENCY_CHECKS
  if (work != 0) reference_location = IN_REGISTER;
#endif

  mark_array (work, source->r, sizeof(source->r)/sizeof(*source->r));
}


___HIDDEN void mark_saved(___collector_worker *work, ___execution_context *source)
{

#ifdef ENABLE_CONSISTENCY_CHECKS
  if (work != 0) reference_location = IN_SAVED;
#endif

  mark_array (work, source->saved, sizeof(source->saved)/sizeof(*source->saved));
}


___HIDDEN void mark_type_cache(___collector_worker *work, ___execution_context *source)
{

#ifdef ENABLE_CONSISTENCY_CHECKS
  if (work != 0) reference_location = IN_TYPE_CACHE;
#endif

  mark_array (work, source->type_cache, sizeof(source->type_cache)/sizeof(*source->type_cache));
}


#line 6503 ___MEM_SOURCE_FILE
___HIDDEN void mark_mounted_tc_window(___collector_worker *work, ___execution_context *source)
{
  ___SCMOBJ proc = ___SUBTYPED_FROM_START(___ALIGNUP(source->processor_scmobj, ___WS));
  ___SCMOBJ thr = ___BODY0_AS(proc, ___tSUBTYPED)[___PROCESSOR_CURRENT_THREAD];
  ___WORD *thr_body;
  ___SCMOBJ tc;
  ___WORD *tc_body;
  ___SCMOBJ slots;
  ___SCMOBJ sp_obj;
  ___WORD sp;
  ___SIZE_TS nwords, slen;
  int readonly = (work != 0 && work->census != 0);

  if (!___TESTTYPE(thr, ___tSTRUCTURE)) return;
  thr_body = ___BODY0_AS(thr, ___tSUBTYPED);
  if (___HD_WORDS(___WORD_LOAD_RELAXED(&thr_body[-1])) <= ___THREAD_CONTROL_STATE) return;
  if (readonly)
    {
      tc = thr_body[___THREAD_CONTROL_STATE];
      if (!___MEM_ALLOCATED(tc)) return;
      mark_array(work, &tc, 1);
    }
  else
    {
      mark_array(work, &thr_body[___THREAD_CONTROL_STATE], 1);
      tc = thr_body[___THREAD_CONTROL_STATE];
    }
  if (!___TESTTYPE(tc, ___tSTRUCTURE)) return;
  tc_body = ___BODY0_AS(tc, ___tSUBTYPED);
  if (___HD_WORDS(___WORD_LOAD_RELAXED(&tc_body[-1])) < ___TC_STATE_MIN_WORDS) return;
  sp_obj = tc_body[___TC_WIN_SP_FIELD];
  if (!___FIXNUMP(sp_obj)) return;
  sp = ___INT(sp_obj);
  if (sp <= 0) return;
  if (readonly)
    {
      slots = tc_body[___TC_WIN_SLOTS_FIELD];
      if (!___MEM_ALLOCATED(slots)) return;
      mark_array(work, &slots, 1);
    }
  else
    {
      mark_array(work, &tc_body[___TC_WIN_SLOTS_FIELD], 1);
      slots = tc_body[___TC_WIN_SLOTS_FIELD];
    }
  if (!___TESTTYPE(slots, ___tVECTOR)) return;
  slen = ___HD_WORDS(___WORD_LOAD_RELAXED(&___BODY0(slots)[-1]));
  nwords = ___CAST(___SIZE_TS, sp) * ___TC_WIN_FRAME_STRIDE;
  if (nwords > slen) nwords = slen;
  mark_array(work, ___BODY0_AS(slots, ___tVECTOR), nwords);
}

___HIDDEN void mark_processor_scmobj(___collector_worker *work, ___execution_context *source)
{

#ifdef ENABLE_CONSISTENCY_CHECKS
  if (work != 0) reference_location = IN_PROCESSOR_SCMOBJ;
#endif

  mark_array (work,
              ___BODY0_AS(___SUBTYPED_FROM_START(___ALIGNUP(source->processor_scmobj,___WS)),___tSUBTYPED),
              ___PROCESSOR_SIZE);
  mark_mounted_tc_window(work, source);
}


/* One bank task covers the existing disjoint register/saved/cache/processor
 * ranges. Never treat pc, fp/hp or padding as Scheme root words. */
___BOOL ___root_task_scan_bank(___root_task *task, ___processor_state executor,
                              ___UWORD epoch)
{
  ___processor_state ___ps=executor;
  ___execution_context *source;
  if (!root_bank_task(task,executor) ||
      !root_task_matches(task,___ROOT_BANK,executor,epoch) ||
      task->state != ___ROOT_CLAIMED || task->scan_leases != 1) return 0;
  ___collector_worker *work=executor->collector;
  source=task->origin.source.bank;
  task->state=___ROOT_SCANNING;
  mark_registers (work, source);
  mark_saved (work, source);
  mark_type_cache (work, source);
  mark_processor_scmobj (work, source);
  task->state=___ROOT_SCANNED;
  return 1;
}


___HIDDEN void mark_vm_scmobj(___collector_worker *work, ___virtual_machine_state source)
{

#ifdef ENABLE_CONSISTENCY_CHECKS
  if (work != 0) reference_location = IN_VM_SCMOBJ;
#endif

  mark_array (work,
              ___BODY0_AS(___VM_SCMOBJ(source),___tSUBTYPED),
              ___VM_SIZE);
}


/* No callback or Scheme allocation is allowed between scan entry and return.
 * A failed/unknown scan cannot be acknowledged or reset as unstarted. */
___BOOL ___root_task_scan_vm(___root_task *task, ___processor_state executor,
                            ___UWORD epoch)
{
  ___processor_state ___ps=executor;
  if (!root_vm_task(task,executor) ||
      !root_task_matches(task,___ROOT_VM,executor,epoch) ||
      task->state != ___ROOT_CLAIMED || task->scan_leases != 1) return 0;
  task->state=___ROOT_SCANNING;
  mark_vm_scmobj (executor->collector, task->origin.source.vm);
  task->state=___ROOT_SCANNED;
  return 1;
}


/* Publish relocation to the actual canonical slot only when changed. The
 * source is stopped, but metadata readers use atomic words too; do not mix
 * atomic reads with racing plain collector writes. Skipping immediates and
 * immutable permanent objects avoids per-slot mark_array overhead and avoids
 * dirtying shared global-table cache lines across collector workers. */
___HIDDEN void flush_global_cell_batch(___collector_worker *work,
                                       ___SCMOBJ *vals,
                                       const ___SCMOBJ *orig,
                                       ___SCMOBJ **cells,
                                       int cnt,
                                       int writeback)
{
  int k;
  if (cnt <= 0) return;
  mark_array(work, vals, cnt);
  if (writeback)
    {
      for (k = 0; k < cnt; k++)
        if (vals[k] != orig[k])
          ___WORD_STORE_RELEASE(cells[k], vals[k]);
    }
}

___HIDDEN void mark_global_cell(___collector_worker *work, ___SCMOBJ *cell)
{
  ___SCMOBJ orig=___WORD_LOAD_ACQUIRE(cell);
  ___SCMOBJ value=orig;
  if (!___MEM_ALLOCATED(orig)) return;
#if !defined(ENABLE_CONSISTENCY_CHECKS) && !defined(___USE_HANDLES)
  if (work != 0 &&
      ___HD_TYP(___WORD_LOAD_RELAXED(___BODY0(orig) - 1)) == ___PERM)
    return;
#endif
  mark_array(work, &value, 1);
  if((work==0 || work->census==0) && value != orig)
    ___WORD_STORE_RELEASE(cell, value);
}

___HIDDEN void mark_global_variables
   ___P((___PSD const ___global_root_source *source),
        (___PSV source)
___PSDKR
const ___global_root_source *source;)
{
  ___PSGET
  ___collector_worker *work = ___ps->collector;
  const int writeback = (work == 0 || work->census == 0);
#ifdef ENABLE_CONSISTENCY_CHECKS
  if (work != 0) reference_location = IN_GLOBAL_VAR;
#endif
#ifdef ___SINGLE_VM
  {
    ___SCMOBJ vals[2 * ___WORD_WIDTH];
    ___SCMOBJ orig[2 * ___WORD_WIDTH];
    ___SCMOBJ *cells[2 * ___WORD_WIDTH];
    int cnt = 0;
    int lo = source->lo;
    while (lo < source->hi)
      {
        ___glo_sublist_struct *sl = &source->global->mem.glo_list.sublist[lo];
        ___glo_struct *glo = sl->head;
        while (glo != 0)
          {
            ___SCMOBJ v;
#ifdef ___DEBUG_GARBAGE_COLLECT_globals
            print_global_var_name (glo);
            ___printf ("\n");
#endif
            v = ___WORD_LOAD_ACQUIRE(&glo->val);
            if (___MEM_ALLOCATED(v))
              {
#if !defined(ENABLE_CONSISTENCY_CHECKS) && !defined(___USE_HANDLES)
                if (work == 0 ||
                    ___HD_TYP(___WORD_LOAD_RELAXED(___BODY0(v) - 1)) != ___PERM)
#endif
                  {
                    vals[cnt] = v;
                    orig[cnt] = v;
                    cells[cnt] = &glo->val;
                    cnt++;
                  }
              }
            if (___WORD_LOAD_ACQUIRE(&glo->primitive_set))
              {
                ___SCMOBJ pv = ___WORD_LOAD_ACQUIRE(&glo->primitive_value);
                if (___MEM_ALLOCATED(pv))
                  {
#if !defined(ENABLE_CONSISTENCY_CHECKS) && !defined(___USE_HANDLES)
                    if (work == 0 ||
                        ___HD_TYP(___WORD_LOAD_RELAXED(___BODY0(pv) - 1)) != ___PERM)
#endif
                      {
                        vals[cnt] = pv;
                        orig[cnt] = pv;
                        cells[cnt] = &glo->primitive_value;
                        cnt++;
                      }
                  }
              }
            else if (writeback &&
                     ___WORD_LOAD_ACQUIRE(&glo->primitive_value) != ___FAL)
              ___WORD_STORE_RELEASE(&glo->primitive_value, ___FAL);
            if (cnt >= (2 * ___WORD_WIDTH) - 2)
              {
                flush_global_cell_batch(work, vals, orig, cells, cnt, writeback);
                cnt = 0;
              }
            glo = glo->next;
          }
        lo++;
      }
    flush_global_cell_batch(work, vals, orig, cells, cnt, writeback);
  }
#else
  {
    int i, slot;
    ___global_slot_page *page = source->pages;
    ___SCMOBJ vals[2 * ___WORD_WIDTH];
    ___SCMOBJ orig[2 * ___WORD_WIDTH];
    ___SCMOBJ *cells[2 * ___WORD_WIDTH];
    for (i = source->lo; i < source->hi; i++, page = page->next)
      {
        ___UWORD flags = ___CAST(___UWORD, ___WORD_LOAD_ACQUIRE(&page->primitive_set));
        int cnt = 0;
        for (slot = 0; slot < ___WORD_WIDTH; slot++)
          {
            ___SCMOBJ v = ___WORD_LOAD_ACQUIRE(&page->ordinary[slot]);
            if (___MEM_ALLOCATED(v))
              {
#if !defined(ENABLE_CONSISTENCY_CHECKS) && !defined(___USE_HANDLES)
                if (work == 0 ||
                    ___HD_TYP(___WORD_LOAD_RELAXED(___BODY0(v) - 1)) != ___PERM)
#endif
                  {
                    vals[cnt] = v;
                    orig[cnt] = v;
                    cells[cnt] = &page->ordinary[slot];
                    cnt++;
                  }
              }
            if (flags & (___CAST(___UWORD, 1) << slot))
              {
                ___SCMOBJ pv = ___WORD_LOAD_ACQUIRE(&page->primitive[slot]);
                if (___MEM_ALLOCATED(pv))
                  {
#if !defined(ENABLE_CONSISTENCY_CHECKS) && !defined(___USE_HANDLES)
                    if (work == 0 ||
                        ___HD_TYP(___WORD_LOAD_RELAXED(___BODY0(pv) - 1)) != ___PERM)
#endif
                      {
                        vals[cnt] = pv;
                        orig[cnt] = pv;
                        cells[cnt] = &page->primitive[slot];
                        cnt++;
                      }
                  }
              }
            else if (writeback &&
                     ___WORD_LOAD_ACQUIRE(&page->primitive[slot]) != ___FAL)
              ___WORD_STORE_RELEASE(&page->primitive[slot], ___FAL);
          }
        flush_global_cell_batch(work, vals, orig, cells, cnt, writeback);
      }
  }
#endif
}

___BOOL ___root_task_scan_globals(___root_task *task, ___processor_state executor,
                                 ___UWORD epoch)
{
  ___processor_state ___ps=executor;
  if (!root_globals_task(task,executor) ||
      !root_task_matches(task,___ROOT_GLOBALS,executor,epoch) ||
      task->state != ___ROOT_CLAIMED || task->scan_leases != 1) return 0;
  task->state=___ROOT_SCANNING;
  mark_global_variables (___PSP task->origin.source.globals);
  task->state=___ROOT_SCANNED;
  return 1;
}


___HIDDEN void mark_symkey_tables
   ___P((___PSD ___global_state source),
        (___PSV source)
___PSDKR
___global_state source;)
{
  ___PSGET
  ___collector_worker *work = ___ps->collector;

#ifdef ENABLE_CONSISTENCY_CHECKS
  if (work != 0) reference_location = IN_SYMKEY_TABLE;
#endif

  {
    ___SCMOBJ before[2], cells[2];
    ___MUTEX_LOCK(source->mem.global_gate);
    before[0]=cells[0]=source->symbol_table;
    before[1]=cells[1]=source->keyword_table;
    ___MUTEX_UNLOCK(source->mem.global_gate);
    mark_array (work, cells, 2);
    ___MUTEX_LOCK(source->mem.global_gate);
    if (cells[0]!=before[0] && source->symbol_table==before[0])
      source->symbol_table=cells[0];
    if (cells[1]!=before[1] && source->keyword_table==before[1])
      source->keyword_table=cells[1];
    ___MUTEX_UNLOCK(source->mem.global_gate);
  }
}


/* Scan the two actual anchor cells in place. Bucket traversal/weak handling
 * remains with the existing heap algorithm, not this root-entry lease. */
___BOOL ___root_task_scan_symkey(___root_task *task, ___processor_state executor,
                                ___UWORD epoch)
{
  ___processor_state ___ps=executor;
  if (!root_symkey_task(task,executor) ||
      !root_task_matches(task,___ROOT_SYMKEY,executor,epoch) ||
      task->state != ___ROOT_CLAIMED || task->scan_leases != 1) return 0;
  task->state=___ROOT_SCANNING;
  mark_symkey_tables (___PSP task->origin.source.symkey);
  task->state=___ROOT_SCANNED;
  return 1;
}


/* End internal memory fragment. */
