;;;============================================================================

;;; File: "_gvm.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

(include "fixnum.scm")

(include-adt "_envadt.scm")
(include     "_gvmadt.scm")
(include-adt "_ptreeadt.scm")
(include-adt "_sourceadt.scm")

(##include "_gvm/virtual-registers.scm")
(##include "_gvm/bb-and-cfg.scm")
(##include "_gvm/liveness-and-refs.scm")
(##include "_gvm/dependency-graph.scm")
(##include "_gvm/debug-info.scm")
(##include "_gvm/zero-gc-check.scm")
(##include "_gvm/zero-gc-unboxed.scm")
