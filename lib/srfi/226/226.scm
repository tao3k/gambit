;;;============================================================================

;;; File: "226.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; SRFI 226, Control Features (Official Standard Namespace + Native SMP Core)
;;;
;;; Compiled as a single `(block)` unit so cross-subsystem hot paths inline
;;; with zero dynamic-dispatch tax while cleanly modularized by responsibility:
;;;   - impl-conditions.scm   : official SRFI 226 condition hierarchy
;;;   - impl-state-types.scm  : prompt tags, mc/tc structs, mark window
;;;   - impl-state-window.scm : metacontinuation frame window & spill
;;;   - impl-state-cells.scm  : mark sets, atomic one-shot cells, denv rebasing
;;;   - impl-unwind.scm       : scope-bound exception unwind & split LCA graft
;;;   - impl-prompt.scm       : continuation prompts, transactional abort, barriers
;;;   - impl-cont-replay.scm  : composable, non-composable & raw replay engines
;;;   - impl-cont-capture.scm : multi-shot & lock-free atomic one-shot capture
;;;   - impl-cont-thunk.scm   : predicates & tail-position thunk evaluation
;;;   - impl-cont-callin.scm  : fast call-in & public call-in / return-to API
;;;   - impl-marks.scm        : O(1) tail-preserving continuation marks
;;;   - impl-control.scm      : parameters, exceptions, initial conts, promises
;;;   - impl-threads.scm      : times, thread-locals, threads, mutexes, interrupts

(##supply-module srfi/226)

(##namespace ("srfi/226#"))
(##include "~~lib/gambit/prim/prim#.scm")
(##include "~~lib/_gambit#.scm")
(##include "~~lib/_thread#.scm")
(##namespace (""
  apply
  append
  car
  cdr
  cons
  eq?
  error
  fixnum?
  fx+
  fx-
  fx*
  fx<
  fx<=
  fx=
  fx>
  fx>=
  list
  list?
  make-vector
  not
  null?
  pair?
  procedure?
  real?
  reverse
  set-cdr!
  string?
  values
  +))
(##include "226#.scm")
(##include "_internal#.scm")

(declare
  (standard-bindings)
  (extended-bindings)
  (block)
  (not safe)
  (inlining-limit 400))

(##define-macro (macro-if-c-compiled then-expr else-expr)
  (let ((co (##global-var-ref (##make-global-var '##compilation-options))))
    (if (and (##not (##unbound? co))
             (let ((t (##assq 'target co)))
               (or (##not t) (##eq? (##cadr t) 'C))))
        then-expr
        else-expr)))

(macro-if-c-compiled
 (c-declare #<<end-of-c-declare
#ifdef ___GC_WRITE_BARRIER
#define ___SRFI226_HAS_SATB 1
#define ___SRFI226_SATB_ACTIVE(ps) ((ps)->mem.satb_active_ != 0)
#define ___SRFI226_SATB_EPOCH(ps) (___FIX((___WORD)((ps)->mem.satb_seen_epoch_ & ___MAX_FIX)))
#else
#define ___GC_WRITE_BARRIER(ps, obj, slot, val) ((void)0)
#define ___SRFI226_SATB_ACTIVE(ps) (0)
#define ___SRFI226_SATB_EPOCH(ps) (___FIX(0))
#endif
static inline ___WORD ___srfi226_cas_word(
    ___VOLATILE ___WORD *p, ___WORD expected, ___WORD desired)
{
  ___WORD cur = expected;
#if defined(__GNUC__) || defined(__clang__)
  __atomic_compare_exchange_n(p, &cur, desired, 0,
                              __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
#else
  cur = ___COMPARE_AND_SWAP_WORD(p, expected, desired);
#endif
  return cur;
}
static inline void ___srfi226_slot_store(
    ___processor_state ___ps, ___SCMOBJ ___obj, ___WORD *___slot, ___SCMOBJ ___val)
{
  ___GC_WRITE_BARRIER(___ps, ___obj, ___slot, ___val);
  ___WORD_STORE_RELAXED(___slot, ___val);
}
end-of-c-declare
 )
 (begin))

(##include "impl-conditions.scm")
(##include "impl-state-types.scm")
(##include "impl-state-window.scm")
(##include "impl-state-cells.scm")
(##include "impl-unwind.scm")
(##include "impl-prompt.scm")
(##include "impl-cont-replay.scm")
(##include "impl-cont-capture.scm")
(##include "impl-cont-thunk.scm")
(##include "impl-cont-callin.scm")
(##include "impl-marks.scm")
(##include "impl-control.scm")

(define %gambit-mutex-lock!
  (let () (##namespace ("" mutex-lock!)) mutex-lock!))
(define %gambit-mutex-unlock!
  (let () (##namespace ("" mutex-unlock!)) mutex-unlock!))

(##include "impl-threads.scm")

(define (%validate-fluid-parameter p)
  (if (not (parameter? p))
      (error "define-fluidified: expected parameter" p))
  p)

;;;============================================================================
