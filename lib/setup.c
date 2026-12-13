/* File: "setup.c" */

/* Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved. */

/*
 * This module contains the routines that setup the Scheme program for
 * execution.
 */

#define ___INCLUDED_FROM_SETUP
#define ___VERSION 409008
#include "gambit.h"
#include <stddef.h>

#include "os_setup.h"
#include "os_base.h"
#include "os_files.h"
#include "os_dyn.h"
#include "os_thread.h"
#include "os_io.h"
#include "setup.h"
#include "mem.h"
#include "rc.h"
#include "lifecycle.h"
#include "_conc/sched_yield.h"
extern ___BOOL ___garbage_collect ___P((___PSD ___SIZE_TS requested_words_still),());
extern int ___group_demand_enter ___P((___processor_state ps, ___WORD **hp, ___WORD **fp, ___SIZE_TS stack_words, ___SIZE_TS heap_words, ___WORD group_point, ___WORD *attempt_out),());
extern void ___group_demand_commit ___P((___processor_state ps, ___WORD group_point, ___WORD attempt),());
extern ___WORD ___rest_observation_room ___P((___processor_state ps),());
extern ___WORD ___rest_observation_settled ___P((___processor_state ps),());
extern ___WORD ___rest_observation_last_demand ___P((___WORD *pending, ___WORD *parameters),());
extern ___WORD ___rest_observation_last_entry_room ___PVOID;
extern void ___rest_observation_reset_admission ___PVOID;
#ifdef ___GAMBIT_REST_OBSERVATION
extern void ___gate2_group_site ___P((___processor_state ps, const char *procedure, int label, ___WORD point, ___WORD *fp, int opening),());
#endif
#include "c_intf.h"
#include "actlog.h"

#ifdef ___GAMBIT_DEV_RESTORE_PROBE
#include "../tests/smp/gc/restore-collective-probe.h"
#define ___DEV_RESTORE_INSIDE_BARRIER() ___dev_restore_inside_barrier(___ps);
#else
#define ___DEV_RESTORE_INSIDE_BARRIER()
#endif


/*---------------------------------------------------------------------------*/

/*
 * Global state structure.
 */

___EXP_DATA(___global_state_struct,___gstate0);


#include "_setup/vm-registry.inc"

/*
 * Global variables needed by this module.
 */

___NEED_GLO(___G__23__23_kernel_2d_handlers) /* from "_kernel.scm" */
___NEED_GLO(___G__23__23_dynamic_2d_env_2d_bind)



#include "_setup/interrupts.inc"
#include "_setup/sync-ops.inc"
#include "_setup/vm-resize.inc"
#include "_setup/module-setup.inc"
#include "_setup/char-ops.inc"
#include "_setup/num-ops.inc"
#include "_setup/c-call-handler.inc"
#include "_setup/runtime-options.inc"
#include "_setup/rest-fast-hosts.inc"
#include "_setup/program-setup.inc"
