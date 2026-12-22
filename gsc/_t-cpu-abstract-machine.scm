;;==============================================================================

;;; File: "_t-cpu-abstract-machine.scm"

;;; Copyright (c) 2018 by Laurent Huberdeau, All Rights Reserved.

(include "generic.scm")

(include-adt "_x86#.scm")
(include-adt "_arm#.scm")
(include-adt "_asm#.scm")
(include-adt "_codegen#.scm")

(##include "_t-cpu-abstract-machine/machine-core.scm")
(##include "_t-cpu-abstract-machine/instruction-encoding.scm")
(##include "_t-cpu-abstract-machine/ifjump-and-calls.scm")
