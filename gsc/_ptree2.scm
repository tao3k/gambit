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

(##include "_ptree2/analysis-core.scm")
(##include "_ptree2/mutable-and-beta.scm")
(##include "_ptree2/beta-substitution.scm")
(##include "_ptree2/c-interface-parse.scm")
(##include "_ptree2/c-type-resolution.scm")
(##include "_ptree2/c-function-stubs.scm")
