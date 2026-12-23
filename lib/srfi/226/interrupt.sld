;;;============================================================================

;;; File: "interrupt.sld"

;;; SRFI 226 Sublibrary: (srfi 226 interrupt)

;;;============================================================================

(define-library (srfi 226 interrupt)
  (import (srfi 226))
  (export
    current-interrupt-level
    disable-interrupts!
    enable-interrupts!
    with-interrupts-disabled
    with-interrupts-enabled
    thread-interrupt!
  ))

;;;============================================================================
