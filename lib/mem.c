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
#include "conc_primitives.h"
#include "mem.h"
#include "c_intf.h"
#include "actlog.h"

/* The following includes are needed for debugging. */

#include <stdlib.h>
#include <string.h>


#if ___GENERATIONAL_GC

#include "_mem/configuration.inc.c"
#include "_mem/heap-parameters.inc.c"
#include "_mem/adaptive-scaling.inc.c"
#include "_mem/aligned-and-rc-allocation.inc.c"
#include "_mem/movable-sections.inc.c"
#include "_mem/section-radix.inc.c"
#include "_mem/hint-tables.inc.c"
#include "_mem/still-card-bitmap.inc.c"
#include "_mem/write-barrier.inc.c"
#include "_mem/sticky-hot-cards.inc.c"
#include "_mem/gc-bounded-budget.inc.c"
#include "_mem/immix-pacing.inc.c"
#include "_mem/gc-policy-controller.inc.c"
#include "_mem/immix-line-sweep.inc.c"
#include "_mem/immix-holes.inc.c"
#include "_mem/native-scope-gate.inc.c"
#include "_mem/permanent-allocation.inc.c"
#include "_mem/still-and-object-allocation.inc.c"
#include "_mem/symbols-and-keywords.inc.c"
#include "_mem/diagnostics.inc.c"
#include "_mem/heap-sections.inc.c"
#include "_mem/generational-survivor.inc.c"
#include "_mem/gc-roots-and-marking.inc.c"
#include "_mem/gc-stack-and-obj-scan.inc.c"
#include "_mem/object-scanning.inc.c"
#include "_mem/generational-minor-order.inc.c"
#include "_mem/generational-minor.inc.c"
#include "_mem/generational-minor-finalize.inc.c"
#include "_mem/generational-card-scan.inc.c"
#include "_mem/concurrent-satb-stack.inc.c"
#include "_mem/concurrent-satb-mark.inc.c"
#include "_mem/concurrent-satb-stills.inc.c"
#include "_mem/concurrent-satb-remark.inc.c"
#include "_mem/concurrent-immix-sweep.inc.c"
#include "_mem/concurrent-immix-piggyback.inc.c"
#include "_mem/concurrent-satb-roots.inc.c"
#include "_mem/concurrent-satb-handshake.inc.c"
#include "_mem/local-nursery-plab.inc.c"
#include "_mem/mem-setup-cleanup.inc.c"
#include "_mem/wills-and-weak-tables.inc.c"
#include "_mem/weak-table-sweep.inc.c"
#include "_mem/hash-table-ops.inc.c"
#include "_mem/continuation-and-resize.inc.c"
#include "_mem/heap-verify.inc.c"
#include "_mem/collection-round.inc.c"
#include "_mem/local-nursery.inc.c"
#include "_mem/heap-limits-and-stats.inc.c"

#else

#include "_mem_legacy/configuration.inc.c"
#include "_mem_legacy/heap-parameters.inc.c"
#include "_mem_legacy/aligned-and-rc-allocation.inc.c"
#include "_mem_legacy/movable-sections.inc.c"
#include "_mem_legacy/permanent-allocation.inc.c"
#include "_mem_legacy/still-and-object-allocation.inc.c"
#include "_mem_legacy/symbols-and-keywords.inc.c"
#include "_mem_legacy/diagnostics.inc.c"
#include "_mem_legacy/heap-sections.inc.c"
#include "_mem_legacy/gc-roots-and-marking.inc.c"
#include "_mem_legacy/object-scanning.inc.c"
#include "_mem_legacy/wills-and-weak-tables.inc.c"
#include "_mem_legacy/hash-tables.inc.c"
#include "_mem_legacy/continuation-and-resize.inc.c"
#include "_mem_legacy/collection-round.inc.c"
#include "_mem_legacy/heap-limits-and-stats.inc.c"

#endif /* ___GENERATIONAL_GC */
