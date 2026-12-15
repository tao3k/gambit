(define-prim (##continuation-parent cont)
  (##subprocedure-parent (##continuation-ret cont)))

(define ##show-all-continuations? #f)

(define-prim (##show-all-continuations?-set! x)
  (set! ##show-all-continuations? x))

(define-prim (##hidden-continuation? cont)
  (if ##show-all-continuations?
      #f
      (let ((parent (##continuation-parent cont)))
        (##hidden-continuation-parent? parent))))

(define ##default-hidden-continuation-parent?
  (lambda (parent)
    (or (##eq? parent ##interp-procedure-wrapper) ;;;;;;;;;;;;;;;;;;
        (##eq? parent ##dynamic-wind)
        (##eq? parent ##dynamic-env-bind)
        (##eq? parent ##kernel-handlers)
        (##eq? parent ##load-vm)
        (##eq? parent ##repl-debug)
        (##eq? parent ##repl-debug-main)
        (##eq? parent ##repl-within)
        (##eq? parent ##eval-within)
        (##eq? parent ##with-no-result-expected)
        (##eq? parent ##with-no-result-expected-toplevel)
        (##eq? parent ##check-heap)
        (##eq? parent ##nontail-call-for-leap)
        (##eq? parent ##nontail-call-for-step)
        (##eq? parent ##trace-generate)
        (##eq? parent ##thread-check-interrupts!)
        (##eq? parent ##thread-interrupt!)
        (##eq? parent ##thread-execute-and-end!)
        (##eq? parent ##thread-resume-execution!)
        (##eq? parent ##thread-sleep!)
        (##eq? parent ##thread-call))))

(define ##hidden-continuation-parent?
  ##default-hidden-continuation-parent?)

(define (##hidden-continuation-parent?-set! proc)
  (set! ##hidden-continuation-parent? proc))

(define-prim (##interp-subproblem-continuation? cont)
  (let ((parent (##continuation-parent cont)))
    (or (##eq? parent ##subproblem-apply0)
        (##eq? parent ##subproblem-apply1)
        (##eq? parent ##subproblem-apply2)
        (##eq? parent ##subproblem-apply3)
        (##eq? parent ##subproblem-apply4)
        (##eq? parent ##subproblem-apply))))

(define-prim (##interp-internal-continuation? cont)
  (let ((parent (##continuation-parent cont)))
    (or (##eq? parent ##step-handler)
        (##eq? parent ##repl-within-proc)
        (##assq parent ##decomp-dispatch-table))))

(define-prim (##interp-continuation? cont)
  (or (##interp-subproblem-continuation? cont)
      (##interp-internal-continuation? cont)))

(define-prim (##continuation-creator cont) ;; returns #f if creator is REPL
  (and cont
       (if (##interp-continuation? cont)
           (let (($code (##interp-continuation-code cont))
                 (rte (##interp-continuation-rte cont)))
             (##extract-container $code rte))
           (##continuation-parent cont))))

(define-prim (##continuation-locat cont) ;; returns #f if location unknown
  (and cont
       (if (##interp-continuation? cont)
           (##code-locat (##interp-continuation-code cont))
           (##procedure-locat (##continuation-ret cont)))))

(define-prim (##interp-continuation-code cont)
  (##local->value (##continuation-locals cont '$code)))

(define-prim (##interp-continuation-rte cont)
  (##local->value (##continuation-locals cont 'rte)))

(define-prim (##local->value x)
  (let ((var-c (##car x))
        (val-or-box (##cdr x)))
    (if (##var-c-boxed? var-c)
        (##unbox val-or-box)
        val-or-box)))

(define-prim (##interesting-continuation? cont)
  (or ##show-all-continuations?
      (##interp-subproblem-continuation? cont)
      (and (##not (##interp-internal-continuation? cont))
           (##not (##hidden-continuation? cont)))))

(define-prim (##continuation-first-frame cont all-frames?)
  (and cont
       (if (or all-frames?
               (##not (##hidden-continuation? cont)))
           cont
           (##continuation-next-frame cont all-frames?))))

