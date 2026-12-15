/* File: "os_base.c" */

/* Copyright (c) 1994-2021 by Marc Feeley, All Rights Reserved. */

/*
 * This module implements the most basic operating system services.
 */

#define ___INCLUDED_FROM_OS_BASE
#define ___VERSION 409008
#include "gambit.h"

#include "os_base.h"
#include "os_shell.h"
#include "setup.h"


/*---------------------------------------------------------------------------*/


___base_module ___base_mod =
{
  0

#ifdef ___DEBUG_LOG
  ,
  0
#endif

#ifdef ___DEBUG_ALLOC_MEM
  ,
  0,
  0
#endif

#ifdef ___BASE_MODULE_INIT
  ___BASE_MODULE_INIT
#endif
};


#include "_os_base/stdio-and-memory.inc"
#include "_os_base/program-startup.inc"
#include "_os_base/error-numbers.inc"
#include "_os_base/error-formatting.inc"
#include "_os_base/fp-intr-and-setup.inc"
