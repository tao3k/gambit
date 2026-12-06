;;;============================================================================
;;;
;;; File: "reader.scm"
;;;
;;; Coordinator for Scheme and SIX datum reader implementation fragments.
;;;
;;;============================================================================

(##include "reader/readenv-and-datum-core.scm")
(##include "reader/lists-vectors-and-escapes.scm")
(##include "reader/strings-symbols-and-sharp-basic.scm")
(##include "reader/sharp-numeric-labels-and-six-entry.scm")

(define (##read-six-datum-or-eof re autosemi? allow-eof?)
  (##include "reader/six-tokens-and-expr-parser.scm")
  (##include "reader/six-stmt-and-compound-parser.scm")
  (##include "reader/six-lexer-and-entry.scm"))

(##include "reader/readtable-setup.scm")
