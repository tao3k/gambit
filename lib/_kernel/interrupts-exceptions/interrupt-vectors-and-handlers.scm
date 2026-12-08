;;;============================================================================

;;; File: "_kernel/interrupts-exceptions.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

;;;============================================================================

;;;----------------------------------------------------------------------------

(define-prim (##dynamic-env-bind denv thunk)
  (##declare (not interrupts-enabled))
  (let* ((current-thread
          (macro-current-thread))
         (old-denv
          (macro-thread-denv current-thread)))
    (macro-thread-denv-set! current-thread denv)
    (let ((x (macro-env-param-val (macro-denv-local denv))))
      (macro-thread-denv-cache1-set! current-thread x)
      (macro-thread-denv-cache2-set! current-thread x)
      (macro-thread-denv-cache3-set! current-thread x)
      (let* ((results ; may get bound to a multiple-values object
              (thunk))
             (current-thread
              (begin
                (macro-case-target
                 ((C) (##c-code "/* gambit:kernel-entry dynamic_env_bind_return */"))
                 (else))
                (macro-current-thread))))
        (macro-thread-denv-set! current-thread old-denv)
        (let ((x (macro-env-param-val (macro-denv-local old-denv))))
          (macro-thread-denv-cache1-set! current-thread x)
          (macro-thread-denv-cache2-set! current-thread x)
          (macro-thread-denv-cache3-set! current-thread x)
          results)))))

;;;----------------------------------------------------------------------------

;;; List and vector utilities.

(define-prim (##assq-cdr obj lst) ;; TODO: move elsewhere
  (let loop ((x lst))
    (if (##pair? x)
        (let ((couple (##car x)))
          (if (##eq? obj (##cdr couple))
              couple
              (loop (##cdr x))))
        #f)))

(define-prim (##assq obj lst) ;; TODO: move elsewhere
  (let loop ((x lst))
    (if (##pair? x)
        (let ((couple (##car x)))
          (if (##eq? obj (##car couple))
              couple
              (loop (##cdr x))))
        #f)))

(define-prim (##append-reverse! lst tail)
  (let loop ((prev tail) (curr lst))
    (if (##pair? curr)
        (let ((next (##cdr curr)))
          (##set-cdr! curr prev)
          (loop curr next))
        prev)))

(define-prim (##reverse! lst)
  (##append-reverse! lst '()))

(define-prim (##vector-last vect)
  (##vector-ref vect (##fx- (##vector-length vect) 1)))

;;;----------------------------------------------------------------------------

;;; Interrupt system.

(macro-case-target

 ((C)

(define-prim (##disable-interrupts!)
  (##declare (not interrupts-enabled))
  (##c-code "___EXT(___disable_interrupts_pstate) (___ps); ___RESULT = ___VOID;"))

(define-prim (##enable-interrupts!)
  (##declare (not interrupts-enabled))
  (##c-code "___EXT(___enable_interrupts_pstate) (___ps); ___RESULT = ___VOID;"))

(define-prim (##sync-op-interrupt!)

  (##declare (not interrupts-enabled))

  (##c-code #<<end-of-code

   ___FRAME_STORE_RA(___R0)
   ___W_ALL

   service_sync_op (___PSPNC);

   ___R_ALL
   ___SET_R0(___FRAME_FETCH_RA)

   ___RESULT = ___VOID;

end-of-code
))

(define-prim (##interrupt-handler)

  (##declare (not interrupts-enabled))

  (let loop ()
    (let ((id
           (##c-code
            "___RESULT = ___EXT(___service_interrupts_pstate) (___ps);")))
      (if id
          (let ((handler
                 (or (##vector-ref ##interrupt-vector id)
                     (lambda () (##void)))))

            ;; As an optimization, tail-call the handler when there
            ;; are no other interrupts pending.

            (if (##c-code "___RESULT = ___BOOLEAN(___STACK_TRIPPED);")
                (begin
                  (handler)
                  (loop))
                (handler)))))))

(define ##interrupt-vector
  (##vector ##sync-op-interrupt! #f #f #f #f #f #f))

(define-prim (##interrupt-vector-set! code handler)
  (##declare (not interrupts-enabled))
  (##vector-set! ##interrupt-vector code handler)
  (##void))

;;;----------------------------------------------------------------------------

;; The heartbeat is used to implement preemptive multithreading by
;; generating interrupts at regular intervals. The procedure
;; (##set-heartbeat-interval! seconds) sets the heartbeat
;; interrupt interval to the time closest to "seconds" seconds (a
;; flonum value). If "seconds" is negative, the heartbeat interrupt is
;; turned off.  If "seconds" is zero, the smallest possible interval
;; is used.  The procedure (##get-heartbeat-interval! u64vect i) is
;; used to retrieve the current heartbeat interval.

(define-prim (##get-heartbeat-interval! floats i)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___F64VECTORSET(___ARG1,
                   ___ARG2,
                   ___get_heartbeat_interval ());

   ___RESULT = ___VOID;

end-of-code

   floats
   i))

(define-prim (##set-heartbeat-interval! seconds)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___set_heartbeat_interval (___F64UNBOX(___ARG1));

   ___RESULT = ___VOID;

end-of-code

   seconds))

;;;----------------------------------------------------------------------------

;; High-level interrupts are handled by the Scheme thread scheduler on a
;; specific processor.

(define-prim (##raise-high-level-interrupt processor-id intr)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___processor_state ps =
     ___PSTATE_FROM_PROCESSOR_ID(___INT(___ARG1),
                                 ___VMSTATE_FROM_PSTATE(___ps));

   ___raise_high_level_interrupt_pstate (ps, ___ARG2);

   ___RESULT = ___VOID;

end-of-code

   processor-id
   intr))

(define-prim (##get-next-high-level-interrupt)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___RESULT = ___get_next_high_level_interrupt_pstate (___ps);

end-of-code
  ))

))
