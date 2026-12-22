/*---------------------------------------------------------------------------*/

/*
 * Principled hardware-adaptive heap sizing, sub-linear SMP nursery headroom,
 * and collapse-aware contraction history.
 *
 * Formally verified 1:1 against:
 *   - AdaptiveHeapScalingAndSafepoints.lean
 *   - adaptive_heap_scaling_cbmc.c (--mm pso, overflow-free exact integer arithmetic)
 */

#include <stdint.h>

#if defined(__APPLE__) && defined(HAVE_SYS_SYSCTL_H)
#include <sys/sysctl.h>
#endif

#if defined(HAVE_UNISTD_H)
#include <unistd.h>
#endif

#if defined(_WIN32)
#include <windows.h>
#endif

___HIDDEN uint64_t gc_os_phys_memory_bytes ___PVOID
{
  static ___VOLATILE ___WORD cached_hi = 0;
  static ___VOLATILE ___WORD cached_lo = 0;
  static ___VOLATILE ___WORD probed = 0;

  if (!___WORD_LOAD_ACQUIRE(&probed))
    {
      uint64_t mem = 0u;
#if defined(__APPLE__) && defined(CTL_HW) && defined(HW_MEMSIZE)
      {
        uint64_t hw_mem = 0u;
        size_t sz = sizeof (hw_mem);
        int mib[2] = { CTL_HW, HW_MEMSIZE };
        if (sysctl (mib, 2, &hw_mem, &sz, NULL, 0) == 0 && hw_mem > 0u)
          mem = hw_mem;
      }
#elif defined(_WIN32)
      {
        MEMORYSTATUSEX st;
        st.dwLength = sizeof (st);
        if (GlobalMemoryStatusEx (&st) && st.ullTotalPhys > 0u)
          mem = (uint64_t)st.ullTotalPhys;
      }
#elif defined(_SC_PHYS_PAGES) && defined(_SC_PAGESIZE)
      {
        long pages = sysconf (_SC_PHYS_PAGES);
        long ps = sysconf (_SC_PAGESIZE);
        if (pages > 0 && ps > 0)
          {
            uint64_t up = (uint64_t)pages;
            uint64_t ups = (uint64_t)ps;
            mem = (up <= UINT64_MAX / ups) ? (up * ups) : UINT64_MAX;
          }
      }
#endif
      ___WORD_STORE_RELAXED(&cached_lo, ___CAST(___WORD, (uint32_t)(mem & 0xffffffffu)));
      ___WORD_STORE_RELAXED(&cached_hi, ___CAST(___WORD, (uint32_t)(mem >> 32)));
      ___WORD_STORE_RELEASE(&probed, 1);
      return mem;
    }

  {
    uint64_t lo = (uint64_t)(uint32_t)___WORD_LOAD_RELAXED(&cached_lo);
    uint64_t hi = (uint64_t)(uint32_t)___WORD_LOAD_RELAXED(&cached_hi);
    return (hi << 32) | lo;
  }
}


___HIDDEN uint64_t gc_os_cpu_count ___PVOID
{
  int n = ___cpu_count (0);
  return (n > 0) ? (uint64_t)n : 1u;
}


___HIDDEN uint32_t gc_isqrt_u32
   ___P((uint32_t n),
        (n)
uint32_t n;)
{
  uint32_t x = 0u;
  uint32_t bit = 1u << 14;

  while (bit > n)
    bit >>= 2;

  while (bit != 0u)
    {
      if (n >= x + bit)
        {
          n -= x + bit;
          x = (x >> 1) + bit;
        }
      else
        {
          x >>= 1;
        }
      bit >>= 2;
    }

  return x;
}


/*
 * Sub-linear SMP nursery headroom: replaces O(2*P) section bloat with
 * 2 + isqrt(P) for P >= 3 (strictly < 2*P for P >= 4, 10 at P = 64).
 */
___HIDDEN int gc_smp_nursery_headroom
   ___P((int processor_count),
        (processor_count)
int processor_count;)
{
  if (processor_count <= 1) return 1;
  if (processor_count <= 2) return processor_count;
  if (processor_count > 1024) processor_count = 1024;
  return 2 + (int)gc_isqrt_u32 ((uint32_t)processor_count);
}


/*
 * Principled automatic min_heap sizing:
 *   - Explicit -:m<N> is honored verbatim (floored only at ___DEFAULT_MIN_HEAP).
 *   - Automatic sizing uses per-core private L2 data cache (never socket-wide L3),
 *     bounded by phys_mem / max(2, cpus) / 256 and max_heap / 8, floored at 2 MiB.
 */
___HIDDEN ___SIZE_T gc_compute_auto_min_heap
   ___P((___SIZE_T configured_min_heap,
         int per_core_l2_bytes,
         uint64_t phys_mem_bytes,
         uint64_t cpu_count,
         ___SIZE_T max_heap_bytes),
        (configured_min_heap,
         per_core_l2_bytes,
         phys_mem_bytes,
         cpu_count,
         max_heap_bytes)
___SIZE_T configured_min_heap;
int per_core_l2_bytes;
uint64_t phys_mem_bytes;
uint64_t cpu_count;
___SIZE_T max_heap_bytes;)
{
  const uint64_t default_min = (uint64_t)___DEFAULT_MIN_HEAP;
  uint64_t auto_min;
  uint64_t eff_cpus;

  if (configured_min_heap != 0)
    {
      uint64_t cfg = (uint64_t)configured_min_heap;
      return ___CAST(___SIZE_T, (cfg >= default_min) ? cfg : default_min);
    }

  auto_min = (per_core_l2_bytes > 0) ? ((uint64_t)per_core_l2_bytes / 2u) : 0u;
  eff_cpus = (cpu_count >= 2u) ? cpu_count : 2u;

  if (phys_mem_bytes > 0u)
    {
      uint64_t ram_idle_bound = (phys_mem_bytes / eff_cpus) >> 8;
      if (auto_min > ram_idle_bound)
        auto_min = ram_idle_bound;
    }

  if (max_heap_bytes > 0)
    {
      uint64_t max_idle_bound = ((uint64_t)max_heap_bytes) >> 3;
      if (auto_min > max_idle_bound)
        auto_min = max_idle_bound;
    }

  if (auto_min < default_min)
    auto_min = default_min;

  return ___CAST(___SIZE_T, auto_min);
}


/*
 * Hardware-derived per-core L2 cache anchor in msection units (>= 1):
 * Replaces hardcoded small/medium heap section thresholds with the actual
 * host L2 data cache size divided by ___GC_MSECTION_ALIGN_BYTES.
 */
___HIDDEN int gc_compute_l2_sections
   ___P((int per_core_l2_bytes),
        (per_core_l2_bytes)
int per_core_l2_bytes;)
{
  uint64_t sec_bytes = (uint64_t)___GC_MSECTION_ALIGN_BYTES;
  uint64_t secs;
  if (per_core_l2_bytes <= 0 || sec_bytes == 0u)
    return 1;
  secs = (uint64_t)per_core_l2_bytes / sec_bytes;
  if (secs < 1u)
    secs = 1u;
  if (secs > 16u)
    secs = 16u;
  return (int)secs;
}


/*
 * Hardware-derived per-core soft memory ceiling in msection units:
 * Derived strictly from min(phys_mem / max(2, cpus) / 16, max_heap / 2)
 * divided by ___GC_MSECTION_ALIGN_BYTES (floored at 4 * l2_sections),
 * replacing all hardcoded nursery/ramp/warm-pool section caps.
 */
___HIDDEN int gc_compute_soft_cap_sections
   ___P((uint64_t phys_mem_bytes,
         uint64_t cpu_count,
         ___SIZE_T max_heap_bytes,
         int l2_sections),
        (phys_mem_bytes,
         cpu_count,
         max_heap_bytes,
         l2_sections)
uint64_t phys_mem_bytes;
uint64_t cpu_count;
___SIZE_T max_heap_bytes;
int l2_sections;)
{
  uint64_t sec_bytes = (uint64_t)___GC_MSECTION_ALIGN_BYTES;
  uint64_t eff_cpus = (cpu_count >= 2u) ? cpu_count : 2u;
  uint64_t min_floor = (uint64_t)((l2_sections > 0) ? l2_sections : 1) << 2;
  uint64_t cap = min_floor;

  if (phys_mem_bytes > 0u && sec_bytes > 0u)
    cap = ((phys_mem_bytes / eff_cpus) >> 4) / sec_bytes;
  if (max_heap_bytes > 0 && sec_bytes > 0u)
    {
      uint64_t mh_cap = ((uint64_t)max_heap_bytes >> 1) / sec_bytes;
      if (mh_cap < cap)
        cap = mh_cap;
    }
  if (cap < min_floor)
    cap = min_floor;
  if (cap > 4096u)
    cap = 4096u;
  return (int)cap;
}


/*
 * Hardware-adaptive live_percent in [50, 80]:
 *   - Explicit -:l<N> or ___set_live_percent() is always honored verbatim.
 *   - Smoothly tightens from 50% to 80% as live bytes rise from 1/8 to 1/2
 *     of the per-core soft memory share min(phys_mem / eff_cpus, max_heap).
 */
___HIDDEN int gc_adaptive_live_percent
   ___P((int explicit_flag,
         int configured_pct,
         ___SIZE_TS live_words,
         uint64_t phys_mem_bytes,
         uint64_t cpu_count,
         ___SIZE_T max_heap_bytes),
        (explicit_flag,
         configured_pct,
         live_words,
         phys_mem_bytes,
         cpu_count,
         max_heap_bytes)
int explicit_flag;
int configured_pct;
___SIZE_TS live_words;
uint64_t phys_mem_bytes;
uint64_t cpu_count;
___SIZE_T max_heap_bytes;)
{
  uint64_t live_bytes, ram_mib, cap_mib;
  uint32_t eff_cpus, soft_mib, live_mib, lo, hi, span, delta, extra;

  if (explicit_flag || live_words <= 0)
    return configured_pct;

  if (phys_mem_bytes == 0u && max_heap_bytes == 0)
    return configured_pct;

  eff_cpus = (cpu_count >= 2u)
               ? (uint32_t)((cpu_count > 1024u) ? 1024u : cpu_count)
               : 2u;
  ram_mib = phys_mem_bytes >> 20;
  cap_mib = ((uint64_t)max_heap_bytes) >> 20;
  if (ram_mib > (uint64_t)UINT32_MAX) ram_mib = UINT32_MAX;
  if (cap_mib > (uint64_t)UINT32_MAX) cap_mib = UINT32_MAX;

  soft_mib = (ram_mib > 0u) ? ((uint32_t)ram_mib / eff_cpus) : (uint32_t)cap_mib;
  if (cap_mib > 0u && (uint32_t)cap_mib < soft_mib)
    soft_mib = (uint32_t)cap_mib;

  live_bytes = ((uint64_t)live_words) << ___LWS;
  live_mib = ((live_bytes >> 20) > (uint64_t)UINT32_MAX)
               ? UINT32_MAX
               : (uint32_t)(live_bytes >> 20);
  lo = soft_mib >> 3;
  hi = soft_mib >> 1;

  if (hi <= lo || live_mib <= lo)
    return 50;
  if (live_mib >= hi)
    return 80;

  span = hi - lo;
  delta = live_mib - lo;
  extra = (delta <= UINT32_MAX / 30u)
            ? ((delta * 30u) / span)
            : ((delta / span) * 30u);
  if (extra > 30u)
    extra = 30u;

  return 50 + (int)extra;
}


/*
 * Collapse-aware contraction history decay:
 *   - On explicit GC (force_contract != 0), collapses history entry immediately
 *     to target so burst deltas contract in 1 GC instead of a 16-GC ratchet.
 *   - On automatic GC, decays stale history by 25% whenever 2*target < entry.
 */
___HIDDEN ___SIZE_TS gc_decay_history_entry
   ___P((___SIZE_TS entry,
         ___SIZE_TS target,
         ___BOOL force_contract),
        (entry,
         target,
         force_contract)
___SIZE_TS entry;
___SIZE_TS target;
___BOOL force_contract;)
{
  uint64_t e = (uint64_t)entry;
  uint64_t t = (uint64_t)target;

  if (force_contract)
    return target;

  if (t <= UINT64_MAX / 2u && t * 2u < e)
    {
      uint64_t decayed = e - (e / 4u);
      return ___CAST(___SIZE_TS, (decayed > t) ? decayed : t);
    }

  return entry;
}

/*---------------------------------------------------------------------------*/
