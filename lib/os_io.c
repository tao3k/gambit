/* File: "os_io.c" */

/* Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved. */

/*
 * This module implements the operating system specific routines
 * related to I/O.
 */

#ifdef __APPLE__
#ifndef _DARWIN_UNLIMITED_SELECT
#define _DARWIN_UNLIMITED_SELECT 1
#endif
#endif

#define ___INCLUDED_FROM_OS_IO
#define ___VERSION 409008
#include "gambit.h"
#include <limits.h>

#include "os_setup.h"
#include "os_thread.h"
#include "os_base.h"
#include "os_io.h"
#include "os_tty.h"
#include "os_shell.h"
#include "os_files.h"
#include "setup.h"
#include "c_intf.h"

#include "_os_io/device-groups.inc"
#include "_os_io/select-reactor.inc"
#include "_os_io/nonblocking-pumps.inc"
#include "_os_io/generic-devices.inc"
#include "_os_io/device-close-and-select.inc"
#include "_os_io/timer-and-byte-streams.inc"
#include "_os_io/serial-streams.inc"
#include "_os_io/pipe-streams.inc"
#include "_os_io/process-streams.inc"
#include "_os_io/tls-streams.inc"
#include "_os_io/tcp-streams.inc"
#include "_os_io/tcp-stream-connect.inc"
#include "_os_io/tcp-server-and-udp.inc"
#include "_os_io/directory-and-evqueue.inc"
#include "_os_io/file-streams.inc"
#include "_os_io/file-options-and-platform.inc"
#include "_os_io/process-sigchld-and-pty.inc"
#include "_os_io/process-spawn.inc"
#include "_os_io/process-exec-helpers.inc"
#include "_os_io/device-open-core.inc"
#include "_os_io/device-open-net-dir.inc"
#include "_os_io/device-select-loop.inc"
#include "_os_io/module-setup.inc"
