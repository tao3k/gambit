;;;============================================================================

;;; File: "_ptree2.scm"

;;; Copyright (c) 1994-2021 by Marc Feeley, All Rights Reserved.

(include "fixnum.scm")

(include-adt "_envadt.scm")
(include-adt "_gvmadt.scm")
(include-adt "_ptreeadt.scm")
(include-adt "_sourceadt.scm")

'(begin;**********brad
(##include "../gsc/_utilsadt.scm")
(##include "../gsc/_envadt.scm")
(##include "../gsc/_ptree1adt.scm")
(##include "../gsc/_hostadt.scm")
)

(##include "_ptree2/expand-prims-and-clone.scm")
(##include "_ptree2/analyze-and-copy.scm")
(##include "_ptree2/beta-reduce.scm")
(##include "_ptree2/lambda-lift.scm")
(##include "_ptree2/debug-and-c-intf-types.scm")
(##include "_ptree2/c-interface-codegen.scm")
