;;;============================================================================

;;; File: "_x86.scm"

;;; Copyright (c) 2010-2019 by Marc Feeley, All Rights Reserved.

;;;============================================================================

;;; This module implements the x86 instruction encoding.

(namespace ("_x86#") ("" include))
(include "~~lib/gambit#.scm")

(include "_assert#.scm")
(include "_asm#.scm")
(include "_x86#.scm")
(include "_codegen#.scm")

(x86-implement)

(include "_x86/arch-operands-and-listing.scm")
(include "_x86/encoding-and-pseudo.scm")
(include "_x86/alu-and-system.scm")
(include "_x86/control-stack-and-shifts.scm")
(include "_x86/unary-mul-and-extend.scm")
(include "_x86/bitops-cmov-and-io.scm")
