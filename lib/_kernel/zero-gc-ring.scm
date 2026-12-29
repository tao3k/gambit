;;;============================================================================

;;; Off-Heap Wait-Free Cache-Line-Padded SPSC Ring Channel Primitives.

(define-prim (##make-zero-gc-ring slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (let ((res (##c-code #<<end-of-code

___SCMOBJ result;
___FRAME_STORE_RA(___R0)
___W_ALL
result = ___EXT(___make_zero_gc_ring) (___ps, ___ARG1, ___ARG2);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
if (!___FIXNUMP(result))
  ___still_obj_refcount_dec (result);
___RESULT = result;

end-of-code
                       slot-count
                       slot-bytes)))
    (if (##fixnum? res)
      (##raise (##vector 'make-zero-gc-ring-error res slot-count slot-bytes))
      res)))

(define-prim (##zero-gc-ring-try-push-fixnum! ring val)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_ring_try_push_fixnum) (___ARG1, ___ARG2);

end-of-code
            ring
            val))

(define-prim (##zero-gc-ring-try-pop-fixnum! ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_ring_try_pop_fixnum) (___ARG1);

end-of-code
            ring))

(define-prim (##zero-gc-ring-try-push-f64! ring src-f64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_ring_try_push_words) (___ARG1, ___ARG2, ___ARG3, ___sF64VECTOR);

end-of-code
            ring
            src-f64
            idx))

(define-prim (##zero-gc-ring-try-pop-f64! ring dst-f64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_ring_try_pop_words) (___ARG1, ___ARG2, ___ARG3, ___sF64VECTOR);

end-of-code
            ring
            dst-f64
            idx))

(define-prim (##zero-gc-ring-try-push-s64! ring src-s64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_ring_try_push_words) (___ARG1, ___ARG2, ___ARG3, ___sS64VECTOR);

end-of-code
            ring
            src-s64
            idx))

(define-prim (##zero-gc-ring-try-pop-s64! ring dst-s64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_ring_try_pop_words) (___ARG1, ___ARG2, ___ARG3, ___sS64VECTOR);

end-of-code
            ring
            dst-s64
            idx))

(define-prim (##zero-gc-ring-try-push-u8! ring src-u8 len)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_ring_try_push_u8) (___ARG1, ___ARG2, ___ARG3);

end-of-code
            ring
            src-u8
            len))

(define-prim (##zero-gc-ring-try-pop-u8! ring dst-u8)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_ring_try_pop_u8) (___ARG1, ___ARG2);

end-of-code
            ring
            dst-u8))

(define-prim (##zero-gc-ring-count ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_ring_count) (___ARG1);

end-of-code
            ring))

(define-prim (##zero-gc-ring-capacity ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_ring_capacity) (___ARG1);

end-of-code
            ring))

;;; Bounded Sequence-Stamped Lock-Free MPSC Fan-In Ring Channel Primitives.

(define-prim (##make-zero-gc-mpsc slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (let ((res (##c-code #<<end-of-code

___SCMOBJ result;
___FRAME_STORE_RA(___R0)
___W_ALL
result = ___EXT(___make_zero_gc_mpsc) (___ps, ___ARG1, ___ARG2);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
if (!___FIXNUMP(result))
  ___still_obj_refcount_dec (result);
___RESULT = result;

end-of-code
                       slot-count
                       slot-bytes)))
    (if (##fixnum? res)
      (##raise (##vector 'make-zero-gc-mpsc-error res slot-count slot-bytes))
      res)))

(define-prim (##zero-gc-mpsc-try-push-fixnum! ring val)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_try_push_fixnum) (___ps, ___ARG1, ___ARG2);

end-of-code
            ring
            val))

(define-prim (##zero-gc-mpsc-try-pop-fixnum! ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_try_pop_fixnum) (___ARG1);

end-of-code
            ring))

(define-prim (##zero-gc-mpsc-try-push-f64! ring src-f64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_try_push_words) (___ps, ___ARG1, ___ARG2, ___ARG3, ___sF64VECTOR);

end-of-code
            ring
            src-f64
            idx))

(define-prim (##zero-gc-mpsc-try-pop-f64! ring dst-f64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_try_pop_words) (___ARG1, ___ARG2, ___ARG3, ___sF64VECTOR);

end-of-code
            ring
            dst-f64
            idx))

(define-prim (##zero-gc-mpsc-try-push-s64! ring src-s64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_try_push_words) (___ps, ___ARG1, ___ARG2, ___ARG3, ___sS64VECTOR);

end-of-code
            ring
            src-s64
            idx))

(define-prim (##zero-gc-mpsc-try-pop-s64! ring dst-s64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_try_pop_words) (___ARG1, ___ARG2, ___ARG3, ___sS64VECTOR);

end-of-code
            ring
            dst-s64
            idx))

(define-prim (##zero-gc-mpsc-try-push-u8! ring src-u8 len)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_try_push_u8) (___ps, ___ARG1, ___ARG2, ___ARG3);

end-of-code
            ring
            src-u8
            len))

(define-prim (##zero-gc-mpsc-try-pop-u8! ring dst-u8)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_try_pop_u8) (___ARG1, ___ARG2);

end-of-code
            ring
            dst-u8))

(define-prim (##zero-gc-mpsc-count ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_count) (___ARG1);

end-of-code
            ring))

(define-prim (##zero-gc-mpsc-capacity ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_capacity) (___ARG1);

end-of-code
            ring))

;;; Batched MPSC Fan-In & Off-Heap Zero-GC Adaptive Futex Wait/Wake Primitives.

(define-prim (##zero-gc-mpsc-try-push-f64-batch! ring src-f64 idx count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_try_push_words_batch) (___ps, ___ARG1, ___ARG2, ___ARG3, ___ARG4, ___sF64VECTOR);

end-of-code
            ring
            src-f64
            idx
            count))

(define-prim (##zero-gc-mpsc-try-pop-f64-batch! ring dst-f64 idx max-count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_try_pop_words_batch) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___sF64VECTOR);

end-of-code
            ring
            dst-f64
            idx
            max-count))

(define-prim (##zero-gc-mpsc-try-push-s64-batch! ring src-s64 idx count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_try_push_words_batch) (___ps, ___ARG1, ___ARG2, ___ARG3, ___ARG4, ___sS64VECTOR);

end-of-code
            ring
            src-s64
            idx
            count))

(define-prim (##zero-gc-mpsc-try-pop-s64-batch! ring dst-s64 idx max-count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_try_pop_words_batch) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___sS64VECTOR);

end-of-code
            ring
            dst-s64
            idx
            max-count))

(define-prim (##zero-gc-ring-wait-nonempty-raw! ring spin-iters timeout-us)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___SCMOBJ ___a1 = ___ARG1;
___SCMOBJ ___a2 = ___ARG2;
___SCMOBJ ___a3 = ___ARG3;
___SCMOBJ ___res;
if (___ps->zero_gc_region_active_ == 0 && ___ps->zero_gc_region_depth_ == 0)
  {
    int ___ri;
    ___FRAME_STORE_RA(___R0)
    ___W_ALL
    for (___ri = 1; ___ri < ___NB_GVM_REGS; ___ri++)
      ___ps->r[___ri] = ___FAL;
    ___res = ___EXT(___zero_gc_ring_wait_nonempty) (___ps, ___a1, ___a2, ___a3);
    ___R_ALL
    ___SET_R0(___FRAME_FETCH_RA)
  }
else
  {
    ___res = ___EXT(___zero_gc_ring_wait_nonempty) (___ps, ___a1, ___a2, ___a3);
  }
___RESULT = ___res;

end-of-code
            ring
            spin-iters
            timeout-us))

(define-prim (##zero-gc-ring-wait-nonempty! ring spin-iters timeout-us)
  (##declare (not interrupts-enabled))
  (let ((normal?
         (and (##fixnum? timeout-us)
              (##not (##fx= timeout-us 0))
              (##c-code
               "___RESULT = ___BOOLEAN(___ps->zero_gc_region_active_ == 0 && ___ps->zero_gc_region_depth_ == 0);"))))
    (if normal?
        (let ((hook ##zero-gc-pre-enter-hook))
          (if hook (hook))))
    (let ((res (##zero-gc-ring-wait-nonempty-raw! ring spin-iters timeout-us)))
      (if normal?
          (##c-code
           "___AW_STORE_RELEASE(&___ps->zero_gc_blocking_wait_, 0);
            ___RESULT = ___VOID;"))
      res)))

(define-prim (##zero-gc-ring-wake! ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_ring_wake) (___ARG1);

end-of-code
            ring))

(define-prim (##zero-gc-mpsc-wait-nonempty-raw! ring spin-iters timeout-us)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___SCMOBJ ___a1 = ___ARG1;
___SCMOBJ ___a2 = ___ARG2;
___SCMOBJ ___a3 = ___ARG3;
___SCMOBJ ___res;
if (___ps->zero_gc_region_active_ == 0 && ___ps->zero_gc_region_depth_ == 0)
  {
    int ___ri;
    ___FRAME_STORE_RA(___R0)
    ___W_ALL
    for (___ri = 1; ___ri < ___NB_GVM_REGS; ___ri++)
      ___ps->r[___ri] = ___FAL;
    ___res = ___EXT(___zero_gc_mpsc_wait_nonempty) (___ps, ___a1, ___a2, ___a3);
    ___R_ALL
    ___SET_R0(___FRAME_FETCH_RA)
  }
else
  {
    ___res = ___EXT(___zero_gc_mpsc_wait_nonempty) (___ps, ___a1, ___a2, ___a3);
  }
___RESULT = ___res;

end-of-code
            ring
            spin-iters
            timeout-us))

(define-prim (##zero-gc-mpsc-wait-nonempty! ring spin-iters timeout-us)
  (##declare (not interrupts-enabled))
  (let ((normal?
         (and (##fixnum? timeout-us)
              (##not (##fx= timeout-us 0))
              (##c-code
               "___RESULT = ___BOOLEAN(___ps->zero_gc_region_active_ == 0 && ___ps->zero_gc_region_depth_ == 0);"))))
    (if normal?
        (let ((hook ##zero-gc-pre-enter-hook))
          (if hook (hook))))
    (let ((res (##zero-gc-mpsc-wait-nonempty-raw! ring spin-iters timeout-us)))
      (if normal?
          (##c-code
           "___AW_STORE_RELEASE(&___ps->zero_gc_blocking_wait_, 0);
            ___RESULT = ___VOID;"))
      res)))

(define-prim (##zero-gc-mpsc-wake! ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_mpsc_wake) (___ARG1);

end-of-code
            ring))
