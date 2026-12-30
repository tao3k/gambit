/* File: "_conc/srfi230.h" */

/*
 * SRFI 230 (Atomic Operations) runtime primitives.
 *
 * Implements all five SRFI 230 memory orders (relaxed, acquire, release,
 * acquire-release, sequentially-consistent) over Gambit heap slots and
 * immediate fixnums/flags:
 *   - Pointer-bearing operations (`___srfi230_{store,swap,cas}_scmobj`,
 *     `___srfi230_pair_cas`) upgrade relaxed pointer publications to release
 *     on all SMP builds, mark core-private local nurseries escaped before
 *     publication, capture overwritten `oldval` for Yuasa Concurrent SATB,
 *     and invoke `___GC_WRITE_BARRIER`.
 *   - Immediate-only operations (`___srfi230_{store,swap,cas}_imm`,
 *     `___srfi230_fx_fetch_*`) skip SATB/write-barrier overhead entirely
 *     while preserving fail-closed Zero-GC enclave write trapping
 *     (`___SRFI230_PRE_WRITE_IMM`).
 *   - `atomic-pair` internal cell loads (`___srfi230_load_pair_cell`,
 *     `___srfi230_pair_cas`) enforce at least acquire ordering before
 *     dereferencing `___CAR`/`___CDR`, keeping relaxed/release `atomic-pair`
 *     operations strictly DRF-0 under C11 and TSan.
 */

#ifndef ___CONC_SRFI230_H
#define ___CONC_SRFI230_H

#include "conc_primitives.h"

#ifndef ___CONC_CPU_RELAX
#define ___CONC_CPU_RELAX() do {} while (0)
#endif

/* SRFI 230 memory order codes passed from Scheme. */
#define ___SRFI230_MO_RELAXED  0
#define ___SRFI230_MO_ACQUIRE  1
#define ___SRFI230_MO_RELEASE  2
#define ___SRFI230_MO_ACQ_REL  3
#define ___SRFI230_MO_SEQ_CST  4

/*
 * Pre-write guards:
 * - `___SRFI230_PRE_WRITE_IMM`: fail-closed Zero-GC enclave trap BEFORE
 *   modifying external heap memory on immediate-only containers (atomic-flag,
 *   atomic-fxbox). Never falsely marks `local_young_escaped_`.
 * - `___SRFI230_PRE_WRITE`: fail-closed Zero-GC enclave trap PLUS marks
 *   `local_young_escaped_ = 1` BEFORE publishing any young nursery
 *   (`___MOVABLE0`) or still (`___STILL`) object to sibling cores. Mature
 *   (`___MOVABLE1`) and permanent (`___PERM`) objects never reside in the
 *   core-private local nursery and must not poison Zero-STW local collection.
 */
#ifndef ___SRFI230_PRE_WRITE_IMM
#ifdef ___GC_WRITE_BARRIER
#define ___SRFI230_PRE_WRITE_IMM(ps, slot_ptr) \
  do { \
    if (___EXPECT_FALSE((ps)->zero_gc_region_active_ != 0)) \
      ___EXT(___gc_satb_imm_trap) ((ps), ___CAST(___WORD*, (slot_ptr))); \
  } while (0)
#else
#define ___SRFI230_PRE_WRITE_IMM(ps, slot_ptr) \
  do { (void)(ps); (void)(slot_ptr); } while (0)
#endif
#endif

#ifndef ___SRFI230_PRE_WRITE
#ifdef ___GC_WRITE_BARRIER
#define ___SRFI230_PRE_WRITE(ps, slot_ptr, newval) \
  do { \
    ___SCMOBJ ___s230_nv = (newval); \
    ___SRFI230_PRE_WRITE_IMM ((ps), (slot_ptr)); \
    if (___MEM_ALLOCATED(___s230_nv)) { \
      int ___s230_typ = ___HD_TYP(___WORD_LOAD_RELAXED( \
        ___CAST(___VOLATILE ___WORD*, ___BODY0(___s230_nv) - 1))); \
      if (___s230_typ == ___MOVABLE0 || ___s230_typ == ___STILL) \
        ___WORD_STORE_RELAXED (&(ps)->mem.local_young_escaped_, 1); \
    } \
  } while (0)
#else
#define ___SRFI230_PRE_WRITE(ps, slot_ptr, newval) \
  do { (void)(ps); (void)(slot_ptr); (void)(newval); } while (0)
#endif
#endif

#ifndef ___SRFI230_WB_STORE
#ifdef ___GC_WRITE_BARRIER
#define ___SRFI230_WB_STORE(ps, container, slot_ptr, oldval, newval) \
  do { \
    if (___EXPECT_FALSE((ps)->mem.satb_active_ != 0) && ___MEM_ALLOCATED(oldval)) \
      ___EXT(___gc_satb_barrier_val) ((ps), (oldval)); \
    ___GC_WRITE_BARRIER ((ps), (container), ___CAST(___WORD*, (slot_ptr)), (newval)); \
  } while (0)
#else
#define ___SRFI230_WB_STORE(ps, container, slot_ptr, oldval, newval) \
  do { \
    (void)(ps); (void)(container); (void)(slot_ptr); \
    (void)(oldval); (void)(newval); \
  } while (0)
#endif
#endif

#if !defined(___USE_sequential_sync) && !defined(___USE_emulated_sync) && \
    defined(__ATOMIC_RELAXED) && defined(__ATOMIC_ACQUIRE) && \
    defined(__ATOMIC_RELEASE) && defined(__ATOMIC_ACQ_REL) && \
    defined(__ATOMIC_SEQ_CST)
#define ___SRFI230_USE_GCC_ATOMICS 1
#endif

___CONC_ALWAYS_INLINE void ___srfi230_fence
   ___P((int mo), (mo) int mo;)
{
#ifdef ___SRFI230_USE_GCC_ATOMICS
  switch (mo)
    {
    case ___SRFI230_MO_RELAXED:
      break;
    case ___SRFI230_MO_ACQUIRE:
      __atomic_thread_fence (__ATOMIC_ACQUIRE);
      break;
    case ___SRFI230_MO_RELEASE:
      __atomic_thread_fence (__ATOMIC_RELEASE);
      break;
    case ___SRFI230_MO_ACQ_REL:
      __atomic_thread_fence (__ATOMIC_ACQ_REL);
      break;
    default:
      __atomic_thread_fence (__ATOMIC_SEQ_CST);
      break;
    }
#else
  if (mo != ___SRFI230_MO_RELAXED)
    ___SHARED_MEMORY_BARRIER ();
#endif
}

___CONC_ALWAYS_INLINE ___SCMOBJ ___srfi230_load_scmobj
   ___P((___SCMOBJ *slot, int mo), (slot, mo) ___SCMOBJ *slot; int mo;)
{
#ifdef ___SRFI230_USE_GCC_ATOMICS
  switch (mo)
    {
    case ___SRFI230_MO_RELAXED:
    case ___SRFI230_MO_RELEASE:
      return __atomic_load_n (slot, __ATOMIC_RELAXED);
    case ___SRFI230_MO_ACQUIRE:
    case ___SRFI230_MO_ACQ_REL:
      return __atomic_load_n (slot, __ATOMIC_ACQUIRE);
    default:
      return __atomic_load_n (slot, __ATOMIC_SEQ_CST);
    }
#else
  if (mo == ___SRFI230_MO_RELAXED || mo == ___SRFI230_MO_RELEASE)
    return ___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED (___CAST(___VOLATILE ___WORD*, slot)));
  return ___CAST(___SCMOBJ, ___WORD_LOAD_ACQUIRE (___CAST(___VOLATILE ___WORD*, slot)));
#endif
}

/*
 * Load the internal immutable (car . cdr) cell of an atomic-pair.
 * Always enforces at least ACQUIRE ordering so subsequent ___CAR/___CDR reads
 * establish a C11/TSan happens-before edge with the writer's RELEASE store.
 */
___CONC_ALWAYS_INLINE ___SCMOBJ ___srfi230_load_pair_cell
   ___P((___SCMOBJ *slot, int mo), (slot, mo) ___SCMOBJ *slot; int mo;)
{
  return ___srfi230_load_scmobj (slot,
                                 (mo == ___SRFI230_MO_SEQ_CST)
                                   ? ___SRFI230_MO_SEQ_CST
                                   : ___SRFI230_MO_ACQUIRE);
}

/*
 * Immediate-only atomic store / swap / CAS for atomic-flag and atomic-fxbox.
 * Zero SATB oldval capture and zero generational write-barrier overhead;
 * still enforces fail-closed Zero-GC enclave write isolation.
 */
___CONC_ALWAYS_INLINE void ___srfi230_store_imm
   ___P((___processor_state ___ps, ___SCMOBJ *slot, ___SCMOBJ val, int mo),
        (___ps, slot, val, mo)
        ___processor_state ___ps; ___SCMOBJ *slot; ___SCMOBJ val; int mo;)
{
  ___SRFI230_PRE_WRITE_IMM (___ps, slot);
#ifdef ___SRFI230_USE_GCC_ATOMICS
  switch (mo)
    {
    case ___SRFI230_MO_RELAXED:
    case ___SRFI230_MO_ACQUIRE:
      __atomic_store_n (slot, val, __ATOMIC_RELAXED);
      break;
    case ___SRFI230_MO_RELEASE:
    case ___SRFI230_MO_ACQ_REL:
      __atomic_store_n (slot, val, __ATOMIC_RELEASE);
      break;
    default:
      __atomic_store_n (slot, val, __ATOMIC_SEQ_CST);
      break;
    }
#else
  if (mo == ___SRFI230_MO_RELAXED || mo == ___SRFI230_MO_ACQUIRE)
    ___WORD_STORE_RELAXED (___CAST(___VOLATILE ___WORD*, slot), ___CAST(___WORD, val));
  else if (mo == ___SRFI230_MO_RELEASE || mo == ___SRFI230_MO_ACQ_REL)
    ___WORD_STORE_RELEASE (___CAST(___VOLATILE ___WORD*, slot), ___CAST(___WORD, val));
  else
    {
      ___WORD_STORE_RELEASE (___CAST(___VOLATILE ___WORD*, slot), ___CAST(___WORD, val));
      ___SHARED_MEMORY_BARRIER ();
    }
#endif
}

___CONC_ALWAYS_INLINE ___SCMOBJ ___srfi230_swap_imm
   ___P((___processor_state ___ps, ___SCMOBJ *slot, ___SCMOBJ val, int mo),
        (___ps, slot, val, mo)
        ___processor_state ___ps; ___SCMOBJ *slot; ___SCMOBJ val; int mo;)
{
  ___SRFI230_PRE_WRITE_IMM (___ps, slot);
#ifdef ___SRFI230_USE_GCC_ATOMICS
  switch (mo)
    {
    case ___SRFI230_MO_RELAXED:
      return __atomic_exchange_n (slot, val, __ATOMIC_RELAXED);
    case ___SRFI230_MO_ACQUIRE:
      return __atomic_exchange_n (slot, val, __ATOMIC_ACQUIRE);
    case ___SRFI230_MO_RELEASE:
      return __atomic_exchange_n (slot, val, __ATOMIC_RELEASE);
    case ___SRFI230_MO_ACQ_REL:
      return __atomic_exchange_n (slot, val, __ATOMIC_ACQ_REL);
    default:
      return __atomic_exchange_n (slot, val, __ATOMIC_SEQ_CST);
    }
#else
  {
    ___SCMOBJ oldval = ___CAST(___SCMOBJ,
                               ___WORD_XCHG_RELEASE (___CAST(___VOLATILE ___WORD*, slot),
                                                     ___CAST(___WORD, val)));
    if (mo == ___SRFI230_MO_SEQ_CST)
      ___SHARED_MEMORY_BARRIER ();
    return oldval;
  }
#endif
}

___CONC_ALWAYS_INLINE ___SCMOBJ ___srfi230_cas_imm
   ___P((___processor_state ___ps, ___SCMOBJ *slot,
         ___SCMOBJ expected, ___SCMOBJ desired, int mo),
        (___ps, slot, expected, desired, mo)
        ___processor_state ___ps; ___SCMOBJ *slot;
        ___SCMOBJ expected; ___SCMOBJ desired; int mo;)
{
  ___SCMOBJ prev = expected;
  ___SRFI230_PRE_WRITE_IMM (___ps, slot);
#ifdef ___SRFI230_USE_GCC_ATOMICS
  switch (mo)
    {
    case ___SRFI230_MO_RELAXED:
      (void)__atomic_compare_exchange_n (slot, &prev, desired, 0,
                                         __ATOMIC_RELAXED, __ATOMIC_RELAXED);
      break;
    case ___SRFI230_MO_ACQUIRE:
      (void)__atomic_compare_exchange_n (slot, &prev, desired, 0,
                                         __ATOMIC_ACQUIRE, __ATOMIC_ACQUIRE);
      break;
    case ___SRFI230_MO_RELEASE:
      (void)__atomic_compare_exchange_n (slot, &prev, desired, 0,
                                         __ATOMIC_RELEASE, __ATOMIC_RELAXED);
      break;
    case ___SRFI230_MO_ACQ_REL:
      (void)__atomic_compare_exchange_n (slot, &prev, desired, 0,
                                         __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
      break;
    default:
      (void)__atomic_compare_exchange_n (slot, &prev, desired, 0,
                                         __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
      break;
    }
#else
  prev = ___CAST(___SCMOBJ,
                 ___COMPARE_AND_SWAP_WORD (___CAST(___VOLATILE ___WORD*, slot),
                                           ___CAST(___WORD, expected),
                                           ___CAST(___WORD, desired)));
#endif
  return prev;
}

___CONC_ALWAYS_INLINE void ___srfi230_store_scmobj
   ___P((___processor_state ___ps, ___SCMOBJ container, ___SCMOBJ *slot,
         ___SCMOBJ val, int mo),
        (___ps, container, slot, val, mo)
        ___processor_state ___ps; ___SCMOBJ container; ___SCMOBJ *slot;
        ___SCMOBJ val; int mo;)
{
  ___SCMOBJ oldval = ___FAL;
  ___SRFI230_PRE_WRITE (___ps, slot, val);
#ifndef ___SINGLE_THREADED_VMS
  /* Upgrade relaxed pointer publications to release on all SMP builds so
   * sibling mutators and concurrent GC scanners always observe initialized
   * object headers and fields before the published edge. */
  if ((mo == ___SRFI230_MO_RELAXED || mo == ___SRFI230_MO_ACQUIRE) &&
      ___MEM_ALLOCATED(val))
    mo = ___SRFI230_MO_RELEASE;
#endif
#ifdef ___SRFI230_USE_GCC_ATOMICS
#ifdef ___GC_WRITE_BARRIER
  if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0))
    {
      /* SATB reads the overwritten oldval's object header inside
       * ___gc_satb_barrier_val; require at least ACQUIRE to establish a C11
       * synchronizes-with edge from the producer's RELEASE publication. */
      switch (mo)
        {
        case ___SRFI230_MO_RELAXED:
        case ___SRFI230_MO_ACQUIRE:
          oldval = __atomic_exchange_n (slot, val, __ATOMIC_ACQUIRE);
          break;
        case ___SRFI230_MO_RELEASE:
        case ___SRFI230_MO_ACQ_REL:
          oldval = __atomic_exchange_n (slot, val, __ATOMIC_ACQ_REL);
          break;
        default:
          oldval = __atomic_exchange_n (slot, val, __ATOMIC_SEQ_CST);
          break;
        }
    }
  else
#endif
    {
      switch (mo)
        {
        case ___SRFI230_MO_RELAXED:
        case ___SRFI230_MO_ACQUIRE:
          __atomic_store_n (slot, val, __ATOMIC_RELAXED);
          break;
        case ___SRFI230_MO_RELEASE:
        case ___SRFI230_MO_ACQ_REL:
          __atomic_store_n (slot, val, __ATOMIC_RELEASE);
          break;
        default:
          __atomic_store_n (slot, val, __ATOMIC_SEQ_CST);
          break;
        }
    }
#else
#ifdef ___GC_WRITE_BARRIER
  if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0))
    {
      oldval = ___CAST(___SCMOBJ,
                       ___WORD_XCHG_RELEASE (___CAST(___VOLATILE ___WORD*, slot),
                                             ___CAST(___WORD, val)));
      /* Acquire-pair with the producer's release publication before SATB reads oldval's header. */
      ___SHARED_MEMORY_BARRIER ();
    }
  else
#endif
    {
      if (mo == ___SRFI230_MO_RELAXED || mo == ___SRFI230_MO_ACQUIRE)
        ___WORD_STORE_RELAXED (___CAST(___VOLATILE ___WORD*, slot), ___CAST(___WORD, val));
      else if (mo == ___SRFI230_MO_RELEASE || mo == ___SRFI230_MO_ACQ_REL)
        ___WORD_STORE_RELEASE (___CAST(___VOLATILE ___WORD*, slot), ___CAST(___WORD, val));
      else
        {
          ___WORD_STORE_RELEASE (___CAST(___VOLATILE ___WORD*, slot), ___CAST(___WORD, val));
          ___SHARED_MEMORY_BARRIER ();
        }
    }
#endif
  ___SRFI230_WB_STORE (___ps, container, slot, oldval, val);
}

___CONC_ALWAYS_INLINE ___SCMOBJ ___srfi230_swap_scmobj
   ___P((___processor_state ___ps, ___SCMOBJ container, ___SCMOBJ *slot,
         ___SCMOBJ val, int mo),
        (___ps, container, slot, val, mo)
        ___processor_state ___ps; ___SCMOBJ container; ___SCMOBJ *slot;
        ___SCMOBJ val; int mo;)
{
  ___SCMOBJ oldval;
  ___SRFI230_PRE_WRITE (___ps, slot, val);
#ifndef ___SINGLE_THREADED_VMS
  /* Upgrade pointer publication to release and returned-oldval observation to
   * acquire so both SATB header inspection and Scheme callers observe
   * initialized objects without a C11 DRF-0 data race. */
  if (___MEM_ALLOCATED(val))
    {
      if (mo == ___SRFI230_MO_RELAXED || mo == ___SRFI230_MO_ACQUIRE ||
          mo == ___SRFI230_MO_RELEASE)
        mo = ___SRFI230_MO_ACQ_REL;
    }
  else if (mo == ___SRFI230_MO_RELAXED)
    mo = ___SRFI230_MO_ACQUIRE;
  else if (mo == ___SRFI230_MO_RELEASE)
    mo = ___SRFI230_MO_ACQ_REL;
#endif
#ifdef ___SRFI230_USE_GCC_ATOMICS
  switch (mo)
    {
    case ___SRFI230_MO_RELAXED:
      oldval = __atomic_exchange_n (slot, val, __ATOMIC_RELAXED);
      break;
    case ___SRFI230_MO_ACQUIRE:
      oldval = __atomic_exchange_n (slot, val, __ATOMIC_ACQUIRE);
      break;
    case ___SRFI230_MO_RELEASE:
      oldval = __atomic_exchange_n (slot, val, __ATOMIC_RELEASE);
      break;
    case ___SRFI230_MO_ACQ_REL:
      oldval = __atomic_exchange_n (slot, val, __ATOMIC_ACQ_REL);
      break;
    default:
      oldval = __atomic_exchange_n (slot, val, __ATOMIC_SEQ_CST);
      break;
    }
#else
  oldval = ___CAST(___SCMOBJ,
                   ___WORD_XCHG_RELEASE (___CAST(___VOLATILE ___WORD*, slot),
                                         ___CAST(___WORD, val)));
  /* Establish acquire ordering before SATB or caller inspects oldval. */
  ___SHARED_MEMORY_BARRIER ();
#endif
  ___SRFI230_WB_STORE (___ps, container, slot, oldval, val);
  return oldval;
}

___CONC_ALWAYS_INLINE ___SCMOBJ ___srfi230_cas_scmobj
   ___P((___processor_state ___ps, ___SCMOBJ container, ___SCMOBJ *slot,
         ___SCMOBJ expected, ___SCMOBJ desired, int mo),
        (___ps, container, slot, expected, desired, mo)
        ___processor_state ___ps; ___SCMOBJ container; ___SCMOBJ *slot;
        ___SCMOBJ expected; ___SCMOBJ desired; int mo;)
{
  ___SCMOBJ prev = expected;
  ___BOOL ok;
  ___SRFI230_PRE_WRITE (___ps, slot, desired);
#ifndef ___SINGLE_THREADED_VMS
  /* Upgrade pointer publication to release and observed prev to acquire so
   * SATB header inspection and Scheme callers stay DRF-0 clean. */
  if (___MEM_ALLOCATED(desired))
    {
      if (mo == ___SRFI230_MO_RELAXED || mo == ___SRFI230_MO_ACQUIRE ||
          mo == ___SRFI230_MO_RELEASE)
        mo = ___SRFI230_MO_ACQ_REL;
    }
  else if (mo == ___SRFI230_MO_RELAXED)
    mo = ___SRFI230_MO_ACQUIRE;
  else if (mo == ___SRFI230_MO_RELEASE)
    mo = ___SRFI230_MO_ACQ_REL;
#endif
#ifdef ___SRFI230_USE_GCC_ATOMICS
  switch (mo)
    {
    case ___SRFI230_MO_RELAXED:
      ok = __atomic_compare_exchange_n (slot, &prev, desired, 0,
                                        __ATOMIC_RELAXED, __ATOMIC_RELAXED);
      break;
    case ___SRFI230_MO_ACQUIRE:
      ok = __atomic_compare_exchange_n (slot, &prev, desired, 0,
                                        __ATOMIC_ACQUIRE, __ATOMIC_ACQUIRE);
      break;
    case ___SRFI230_MO_RELEASE:
      ok = __atomic_compare_exchange_n (slot, &prev, desired, 0,
                                        __ATOMIC_RELEASE, __ATOMIC_RELAXED);
      break;
    case ___SRFI230_MO_ACQ_REL:
      ok = __atomic_compare_exchange_n (slot, &prev, desired, 0,
                                        __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
      break;
    default:
      ok = __atomic_compare_exchange_n (slot, &prev, desired, 0,
                                        __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
      break;
    }
#else
  prev = ___CAST(___SCMOBJ,
                 ___COMPARE_AND_SWAP_WORD (___CAST(___VOLATILE ___WORD*, slot),
                                           ___CAST(___WORD, expected),
                                           ___CAST(___WORD, desired)));
  ok = (prev == expected);
#endif
  if (ok)
    ___SRFI230_WB_STORE (___ps, container, slot, prev, desired);
  return prev;
}

/*
 * Lock-free atomic fixnum RMW operations.
 * Gambit fixnums have tag bits ___tFIXNUM == 0 (value = n << ___TB), so
 * unsigned add/sub/and/or/xor directly on the tagged ___UWORD preserve
 * the fixnum tag in a single atomic instruction with zero signed-overflow UB.
 */
#if defined(___tFIXNUM) && (___tFIXNUM != 0)
#error "SRFI 230 tagged fixnum atomic RMW requires ___tFIXNUM == 0"
#endif

#ifdef ___SRFI230_USE_GCC_ATOMICS
#define ___SRFI230_FX_RMW_BODY(GCC_OP, FALLBACK_EXPR) \
  switch (mo) \
    { \
    case ___SRFI230_MO_RELAXED: \
      prev = GCC_OP (u, a, __ATOMIC_RELAXED); \
      break; \
    case ___SRFI230_MO_ACQUIRE: \
      prev = GCC_OP (u, a, __ATOMIC_ACQUIRE); \
      break; \
    case ___SRFI230_MO_RELEASE: \
      prev = GCC_OP (u, a, __ATOMIC_RELEASE); \
      break; \
    case ___SRFI230_MO_ACQ_REL: \
      prev = GCC_OP (u, a, __ATOMIC_ACQ_REL); \
      break; \
    default: \
      prev = GCC_OP (u, a, __ATOMIC_SEQ_CST); \
      break; \
    }
#else
#define ___SRFI230_FX_RMW_BODY(GCC_OP, FALLBACK_EXPR) \
  for (;;) \
    { \
      ___WORD cur = ___WORD_LOAD_ACQUIRE (___CAST(___VOLATILE ___WORD*, slot)); \
      ___UWORD ucur = ___CAST(___UWORD, cur); \
      ___UWORD unext = (FALLBACK_EXPR); \
      ___WORD found = ___COMPARE_AND_SWAP_WORD (___CAST(___VOLATILE ___WORD*, slot), \
                                                cur, ___CAST(___WORD, unext)); \
      if (found == cur) \
        { \
          prev = ucur; \
          break; \
        } \
      ___CONC_CPU_RELAX (); \
    }
#endif

#define ___SRFI230_FX_RMW_OP(NAME, GCC_OP, FALLBACK_EXPR) \
___CONC_ALWAYS_INLINE ___SCMOBJ NAME \
   ___P((___SCMOBJ *slot, ___SCMOBJ arg, int mo), \
        (slot, arg, mo) ___SCMOBJ *slot; ___SCMOBJ arg; int mo;) \
{ \
  ___UWORD *u = ___CAST(___UWORD*, slot); \
  ___UWORD a = ___CAST(___UWORD, arg); \
  ___UWORD prev; \
  (void)mo; \
  ___SRFI230_FX_RMW_BODY(GCC_OP, FALLBACK_EXPR) \
  return ___CAST(___SCMOBJ, prev); \
}

___SRFI230_FX_RMW_OP(___srfi230_fx_fetch_add, __atomic_fetch_add, (ucur + a))
___SRFI230_FX_RMW_OP(___srfi230_fx_fetch_sub, __atomic_fetch_sub, (ucur - a))
___SRFI230_FX_RMW_OP(___srfi230_fx_fetch_and, __atomic_fetch_and, (ucur & a))
___SRFI230_FX_RMW_OP(___srfi230_fx_fetch_ior, __atomic_fetch_or,  (ucur | a))
___SRFI230_FX_RMW_OP(___srfi230_fx_fetch_xor, __atomic_fetch_xor, (ucur ^ a))

#undef ___SRFI230_FX_RMW_BODY
#undef ___SRFI230_FX_RMW_OP

/*
 * Lock-free linearizable atomic-pair CAS over immutable (car . cdr) pairs
 * stored in slot 1 of an atomic-pair structure.
 * Enforces ACQ_REL (or SEQ_CST) on the internal cell CAS so both publication
 * of `new_pair` and dereferencing `___CAR`/`___CDR` of any conflicting cell
 * returned on failure are strictly DRF-0 under C11 and TSan.
 */
___CONC_ALWAYS_INLINE ___SCMOBJ ___srfi230_pair_cas
   ___P((___processor_state ___ps, ___SCMOBJ container, ___SCMOBJ *slot,
         ___SCMOBJ exp_a, ___SCMOBJ exp_b, ___SCMOBJ new_pair, int mo),
        (___ps, container, slot, exp_a, exp_b, new_pair, mo)
        ___processor_state ___ps; ___SCMOBJ container; ___SCMOBJ *slot;
        ___SCMOBJ exp_a; ___SCMOBJ exp_b; ___SCMOBJ new_pair; int mo;)
{
  int cas_mo = (mo == ___SRFI230_MO_SEQ_CST)
                 ? ___SRFI230_MO_SEQ_CST
                 : ___SRFI230_MO_ACQ_REL;
  ___SCMOBJ cur = ___srfi230_load_pair_cell (slot, mo);
  for (;;)
    {
      if (___CAR (cur) != exp_a || ___CDR (cur) != exp_b)
        return cur;
      {
        ___SCMOBJ prev = ___srfi230_cas_scmobj (___ps, container, slot,
                                                cur, new_pair, cas_mo);
        if (prev == cur)
          return cur;
        cur = prev;
        ___CONC_CPU_RELAX ();
      }
    }
}

#endif /* ___CONC_SRFI230_H */
