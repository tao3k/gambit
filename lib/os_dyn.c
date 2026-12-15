/* File: "os_dyn.c" */

/* Copyright (c) 1994-2024 by Marc Feeley, All Rights Reserved. */

/*
 * This module implements the operating system specific routines
 * related to dynamic code (loading, C closures).
 */

#define ___INCLUDED_FROM_OS_DYN
#define ___VERSION 409008
#include "gambit.h"

#include "os_base.h"
#include "os_shell.h"
#include "os_files.h"
#include "os_dyn.h"


/*---------------------------------------------------------------------------*/


___dyn_module ___dyn_mod =
{
  0

#ifdef ___DYN_MODULE_INIT
  ___DYN_MODULE_INIT
#endif
};



#include "_os_dyn/module-loader.inc"
#include "_os_dyn/linker-api.inc"
#include "_os_dyn/c-closures.inc"
#include "_os_dyn/module-lifecycle.inc"
