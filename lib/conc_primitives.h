/* File: "conc_primitives.h" */

/* Umbrella header for Gambit SMP internal concurrency primitives.
 * Runtime modules may include individual headers under "_conc/" directly
 * to minimize recompilation coupling, or include this umbrella header.
 */

#ifndef ___CONC_PRIMITIVES_H
#define ___CONC_PRIMITIVES_H

#include "_conc/prologue.h"
#include "_conc/os_futex.h"
#include "_conc/futex.h"

typedef ___atomic_u32_box  ___conc_u32_cell;
typedef ___atomic_word_box ___conc_word_cell;

#endif /* ___CONC_PRIMITIVES_H */
