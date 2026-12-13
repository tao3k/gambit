/* File: "os_time.c" */

/* Copyright (c) 1994-2019 by Marc Feeley, All Rights Reserved. */

/*
 * This module implements the operating system specific routines
 * related to time.
 */

#define ___INCLUDED_FROM_OS_TIME
#define ___VERSION 409008
#include "gambit.h"

#include "os_thread.h"
#include "os_base.h"
#include "os_time.h"
#include "_conc/std_num.h"


/*---------------------------------------------------------------------------*/


___time_module ___time_mod =
{
  0,
  TIME_POS_INFINITY,
  TIME_NEG_INFINITY,
  0.0,
  -999.0, /* indicates that heartbeat interval has never been set */
  NULL

#ifdef ___TIME_MODULE_INIT
  ___TIME_MODULE_INIT
#endif
};


#include "_os_time/time-ops.inc"
#include "_os_time/time-setup-and-process.inc"
#include "_os_time/heartbeat-interrupt.inc"
#include "_os_time/module-setup.inc"
