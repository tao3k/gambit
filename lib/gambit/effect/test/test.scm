;;;============================================================================

;;; File: "test.scm"

;;; (gambit effect) — Unit & 12-Core SMP Algebraic Effect Handler Tests

(import (gambit effect))
(import (srfi 226))
(import (srfi 230))
(import (_test))

(define (raises-error? thunk)
  (with-exception-catcher
   (lambda (e) #t)
   (lambda () (thunk) #f)))

(include "core.scm")
(include "smp-and-generators.scm")
(include "winding-and-replay.scm")
(include "generator-lifecycle.scm")
(include "scope-and-capabilities.scm")
(include "transactional.scm")

;;;============================================================================
