;;;============================================================================

;;; File: "test.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; (gambit parallel) Unit & CPU-Adaptive Adversarial Concurrency Tests:
;;;   1. Sequential Chase-Lev deque LIFO/FIFO + dynamic resize wraparound
;;;   2. Adaptive-P concurrent Chase-Lev push/pop/steal + dynamic grow linearizability
;;;   3. Post-idle Dekker park -> steal-cascade wakeup regression
;;;   4. Adaptive-P concurrent future-force race (single-run & exception broadcast)
;;;   5. Structured fork-join exception quiescence (map, for-each, reduce)
;;;   6. Adaptive-P heavy fork-join + concurrent GC + repeated pool lifecycle

(import (gambit parallel))
(import (srfi 226))
(import (srfi 230))
(import (gambit effect))
(import (_test))

(define (raises-error? thunk)
  (with-exception-catcher
   (lambda (e) #t)
   (lambda () (thunk) #f)))

(include "deque-pool.scm")
(include "lifecycle.scm")
(include "continuations.scm")

;;;============================================================================
