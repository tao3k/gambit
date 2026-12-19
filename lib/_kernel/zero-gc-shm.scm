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
