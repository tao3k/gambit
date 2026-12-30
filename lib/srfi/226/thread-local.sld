;;;============================================================================

;;; File: "thread-local.sld"

;;; SRFI 226 Sublibrary: (srfi 226 thread-local)

;;;============================================================================

(define-library (srfi 226 thread-local)
  (import (srfi 226))
  (export
    make-thread-local
    thread-local?
    tlref
    tlset!
  ))

;;;============================================================================
