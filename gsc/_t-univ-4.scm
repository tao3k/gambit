;;============================================================================

;;; File: "_t-univ-4.scm"

;;; Copyright (c) 2011-2025 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2012 by Eric Thivierge, All Rights Reserved.

(include "generic.scm")

(include-adt "_envadt.scm")
(include-adt "_gvmadt.scm")
(include-adt "_ptreeadt.scm")
(include-adt "_sourceadt.scm")
(include-adt "_univadt.scm")

;;----------------------------------------------------------------------------

(##include "_t-univ-4/types-and-fixnums.scm")
(##include "_t-univ-4/flonums.scm")
(##include "_t-univ-4/pairs-boxes-and-vectors.scm")
(##include "_t-univ-4/strings-tables-and-symbols.scm")
(##include "_t-univ-4/ctrlpt-and-continuations.scm")
(##include "_t-univ-4/bignums-and-host-inline.scm")
