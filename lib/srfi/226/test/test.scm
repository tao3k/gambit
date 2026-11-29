;;;============================================================================

;;; File: "test.scm"

;;; (srfi 226) -- Control Features Unit & 12-Core SMP Test Suite

(import (srfi 226))
(import (srfi 230))
(import (_test))

(include "core.scm")
(include "smp-stress.scm")
(include "unwind.scm")
(include "replay.scm")
(include "rebase.scm")

;;;============================================================================
