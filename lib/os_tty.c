/* File: "os_tty.c" */

/* Copyright (c) 1994-2025 by Marc Feeley, All Rights Reserved. */

/*
 * This module implements the operating system specific routines
 * related to ttys.
 */

#define ___INCLUDED_FROM_OS_TTY
#define ___VERSION 409008
#include "gambit.h"

#include "os_setup.h"
#include "os_thread.h"
#include "os_base.h"
#include "os_tty.h"
#include "os_shell.h"
#include "os_io.h"
#include "os_files.h"
#include "mem.h"
#include "c_intf.h"


#include "_os_tty/extensible-string.inc"
#include "_os_tty/tty-mode-settings.inc"
#include "_os_tty/device-raw-io.inc"
/*****************************************************************************/

/* Line editing subsystem */


#ifdef USE_LINEEDITOR


#include "_os_tty/lineeditor-input-decoder.inc"
#include "_os_tty/lineeditor-history.inc"
#include "_os_tty/lineeditor-terminal-ops.inc"
#include "_os_tty/lineeditor-cursor-io.inc"
#include "_os_tty/lineeditor-input-events.inc"
#include "_os_tty/lineeditor-editing.inc"
#include "_os_tty/lineeditor-completion.inc"
#endif


#include "_os_tty/device-lifecycle.inc"
#include "_os_tty/module-setup.inc"
