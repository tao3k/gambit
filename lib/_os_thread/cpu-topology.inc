/*---------------------------------------------------------------------------*/

/* CPU topology & cache information (race-free atomic lazy init + safe clamps). */

static int thread_mod_int_load_acq
   ___P((___VOLATILE int *p),
        (p)
___VOLATILE int *p;)
{
#if defined(__ATOMIC_ACQUIRE)
  return __atomic_load_n (p, __ATOMIC_ACQUIRE);
#elif defined(___USE_WIN32_sync)
  return ___CAST(int, InterlockedCompareExchange (___CAST(volatile LONG*, p), 0, 0));
#else
  return *p;
#endif
}

static void thread_mod_int_store_rel
   ___P((___VOLATILE int *p,
         int v),
        (p,
         v)
___VOLATILE int *p;
int v;)
{
#if defined(__ATOMIC_RELEASE)
  __atomic_store_n (p, v, __ATOMIC_RELEASE);
#elif defined(___USE_WIN32_sync)
  (void)InterlockedExchange (___CAST(volatile LONG*, p), ___CAST(LONG, v));
#else
  *p = v;
#endif
}

static int thread_mod_int_cas
   ___P((___VOLATILE int *p,
         int expected,
         int desired),
        (p,
         expected,
         desired)
___VOLATILE int *p;
int expected;
int desired;)
{
#if defined(__ATOMIC_ACQ_REL)
  return __atomic_compare_exchange_n (p, &expected, desired, 0,
                                      __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
#elif defined(___USE_WIN32_sync)
  return InterlockedCompareExchange (___CAST(volatile LONG*, p),
                                     ___CAST(LONG, desired),
                                     ___CAST(LONG, expected)) == ___CAST(LONG, expected);
#else
  if (*p == expected)
    {
      *p = desired;
      return 1;
    }
  return 0;
#endif
}

static void query_cpu_counts
   ___P((int *perf_cpus,
         int *eff_cpus),
        (perf_cpus,
         eff_cpus)
int *perf_cpus;
int *eff_cpus;)
{
  int p0 = 1;
  int p1 = 0;

#ifdef USE_sysctl

#ifdef USE_sysctlbyname

  ___S32 n;
  size_t s = sizeof (n);

  if (sysctlbyname ("hw.perflevel0.logicalcpu", &n, &s, NULL, 0) == 0 && n > 0) {
    p0 = n;
    s = sizeof (n);
    if (sysctlbyname ("hw.perflevel1.logicalcpu", &n, &s, NULL, 0) == 0 && n >= 0) {
      p1 = n;
    }
  } else {

#endif

#ifdef CTL_HW
#ifdef HW_AVAILCPU
#define OP_NB_CPU HW_AVAILCPU
#else
#ifdef HW_NCPU
#define OP_NB_CPU HW_NCPU
#endif
#endif
#endif

#ifdef OP_NB_CPU

  size_t n = 0;
  size_t sizeof_n = sizeof(n);
  int mib[2];

  mib[0] = CTL_HW;
  mib[1] = OP_NB_CPU;

  if (sysctl (mib, 2, &n, &sizeof_n, NULL, 0) == 0 && n > 0) {
    p0 = ___CAST(int, n);
  }

#endif

#ifdef USE_sysctlbyname
  }
#endif

#else

#ifdef USE_sysconf

#ifdef _SC_NPROCESSORS_ONLN
#define OP_SC_NPROCESSORS _SC_NPROCESSORS_ONLN
#else
#ifdef _SC_NPROCESSORS_CONF
#define OP_SC_NPROCESSORS _SC_NPROCESSORS_CONF
#endif
#endif

#endif

#ifdef OP_SC_NPROCESSORS

  {
    long n = sysconf (OP_SC_NPROCESSORS);
    if (n > 0)
      p0 = ___CAST(int, n);
  }

#endif

#endif

#ifdef USE_GetSystemInfo

  {
    SYSTEM_INFO si;

    GetSystemInfo (&si);

    if (si.dwNumberOfProcessors > 0)
      p0 = ___CAST(int, si.dwNumberOfProcessors);
  }

#endif

  /* Clamp invariants: p0 >= 1, p1 >= 0 => total >= 1 (prevents % 0). */
  if (p0 < 1)
    p0 = 1;
  if (p1 < 0)
    p1 = 0;

  *perf_cpus = p0;
  *eff_cpus = p1;
}

static int query_core_count
   ___P((int total_cpus),
        (total_cpus)
int total_cpus;)
{
  int cores = (total_cpus > 0) ? total_cpus : 1;

#ifdef USE_sysctlbyname

  {
    ___S32 n;
    size_t s = sizeof (n);

    if (sysctlbyname ("machdep.cpu.core_count", &n, &s, NULL, 0) == 0 && n > 0)
      cores = n;
  }

#endif

  return cores;
}

static int query_processor0_cpu_id
   ___P((int total_cpus),
        (total_cpus)
int total_cpus;)
{
  int cpu_id = -1;
  int denom = (total_cpus > 0) ? total_cpus : 1;

#ifdef USE_sched_getcpu

  cpu_id = sched_getcpu ();

#else

#ifdef ___CPU_x86
#ifdef __GNUC__

  {
    ___U32 a, b, c, d;

    __asm__ __volatile__ ("cpuid\n\t"
                          : "=a" (a), "=b" (b), "=c" (c), "=d" (d)
                          : "0" (1), "2" (0));

    if ((d & (1 << 9)) != 0) { /* have APIC on chip? */
      cpu_id = ___CAST(int, b >> 24);
    }
  }

#endif
#endif

#endif

  if (cpu_id < 0) {
    /*
     * When the cpu id can't be determined, use pid modulo total_cpus so
     * distinct Gambit processes avoid mapping processor 0 to the same core.
     */
    cpu_id = ___INT(___os_getpid ());
    if (cpu_id < 0)
      cpu_id = 0;
  }

  return cpu_id % denom;
}

void ___get_cpu_count ___PVOID
{
  int p0 = 1;
  int p1 = 0;
  query_cpu_counts (&p0, &p1);
  ___thread_mod.cpu_count[0] = p0;
  ___thread_mod.cpu_count[1] = p1;
}

void ___get_core_count ___PVOID
{
  int total = ___thread_mod.cpu_count[0] + ___thread_mod.cpu_count[1];
  ___thread_mod.core_count = query_core_count (total);
}

int ___get_processor0_cpu_id ___PVOID
{
  int total = ___thread_mod.cpu_count[0] + ___thread_mod.cpu_count[1];
  return query_processor0_cpu_id (total);
}

/*
 * Race-free one-time publication of CPU topology:
 *   cpu_info_state: 0 = uninitialized, 1 = initializing, 2 = published.
 */
static ___VOLATILE int cpu_info_state = 0;

void ___get_cpu_info ___PVOID
{
  int st = thread_mod_int_load_acq (&cpu_info_state);
  if (st == 2)
    return;

  if (thread_mod_int_cas (&cpu_info_state, 0, 1))
    {
      int p0 = 1;
      int p1 = 0;
      int total;
      query_cpu_counts (&p0, &p1);
      total = p0 + p1;
      ___thread_mod.cpu_count[0] = p0;
      ___thread_mod.cpu_count[1] = p1;
      ___thread_mod.core_count = query_core_count (total);
      ___thread_mod.processor0_cpu_id = query_processor0_cpu_id (total);
      thread_mod_int_store_rel (&cpu_info_state, 2);
      return;
    }

  while (thread_mod_int_load_acq (&cpu_info_state) != 2)
    ___CPU_RELAX();
}

int ___cpu_count
   ___P((int level),
        (level)
int level;)
{
  int cpu_count;

  ___get_cpu_info ();

  if (level >= 0 && level <= 1) {
    cpu_count = ___thread_mod.cpu_count[level];
  } else {
    cpu_count = ___thread_mod.cpu_count[0] + ___thread_mod.cpu_count[1];
  }

  return cpu_count;
}

int ___cpu_cache_size
   ___P((___BOOL instruction_cache,
         int level),
        (instruction_cache,
         level)
___BOOL instruction_cache;
int level;)
{
  int cache_size = 0;

#ifdef USE_sysctl

#ifdef CTL_HW

  {

  static struct { int name; int level; int kind; } sysctl_info[] = {

#ifdef HW_L1DCACHESIZE
    { HW_L1DCACHESIZE, 1, 1 },
#endif
#ifdef HW_L1ICACHESIZE
    { HW_L1ICACHESIZE, 1, 2 },
#endif
#ifdef HW_L1CACHESIZE
    { HW_L1CACHESIZE,  1, 3 },
#endif

#ifdef HW_L2DCACHESIZE
    { HW_L2DCACHESIZE, 2, 1 },
#endif
#ifdef HW_L2ICACHESIZE
    { HW_L2ICACHESIZE, 2, 2 },
#endif
#ifdef HW_L2CACHESIZE
    { HW_L2CACHESIZE,  2, 3 },
#endif

#ifdef HW_L3DCACHESIZE
    { HW_L3DCACHESIZE, 3, 1 },
#endif
#ifdef HW_L3ICACHESIZE
    { HW_L3ICACHESIZE, 3, 2 },
#endif
#ifdef HW_L3CACHESIZE
    { HW_L3CACHESIZE,  3, 3 },
#endif

#ifdef HW_L4DCACHESIZE
    { HW_L4DCACHESIZE, 4, 1 },
#endif
#ifdef HW_L4ICACHESIZE
    { HW_L4ICACHESIZE, 4, 2 },
#endif
#ifdef HW_L4CACHESIZE
    { HW_L4CACHESIZE,  4, 3 },
#endif

      { 0, 0, 0 }
  };

  int i = 0;

  while (sysctl_info[i].kind != 0) {

    if ((level == 0 || level == sysctl_info[i].level) &&
        (sysctl_info[i].kind & (1<<instruction_cache))) {

      size_t size = 0;
      size_t sizeof_size = sizeof(size);
      int mib[2];

      mib[0] = CTL_HW;
      mib[1] = sysctl_info[i].name;

      if (sysctl (mib, 2, &size, &sizeof_size, NULL, 0) == 0) {

        if (level != 0) {
          cache_size = ___CAST(int, size);
          break;
        }

        if (___CAST(int, size) > cache_size) {
          cache_size = ___CAST(int, size);
        }
      }
    }

    i++;
  }

  if (cache_size != 0) {
    return cache_size;
  }

  }

#endif

#endif

#ifdef USE_sysconf

  {

  static struct { int name; int level; int kind; } sysconf_info[] = {

#ifdef _SC_LEVEL1_DCACHE_SIZE
    { _SC_LEVEL1_DCACHE_SIZE, 1, 1 },
#endif
#ifdef _SC_LEVEL1_ICACHE_SIZE
    { _SC_LEVEL1_ICACHE_SIZE, 1, 2 },
#endif
#ifdef _SC_LEVEL1_CACHE_SIZE
    { _SC_LEVEL1_CACHE_SIZE,  1, 3 },
#endif

#ifdef _SC_LEVEL2_DCACHE_SIZE
    { _SC_LEVEL2_DCACHE_SIZE, 2, 1 },
#endif
#ifdef _SC_LEVEL2_ICACHE_SIZE
    { _SC_LEVEL2_ICACHE_SIZE, 2, 2 },
#endif
#ifdef _SC_LEVEL2_CACHE_SIZE
    { _SC_LEVEL2_CACHE_SIZE,  2, 3 },
#endif

#ifdef _SC_LEVEL3_DCACHE_SIZE
    { _SC_LEVEL3_DCACHE_SIZE, 3, 1 },
#endif
#ifdef _SC_LEVEL3_ICACHE_SIZE
    { _SC_LEVEL3_ICACHE_SIZE, 3, 2 },
#endif
#ifdef _SC_LEVEL3_CACHE_SIZE
    { _SC_LEVEL3_CACHE_SIZE,  3, 3 },
#endif

#ifdef _SC_LEVEL4_DCACHE_SIZE
    { _SC_LEVEL4_DCACHE_SIZE, 4, 1 },
#endif
#ifdef _SC_LEVEL4_ICACHE_SIZE
    { _SC_LEVEL4_ICACHE_SIZE, 4, 2 },
#endif
#ifdef _SC_LEVEL4_CACHE_SIZE
    { _SC_LEVEL4_CACHE_SIZE,  4, 3 },
#endif

      { 0, 0, 0 }
  };

  int i = 0;

  while (sysconf_info[i].kind != 0) {

    if ((level == 0 || level == sysconf_info[i].level) &&
        (sysconf_info[i].kind & (1<<instruction_cache))) {

      long size = sysconf (sysconf_info[i].name);

      if (size > 0) {
        if (level != 0) {
          cache_size = ___CAST(int, size);
          break;
        }

        if (___CAST(int, size) > cache_size) {
          cache_size = ___CAST(int, size);
        }
      }
    }

    i++;
  }

  if (cache_size != 0) {
    return cache_size;
  }

  }

#endif

#ifdef USE_WIN32

  /* TODO: use GetLogicalProcessorInformation */

#endif

  return cache_size;
}

int ___core_count ___PVOID
{
  ___get_cpu_info ();

  return ___thread_mod.core_count;
}
