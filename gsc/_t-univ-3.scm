;;============================================================================

;;; File: "_t-univ-3.scm"

;;; Copyright (c) 2011-2025 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2012 by Eric Thivierge, All Rights Reserved.

(include "generic.scm")

(include-adt "_envadt.scm")
(include-adt "_gvmadt.scm")
(include-adt "_ptreeadt.scm")
(include-adt "_sourceadt.scm")
(include-adt "_univadt.scm")

(##include "_t-univ-3/emit-core.scm")
(##include "_t-univ-3/emit-fn-decl.scm")
(##include "_t-univ-3/emit-control-flow.scm")
(##include "_t-univ-3/emit-dicts-and-tables.scm")
(##include "_t-univ-3/emit-numeric.scm")
(##include "_t-univ-3/emit-vectors.scm")
(##include "_t-univ-3/emit-strings.scm")
(##include "_t-univ-3/emit-calls.scm")
