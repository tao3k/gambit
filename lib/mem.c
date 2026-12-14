/* File: "mem.c" */

/* Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.  */

#define ___INCLUDED_FROM_MEM
#define ___VERSION 409008
#include "gambit.h"

#include "os_setup.h"
#include "os_base.h"
#include "os_thread.h"
#include "os_time.h"
#include "setup.h"
#include "mem.h"
#include "c_intf.h"
#include "actlog.h"

/* The following includes are needed for debugging. */

#include <stdlib.h>
#include <string.h>


#include "_mem/configuration.inc"
#include "_mem/heap-parameters.inc"
#include "_mem/aligned-and-rc-allocation.inc"
#include "_mem/movable-sections.inc"
#include "_mem/permanent-allocation.inc"
#include "_mem/still-and-object-allocation.inc"
#include "_mem/symbols-and-keywords.inc"
#include "_mem/diagnostics.inc"
#include "_mem/heap-sections.inc"
#include "_mem/gc-roots-and-marking.inc"
#include "_mem/object-scanning.inc"
#include "_mem/wills-and-weak-tables.inc"
#include "_mem/hash-tables.inc"
#include "_mem/continuation-and-resize.inc"
#include "_mem/collection-round.inc"
#include "_mem/heap-limits-and-stats.inc"
