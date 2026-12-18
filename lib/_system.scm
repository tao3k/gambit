;;;============================================================================

;;; File: "_system.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

;;;============================================================================

(##include "_system/types-and-quasiquote.scm")
(##include "_system/equality-and-hashing.scm")
(macro-case-target

 ((C)

(##include "_system/tables-core-c.scm")
(##include "_system/tables-api-c.scm")

)

;;;----------------------------------------------------------------------------

 (else

(##include "_system/tables-univ.scm")

))

(##include "_system/serial-and-serialize.scm")
(##include "_system/deserialize.scm")
