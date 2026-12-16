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
#include "conc_primitives.h"


#define ___OS_SET_STRUCT_FIELD(ps, obj, fld, val) \
  do { \
    ___SCMOBJ ___os_o = (obj); \
    ___SCMOBJ ___os_v = (val); \
    ___WORD *___os_s = &___FIELD(STRUCTURE, ___os_o, (fld)); \
    ___GC_WRITE_BARRIER((ps), ___os_o, ___os_s, ___os_v); \
    ___WORD_STORE_RELAXED(___CAST(___VOLATILE ___WORD*, ___os_s), ___os_v); \
  } while (0)

#include "_os_setup/posix-fd-and-stats.inc"
#include "_os_setup/network-address-info.inc"
#include "_os_setup/network-host-and-services.inc"
#include "_os_setup/file-times-and-stat.inc"
#include "_os_setup/user-group-and-pid.inc"
#include "_os_setup/sys-info-and-module-setup.inc"
