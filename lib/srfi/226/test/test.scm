;;;============================================================================

;;; File: "test.scm"

;;; (srfi 226) Control Features — Unit & 12-Core SMP Linearizability Tests

(import (srfi 226))
(import (srfi 230))
(import (_test))

(include "core.scm")
(include "smp-linearizability.scm")
(include "unwind-and-marks.scm")
(include "composable-replay.scm")
(include "lca-and-prefix.scm")
(include "winding-and-barriers.scm")
(include "shadow-stack-gc.scm")
(include "shadow-mark-stack-gc.scm")

;;;============================================================================
