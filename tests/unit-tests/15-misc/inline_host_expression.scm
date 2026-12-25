(include "#.scm")

;; ##inline-host-expression has side effects, so its host code must run
;; even when its value isn't used.

(cond-expand
  ((compilation-target js)

   (define (ihe) (##inline-host-expression "@host2scm@(globalThis.__ihe)"))

   (define (set-ihe! x)
     (##inline-host-expression "globalThis.__ihe = @scm2host@(@1@)" x)
     (void))

   ;; at the top level

   (##inline-host-expression "globalThis.__ihe = 42")
   (test-equal 42 (ihe))

   ;; in the body of a procedure

   (set-ihe! 43)
   (test-equal 43 (ihe))

   ;; A function expression and an object literal cannot be emitted
   ;; verbatim at the beginning of a JavaScript statement.
   (##inline-host-expression "function () { return 0; }")
   (##inline-host-expression "{x: 0, y: ++globalThis.__ihe}")
   (test-equal 44 (ihe))

   ;; in a sequence, where only the last value is used

   (test-equal 45 (begin (##inline-host-expression "globalThis.__ihe = 45")
                         (ihe))))

  (else))
