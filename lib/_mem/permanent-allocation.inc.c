/*---------------------------------------------------------------------------*/

/* Allocation of permanent objects.  */

/*
 * 'alloc_mem_aligned_psection (words, multiplier, modulus)' allocates
 * an aligned block of memory inside a new psection.  'words' is the
 * size of the block in words and 'multiplier' and 'modulus' specify
 * its alignment in words.  'multiplier' must be a power of two and
 * 0<=modulus<multiplier.  The pointer returned corresponds to an
 * address that is equal to (i*multiplier+modulus)*sizeof (___WORD) for
 * some 'i'.
 */

___HIDDEN void *alloc_mem_aligned_psection_locked
   ___P((___SIZE_TS words,
         unsigned int multiplier,
         unsigned int modulus),
        (words,
         multiplier,
         modulus)
___SIZE_TS words;
unsigned int multiplier;
unsigned int modulus;)
{
  void *container;

  /* Make sure alignment is sufficient for pointers */

  if (multiplier < sizeof (void*) / ___WS)
    multiplier = sizeof (void*) / ___WS;

  /* Make space for psection link and modulus */

  if (modulus < (sizeof (void*) + ___WS - 1) / ___WS)
    modulus += ((sizeof (void*) + multiplier * ___WS - 1) / ___WS) &
               -multiplier;

  /* Allocate container */

  container = alloc_mem_aligned_heap (words+modulus, multiplier, 0);

  if (container == 0)
    return 0;

  *___CAST(void**,container) = ___GSTATE->mem.psections;
  ___GSTATE->mem.psections = container;
  return ___CAST_VOIDPTR(___CAST_WORDPTR(container) + modulus);
}


/*
 * 'alloc_mem_aligned_perm (words, multiplier, modulus)' allocates an
 * aligned block of memory inside a psection.  If there is enough free
 * space in a previously allocated psection that psection is used,
 * otherwise a new psection is allocated.  'words' is the size of the
 * block in words and 'multiplier' and 'modulus' specify its alignment
 * in words.  'multiplier' must be a power of two and
 * 0<=modulus<multiplier.  The pointer returned corresponds to an
 * address that is equal to (i*multiplier+modulus)*sizeof (___WORD) for
 * some 'i'.
 */

___HIDDEN void *alloc_mem_aligned_perm_locked
   ___P((___SIZE_TS words,
         int multiplier,
         int modulus),
        (words,
         multiplier,
         modulus)
___SIZE_TS words;
int multiplier;
int modulus;)
{
  ___SIZE_TS waste;
  ___WORD *base;

  /*
   * Try to satisfy request in current psection.
   */

  if (___GSTATE->mem.palloc_ptr != 0)
    {
      ___WORD *new_palloc_ptr;

      base = ___CAST_WORDPTR(
               ___CAST_WORD(___GSTATE->mem.palloc_ptr+multiplier-1-modulus) &
               (multiplier * -___WS)) +
             modulus;

      new_palloc_ptr = base + words;

      if (new_palloc_ptr <= ___GSTATE->mem.palloc_limit) /* did it fit in the psection? */
        {
          ___GSTATE->mem.palloc_ptr = new_palloc_ptr;
          return base;
        }

      waste = ___GSTATE->mem.palloc_limit - ___GSTATE->mem.palloc_ptr;
    }
  else
    waste = 0;

  /*
   * Request can't be satisfied in current psection so we must
   * allocate a new psection.
   */

  if (waste > ___PSECTION_WASTE || words > ___PSECTION_SIZE)
    return alloc_mem_aligned_psection_locked (words, multiplier, modulus);

  base = ___CAST_WORDPTR(
           alloc_mem_aligned_psection_locked
             (___PSECTION_SIZE,
              multiplier,
              modulus));

  if (base != 0)
    {
      ___GSTATE->mem.palloc_ptr = base + words;
      ___GSTATE->mem.palloc_limit = base + ___PSECTION_SIZE;
    }

  return base;
}


___HIDDEN void *alloc_mem_aligned_perm
   ___P((___SIZE_TS words,
         int multiplier,
         int modulus),
        (words,
         multiplier,
         modulus)
___SIZE_TS words;
int multiplier;
int modulus;)
{
  void *ptr;

  GLOBAL_MEM_LOCK();
  ptr = alloc_mem_aligned_perm_locked (words, multiplier, modulus);
  GLOBAL_MEM_UNLOCK();

  return ptr;
}


___HIDDEN void free_psections ___PVOID
{
  void *base = ___GSTATE->mem.psections;

  ___GSTATE->mem.psections = 0;

  while (base != 0)
    {
      void *link = *___CAST(void**,base);
      free_mem_aligned_heap (base);
      base = link;
    }
}


void ___glo_list_setup ___PVOID
{
  int i;

  ___GSTATE->mem.glo_list.count = 0;
#ifndef ___SINGLE_VM
  ___GSTATE->mem.glo_vm_head = 0;
#endif

  for (i=___GLO_SUBLIST_COUNT-1; i>=0; i--)
    {
      ___glo_sublist_struct *sl = &___GSTATE->mem.glo_list.sublist[i];
      sl->head = 0;
      sl->tail = 0;
    }
}


#ifndef ___SINGLE_VM

___HIDDEN void free_glo_tables
   ___P((___virtual_machine_state vms),
        (vms)
___virtual_machine_state vms;)
{
  ___glo_table *table = vms->glos;
  ___glo_table *previous;
  ___SIZE_T i;

  if (table == 0)
    return;

  for (i = 0; i < table->capacity; i++)
    if (table->segments[i] != 0)
      ___FREE_MEM(table->segments[i]);

  while (table != 0)
    {
      previous = table->previous;
      ___FREE_MEM(table);
      table = previous;
    }

  vms->glos = 0;
}


___HIDDEN ___SCMOBJ ensure_glo_segment_locked
   ___P((___virtual_machine_state vms,
         ___SIZE_T index),
        (vms, index)
___virtual_machine_state vms;
___SIZE_T index;)
{
  ___SIZE_T segment_index = index >> ___GLO_SEGMENT_SHIFT;
  ___glo_table *old = vms->glos;
  ___glo_table *table = old;
  ___SCMOBJ *segment;
  ___SIZE_T i;

  if (old != 0 && segment_index < old->capacity &&
      old->segments[segment_index] != 0)
    return ___FIX(___NO_ERR);

  segment = ___CAST(___SCMOBJ*,
                    ___ALLOC_MEM(___GLO_SEGMENT_SIZE * sizeof (___SCMOBJ)));
  if (segment == 0)
    return ___FIX(___HEAP_OVERFLOW_ERR);

  for (i = 0; i < ___GLO_SEGMENT_SIZE; i++)
    segment[i] = ___UNB1;

  if (old == 0 || segment_index >= old->capacity)
    {
      ___SIZE_T capacity = old == 0 ? 1 : old->capacity;
      ___SIZE_T max_extra = (___SIZE_T)-1 - sizeof (___glo_table);

      while (capacity <= segment_index)
        {
          if (capacity > (___SIZE_T)-1 / 2)
            goto allocation_failed;
          capacity *= 2;
        }

      if (capacity - 1 > max_extra / sizeof (___SCMOBJ*))
        goto allocation_failed;

      table = ___CAST(___glo_table*,
                      ___ALLOC_MEM(sizeof (___glo_table) +
                                   (capacity - 1) * sizeof (___SCMOBJ*)));
      if (table == 0)
        goto allocation_failed;

      table->previous = old;
      table->capacity = capacity;
      for (i = 0; i < capacity; i++)
        table->segments[i] = (old != 0 && i < old->capacity)
                             ? old->segments[i] : 0;
      table->segments[segment_index] = segment;
#if defined(__ATOMIC_RELEASE)
      __atomic_store_n (&vms->glos, table, __ATOMIC_RELEASE);
#else
      vms->glos = table;
#endif
    }
  else
    {
#if defined(__ATOMIC_RELEASE)
      __atomic_store_n (&table->segments[segment_index], segment,
                        __ATOMIC_RELEASE);
#else
      table->segments[segment_index] = segment;
#endif
    }

  return ___FIX(___NO_ERR);

allocation_failed:
  ___FREE_MEM(segment);
  return ___FIX(___HEAP_OVERFLOW_ERR);
}

#endif


___HIDDEN ___SCMOBJ glo_list_add_locked
   ___P((___glo_struct *glo),
        (glo)
___glo_struct *glo;)
{
  ___SIZE_T count = ___GSTATE->mem.glo_list.count;
  int i;
  ___glo_sublist_struct *sl;

  if (count == (___SIZE_T)-1)
    return ___FIX(___HEAP_OVERFLOW_ERR);

#ifndef ___SINGLE_VM
  {
    ___virtual_machine_state vms = ___GSTATE->mem.glo_vm_head;
    while (vms != 0)
      {
        ___SCMOBJ err = ensure_glo_segment_locked (vms, count);
        if (err != ___FIX(___NO_ERR))
          return err;
        vms = vms->mem.glo_vm_next_;
      }
    glo->val = count;
  }
#endif

  i = ___CAST(int, count % ___GLO_SUBLIST_COUNT);
  sl = &___GSTATE->mem.glo_list.sublist[i];

  glo->next = 0;

  if (sl->head == 0)
    ___PTR_STORE_RELEASE(&sl->head, glo);
  else
    ___PTR_STORE_RELEASE(&sl->tail->next, glo);

  sl->tail = glo;

#if defined(__ATOMIC_RELEASE)
  __atomic_store_n (&___GSTATE->mem.glo_list.count, count + 1, __ATOMIC_RELEASE);
#else
  ___GSTATE->mem.glo_list.count = count + 1;
#endif

  return ___FIX(___NO_ERR);
}


___SCMOBJ ___glo_list_add
   ___P((___glo_struct *glo),
        (glo)
___glo_struct *glo;)
{
  ___SCMOBJ err;
  GLOBAL_MEM_LOCK();
  err = glo_list_add_locked (glo);
  GLOBAL_MEM_UNLOCK();
  return err;
}


___glo_struct *___glo_list_search_obj
   ___P((___PSD
         ___SCMOBJ obj,
         ___BOOL prm),
        (___PSV
         obj,
         prm)
___PSDKR
___SCMOBJ obj;
___BOOL prm;)
{
  ___PSGET

  ___glo_struct *glo = 0;
  int glo_depth = 999999999;
  int i;

  GLOBAL_MEM_LOCK();

  for (i=___GLO_SUBLIST_COUNT-1; i>=0; i--)
    {
      ___glo_sublist_struct *sl = &___GSTATE->mem.glo_list.sublist[i];
      ___glo_struct *probe = sl->head;
      int probe_depth = 0;

      if (prm)
        {
          while (probe != 0 && ___PRMCELL(probe->prm) != obj)
            {
              probe = probe->next;
              if (++probe_depth > glo_depth) break;
            }
        }
      else
        {
          while (probe != 0 && ___GLOCELL(probe->val) != obj)
            {
              probe = probe->next;
              if (++probe_depth > glo_depth) break;
            }
        }

      if (probe != 0)
        {
          if (glo == 0 || probe_depth <= glo_depth)
            {
              glo = probe;
              glo_depth = probe_depth;
            }
        }
    }

  GLOBAL_MEM_UNLOCK();

  return glo;
}


___SCMOBJ ___glo_struct_to_global_var
   ___P((___glo_struct *glo),
        (glo)
___glo_struct *glo;)
{
  ___SCMOBJ result = ___FAL;

  if (glo != 0)
    {
      int len;
      int i;

      GLOBAL_MEM_LOCK();

      len = ___INT(___VECTORLENGTH(___GSTATE->symbol_table));

      for (i=1; i<len; i++)
        {
          ___SCMOBJ probe = ___VECTORELEM(___GSTATE->symbol_table, i);

          while (probe != ___NUL)
            {
              if (___GLOBALVARSTRUCT(probe) == glo)
                {
                  result = probe;
                  goto end_search;
                }
              probe = ___SYMKEY_NEXT_FIELD(probe);
            }
        }
    end_search:;

      GLOBAL_MEM_UNLOCK();
    }

  return result;
}


___SCMOBJ ___obj_to_global_var
   ___P((___PSD
         ___SCMOBJ obj,
         ___BOOL prm),
        (___PSV
         obj,
         prm)
___PSDKR
___SCMOBJ obj;
___BOOL prm;)
{
  ___PSGET

  /*
   * Find the global variable that is bound to the object obj.
   * If prm is true then the prm field of the global variable
   * is checked, otherwise the val field is checked.
   */

  return ___glo_struct_to_global_var (___glo_list_search_obj (___PSP obj, prm));
}


___SCMOBJ ___make_global_var
   ___P((___SCMOBJ sym),
        (sym)
___SCMOBJ sym;)
{
#ifndef ___SINGLE_THREADED_VMS
  if (___WORD_LOAD_ACQUIRE(
        ___CAST(___VOLATILE ___WORD*, &___SYMBOL_GLOBAL_FIELD(sym))) == 0)
#else
  if (___GLOBALVARSTRUCT(sym) == 0)
#endif
    {
      ___SCMOBJ result = sym;

      GLOBAL_MEM_LOCK();

      if (___GLOBALVARSTRUCT(sym) == 0)
        {
          ___glo_struct *glo = ___CAST(___glo_struct*,
                                       alloc_mem_aligned_perm_locked
                                         (___WORDS(sizeof (___glo_struct)),
                                          1,
                                          0));

          if (glo == 0)
            result = ___FIX(___HEAP_OVERFLOW_ERR);
          else
            {
#ifdef ___SINGLE_VM
              glo->val = ___UNB1;
#endif
              {
                ___SCMOBJ err = glo_list_add_locked (glo);
                if (err != ___FIX(___NO_ERR))
                  result = err;
                else
                  {
                    ___PRMCELL(glo->prm) = ___FAL;

#ifndef ___SINGLE_THREADED_VMS
                    ___WORD_STORE_RELEASE(
                      ___CAST(___VOLATILE ___WORD*, &___SYMBOL_GLOBAL_FIELD(sym)),
                      ___CAST(___WORD, glo));
#else
                    ___SYMBOL_GLOBAL_FIELD(sym) = ___CAST(___SCMOBJ,glo);
#endif
                  }
              }
            }
        }

      GLOBAL_MEM_UNLOCK();

      return result;
    }

  return sym;
}


#ifdef ___USE_find_global_var_bound_to

___SCMOBJ ___find_global_var_bound_to
   ___P((___SCMOBJ val),
        (val)
___SCMOBJ val;)
{
  ___SCMOBJ sym = ___NUL;
  int i;

  for (i = ___INT(___VECTORLENGTH(___GSTATE->symbol_table)) - 1; i>0; i--)
    {
      sym = ___VECTORELEM(___GSTATE->symbol_table, i);

      while (sym != ___NUL)
       {
          ___glo_struct *g = ___GLOBALVARSTRUCT(sym);

          if (g != 0 &&
              (___PRMCELL(g->prm) == val || ___GLOCELL(g->val) == val))
            {
              i = 0;
              break;
            }

          sym = ___SYMKEY_NEXT_FIELD(sym);
        }
    }

  return sym;
}

#endif


