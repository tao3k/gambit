;;;============================================================================

;;; File: "string.scm"

;;; Copyright (c) 1994-2022 by Marc Feeley, All Rights Reserved.

;;;============================================================================

;;; String operations.

(##include "string#.scm")

;;;----------------------------------------------------------------------------

(##include "parts/string-compare-and-case-core.scm")
(##include "parts/string-case-and-copy.scm")
(##include "parts/string-affixes-and-utf8-core.scm")
(##include "parts/string-utf8-codec-public.scm")
