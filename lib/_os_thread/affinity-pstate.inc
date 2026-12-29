/*---------------------------------------------------------------------------*/

/* Portable UB-free thread affinity, pstate binding, TLS, and signal mask. */

void ___thread_affinity_set
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  int id;
  int cpu_count;
  int cpu_id;

  if (___ps == NULL)
    return;

  id = ___CAST(int, ___PROCESSOR_ID(___ps, ___VMSTATE_FROM_PSTATE(___ps)));
  if (id < 0)
    id = 0;

  cpu_count = ___cpu_count (-1);
  if (cpu_count < 1)
    cpu_count = 1;

  cpu_id = (id + ___thread_mod.processor0_cpu_id) % cpu_count;
  if (cpu_id < 0)
    cpu_id = 0;

#ifdef ___USE_POSIX_THREAD_SYSTEM

#ifdef USE_thread_policy_set

  {
    /*
     * Mach THREAD_AFFINITY_POLICY expects a nonzero integer affinity tag
     * (0 = THREAD_AFFINITY_TAG_NULL = no affinity), not a bitmask. Using
     * (cpu_id + 1) avoids signed shift UB when cpu_id >= 31 and maps each
     * processor cleanly to a distinct affinity namespace tag.
     */
    mach_port_t mach_thread = pthread_mach_thread_np (pthread_self ());
    int affinity[1];

    affinity[0] = cpu_id + 1;

    thread_policy_set (mach_thread, THREAD_AFFINITY_POLICY,
                       (thread_policy_t)&affinity, 1);
  }

#else

#ifdef HAVE_PTHREAD_SETAFFINITY_NP

  if (cpu_id < CPU_SETSIZE)
    {
      cpu_set_t cpuset;

      CPU_ZERO(&cpuset);
      CPU_SET(cpu_id, &cpuset);

      pthread_setaffinity_np (pthread_self (),
                              sizeof (cpu_set_t),
                              &cpuset); /* ignore error */
    }

#endif

#endif

#endif

#ifdef ___USE_WIN32_THREAD_SYSTEM

  {
    int bit_idx = cpu_id % ___CAST(int, sizeof (DWORD_PTR) * 8);
    DWORD_PTR mask = ___CAST(DWORD_PTR, 1) << bit_idx;
    SetThreadAffinityMask (GetCurrentThread (), mask);
  }

#endif
}

void ___thread_affinity_reset
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  (void)___ps;

#ifdef ___USE_POSIX_THREAD_SYSTEM

#ifdef USE_thread_policy_set

  {
    mach_port_t mach_thread = pthread_mach_thread_np (pthread_self ());
    int affinity[1];

    affinity[0] = 0; /* THREAD_AFFINITY_TAG_NULL */

    thread_policy_set (mach_thread, THREAD_AFFINITY_POLICY,
                       (thread_policy_t)&affinity, 1);
  }

#else

#ifdef HAVE_PTHREAD_SETAFFINITY_NP

  {
    cpu_set_t cpuset;
    int cpu_id;

    CPU_ZERO(&cpuset);

    for (cpu_id=0; cpu_id<CPU_SETSIZE; cpu_id++) {
      CPU_SET(cpu_id, &cpuset);
    }

#ifdef __linux__
    /* Async-signal-safe direct syscall for post-fork child paths. */
    sched_setaffinity (0, sizeof (cpu_set_t), &cpuset); /* ignore error */
#else
    pthread_setaffinity_np (pthread_self (),
                            sizeof (cpu_set_t),
                            &cpuset); /* ignore error */
#endif
  }

#endif

#endif

#endif

#ifdef ___USE_WIN32_THREAD_SYSTEM

  SetThreadAffinityMask (GetCurrentThread (), ~___CAST(DWORD_PTR, 0));

#endif
}

void ___thread_set_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifdef ___SUPPORT_PSTATE_BIND
  if (___ps != NULL)
    ___ps->pstate_binding = ___ps;
#endif

  ___SET_REAL_PSTATE(___ps);

#ifndef ___SINGLE_THREADED_VMS
  /* A single processor VM should keep the launcher's CPU affinity. */
  if (___ps != NULL)
    ___thread_affinity_set (___ps);
#endif
}

#ifdef ___USE_emulated_sync

___WORD ___emulated_compare_and_swap_word
   ___P((___VOLATILE ___WORD *ptr,
         ___WORD oldval,
         ___WORD newval),
        (ptr,
         oldval,
         newval)
___VOLATILE ___WORD *ptr;
___WORD oldval;
___WORD newval;)
{
  ___WORD temp;
  ___MUTEX *mut_ptr =
    &___thread_mod.hash_mutex[___CAST(___SIZE_T,ptr) % HASH_MUTEX_SIZE];

  ___MUTEX_LOCK(*mut_ptr);

  temp = *ptr;

  if (temp == oldval)
    *ptr = newval;

  ___MUTEX_UNLOCK(*mut_ptr);

  return temp;
}

___WORD ___emulated_fetch_and_add_word
   ___P((___VOLATILE ___WORD *ptr,
         ___WORD val),
        (ptr,
         val)
___VOLATILE ___WORD *ptr;
___WORD val;)
{
  ___WORD temp;
  ___MUTEX *mut_ptr =
    &___thread_mod.hash_mutex[___CAST(___SIZE_T,ptr) % HASH_MUTEX_SIZE];

  ___MUTEX_LOCK(*mut_ptr);

  temp = *ptr;

  *ptr = ___CAST(___WORD,___CAST(___UWORD,temp) + ___CAST(___UWORD,val));

  ___MUTEX_UNLOCK(*mut_ptr);

  return temp;
}

___WORD ___emulated_fetch_and_clear_word
   ___P((___VOLATILE ___WORD *ptr),
        (ptr)
___VOLATILE ___WORD *ptr;)
{
  ___WORD temp;
  ___MUTEX *mut_ptr =
    &___thread_mod.hash_mutex[___CAST(___SIZE_T,ptr) % HASH_MUTEX_SIZE];

  ___MUTEX_LOCK(*mut_ptr);

  temp = *ptr;

  *ptr = 0;

  ___MUTEX_UNLOCK(*mut_ptr);

  return temp;
}

void ___emulated_shared_memory_barrier ___PVOID
{
#if defined(__ATOMIC_SEQ_CST)
  __atomic_thread_fence (__ATOMIC_SEQ_CST);
#elif defined(___USE_POSIX_THREAD_SYSTEM)
  ___MUTEX_LOCK(___thread_mod.hash_mutex[0]);
  ___MUTEX_UNLOCK(___thread_mod.hash_mutex[0]);
#endif
}

#endif

#ifdef ___THREAD_LOCAL_STORAGE_CLASS

___THREAD_LOCAL_STORAGE_CLASS void *___tls_ptr;

#endif

#ifdef ___DEFINE_THREAD_LOCAL_STORAGE_GETTER_SETTER

void *___get_tls_ptr ___PVOID
{
#ifdef ___THREAD_LOCAL_STORAGE_CLASS

  return ___tls_ptr;

#else

#ifdef ___USE_POSIX_THREAD_SYSTEM

  return pthread_getspecific (___thread_mod.tls_ptr_key); /* ignore error */

#else

#ifdef ___USE_WIN32_THREAD_SYSTEM

  return TlsGetValue (___thread_mod.tls_ptr_index); /* ignore error */

#else

  return ___thread_mod.tls_ptr;

#endif
#endif
#endif
}

void ___set_tls_ptr
   ___P((void *ptr),
        (ptr)
void *ptr;)
{
#ifdef ___THREAD_LOCAL_STORAGE_CLASS

  ___tls_ptr = ptr;

#else

#ifdef ___USE_POSIX_THREAD_SYSTEM

  pthread_setspecific (___thread_mod.tls_ptr_key, ptr); /* ignore error */

#else

#ifdef ___USE_WIN32_THREAD_SYSTEM

  TlsSetValue (___thread_mod.tls_ptr_index, ptr); /* ignore error */

#else

  ___thread_mod.tls_ptr = ptr;

#endif
#endif
#endif
}

#endif

#ifdef USE_SIGNALS

int ___thread_sigmask
   ___P((int how,
         ___sigset_type *set,
         ___sigset_type *oldset),
        (how,
         set,
         oldset)
int how;
___sigset_type *set;
___sigset_type *oldset;)
{
#ifdef ___USE_POSIX_THREAD_SYSTEM

  return pthread_sigmask (how, set, oldset);

#else

#ifdef HAVE_SIGPROCMASK
  return sigprocmask (how, set, oldset);
#endif

#endif
}

int ___thread_sigmask1
   ___P((int how,
         int sig,
         ___sigset_type *oldset),
        (how,
         sig,
         oldset)
int how;
int sig;
___sigset_type *oldset;)
{
  ___sigset_type sigs;

  sigemptyset (&sigs);
  sigaddset (&sigs, sig);

  return ___thread_sigmask (how, &sigs, oldset);
}

#endif
