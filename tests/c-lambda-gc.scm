;;; A foreign call may collect even if its wrapper allocates nothing.
;;; Publish the starting pointer so that the test isolates the reload,
;;; and keep heap-allocated objects live across the call to verify hot
;;; host-proc parameter registers synchronize across ___W_ALL / ___R_ALL.
(declare (standard-bindings) (extended-bindings) (block))

(c-declare "#include <stdlib.h>")

(define collect!
  (c-lambda () void
    "___EXT(___garbage_collect) (___PSP 0);"))

(define (test)
  (let ((a (cons 1 2))
        (b (vector 3 4 5)))
    (##c-code "___W_HEAP")
    (collect!)
    (##c-code "if (___hp != ___ps->hp) exit(1);")
    (if (not (and (= (car a) 1)
                  (= (cdr a) 2)
                  (= (vector-ref b 0) 3)
                  (= (vector-ref b 2) 5)))
        (exit 2))))

(test)
