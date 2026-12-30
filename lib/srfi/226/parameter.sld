;;;============================================================================

;;; File: "parameter.sld"

;;; SRFI 226 Sublibrary: (srfi 226 parameter)

;;;============================================================================

(define-library (srfi 226 parameter)
  (import (srfi 226))
  (export
    make-parameter
    make-thread-parameter
    parameter?
    parameterize
    current-parameterization
    parameterization?
    call-with-parameterization
    temporarily
  ))

;;;============================================================================
