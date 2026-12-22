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

(##include "_x86/encoding-core.scm")
(##include "_x86/pseudo-and-arith-ops.scm")
(##include "_x86/control-and-mem-ops.scm")
(##include "_x86/unary-and-shift-ops.scm")
(##include "_x86/cmov-and-sse-ops.scm")
