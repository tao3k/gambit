;;;============================================================================

;;; File: "test.scm"

;;; (gambit fiber) — Unit & 12-Core Adversarial SMP Stress Tests
;;;
;;; Verifies:
;;;   1. Basic run-fibers, fiber-spawn, fiber-yield, return value & exceptions
;;;   2. Structured concurrency nursery (zero leaked fibers, nested nurseries,
;;;      child exception propagation)
;;;   3. Bounded & unbuffered (cap=0) fiber-channel ping-pong & MPMC conservation
;;;      (zero lost wakeups, exact message conservation under heavy contention)
;;;   4. 12-Core Adversarial Work-Stealing Stress: 20,000 fibers spawning,
;;;      yielding, and exchanging messages across all cores

(import (gambit fiber))
(import (gambit effect))
(import (srfi 226))
(import (srfi 230))
(import (_test))

(include "core.scm")
(include "channels.scm")
(include "select-and-timers.scm")
(include "locks.scm")
(include "sync.scm")
(include "pubsub.scm")
(include "io.scm")
(include "cancel-and-locals.scm")
(include "oneshot-stack.scm")
(include "wakeup-and-bridge.scm")
(include "cleanup.scm")
(include "nursery-lifecycle.scm")

;;;============================================================================
