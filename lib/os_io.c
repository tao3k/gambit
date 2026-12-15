/* File: "os_io.c" */

/* Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved. */

/*
 * This module implements the operating system specific routines
 * related to I/O.
 */

#define ___INCLUDED_FROM_OS_IO
#define ___VERSION 409008
#include "gambit.h"

#include "os_setup.h"
#include "os_thread.h"
#include "os_base.h"
#include "os_io.h"
#include "os_tty.h"
#include "os_shell.h"
#include "os_files.h"
#include "setup.h"
#include "c_intf.h"

#if defined(USE_execvp) && defined(__APPLE__) && defined(__MACH__)
#include <spawn.h>
#endif


#include "_os_io/device-groups.inc"
#include "_os_io/nonblocking-pumps.inc"
#include "_os_io/generic-devices.inc"
#include "_os_io/timer-and-byte-streams.inc"
#include "_os_io/serial-and-pipe-streams.inc"
#include "_os_io/process-and-tls.inc"
#include "_os_io/tcp-and-udp.inc"
#include "_os_io/dir-evqueue-and-files.inc"
#include "_os_io/process-spawn.inc"
#include "_os_io/device-open-core.inc"
#include "_os_io/device-open-net-dir.inc"
#include "_os_io/device-select-and-setup.inc"
