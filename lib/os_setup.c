/* File: "os_setup.c" */

/* Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved. */

/*
 * This module implements the operating system specific routines
 * including:
 *
 *  - OS specific initialization/finalization
 *  - process termination
 *  - error handling
 *  - conversion of error codes to error messages
 *  - low-level memory allocation
 *  - program startup
 *  - time management
 *  - process times (user time, system time and real time).
 *  - heartbeat interrupt handling
 *  - user interrupt handling
 *  - access to OS environment variables
 *  - shell command
 *  - dynamic loading
 *  - dynamic C compilation
 *  - floating point environment setup
 *  - CPU count
 *  - CPU cache size
 *  - virtual memory statistics
 *  - filesystem path expansion
 *  - formatting of source code position
 *  - operations on I/O devices
 */

#define ___INCLUDED_FROM_OS_SETUP
#define ___VERSION 409008
#include "gambit.h"

#include "os_setup.h"
#include "os_thread.h"
#include "os_base.h"
#include "os_time.h"
#include "os_shell.h"
#include "os_files.h"
#include "os_dyn.h"
#include "os_tty.h"
#include "os_io.h"
#include "setup.h"
#include "mem.h"
#include "c_intf.h"
#include "_conc/kernel_rest.h"

/* Strict-C23 unaligned pointer load for libc hostent/servent/protoent tables
 * whose h_aliases/h_addr_list arrays may be byte-packed right after strings. */
static char *___os_load_unaligned_cptr(const void *base, int idx)
{
  char *ptr = 0;
  if (base == 0 || idx < 0 ||
      !___conc_unaligned_ptr_elem_offset_valid(
         ___CAST(uint64_t, idx),
         ___CAST(uint64_t, sizeof(char*)),
         ___CAST(uint64_t, ~(size_t)0)))
    return 0;
  memcpy(&ptr,
         ___CAST(const unsigned char*, base) + ___CAST(size_t, idx) * sizeof(char*),
         sizeof(ptr));
  return ptr;
}


/*---------------------------------------------------------------------------*/

#define NBELEMS(table)(sizeof (table) / sizeof (table[0]))

#include "_os_setup/posix-fd-and-stats.inc"
#include "_os_setup/network-address-info.inc"
#include "_os_setup/network-host-and-services.inc"
#include "_os_setup/file-times-and-stat.inc"
#include "_os_setup/user-group-and-pid.inc"
#include "_os_setup/sys-info-and-module-setup.inc"
