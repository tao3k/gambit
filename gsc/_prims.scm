;;;============================================================================

;;; File: "_prims.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

(include "fixnum.scm")

;;;----------------------------------------------------------------------------
;;
;; Primitive procedure database:

(##include "_prims/prim-table.scm")
(##include "_prims/specializers.scm")
;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; Table of primitive procedure expanders

(define (setup-prim-expanders targ)

(##include "_prims/expanders-core-and-lists.scm")
(##include "_prims/expanders-numeric.scm")
(##include "_prims/expanders-chars-and-vectors.scm")
(##include "_prims/expanders-struct-io-misc.scm")
)

(##include "_prims/simplifiers.scm")
