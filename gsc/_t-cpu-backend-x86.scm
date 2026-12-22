;;==============================================================================

;;; File: "_t-cpu-backend-x86.scm"

;;; Copyright (c) 2018 by Laurent Huberdeau, All Rights Reserved.

(include "generic.scm")

(include-adt "_x86#.scm")
(include-adt "_asm#.scm")
(include-adt "_codegen#.scm")

(##include "_t-cpu-backend-x86/backend-setup.scm")
(##include "_t-cpu-backend-x86/prim-fixnum-and-preds.scm")
(##include "_t-cpu-backend-x86/prim-shifts-and-mem.scm")
