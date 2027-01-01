;;;============================================================================

;;; File: "_kernel/zero-gc-poller.scm"

;;; Off-Heap Zero-GC kqueue/epoll Enclave Poller Reactor & Monotonic Clock.

;;;============================================================================

(define-prim (##zero-gc-monotonic-ns)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_monotonic_ns) ();

end-of-code
            ))

(define-prim (##zero-gc-fd-socketpair! out-s64)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_fd_socketpair) (___ARG1);

end-of-code
            out-s64))

(define-prim (##make-zero-gc-poller)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

int ___ri;
___SCMOBJ ___res;
___FRAME_STORE_RA(___R0)
___W_ALL
for (___ri = 1; ___ri < ___NB_GVM_REGS; ___ri++)
  ___ps->r[___ri] = ___FAL;
___res = ___EXT(___zero_gc_poller_make) (___ps);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
___RESULT = ___res;

end-of-code
            ))

(define-prim (##zero-gc-poller? obj)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_poller_p) (___ARG1);

end-of-code
            obj))

(define-prim (##zero-gc-poller-close! poller)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_poller_close) (___ARG1);

end-of-code
            poller))

(define-prim (##zero-gc-poller-add! poller fd events-mask tag)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_poller_ctl) (___ARG1, ___FIX(0), ___ARG2, ___ARG3, ___ARG4);

end-of-code
            poller
            fd
            events-mask
            tag))

(define-prim (##zero-gc-poller-mod! poller fd events-mask tag)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_poller_ctl) (___ARG1, ___FIX(1), ___ARG2, ___ARG3, ___ARG4);

end-of-code
            poller
            fd
            events-mask
            tag))

(define-prim (##zero-gc-poller-del! poller fd)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_poller_ctl) (___ARG1, ___FIX(2), ___ARG2, ___FIX(0), ___FIX(0));

end-of-code
            poller
            fd))

(define-prim (##zero-gc-poller-wake! poller)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_poller_wake) (___ARG1);

end-of-code
            poller))

(define-prim (##zero-gc-poller-try-poll! poller out-s64 max-events)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_poller_poll) (___ps, ___ARG1, ___ARG2, ___ARG3, ___FIX(0));

end-of-code
            poller
            out-s64
            max-events))

(define-prim (##zero-gc-poller-wait-raw! poller out-s64 max-events timeout-us)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_poller_poll) (___ps, ___ARG1, ___ARG2, ___ARG3, ___ARG4);

end-of-code
            poller
            out-s64
            max-events
            timeout-us))

(define-prim ##zero-gc-poller-wait-park!
  (c-lambda (scheme-object  ;; poller
             scheme-object  ;; out-s64
             scheme-object  ;; max-events
             scheme-object) ;; timeout-us
            scheme-object
   "___return(___EXT(___zero_gc_poller_poll) (___ps, ___arg1, ___arg2, ___arg3, ___arg4));"))

(define-prim (##zero-gc-poller-wait! poller out-s64 max-events timeout-us)
  (##declare (not interrupts-enabled))
  (let ((normal?
         (and (##fixnum? timeout-us)
              (##not (##fx= timeout-us 0))
              (##c-code
               "___RESULT = ___BOOLEAN(___ps->zero_gc_region_active_ == 0 && ___ps->zero_gc_region_depth_ == 0);"))))
    (if normal?
        (begin
          (let ((hook ##zero-gc-pre-enter-hook))
            (if hook (hook)))
          (let ((res (##zero-gc-poller-wait-park! poller out-s64 max-events timeout-us)))
            (##c-code
             "___AW_STORE_RELEASE(&___ps->zero_gc_blocking_wait_, 0);
              ___RESULT = ___VOID;")
            res))
        (##zero-gc-poller-wait-raw! poller out-s64 max-events timeout-us))))
