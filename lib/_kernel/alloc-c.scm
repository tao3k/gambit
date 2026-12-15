;;;============================================================================
;;; C-target still-object, vector, string, homovector, and values allocator coordinator.
;;; Lossless modular split preserving exact top-level form ordering.
;;;============================================================================

(##include "alloc-c/still-and-core-allocators.scm")
(##include "alloc-c/signed-and-16bit-homovectors.scm")
(##include "alloc-c/32bit-and-64bit-homovectors.scm")
(##include "alloc-c/float-and-values-allocators.scm")
