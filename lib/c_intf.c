/* File: "c_intf.c" */

/* Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved. */

/*
 * This module implements the conversion functions for the C
 * interface.
 */

#define ___INCLUDED_FROM_C_INTF
#define ___VERSION 409008
#include "gambit.h"

#include "os_base.h"
#include "os_dyn.h"
#include "setup.h"
#include "mem.h"
#include "c_intf.h"


#include "_c_intf/int64-arith.inc"
#include "_c_intf/char-encoding.inc"
#include "_c_intf/bytes-to-chars.inc"
#include "_c_intf/sfun-and-foreign-core.inc"
#include "_c_intf/scm-to-c-integers.inc"
#include "_c_intf/scm-to-c-scalars.inc"
#include "_c_intf/scm-to-c-foreign.inc"
#include "_c_intf/scm-to-c-strings.inc"
#include "_c_intf/scm-to-c-wide-strings.inc"
#include "_c_intf/c-to-scm-integers.inc"
#include "_c_intf/c-to-scm-scalars-foreign.inc"
#include "_c_intf/c-to-scm-strings.inc"
#include "_c_intf/c-to-scm-wide-strings.inc"
