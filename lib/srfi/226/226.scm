;;;============================================================================

;;; File: "226.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; SRFI 226, Control Features (Official Standard Namespace + Native SMP Core)
;;;
;;; Compiled as a single `(block)` unit in the `srfi/226#` namespace so
;;; cross-subsystem hot paths inline with zero dynamic-dispatch tax:
;;;   - conditions.scm   : official SRFI 226 condition hierarchy
;;;   - state-types.scm  : prompt tags, mc/tc structs, mark window
;;;   - state-window.scm : metacontinuation frame window & spill
;;;   - state-cells.scm  : mark sets, atomic one-shot cells, denv rebasing
;;;   - unwind.scm       : scope-bound exception unwind & split LCA graft
;;;   - prompts.scm      : continuation prompts, transactional abort, barriers
;;;   - cont-replay.scm  : composable, non-composable & raw replay engines
;;;   - cont-capture.scm : multi-shot & lock-free atomic one-shot capture
;;;   - cont-thunk.scm   : predicates & tail-position thunk evaluation
;;;   - cont-callin.scm  : fast call-in & public call-in / return-to API
;;;   - marks.scm        : O(1) tail-preserving continuation marks
;;;   - control.scm      : parameters, exceptions, initial conts, promises
;;;   - threads.scm      : times, thread-locals, threads, mutexes, interrupts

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
(##include "macros#.scm")

(declare
  (standard-bindings)
  (extended-bindings)
  (block)
  (not safe)
  (inlining-limit 400))

(##define-macro (macro-if-c-compiled then-expr else-expr)
  (let ((co (##global-var-ref (##make-global-var '##compilation-options))))
    (if (and (##pair? co)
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
static inline void ___srfi226_slot_clear_range(
    ___processor_state ___ps, ___SCMOBJ ___obj, ___WORD *___ptr, ___WORD ___n)
{
  if (___EXPECT_FALSE(___SRFI226_SATB_ACTIVE(___ps)))
    {
      for (___WORD ___i = 0; ___i < ___n; ___i++)
        {
          ___GC_WRITE_BARRIER(___ps, ___obj, &___ptr[___i], ___FAL);
          ___WORD_STORE_RELAXED(&___ptr[___i], ___FAL);
        }
    }
  else
    {
      for (___WORD ___i = 0; ___i < ___n; ___i++)
        ___WORD_STORE_RELAXED(&___ptr[___i], ___FAL);
    }
}
end-of-c-declare
 )
 (begin))

(##include "conditions.scm")
(##include "state-types.scm")
(##include "state-window.scm")
(##include "state-cells.scm")
(##include "unwind.scm")
(##include "prompts.scm")
(##include "cont-replay.scm")
(##include "cont-capture.scm")
(##include "cont-thunk.scm")
(##include "cont-callin.scm")
(##include "marks.scm")
(##include "control.scm")

(define %gambit-mutex-lock!
  (let () (##namespace ("" mutex-lock!)) mutex-lock!))
(define %gambit-mutex-unlock!
  (let () (##namespace ("" mutex-unlock!)) mutex-unlock!))

(##include "threads.scm")

(define (%validate-fluid-parameter p)
  (if (not (parameter? p))
      (error "define-fluidified: expected parameter" p))
  p)

;;;============================================================================
