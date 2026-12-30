;;;============================================================================

;;; File: "macros#.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;; Guaranteed-inline 1-instruction structure slot macros & hot-path guards
;; shared across the single `(block)` compilation unit (bypasses Gambit's
;; per-caller inlining budget without affecting exported ABI procedures).
(##define-macro (%st-mc-tail st)              `(##unchecked-structure-ref ,st 1 #f #f))
(##define-macro (%st-mc-tail-set! st v)       `(##unchecked-structure-set! ,st ,v 1 #f #f))
(##define-macro (%st-win-slots st)            `(##unchecked-structure-ref ,st 13 #f #f))
(##define-macro (%st-win-sp st)               `(##unchecked-structure-ref ,st 14 #f #f))
(##define-macro (%st-win-sp-set! st v)        `(##unchecked-structure-set! ,st ,v 14 #f #f))
(##define-macro (%st-shaded-epoch st)         `(##unchecked-structure-ref ,st 15 #f #f))
(##define-macro (%st-shaded-epoch-set! st v)  `(##unchecked-structure-set! ,st ,v 15 #f #f))
(##define-macro (%st-mc st)
  (let ((s (##gensym)))
    `(let ((,s ,st))
       (if (##fx> (%st-win-sp ,s) 0)
           (%tc-freeze-window! ,s)
           (%st-mc-tail ,s)))))
(##define-macro (%st-mc-set! st v)
  (let ((s (##gensym)) (val (##gensym)))
    `(let ((,s ,st) (,val ,v))
       (if (##fx> (%st-win-sp ,s) 0)
           (%tc-clear-window! ,s))
       (%st-mc-tail-set! ,s ,val))))
(##define-macro (%st-mark-tail st)            `(##unchecked-structure-ref ,st 2 #f #f))
(##define-macro (%st-mark-tail-set! st v)     `(##unchecked-structure-set! ,st ,v 2 #f #f))
(##define-macro (%st-mark-slots st)           `(##unchecked-structure-ref ,st 16 #f #f))
(##define-macro (%st-mark-sp st)              `(##unchecked-structure-ref ,st 17 #f #f))
(##define-macro (%st-srfi-thread st)          `(##unchecked-structure-ref ,st 18 #f #f))
(##define-macro (%st-srfi-thread-set! st v)   `(##unchecked-structure-set! ,st ,v 18 #f #f))
(##define-macro (%st-mark-sp-set! st v)       `(##unchecked-structure-set! ,st ,v 17 #f #f))
(##define-macro (%st-marks st)
  (let ((s (##gensym)))
    `(let ((,s ,st))
       (if (##fx> (%st-mark-sp ,s) 0)
           (%tc-freeze-marks! ,s)
           (%st-mark-tail ,s)))))
(##define-macro (%st-marks-set! st v)
  (let ((s (##gensym)) (val (##gensym)))
    `(let ((,s ,st) (,val ,v))
       (if (##fx> (%st-mark-sp ,s) 0)
           (%tc-clear-marks! ,s))
       (%st-mark-tail-set! ,s ,val))))
(##define-macro (%st-barriers st)             `(##unchecked-structure-ref ,st 3 #f #f))
(##define-macro (%st-barriers-set! st v)      `(##unchecked-structure-set! ,st ,v 3 #f #f))
(##define-macro (%st-handlers st)             `(##unchecked-structure-ref ,st 4 #f #f))
(##define-macro (%st-handlers-set! st v)      `(##unchecked-structure-set! ,st ,v 4 #f #f))
(##define-macro (%st-eh-outer-denv st)        `(##unchecked-structure-ref ,st 7 #f #f))
(##define-macro (%st-eh-outer-denv-set! st v) `(##unchecked-structure-set! ,st ,v 7 #f #f))
(##define-macro (%st-eh-outer-proc st)        `(##unchecked-structure-ref ,st 8 #f #f))
(##define-macro (%st-eh-outer-proc-set! st v) `(##unchecked-structure-set! ,st ,v 8 #f #f))
(##define-macro (%st-eh-tramp-denv st)        `(##unchecked-structure-ref ,st 9 #f #f))
(##define-macro (%st-eh-tramp-denv-set! st v) `(##unchecked-structure-set! ,st ,v 9 #f #f))
(##define-macro (%st-eh-tramp-proc st)        `(##unchecked-structure-ref ,st 10 #f #f))
(##define-macro (%st-eh-tramp-proc-set! st v) `(##unchecked-structure-set! ,st ,v 10 #f #f))
(##define-macro (%st-pctx-eh st)              `(##unchecked-structure-ref ,st 11 #f #f))
(##define-macro (%st-pctx-eh-set! st v)       `(##unchecked-structure-set! ,st ,v 11 #f #f))
(##define-macro (%st-pctx-dw st)              `(##unchecked-structure-ref ,st 12 #f #f))
(##define-macro (%st-pctx-dw-set! st v)       `(##unchecked-structure-set! ,st ,v 12 #f #f))

(##define-macro (%pf-kind pf)                 `(##unchecked-structure-ref ,pf 1 #f #f))
(##define-macro (%pf-tag pf)                  `(##unchecked-structure-ref ,pf 2 #f #f))
(##define-macro (%pf-handler pf)              `(##unchecked-structure-ref ,pf 3 #f #f))
(##define-macro (%pf-handler-set! pf v)       `(##unchecked-structure-set! ,pf ,v 3 #f #f))
(##define-macro (%pf-escape-k pf)             `(##unchecked-structure-ref ,pf 4 #f #f))
(##define-macro (%pf-escape-k-set! pf v)      `(##unchecked-structure-set! ,pf ,v 4 #f #f))
(##define-macro (%pf-marks pf)                `(##unchecked-structure-ref ,pf 5 #f #f))
(##define-macro (%pf-barriers pf)             `(##unchecked-structure-ref ,pf 6 #f #f))
(##define-macro (%pf-handlers pf)             `(##unchecked-structure-ref ,pf 7 #f #f))
(##define-macro (%pf-eh-scope pf)             `(##unchecked-structure-ref ,pf 8 #f #f))
(##define-macro (%pf-eh-scope-set! pf v)      `(##unchecked-structure-set! ,pf ,v 8 #f #f))
(##define-macro (%pf-unwind-hook pf)          `(##unchecked-structure-ref ,pf 9 #f #f))
(##define-macro (%pf-unwind-hook-set! pf v)   `(##unchecked-structure-set! ,pf ,v 9 #f #f))

(##define-macro (%osc-kind-fast c)            `(##unchecked-structure-ref ,c 2 #f #f))
(##define-macro (%osc-sub-k-fast c)           `(##unchecked-structure-ref ,c 3 #f #f))
(##define-macro (%osc-sub-k-set! c v)         `(##unchecked-structure-set! ,c ,v 3 #f #f))
(##define-macro (%osc-prefix-fast c)          `(##unchecked-structure-ref ,c 4 #f #f))
(##define-macro (%osc-prefix-set! c v)        `(##unchecked-structure-set! ,c ,v 4 #f #f))
(##define-macro (%osc-marks-fast c)           `(##unchecked-structure-ref ,c 5 #f #f))
(##define-macro (%osc-marks-set! c v)         `(##unchecked-structure-set! ,c ,v 5 #f #f))
(##define-macro (%osc-barriers-fast c)        `(##unchecked-structure-ref ,c 6 #f #f))
(##define-macro (%osc-barriers-set! c v)      `(##unchecked-structure-set! ,c ,v 6 #f #f))
(##define-macro (%osc-handlers-fast c)        `(##unchecked-structure-ref ,c 7 #f #f))
(##define-macro (%osc-handlers-set! c v)      `(##unchecked-structure-set! ,c ,v 7 #f #f))
(##define-macro (%osc-tag-fast c)             `(##unchecked-structure-ref ,c 8 #f #f))
(##define-macro (%osc-denv-delta-fast c)      `(##unchecked-structure-ref ,c 9 #f #f))
(##define-macro (%osc-denv-delta-set! c v)    `(##unchecked-structure-set! ,c ,v 9 #f #f))

(##define-macro (%ms-frames-fast ms)          `(##unchecked-structure-ref ,ms 1 #f #f))
(##define-macro (%ms-prompts-fast ms)         `(##unchecked-structure-ref ,ms 2 #f #f))

(##define-macro (%tc-fast)
  `(or (macro-thread-control-state (macro-current-thread))
       (%tc-alloc-slow!)))

(##define-macro (%mc-eh-trampoline-fast? proc)
  (let ((p (##gensym)))
    `(let ((,p ,proc))
       (and (##closure? ,p)
            (##eq? (##closure-code ,p) %mc-eh-trampoline-code)))))

(##define-macro (%mc-same-dynwind-fast? cont)
  `(eq? (macro-denv-dynwind (macro-thread-denv (macro-current-thread)))
        (macro-denv-dynwind (##continuation-denv ,cont))))

(##define-macro (%mc-ensure-tramp-denv-fast st cur-denv cur-eh)
  (let ((s (##gensym)) (cd (##gensym)) (ce (##gensym)))
    `(let ((,s ,st) (,cd ,cur-denv) (,ce ,cur-eh))
       (if (and (eq? ,cd (%st-eh-outer-denv ,s))
                (eq? ,ce (%st-eh-outer-proc ,s)))
           (%st-eh-tramp-denv ,s)
           (%mc-ensure-tramp-denv-slow ,s ,cd ,ce)))))

(##define-macro (%list-prefix-until-fast xs stop-tail)
  (let ((x (##gensym)) (st (##gensym)))
    `(let ((,x ,xs) (,st ,stop-tail))
       (if (eq? ,x ,st)
           '()
           (%list-prefix-until-slow ,x ,st)))))

(##define-macro (%st-restore-mbh! st m b h)
  (let ((s (##gensym)) (mv (##gensym)) (bv (##gensym)) (hv (##gensym)))
    `(let ((,s ,st) (,mv ,m) (,bv ,b) (,hv ,h))
       (if (##fx> (%st-mark-sp ,s) 0) (%tc-clear-marks! ,s))
       (if (not (eq? (%st-mark-tail ,s) ,mv)) (%st-mark-tail-set! ,s ,mv))
       (if (not (eq? (%st-barriers ,s) ,bv)) (%st-barriers-set! ,s ,bv))
       (if (not (eq? (%st-handlers ,s) ,hv)) (%st-handlers-set! ,s ,hv)))))

(##define-macro (%mc-denv-relativize-fast cap-denv prompt-denv)
  (let ((cd (##gensym)) (pd (##gensym))
        (cl (##gensym)) (pl (##gensym))
        (ci (##gensym)) (pi (##gensym))
        (co (##gensym)) (po (##gensym))
        (cw (##gensym)) (pw (##gensym)))
    `(let ((,cd ,cap-denv) (,pd ,prompt-denv))
       (if (or (not ,cd) (not ,pd) (eq? ,cd ,pd))
           #f
           (let ((,cl (macro-denv-local ,cd))
                 (,pl (macro-denv-local ,pd))
                 (,ci (macro-denv-input-port ,cd))
                 (,pi (macro-denv-input-port ,pd))
                 (,co (macro-denv-output-port ,cd))
                 (,po (macro-denv-output-port ,pd))
                 (,cw (macro-denv-dynwind ,cd))
                 (,pw (macro-denv-dynwind ,pd)))
             (if (and (eq? ,cl ,pl) (eq? ,ci ,pi) (eq? ,co ,po) (eq? ,cw ,pw))
                 #f
                 (%mc-denv-relativize-slow ,cl ,pl ,ci ,pi ,co ,po (not (eq? ,cw ,pw)))))))))

(##define-macro (%mc-rebase-cont-denv-fast sub-k denv-delta base-denv)
  (let ((sk (##gensym)) (dd (##gensym)) (bd (##gensym)) (sd (##gensym)))
    `(let ((,sk ,sub-k) (,dd ,denv-delta) (,bd ,base-denv))
       (if (or (not ,bd) (not (##continuation? ,sk)))
           ,sk
           (if (not ,dd)
               (let ((,sd (##continuation-denv ,sk)))
                 (if (or (eq? ,sd ,bd)
                         (and (eq? (macro-denv-local ,sd) (macro-denv-local ,bd))
                              (eq? (macro-denv-dynwind ,sd) (macro-denv-dynwind ,bd))
                              (eq? (macro-denv-input-port ,sd) (macro-denv-input-port ,bd))
                              (eq? (macro-denv-output-port ,sd) (macro-denv-output-port ,bd))))
                     ,sk
                     (%mc-rebase-cont-denv-slow ,sk ,dd ,bd)))
               (%mc-rebase-cont-denv-slow ,sk ,dd ,bd))))))

;; Inline metacontinuation frame freeze (eliminates out-of-line GVM jump on capture).
(##define-macro (%freeze-mc-frame-fast! f)
  (let ((fr (##gensym)) (h (##gensym)))
    `(let* ((,fr ,f) (,h (%pf-handler ,fr)))
       (if (not ,h)
           (%pf-handler-set! ,fr #t)
           (if (eq? ,h %DEFAULT-PROMPT-HANDLER)
               (%pf-handler-set! ,fr %FROZEN-DEFAULT-PROMPT-HANDLER))))))

;; Inline O(1) closure-code cell extraction for one-shot continuations.
(##define-macro (%extract-one-shot-cell-fast obj)
  (let ((o (##gensym)) (c (##gensym)) (c2 (##gensym)))
    `(let ((,o ,obj))
       (macro-if-c-compiled
        (if (and (##closure? ,o)
                 (##eq? (##closure-code ,o) %one-shot-closure-code))
            (let ((,c (##closure-ref ,o 1)))
              (if (%one-shot-cell? ,c)
                  ,c
                  (and (fx> (##closure-length ,o) 2)
                       (let ((,c2 (##closure-ref ,o 2)))
                         (if (%one-shot-cell? ,c2) ,c2 #f)))))
            #f)
        (%extract-one-shot-cell ,o)))))

;; Inline O(1) closure-code cell extraction for any SRFI-226 continuation.
(##define-macro (%extract-any-cont-cell-fast obj)
  (let ((o (##gensym)) (code (##gensym)) (c (##gensym)) (c2 (##gensym)))
    `(let ((,o ,obj))
       (macro-if-c-compiled
        (if (##closure? ,o)
            (let ((,code (##closure-code ,o)))
              (if (or (##eq? ,code %one-shot-closure-code)
                      (##eq? ,code %composable-closure-code)
                      (##eq? ,code %noncomp-closure-code))
                  (let ((,c (##closure-ref ,o 1)))
                    (if (%one-shot-cell? ,c)
                        ,c
                        (and (fx> (##closure-length ,o) 2)
                             (let ((,c2 (##closure-ref ,o 2)))
                               (if (%one-shot-cell? ,c2) ,c2 #f)))))
                  #f))
            #f)
        (%extract-any-cont-cell ,o)))))

;; Zero-clone same-trampoline elision for non-composable prompt rebinding:
;; avoids cloning `cur-pframe`, allocating a cons cell, and triggering a mature
;; `%st-mc-set!` GC write barrier whenever `sub-k` already executes under the
;; exact same trampoline as `cur-pframe` (top-level scoped prompt where
;; `sub-eh == orig-scope`, or nested prompt where `orig-scope == #f` and
;; `sub-eh == cur-eh` is a trampoline). Falls back to `%rebind-noncomp-pframe`
;; for cross-trampoline or user-handler mismatches.
(##define-macro (%rebind-noncomp-pframe-for-cont cur-pframe sub-k)
  (let ((pf (##gensym)) (sk (##gensym)) (os (##gensym))
        (seh (##gensym)) (ceh (##gensym)))
    `(let* ((,pf ,cur-pframe)
            (,sk ,sub-k)
            (,os (%pf-eh-scope ,pf))
            (,seh (if (##continuation? ,sk)
                      (##cdr (macro-denv-exception-handler (##continuation-denv ,sk)))
                      #f)))
       (cond
         ((and ,os (eq? ,seh ,os))
          ,pf)
         ((and (not ,os)
               (let ((,ceh (macro-current-exception-handler)))
                 (and (eq? ,seh ,ceh) (%mc-eh-trampoline-fast? ,ceh))))
          ,pf)
         (else
          (%rebind-noncomp-pframe ,pf))))))

;;;============================================================================
