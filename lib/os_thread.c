/* File: "os_thread.c" */

/* Copyright (c) 2013-2023 by Marc Feeley, All Rights Reserved. */

/*
 * This module implements thread-related services.
 */

#define ___INCLUDED_FROM_OS_THREAD
#define ___VERSION 409008
#include "gambit.h"

#include "os_setup.h"
#include "os_base.h"
#include "os_thread.h"


/*---------------------------------------------------------------------------*/


___thread_module ___thread_mod =
{
  0,
  -1,   /* cpu id of main OS thread */
  { 1, 0 }, /* cpu count for: performant and efficient cpus */
  1     /* core count */
};


#include "_os_thread/cpu-topology.inc"
#include "_os_thread/thread-lifecycle.inc"
#include "_os_thread/affinity-pstate.inc"
#include "_os_thread/module-lifecycle.inc"


/*---------------------------------------------------------------------------*/
