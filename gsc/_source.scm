;;;============================================================================

;;; File: "_source.scm"

;;; Copyright (c) 1994-2023 by Marc Feeley, All Rights Reserved.

(include "fixnum.scm")

(include-adt "_envadt.scm")
(include-adt "_gvmadt.scm")
(include-adt "_ptreeadt.scm")
(include     "_sourceadt.scm")

'(##include "_hostadt.scm");*******************brad

(##include "_source/source-objects.scm")
(##include "_source/reader.scm")
(##include "_source/readtable-and-tokens.scm")
