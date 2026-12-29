;;;============================================================================

;;; File: "prompt.sld"

;;; SRFI 226 Sublibrary: (srfi 226 prompt)

;;;============================================================================

(define-library (srfi 226 prompt)
  (import (srfi 226))
  (export
    &continuation
    make-continuation-violation
    continuation-violation?
    continuation-violation-prompt-tag
    make-continuation-prompt-tag
    default-continuation-prompt-tag
    continuation-prompt-tag?
    call-with-continuation-prompt
    abort-current-continuation
  ))

;;;============================================================================
