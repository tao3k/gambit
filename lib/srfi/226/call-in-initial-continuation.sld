;;;============================================================================

;;; File: "call-in-initial-continuation.sld"

;;; SRFI 226 Sublibrary: (srfi 226 call-in-initial-continuation)

;;;============================================================================

(define-library (srfi 226 call-in-initial-continuation)
  (import (srfi 226))
  (export
    &uncaught-exception
    make-uncaught-exception-condition
    uncaught-exception-condition?
    uncaught-exception-condition-reason
    call-in-initial-continuation
  ))

;;;============================================================================
