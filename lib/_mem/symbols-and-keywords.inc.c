/*---------------------------------------------------------------------------*/

/*
 * Routines to manage symbol table, keyword table and global variable
 * table.
 */

/*
 * The hashing functions '___hash_UTF_8_string (str)' and
 * '___hash_scheme_string (str)' must compute the same value as the
 * function 'targ-hash' in the file gsc/_t-c-3.scm.  A fixnum error
 * code is returned when there is an error.
 *
 * These functions implement an adaptation of the FNV1a hash algorithm
 * (see https://tools.ietf.org/html/draft-eastlake-fnv-12).  Instead
 * of iterating over bytes, an iteration over Unicode code points is
 * used.  This will give the same result if the string contains only
 * ISO-8859-1 characters.  However, only the lower 29 bits of the
 * standard 32 bit FNV1a algorithm are returned so the result fits in
 * a fixnum on a 32 bit word architecture.
 */

#define FN1a_prime        0x01000193
#define FN1a_offset_basis 0x011C9DC5

#define HASH_STEP(h,c) (((h)^(c)) * FN1a_prime) & ___MAX_FIX32

___SCMOBJ ___hash_UTF_8_string
   ___P((___UTF_8STRING str),
        (str)
___UTF_8STRING str;)
{
  ___UM32 h = FN1a_offset_basis;
  ___UTF_8STRING p = str;
  ___UCS_4 c;

  for (;;)
    {
      ___UTF_8STRING start = p;
      ___UTF_8_get_var (&p, c);
      if (p == start || c > ___MAX_CHR)
        return ___FIX(___CTOS_UTF_8STRING_ERR);
      if (c == 0)
        break;
      h = HASH_STEP(h,c);
    }

  return ___FIX(h);
}


___SCMOBJ ___hash_scheme_string
   ___P((___SCMOBJ str),
        (str)
___SCMOBJ str;)
{
  ___SIZE_T i, n = ___INT(___STRINGLENGTH(str));
  ___UM32 h = FN1a_offset_basis;

  for (i=0; i<n; i++)
    h = HASH_STEP(h,___ORD(___STRINGREF(str,___FIX(i))));

  return ___FIX(h);
}


#define SYMKEY_SEQ_INDEX(subtype) ((subtype) == ___sKEYWORD ? 1 : 0)


___HIDDEN ___SCMOBJ symkey_table
   ___P((unsigned int subtype),
        (subtype)
unsigned int subtype;)
{
  switch (subtype)
    {
    case ___sKEYWORD:
      return ___GSTATE->keyword_table;
    default: /* assume ___sSYMBOL */
      return ___GSTATE->symbol_table;
    }
}


___HIDDEN ___SCMOBJ symkey_table_acquire
   ___P((unsigned int subtype),
        (subtype)
unsigned int subtype;)
{
  switch (subtype)
    {
    case ___sKEYWORD:
#ifndef ___SINGLE_THREADED_VMS
      return ___WORD_LOAD_ACQUIRE(
        ___CAST(___VOLATILE ___WORD*, &___GSTATE->keyword_table));
#else
      return ___GSTATE->keyword_table;
#endif
    default: /* assume ___sSYMBOL */
#ifndef ___SINGLE_THREADED_VMS
      return ___WORD_LOAD_ACQUIRE(
        ___CAST(___VOLATILE ___WORD*, &___GSTATE->symbol_table));
#else
      return ___GSTATE->symbol_table;
#endif
    }
}


___HIDDEN void symkey_table_set
   ___P((unsigned int subtype,
         ___SCMOBJ new_table),
        (subtype,
         new_table)
unsigned int subtype;
___SCMOBJ new_table;)
{
  switch (subtype)
    {
    case ___sKEYWORD:
#ifndef ___SINGLE_THREADED_VMS
      ___WORD_STORE_RELEASE(
        ___CAST(___VOLATILE ___WORD*, &___GSTATE->keyword_table),
        new_table);
#else
      ___GSTATE->keyword_table = new_table;
#endif
      break;
    default: /* assume ___sSYMBOL */
#ifndef ___SINGLE_THREADED_VMS
      ___WORD_STORE_RELEASE(
        ___CAST(___VOLATILE ___WORD*, &___GSTATE->symbol_table),
        new_table);
#else
      ___GSTATE->symbol_table = new_table;
#endif
      break;
    }
}


___HIDDEN ___SCMOBJ alloc_symkey_table_locked
   ___P((unsigned int subtype,
         ___SIZE_TS length),
        (subtype,
         length)
unsigned int subtype;
___SIZE_TS length;)
{
  ___SCMOBJ tbl = alloc_scmobj_perm_locked (___sVECTOR, (length+1)<<___LWS);

  if (!___FIXNUMP(tbl))
    {
      ___SIZE_TS i;

      ___VECTORELEM(tbl, 0) = ___FIX(0);
      for (i=1; i<=length; i++)
        ___VECTORELEM(tbl, i) = ___NUL;
    }

  return tbl;
}


___HIDDEN void intern_symkey_locked
   ___P((___SCMOBJ symkey),
        (symkey)
___SCMOBJ symkey;)
{
  unsigned int subtype = ___INT(___SUBTYPE(symkey));
  ___SCMOBJ tbl = symkey_table (subtype);
  int i = ___INT(___SYMKEY_HASH_FIELD(symkey))
          % (___INT(___VECTORLENGTH(tbl)) - 1)
          + 1;

  /*
   * Add symbol/keyword to the appropriate list using release publication so
   * concurrent lock-free readers observe fully initialized symbol/keyword
   * headers and next pointers on weak-memory architectures.
   */

  ___WORD_STORE_RELAXED(
    ___CAST(___VOLATILE ___WORD*, &___SYMKEY_NEXT_FIELD(symkey)),
    ___VECTORELEM(tbl, i));
  ___WORD_STORE_RELEASE(
    ___CAST(___VOLATILE ___WORD*, &___VECTORELEM(tbl, i)),
    symkey);

  ___WORD_STORE_RELAXED(
    ___CAST(___VOLATILE ___WORD*, &___VECTORELEM(tbl, 0)),
    ___FIXADD(___VECTORELEM(tbl, 0), ___FIX(1)));

  /*
   * Grow and rehash the table when it is too loaded (above an average
   * list length of 4).
   */

  if (___INT(___VECTORELEM(tbl, 0)) > ___CAST(___WORD, ___INT(___VECTORLENGTH(tbl)) * 4))
    {
      int new_len = (___INT(___VECTORLENGTH(tbl))-1) * 2;
      ___SCMOBJ newtbl = alloc_symkey_table_locked (subtype, new_len);

      if (!___FIXNUMP(newtbl))
        {
#ifndef ___SINGLE_THREADED_VMS
          int seq_idx = SYMKEY_SEQ_INDEX(subtype);
          ___WORD seq = ___GC_ATOMIC_LOAD_RELAXED(
            &___GSTATE->mem.symkey_resize_seq[seq_idx]);

          /*
           * Mark resize in progress (even -> odd) and publish it globally
           * before mutating any existing node's ___SYMKEY_NEXT_FIELD link.
           * Lock-free readers that observe any relinked NEXT pointer via
           * LOAD_ACQUIRE are guaranteed by C11 release-acquire synchronization
           * to observe seq != seq1 on the next seqlock check and fall back to
           * the locked path without cycles or magic step limits.
           */
          ___GC_ATOMIC_STORE_RELEASE(
            &___GSTATE->mem.symkey_resize_seq[seq_idx], seq + 1);
          ___SHARED_MEMORY_BARRIER();
#endif

          for (i=___INT(___VECTORLENGTH(tbl))-1; i>0; i--)
            {
              ___SCMOBJ probe = ___VECTORELEM(tbl, i);

              while (probe != ___NUL)
                {
                  ___SCMOBJ symkey = probe;
                  int j = ___INT(___SYMKEY_HASH_FIELD(symkey))%new_len + 1;

                  probe = ___SYMKEY_NEXT_FIELD(symkey);
                  ___WORD_STORE_RELEASE(
                    ___CAST(___VOLATILE ___WORD*, &___SYMKEY_NEXT_FIELD(symkey)),
                    ___VECTORELEM(newtbl, j));
                  ___WORD_STORE_RELEASE(
                    ___CAST(___VOLATILE ___WORD*, &___VECTORELEM(newtbl, j)),
                    symkey);
                }
            }

          ___WORD_STORE_RELAXED(
            ___CAST(___VOLATILE ___WORD*, &___VECTORELEM(newtbl, 0)),
            ___VECTORELEM(tbl, 0));

          symkey_table_set (subtype, newtbl);

#ifndef ___SINGLE_THREADED_VMS
          /* Complete resize (odd -> even) after newtbl is published. */
          ___GC_ATOMIC_STORE_RELEASE(
            &___GSTATE->mem.symkey_resize_seq[seq_idx], seq + 2);
#endif
        }
    }
}


void ___intern_symkey
   ___P((___SCMOBJ symkey),
        (symkey)
___SCMOBJ symkey;)
{
  GLOBAL_MEM_LOCK();
  intern_symkey_locked (symkey);
  GLOBAL_MEM_UNLOCK();
}


___SCMOBJ ___symkey_table_snapshot
   ___P((___processor_state ___ps,
         unsigned int subtype),
        (___ps,
         subtype)
___processor_state ___ps;
unsigned int subtype;)
{
  ___SIZE_TS cap = 0;
  ___SCMOBJ vec = ___FIX(___HEAP_OVERFLOW_ERR);

  for (;;)
    {
      ___SCMOBJ tbl;
      ___SIZE_TS count;

      GLOBAL_MEM_LOCK();
      tbl = symkey_table (subtype);
      count = ___CAST(___SIZE_TS,___INT(___VECTORELEM(tbl, 0)));

      if (___FIXNUMP(vec))
        {
          GLOBAL_MEM_UNLOCK();
          cap = count + (count >> 3) + 64;
          vec = ___make_vector (___ps, cap, ___FAL);
          if (___FIXNUMP(vec))
            return vec;
          continue;
        }

      if (count > cap)
        {
          GLOBAL_MEM_UNLOCK();
          ___still_obj_refcount_dec (vec);
          cap = (cap * 2 > count) ? cap * 2 : (count + (count >> 1) + 64);
          vec = ___make_vector (___ps, cap, ___FAL);
          if (___FIXNUMP(vec))
            return vec;
          continue;
        }

      {
        ___SIZE_TS pos = 0;
        int i;

        for (i=___INT(___VECTORLENGTH(tbl))-1; i>0; i--)
          {
            ___SCMOBJ probe = ___VECTORELEM(tbl, i);

            while (probe != ___NUL && pos < cap)
              {
                ___VECTORELEM(vec, pos++) = probe;
                probe = ___SYMKEY_NEXT_FIELD(probe);
              }
          }

        while (pos < cap)
          ___VECTORELEM(vec, pos++) = ___FAL;
      }

      GLOBAL_MEM_UNLOCK();
      return vec;
    }
}


___HIDDEN ___SCMOBJ new_symkey_locked
   ___P((___SCMOBJ name, /* name must be a permanent object */
         unsigned int subtype),
        (name,
         subtype)
___SCMOBJ name;
unsigned int subtype;)
{
  ___SCMOBJ obj;

  switch (subtype)
    {
    case ___sKEYWORD:
      obj = alloc_scmobj_perm_locked (___sKEYWORD, ___KEYWORD_SIZE<<___LWS);
      break;
    default: /* assume ___sSYMBOL */
      obj = alloc_scmobj_perm_locked (___sSYMBOL, ___SYMBOL_SIZE<<___LWS);
      break;
    }

  if (___FIXNUMP(obj))
    return obj;

  /* object layout is same for ___sSYMBOL and ___sKEYWORD */

  ___SYMKEY_NAME_FIELD(obj) = name;
  ___SYMKEY_HASH_FIELD(obj) = ___hash_scheme_string (name);

  if (subtype == ___sSYMBOL)
    ___SYMBOL_GLOBAL_FIELD(obj) = ___CAST(___SCMOBJ,___CAST(___glo_struct*,0));

  intern_symkey_locked (obj);

  return obj;
}


___SCMOBJ ___new_symkey
   ___P((___SCMOBJ name, /* name must be a permanent object */
         unsigned int subtype),
        (name,
         subtype)
___SCMOBJ name;
unsigned int subtype;)
{
  ___SCMOBJ obj;

  GLOBAL_MEM_LOCK();
  obj = new_symkey_locked (name, subtype);
  GLOBAL_MEM_UNLOCK();

  return obj;
}


___HIDDEN ___SCMOBJ find_symkey_from_UTF_8_string_locked_h
   ___P((char *str,
         unsigned int subtype,
         ___SCMOBJ h),
        (str,
         subtype,
         h)
char *str;
unsigned int subtype;
___SCMOBJ h;)
{
  ___SCMOBJ tbl;
  ___SCMOBJ probe;

  tbl = symkey_table (subtype);
  probe = ___VECTORELEM(tbl, ___INT(h) % (___INT(___VECTORLENGTH(tbl))-1) + 1);

  while (probe != ___NUL)
    {
      if (___SYMKEY_HASH_FIELD(probe) == h)
        {
          ___SCMOBJ name = ___SYMKEY_NAME_FIELD(probe);
          ___SIZE_T i;
          ___SIZE_T n = ___INT(___STRINGLENGTH(name));
          ___UTF_8STRING p = str;
          ___UCS_4 c;
          for (i=0; i<n; i++)
            if (___UTF_8_get_var (&p, c) !=
                ___CAST(___UCS_4,___ORD(___STRINGREF(name,___FIX(i)))))
              goto next;
          if (___UTF_8_get_var (&p, c) == 0)
            return probe;
        }
    next:
      probe = ___SYMKEY_NEXT_FIELD(probe);
    }

  return ___FAL;
}


#ifndef ___SINGLE_THREADED_VMS

/*
 * Lock-free seqlock-guarded lookup for UTF-8 strings.
 * Returns:
 *   - interned permanent symbol/keyword on hit;
 *   - ___FAL on confirmed miss (stable even seqlock from start through ___NUL);
 *   - ___VOID if a concurrent resize was observed (caller retries under lock).
 */
___HIDDEN ___SCMOBJ find_symkey_from_UTF_8_string_lockfree
   ___P((char *str,
         unsigned int subtype,
         ___SCMOBJ h),
        (str,
         subtype,
         h)
char *str;
unsigned int subtype;
___SCMOBJ h;)
{
  int seq_idx = SYMKEY_SEQ_INDEX(subtype);
  ___WORD seq1 = ___GC_ATOMIC_LOAD_ACQUIRE(
    &___GSTATE->mem.symkey_resize_seq[seq_idx]);
  ___SCMOBJ tbl;
  ___SCMOBJ probe;

  if ((seq1 & 1) != 0)
    return ___VOID;

  tbl = symkey_table_acquire (subtype);
  probe = ___WORD_LOAD_ACQUIRE(
    ___CAST(___VOLATILE ___WORD*,
            &___VECTORELEM(tbl,
                           ___INT(h) % (___INT(___VECTORLENGTH(tbl))-1) + 1)));

  while (probe != ___NUL)
    {
      if (___SYMKEY_HASH_FIELD(probe) == h)
        {
          ___SCMOBJ name = ___WORD_LOAD_ACQUIRE(
            ___CAST(___VOLATILE ___WORD*, &___SYMKEY_NAME_FIELD(probe)));
          ___SIZE_T i;
          ___SIZE_T n = ___INT(___STRINGLENGTH(name));
          ___UTF_8STRING p = str;
          ___UCS_4 c;
          for (i=0; i<n; i++)
            if (___UTF_8_get_var (&p, c) !=
                ___CAST(___UCS_4,___ORD(___STRINGREF(name,___FIX(i)))))
              goto next;
          if (___UTF_8_get_var (&p, c) == 0)
            return probe;
        }
    next:
      probe = ___WORD_LOAD_ACQUIRE(
        ___CAST(___VOLATILE ___WORD*, &___SYMKEY_NEXT_FIELD(probe)));
      if (___GC_ATOMIC_LOAD_ACQUIRE(
            &___GSTATE->mem.symkey_resize_seq[seq_idx]) != seq1)
        return ___VOID;
    }

  if (___GC_ATOMIC_LOAD_ACQUIRE(
        &___GSTATE->mem.symkey_resize_seq[seq_idx]) != seq1)
    return ___VOID;

  return ___FAL;
}

#endif


___SCMOBJ ___find_symkey_from_UTF_8_string
   ___P((char *str,
         unsigned int subtype),
        (str,
         subtype)
char *str;
unsigned int subtype;)
{
  ___SCMOBJ obj;
  ___SCMOBJ h = ___hash_UTF_8_string (str);

  if (h < ___FIX(0))
    return h;

#ifndef ___SINGLE_THREADED_VMS
  obj = find_symkey_from_UTF_8_string_lockfree (str, subtype, h);
  if (obj != ___VOID)
    return obj;
#endif

  GLOBAL_MEM_LOCK();
  obj = find_symkey_from_UTF_8_string_locked_h (str, subtype, h);
  GLOBAL_MEM_UNLOCK();

  return obj;
}


___HIDDEN ___SCMOBJ find_symkey_from_scheme_string_locked_h
   ___P((___SCMOBJ str,
         unsigned int subtype,
         ___SCMOBJ h),
        (str,
         subtype,
         h)
___SCMOBJ str;
unsigned int subtype;
___SCMOBJ h;)
{
  ___SCMOBJ tbl;
  ___SCMOBJ probe;

  tbl = symkey_table (subtype);
  probe = ___VECTORELEM(tbl, ___INT(h) % (___INT(___VECTORLENGTH(tbl))-1) + 1);

  while (probe != ___NUL)
    {
      if (___SYMKEY_HASH_FIELD(probe) == h)
        {
          ___SCMOBJ name = ___SYMKEY_NAME_FIELD(probe);
          ___SIZE_TS i = 0;
          ___SIZE_TS n = ___INT(___STRINGLENGTH(name));
          if (___INT(___STRINGLENGTH(str)) == n)
            {
              for (i=0; i<n; i++)
                if (___STRINGREF(str,___FIX(i)) != ___STRINGREF(name,___FIX(i)))
                  goto next;
              return probe;
            }
        }
    next:
      probe = ___SYMKEY_NEXT_FIELD(probe);
    }

  return ___FAL;
}


#ifndef ___SINGLE_THREADED_VMS

/*
 * Lock-free seqlock-guarded lookup for Scheme strings.
 * Returns:
 *   - interned permanent symbol/keyword on hit;
 *   - ___FAL on confirmed miss (stable even seqlock from start through ___NUL);
 *   - ___VOID if a concurrent resize was observed (caller retries under lock).
 */
___HIDDEN ___SCMOBJ find_symkey_from_scheme_string_lockfree
   ___P((___SCMOBJ str,
         unsigned int subtype,
         ___SCMOBJ h),
        (str,
         subtype,
         h)
___SCMOBJ str;
unsigned int subtype;
___SCMOBJ h;)
{
  int seq_idx = SYMKEY_SEQ_INDEX(subtype);
  ___WORD seq1 = ___GC_ATOMIC_LOAD_ACQUIRE(
    &___GSTATE->mem.symkey_resize_seq[seq_idx]);
  ___SCMOBJ tbl;
  ___SCMOBJ probe;

  if ((seq1 & 1) != 0)
    return ___VOID;

  tbl = symkey_table_acquire (subtype);
  probe = ___WORD_LOAD_ACQUIRE(
    ___CAST(___VOLATILE ___WORD*,
            &___VECTORELEM(tbl,
                           ___INT(h) % (___INT(___VECTORLENGTH(tbl))-1) + 1)));

  while (probe != ___NUL)
    {
      if (___SYMKEY_HASH_FIELD(probe) == h)
        {
          ___SCMOBJ name = ___WORD_LOAD_ACQUIRE(
            ___CAST(___VOLATILE ___WORD*, &___SYMKEY_NAME_FIELD(probe)));
          ___SIZE_TS i = 0;
          ___SIZE_TS n = ___INT(___STRINGLENGTH(name));
          if (___INT(___STRINGLENGTH(str)) == n)
            {
              for (i=0; i<n; i++)
                if (___STRINGREF(str,___FIX(i)) != ___STRINGREF(name,___FIX(i)))
                  goto next;
              return probe;
            }
        }
    next:
      probe = ___WORD_LOAD_ACQUIRE(
        ___CAST(___VOLATILE ___WORD*, &___SYMKEY_NEXT_FIELD(probe)));
      if (___GC_ATOMIC_LOAD_ACQUIRE(
            &___GSTATE->mem.symkey_resize_seq[seq_idx]) != seq1)
        return ___VOID;
    }

  if (___GC_ATOMIC_LOAD_ACQUIRE(
        &___GSTATE->mem.symkey_resize_seq[seq_idx]) != seq1)
    return ___VOID;

  return ___FAL;
}

#endif


___SCMOBJ ___find_symkey_from_scheme_string
   ___P((___SCMOBJ str,
         unsigned int subtype),
        (str,
         subtype)
___SCMOBJ str;
unsigned int subtype;)
{
  ___SCMOBJ obj;
  ___SCMOBJ h = ___hash_scheme_string (str);

#ifndef ___SINGLE_THREADED_VMS
  obj = find_symkey_from_scheme_string_lockfree (str, subtype, h);
  if (obj != ___VOID)
    return obj;
#endif

  GLOBAL_MEM_LOCK();
  obj = find_symkey_from_scheme_string_locked_h (str, subtype, h);
  GLOBAL_MEM_UNLOCK();

  return obj;
}


___SCMOBJ ___make_symkey_from_UTF_8_string
   ___P((___UTF_8STRING str,
         unsigned int subtype),
        (str,
         subtype)
___UTF_8STRING str;
unsigned int subtype;)
{
  ___SCMOBJ obj;
  ___SCMOBJ h = ___hash_UTF_8_string (str);

  if (h < ___FIX(0))
    return h;

#ifndef ___SINGLE_THREADED_VMS
  obj = find_symkey_from_UTF_8_string_lockfree (str, subtype, h);
  if (obj != ___FAL && obj != ___VOID)
    return obj;

  if (obj == ___VOID)
    {
      GLOBAL_MEM_LOCK();
      obj = find_symkey_from_UTF_8_string_locked_h (str, subtype, h);
      GLOBAL_MEM_UNLOCK();
    }
#else
  GLOBAL_MEM_LOCK();
  obj = find_symkey_from_UTF_8_string_locked_h (str, subtype, h);
  GLOBAL_MEM_UNLOCK();
#endif

  if (obj == ___FAL)
    {
      ___SCMOBJ name;
      ___SCMOBJ err;

      if ((err = ___NONNULLUTF_8STRING_to_SCMOBJ
                   (NULL, /* allocate as permanent object */
                    str,
                    &name,
                    -1))
          != ___FIX(___NO_ERR))
        return err;

      GLOBAL_MEM_LOCK();
      obj = find_symkey_from_UTF_8_string_locked_h (str, subtype, h);
      if (obj == ___FAL)
        obj = new_symkey_locked (name, subtype);
      GLOBAL_MEM_UNLOCK();
    }

  return obj;
}


___SCMOBJ ___make_symkey_from_scheme_string
   ___P((___SCMOBJ str,
         unsigned int subtype),
        (str,
         subtype)
___SCMOBJ str;
unsigned int subtype;)
{
  ___SCMOBJ obj;
  ___SCMOBJ h = ___hash_scheme_string (str);

#ifndef ___SINGLE_THREADED_VMS
  obj = find_symkey_from_scheme_string_lockfree (str, subtype, h);
  if (obj != ___FAL && obj != ___VOID)
    return obj;
#endif

  GLOBAL_MEM_LOCK();

  obj = find_symkey_from_scheme_string_locked_h (str, subtype, h);

  if (obj == ___FAL)
    {
      ___SIZE_T n = ___INT(___STRINGLENGTH(str));
      ___SCMOBJ name = alloc_scmobj_perm_locked (___sSTRING, n<<___LCS);

      if (___FIXNUMP(name))
        obj = name;
      else
        {
          memmove (___BODY_AS(name,___tSUBTYPED),
                   ___BODY_AS(str,___tSUBTYPED),
                   n<<___LCS);

          obj = new_symkey_locked (name, subtype);
        }
    }

  GLOBAL_MEM_UNLOCK();

  return obj;
}


void ___for_each_symkey
   ___P((unsigned int subtype,
         void (*visit) (___SCMOBJ symkey, void *data),
         void *data),
        (subtype,
         visit,
         data)
unsigned int subtype;
void (*visit) ();
void *data;)
{
  ___SCMOBJ tbl;
  int i;

  GLOBAL_MEM_LOCK();

  tbl = symkey_table (subtype);

  for (i=___INT(___VECTORLENGTH(tbl))-1; i>0; i--)
    {
      ___SCMOBJ probe = ___VECTORELEM(tbl, i);

      while (probe != ___NUL)
        {
          visit (probe, data);
          probe = ___SYMKEY_NEXT_FIELD(probe);
        }
    }

  GLOBAL_MEM_UNLOCK();
}


