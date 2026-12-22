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

(##include "_front/driver-and-options.scm")
(##include "_front/module-compilation.scm")
(##include "_front/polling-and-context.scm")
(##include "_front/expr-generation.scm")
(##include "_front/control-flow-join.scm")
(##include "_front/call-and-apply-gen.scm")
(##include "_front/return-labels.scm")
(##include "_front/debug-and-hooks.scm")
