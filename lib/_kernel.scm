;;;============================================================================

;;; File: "_kernel.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

;;;============================================================================

(macro-case-target

 ((C)
(##include "_kernel/c-decls.scm")
(##include "_kernel/handlers.scm")
))

(##include "_kernel/interrupts-exceptions.scm")

(macro-case-target

 ((C)
(##include "_kernel/gc-and-vm.scm")
(##include "_kernel/alloc-c.scm")
)

 (else
(##include "_kernel/alloc-univ.scm")
))

(macro-case-target

 ((C)
(##include "_kernel/closures-and-cont.scm")
(##include "_kernel/symbols-foreign-env.scm")
(##include "_kernel/io-primitives.scm")
))

(##include "_kernel/runtime-structures.scm")

;;;============================================================================
