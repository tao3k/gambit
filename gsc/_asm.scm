;;;============================================================================

;;; File: "_asm.scm"

;;; Copyright (c) 1994-2012 by Marc Feeley, All Rights Reserved.

;;;============================================================================

;;; This module implements the generic assembler.

(namespace ("_asm#") ("" include))
(include "~~lib/gambit#.scm")

(include "_asm#.scm")

;; TODO: remove this import
(namespace ("c#" compiler-internal-error)) ;; import

(include "_asm/code-block-and-listing.scm")
(include "_asm/origins-and-fixups.scm")
(include "_asm/assembly-and-u8vector.scm")
