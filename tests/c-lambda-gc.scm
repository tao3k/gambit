;;; A foreign call may collect even if its wrapper allocates nothing.
;;; Publish the starting pointer so that the test isolates the reload.
(declare (standard-bindings) (extended-bindings) (block))

(c-declare "#include <stdlib.h>")

(define collect!
  (c-lambda () void
    "___EXT(___garbage_collect) (___PSP 0);"))

(define (test)
  (##c-code "___W_HEAP")
  (collect!)
  (##c-code "if (___hp != ___ps->hp) exit(1);"))

(test)
