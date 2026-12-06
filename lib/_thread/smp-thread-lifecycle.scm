;;;============================================================================
;;; File: "_thread/smp-thread-lifecycle.scm"
;;; Lossless modular coordinator (zero-byte-diff split).
;;; Copyright (c) 1994-2025 by Marc Feeley, All Rights Reserved.
;;;============================================================================

(##include "smp-thread-lifecycle/locks-and-root-thread.scm")
(##include "smp-thread-lifecycle/init-and-interrupts.scm")
(##include "smp-thread-lifecycle/signals-and-abandon.scm")

;;;============================================================================
