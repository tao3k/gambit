/* File: "_conc/os_futex.h" */

/* Cross-platform 32-bit address-based futex wait and wake primitives.
 *
 * Uses native kernel address waits where available:
 *   - Darwin (macOS 14.4+): os_sync_wait_on_address / os_sync_wake_by_address_*
 *   - Linux:                SYS_futex (FUTEX_WAIT_PRIVATE / FUTEX_WAKE_PRIVATE)
 *   - Windows (8+):         WaitOnAddress / WakeByAddress* (when opted in)
 *   - Generic POSIX/other:  stateless short nanosleep / thread yield fallback
 *
 * Header-only and stateless across translation units: kernel futexes key by
 * process-local virtual address, so separate translation units share wait
 * queues with no ODR or static-initialization hazards.
 */

#ifndef ___CONC_OS_FUTEX_H
#define ___CONC_OS_FUTEX_H

#ifndef ___CONC_STANDALONE_MODEL

#include <limits.h>
#include <stdint.h>

#if defined(__APPLE__) && defined(__has_include)
#  if __has_include(<os/os_sync_wait_on_address.h>)
#    include <os/os_sync_wait_on_address.h>
#    define ___CONC_HAVE_DARWIN_FUTEX 1
#  endif
#elif defined(__linux__)
#  include <linux/futex.h>
#  include <sys/syscall.h>
#  include <unistd.h>
#  if (defined(__GLIBC__) && !defined(__USE_MISC)) || \
      (!defined(__GLIBC__) && !defined(_GNU_SOURCE) && \
       !defined(_DEFAULT_SOURCE) && !defined(_BSD_SOURCE))
#    ifdef __cplusplus
extern "C" long syscall(long, ...);
#    else
extern long syscall(long, ...);
#    endif
#  endif
#  define ___CONC_HAVE_LINUX_FUTEX 1
#elif defined(_WIN32) && defined(___HAVE_WAIT_ON_ADDRESS)
#  include <windows.h>
#  define ___CONC_HAVE_WIN32_FUTEX 1
#endif

#if defined(___CONC_HAVE_DARWIN_FUTEX) || \
    defined(___CONC_HAVE_LINUX_FUTEX) || \
    defined(___CONC_HAVE_WIN32_FUTEX)
#  define ___CONC_HAVE_NATIVE_FUTEX 1
#endif

#if !defined(___CONC_HAVE_LINUX_FUTEX) && \
    !defined(___CONC_HAVE_WIN32_FUTEX) && \
    !defined(_WIN32)
#  include <time.h>
#endif

static inline void ___conc_os_futex_wait_u32(
    ___VOLATILE uint32_t *addr,
    uint32_t expected)
{
#if defined(___CONC_HAVE_DARWIN_FUTEX)
#  if defined(__clang__)
  if (__builtin_available(macOS 14.4, iOS 17.4, tvOS 17.4, watchOS 10.4, *))
    {
      (void)os_sync_wait_on_address(
          ___CAST(void *, ___CAST(uintptr_t, addr)),
          ___CAST(uint64_t, expected),
          sizeof(uint32_t),
          OS_SYNC_WAIT_ON_ADDRESS_NONE);
      return;
    }
#  elif defined(__ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__) && \
        __ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__ >= 140400
  (void)os_sync_wait_on_address(
      ___CAST(void *, ___CAST(uintptr_t, addr)),
      ___CAST(uint64_t, expected),
      sizeof(uint32_t),
      OS_SYNC_WAIT_ON_ADDRESS_NONE);
  return;
#  endif
  {
    struct timespec ts;
    (void)addr;
    (void)expected;
    ts.tv_sec = 0;
    ts.tv_nsec = 20000;
    nanosleep(&ts, 0);
  }
#elif defined(___CONC_HAVE_LINUX_FUTEX)
  (void)syscall(SYS_futex,
                ___CAST(void *, ___CAST(uintptr_t, addr)),
                FUTEX_WAIT_PRIVATE,
                expected,
                0,
                0,
                0);
#elif defined(___CONC_HAVE_WIN32_FUTEX)
  (void)WaitOnAddress(
      ___CAST(volatile void *, addr),
      &expected,
      sizeof(uint32_t),
      INFINITE);
#elif defined(_WIN32)
  (void)addr;
  (void)expected;
  SwitchToThread();
#else
  struct timespec ts;
  (void)addr;
  (void)expected;
  ts.tv_sec = 0;
  ts.tv_nsec = 20000;
  nanosleep(&ts, 0);
#endif
}

static inline void ___conc_os_futex_wait_timeout_u32(
    ___VOLATILE uint32_t *addr,
    uint32_t expected,
    uint64_t timeout_us)
{
  if (timeout_us == 0u)
    return;
#if defined(___CONC_HAVE_DARWIN_FUTEX)
  {
    uint64_t timeout_ns =
      (timeout_us > (UINT64_MAX / UINT64_C(1000)))
        ? UINT64_MAX
        : (timeout_us * UINT64_C(1000));
#  if defined(__clang__)
    if (__builtin_available(macOS 14.4, iOS 17.4, tvOS 17.4, watchOS 10.4, *))
      {
        (void)os_sync_wait_on_address_with_timeout(
            ___CAST(void *, ___CAST(uintptr_t, addr)),
            ___CAST(uint64_t, expected),
            sizeof(uint32_t),
            OS_SYNC_WAIT_ON_ADDRESS_NONE,
            OS_CLOCK_MACH_ABSOLUTE_TIME,
            timeout_ns);
        return;
      }
#  elif defined(__ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__) && \
        __ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__ >= 140400
    (void)os_sync_wait_on_address_with_timeout(
        ___CAST(void *, ___CAST(uintptr_t, addr)),
        ___CAST(uint64_t, expected),
        sizeof(uint32_t),
        OS_SYNC_WAIT_ON_ADDRESS_NONE,
        OS_CLOCK_MACH_ABSOLUTE_TIME,
        timeout_ns);
    return;
#  endif
    {
      struct timespec ts;
      uint64_t sleep_us = (timeout_us < UINT64_C(20)) ? timeout_us : UINT64_C(20);
      (void)addr;
      (void)expected;
      (void)timeout_ns;
      ts.tv_sec = 0;
      ts.tv_nsec = ___CAST(long, sleep_us * UINT64_C(1000));
      nanosleep(&ts, 0);
    }
  }
#elif defined(___CONC_HAVE_LINUX_FUTEX)
  {
    struct timespec ts;
    ts.tv_sec = ___CAST(time_t, timeout_us / UINT64_C(1000000));
    ts.tv_nsec = ___CAST(long, (timeout_us % UINT64_C(1000000)) * UINT64_C(1000));
    (void)syscall(SYS_futex,
                  ___CAST(void *, ___CAST(uintptr_t, addr)),
                  FUTEX_WAIT_PRIVATE,
                  expected,
                  &ts,
                  0,
                  0);
  }
#elif defined(___CONC_HAVE_WIN32_FUTEX)
  {
    uint64_t ms64 = (timeout_us + UINT64_C(999)) / UINT64_C(1000);
    DWORD ms = (ms64 >= ___CAST(uint64_t, INFINITE))
                 ? (INFINITE - 1u)
                 : ___CAST(DWORD, ms64);
    (void)WaitOnAddress(
        ___CAST(volatile void *, addr),
        &expected,
        sizeof(uint32_t),
        ms);
  }
#elif defined(_WIN32)
  (void)addr;
  (void)expected;
  SwitchToThread();
#else
  {
    struct timespec ts;
    uint64_t sleep_us = (timeout_us < UINT64_C(20)) ? timeout_us : UINT64_C(20);
    (void)addr;
    (void)expected;
    ts.tv_sec = 0;
    ts.tv_nsec = ___CAST(long, sleep_us * UINT64_C(1000));
    nanosleep(&ts, 0);
  }
#endif
}

static inline void ___conc_os_futex_wake_one_u32(___VOLATILE uint32_t *addr)
{
#if defined(___CONC_HAVE_DARWIN_FUTEX)
#  if defined(__clang__)
  if (__builtin_available(macOS 14.4, iOS 17.4, tvOS 17.4, watchOS 10.4, *))
    {
      (void)os_sync_wake_by_address_any(
          ___CAST(void *, ___CAST(uintptr_t, addr)),
          sizeof(uint32_t),
          OS_SYNC_WAKE_BY_ADDRESS_NONE);
      return;
    }
#  elif defined(__ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__) && \
        __ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__ >= 140400
  (void)os_sync_wake_by_address_any(
      ___CAST(void *, ___CAST(uintptr_t, addr)),
      sizeof(uint32_t),
      OS_SYNC_WAKE_BY_ADDRESS_NONE);
  return;
#  endif
  (void)addr;
#elif defined(___CONC_HAVE_LINUX_FUTEX)
  (void)syscall(SYS_futex,
                ___CAST(void *, ___CAST(uintptr_t, addr)),
                FUTEX_WAKE_PRIVATE,
                1,
                0,
                0,
                0);
#elif defined(___CONC_HAVE_WIN32_FUTEX)
  WakeByAddressSingle(___CAST(void *, ___CAST(uintptr_t, addr)));
#else
  (void)addr;
#endif
}

static inline void ___conc_os_futex_wake_all_u32(___VOLATILE uint32_t *addr)
{
#if defined(___CONC_HAVE_DARWIN_FUTEX)
#  if defined(__clang__)
  if (__builtin_available(macOS 14.4, iOS 17.4, tvOS 17.4, watchOS 10.4, *))
    {
      (void)os_sync_wake_by_address_all(
          ___CAST(void *, ___CAST(uintptr_t, addr)),
          sizeof(uint32_t),
          OS_SYNC_WAKE_BY_ADDRESS_NONE);
      return;
    }
#  elif defined(__ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__) && \
        __ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__ >= 140400
  (void)os_sync_wake_by_address_all(
      ___CAST(void *, ___CAST(uintptr_t, addr)),
      sizeof(uint32_t),
      OS_SYNC_WAKE_BY_ADDRESS_NONE);
  return;
#  endif
  (void)addr;
#elif defined(___CONC_HAVE_LINUX_FUTEX)
  (void)syscall(SYS_futex,
                ___CAST(void *, ___CAST(uintptr_t, addr)),
                FUTEX_WAKE_PRIVATE,
                INT_MAX,
                0,
                0,
                0);
#elif defined(___CONC_HAVE_WIN32_FUTEX)
  WakeByAddressAll(___CAST(void *, ___CAST(uintptr_t, addr)));
#else
  (void)addr;
#endif
}

#endif /* !___CONC_STANDALONE_MODEL */

#endif /* ___CONC_OS_FUTEX_H */
