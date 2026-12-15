/* File: "os_tty.c" */

/* Copyright (c) 1994-2025 by Marc Feeley, All Rights Reserved. */

/*
 * This module implements the operating system specific tty device
 * interface.  Implementation fragments live under lib/_os_tty/.
 */

#include "_os_tty/extensible-string.inc"
#include "_os_tty/device-raw-io.inc"

#ifdef USE_LINEEDITOR

#include "_os_tty/lineeditor-input-decoder.inc"
#include "_os_tty/lineeditor-history.inc"
#include "_os_tty/lineeditor-terminal-output.inc"
#include "_os_tty/lineeditor-cursor-io.inc"
#include "_os_tty/lineeditor-editing.inc"
#include "_os_tty/lineeditor-completion-events.inc"

#endif

#include "_os_tty/device-lifecycle.inc"
#include "_os_tty/module-setup.inc"
