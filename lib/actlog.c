/* File: "actlog.c" */

/* Copyright (c) 2016-2018 by Marc Feeley, All Rights Reserved. */

/*
 * This module implements the creation of activity logs.
 */

#define ___INCLUDED_FROM_ACTLOG
#define ___VERSION 409008
#include "gambit.h"

#include "os_base.h"
#include "os_time.h"
#include "actlog.h"


#include "_actlog/lifecycle.inc"
#include "_actlog/recording.inc"
#include "_actlog/dump.inc"
