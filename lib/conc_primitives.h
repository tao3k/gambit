/* File: "conc_primitives.h" */

/* Umbrella header aggregating Gambit SMP internal concurrency domain headers.
 * Individual runtime modules may include only the domain headers they require
 * under "_conc/" to minimize incremental recompilation coupling, while formal
 * bounded model checkers and legacy units can continue to include this header. */

#ifndef ___CONC_PRIMITIVES_H
#define ___CONC_PRIMITIVES_H

#include "_conc/prologue.h"
#include "_conc/futex.h"
#include "_conc/std_num.h"
#include "_conc/kernel_rest.h"
#include "_conc/sched_yield.h"
#include "_conc/gc_mem.h"
#include "_conc/concurrent_ds.h"

#endif /* ___CONC_PRIMITIVES_H */
