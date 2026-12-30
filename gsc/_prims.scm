;;;============================================================================

;;; File: "_prims.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

(include "fixnum.scm")

;;;----------------------------------------------------------------------------
;;
;; Primitive procedure database:


(##include "_prims/prim-table-core.scm")
(##include "_prims/prim-table-ext.scm")
(##include "_prims/specializers.scm")

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; Table of primitive procedure expanders

(define (setup-prim-expanders targ)

(##include "_prims/expanders-core-and-lists.scm")

(define (setup-numeric-primitives)

(##include "_prims/expanders-numeric-helpers.scm")

  (let ()

(##include "_prims/expanders-numeric-cases.scm")
(##include "_prims/expanders-numeric-defs.scm")
))

(##include "_prims/expanders-chars-and-vectors.scm")
(##include "_prims/expanders-struct-io-misc.scm")

)

(##include "_prims/simplifiers.scm")
