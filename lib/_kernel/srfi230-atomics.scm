;;;============================================================================

;;; File: "_kernel/srfi230-atomics.scm"

;;; Low-level SRFI 230 atomic memory primitives bound in the kernel (C backend).
;;; Higher-level type checking, memory-order syntax, and R7RS exports live in
;;; lib/srfi/230/.

;;;============================================================================

(define-prim (##atomic-fence mo)
  (##c-code #<<end-of-code
    ___srfi230_fence (___INT(___ARG1));
    ___RESULT = ___VOID;
end-of-code
   mo))

(define-prim (##atomic-flag-test-and-set! flag mo)
  (##c-code #<<end-of-code
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, ___ARG1, 1);
    ___SCMOBJ old = ___srfi230_swap_imm (___ps, slot, ___FIX(1), ___INT(___ARG2));
    ___RESULT = (old != ___FIX(0)) ? ___TRU : ___FAL;
end-of-code
   flag
   mo))

(define-prim (##atomic-flag-clear! flag mo)
  (##c-code #<<end-of-code
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, ___ARG1, 1);
    ___srfi230_store_imm (___ps, slot, ___FIX(0), ___INT(___ARG2));
    ___RESULT = ___VOID;
end-of-code
   flag
   mo))

(define-prim (##atomic-box-ref box mo)
  (##c-code #<<end-of-code
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, ___ARG1, 1);
    ___RESULT = ___srfi230_load_scmobj (slot, ___INT(___ARG2));
end-of-code
   box
   mo))

(define-prim (##atomic-box-set! box val mo)
  (##c-code #<<end-of-code
    ___SCMOBJ obj = ___ARG1;
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, obj, 1);
    ___srfi230_store_scmobj (___ps, obj, slot, ___ARG2, ___INT(___ARG3));
    ___RESULT = ___VOID;
end-of-code
   box
   val
   mo))

(define-prim (##atomic-box-swap! box val mo)
  (##c-code #<<end-of-code
    ___SCMOBJ obj = ___ARG1;
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, obj, 1);
    ___RESULT = ___srfi230_swap_scmobj (___ps, obj, slot, ___ARG2, ___INT(___ARG3));
end-of-code
   box
   val
   mo))

(define-prim (##atomic-box-compare-and-swap! box expected desired mo)
  (##c-code #<<end-of-code
    ___SCMOBJ obj = ___ARG1;
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, obj, 1);
    ___RESULT = ___srfi230_cas_scmobj (___ps, obj, slot, ___ARG2, ___ARG3, ___INT(___ARG4));
end-of-code
   box
   expected
   desired
   mo))

(define-prim (##atomic-fxbox-set! fxbox fx mo)
  (##c-code #<<end-of-code
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, ___ARG1, 1);
    ___srfi230_store_imm (___ps, slot, ___ARG2, ___INT(___ARG3));
    ___RESULT = ___VOID;
end-of-code
   fxbox
   fx
   mo))

(define-prim (##atomic-fxbox-swap! fxbox fx mo)
  (##c-code #<<end-of-code
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, ___ARG1, 1);
    ___RESULT = ___srfi230_swap_imm (___ps, slot, ___ARG2, ___INT(___ARG3));
end-of-code
   fxbox
   fx
   mo))

(define-prim (##atomic-fxbox-compare-and-swap! fxbox expected desired mo)
  (##c-code #<<end-of-code
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, ___ARG1, 1);
    ___RESULT = ___srfi230_cas_imm (___ps, slot, ___ARG2, ___ARG3, ___INT(___ARG4));
end-of-code
   fxbox
   expected
   desired
   mo))

(define-prim (##atomic-fxbox+/fetch! fxbox delta mo)
  (##c-code #<<end-of-code
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, ___ARG1, 1);
    ___SRFI230_PRE_WRITE_IMM (___ps, slot);
    ___RESULT = ___srfi230_fx_fetch_add (slot, ___ARG2, ___INT(___ARG3));
end-of-code
   fxbox
   delta
   mo))

(define-prim (##atomic-fxbox-/fetch! fxbox delta mo)
  (##c-code #<<end-of-code
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, ___ARG1, 1);
    ___SRFI230_PRE_WRITE_IMM (___ps, slot);
    ___RESULT = ___srfi230_fx_fetch_sub (slot, ___ARG2, ___INT(___ARG3));
end-of-code
   fxbox
   delta
   mo))

(define-prim (##atomic-fxbox-and/fetch! fxbox mask mo)
  (##c-code #<<end-of-code
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, ___ARG1, 1);
    ___SRFI230_PRE_WRITE_IMM (___ps, slot);
    ___RESULT = ___srfi230_fx_fetch_and (slot, ___ARG2, ___INT(___ARG3));
end-of-code
   fxbox
   mask
   mo))

(define-prim (##atomic-fxbox-ior/fetch! fxbox mask mo)
  (##c-code #<<end-of-code
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, ___ARG1, 1);
    ___SRFI230_PRE_WRITE_IMM (___ps, slot);
    ___RESULT = ___srfi230_fx_fetch_ior (slot, ___ARG2, ___INT(___ARG3));
end-of-code
   fxbox
   mask
   mo))

(define-prim (##atomic-fxbox-xor/fetch! fxbox mask mo)
  (##c-code #<<end-of-code
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, ___ARG1, 1);
    ___SRFI230_PRE_WRITE_IMM (___ps, slot);
    ___RESULT = ___srfi230_fx_fetch_xor (slot, ___ARG2, ___INT(___ARG3));
end-of-code
   fxbox
   mask
   mo))

(define-prim (##atomic-pair-ref ap mo)
  (##c-code #<<end-of-code
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, ___ARG1, 1);
    ___RESULT = ___srfi230_load_pair_cell (slot, ___INT(___ARG2));
end-of-code
   ap
   mo))

(define-prim (##atomic-pair-compare-and-swap! ap exp-a exp-b new-pair mo)
  (##c-code #<<end-of-code
    ___SCMOBJ obj = ___ARG1;
    ___SCMOBJ *slot = &___FIELD(STRUCTURE, obj, 1);
    ___RESULT = ___srfi230_pair_cas (___ps, obj, slot, ___ARG2, ___ARG3, ___ARG4, ___INT(___ARG5));
end-of-code
   ap
   exp-a
   exp-b
   new-pair
   mo))
