;;;============================================================================

;;; File: "continuation.sld"

;;; SRFI 226 Sublibrary: (srfi 226 continuation)

;;;============================================================================

(define-library (srfi 226 continuation)
  (import (srfi 226))
  (export
    &continuation
    make-continuation-violation
    continuation-violation?
    continuation-violation-prompt-tag
    call-with-non-composable-continuation
    call-with-current-continuation
    call/cc
    call-with-composable-continuation
    call-in-continuation
    call-in
    return-to
    call-with-continuation-barrier
    continuation-prompt-available?
    dynamic-wind
    unwind-protect
  ))

;;;============================================================================
