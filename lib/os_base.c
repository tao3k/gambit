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


#include "_os_base/stdio-and-memory.inc"
#include "_os_base/program-startup.inc"
#include "_os_base/error-numbers.inc"
#include "_os_base/error-formatting.inc"
#include "_os_base/fp-intr-and-setup.inc"
