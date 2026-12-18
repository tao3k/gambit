;;;============================================================================

;;; Off-Heap Wait-Free Cache-Line-Padded SPSC Ring Channel Primitives.

(define-prim (##make-no-gc-ring slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (let ((res (##c-code #<<end-of-code

___SCMOBJ result;
___FRAME_STORE_RA(___R0)
___W_ALL
result = ___EXT(___make_no_gc_ring) (___ps, ___ARG1, ___ARG2);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
if (!___FIXNUMP(result))
  ___still_obj_refcount_dec (result);
___RESULT = result;

end-of-code
                       slot-count
                       slot-bytes)))
    (if (##fixnum? res)
      (##raise (##vector 'make-no-gc-ring-error res slot-count slot-bytes))
      res)))

(define-prim (##no-gc-ring-try-push-fixnum! ring val)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_ring_try_push_fixnum) (___ARG1, ___ARG2);

end-of-code
            ring
            val))

(define-prim (##no-gc-ring-try-pop-fixnum! ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_ring_try_pop_fixnum) (___ARG1);

end-of-code
            ring))

(define-prim (##no-gc-ring-try-push-f64! ring src-f64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_ring_try_push_words) (___ARG1, ___ARG2, ___ARG3, ___sF64VECTOR);

end-of-code
            ring
            src-f64
            idx))

(define-prim (##no-gc-ring-try-pop-f64! ring dst-f64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_ring_try_pop_words) (___ARG1, ___ARG2, ___ARG3, ___sF64VECTOR);

end-of-code
            ring
            dst-f64
            idx))

(define-prim (##no-gc-ring-try-push-s64! ring src-s64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_ring_try_push_words) (___ARG1, ___ARG2, ___ARG3, ___sS64VECTOR);

end-of-code
            ring
            src-s64
            idx))

(define-prim (##no-gc-ring-try-pop-s64! ring dst-s64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_ring_try_pop_words) (___ARG1, ___ARG2, ___ARG3, ___sS64VECTOR);

end-of-code
            ring
            dst-s64
            idx))

(define-prim (##no-gc-ring-try-push-u8! ring src-u8 len)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_ring_try_push_u8) (___ARG1, ___ARG2, ___ARG3);

end-of-code
            ring
            src-u8
            len))

(define-prim (##no-gc-ring-try-pop-u8! ring dst-u8)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_ring_try_pop_u8) (___ARG1, ___ARG2);

end-of-code
            ring
            dst-u8))

(define-prim (##no-gc-ring-count ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_ring_count) (___ARG1);

end-of-code
            ring))

(define-prim (##no-gc-ring-capacity ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_ring_capacity) (___ARG1);

end-of-code
            ring))

;;; Bounded Sequence-Stamped Lock-Free MPSC Fan-In Ring Channel Primitives.

(define-prim (##make-no-gc-mpsc slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (let ((res (##c-code #<<end-of-code

___SCMOBJ result;
___FRAME_STORE_RA(___R0)
___W_ALL
result = ___EXT(___make_no_gc_mpsc) (___ps, ___ARG1, ___ARG2);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
if (!___FIXNUMP(result))
  ___still_obj_refcount_dec (result);
___RESULT = result;

end-of-code
                       slot-count
                       slot-bytes)))
    (if (##fixnum? res)
      (##raise (##vector 'make-no-gc-mpsc-error res slot-count slot-bytes))
      res)))

(define-prim (##no-gc-mpsc-try-push-fixnum! ring val)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_mpsc_try_push_fixnum) (___ps, ___ARG1, ___ARG2);

end-of-code
            ring
            val))

(define-prim (##no-gc-mpsc-try-pop-fixnum! ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_mpsc_try_pop_fixnum) (___ARG1);

end-of-code
            ring))

(define-prim (##no-gc-mpsc-try-push-f64! ring src-f64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_mpsc_try_push_words) (___ps, ___ARG1, ___ARG2, ___ARG3, ___sF64VECTOR);

end-of-code
            ring
            src-f64
            idx))

(define-prim (##no-gc-mpsc-try-pop-f64! ring dst-f64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_mpsc_try_pop_words) (___ARG1, ___ARG2, ___ARG3, ___sF64VECTOR);

end-of-code
            ring
            dst-f64
            idx))

(define-prim (##no-gc-mpsc-try-push-s64! ring src-s64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_mpsc_try_push_words) (___ps, ___ARG1, ___ARG2, ___ARG3, ___sS64VECTOR);

end-of-code
            ring
            src-s64
            idx))

(define-prim (##no-gc-mpsc-try-pop-s64! ring dst-s64 idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_mpsc_try_pop_words) (___ARG1, ___ARG2, ___ARG3, ___sS64VECTOR);

end-of-code
            ring
            dst-s64
            idx))

(define-prim (##no-gc-mpsc-try-push-u8! ring src-u8 len)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_mpsc_try_push_u8) (___ps, ___ARG1, ___ARG2, ___ARG3);

end-of-code
            ring
            src-u8
            len))

(define-prim (##no-gc-mpsc-try-pop-u8! ring dst-u8)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_mpsc_try_pop_u8) (___ARG1, ___ARG2);

end-of-code
            ring
            dst-u8))

(define-prim (##no-gc-mpsc-count ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_mpsc_count) (___ARG1);

end-of-code
            ring))

(define-prim (##no-gc-mpsc-capacity ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___no_gc_mpsc_capacity) (___ARG1);

end-of-code
            ring))
