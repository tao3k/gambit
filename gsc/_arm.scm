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

(arm-implement)

(include "_arm/arch-operands-and-branches.scm")
(include "_arm/shifts-and-alu.scm")
(include "_arm/compare-move-and-mul.scm")
(include "_arm/load-store.scm")
(include "_arm/encoding-and-thumb.scm")
