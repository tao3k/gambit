;;==============================================================================

;;; File: "_t-cpu-backend-arm.scm"

;;; Copyright (c) 2018 by Laurent Huberdeau, All Rights Reserved.

(include "generic.scm")

(include-adt "_arm#.scm")
(include-adt "_asm#.scm")
(include-adt "_codegen#.scm")

;;------------------------------------------------------------------------------
;;-------------------------------- ARM backend  --------------------------------
;;------------------------------------------------------------------------------

(include "_t-cpu-backend-arm/target-and-moves.scm")
(include "_t-cpu-backend-arm/arith-and-logic-instrs.scm")
(include "_t-cpu-backend-arm/primitives-and-table.scm")
