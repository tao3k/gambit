;;==============================================================================

;;; File: "_t-cpu-backend-riscv.scm"

;;; Copyright (c) 2019 by Abdelhakim Qbaich, All Rights Reserved.

(include "generic.scm")

(include-adt "_riscv#.scm")
(include-adt "_asm#.scm")
(include-adt "_codegen#.scm")

;;------------------------------------------------------------------------------

(include "_t-cpu-backend-riscv/target-and-moves.scm")
(include "_t-cpu-backend-riscv/arith-and-logic-instrs.scm")
(include "_t-cpu-backend-riscv/primitives-and-table.scm")
