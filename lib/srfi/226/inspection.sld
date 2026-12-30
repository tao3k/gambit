;;;============================================================================

;;; File: "inspection.sld"

;;; SRFI 226 Sublibrary: (srfi 226 inspection)

;;;============================================================================

(define-library (srfi 226 inspection)
  (import (srfi 226))
  (export
    continuation?
    non-composable-continuation?
  ))

;;;============================================================================
