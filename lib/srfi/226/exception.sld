;;;============================================================================

;;; File: "exception.sld"

;;; SRFI 226 Sublibrary: (srfi 226 exception)

;;;============================================================================

(define-library (srfi 226 exception)
  (import (srfi 226))
  (export
    with-exception-handler
    exception-handler-stack
    current-exception-handler
    raise
    raise-continuable
    guard
    =>
    else
  ))

;;;============================================================================
