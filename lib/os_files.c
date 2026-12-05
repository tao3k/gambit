/* File: "os_files.c" */

/* Copyright (c) 1994-2023 by Marc Feeley, All Rights Reserved. */

/*
 * This module implements the operating system specific routines
 * related to the file system.
 */

#define ___INCLUDED_FROM_OS_FILES
#define ___VERSION 409008
#include "gambit.h"

#include "os_setup.h"
#include "os_base.h"
#include "os_shell.h"
#include "os_files.h"
#include "setup.h"


/*---------------------------------------------------------------------------*/


___files_module ___files_mod =
{
  0

#ifdef ___FILES_MODULE_INIT
  ___FILES_MODULE_INIT
#endif
};


#include "_os_files/classic-macos-paths.inc"
#include "_os_files/long-path-and-windows.inc"
#include "_os_files/path-expansion-and-map.inc"
#include "_os_files/filesystem-ops.inc"
#include "_os_files/module-setup.inc"
