;;;============================================================================

;;; File: "_internal#.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Internal subsystem namespace bindings for `(gambit effect)`.
;;; Included once in `effect.scm` so every subsystem submodule shares a single
;;; `(block)` compilation unit while retaining explicit namespace ownership.

(##namespace ("gambit/effect/types#"
  %tc-fast
  %st-restore-mbh!
  %st-mc
  %st-mc-set!
  %st-marks
  %st-marks-set!
  %st-barriers
  %st-barriers-set!
  %st-handlers
  %st-handlers-set!
  %st-rewind-frame
  %st-rewind-frame-set!
  %st-eh-outer-denv
  %st-eh-outer-proc
  %st-eh-tramp-denv
  %st-eh-tramp-proc
  %st-pctx-eh
  %st-pctx-dw
  %mc-ensure-tramp-denv-fast
  %mc-rebase-cont-denv-from-pframe-fast
  %pf-kind
  %pf-tag
  %pf-handler
  %pf-handler-set!
  %pf-escape-k
  %pf-escape-k-set!
  %pf-marks
  %pf-marks-set!
  %pf-barriers
  %pf-barriers-set!
  %pf-handlers
  %pf-handlers-set!
  %pf-eh-scope
  %pf-eh-scope-set!
  %pf-unwind-hook
  %pf-unwind-hook-set!
  %EC-ONE-SHOT-LIVE
  %EC-ONE-SHOT-CONSUMED
  %EC-MULTISHOT-COW
  %GEN-INIT
  %GEN-RUNNING
  %GEN-SUSPENDED
  %GEN-DONE
  %ABSENT
  %make-effect
  %effect-name
  %handler-entry
  %handler-entry?
  %entry-effect
  %entry-kind
  %entry-proc
  %handler-frame
  %make-handler-frame-4
  %make-handler-frame
  %handler-frame?
  %frame-tag
  %frame-entries
  %frame-eh
  %frame-eh-set!
  %frame-dw
  %frame-dw-set!
  %make-effect-continuation
  %ec-sub-k
  %ec-sub-k-set!
  %ec-pframe
  %ec-pframe-set!
  %ec-prefix
  %ec-prefix-set!
  %ec-marks
  %ec-marks-set!
  %ec-handlers
  %ec-handlers-set!
  %ec-frame
  %ec-frame-set!
  %ec-state
  %generator
  %make-gen-raw
  %generator?
  %gen-state
  %gen-state-set!
  %gen-sub-k
  %gen-sub-k-set!
  %gen-pframe
  %gen-pframe-set!
  %gen-frame
  %gen-mc-cell
  %gen-mc-cell-set!
  %gen-h-cell
  %gen-h-cell-set!
  %gen-thunk
  %gen-thunk-set!
  %gen-unwind-fn
  %gen-unwind-fn-set!
  %make-capability
  %cap-kind
  %cap-proc
  %cap-frame
  %make-ec-state
  %ec-cas-state!
  %make-gen-state
  %gen-cas-state!
  %gen-state-store-rel!
  %return-oneshot-same-denv!))

(##namespace ("gambit/effect/handler#"
  %entries-all-tail?
  %find-entry-in-frame
  %handlers-prefix-before
  %pop-handler-frame!
  %mc-return1-with-fn
  %install-handler-cont!
  %install-handler-cont-scoped!
  %perform-fast-cap-0!
  %perform-fast-cap-1!
  %perform-fast-cap-n!
  %perform-suspend-dispatch))

(##namespace ("gambit/effect/resume#"
  %freeze-ec!
  %clear-consumed-ec!
  %resume-nontail-oneshot-cont!
  %resume-nontail-oneshot!
  %tail-resume-dispatch!
  %resume-checked-1!
  %resume-checked
  %resume-checked-thunk))

(##namespace ("gambit/effect/capability#"
  %cap-pop-guard!
  %cap-split-handlers
  %install-cap-cont!
  %install-cap-cont-scoped!))

(##namespace ("gambit/effect/generator#"
  %gen-yield-swap-cont!
  %gen-yield-slow-handler
  %gen-winding-guard-safe?
  %gen-install-pframe!
  %gen-finish!
  %gen-start-cont!
  %gen-start-cont-scoped!
  %gen-resume-swap-cont!
  %gen-resume-ec-cont!
  %gen-resume-ec!))

;; Guaranteed-inline hot-path macros shared across the single `(block)` unit.
(##define-macro (%tc-fast)
  `(or (macro-thread-control-state (macro-current-thread))
       (%tc-current)))

(##define-macro (%st-restore-mbh! st m b h)
  (let ((s (##gensym)) (mv (##gensym)) (bv (##gensym)) (hv (##gensym)))
    `(let ((,s ,st) (,mv ,m) (,bv ,b) (,hv ,h))
       (if (not (eq? (%st-marks ,s) ,mv)) (%st-marks-set! ,s ,mv))
       (if (not (eq? (%st-barriers ,s) ,bv)) (%st-barriers-set! ,s ,bv))
       (if (not (eq? (%st-handlers ,s) ,hv)) (%st-handlers-set! ,s ,hv)))))

(##define-macro (%mc-ensure-tramp-denv-fast st cur-denv cur-eh)
  (let ((s (##gensym)) (cd (##gensym)) (ce (##gensym)))
    `(let ((,s ,st) (,cd ,cur-denv) (,ce ,cur-eh))
       (if (and (eq? ,cd (%st-eh-outer-denv ,s))
                (eq? ,ce (%st-eh-outer-proc ,s)))
           (%st-eh-tramp-denv ,s)
           (%mc-ensure-tramp-denv ,s ,cd ,ce)))))

(##define-macro (%mc-rebase-cont-denv-from-pframe-fast sub-k orig-pframe base-denv)
  (let ((sk (##gensym)) (pf (##gensym)) (bd (##gensym))
        (ek (##gensym)) (pd (##gensym)) (sd (##gensym)))
    `(let ((,sk ,sub-k) (,pf ,orig-pframe) (,bd ,base-denv))
       (if (and ,pf ,bd (##continuation? ,sk))
           (let* ((,ek (%pf-escape-k ,pf))
                  (,pd (and ,ek (##continuation? ,ek) (##continuation-denv ,ek))))
             (if (not ,pd)
                 ,sk
                 (let ((,sd (##continuation-denv ,sk)))
                   (if (and (eq? (macro-denv-local ,sd) (macro-denv-local ,pd))
                            (eq? (macro-denv-input-port ,sd) (macro-denv-input-port ,pd))
                            (eq? (macro-denv-output-port ,sd) (macro-denv-output-port ,pd))
                            (eq? (macro-denv-local ,sd) (macro-denv-local ,bd))
                            (eq? (macro-denv-input-port ,sd) (macro-denv-input-port ,bd))
                            (eq? (macro-denv-output-port ,sd) (macro-denv-output-port ,bd)))
                       ,sk
                       (%mc-rebase-cont-denv-from-pframe ,sk ,pf ,bd)))))
           ,sk))))

;;;============================================================================
