/*---------------------------------------------------------------------------*/

/*
 * Barriered GC hash table operations (ref, set, union-find, rehash) plus
 * legacy ABI entrypoints preserving existing calling conventions.
 */

#define GCHT_SET_SLOT_PS(ps, ht, idx, val) \
  do { \
    ___SCMOBJ ___ht_v = (val); \
    ___WORD *___ht_s = &___FIELD(WEAK, (ht), (idx)); \
    if ((ps) != 0) \
      ___GC_STORE_SLOT((ps), (ht), ___ht_s, ___ht_v); \
    else if (___MEM_ALLOCATED(___ht_v)) \
      ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, ___ht_s), ___ht_v); \
    else \
      ___WORD_STORE_RELAXED(___CAST(___VOLATILE ___WORD*, ___ht_s), ___ht_v); \
  } while (0)


static inline void gc_hash_table_zero_gc_check_mut
   ___P((___processor_state ___ps,
         ___SCMOBJ ht),
        (___ps,
         ht)
___processor_state ___ps;
___SCMOBJ ht;)
{
  if (___EXPECT_FALSE(___ps != 0 && ___ps->zero_gc_region_active_ != 0))
    {
      ___WORD *body = ___BODY_AS(ht, ___tSUBTYPED);
      ___WORD *hdr = body - 1;
      ___SIZE_TS total_words = 1 + ___HD_WORDS(*hdr);
      if (hdr < ___ps->zero_gc_arena_base_ ||
          hdr >= ___ps->zero_gc_arena_end_ ||
          total_words > ___CAST(___SIZE_TS, ___ps->zero_gc_arena_end_ - hdr))
        ___EXT(___zero_gc_region_trap) (___ps, ___ZERO_GC_VIOLATION_WRITE_BARRIER);
    }
}


___HIDDEN void gc_hash_table_rehash_barriered_ps
   ___P((___processor_state ___ps,
         ___SCMOBJ ht),
        (___ps,
         ht)
___processor_state ___ps;
___SCMOBJ ht;)
{
  ___SIZE_TS size2 = ___INT(___GCHASHTABLELENGTH(ht)) - ___GCHASHTABLE_KEY0;
  ___WORD *keys_start = &___FIELD(WEAK, ht, ___GCHASHTABLE_KEY0);
  ___BOOL in_zero_gc = (___ps != 0 && ___ps->zero_gc_region_active_ != 0);

  /* Shade strong pre-rehash slots BEFORE mutating table entries so concurrent
   * SATB markers never miss strong keys/values relocated across scan cursors,
   * while respecting WEAK_KEYS / WEAK_VALS so weak entries are never pinned
   * alive solely by an in-situ rehash. Zero-GC enclave-local tables have
   * already passed arena confinement and do not participate in outer SATB/card
   * state. */
  if (!in_zero_gc && ___ps != 0 && size2 > 0 && ___ps->mem.satb_active_ != 0)
    {
      int hflags = ___INT(___WORD_LOAD_ACQUIRE(
        ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_FLAGS_FIELD(ht))));
      ___BOOL strong_k =
        ((hflags & ___GCHASHTABLE_FLAG_WEAK_KEYS) == 0 &&
         (hflags & ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS) != 0);
      ___BOOL strong_v = ((hflags & ___GCHASHTABLE_FLAG_WEAK_VALS) == 0);
      if (strong_k && strong_v)
        ___gc_satb_barrier_range (___ps, keys_start, size2);
      else if (strong_k || strong_v)
        {
          ___SIZE_TS si;
          for (si = 0; si < size2; si += 2)
            {
              if (strong_k)
                {
                  ___SCMOBJ kv = ___WORD_LOAD_ACQUIRE(
                    ___CAST(___VOLATILE ___WORD*, keys_start + si));
                  if (___MEM_ALLOCATED(kv))
                    ___gc_satb_barrier_val (___ps, kv);
                }
              if (strong_v)
                {
                  ___SCMOBJ vv = ___WORD_LOAD_ACQUIRE(
                    ___CAST(___VOLATILE ___WORD*, keys_start + si + 1));
                  if (___MEM_ALLOCATED(vv))
                    ___gc_satb_barrier_val (___ps, vv);
                }
            }
        }
    }

  gc_hash_table_rehash_in_situ (ht);

  /* Dirty all cards covered by the rehashed table AFTER entries move so any
   * young key/value relocated onto a previously clean card is traced on Minor GC. */
  if (!in_zero_gc && ___ps != 0 && size2 > 0)
    {
      ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
      ___gc_write_barrier_range (___ps, ht, keys_start, size2);
    }
}


/*
 * Acquire safe access to a GC hash table without ever spinning on active
 * reader cursors (which would deadlock both re-entrant table-for-each
 * callbacks and SMP STW GC barriers when a cursor holder pauses at a GC
 * safepoint):
 * - Fast path (KEY_MOVED == 0 && REHASHING == 0): returns 0 (canonical hash).
 * - If REHASHING == 1: spin only for the bounded C rehash critical section.
 * - If cursor_count == 0: claim REHASHING, rehash in-situ, return 0.
 * - If cursor_count > 0: pin CURSOR_UNIT (excluding concurrent in-situ
 *   rehash), keep KEY_MOVED set, and return 1 so caller uses an in-place
 *   linear scan without moving slots or flipping tag bits.
 */
___HIDDEN ___BOOL gc_hash_table_prepare_cursor_safe_ps
   ___P((___processor_state ___ps,
         ___SCMOBJ ht),
        (___ps,
         ht)
___processor_state ___ps;
___SCMOBJ ht;)
{
  ___VOLATILE ___WORD *flags_ptr =
    ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_FLAGS_FIELD(ht));
  ___WORD flags = ___WORD_LOAD_ACQUIRE(flags_ptr);

  if (___FIXZEROP(___FIXAND(flags,
                            ___FIX(___GCHASHTABLE_FLAG_KEY_MOVED |
                                   ___GCHASHTABLE_FLAG_REHASHING))))
    return 0;

  /* Fail closed BEFORE mutating REHASHING or CURSOR_UNIT on an external
   * table inside a Zero-GC enclave so ___THROW can never leak lock bits. */
  gc_hash_table_zero_gc_check_mut (___ps, ht);

  for (;;)
    {
      flags = ___WORD_LOAD_ACQUIRE(flags_ptr);
      if (___FIXZEROP(___FIXAND(flags,
                                ___FIX(___GCHASHTABLE_FLAG_KEY_MOVED |
                                       ___GCHASHTABLE_FLAG_REHASHING))))
        return 0;
      if (!___FIXZEROP(___FIXAND(flags,
                                 ___FIX(___GCHASHTABLE_FLAG_REHASHING))))
        {
          ___CPU_RELAX();
          continue;
        }
      if ((___INT(flags) >> ___GCHASHTABLE_CURSOR_SHIFT) == 0)
        {
          ___WORD want =
            ___FIXIOR(flags, ___FIX(___GCHASHTABLE_FLAG_REHASHING));
          if (___WORD_CAS_ACQUIRE(flags_ptr, flags, want))
            {
              gc_hash_table_rehash_barriered_ps (___ps, ht);
              return 0;
            }
        }
      else
        {
          ___WORD want =
            ___FIXADD(flags, ___FIX(___GCHASHTABLE_CURSOR_UNIT));
          if (___WORD_CAS_ACQUIRE(flags_ptr, flags, want))
            return 1;
        }
    }
}


___HIDDEN void gc_hash_table_rehash_exclusive_ps
   ___P((___processor_state ___ps,
         ___SCMOBJ ht),
        (___ps,
         ht)
___processor_state ___ps;
___SCMOBJ ht;)
{
  ___VOLATILE ___WORD *flags_ptr =
    ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_FLAGS_FIELD(ht));

  gc_hash_table_zero_gc_check_mut (___ps, ht);

  for (;;)
    {
      ___WORD flags = ___WORD_LOAD_ACQUIRE(flags_ptr);
      if (___FIXZEROP(___FIXAND(flags,
                                ___FIX(___GCHASHTABLE_FLAG_KEY_MOVED |
                                       ___GCHASHTABLE_FLAG_REHASHING))))
        return;
      if (!___FIXZEROP(___FIXAND(flags,
                                 ___FIX(___GCHASHTABLE_FLAG_REHASHING))) ||
          (___INT(flags) >> ___GCHASHTABLE_CURSOR_SHIFT) != 0)
        {
          ___CPU_RELAX();
          continue;
        }
      if (___WORD_CAS_ACQUIRE(flags_ptr,
                              flags,
                              ___FIXIOR(flags, ___FIX(___GCHASHTABLE_FLAG_REHASHING))))
        {
          gc_hash_table_rehash_barriered_ps (___ps, ht);
          return;
        }
    }
}


___EXP_FUNC(___SCMOBJ,___gc_hash_table_ref_ps)
   ___P((___processor_state ___ps,
         ___SCMOBJ ht,
         ___SCMOBJ key),
        (___ps,
         ht,
         key)
___processor_state ___ps;
___SCMOBJ ht;
___SCMOBJ key;)
{
  int size2;
  int probe2;
  int step2;
  ___SCMOBJ obj;
  ___SCMOBJ result = ___UNUSED;
  ___VOLATILE ___WORD *flags_ptr =
    ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_FLAGS_FIELD(ht));
  ___BOOL pinned = gc_hash_table_prepare_cursor_safe_ps (___ps, ht);

  size2 = ___INT(___GCHASHTABLELENGTH(ht)) - ___GCHASHTABLE_KEY0;
  ___GCHASHTABLE_HASH_STEP(probe2, step2, key, size2>>1);
  probe2 <<= 1;
  step2 <<= 1;
  obj = ___FIELD(WEAK,ht, probe2+___GCHASHTABLE_KEY0);

  if (___EQP(obj,key))
    result = ___FIELD(WEAK, ht, probe2+___GCHASHTABLE_VAL0);
  else if (!___EQP(obj,___UNUSED))
    {
      for (;;)
        {
          probe2 -= step2;
          if (probe2 < 0)
            probe2 += size2;
          obj = ___FIELD(WEAK, ht, probe2+___GCHASHTABLE_KEY0);

          if (___EQP(obj,key))
            {
              result = ___FIELD(WEAK, ht, probe2+___GCHASHTABLE_VAL0);
              break;
            }
          else if (___EQP(obj,___UNUSED))
            break;
        }
    }

  if (pinned)
    {
      if (___EQP(result, ___UNUSED))
        {
          int i;
          for (i=0; i<size2; i+=2)
            if (___EQP(___FIELD(WEAK, ht, i+___GCHASHTABLE_KEY0), key))
              {
                result = ___FIELD(WEAK, ht, i+___GCHASHTABLE_VAL0);
                break;
              }
        }
      ___WORD_FETCH_ADD_RELEASE(flags_ptr,
                                -___FIX(___GCHASHTABLE_CURSOR_UNIT));
    }

  return result;
}


___SCMOBJ ___gc_hash_table_ref
   ___P((___SCMOBJ ht,
         ___SCMOBJ key),
        (ht,
         key)
___SCMOBJ ht;
___SCMOBJ key;)
{
  return ___gc_hash_table_ref_ps (___PSTATE, ht, key);
}


___EXP_FUNC(___SCMOBJ,___gc_hash_table_set_ps)
   ___P((___processor_state ___ps,
         ___SCMOBJ ht,
         ___SCMOBJ key,
         ___SCMOBJ val),
        (___ps,
         ht,
         key,
         val)
___processor_state ___ps;
___SCMOBJ ht;
___SCMOBJ key;
___SCMOBJ val;)
{
  int size2;
  int probe2;
  int step2;
  ___SCMOBJ obj;
  ___VOLATILE ___WORD *flags_ptr =
    ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_FLAGS_FIELD(ht));
  ___BOOL pinned;

  gc_hash_table_zero_gc_check_mut (___ps, ht);
  pinned = gc_hash_table_prepare_cursor_safe_ps (___ps, ht);
  if (___ps != 0)
    ___ps->mem.young_weak_alloc_ = 1;

  size2 = ___INT(___GCHASHTABLELENGTH(ht)) - ___GCHASHTABLE_KEY0;

  if (___EXPECT_FALSE(pinned))
    {
      /* Active reader cursor(s) exist while KEY_MOVED is set: mutate in-place
       * via linear scan without relocating existing entries or flipping key
       * MEM_ALLOCATED tags, keeping KEY_MOVED set until cursors unpin. */
      int i;
      int found2 = -1;
      int deleted2 = -1;
      int unused2 = -1;
      ___SCMOBJ ret = ___FAL;

      for (i = 0; i < size2; i += 2)
        {
          obj = ___FIELD(WEAK, ht, i + ___GCHASHTABLE_KEY0);
          if (___EQP(obj, key))
            {
              found2 = i;
              break;
            }
          if (deleted2 < 0 && ___EQP(obj, ___DELETED))
            deleted2 = i;
          else if (unused2 < 0 && ___EQP(obj, ___UNUSED))
            unused2 = i;
        }

      if (!___EQP(val, ___ABSENT))
        {
          if (found2 >= 0)
            {
              GCHT_SET_SLOT_PS(___ps, ht, found2 + ___GCHASHTABLE_VAL0, val);
            }
          else if (deleted2 >= 0)
            {
              GCHT_SET_SLOT_PS(___ps, ht, deleted2 + ___GCHASHTABLE_KEY0, key);
              GCHT_SET_SLOT_PS(___ps, ht, deleted2 + ___GCHASHTABLE_VAL0, val);
              ___WORD_STORE_RELAXED(
                ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_COUNT_FIELD(ht)),
                ___FIXADD(___GCHASHTABLE_COUNT_FIELD(ht), ___FIX(1)));
            }
          else if (unused2 >= 0)
            {
              ___SCMOBJ ___ht_free;
              GCHT_SET_SLOT_PS(___ps, ht, unused2 + ___GCHASHTABLE_KEY0, key);
              GCHT_SET_SLOT_PS(___ps, ht, unused2 + ___GCHASHTABLE_VAL0, val);
              ___WORD_STORE_RELAXED(
                ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_COUNT_FIELD(ht)),
                ___FIXADD(___GCHASHTABLE_COUNT_FIELD(ht), ___FIX(1)));
              ___ht_free = ___FIXSUB(___GCHASHTABLE_FREE_FIELD(ht), ___FIX(1));
              ___WORD_STORE_RELAXED(
                ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_FREE_FIELD(ht)),
                ___ht_free);
              if (___FIXNEGATIVEP(___ht_free))
                ret = ___TRU;
            }
          else
            {
              ret = ___TRU;
            }
        }
      else if (found2 >= 0)
        {
          ___SCMOBJ ___ht_cnt;
          GCHT_SET_SLOT_PS(___ps, ht, found2 + ___GCHASHTABLE_KEY0, ___DELETED);
          GCHT_SET_SLOT_PS(___ps, ht, found2 + ___GCHASHTABLE_VAL0, ___UNUSED);
          ___ht_cnt = ___FIXSUB(___GCHASHTABLE_COUNT_FIELD(ht), ___FIX(1));
          ___WORD_STORE_RELAXED(
            ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_COUNT_FIELD(ht)),
            ___ht_cnt);
          if (___FIXLT(___ht_cnt, ___GCHASHTABLE_MIN_COUNT_FIELD(ht)))
            ret = ___TRU;
        }

      ___WORD_FETCH_ADD_RELEASE(flags_ptr,
                                -___FIX(___GCHASHTABLE_CURSOR_UNIT));
      return ret;
    }

  ___GCHASHTABLE_HASH_STEP(probe2, step2, key, size2>>1);
  probe2 <<= 1;
  step2 <<= 1;
  obj = ___FIELD(WEAK, ht, probe2+___GCHASHTABLE_KEY0);

  if (!___EQP(val,___ABSENT))
    {
      if (___EQP(obj,key))
        {
        replace_entry:
          GCHT_SET_SLOT_PS(___ps, ht, probe2+___GCHASHTABLE_VAL0, val);
        }
      else if (___EQP(obj,___UNUSED))
        {
        add_entry:
          GCHT_SET_SLOT_PS(___ps, ht, probe2+___GCHASHTABLE_KEY0, key);
          GCHT_SET_SLOT_PS(___ps, ht, probe2+___GCHASHTABLE_VAL0, val);
          ___WORD_STORE_RELAXED(
            ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_COUNT_FIELD(ht)),
            ___FIXADD(___GCHASHTABLE_COUNT_FIELD(ht), ___FIX(1)));
          {
            ___SCMOBJ ___ht_free =
              ___FIXSUB(___GCHASHTABLE_FREE_FIELD(ht), ___FIX(1));
            ___WORD_STORE_RELAXED(
              ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_FREE_FIELD(ht)),
              ___ht_free);
            if (___FIXNEGATIVEP(___ht_free))
              return ___TRU;
          }
        }
      else
        {
          int deleted2 = -1;

          for (;;)
            {
              if (deleted2 < 0 && ___EQP(obj,___DELETED))
                deleted2 = probe2;

              probe2 -= step2;
              if (probe2 < 0)
                probe2 += size2;
              obj = ___FIELD(WEAK, ht, probe2+___GCHASHTABLE_KEY0);

              if (___EQP(obj,key))
                goto replace_entry;

              if (___EQP(obj,___UNUSED))
                {
                  if (deleted2 < 0)
                    goto add_entry;

                  GCHT_SET_SLOT_PS(___ps, ht, deleted2+___GCHASHTABLE_KEY0, key);
                  GCHT_SET_SLOT_PS(___ps, ht, deleted2+___GCHASHTABLE_VAL0, val);
                  ___WORD_STORE_RELAXED(
                    ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_COUNT_FIELD(ht)),
                    ___FIXADD(___GCHASHTABLE_COUNT_FIELD(ht), ___FIX(1)));

                  break;
                }
            }
        }
    }
  else
    {
      if (___EQP(obj,key))
        {
        delete_entry:
          GCHT_SET_SLOT_PS(___ps, ht, probe2+___GCHASHTABLE_KEY0, ___DELETED);
          GCHT_SET_SLOT_PS(___ps, ht, probe2+___GCHASHTABLE_VAL0, ___UNUSED);
          {
            ___SCMOBJ ___ht_cnt =
              ___FIXSUB(___GCHASHTABLE_COUNT_FIELD(ht), ___FIX(1));
            ___WORD_STORE_RELAXED(
              ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_COUNT_FIELD(ht)),
              ___ht_cnt);
            if (___FIXLT(___ht_cnt, ___GCHASHTABLE_MIN_COUNT_FIELD(ht)))
              return ___TRU;
          }
        }
      else if (!___EQP(obj,___UNUSED))
        {
          for (;;)
            {
              probe2 -= step2;
              if (probe2 < 0)
                probe2 += size2;
              obj = ___FIELD(WEAK, ht, probe2+___GCHASHTABLE_KEY0);

              if (___EQP(obj,key))
                goto delete_entry;

              if (___EQP(obj,___UNUSED))
                break;
            }
        }
    }

  return ___FAL;
}


___SCMOBJ ___gc_hash_table_set
   ___P((___SCMOBJ ht,
         ___SCMOBJ key,
         ___SCMOBJ val),
        (ht,
         key,
         val)
___SCMOBJ ht;
___SCMOBJ key;
___SCMOBJ val;)
{
  return ___gc_hash_table_set_ps (___PSTATE, ht, key, val);
}


#define FIND_COMPRESS_KEY(ps,key,key_probe2,key_step2,obj,k,k_probe2,k_prev2,k_step2,o,k_p2) \
do {                                                                          \
  ___GCHASHTABLE_HASH_STEP(key_probe2,key_step2,key,size2>>1);                \
  key_probe2 <<= 1;                                                           \
  key_step2 <<= 1;                                                            \
  obj = ___FIELD(WEAK, ht, key_probe2+___GCHASHTABLE_KEY0);                   \
                                                                              \
  while (!(___EQP(obj,key) || ___EQP(obj,___UNUSED)))                         \
    {                                                                         \
      key_probe2 -= key_step2;                                                \
      if (key_probe2 < 0)                                                     \
        key_probe2 += size2;                                                  \
      obj = ___FIELD(WEAK, ht, key_probe2+___GCHASHTABLE_KEY0);               \
    }                                                                         \
                                                                              \
  if (___EQP(obj,key))                                                        \
    {                                                                         \
      k = ___FIELD(WEAK, ht, key_probe2+___GCHASHTABLE_VAL0);                 \
                                                                              \
      if (___SPECIALP(k))                                                     \
        {                                                                     \
          k_probe2 = key_probe2;                                              \
        }                                                                     \
      else                                                                    \
        {                                                                     \
          ___SCMOBJ k_prev2 = key_probe2;                                     \
                                                                              \
          for (;;)                                                            \
            {                                                                 \
              if (___FIXNUMP(k))                                              \
                {                                                             \
                  k_probe2 = ___INT(k);                                       \
                }                                                             \
              else                                                            \
                {                                                             \
                  ___SCMOBJ o;                                                \
                  ___SCMOBJ k_step2;                                          \
                  ___GCHASHTABLE_HASH_STEP(k_probe2,k_step2,k,size2>>1);      \
                  k_probe2 <<= 1;                                             \
                  k_step2 <<= 1;                                              \
                  o = ___FIELD(WEAK, ht, k_probe2+___GCHASHTABLE_KEY0);       \
                                                                              \
                  while (!___EQP(o,k))                                        \
                    {                                                         \
                      k_probe2 -= k_step2;                                    \
                      if (k_probe2 < 0)                                       \
                        k_probe2 += size2;                                    \
                      o = ___FIELD(WEAK, ht, k_probe2+___GCHASHTABLE_KEY0);   \
                    }                                                         \
                }                                                             \
                                                                              \
              k = ___FIELD(WEAK, ht, k_probe2+___GCHASHTABLE_VAL0);           \
                                                                              \
              if (___SPECIALP(k))                                             \
                break;                                                        \
                                                                              \
              GCHT_SET_SLOT_PS((ps), ht, k_probe2+___GCHASHTABLE_VAL0, ___FIX(k_prev2)); \
              k_prev2 = k_probe2;                                             \
            }                                                                 \
                                                                              \
          for (;;)                                                            \
            {                                                                 \
              ___SCMOBJ k_p2 = ___INT(___FIELD(WEAK, ht, k_prev2+___GCHASHTABLE_VAL0)); \
              GCHT_SET_SLOT_PS((ps), ht, k_prev2+___GCHASHTABLE_VAL0, ___FIX(k_probe2)); \
              if (k_prev2 == key_probe2)                                      \
                break;                                                        \
              k_prev2 = k_p2;                                                 \
            }                                                                 \
        }                                                                     \
    }                                                                         \
 } while (0)


___EXP_FUNC(___SCMOBJ,___gc_hash_table_union_find_ps)
   ___P((___processor_state ___ps,
         ___SCMOBJ ht,
         ___SCMOBJ key1,
         ___SCMOBJ key2,
         ___BOOL find),
        (___ps,
         ht,
         key1,
         key2,
         find)
___processor_state ___ps;
___SCMOBJ ht;
___SCMOBJ key1;
___SCMOBJ key2;
___BOOL find;)
{
  int size2;
  ___SCMOBJ key1_probe2;
  ___SCMOBJ key1_step2;
  ___SCMOBJ key2_probe2;
  ___SCMOBJ key2_step2;
  ___SCMOBJ allocated;
  ___SCMOBJ obj1;
  ___SCMOBJ obj2;
  ___SCMOBJ k1 = ___FIX(0);
  ___SCMOBJ k1_probe2 = ___FIX(0);
  ___SCMOBJ k2 = ___FIX(0);
  ___SCMOBJ k2_probe2 = ___FIX(0);

  gc_hash_table_rehash_exclusive_ps (___ps, ht);
  if (___ps != 0)
    ___ps->mem.young_weak_alloc_ = 1;

  size2 = ___INT(___GCHASHTABLELENGTH(ht)) - ___GCHASHTABLE_KEY0;

  FIND_COMPRESS_KEY(___ps,
                    key1,
                    key1_probe2,
                    key1_step2,
                    obj1,
                    k1,
                    k1_probe2,
                    k1_prev2,
                    k1_step2,
                    o1,
                    k1_p2);

  FIND_COMPRESS_KEY(___ps,
                    key2,
                    key2_probe2,
                    key2_step2,
                    obj2,
                    k2,
                    k2_probe2,
                    k2_prev2,
                    k2_step2,
                    o2,
                    k2_p2);

  if (___EQP(obj1,key1))
    {
      if (___EQP(obj2,key2))
        {
          if (k1_probe2 == k2_probe2)
            return ___FIX(0);

          if (find)
            return ___FIX(1);

          k1 = ___INT(k1);
          k2 = ___INT(k2);

          if (k1 > k2)
            {
              GCHT_SET_SLOT_PS(___ps, ht, k1_probe2+___GCHASHTABLE_VAL0, ___SPECIAL(k1+k2));
              GCHT_SET_SLOT_PS(___ps, ht, k2_probe2+___GCHASHTABLE_VAL0, ___FIX(k1_probe2));
            }
          else
            {
              GCHT_SET_SLOT_PS(___ps, ht, k2_probe2+___GCHASHTABLE_VAL0, ___SPECIAL(k1+k2));
              GCHT_SET_SLOT_PS(___ps, ht, k1_probe2+___GCHASHTABLE_VAL0, ___FIX(k2_probe2));
            }

          return ___FIX(1);
        }
      else
        {
          if (find)
            return ___FIX(3);

          k1 = ___INT(k1);

          GCHT_SET_SLOT_PS(___ps, ht, k1_probe2+___GCHASHTABLE_VAL0, ___SPECIAL(k1+1));
          GCHT_SET_SLOT_PS(___ps, ht, key2_probe2+___GCHASHTABLE_KEY0, key2);
          GCHT_SET_SLOT_PS(___ps, ht, key2_probe2+___GCHASHTABLE_VAL0, ___FIX(k1_probe2));
          allocated = 1;
        }
    }
  else
    {
      if (___EQP(obj2,key2))
        {
          if (find)
            return ___FIX(3);

          k2 = ___INT(k2);

          GCHT_SET_SLOT_PS(___ps, ht, k2_probe2+___GCHASHTABLE_VAL0, ___SPECIAL(k2+1));
          GCHT_SET_SLOT_PS(___ps, ht, key1_probe2+___GCHASHTABLE_KEY0, key1);
          GCHT_SET_SLOT_PS(___ps, ht, key1_probe2+___GCHASHTABLE_VAL0, ___FIX(k2_probe2));
          allocated = 1;
        }
      else
        {
          if (find)
            return ___FIX(5);

          GCHT_SET_SLOT_PS(___ps, ht, key1_probe2+___GCHASHTABLE_KEY0, key1);
          GCHT_SET_SLOT_PS(___ps, ht, key1_probe2+___GCHASHTABLE_VAL0, ___SPECIAL(2));

          if (key1_probe2 == key2_probe2)
            {
              do
                {
                  key2_probe2 -= key2_step2;
                  if (key2_probe2 < 0)
                    key2_probe2 += size2;
                } while (!___EQP(___FIELD(WEAK, ht, key2_probe2+___GCHASHTABLE_KEY0),
                                 ___UNUSED));
            }

          GCHT_SET_SLOT_PS(___ps, ht, key2_probe2+___GCHASHTABLE_KEY0, key2);
          GCHT_SET_SLOT_PS(___ps, ht, key2_probe2+___GCHASHTABLE_VAL0, ___FIX(key1_probe2));
          allocated = 2;
        }
    }

  ___WORD_STORE_RELAXED(
    ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_COUNT_FIELD(ht)),
    ___FIXADD(___GCHASHTABLE_COUNT_FIELD(ht), ___FIX(allocated)));

  {
    ___SCMOBJ ___ht_free =
      ___FIXSUB(___GCHASHTABLE_FREE_FIELD(ht), ___FIX(allocated));
    ___WORD_STORE_RELAXED(
      ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_FREE_FIELD(ht)),
      ___ht_free);
    if (___FIXNEGATIVEP(___ht_free))
      return ___FIX(allocated*2);
    else
      return ___FIX(allocated*2+1);
  }
}


___SCMOBJ ___gc_hash_table_union_find
   ___P((___SCMOBJ ht,
         ___SCMOBJ key1,
         ___SCMOBJ key2,
         ___BOOL find),
        (ht,
         key1,
         key2,
         find)
___SCMOBJ ht;
___SCMOBJ key1;
___SCMOBJ key2;
___BOOL find;)
{
  return ___gc_hash_table_union_find_ps (___PSTATE, ht, key1, key2, find);
}


___EXP_FUNC(___SCMOBJ,___gc_hash_table_rehash_ps)
   ___P((___processor_state ___ps,
         ___SCMOBJ ht_src,
         ___SCMOBJ ht_dst),
        (___ps,
         ht_src,
         ht_dst)
___processor_state ___ps;
___SCMOBJ ht_src;
___SCMOBJ ht_dst;)
{
  ___SCMOBJ* body_src = ___BODY_AS(ht_src,___tSUBTYPED);
  ___SIZE_TS words = ___HD_WORDS(body_src[-1]);
  int size2 = words - ___GCHASHTABLE_KEY0;
  ___VOLATILE ___WORD *src_flags_ptr =
    ___CAST(___VOLATILE ___WORD*, &body_src[___GCHASHTABLE_FLAGS]);
  ___WORD src_flags;
  ___BOOL src_pinned = 0;
  int i;

  gc_hash_table_zero_gc_check_mut (___ps, ht_dst);

  if (ht_src == ht_dst)
    {
      if (gc_hash_table_prepare_cursor_safe_ps (___ps, ht_src))
        ___WORD_FETCH_ADD_RELEASE(src_flags_ptr,
                                  -___FIX(___GCHASHTABLE_CURSOR_UNIT));
      return ht_dst;
    }
  else
    {
      /* Exclude concurrent in-situ rehash (which temporarily flips key
       * MEM_ALLOCATED tag bits in-place) by pinning a reader cursor on ht_src
       * strictly after REHASHING clears. */
      gc_hash_table_zero_gc_check_mut (___ps, ht_src);
      for (;;)
        {
          src_flags = ___WORD_LOAD_ACQUIRE(src_flags_ptr);
          if (!___FIXZEROP(___FIXAND(src_flags,
                                     ___FIX(___GCHASHTABLE_FLAG_REHASHING))))
            {
              ___CPU_RELAX();
              continue;
            }
          if (___WORD_CAS_ACQUIRE(src_flags_ptr,
                                  src_flags,
                                  ___FIXADD(src_flags, ___FIX(___GCHASHTABLE_CURSOR_UNIT))))
            {
              src_pinned = 1;
              break;
            }
        }
    }

  if (___FIXZEROP(___FIXAND(src_flags,
                            ___FIX(___GCHASHTABLE_FLAG_UNION_FIND))))
    {
      ___BOOL satb_on = (___ps != 0 && ___ps->mem.satb_active_ != 0 &&
                         ___ps->zero_gc_region_active_ == 0);
      for (i=size2-2; i>=0; i-=2)
        {
          ___SCMOBJ key = body_src[i+___GCHASHTABLE_KEY0];

          if (key != ___UNUSED &&
              key != ___DELETED)
            {
              ___SCMOBJ val = body_src[i+___GCHASHTABLE_VAL0];
              if (___EXPECT_FALSE(satb_on))
                {
                  if (___MEM_ALLOCATED(key))
                    ___gc_satb_barrier_val (___ps, key);
                  if (___MEM_ALLOCATED(val))
                    ___gc_satb_barrier_val (___ps, val);
                }
              ___gc_hash_table_set_ps (___ps, ht_dst, key, val);
            }
        }
    }
  else
    {
      ___BOOL satb_on = (___ps != 0 && ___ps->mem.satb_active_ != 0 &&
                         ___ps->zero_gc_region_active_ == 0);
      for (i=size2-2; i>=0; i-=2)
        {
          ___SCMOBJ key = body_src[i+___GCHASHTABLE_KEY0];

          if (key != ___UNUSED)
            {
              ___SCMOBJ val = body_src[i+___GCHASHTABLE_VAL0];
              if (___FIXNUMP(val))
                val = body_src[___INT(val)+___GCHASHTABLE_KEY0];
              if (___EXPECT_FALSE(satb_on))
                {
                  if (___MEM_ALLOCATED(key))
                    ___gc_satb_barrier_val (___ps, key);
                  if (___MEM_ALLOCATED(val))
                    ___gc_satb_barrier_val (___ps, val);
                }
              ___gc_hash_table_set_ps (___ps, ht_dst, key, val);
            }
        }
    }

  if (src_pinned)
    ___WORD_FETCH_ADD_RELEASE(src_flags_ptr,
                              -___FIX(___GCHASHTABLE_CURSOR_UNIT));

  return ht_dst;
}


___SCMOBJ ___gc_hash_table_rehash
   ___P((___SCMOBJ ht_src,
         ___SCMOBJ ht_dst),
        (ht_src,
         ht_dst)
___SCMOBJ ht_src;
___SCMOBJ ht_dst;)
{
  return ___gc_hash_table_rehash_ps (___PSTATE, ht_src, ht_dst);
}

#undef GCHT_SET_SLOT_PS

/*---------------------------------------------------------------------------*/
