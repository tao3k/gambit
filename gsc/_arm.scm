;;;============================================================================

;;; File: "_arm.scm"

;;; Copyright (c) 2011-2018 by Marc Feeley, All Rights Reserved.

;;;============================================================================

;;; This module implements the ARM instruction encoding.

(namespace ("_arm#") ("" include))
(include "~~lib/gambit#.scm")

(include "_assert#.scm")
(include "_asm#.scm")
(include "_arm#.scm")
(include "_codegen#.scm")

(##include "_arm/encoding-core.scm")
(##include "_arm/branch-and-data-ops.scm")
(##include "_arm/arith-and-shift-ops.scm")
(##include "_arm/load-store-ops.scm")
(##include "_arm/mov-and-vfp-ops.scm")
