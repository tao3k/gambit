;;;============================================================================

;;; File: "_internal#.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Internal subsystem namespace bindings and compile-time inline macros for
;;; `(gambit effect)`. Included once in `effect.scm` so every subsystem
;;; submodule shares a single `(block)` compilation unit while retaining
;;; explicit namespace ownership and zero out-of-line slot-accessor calls.

(##namespace ("gambit/effect/types#"
  %tc-fast
  %make-mc-frame-fast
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
  %eh-trampoline-fast?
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
  %raw-entry-effect
  %raw-entry-kind
  %raw-entry-proc
  %entry-effect
  %entry-kind
  %entry-proc
  %handler-frame
  %make-handler-frame-4
  %make-handler-frame
  %handler-frame?
  %raw-frame-tag
  %raw-frame-entries
  %raw-frame-eh
  %raw-frame-eh-set!
  %raw-frame-dw
  %raw-frame-dw-set!
  %frame-tag
  %frame-entries
  %frame-eh
  %frame-eh-set!
  %frame-dw
  %frame-dw-set!
  %make-effect-continuation
  %raw-ec-sub-k
  %raw-ec-sub-k-set!
  %raw-ec-pframe
  %raw-ec-pframe-set!
  %raw-ec-prefix
  %raw-ec-prefix-set!
  %raw-ec-marks
  %raw-ec-marks-set!
  %raw-ec-handlers
  %raw-ec-handlers-set!
  %raw-ec-frame
  %raw-ec-frame-set!
  %raw-ec-state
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
  %raw-gen-state
  %raw-gen-state-set!
  %raw-gen-sub-k
  %raw-gen-sub-k-set!
  %raw-gen-pframe
  %raw-gen-pframe-set!
  %raw-gen-frame
  %raw-gen-mc-cell
  %raw-gen-mc-cell-set!
  %raw-gen-h-cell
  %raw-gen-h-cell-set!
  %raw-gen-thunk
  %raw-gen-thunk-set!
  %raw-gen-unwind-fn
  %raw-gen-unwind-fn-set!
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
  %raw-cap-kind
  %raw-cap-proc
  %raw-cap-frame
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
  %entries-all-tail-fast?
  %find-entry-in-frame
  %find-entry-in-frame-fast
  %handlers-prefix-before
  %pop-handler-frame!
  %pop-handler-frame-fast!
  %mc-return1-with-fn
  %install-handler-cont!
  %install-handler-cont-scoped!
  %perform-fast-cap-0!
  %perform-fast-cap-1!
  %perform-fast-cap-n!
  %perform-suspend-dispatch))

(##namespace ("gambit/effect/resume#"
  %freeze-ec!
  %freeze-ec-fast!
  %clear-consumed-ec!
  %resume-nontail-oneshot-cont!
  %resume-nontail-oneshot!
  %tail-resume-dispatch!
  %resume-checked-1!
  %resume-checked
  %resume-checked-thunk))

(##namespace ("gambit/effect/capability#"
  %cap-pop-guard!
  %remove-mc-frame-fast!
  %cap-split-handlers
  %install-cap-cont!
  %install-cap-cont-scoped!))

(##namespace ("gambit/effect/generator#"
  %gen-yield-swap-cont!
  %gen-yield-slow-handler
  %gen-install-pframe-slow!
  %gen-install-pframe-fast!
  %gen-finish!
  %gen-start-cont!
  %gen-start-cont-scoped!
  %gen-resume-swap-cont!
  %gen-resume-ec-cont!
  %gen-resume-ec!))

;;;----------------------------------------------------------------------------
;;; Compile-Time Inline Slot Accessor Macros
;;;
;;; Matches srfi/226/state.scm layout:
;;;   %tc-state: 1=mc-tail, 2=mark-tail, 3=barriers, 4=handlers, 5=rewind-escape,
;;;              6=rewind-frame, 7=eh-outer-denv, 8=eh-outer-proc,
;;;              9=eh-tramp-denv, 10=eh-tramp-proc, 11=pctx-eh, 12=pctx-dw,
;;;              13=win-slots, 14=win-sp, 15=shaded-epoch,
;;;              16=mark-slots, 17=mark-sp
;;;   %mc-frame: 1=kind, 2=tag, 3=handler, 4=escape-k, 5=marks, 6=barriers,
;;;              7=handlers, 8=eh-scope, 9=unwind-hook

(##define-macro (%st-mc st)
  `(let ((__st ,st))
     (if (##fx> (##unchecked-structure-ref __st 14 #f #f) 0)
         (srfi/226#%tc-freeze-window! __st)
         (##unchecked-structure-ref __st 1 #f #f))))
(##define-macro (%st-mc-set! st v)
  `(let ((__st ,st))
     (if (##fx> (##unchecked-structure-ref __st 14 #f #f) 0)
         (srfi/226#%tc-clear-window! __st))
     (##unchecked-structure-set! __st ,v 1 #f #f)))
(##define-macro (%st-marks st)
  `(let ((__st ,st))
     (if (##fx> (##unchecked-structure-ref __st 17 #f #f) 0)
         (srfi/226#%tc-freeze-marks! __st)
         (##unchecked-structure-ref __st 2 #f #f))))
(##define-macro (%st-marks-set! st v)
  `(let ((__st ,st))
     (if (##fx> (##unchecked-structure-ref __st 17 #f #f) 0)
         (srfi/226#%tc-clear-marks! __st))
     (##unchecked-structure-set! __st ,v 2 #f #f)))
(##define-macro (%st-barriers st)            `(##unchecked-structure-ref ,st 3 #f #f))
(##define-macro (%st-barriers-set! st v)     `(##unchecked-structure-set! ,st ,v 3 #f #f))
(##define-macro (%st-handlers st)            `(##unchecked-structure-ref ,st 4 #f #f))
(##define-macro (%st-handlers-set! st v)     `(##unchecked-structure-set! ,st ,v 4 #f #f))
(##define-macro (%st-rewind-frame st)        `(##unchecked-structure-ref ,st 6 #f #f))
(##define-macro (%st-rewind-frame-set! st v) `(##unchecked-structure-set! ,st ,v 6 #f #f))
(##define-macro (%st-eh-outer-denv st)       `(##unchecked-structure-ref ,st 7 #f #f))
(##define-macro (%st-eh-outer-proc st)       `(##unchecked-structure-ref ,st 8 #f #f))
(##define-macro (%st-eh-tramp-denv st)       `(##unchecked-structure-ref ,st 9 #f #f))
(##define-macro (%st-eh-tramp-proc st)       `(##unchecked-structure-ref ,st 10 #f #f))
(##define-macro (%st-pctx-eh st)             `(##unchecked-structure-ref ,st 11 #f #f))
(##define-macro (%st-pctx-dw st)             `(##unchecked-structure-ref ,st 12 #f #f))

(##define-macro (%pf-kind pf)                `(##unchecked-structure-ref ,pf 1 #f #f))
(##define-macro (%pf-tag pf)                 `(##unchecked-structure-ref ,pf 2 #f #f))
(##define-macro (%pf-handler pf)             `(##unchecked-structure-ref ,pf 3 #f #f))
(##define-macro (%pf-handler-set! pf v)      `(##unchecked-structure-set! ,pf ,v 3 #f #f))
(##define-macro (%pf-escape-k pf)            `(##unchecked-structure-ref ,pf 4 #f #f))
(##define-macro (%pf-escape-k-set! pf v)     `(##unchecked-structure-set! ,pf ,v 4 #f #f))
(##define-macro (%pf-marks pf)               `(##unchecked-structure-ref ,pf 5 #f #f))
(##define-macro (%pf-marks-set! pf v)        `(##unchecked-structure-set! ,pf ,v 5 #f #f))
(##define-macro (%pf-barriers pf)            `(##unchecked-structure-ref ,pf 6 #f #f))
(##define-macro (%pf-barriers-set! pf v)     `(##unchecked-structure-set! ,pf ,v 6 #f #f))
(##define-macro (%pf-handlers pf)            `(##unchecked-structure-ref ,pf 7 #f #f))
(##define-macro (%pf-handlers-set! pf v)     `(##unchecked-structure-set! ,pf ,v 7 #f #f))
(##define-macro (%pf-eh-scope pf)            `(##unchecked-structure-ref ,pf 8 #f #f))
(##define-macro (%pf-eh-scope-set! pf v)     `(##unchecked-structure-set! ,pf ,v 8 #f #f))
(##define-macro (%pf-unwind-hook pf)         `(##unchecked-structure-ref ,pf 9 #f #f))
(##define-macro (%pf-unwind-hook-set! pf v)  `(##unchecked-structure-set! ,pf ,v 9 #f #f))

;; %handler-entry: 1=effect, 2=kind, 3=proc
(##define-macro (%entry-effect e)            `(##unchecked-structure-ref ,e 1 #f #f))
(##define-macro (%entry-kind e)              `(##unchecked-structure-ref ,e 2 #f #f))
(##define-macro (%entry-proc e)              `(##unchecked-structure-ref ,e 3 #f #f))

;; %handler-frame: 1=tag, 2=entries, 3=eh, 4=dw
(##define-macro (%frame-tag f)               `(##unchecked-structure-ref ,f 1 #f #f))
(##define-macro (%frame-entries f)           `(##unchecked-structure-ref ,f 2 #f #f))
(##define-macro (%frame-eh f)                `(##unchecked-structure-ref ,f 3 #f #f))
(##define-macro (%frame-eh-set! f v)         `(##unchecked-structure-set! ,f ,v 3 #f #f))
(##define-macro (%frame-dw f)                `(##unchecked-structure-ref ,f 4 #f #f))
(##define-macro (%frame-dw-set! f v)         `(##unchecked-structure-set! ,f ,v 4 #f #f))
(##define-macro (%make-handler-frame tag entries)
  `(%make-handler-frame-4 ,tag ,entries #f #f))

;; effect-continuation: 1=sub-k, 2=pframe, 3=prefix, 4=marks, 5=handlers, 6=frame, 7=state
(##define-macro (%ec-sub-k ek)               `(##unchecked-structure-ref ,ek 1 #f #f))
(##define-macro (%ec-sub-k-set! ek v)        `(##unchecked-structure-set! ,ek ,v 1 #f #f))
(##define-macro (%ec-pframe ek)              `(##unchecked-structure-ref ,ek 2 #f #f))
(##define-macro (%ec-pframe-set! ek v)       `(##unchecked-structure-set! ,ek ,v 2 #f #f))
(##define-macro (%ec-prefix ek)              `(##unchecked-structure-ref ,ek 3 #f #f))
(##define-macro (%ec-prefix-set! ek v)       `(##unchecked-structure-set! ,ek ,v 3 #f #f))
(##define-macro (%ec-marks ek)               `(##unchecked-structure-ref ,ek 4 #f #f))
(##define-macro (%ec-marks-set! ek v)        `(##unchecked-structure-set! ,ek ,v 4 #f #f))
(##define-macro (%ec-handlers ek)            `(##unchecked-structure-ref ,ek 5 #f #f))
(##define-macro (%ec-handlers-set! ek v)     `(##unchecked-structure-set! ,ek ,v 5 #f #f))
(##define-macro (%ec-frame ek)               `(##unchecked-structure-ref ,ek 6 #f #f))
(##define-macro (%ec-frame-set! ek v)        `(##unchecked-structure-set! ,ek ,v 6 #f #f))
(##define-macro (%ec-state ek)               `(##unchecked-structure-ref ,ek 7 #f #f))

;; effect-capability: 1=kind, 2=proc, 3=frame
(##define-macro (%cap-kind c)                `(##unchecked-structure-ref ,c 1 #f #f))
(##define-macro (%cap-proc c)                `(##unchecked-structure-ref ,c 2 #f #f))
(##define-macro (%cap-frame c)               `(##unchecked-structure-ref ,c 3 #f #f))

;; %generator: 1=state, 2=sub-k, 3=pframe, 4=frame, 5=mc-cell, 6=h-cell, 7=thunk, 8=unwind-fn
(##define-macro (%gen-state g)               `(##unchecked-structure-ref ,g 1 #f #f))
(##define-macro (%gen-state-set! g v)        `(##unchecked-structure-set! ,g ,v 1 #f #f))
(##define-macro (%gen-sub-k g)               `(##unchecked-structure-ref ,g 2 #f #f))
(##define-macro (%gen-sub-k-set! g v)        `(##unchecked-structure-set! ,g ,v 2 #f #f))
(##define-macro (%gen-pframe g)              `(##unchecked-structure-ref ,g 3 #f #f))
(##define-macro (%gen-pframe-set! g v)       `(##unchecked-structure-set! ,g ,v 3 #f #f))
(##define-macro (%gen-frame g)               `(##unchecked-structure-ref ,g 4 #f #f))
(##define-macro (%gen-mc-cell g)             `(##unchecked-structure-ref ,g 5 #f #f))
(##define-macro (%gen-mc-cell-set! g v)      `(##unchecked-structure-set! ,g ,v 5 #f #f))
(##define-macro (%gen-h-cell g)              `(##unchecked-structure-ref ,g 6 #f #f))
(##define-macro (%gen-h-cell-set! g v)       `(##unchecked-structure-set! ,g ,v 6 #f #f))
(##define-macro (%gen-thunk g)               `(##unchecked-structure-ref ,g 7 #f #f))
(##define-macro (%gen-thunk-set! g v)        `(##unchecked-structure-set! ,g ,v 7 #f #f))
(##define-macro (%gen-unwind-fn g)           `(##unchecked-structure-ref ,g 8 #f #f))
(##define-macro (%gen-unwind-fn-set! g v)    `(##unchecked-structure-set! ,g ,v 8 #f #f))

;;;----------------------------------------------------------------------------
;;; Inline C23 Atomic State Macros (Zero Out-Of-Line Calls on Hot Paths)

(##define-macro (%make-ec-state)
  `(macro-if-c-compiled
    %EC-ONE-SHOT-LIVE
    (make-atomic-fxbox %EC-ONE-SHOT-LIVE)))

(##define-macro (%ec-cas-state! ek expected desired)
  `(macro-if-c-compiled
    (##c-code
     "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
      ___RESULT = ___CAST(___SCMOBJ,
        ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, &___f[7]),
                           ___CAST(___WORD, ___ARG2),
                           ___CAST(___WORD, ___ARG3), 4));"
     ,ek ,expected ,desired)
    (atomic-fxbox-compare-and-swap! (%ec-state ,ek) ,expected ,desired)))

(##define-macro (%make-gen-state)
  `(macro-if-c-compiled
    %GEN-INIT
    (make-atomic-fxbox %GEN-INIT)))

(##define-macro (%gen-cas-state! gen expected desired)
  `(macro-if-c-compiled
    (##c-code
     "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
      ___RESULT = ___CAST(___SCMOBJ,
        ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, &___f[1]),
                           ___CAST(___WORD, ___ARG2),
                           ___CAST(___WORD, ___ARG3), 4));"
     ,gen ,expected ,desired)
    (atomic-fxbox-compare-and-swap! (%gen-state ,gen) ,expected ,desired)))

(##define-macro (%gen-state-store-rel! gen val)
  `(macro-if-c-compiled
    (##c-code
     "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
      ___atomic_word_store(___CAST(___VOLATILE ___WORD*, &___f[1]),
                           ___CAST(___WORD, ___ARG2), 2);
      ___RESULT = ___VOID;"
     ,gen ,val)
    (atomic-fxbox-set! (%gen-state ,gen) ,val)))

;;;----------------------------------------------------------------------------
;;; Guaranteed-Inline Hot-Path Helpers Shared Across the Single `(block)` Unit

;; Zero-call inline `%mc-frame` allocation using the immutable type descriptor
;; exported from `(srfi 226)`. Produces a type-identical 9-slot `%mc-frame`
;; via inline bump-pointer nursery allocation with zero 9-arg cross-module call.
(##define-macro (%make-mc-frame-fast kind tag handler escape-k marks barriers handlers eh-scope unwind-hook)
  `(##structure %mc-frame-type ,kind ,tag ,handler ,escape-k ,marks ,barriers ,handlers ,eh-scope ,unwind-hook))

(##define-macro (%tc-fast)
  `(or (macro-thread-control-state (macro-current-thread))
       (%tc-current)))

;; 3-way cached trampoline predicate:
;;   - hit on st.eh-tramp-proc (non-#f) => #t in 1 pointer compare
;;   - hit on st.eh-outer-proc (non-#f) => #f in 1 pointer compare
;;   - cold cache or migrated foreign trampoline => cross-module %mc-eh-trampoline?
(##define-macro (%eh-trampoline-fast? st eh)
  (let ((s (##gensym)) (e (##gensym)) (tp (##gensym)) (op (##gensym)))
    `(let* ((,s ,st) (,e ,eh) (,tp (%st-eh-tramp-proc ,s)))
       (if (and ,tp (eq? ,e ,tp))
           #t
           (let ((,op (%st-eh-outer-proc ,s)))
             (if (and ,op (eq? ,e ,op))
                 #f
                 (%mc-eh-trampoline? ,e)))))))

(##define-macro (%st-restore-mbh! st m b h)
  (let ((s (##gensym)) (mv (##gensym)) (bv (##gensym)) (hv (##gensym)))
    `(let ((,s ,st) (,mv ,m) (,bv ,b) (,hv ,h))
       (if (##fx> (##unchecked-structure-ref ,s 17 #f #f) 0)
           (srfi/226#%tc-clear-marks! ,s))
       (if (not (eq? (##unchecked-structure-ref ,s 2 #f #f) ,mv))
           (##unchecked-structure-set! ,s ,mv 2 #f #f))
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

;; Inline 1st-entry fast lookup for single-clause or head-matched handler frames.
(##define-macro (%find-entry-in-frame-fast eff entries)
  (let ((ef (##gensym)) (es (##gensym)) (hd (##gensym)) (tl (##gensym)))
    `(let ((,ef ,eff) (,es ,entries))
       (if (pair? ,es)
           (let ((,hd (car ,es)))
             (if (eq? (%entry-effect ,hd) ,ef)
                 ,hd
                 (let ((,tl (cdr ,es)))
                   (if (null? ,tl)
                       #f
                       (%find-entry-in-frame ,ef ,tl)))))
           #f))))

;; Inline single-clause fast check for tail-only handler installation.
(##define-macro (%entries-all-tail-fast? entries)
  (let ((es (##gensym)) (tl (##gensym)))
    `(let ((,es ,entries))
       (if (null? ,es)
           #t
           (if (eq? (%entry-kind (car ,es)) 'tail)
               (let ((,tl (cdr ,es)))
                 (or (null? ,tl) (%entries-all-tail? ,tl)))
               #f)))))

;; Inline O(1) top-of-stack handler frame pop; falls back to linear scan only
;; when an inner frame was left above `frame`.
(##define-macro (%pop-handler-frame-fast! st frame)
  (let ((s (##gensym)) (f (##gensym)) (hs (##gensym)))
    `(let* ((,s ,st) (,f ,frame) (,hs (%st-handlers ,s)))
       (if (and (pair? ,hs) (eq? (car ,hs) ,f))
           (%st-handlers-set! ,s (cdr ,hs))
           (%pop-handler-frame! ,s ,f)))))

;; Inline O(1) top-of-stack guard frame pop on `st.mc`.
(##define-macro (%remove-mc-frame-fast! st frame)
  (let ((s (##gensym)) (f (##gensym)) (mc (##gensym)))
    `(let* ((,s ,st) (,f ,frame) (,mc (%st-mc ,s)))
       (if (and (pair? ,mc) (eq? (car ,mc) ,f))
           (%st-mc-set! ,s (cdr ,mc))
           (%cap-pop-guard! ,f)))))

;; Inline COW freeze check for multi-shot promotion.
(##define-macro (%freeze-ec-fast! ek)
  (let ((e (##gensym)) (pf (##gensym)) (pr (##gensym)))
    `(let* ((,e ,ek) (,pf (%ec-pframe ,e)) (,pr (%ec-prefix ,e)))
       (if (and ,pf (not (%pf-handler ,pf)))
           (%pf-handler-set! ,pf #t))
       (if (pair? ,pr) (%freeze-mc-prefix! ,pr)))))

;; Inline unfrozen generator pframe reuse (zero allocation, skipping unchanged
;; mature slot writes); delegates to `%gen-install-pframe-slow!` only when
;; multi-shot promotion froze the previous frame.
(##define-macro (%gen-install-pframe-fast! st gen caller-k eh-scope)
  (let ((s (##gensym)) (g (##gensym)) (ck (##gensym)) (ehs (##gensym))
        (pf (##gensym)) (cur-mc (##gensym)) (cur-marks (##gensym))
        (cur-barriers (##gensym)) (cur-handlers (##gensym))
        (mc-cell (##gensym)) (h-cell (##gensym)))
    `(let* ((,s ,st) (,g ,gen) (,ck ,caller-k) (,ehs ,eh-scope)
            (,pf (%gen-pframe ,g)))
       (if (and ,pf (not (%pf-handler ,pf)))
           (let ((,cur-mc (%st-mc ,s))
                 (,cur-marks (%st-marks ,s))
                 (,cur-barriers (%st-barriers ,s))
                 (,cur-handlers (%st-handlers ,s))
                 (,mc-cell (%gen-mc-cell ,g))
                 (,h-cell (%gen-h-cell ,g)))
             (%pf-escape-k-set! ,pf ,ck)
             (if (not (eq? (%pf-marks ,pf) ,cur-marks)) (%pf-marks-set! ,pf ,cur-marks))
             (if (not (eq? (%pf-barriers ,pf) ,cur-barriers)) (%pf-barriers-set! ,pf ,cur-barriers))
             (if (not (eq? (%pf-handlers ,pf) ,cur-handlers)) (%pf-handlers-set! ,pf ,cur-handlers))
             (if (not (eq? (%pf-eh-scope ,pf) ,ehs)) (%pf-eh-scope-set! ,pf ,ehs))
             (if (not (eq? (cdr ,mc-cell) ,cur-mc)) (set-cdr! ,mc-cell ,cur-mc))
             (if (not (eq? (cdr ,h-cell) ,cur-handlers)) (set-cdr! ,h-cell ,cur-handlers))
             (%st-mc-set! ,s ,mc-cell)
             (%st-handlers-set! ,s ,h-cell))
           (%gen-install-pframe-slow! ,s ,g ,ck ,ehs)))))

;;;============================================================================
