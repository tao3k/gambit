;;;============================================================================
;;;
;;; File: "writer.scm"
;;;
;;; Coordinator for datum writer and serialization implementation fragments.
;;;
;;;============================================================================

(##include "writer/writeenv-and-symbol-escape.scm")
(##include "writer/pairs-vectors-and-strings.scm")
(##include "writer/escaped-strings-and-serialize.scm")
(##include "writer/homovectors-and-ports-write.scm")
