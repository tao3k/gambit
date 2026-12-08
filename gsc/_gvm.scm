;;;============================================================================

;;; File: "_gvm.scm"

;;; Copyright (c) 1994-2025 by Marc Feeley, All Rights Reserved.

(include "fixnum.scm")

(include-adt "_envadt.scm")
(include     "_gvmadt.scm")
(include-adt "_ptreeadt.scm")
(include-adt "_sourceadt.scm")

(##include "_gvm/opnds-and-bbs.scm")
(##include "_gvm/bbs-purify-and-reach.scm")
(##include "_gvm/bbs-common-code.scm")
(##include "_gvm/sequentialize.scm")
(##include "_gvm/write-bb-and-dot.scm")
(##include "_gvm/format-and-debug-info.scm")
