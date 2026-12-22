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

(##include "_t-univ-4/prim-core-and-fixnum.scm")
(##include "_t-univ-4/prim-fixnum-and-flonum.scm")
(##include "_t-univ-4/prim-flonum-and-vectors.scm")
(##include "_t-univ-4/prim-typed-vectors.scm")
(##include "_t-univ-4/prim-control-and-threads.scm")
(##include "_t-univ-4/prim-bignum-and-misc.scm")
