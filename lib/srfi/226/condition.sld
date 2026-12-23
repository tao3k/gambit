;;;============================================================================

;;; File: "condition.sld"

;;; SRFI 226 Sublibrary: (srfi 226 condition)

;;;============================================================================

(define-library (srfi 226 condition)
  (import (srfi 226))
  (export
    &parameterization
    make-parameterization-condition
    parameterization-condition?
    condition-parameterization
    &continuation-marks
    make-continuation-marks-condition
    continuation-marks-condition?
    condition-continuation-marks
    &exception-handler-stack
    make-exception-handler-stack-condition
    exception-handler-stack-condition?
    condition-exception-handler-stack
  ))

;;;============================================================================
