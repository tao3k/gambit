;;;============================================================================

;;; File: "_t-c-2.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

(include "fixnum.scm")

(include-adt "_envadt.scm")
(include-adt "_gvmadt.scm")
(include-adt "_ptreeadt.scm")
(include-adt "_sourceadt.scm")

'(begin;**************brad
(##include "../gsc/_utilsadt.scm")
(##include "../gsc/_ptree1adt.scm")
(##include "../gsc/_gvmadt.scm")
(##include "../gsc/_hostadt.scm")
)

(##include "_t-c-2/proc-scan.scm")
(##include "_t-c-2/code-emit-state.scm")
(##include "_t-c-2/gvm-lower.scm")
(##include "_t-c-2/operands-and-fp-cache.scm")
(##include "_t-c-2/prim-generators.scm")
(##include "_t-c-2/inlinable-tables.scm")
