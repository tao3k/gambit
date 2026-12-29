;;;============================================================================

;;; File: "zero-gc-broadcast.scm"

;;; Lock-free zero-GC 1-to-N SPMC broadcast fan-out ring & multi-waiter WAKE_ALL.

;;;============================================================================

(define-prim (##zero-gc-broadcast-byte-size slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_byte_size) (___ARG1, ___ARG2);

end-of-code
            slot-count
            slot-bytes))

(define-prim (##zero-gc-broadcast-init! u8vec slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_init) (___ARG1, ___ARG2, ___ARG3);

end-of-code
            u8vec
            slot-count
            slot-bytes))

(define-prim (##make-zero-gc-broadcast slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___SCMOBJ result;
___FRAME_STORE_RA(___R0)
___W_ALL
result = ___EXT(___make_zero_gc_broadcast) (___ps, ___ARG1, ___ARG2);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
if (___MEM_ALLOCATED(result))
  ___still_obj_refcount_dec (result);
___RESULT = result;

end-of-code
            slot-count
            slot-bytes))

(define-prim (##zero-gc-broadcast? obj)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_p) (___ARG1);

end-of-code
            obj))

(define-prim (##zero-gc-broadcast-capacity ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_capacity) (___ARG1);

end-of-code
            ring))

(define-prim (##zero-gc-broadcast-slot-bytes ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_slot_bytes) (___ARG1);

end-of-code
            ring))

(define-prim (##zero-gc-broadcast-write-seq ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_write_seq) (___ARG1);

end-of-code
            ring))

(define-prim (##make-zero-gc-broadcast-cursor)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___SCMOBJ result;
___FRAME_STORE_RA(___R0)
___W_ALL
result = ___EXT(___make_zero_gc_broadcast_cursor) (___ps);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
if (___MEM_ALLOCATED(result))
  ___still_obj_refcount_dec (result);
___RESULT = result;

end-of-code
            ))

(define-prim (##zero-gc-broadcast-cursor-attach! ring cursor)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_cursor_attach) (___ARG1, ___ARG2);

end-of-code
            ring
            cursor))

(define-prim (##zero-gc-broadcast-publish-fixnum! ring val)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_publish_fixnum) (___ARG1, ___ARG2);

end-of-code
            ring
            val))

(define-prim (##zero-gc-broadcast-try-read-fixnum! ring cursor empty-val overrun-val)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_try_read_fixnum) (___ARG1, ___ARG2, ___ARG3, ___ARG4);

end-of-code
            ring
            cursor
            empty-val
            overrun-val))

(define-prim (##zero-gc-broadcast-publish-f64! ring src-f64 idx count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_publish_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___sF64VECTOR);

end-of-code
            ring
            src-f64
            idx
            count))

(define-prim (##zero-gc-broadcast-try-read-f64! ring cursor dst-f64 idx count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_try_read_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___sF64VECTOR);

end-of-code
            ring
            cursor
            dst-f64
            idx
            count))

(define-prim (##zero-gc-broadcast-publish-s64! ring src-s64 idx count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_publish_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___sS64VECTOR);

end-of-code
            ring
            src-s64
            idx
            count))

(define-prim (##zero-gc-broadcast-try-read-s64! ring cursor dst-s64 idx count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_try_read_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___sS64VECTOR);

end-of-code
            ring
            cursor
            dst-s64
            idx
            count))

(define-prim (##zero-gc-broadcast-publish-f64-batch! ring src-f64 idx frame-count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_publish_words_batch) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___sF64VECTOR);

end-of-code
            ring
            src-f64
            idx
            frame-count))

(define-prim (##zero-gc-broadcast-try-read-f64-batch! ring cursor dst-f64 idx max-frames)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_try_read_words_batch) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___sF64VECTOR);

end-of-code
            ring
            cursor
            dst-f64
            idx
            max-frames))

(define-prim (##zero-gc-broadcast-publish-s64-batch! ring src-s64 idx frame-count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_publish_words_batch) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___sS64VECTOR);

end-of-code
            ring
            src-s64
            idx
            frame-count))

(define-prim (##zero-gc-broadcast-try-read-s64-batch! ring cursor dst-s64 idx max-frames)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_try_read_words_batch) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___sS64VECTOR);

end-of-code
            ring
            cursor
            dst-s64
            idx
            max-frames))

(define-prim (##zero-gc-broadcast-publish-u8! ring src-u8 len)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_publish_u8) (___ARG1, ___ARG2, ___ARG3);

end-of-code
            ring
            src-u8
            len))

(define-prim (##zero-gc-broadcast-try-read-u8! ring cursor dst-u8)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_try_read_u8) (___ARG1, ___ARG2, ___ARG3);

end-of-code
            ring
            cursor
            dst-u8))

(define-prim (##zero-gc-broadcast-wake-all! ring)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_wake_all) (___ARG1);

end-of-code
            ring))

(define-prim (##zero-gc-broadcast-wait-check ring cursor spin-iters)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_broadcast_wait_check) (___ARG1, ___ARG2, ___ARG3);

end-of-code
            ring
            cursor
            spin-iters))

(define-prim (##zero-gc-broadcast-wait-park! ring cur-pos timeout-us)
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
    ___res = ___EXT(___zero_gc_broadcast_wait_park) (___ps, ___a1, ___a2, ___a3);
    ___R_ALL
    ___SET_R0(___FRAME_FETCH_RA)
  }
else
  {
    ___res = ___EXT(___zero_gc_broadcast_wait_park) (___ps, ___a1, ___a2, ___a3);
  }
___RESULT = ___res;

end-of-code
            ring
            cur-pos
            timeout-us))

(define-prim (##zero-gc-broadcast-wait! ring cursor spin-iters timeout-us)
  (##declare (not interrupts-enabled))
  (let ((st (##zero-gc-broadcast-wait-check ring cursor spin-iters)))
    (if (##eq? st #t)
        #t
        (if (or (not (##fixnum? st)) (##fx< st 0))
            -1
            (if (and (##fixnum? timeout-us) (##fx= timeout-us 0))
                #f
                (let ((normal?
                       (##c-code
                        "___RESULT = ___BOOLEAN(___ps->zero_gc_region_active_ == 0 && ___ps->zero_gc_region_depth_ == 0);")))
                  (if normal?
                      (let ((hook ##zero-gc-pre-enter-hook))
                        (if hook (hook))))
                  (let ((res (##zero-gc-broadcast-wait-park! ring st timeout-us)))
                    (if normal?
                        (##c-code
                         "___AW_STORE_RELEASE(&___ps->zero_gc_blocking_wait_, 0);
                          ___RESULT = ___VOID;"))
                    res)))))))

;;;============================================================================
