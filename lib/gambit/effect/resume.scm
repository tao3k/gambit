;;;============================================================================

;;; File: "resume.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; One-shot and multi-shot effect continuation resumption (`resume`,
;;; `resume-multishot`) with idempotent COW freezing, frozen non-tail replay
;;; anchors, and exception-unwind scope preservation.

(define (%freeze-ec! ek)
  (let ((pf (%ec-pframe ek)))
    (if (and pf (not (%pf-handler pf)))
        (%pf-handler-set! pf #t)))
  (let ((pr (%ec-prefix ek)))
    (if (pair? pr) (%freeze-mc-prefix! pr))))

(define (%clear-consumed-ec! ek)
  (%ec-sub-k-set! ek #f)
  (%ec-pframe-set! ek #f)
  (%ec-prefix-set! ek '())
  (%ec-marks-set! ek '())
  (%ec-handlers-set! ek '())
  (%ec-frame-set! ek #f))

;; Non-tail one-shot replay receiver (<= 4 args).
;; Creates a frozen prompt frame (`handler = #t`) so caller-k is never reclaimed
;; in-place if `%return-oneshot-same-denv!` falls back to `##continuation-return`
;; and splices `sub-k` onto caller-k's break chain; still reclaims `sub-k` in O(1)
;; when `denv` matches. When crossing `dynamic-wind` frames (including
;; `call-with-continuation-barrier`), defers control-state commit to a
;; post-unwind landing thunk via `##continuation-graft`.
(define (%resume-nontail-oneshot-cont! caller-k sub-k frame val)
  (let* ((st (%tc-fast))
         (cur-eh (macro-current-exception-handler))
         (eh-scope (if (%mc-eh-trampoline? cur-eh) #f cur-eh))
         (cur-mc (%st-mc st))
         (cur-marks (%st-marks st))
         (cur-barriers (%st-barriers st))
         (cur-handlers (%st-handlers st))
         (pframe (%make-mc-frame-9 'prompt
                                   (%frame-tag frame)
                                   #t
                                   caller-k
                                   cur-marks
                                   cur-barriers
                                   cur-handlers
                                   eh-scope
                                   'replay)))
    (if (eq? (macro-denv-dynwind (macro-thread-denv (macro-current-thread)))
             (macro-denv-dynwind (##continuation-denv sub-k)))
        (begin
          (%st-mc-set! st (cons pframe cur-mc))
          (%st-handlers-set! st (cons frame cur-handlers))
          (##continuation-return sub-k val))
        (let* ((cur-dw (macro-denv-dynwind (macro-thread-denv (macro-current-thread))))
               (sub-dw (macro-denv-dynwind (##continuation-denv sub-k)))
               (gframe (if (%mc-dw-has-before? cur-dw sub-dw)
                           (%make-mc-frame-9 'unwind-guard
                                             #f
                                             #t
                                             #f
                                             cur-marks
                                             cur-barriers
                                             cur-handlers
                                             (or eh-scope 'replay)
                                             #f)
                           #f)))
          (%mc-graft-with-winding-guard!
           sub-k
           (lambda ()
             (let ((st2 (%tc-fast)))
               (%st-mc-set! st2 (cons pframe (%st-mc st2)))
               (%st-marks-set! st2 cur-marks)
               (%st-barriers-set! st2 cur-barriers)
               (%st-handlers-set! st2 (cons frame cur-handlers)))
             val)
           gframe
           #f)))))

(define (%resume-nontail-oneshot! sub-k val)
  (let* ((st (%tc-fast))
         (mc (%st-mc st))
         (orig-pframe (car mc))
         (saved-mc (cdr mc))
         (hs (%st-handlers st))
         (frame (car hs))
         (saved-handlers (cdr hs))
         (rebased-sub-k (%mc-rebase-cont-denv-from-pframe-fast
                         sub-k
                         orig-pframe
                         (macro-thread-denv (macro-current-thread)))))
    (%st-mc-set! st saved-mc)
    (%st-handlers-set! st saved-handlers)
    (##continuation-capture %resume-nontail-oneshot-cont! rebased-sub-k frame val)))

;; Zero-frame tail-called leaf (3 args = R1..R3, zero stack spill): checks exact
;; handler tail position and denv local/dynwind/interrupt-mask/ports
;; compatibility (allowing direct tail-resume across outer denv vs scoped
;; trampoline denv). When `escape-k` still anchors a live raw span on the same
;; stack half-msection (guaranteeing `raw_live_spans >= 2`, so reclaiming
;; `sub-k` never drops to 0 and never triggers a 32 KiB `raw_marks` memset),
;; rewinds `sub-k` in-place via `___try_return_oneshot_fiber_cont`; otherwise
;; tail-calls non-destructive `##continuation-return` directly (zero caller-k
;; capture, zero pframe alloc, zero memset thrash, zero `%st-rewind-frame` WB).
(define (%tail-resume-dispatch! sub-k escape-k val)
  (##declare (not inline) (not interrupts-enabled))
  (macro-if-c-compiled
   (if (##c-code
        "___SCMOBJ ___sub_k = ___ARG1;
         ___SCMOBJ ___esc_k = ___ARG2;
         ___SCMOBJ ___val   = ___ARG3;
         if (___fp == ___ps->context->stack_break &&
             ___R0 == ___ps->handler_break &&
             ___TESTTYPE(___esc_k, ___tCONTINUATION) &&
             ___FP_STK(___fp, -___BREAK_FRAME_NEXT) == ___CONTINUATION_FRAME_FIELD(___esc_k) &&
             ___TESTTYPE(___sub_k, ___tCONTINUATION)) {
           ___SCMOBJ ___cur_d = ___THREAD_DENV_FIELD(___CURRENTTHREAD);
           ___SCMOBJ ___sub_d = ___CONTINUATION_DENV_FIELD(___sub_k);
           if (___cur_d == ___sub_d ||
               (___VECTORREF(___cur_d, ___FIX(0L)) == ___VECTORREF(___sub_d, ___FIX(0L)) &&
                ___VECTORREF(___cur_d, ___FIX(1L)) == ___VECTORREF(___sub_d, ___FIX(1L)) &&
                ___VECTORREF(___cur_d, ___FIX(2L)) == ___VECTORREF(___sub_d, ___FIX(2L)) &&
                ___VECTORREF(___cur_d, ___FIX(5L)) == ___VECTORREF(___sub_d, ___FIX(5L)) &&
                ___VECTORREF(___cur_d, ___FIX(6L)) == ___VECTORREF(___sub_d, ___FIX(6L)))) {
             ___SCMOBJ ___esc_raw = ___CONTINUATION_FRAME_FIELD(___esc_k);
             ___SCMOBJ ___sub_raw = ___CONTINUATION_FRAME_FIELD(___sub_k);
             if (___FIXNUMP(___esc_raw) && ___esc_raw != ___END_OF_CONT_MARKER &&
                 ___FIXNUMP(___sub_raw) && ___sub_raw != ___END_OF_CONT_MARKER) {
               ___WORD *___esc_top = ___CAST(___WORD*, ___esc_raw);
               ___WORD *___sub_top = ___CAST(___WORD*, ___sub_raw);
               ___SIZE_TS ___half_words =
#ifdef ___MSECTION_SIZE
                 (___MSECTION_SIZE >> 1);
#else
                 65536;
#endif
               if (___esc_top > ___sub_top &&
                   ___CAST(___SIZE_TS, ___esc_top - ___sub_top) < ___half_words) {
                 ___WORD ___ra;
                 ___WORD *___new_fp;
                 if (___EXT(___try_return_oneshot_fiber_cont)(___ps, ___sub_k, &___ra, &___new_fp)) {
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
             ___RESULT = ___TRU;
           } else {
             ___RESULT = ___FAL;
           }
         } else {
           ___RESULT = ___FAL;
         }"
        sub-k escape-k val)
       (##continuation-return sub-k val)
       (%resume-nontail-oneshot! sub-k val))
   (%resume-nontail-oneshot! sub-k val)))

;; Zero-closure multi-arg capture receivers for general / multi-shot resume (<= 4 args).
;; Transactionally defers control-state commit to a post-unwind landing thunk
;; via `##continuation-graft` when crossing `dynamic-wind` frames.
(define (%resume-checked-1! caller-k ek v1 clear?)
  (let* ((st (%tc-fast))
         (caller-denv (macro-thread-denv (macro-current-thread)))
         (cur-eh (macro-current-exception-handler))
         (eh-scope (if (%mc-eh-trampoline? cur-eh) #f cur-eh))
         (orig-pframe (%ec-pframe ek))
         (sub-k (%mc-rebase-cont-denv-from-pframe-fast (%ec-sub-k ek) orig-pframe caller-denv))
         (prefix (%ec-prefix ek))
         (cap-marks (%ec-marks ek))
         (cap-handlers (%ec-handlers ek))
         (frame (%ec-frame ek))
         (saved-mc (%st-mc st))
         (saved-marks (%st-marks st))
         (saved-barriers (%st-barriers st))
         (saved-handlers (%st-handlers st))
         (pframe (%make-mc-frame-9 'prompt
                                   (%frame-tag frame)
                                   #t
                                   caller-k
                                   saved-marks
                                   saved-barriers
                                   saved-handlers
                                   eh-scope
                                   'replay)))
    (if clear? (%clear-consumed-ec! ek))
    (let* ((new-marks (if (null? cap-marks) saved-marks (append cap-marks saved-marks)))
           (base-handlers (cons frame saved-handlers))
           (new-handlers (if (null? cap-handlers) base-handlers (append cap-handlers base-handlers)))
           (rprefix (%mc-rebase-prefix-denv-from-pframe!
                     (%mc-rebase-prefix prefix
                                        cap-marks new-marks saved-marks
                                        '() saved-barriers saved-barriers
                                        cap-handlers new-handlers base-handlers)
                     orig-pframe
                     caller-denv)))
      (if (eq? (macro-denv-dynwind (macro-thread-denv (macro-current-thread)))
               (macro-denv-dynwind (##continuation-denv sub-k)))
          (begin
            (%st-mc-set! st
                         (if (null? rprefix)
                             (cons pframe saved-mc)
                             (append rprefix (cons pframe saved-mc))))
            (%st-restore-mbh! st new-marks saved-barriers new-handlers)
            (if (pair? rprefix) (%mc-run-unwind-hooks! rprefix 'restore))
            (if (eq? v1 %ABSENT)
                (##continuation-return sub-k)
                (##continuation-return sub-k v1)))
          (let* ((cur-dw (macro-denv-dynwind (macro-thread-denv (macro-current-thread))))
                 (sub-dw (macro-denv-dynwind (##continuation-denv sub-k)))
                 (gframe (if (%mc-dw-has-before? cur-dw sub-dw)
                             (%make-mc-frame-9 'unwind-guard
                                               #f
                                               #t
                                               #f
                                               saved-marks
                                               saved-barriers
                                               saved-handlers
                                               (or eh-scope 'replay)
                                               #f)
                             #f)))
            (%mc-graft-with-winding-guard!
             sub-k
             (lambda ()
               (let* ((st2 (%tc-fast))
                      (base-mc (%st-mc st2)))
                 (%st-mc-set! st2
                              (if (null? rprefix)
                                  (cons pframe base-mc)
                                  (append rprefix (cons pframe base-mc))))
                 (%st-marks-set! st2 new-marks)
                 (%st-barriers-set! st2 saved-barriers)
                 (%st-handlers-set! st2 new-handlers)
                 (if (pair? rprefix) (%mc-run-unwind-hooks! rprefix 'restore)))
               (if (eq? v1 %ABSENT) (values) v1))
             gframe
             #f))))))

(define (%resume-checked ek v1 v2 more clear?)
  (if (eq? v2 %ABSENT)
      (##continuation-capture %resume-checked-1! ek v1 clear?)
      (##continuation-capture
       (lambda (caller-k)
         (let* ((st (%tc-fast))
                (caller-denv (macro-thread-denv (macro-current-thread)))
                (cur-eh (macro-current-exception-handler))
                (eh-scope (if (%mc-eh-trampoline? cur-eh) #f cur-eh))
                (orig-pframe (%ec-pframe ek))
                (sub-k (%mc-rebase-cont-denv-from-pframe (%ec-sub-k ek) orig-pframe caller-denv))
                (prefix (%ec-prefix ek))
                (cap-marks (%ec-marks ek))
                (cap-handlers (%ec-handlers ek))
                (frame (%ec-frame ek))
                (saved-mc (%st-mc st))
                (saved-marks (%st-marks st))
                (saved-barriers (%st-barriers st))
                (saved-handlers (%st-handlers st))
                (pframe (%make-mc-frame-9 'prompt
                                          (%frame-tag frame)
                                          #t
                                          caller-k
                                          saved-marks
                                          saved-barriers
                                          saved-handlers
                                          eh-scope
                                          'replay)))
           (if clear? (%clear-consumed-ec! ek))
           (let* ((new-marks (if (null? cap-marks) saved-marks (append cap-marks saved-marks)))
                  (base-handlers (cons frame saved-handlers))
                  (new-handlers (if (null? cap-handlers) base-handlers (append cap-handlers base-handlers)))
                  (rprefix (%mc-rebase-prefix-denv-from-pframe!
                            (%mc-rebase-prefix prefix
                                               cap-marks new-marks saved-marks
                                               '() saved-barriers saved-barriers
                                               cap-handlers new-handlers base-handlers)
                            orig-pframe
                            caller-denv)))
             (if (eq? (macro-denv-dynwind (macro-thread-denv (macro-current-thread)))
                      (macro-denv-dynwind (##continuation-denv sub-k)))
                 (begin
                   (%st-mc-set! st
                                (if (null? rprefix)
                                    (cons pframe saved-mc)
                                    (append rprefix (cons pframe saved-mc))))
                   (%st-marks-set! st new-marks)
                   (%st-barriers-set! st saved-barriers)
                   (%st-handlers-set! st new-handlers)
                   (if (pair? rprefix) (%mc-run-unwind-hooks! rprefix 'restore))
                   (if (null? more)
                       (##continuation-return sub-k v1 v2)
                       (##apply ##continuation-return sub-k v1 v2 more)))
                 (let* ((cur-dw (macro-denv-dynwind (macro-thread-denv (macro-current-thread))))
                        (sub-dw (macro-denv-dynwind (##continuation-denv sub-k)))
                        (gframe (if (%mc-dw-has-before? cur-dw sub-dw)
                                    (%make-mc-frame-9 'unwind-guard
                                                      #f
                                                      #t
                                                      #f
                                                      saved-marks
                                                      saved-barriers
                                                      saved-handlers
                                                      (or eh-scope 'replay)
                                                      #f)
                                    #f)))
                   (%mc-graft-with-winding-guard!
                    sub-k
                    (lambda ()
                      (let* ((st2 (%tc-fast))
                             (base-mc (%st-mc st2)))
                        (%st-mc-set! st2
                                     (if (null? rprefix)
                                         (cons pframe base-mc)
                                         (append rprefix (cons pframe base-mc))))
                        (%st-marks-set! st2 new-marks)
                        (%st-barriers-set! st2 saved-barriers)
                        (%st-handlers-set! st2 new-handlers)
                        (if (pair? rprefix) (%mc-run-unwind-hooks! rprefix 'restore)))
                      (if (null? more)
                          (values v1 v2)
                          (apply values v1 v2 more)))
                    gframe
                    #f)))))))))

(define (resume ek
                #!optional
                (v1 %ABSENT)
                (v2 %ABSENT)
                #!rest
                more)
  (if (not (effect-continuation? ek))
      (error "resume: expected effect-continuation" ek))
  (let ((prev (%ec-cas-state! ek %EC-ONE-SHOT-LIVE %EC-ONE-SHOT-CONSUMED)))
    (if (not (or (fx= prev %EC-ONE-SHOT-LIVE)
                 (fx= prev %EC-MULTISHOT-COW)))
        (raise (make-consumed-continuation-error
                "one-shot continuation already consumed"
                ek)))
    ;; One-shot fast path (1-arg common case, empty prefix/marks/handlers)
    (if (and (fx= prev %EC-ONE-SHOT-LIVE)
             (not (eq? v1 %ABSENT))
             (eq? v2 %ABSENT)
             (null? (%ec-prefix ek))
             (null? (%ec-marks ek))
             (null? (%ec-handlers ek)))
        (let* ((sub-k (%ec-sub-k ek))
               (pframe (%ec-pframe ek))
               (frame (%ec-frame ek))
               (st (%tc-fast)))
          ;; Sever all heap references to the stack-allocated sub-k before reclaim
          (%ec-sub-k-set! ek #f)
          (%ec-pframe-set! ek #f)
          (%ec-frame-set! ek #f)
          ;; Speculatively reinstall pframe (reusing existing object, zero alloc)
          (%st-mc-set! st (cons pframe (%st-mc st)))
          (%st-handlers-set! st (cons frame (%st-handlers st)))
          (let () (declare (inlining-limit 0)) (%tail-resume-dispatch! sub-k (%pf-escape-k pframe) v1)))
        (begin
          ;; If racing with concurrent `resume-multishot`, idempotently freeze
          ;; pframe/prefix before entering `%resume-checked`.
          (if (fx= prev %EC-MULTISHOT-COW)
              (%freeze-ec! ek))
          (%resume-checked ek v1 v2 more (fx= prev %EC-ONE-SHOT-LIVE))))))

(define (resume-multishot ek
                          #!optional
                          (v1 %ABSENT)
                          (v2 %ABSENT)
                          #!rest
                          more)
  (if (not (effect-continuation? ek))
      (error "resume-multishot: expected effect-continuation" ek))
  (let ((prev (%ec-cas-state! ek %EC-ONE-SHOT-LIVE %EC-MULTISHOT-COW)))
    (if (not (or (fx= prev %EC-ONE-SHOT-LIVE)
                 (fx= prev %EC-MULTISHOT-COW)))
        (raise (make-consumed-continuation-error
                "cannot promote consumed one-shot continuation"
                ek)))
    (%freeze-ec! ek)
    (%resume-checked ek v1 v2 more #f)))

;; Evaluate `thunk` in tail position inside `ek`'s suspended dynamic extent
;; (supporting both normal value delivery and direct exception injection via
;; `resume-with-exception`). Preserves exact one-shot slot clearing and
;; multi-shot COW freezing, as well as two-phase split winding guards.
(define (%resume-checked-thunk ek thunk clear?)
  (##continuation-capture
   (lambda (caller-k)
     (let* ((st (%tc-fast))
            (caller-denv (macro-thread-denv (macro-current-thread)))
            (cur-eh (macro-current-exception-handler))
            (eh-scope (if (%mc-eh-trampoline? cur-eh) #f cur-eh))
            (orig-pframe (%ec-pframe ek))
            (sub-k (%mc-rebase-cont-denv-from-pframe (%ec-sub-k ek) orig-pframe caller-denv))
            (prefix (%ec-prefix ek))
            (cap-marks (%ec-marks ek))
            (cap-handlers (%ec-handlers ek))
            (frame (%ec-frame ek))
            (saved-mc (%st-mc st))
            (saved-marks (%st-marks st))
            (saved-barriers (%st-barriers st))
            (saved-handlers (%st-handlers st))
            (pframe (%make-mc-frame-9 'prompt
                                      (%frame-tag frame)
                                      #t
                                      caller-k
                                      saved-marks
                                      saved-barriers
                                      saved-handlers
                                      eh-scope
                                      'replay)))
       (if clear? (%clear-consumed-ec! ek))
       (let* ((new-marks (if (null? cap-marks) saved-marks (append cap-marks saved-marks)))
              (base-handlers (cons frame saved-handlers))
              (new-handlers (if (null? cap-handlers) base-handlers (append cap-handlers base-handlers)))
              (rprefix (%mc-rebase-prefix-denv-from-pframe!
                        (%mc-rebase-prefix prefix
                                           cap-marks new-marks saved-marks
                                           '() saved-barriers saved-barriers
                                           cap-handlers new-handlers base-handlers)
                        orig-pframe
                        caller-denv)))
         (if (eq? (macro-denv-dynwind (macro-thread-denv (macro-current-thread)))
                  (macro-denv-dynwind (##continuation-denv sub-k)))
             (begin
               (%st-mc-set! st
                            (if (null? rprefix)
                                (cons pframe saved-mc)
                                (append rprefix (cons pframe saved-mc))))
               (%st-marks-set! st new-marks)
               (%st-barriers-set! st saved-barriers)
               (%st-handlers-set! st new-handlers)
               (if (pair? rprefix) (%mc-run-unwind-hooks! rprefix 'restore))
               (##continuation-graft sub-k thunk))
             (let* ((cur-dw (macro-denv-dynwind (macro-thread-denv (macro-current-thread))))
                    (sub-dw (macro-denv-dynwind (##continuation-denv sub-k)))
                    (gframe (if (%mc-dw-has-before? cur-dw sub-dw)
                                (%make-mc-frame-9 'unwind-guard
                                                  #f
                                                  #t
                                                  #f
                                                  saved-marks
                                                  saved-barriers
                                                  saved-handlers
                                                  (or eh-scope 'replay)
                                                  #f)
                                #f)))
               (%mc-graft-with-winding-guard!
                sub-k
                (lambda ()
                  (let* ((st2 (%tc-fast))
                         (base-mc (%st-mc st2)))
                    (%st-mc-set! st2
                                 (if (null? rprefix)
                                     (cons pframe base-mc)
                                     (append rprefix (cons pframe base-mc))))
                    (%st-marks-set! st2 new-marks)
                    (%st-barriers-set! st2 saved-barriers)
                    (%st-handlers-set! st2 new-handlers)
                    (if (pair? rprefix) (%mc-run-unwind-hooks! rprefix 'restore)))
                  (thunk))
                gframe
                #f))))))))

(define (resume-with-thunk ek thunk)
  (if (not (effect-continuation? ek))
      (error "resume-with-thunk: expected effect-continuation" ek))
  (if (not (procedure? thunk))
      (error "resume-with-thunk: expected procedure" thunk))
  (let ((prev (%ec-cas-state! ek %EC-ONE-SHOT-LIVE %EC-ONE-SHOT-CONSUMED)))
    (if (not (or (fx= prev %EC-ONE-SHOT-LIVE)
                 (fx= prev %EC-MULTISHOT-COW)))
        (raise (make-consumed-continuation-error
                "one-shot continuation already consumed"
                ek)))
    (if (fx= prev %EC-MULTISHOT-COW)
        (%freeze-ec! ek))
    (%resume-checked-thunk ek thunk (fx= prev %EC-ONE-SHOT-LIVE))))

(define (resume-with-exception ek exc)
  (if (not (effect-continuation? ek))
      (error "resume-with-exception: expected effect-continuation" ek))
  (resume-with-thunk ek (lambda () (raise exc))))

;;;============================================================================
