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


#include "_os_time/time-ops.inc"
#include "_os_time/time-conversion-and-process.inc"
#include "_os_time/heartbeat-interrupt.inc"
#include "_os_time/thread-and-module-setup.inc"
