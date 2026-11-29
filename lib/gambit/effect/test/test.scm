;;;============================================================================

;;; File: "test.scm"

;;; (gambit effect) -- Unit & 12-Core SMP Algebraic Effect Handler Test Suite

(import (gambit effect))
(import (srfi 226))
(import (srfi 230))
(import (_test))

(define (raises-error? thunk)
  (with-exception-catcher
   (lambda (e) #t)
   (lambda () (thunk) #f)))

(include "core.scm")
(include "adversarial.scm")
(include "transactional.scm")
(include "generator.scm")
(include "scope.scm")
(include "runtime-smp.scm")

;;;============================================================================
