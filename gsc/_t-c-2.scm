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

(##include "_t-c-2/gvm-proc-header.scm")
(##include "_t-c-2/gvm-instr-gen.scm")
(##include "_t-c-2/switch-and-jumps.scm")
(##include "_t-c-2/repr-unboxed-ops.scm")
(##include "_t-c-2/operand-access.scm")
(##include "_t-c-2/apply-inliners.scm")
(##include "_t-c-2/jump-inliners.scm")
