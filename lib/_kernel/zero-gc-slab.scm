;;;============================================================================

;;; File: "zero-gc-slab.scm"

;;; Lock-free zero-GC off-heap slab / shared buffer pool primitives.

;;;============================================================================

(define-prim (##zero-gc-slab-byte-size slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_byte_size) (___ARG1, ___ARG2);

end-of-code
            slot-count
            slot-bytes))

(define-prim (##zero-gc-slab-init! u8vec slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_init) (___ARG1, ___ARG2, ___ARG3);

end-of-code
            u8vec
            slot-count
            slot-bytes))

(define-prim (##make-zero-gc-slab slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___SCMOBJ result;
___FRAME_STORE_RA(___R0)
___W_ALL
result = ___EXT(___make_zero_gc_slab) (___ps, ___ARG1, ___ARG2);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
if (___MEM_ALLOCATED(result))
  ___still_obj_refcount_dec (result);
___RESULT = result;

end-of-code
            slot-count
            slot-bytes))

(define-prim (##zero-gc-slab? obj)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_p) (___ARG1);

end-of-code
            obj))

(define-prim (##zero-gc-slab-capacity slab)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_capacity) (___ARG1);

end-of-code
            slab))

(define-prim (##zero-gc-slab-slot-bytes slab)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_slot_bytes) (___ARG1);

end-of-code
            slab))

(define-prim (##zero-gc-slab-in-use slab)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_in_use) (___ARG1);

end-of-code
            slab))

(define-prim (##zero-gc-slab-shard-count slab)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_shard_count) (___ARG1);

end-of-code
            slab))

(define-prim (##zero-gc-slab-alloc! slab init-refcnt)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_alloc) (___ps, ___ARG1, ___ARG2);

end-of-code
            slab
            init-refcnt))

(define-prim (##zero-gc-slab-retain! slab handle)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_retain) (___ARG1, ___ARG2);

end-of-code
            slab
            handle))

(define-prim (##zero-gc-slab-release! slab handle)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_release) (___ps, ___ARG1, ___ARG2);

end-of-code
            slab
            handle))

(define-prim (##zero-gc-slab-handle-valid? slab handle)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_handle_valid_p) (___ARG1, ___ARG2);

end-of-code
            slab
            handle))

(define-prim (##zero-gc-slab-handle-refcnt slab handle)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_handle_refcnt) (___ARG1, ___ARG2);

end-of-code
            slab
            handle))

(define-prim (##zero-gc-slab-payload-len slab handle)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_payload_len) (___ARG1, ___ARG2);

end-of-code
            slab
            handle))

(define-prim (##zero-gc-slab-set-payload-len! slab handle len)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_set_payload_len) (___ARG1, ___ARG2, ___ARG3);

end-of-code
            slab
            handle
            len))

(define-prim (##zero-gc-slab-u8-ref slab handle byte-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_u8_ref) (___ARG1, ___ARG2, ___ARG3);

end-of-code
            slab
            handle
            byte-idx))

(define-prim (##zero-gc-slab-u8-set! slab handle byte-idx val)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_u8_set) (___ARG1, ___ARG2, ___ARG3, ___ARG4);

end-of-code
            slab
            handle
            byte-idx
            val))

(define-prim (##zero-gc-slab-fixnum-ref slab handle word-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_fixnum_ref) (___ARG1, ___ARG2, ___ARG3);

end-of-code
            slab
            handle
            word-idx))

(define-prim (##zero-gc-slab-fixnum-set! slab handle word-idx val)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_fixnum_set) (___ARG1, ___ARG2, ___ARG3, ___ARG4);

end-of-code
            slab
            handle
            word-idx
            val))

(define-prim (##zero-gc-slab-write-u8! slab handle src-u8 src-start len dst-off)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_write_u8) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6);

end-of-code
            slab
            handle
            src-u8
            src-start
            len
            dst-off))

(define-prim (##zero-gc-slab-read-u8! slab handle dst-u8 dst-start len src-off)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_read_u8) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6);

end-of-code
            slab
            handle
            dst-u8
            dst-start
            len
            src-off))

(define-prim (##zero-gc-slab-write-s64! slab handle src-s64 src-start count dst-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_write_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6, ___sS64VECTOR);

end-of-code
            slab
            handle
            src-s64
            src-start
            count
            dst-idx))

(define-prim (##zero-gc-slab-read-s64! slab handle dst-s64 dst-start count src-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_read_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6, ___sS64VECTOR);

end-of-code
            slab
            handle
            dst-s64
            dst-start
            count
            src-idx))

(define-prim (##zero-gc-slab-write-f64! slab handle src-f64 src-start count dst-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_write_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6, ___sF64VECTOR);

end-of-code
            slab
            handle
            src-f64
            src-start
            count
            dst-idx))

(define-prim (##zero-gc-slab-read-f64! slab handle dst-f64 dst-start count src-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_read_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6, ___sF64VECTOR);

end-of-code
            slab
            handle
            dst-f64
            dst-start
            count
            src-idx))

(define-prim (##zero-gc-slab-fd-try-read! slab handle fd offset max-len)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_fd_try_read) (___ps, ___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5);

end-of-code
            slab
            handle
            fd
            offset
            max-len))

(define-prim (##zero-gc-slab-fd-try-write! slab handle fd offset len)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_fd_try_write) (___ps, ___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5);

end-of-code
            slab
            handle
            fd
            offset
            len))

(define-prim ##zero-gc-slab-fd-read-park!
  (c-lambda (scheme-object  ;; slab
             scheme-object  ;; handle
             scheme-object  ;; fd
             scheme-object  ;; offset
             scheme-object) ;; max-len
            scheme-object
   "___return(___EXT(___zero_gc_slab_fd_read) (___ps, ___arg1, ___arg2, ___arg3, ___arg4, ___arg5));"))

(define-prim ##zero-gc-slab-fd-write-park!
  (c-lambda (scheme-object  ;; slab
             scheme-object  ;; handle
             scheme-object  ;; fd
             scheme-object  ;; offset
             scheme-object) ;; len
            scheme-object
   "___return(___EXT(___zero_gc_slab_fd_write) (___ps, ___arg1, ___arg2, ___arg3, ___arg4, ___arg5));"))

(define-prim (##zero-gc-slab-fd-read! slab handle fd offset max-len)
  (##declare (not interrupts-enabled))
  (let ((normal?
         (##c-code
          "___RESULT = ___BOOLEAN(___ps->zero_gc_region_active_ == 0 && ___ps->zero_gc_region_depth_ == 0);")))
    (if normal?
        (let ((hook ##zero-gc-pre-enter-hook))
          (if hook (hook))))
    (let ((res (##zero-gc-slab-fd-read-park! slab handle fd offset max-len)))
      (if normal?
          (##c-code
           "___AW_STORE_RELEASE(&___ps->zero_gc_blocking_wait_, 0);
            ___RESULT = ___VOID;"))
      res)))

(define-prim (##zero-gc-slab-fd-write! slab handle fd offset len)
  (##declare (not interrupts-enabled))
  (let ((normal?
         (##c-code
          "___RESULT = ___BOOLEAN(___ps->zero_gc_region_active_ == 0 && ___ps->zero_gc_region_depth_ == 0);")))
    (if normal?
        (let ((hook ##zero-gc-pre-enter-hook))
          (if hook (hook))))
    (let ((res (##zero-gc-slab-fd-write-park! slab handle fd offset len)))
      (if normal?
          (##c-code
           "___AW_STORE_RELEASE(&___ps->zero_gc_blocking_wait_, 0);
            ___RESULT = ___VOID;"))
      res)))

(define-prim (##zero-gc-fd-set-nonblock! fd enable?)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_fd_set_nonblock) (___ARG1, ___ARG2);

end-of-code
            fd
            enable?))

(define-prim (##zero-gc-fd-pipe! out-s64vec)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_fd_pipe) (___ARG1);

end-of-code
            out-s64vec))

(define-prim (##zero-gc-fd-close! fd)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_fd_close) (___ARG1);

end-of-code
            fd))

(define-prim (##zero-gc-slab-fd-try-readv! slab handles offsets lens count fd)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_fd_try_readv) (___ps, ___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6);

end-of-code
            slab
            handles
            offsets
            lens
            count
            fd))

(define-prim (##zero-gc-slab-fd-try-writev! slab handles offsets lens count fd)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_slab_fd_try_writev) (___ps, ___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6);

end-of-code
            slab
            handles
            offsets
            lens
            count
            fd))

(define-prim ##zero-gc-slab-fd-readv-park!
  (c-lambda (scheme-object  ;; slab
             scheme-object  ;; handles-s64vec
             scheme-object  ;; offsets-s64vec
             scheme-object  ;; lens-s64vec
             scheme-object  ;; count
             scheme-object) ;; fd
            scheme-object
   "___return(___EXT(___zero_gc_slab_fd_readv) (___ps, ___arg1, ___arg2, ___arg3, ___arg4, ___arg5, ___arg6));"))

(define-prim ##zero-gc-slab-fd-writev-park!
  (c-lambda (scheme-object  ;; slab
             scheme-object  ;; handles-s64vec
             scheme-object  ;; offsets-s64vec
             scheme-object  ;; lens-s64vec
             scheme-object  ;; count
             scheme-object) ;; fd
            scheme-object
   "___return(___EXT(___zero_gc_slab_fd_writev) (___ps, ___arg1, ___arg2, ___arg3, ___arg4, ___arg5, ___arg6));"))

(define-prim (##zero-gc-slab-fd-readv! slab handles offsets lens count fd)
  (##declare (not interrupts-enabled))
  (let ((normal?
         (##c-code
          "___RESULT = ___BOOLEAN(___ps->zero_gc_region_active_ == 0 && ___ps->zero_gc_region_depth_ == 0);")))
    (if normal?
        (let ((hook ##zero-gc-pre-enter-hook))
          (if hook (hook))))
    (let ((res (##zero-gc-slab-fd-readv-park! slab handles offsets lens count fd)))
      (if normal?
          (##c-code
           "___AW_STORE_RELEASE(&___ps->zero_gc_blocking_wait_, 0);
            ___RESULT = ___VOID;"))
      res)))

(define-prim (##zero-gc-slab-fd-writev! slab handles offsets lens count fd)
  (##declare (not interrupts-enabled))
  (let ((normal?
         (##c-code
          "___RESULT = ___BOOLEAN(___ps->zero_gc_region_active_ == 0 && ___ps->zero_gc_region_depth_ == 0);")))
    (if normal?
        (let ((hook ##zero-gc-pre-enter-hook))
          (if hook (hook))))
    (let ((res (##zero-gc-slab-fd-writev-park! slab handles offsets lens count fd)))
      (if normal?
          (##c-code
           "___AW_STORE_RELEASE(&___ps->zero_gc_blocking_wait_, 0);
            ___RESULT = ___VOID;"))
      res)))

;;;============================================================================
