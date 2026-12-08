;;;============================================================================

;;; File: "_t-c-3.scm"

;;; Copyright (c) 1994-2025 by Marc Feeley, All Rights Reserved.

(include "generic.scm")

(include-adt "_envadt.scm")
(include-adt "_gvmadt.scm")
(include-adt "_ptreeadt.scm")
(include-adt "_sourceadt.scm")

'(begin;**************brad
(##declare (fixnum))
(##include "_hostadt.scm")
(##declare (generic))
)

(include "_t-c-3/numeric-and-float-encoding.scm")
(include "_t-c-3/object-type-and-subtype.scm")
(include "_t-c-3/tags-and-target-layout.scm")
