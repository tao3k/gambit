;;;============================================================================

;;; File: "_kernel.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

;;;============================================================================

(macro-case-target

 ((C)

(##include "_kernel/c-decls.scm")
(##include "_kernel/handlers.scm")
(##include "_kernel/handlers-trampoline.scm")

))

(##include "_kernel/interrupts-and-dynamic-env.scm")
(macro-case-target

 ((C)

(##include "_kernel/gc-and-vm-c.scm")
(##include "_kernel/zero-gc-ring.scm")
(##include "_kernel/zero-gc-broadcast.scm")
(##include "_kernel/zero-gc-slab.scm")
(##include "_kernel/zero-gc-poller.scm")
(##include "_kernel/zero-gc-shm.scm")
(##include "_kernel/srfi230-atomics.scm")
(##include "_kernel/alloc-c.scm")

)

  (else

(##include "_kernel/alloc-univ.scm")

))

(macro-case-target

 ((C)

(##include "_kernel/code-and-closures-c.scm")
(##include "_kernel/continuations-and-symbols-c.scm")
(##include "_kernel/os-primitives-c.scm")

))

(##include "_kernel/startup-and-modules.scm")
