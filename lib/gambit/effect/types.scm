;;;============================================================================

;;; File: "types.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Core types and SATB-watermark-safe one-shot direct return primitive
;;; for `(gambit effect)`. Internal slot accessors and C23 atomic state ops
;;; are expanded inline via compile-time macros in `_internal#.scm`.

;;;----------------------------------------------------------------------------
;;; Constants & Effect Identity

(define %EC-ONE-SHOT-LIVE     0)
(define %EC-ONE-SHOT-CONSUMED 1)
(define %EC-MULTISHOT-COW     2)

(define %GEN-INIT      0)
(define %GEN-RUNNING   1)
(define %GEN-SUSPENDED 2)
(define %GEN-DONE      3)

(define %ABSENT (list 'gambit-effect-absent))

(define-type effect
  id: 8B1F3A70-9C24-4D6B-A5E1-EFF000000001
  constructor: %make-effect
  predicate: effect?
  (name %effect-name))

(define (make-effect #!optional (name 'effect))
  (%make-effect name))

(define (effect-name eff)
  (if (not (effect? eff))
      (error "effect-name: expected effect" eff)
      (%effect-name eff)))

;;;----------------------------------------------------------------------------
;;; Handler Evidence Entries, Frames, Continuations, Capabilities & Generators

(define-type %handler-entry
  id: 8B1F3A70-9C24-4D6B-A5E1-EFF000000002
  constructor: %make-handler-entry
  predicate: %handler-entry?
  (effect %raw-entry-effect)
  (kind   %raw-entry-kind)   ;; 'tail, 'suspend, or 'gen
  (proc   %raw-entry-proc))  ;; handler procedure (or %generator when kind == 'gen)

(define-type %handler-frame
  id: 8B1F3A70-9C24-4D6B-A5E1-EFF000000003
  constructor: %make-handler-frame-4
  predicate: %handler-frame?
  (tag     %raw-frame-tag)                        ;; SRFI 226 prompt tag (or #f for pure tail-resumptive)
  (entries %raw-frame-entries)                    ;; list of %handler-entry
  (eh      %raw-frame-eh      %raw-frame-eh-set!) ;; scope-matched exception handler for zero-alloc tail perform
  (dw      %raw-frame-dw      %raw-frame-dw-set!));; scope-matched dynwind level for zero-alloc tail perform

(define-type effect-continuation
  id: 8B1F3A70-9C24-4D6B-A5E1-EFF000000004
  constructor: %make-effect-continuation
  predicate: effect-continuation?
  (sub-k    %raw-ec-sub-k    %raw-ec-sub-k-set!)    ;; native Gambit continuation object
  (pframe   %raw-ec-pframe   %raw-ec-pframe-set!)   ;; saved prompt frame for zero-alloc tail-resume
  (prefix   %raw-ec-prefix   %raw-ec-prefix-set!)   ;; metacontinuation prefix frames (usually '())
  (marks    %raw-ec-marks    %raw-ec-marks-set!)    ;; captured continuation marks (usually '())
  (handlers %raw-ec-handlers %raw-ec-handlers-set!) ;; captured inner effect handlers (usually '())
  (frame    %raw-ec-frame    %raw-ec-frame-set!)    ;; deep handler frame to reinstall on resume
  (state    %raw-ec-state))                         ;; C: inline atomic fixnum (0/1/2); non-C: atomic-fxbox

(define-type effect-capability
  id: 8B1F3A70-9C24-4D6B-A5E1-EFF000000005
  constructor: %make-capability
  predicate: effect-capability?
  (kind  %raw-cap-kind)   ;; 'tail or 'suspend
  (proc  %raw-cap-proc)   ;; handler procedure
  (frame %raw-cap-frame)) ;; %handler-frame (for suspending capabilities) or region meta vector

(define-type %generator
  id: 8B1F3A70-9C24-4D6B-A5E1-EFF000000006
  constructor: %make-gen-raw
  predicate: %generator?
  (state     %raw-gen-state     %raw-gen-state-set!)     ;; C: inline atomic fixnum (0..3); non-C: atomic-fxbox
  (sub-k     %raw-gen-sub-k     %raw-gen-sub-k-set!)     ;; suspended continuation (raw k or effect-continuation)
  (pframe    %raw-gen-pframe    %raw-gen-pframe-set!)    ;; reusable %mc-frame (reallocated if frozen)
  (frame     %raw-gen-frame)                             ;; %handler-frame for yield
  (mc-cell   %raw-gen-mc-cell   %raw-gen-mc-cell-set!)   ;; reusable cons cell for st.mc when pframe unfrozen
  (h-cell    %raw-gen-h-cell    %raw-gen-h-cell-set!)    ;; reusable cons cell for st.handlers when pframe unfrozen
  (thunk     %raw-gen-thunk     %raw-gen-thunk-set!)     ;; initial generator body (cleared on start)
  (unwind-fn %raw-gen-unwind-fn %raw-gen-unwind-fn-set!));; cached exception-unwind hook (allocated once)

;;;----------------------------------------------------------------------------
;;; Same-Denv SATB-Safe One-Shot Direct Continuation Return

(define (%return-oneshot-same-denv! cont val)
  (##declare (not inline) (not interrupts-enabled))
  (macro-if-c-compiled
   (if (##c-code
        "___SCMOBJ ___cont = ___ARG1;
         ___SCMOBJ ___val  = ___ARG2;
         if (___TESTTYPE(___cont, ___tCONTINUATION)) {
           ___SCMOBJ ___thr    = ___CURRENTTHREAD;
           ___SCMOBJ ___cur_d  = ___THREAD_DENV_FIELD(___thr);
           ___SCMOBJ ___cont_d = ___CONTINUATION_DENV_FIELD(___cont);
           if (___cur_d == ___cont_d ||
               (___VECTORREF(___cur_d, ___FIX(1L)) == ___VECTORREF(___cont_d, ___FIX(1L)) &&
                ___VECTORREF(___cur_d, ___FIX(0L)) == ___VECTORREF(___cont_d, ___FIX(0L)) &&
                ___VECTORREF(___cur_d, ___FIX(2L)) == ___VECTORREF(___cont_d, ___FIX(2L)))) {
             ___WORD ___ra;
             ___WORD *___new_fp;
             if (___EXT(___try_return_oneshot_fiber_cont)(___ps, ___cont, &___ra, &___new_fp)) {
               ___SET_FP(___new_fp)
               ___SET_R1(___val)
#if ___NB_GVM_REGS > 2
               ___SET_R2(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 3
               ___SET_R3(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 4
               ___SET_R4(___FIX(0L))
#endif
               ___JUMPEXTPRM(___NOTHING, ___ra)
             }
           }
         }
         ___RESULT = ___FAL;"
        cont val)
       (##void)
       (##continuation-return cont val))
   (##continuation-return cont val)))

;;;============================================================================
