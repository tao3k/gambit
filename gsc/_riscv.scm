;;;============================================================================

;;; File: "_riscv.scm"

;;; Copyright (c) 2019 by Abdelhakim Qbaich, All Rights Reserved.

;;;============================================================================

;;; This module implements the RISC-V instruction encoding.

(namespace ("_riscv#") ("" include))
(include "~~lib/gambit#.scm")

(include "_assert#.scm")
(include "_asm#.scm")
(include "_riscv#.scm")
(include "_codegen#.scm")

(include "_riscv/arch-operands-and-alu.scm")
(include "_riscv/jumps-and-branches.scm")
(include "_riscv/loads-stores-and-encoding.scm")
