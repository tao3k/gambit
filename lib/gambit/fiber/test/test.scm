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
(include "channels-batch.scm")
(include "select-basic.scm")
(include "timers-and-select-sync.scm")
(include "select-advanced.scm")
(include "locks.scm")
(include "locks-oneshot-sem.scm")
(include "locks-timeout-stress.scm")
(include "sync.scm")
(include "sync-pool-joinset.scm")
(include "pubsub.scm")
(include "io-core-tcp.scm")
(include "io-udp-unix.scm")
(include "io-buf-ipv6.scm")
(include "cancel-and-locals.scm")
(include "stress-primitives.scm")
(include "oneshot-stack.scm")
(include "wakeup-and-bridge.scm")
(include "cleanup.scm")
(include "nursery-lifecycle.scm")

;;;============================================================================
