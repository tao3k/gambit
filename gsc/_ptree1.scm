;;;============================================================================

;;; File: "_ptree1.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

(include "fixnum.scm")

(include-adt "_envadt.scm")
(include-adt "_gvmadt.scm")
(include     "_ptreeadt.scm")
(include-adt "_sourceadt.scm")

'(begin;**************brad
(##include "_sourceadt.scm")
(##include "_envadt.scm")
(##include "_utilsadt.scm")
(##include "_hostadt.scm")
)

(##include "_ptree1/parse-tree-core.scm")
(##include "_ptree1/global-defs-and-env.scm")
(##include "_ptree1/sequence-and-forms.scm")
(##include "_ptree1/define-and-special-forms.scm")
(##include "_ptree1/macros-and-syntax.scm")
(##include "_ptree1/zero-gc-decls.scm")
