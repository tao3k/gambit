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

(##include "_t-univ-1/target-setup.scm")
(##include "_t-univ-1/emit-types-and-ops.scm")
(##include "_t-univ-1/emit-bitwise-and-arith.scm")
(##include "_t-univ-1/emit-arrays-and-structs.scm")
(##include "_t-univ-1/objs-and-resources.scm")
(##include "_t-univ-1/labels-and-closures.scm")
(##include "_t-univ-1/object-coercion.scm")
