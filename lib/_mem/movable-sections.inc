/*---------------------------------------------------------------------------*/

/* Allocation of movable objects.  */

/* Forward declaration for trailing section metadata initialization. */
___HIDDEN void gc_section_init_metadata ___P((___msection *sec), ());
___HIDDEN void gc_section_init_metadata_ex ___P((___msection *sec, ___BOOL is_fresh_os_zero), ());

/*
 * 'find_msection (ms, ptr)' finds the position in the 'ms->sections'
 * array of the msection that contains the pointer 'ptr'.  More
 * precisely, if ___ALLOC_MEM_UP is defined, it returns the integer
 * 'i' (-1<=i<=n-1) such that 'ptr' is between the start of section i
 * and section i+1.  -1 is returned if 'ptr' is lower than the lowest
 * section and 'n' is returned if 'ptr' is not lower than the highest
 * section.  If ___ALLOC_MEM_UP is not defined, it returns the integer
 * 'i' (0<=i<=n) such that 'ptr' is between the start of section i and
 * section i-1.  n is returned if 'ptr' is lower than the lowest
 * section and 0 is returned if 'ptr' is not lower than the highest
 * section.
 */

___HIDDEN int find_msection
   ___P((___msections *ms,
         void *ptr),
        (ms,
         ptr)
___msections *ms;
void *ptr;)
{
  int ns = ms->nb_sections;
  ___msection **sections = ms->sections;
  int lo, hi;

#ifdef ___ALLOC_MEM_UP
  if (ns == 0 ||
      ptr < ___CAST_VOIDPTR(sections[0]))
    return -1;
#else
  if (ns == 0 ||
      ptr < ___CAST_VOIDPTR(sections[ns-1]))
    return ns;
#endif

  /* binary search */

  lo = 0;
  hi = ns-1;

  /* loop invariant: lo <= find_msection (ms, ptr) <= hi */

  while (lo < hi)
    {
      int mid = (lo+hi) / 2; /* lo <= mid < hi */
#ifdef ___ALLOC_MEM_UP
      if (ptr < ___CAST_VOIDPTR(sections[mid+1])) hi = mid; else lo = mid+1;
#else
      if (ptr < ___CAST_VOIDPTR(sections[mid])) lo = mid+1; else hi = mid;
#endif
    }

  return lo;
}


/*
 * 'adjust_msections (msp, n)' contracts or expands the msections
 * pointed to by 'msp' so that it contains 'n' sections.  When the
 * msections is contracted, the last sections allocated (i.e. those at
 * the end of the doubly-linked list of sections) will be reclaimed.
 * When expanding the msections there may not be enough memory to
 * allocate new sections so the operation may fail.  However
 * 'adjust_msections' will always leave the msections in a consistent
 * state and there will be at least as many sections as when the
 * expansion was started.  Failure can be detected by checking the
 * 'nb_sections' field.
 */

___HIDDEN void adjust_msections
   ___P((___virtual_machine_state ___vms,
         ___msections **msp,
         int n),
        (___vms,
         msp,
         n)
___virtual_machine_state ___vms;
___msections **msp;
int n;)
{
  int max_ns, ns;
  ___msections *ms = *msp;
  ___msection *hd;
  ___msection *tl;

  if (ms == 0)
    {
      max_ns = 0;
      ns = 0;
      hd = 0;
      tl = 0;
    }
  else
    {
      max_ns = ms->max_nb_sections;
      ns = ms->nb_sections;
      hd = ms->head;
      tl = ms->tail;
    }

  if (ms == 0 || n > max_ns)
    {
      /* must allocate a new msections structure */

      ___msections *new_ms;
      int i;

      while (n > max_ns) /* grow max_nb_sections until big enough */
        max_ns = 2*max_ns + 1;

      new_ms = ___CAST(___msections*,
                       alloc_mem_aligned
                         (___WORDS(___sizeof_msections(max_ns)),
                          1,
                          0));

      if (new_ms == 0)
        return;

      new_ms->max_nb_sections = max_ns;
      new_ms->nb_sections = ns;
      new_ms->head = hd;
      new_ms->tail = tl;

      for (i=ns-1; i>=0; i--)
        new_ms->sections[i] = ms->sections[i];

      if (ms != 0)
        free_mem_aligned (ms);

      ms = new_ms;

      *msp = ms;
    }

  if (n < ns)
    {
      /* contraction of the msections */

      int j;

      while (ns > n)
        {
          ___msection *s = tl;

          tl = tl->prev;

          if (tl == 0)
            hd = 0;
          else
            tl->next = 0;

          for (j=s->pos; j<ns-1; j++)
            {
              ms->sections[j] = ms->sections[j+1];
              ms->sections[j]->pos = j;
            }

          free_msection_aligned_pool (___vms, s, 1);

          ns--;
        }

      ms->nb_sections = ns;
      ms->head = hd;
      ms->tail = tl;

      /*
       * Contraction of the msections structure is not performed
       * because there is typically very little memory to be
       * reclaimed.
       */
    }
  else
    {
      /* expansion of the msections */

      int i, j;

      while (ns < n)
        {
          ___BOOL is_fresh_os_zero = 0;
          ___msection *s = alloc_msection_aligned_ex (___vms, &is_fresh_os_zero);

          if (s == 0)
            return;

          i = find_msection (ms, ___CAST_VOIDPTR(s));

#ifdef ___ALLOC_MEM_UP
          i++;
#endif

          for (j=ns; j>i; j--)
            {
              ms->sections[j] = ms->sections[j-1];
              ms->sections[j]->pos = j;
            }

          ms->sections[i] = s;

          if (tl == 0)
            {
              hd = s;
              s->index = 0;
            }
          else
            {
              tl->next = s;
              s->index = tl->index + 1;
            }

          s->pos = i;
          s->prev = tl;
          s->next = 0;
          gc_section_init_metadata_ex (s, is_fresh_os_zero);

          tl = s;

          ms->nb_sections = ++ns;
          ms->head = hd;
          ms->tail = tl;
        }
    }
}


___HIDDEN void free_deferred_old_msections_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int k;
  int n = ___vms->mem.deferred_old_msections_count_;
  for (k = 0; k < n; k++)
    {
      if (___vms->mem.deferred_old_msections_[k] != 0)
        {
          free_mem_aligned (___vms->mem.deferred_old_msections_[k]);
          ___vms->mem.deferred_old_msections_[k] = 0;
        }
    }
  ___vms->mem.deferred_old_msections_count_ = 0;
}


/*
 * Splice one fresh virgin-empty msection immediately after `after` (strictly
 * before any quarantined gc_role == 8 tail) under ALLOC_MEM_LOCK() during
 * unbounded copying STW GC so To-Space scales strictly with live bytes instead
 * of pre-mapping worst-case L + E from-space. Replaced ___msections headers are
 * deferred to `deferred_old_msections_[]` until post-BARRIER teardown so no
 * concurrent STW worker can observe a freed header.
 */
___HIDDEN ___msection *splice_fresh_msection_after_without_locking
   ___P((___virtual_machine_state ___vms,
         ___msections **msp,
         ___msection *after),
        (___vms,
         msp,
         after)
___virtual_machine_state ___vms;
___msections **msp;
___msection *after;)
{
  ___msections *ms = *msp;
  ___BOOL is_fresh_os_zero = 0;
  ___msection *s;
  ___msection *nxt;
  int ns, i, j;

  if (ms == 0)
    return 0;

  s = alloc_msection_aligned_ex (___vms, &is_fresh_os_zero);
  if (s == 0)
    return 0;

  ns = ms->nb_sections;
  if (ns >= ms->max_nb_sections)
    {
      int max_ns = 2 * ms->max_nb_sections + 1;
      ___msections *new_ms =
        ___CAST(___msections*,
                alloc_mem_aligned
                  (___WORDS(___sizeof_msections(max_ns)),
                   1,
                   0));
      if (new_ms == 0)
        {
          free_msection_aligned_pool (___vms, s, 1);
          return 0;
        }
      new_ms->max_nb_sections = max_ns;
      new_ms->nb_sections = ns;
      new_ms->head = ms->head;
      new_ms->tail = ms->tail;
      for (i = ns - 1; i >= 0; i--)
        new_ms->sections[i] = ms->sections[i];
      if (___vms != 0 && ___vms->mem.deferred_old_msections_count_ < 16)
        ___vms->mem.deferred_old_msections_[___vms->mem.deferred_old_msections_count_++] = ms;
      else
        free_mem_aligned (ms);
      ms = new_ms;
      ___PTR_STORE_RELEASE(msp, ms);
    }

  i = find_msection (ms, ___CAST(void*, s));
#ifdef ___ALLOC_MEM_UP
  i++;
#endif
  for (j = ns; j > i; j--)
    {
      ms->sections[j] = ms->sections[j - 1];
      ms->sections[j]->pos = j;
    }
  ms->sections[i] = s;
  s->pos = i;

  nxt = (after != 0) ? after->next : ms->head;
  s->prev = after;
  s->next = nxt;
  if (after != 0)
    {
      after->next = s;
      s->index = after->index + 1;
    }
  else
    {
      ms->head = s;
      s->index = 0;
    }
  if (nxt != 0)
    nxt->prev = s;
  else
    ms->tail = s;

  gc_section_init_metadata_ex (s, is_fresh_os_zero);
  ms->nb_sections = ns + 1;
  return s;
}


/*
 * 'free_msections (msp)' releases all memory associated with the
 * msections pointed to by 'msp'.
 */

___HIDDEN void free_msections
   ___P((___virtual_machine_state ___vms,
         ___msections **msp),
        (___vms,
         msp)
___virtual_machine_state ___vms;
___msections **msp;)
{
  ___msections *ms = *msp;

  if (ms != 0)
    {
      int i;

      for (i=ms->nb_sections-1; i>=0; i--)
        free_msection_aligned_pool (___vms, ms->sections[i], 0);

      free_mem_aligned (ms);

      *msp = 0;
    }
  flush_warm_msection_pool (___vms);
}


