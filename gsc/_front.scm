;;;============================================================================

;;; File: "_front.scm"

;;; Copyright (c) 1994-2023 by Marc Feeley, All Rights Reserved.

(include "fixnum.scm")

(include-adt "_envadt.scm")
(include-adt "_gvmadt.scm")
(include-adt "_ptreeadt.scm")
(include-adt "_sourceadt.scm")

'(begin;**********brad
(##include "../gsc/_utilsadt.scm")
(##include "../gsc/_ptree1adt.scm")
(##include "../gsc/_envadt.scm")
(##include "../gsc/_gvmadt.scm")
(##include "../gsc/_hostadt.scm")
)

(##include "_front/options-and-driver.scm")
(##include "_front/program-and-emit.scm")
(##include "_front/context-and-liveness.scm")
(##include "_front/gen-expr-and-cond.scm")
(##include "_front/join-and-branch.scm")
(##include "_front/gen-call-let-fut.scm")
