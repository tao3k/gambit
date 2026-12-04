;;==============================================================================

;;; File: "_t-cpu-abstract-machine.scm"

;;; Copyright (c) 2018 by Laurent Huberdeau, All Rights Reserved.

(include "generic.scm")

(include-adt "_x86#.scm")
(include-adt "_arm#.scm")
(include-adt "_asm#.scm")
(include-adt "_codegen#.scm")

(include "_t-cpu-abstract-machine/registers-and-frames.scm")
(include "_t-cpu-abstract-machine/operands-and-moves.scm")
(include "_t-cpu-abstract-machine/calls-and-entry.scm")
(include "_t-cpu-abstract-machine/gvm-proc-and-labels.scm")
(include "_t-cpu-abstract-machine/jumps-closures-and-fields.scm")
