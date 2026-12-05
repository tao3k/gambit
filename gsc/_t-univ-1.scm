;;============================================================================

;;; File: "_t-univ-1.scm"

;;; Copyright (c) 2011-2025 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2012 by Eric Thivierge, All Rights Reserved.

(include "generic.scm")

(include-adt "_envadt.scm")
(include-adt "_gvmadt.scm")
(include-adt "_ptreeadt.scm")
(include-adt "_sourceadt.scm")
(include-adt "_univadt.scm")

;;----------------------------------------------------------------------------

(##include "_t-univ-1/options-and-decls.scm")
(##include "_t-univ-1/statements-and-rts.scm")
(##include "_t-univ-1/exprs-and-linking.scm")
(##include "_t-univ-1/objs-and-gvm-compile.scm")
(##include "_t-univ-1/labels-and-ctx.scm")
(##include "_t-univ-1/opnds-and-literals.scm")
