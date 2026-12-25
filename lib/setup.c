/* File: "setup.c" */

/* Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved. */

/*
 * This module contains the routines that setup the Scheme program for
 * execution.
 */

#define ___INCLUDED_FROM_SETUP
#define ___VERSION 409008
#include "gambit.h"

#include "os_setup.h"
#include "os_base.h"
#include "os_files.h"
#include "os_dyn.h"
#include "os_thread.h"
#include "os_io.h"
#include "setup.h"
#include "conc_primitives.h"
#include "mem.h"
#include "c_intf.h"
#include "actlog.h"


#include "_setup/vm-registry.inc"
#include "_setup/global-state-and-vm.inc"
#include "_setup/ffi-park.inc"
#include "_setup/interrupts-and-sync.inc"
#include "_setup/vm-resize-tx.inc"
#include "_setup/vm-resize-and-processors.inc"
#include "_setup/module-setup.inc"
#include "_setup/char-ops.inc"
#include "_setup/num-ops.inc"
#include "_setup/math-fallbacks.inc"
#include "_setup/c-call-handler.inc"
#include "_zero_gc/region.inc"
#include "_zero_gc/ring.inc"
#include "_zero_gc/mpsc.inc"
#include "_zero_gc/wait.inc"
#include "_zero_gc/broadcast.inc"
#include "_zero_gc/broadcast-wait.inc"
#include "_zero_gc/slab.inc"
#include "_zero_gc/slab-io.inc"
#include "_zero_gc/slab-fd-io.inc"
#include "_zero_gc/slab-fd-iov.inc"
#include "_zero_gc/poller.inc"
#include "_zero_gc/shm-attach.inc"
#include "_zero_gc/shm-broadcast-slab.inc"
#include "_zero_gc/shm-slab-typed.inc"
#include "_zero_gc/shm-broadcast-typed.inc"
#include "_setup/lowlevel-exec.inc"
#include "_setup/subprocedure-intro.inc"
#include "_setup/pstate-vmstate-setup.inc"
#include "_setup/gstate-c-intf-exports.inc"
#include "_setup/runtime-options.inc"
#include "_setup/program-setup.inc"
