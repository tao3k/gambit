;;==============================================================================

;;; File: "_t-cpu-backend-x86.scm"

;;; Copyright (c) 2018 by Laurent Huberdeau, All Rights Reserved.

(include "generic.scm")

(include-adt "_x86#.scm")
(include-adt "_asm#.scm")
(include-adt "_codegen#.scm")

(include "_t-cpu-backend-x86/targets-and-abi.scm")
(include "_t-cpu-backend-x86/type-and-arith-prims.scm")
(include "_t-cpu-backend-x86/bitwise-and-shift-prims.scm")
(include "_t-cpu-backend-x86/alloc-fields-and-table.scm")
