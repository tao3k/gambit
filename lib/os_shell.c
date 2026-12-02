/* File: "os_shell.c" */

/* Copyright (c) 1994-2023 by Marc Feeley, All Rights Reserved. */

/*
 * This module implements the operating system specific routines
 * related to the shell.
 */

#define ___INCLUDED_FROM_OS_SHELL
#define ___VERSION 409008
#include "gambit.h"

#include "os_setup.h"
#include "os_base.h"
#include "os_shell.h"
#include "os_files.h"


/*---------------------------------------------------------------------------*/


___shell_module ___shell_mod =
{
  0

#ifdef ___SHELL_MODULE_INIT
  ___SHELL_MODULE_INIT
#endif
};



#include "_os_shell/env-get.inc"
#include "_os_shell/env-mutate.inc"
#include "_os_shell/env-scheme.inc"
#include "_os_shell/shell-command.inc"
#include "_os_shell/module-lifecycle.inc"
