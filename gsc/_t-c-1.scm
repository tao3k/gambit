;;;============================================================================

;;; File: "_t-c-1.scm"

;;; Copyright (c) 1994-2024 by Marc Feeley, All Rights Reserved.

(include "fixnum.scm")

(include-adt "_envadt.scm")
(include-adt "_gvmadt.scm")
(include-adt "_ptreeadt.scm")
(include-adt "_sourceadt.scm")

'(begin;***********brad
(##include "_gvmadt.scm")
(##include "_utilsadt.scm")
(##include "_hostadt.scm")
)

(##include "_t-c-1/target-params.scm")
(##include "_t-c-1/module-dump-core.scm")
(##include "_t-c-1/link-file-gen.scm")
(##include "_t-c-1/sym-key-glo-dump.scm")
(##include "_t-c-1/primitive-extraction.scm")
