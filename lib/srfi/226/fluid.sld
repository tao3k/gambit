;;;============================================================================

;;; File: "fluid.sld"

;;; SRFI 226 Sublibrary: (srfi 226 fluid)

;;;============================================================================

(define-library (srfi 226 fluid)
  (import (srfi 226))
  (export
    set!
    define-fluid
    define-thread-fluid
    define-fluidified
    fluid-let
    fluid-let*
    fluid-parameter
  ))

;;;============================================================================
