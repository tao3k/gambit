;;;============================================================================

;;; File: "_kernel/zero-gc-shm.scm"

;;; External Shared-Memory Region Attach Custody (`shm-attach.inc`).

;;;============================================================================

(define-prim (##zero-gc-shm-ring-required-bytes slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_shm_ring_required_bytes) (___ARG1, ___ARG2);

end-of-code
            slot-count slot-bytes))

(define-prim (##zero-gc-shm-ring-init-at base-addr byte-len slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

int ___ri;
___SCMOBJ ___res;
___SCMOBJ ___a1 = ___ARG1;
___SCMOBJ ___a2 = ___ARG2;
___SCMOBJ ___a3 = ___ARG3;
___SCMOBJ ___a4 = ___ARG4;
___FRAME_STORE_RA(___R0)
___W_ALL
for (___ri = 1; ___ri < ___NB_GVM_REGS; ___ri++)
  ___ps->r[___ri] = ___FAL;
___res = ___EXT(___zero_gc_shm_ring_init_at) (___ps, ___a1, ___a2, ___a3, ___a4);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
___RESULT = ___res;

end-of-code
            base-addr byte-len slot-count slot-bytes))

(define-prim (##zero-gc-shm-ring-attach base-addr byte-len)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

int ___ri;
___SCMOBJ ___res;
___SCMOBJ ___a1 = ___ARG1;
___SCMOBJ ___a2 = ___ARG2;
___FRAME_STORE_RA(___R0)
___W_ALL
for (___ri = 1; ___ri < ___NB_GVM_REGS; ___ri++)
  ___ps->r[___ri] = ___FAL;
___res = ___EXT(___zero_gc_shm_ring_attach) (___ps, ___a1, ___a2);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
___RESULT = ___res;

end-of-code
            base-addr byte-len))

(define-prim (##zero-gc-shm-ring-try-push-u8! view src-u8 len)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_shm_ring_try_push_u8) (___ARG1, ___ARG2, ___ARG3);

end-of-code
            view src-u8 len))

(define-prim (##zero-gc-shm-ring-try-pop-u8! view dst-u8)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_shm_ring_try_pop_u8) (___ARG1, ___ARG2);

end-of-code
            view dst-u8))

(define-prim (##zero-gc-shm-view-detach! view)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_shm_view_detach) (___ARG1);

end-of-code
            view))

(define-prim (##zero-gc-shm-view-active-pins view)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_shm_view_active_pins) (___ARG1);

end-of-code
            view))

(define-prim (##zero-gc-shm-view-detached? view)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___RESULT = ___EXT(___zero_gc_shm_view_detached_p) (___ARG1);

end-of-code
            view))

(define-prim (##zero-gc-still-u8vector-addr u8vec)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

int ___ri;
___SCMOBJ ___res;
___SCMOBJ ___a1 = ___ARG1;
___FRAME_STORE_RA(___R0)
___W_ALL
for (___ri = 1; ___ri < ___NB_GVM_REGS; ___ri++)
  ___ps->r[___ri] = ___FAL;
___res = ___EXT(___zero_gc_still_u8vector_addr) (___ps, ___a1);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
___RESULT = ___res;

end-of-code
            u8vec))

(define-prim (##zero-gc-shm-broadcast-required-bytes slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_broadcast_required_bytes) (___ARG1, ___ARG2);
end-of-code
            slot-count slot-bytes))

(define-prim (##zero-gc-shm-broadcast-init-at base-addr byte-len slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
int ___ri;
___SCMOBJ ___res;
___SCMOBJ ___a1 = ___ARG1;
___SCMOBJ ___a2 = ___ARG2;
___SCMOBJ ___a3 = ___ARG3;
___SCMOBJ ___a4 = ___ARG4;
___FRAME_STORE_RA(___R0)
___W_ALL
for (___ri = 1; ___ri < ___NB_GVM_REGS; ___ri++)
  ___ps->r[___ri] = ___FAL;
___res = ___EXT(___zero_gc_shm_broadcast_init_at) (___ps, ___a1, ___a2, ___a3, ___a4);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
___RESULT = ___res;
end-of-code
            base-addr byte-len slot-count slot-bytes))

(define-prim (##zero-gc-shm-broadcast-attach base-addr byte-len)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
int ___ri;
___SCMOBJ ___res;
___SCMOBJ ___a1 = ___ARG1;
___SCMOBJ ___a2 = ___ARG2;
___FRAME_STORE_RA(___R0)
___W_ALL
for (___ri = 1; ___ri < ___NB_GVM_REGS; ___ri++)
  ___ps->r[___ri] = ___FAL;
___res = ___EXT(___zero_gc_shm_broadcast_attach) (___ps, ___a1, ___a2);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
___RESULT = ___res;
end-of-code
            base-addr byte-len))

(define-prim (##zero-gc-shm-broadcast-publish-u8! view src-u8 len)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_broadcast_publish_u8) (___ARG1, ___ARG2, ___ARG3);
end-of-code
            view src-u8 len))

(define-prim (##zero-gc-shm-broadcast-try-read-u8! view cursor dst-u8)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_broadcast_try_read_u8) (___ARG1, ___ARG2, ___ARG3);
end-of-code
            view cursor dst-u8))

(define-prim (##zero-gc-shm-broadcast-publish-f64! view src-f64 elem-count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_broadcast_publish_words) (___ARG1, ___ARG2, ___ARG3, ___sF64VECTOR);
end-of-code
            view src-f64 elem-count))

(define-prim (##zero-gc-shm-broadcast-try-read-f64! view cursor dst-f64)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_broadcast_try_read_words) (___ARG1, ___ARG2, ___ARG3, ___sF64VECTOR);
end-of-code
            view cursor dst-f64))

(define-prim (##zero-gc-shm-broadcast-publish-f32! view src-f32 elem-count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_broadcast_publish_words) (___ARG1, ___ARG2, ___ARG3, ___sF32VECTOR);
end-of-code
            view src-f32 elem-count))

(define-prim (##zero-gc-shm-broadcast-try-read-f32! view cursor dst-f32)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_broadcast_try_read_words) (___ARG1, ___ARG2, ___ARG3, ___sF32VECTOR);
end-of-code
            view cursor dst-f32))

(define-prim (##zero-gc-shm-broadcast-publish-s64! view src-s64 elem-count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_broadcast_publish_words) (___ARG1, ___ARG2, ___ARG3, ___sS64VECTOR);
end-of-code
            view src-s64 elem-count))

(define-prim (##zero-gc-shm-broadcast-try-read-s64! view cursor dst-s64)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_broadcast_try_read_words) (___ARG1, ___ARG2, ___ARG3, ___sS64VECTOR);
end-of-code
            view cursor dst-s64))

(define-prim (##zero-gc-shm-broadcast-publish-u64! view src-u64 elem-count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_broadcast_publish_words) (___ARG1, ___ARG2, ___ARG3, ___sU64VECTOR);
end-of-code
            view src-u64 elem-count))

(define-prim (##zero-gc-shm-broadcast-try-read-u64! view cursor dst-u64)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_broadcast_try_read_words) (___ARG1, ___ARG2, ___ARG3, ___sU64VECTOR);
end-of-code
            view cursor dst-u64))

(define-prim (##zero-gc-shm-slab-required-bytes slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_required_bytes) (___ARG1, ___ARG2);
end-of-code
            slot-count slot-bytes))

(define-prim (##zero-gc-shm-slab-init-at base-addr byte-len slot-count slot-bytes)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
int ___ri;
___SCMOBJ ___res;
___SCMOBJ ___a1 = ___ARG1;
___SCMOBJ ___a2 = ___ARG2;
___SCMOBJ ___a3 = ___ARG3;
___SCMOBJ ___a4 = ___ARG4;
___FRAME_STORE_RA(___R0)
___W_ALL
for (___ri = 1; ___ri < ___NB_GVM_REGS; ___ri++)
  ___ps->r[___ri] = ___FAL;
___res = ___EXT(___zero_gc_shm_slab_init_at) (___ps, ___a1, ___a2, ___a3, ___a4);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
___RESULT = ___res;
end-of-code
            base-addr byte-len slot-count slot-bytes))

(define-prim (##zero-gc-shm-slab-attach base-addr byte-len)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
int ___ri;
___SCMOBJ ___res;
___SCMOBJ ___a1 = ___ARG1;
___SCMOBJ ___a2 = ___ARG2;
___FRAME_STORE_RA(___R0)
___W_ALL
for (___ri = 1; ___ri < ___NB_GVM_REGS; ___ri++)
  ___ps->r[___ri] = ___FAL;
___res = ___EXT(___zero_gc_shm_slab_attach) (___ps, ___a1, ___a2);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
___RESULT = ___res;
end-of-code
            base-addr byte-len))

(define-prim (##zero-gc-shm-slab-alloc! view)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_alloc) (___ARG1);
end-of-code
            view))

(define-prim (##zero-gc-shm-slab-retain! view handle)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_retain) (___ARG1, ___ARG2);
end-of-code
            view handle))

(define-prim (##zero-gc-shm-slab-release! view handle)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_release) (___ARG1, ___ARG2);
end-of-code
            view handle))

(define-prim (##zero-gc-shm-slab-write-u8! view handle src-u8 len)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_write_u8) (___ARG1, ___ARG2, ___ARG3, ___ARG4);
end-of-code
            view handle src-u8 len))

(define-prim (##zero-gc-shm-slab-read-u8! view handle dst-u8)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_read_u8) (___ARG1, ___ARG2, ___ARG3);
end-of-code
            view handle dst-u8))

(define-prim (##zero-gc-shm-slab-write-f64! view handle src-f64 src-start count dst-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_write_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6, ___sF64VECTOR);
end-of-code
            view handle src-f64 src-start count dst-idx))

(define-prim (##zero-gc-shm-slab-read-f64! view handle dst-f64 dst-start count src-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_read_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6, ___sF64VECTOR);
end-of-code
            view handle dst-f64 dst-start count src-idx))

(define-prim (##zero-gc-shm-slab-write-f32! view handle src-f32 src-start count dst-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_write_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6, ___sF32VECTOR);
end-of-code
            view handle src-f32 src-start count dst-idx))

(define-prim (##zero-gc-shm-slab-read-f32! view handle dst-f32 dst-start count src-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_read_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6, ___sF32VECTOR);
end-of-code
            view handle dst-f32 dst-start count src-idx))

(define-prim (##zero-gc-shm-slab-write-s64! view handle src-s64 src-start count dst-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_write_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6, ___sS64VECTOR);
end-of-code
            view handle src-s64 src-start count dst-idx))

(define-prim (##zero-gc-shm-slab-read-s64! view handle dst-s64 dst-start count src-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_read_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6, ___sS64VECTOR);
end-of-code
            view handle dst-s64 dst-start count src-idx))

(define-prim (##zero-gc-shm-slab-write-u64! view handle src-u64 src-start count dst-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_write_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6, ___sU64VECTOR);
end-of-code
            view handle src-u64 src-start count dst-idx))

(define-prim (##zero-gc-shm-slab-read-u64! view handle dst-u64 dst-start count src-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_read_words) (___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5, ___ARG6, ___sU64VECTOR);
end-of-code
            view handle dst-u64 dst-start count src-idx))

(define-prim (##zero-gc-shm-slab-make-span)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
int ___ri;
___SCMOBJ ___res;
___FRAME_STORE_RA(___R0)
___W_ALL
for (___ri = 1; ___ri < ___NB_GVM_REGS; ___ri++)
  ___ps->r[___ri] = ___FAL;
___res = ___EXT(___zero_gc_shm_slab_make_span) (___ps);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
___RESULT = ___res;
end-of-code
            ))

(define-prim (##zero-gc-shm-slab-span-bind! span view handle elem-off count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_slab_span_bind) (___ps, ___ARG1, ___ARG2, ___ARG3, ___ARG4, ___ARG5);
end-of-code
            span view handle elem-off count))

(define-prim (##zero-gc-shm-ring-reserve-span! span view elem-off count)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_ring_reserve_span) (___ps, ___ARG1, ___ARG2, ___ARG3, ___ARG4);
end-of-code
            span view elem-off count))

(define-prim (##zero-gc-shm-ring-commit-span! span view payload-bytes)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_ring_commit_span) (___ps, ___ARG1, ___ARG2, ___ARG3);
end-of-code
            span view payload-bytes))

(define-prim (##zero-gc-shm-ring-peek-span! span view elem-bytes)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_ring_peek_span) (___ps, ___ARG1, ___ARG2, ___ARG3);
end-of-code
            span view elem-bytes))

(define-prim (##zero-gc-shm-ring-release-span! span view)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___RESULT = ___EXT(___zero_gc_shm_ring_release_span) (___ps, ___ARG1, ___ARG2);
end-of-code
            span view))
