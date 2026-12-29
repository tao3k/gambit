;;;============================================================================

;;; File: "prompt.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Continuation Prompts, Transactional Post-dynamic-wind Abort, Metacontinuation
;;; Returns & Continuation Barriers for `(srfi 226)`.

(define (%default-prompt-handler tag)
  (lambda (thunk)
    (call-with-continuation-prompt thunk tag)))

;; Fast single-value return through topmost metacontinuation frame.
;; Skips any leading `'unwind-guard` frames (whose `escape-k` is `#f`), invoking
;; their `'unwind` hooks before transferring control to the enclosing prompt/underflow.
(define (%mc-return1 val)
  (let loop ()
    (let* ((st (%tc-fast))
           (sp (%st-win-sp st)))
      (if (fx> sp 0)
          (let ((r (%mc-win-pop-or-return1! st val)))
            (if (##continuation? r)
                (##continuation-return r val)
                (begin
                  (if (procedure? r) (r 'unwind))
                  (loop))))
          (let ((mc (%st-mc-tail st)))
            (if (null? mc)
                val
                (let* ((top (car mc))
                       (rest (cdr mc))
                       (ek (%pf-escape-k top))
                       (h (%pf-handler top)))
                  (%st-mc-tail-set! st rest)
                  (if (not ek)
                      (let ((uh (%pf-unwind-hook top)))
                        (if (procedure? uh) (uh 'unwind))
                        (loop))
                      (begin
                        (if (%tc-rewind-escape st) (%tc-rewind-escape-set! st #f))
                        (%st-restore-mbh! st (%pf-marks top) (%pf-barriers top) (%pf-handlers top))
                        (if (not h)
                            (begin
                              (let () (declare (inlining-limit 0)) (%mc-try-reclaim-return! top ek val))
                              (##continuation-return ek val))
                            (##continuation-return ek val)))))))))))

;; Multi-value return through topmost metacontinuation frame (0/1/2/3/N).
;; Skips any leading `'unwind-guard` frames (whose `escape-k` is `#f`), invoking
;; their `'unwind` hooks before transferring control to the enclosing prompt/underflow.
(define (%mc-return-vals #!optional (v1 %ABSENT) (v2 %ABSENT) (v3 %ABSENT) #!rest more)
  (let loop ()
    (let* ((st (%tc-fast))
           (sp (%st-win-sp st)))
      (if (fx> sp 0)
          (if (and (not (eq? v1 %ABSENT)) (eq? v2 %ABSENT))
              (let ((r (%mc-win-pop-or-return1! st v1)))
                (if (##continuation? r)
                    (##continuation-return r v1)
                    (begin
                      (if (procedure? r) (r 'unwind))
                      (loop))))
              (let ((r (%mc-win-pop-vals-raw! st)))
                (if (##continuation? r)
                    (cond
                      ((eq? v1 %ABSENT) (##continuation-return r))
                      ((eq? v3 %ABSENT) (##continuation-return r v1 v2))
                      ((null? more) (##continuation-return r v1 v2 v3))
                      (else (##apply ##continuation-return r v1 v2 v3 more)))
                    (begin
                      (if (procedure? r) (r 'unwind))
                      (loop)))))
          (let ((mc (%st-mc-tail st)))
            (if (null? mc)
                (cond
                  ((eq? v1 %ABSENT) (values))
                  ((eq? v2 %ABSENT) v1)
                  ((eq? v3 %ABSENT) (values v1 v2))
                  ((null? more) (values v1 v2 v3))
                  (else (apply values v1 v2 v3 more)))
                (let* ((top (car mc))
                       (rest (cdr mc))
                       (k (%pf-escape-k top))
                       (h (%pf-handler top)))
                  (%st-mc-tail-set! st rest)
                  (if (not k)
                      (let ((uh (%pf-unwind-hook top)))
                        (if (procedure? uh) (uh 'unwind))
                        (loop))
                      (begin
                        (if (%tc-rewind-escape st) (%tc-rewind-escape-set! st #f))
                        (%st-restore-mbh! st (%pf-marks top) (%pf-barriers top) (%pf-handlers top))
                        (cond
                          ((eq? v1 %ABSENT) (##continuation-return k))
                          ((eq? v2 %ABSENT)
                           (if (not h)
                               (begin
                                 (let () (declare (inlining-limit 0)) (%mc-try-reclaim-return! top k v1))
                                 (##continuation-return k v1))
                               (##continuation-return k v1)))
                          ((eq? v3 %ABSENT) (##continuation-return k v1 v2))
                          ((null? more) (##continuation-return k v1 v2 v3))
                          (else (##apply ##continuation-return k v1 v2 v3 more))))))))))))

;; Split mc at the first prompt frame matching tag.
(define (%mc-split-at-tag mc tag)
  (if (and (pair? mc)
           (eq? (%pf-kind (car mc)) 'prompt)
           (eq? (%pf-tag (car mc)) tag))
      (values '() (car mc) (cdr mc))
      (let loop ((cur mc) (rev-prefix '()))
        (cond
          ((null? cur)
           (values #f #f #f))
          ((and (eq? (%pf-kind (car cur)) 'prompt)
                (eq? (%pf-tag (car cur)) tag))
           (values (reverse rev-prefix) (car cur) (cdr cur)))
          (else
           (loop (cdr cur) (cons (car cur) rev-prefix)))))))

(define (%mc-find-tail-slow mc tag)
  (let loop ((cur mc) (rev-prefix '()))
    (cond
      ((null? cur) #f)
      ((and (eq? (%pf-kind (car cur)) 'prompt)
            (eq? (%pf-tag (car cur)) tag))
       (cons (reverse rev-prefix) cur))
      (else
       (loop (cdr cur) (cons (car cur) rev-prefix))))))

(define (%list-prefix-until-slow xs stop-tail)
  (declare (not inline))
  (let loop ((cur xs) (acc '()))
    (if (or (eq? cur stop-tail) (null? cur))
        (reverse acc)
        (loop (cdr cur) (cons (car cur) acc)))))

(define (%list-prefix-until xs stop-tail)
  (if (eq? xs stop-tail)
      '()
      (%list-prefix-until-slow xs stop-tail)))

(define (%list-tail-n xs n)
  (let loop ((cur xs) (k n))
    (if (or (fx<= k 0) (null? cur))
        cur
        (loop (cdr cur) (fx- k 1)))))

(define (%tail-for-rel rel cap-len new-list base-list)
  (if (null? rel)
      base-list
      (let ((rel-len (length rel)))
        (if (fx<= rel-len cap-len)
            (%list-tail-n new-list (fx- cap-len rel-len))
            (append rel base-list)))))

;; Clone and relativize non-guard frames in a captured metacontinuation prefix
;; against the outer capture boundary `(base-marks, base-barriers, base-handlers)`.
;; Freezes live frames in-place first, retains `'unwind-guard` frames by exact
;; `eq?` identity for LCA diffing, and strips outer capture-site tails so every
;; replay can re-base inner prompts onto the resumer's live control state with
;; exact pointer-shared tails.
(define (%mc-relativize-prefix prefix base-marks base-barriers base-handlers)
  (if (null? prefix)
      '()
      (begin
        (%freeze-mc-prefix! prefix)
        (let loop ((fs prefix) (acc '()))
          (if (null? fs)
              (reverse acc)
              (let ((f (car fs)))
                (if (eq? (%pf-kind f) 'unwind-guard)
                    (loop (cdr fs) (cons f acc))
                    (let* ((h (%pf-handler f))
                           (fh (cond
                                 ((not h) #t)
                                 ((eq? h %DEFAULT-PROMPT-HANDLER)
                                  %FROZEN-DEFAULT-PROMPT-HANDLER)
                                 (else h)))
                           (rel-m (%list-prefix-until (%pf-marks f) base-marks))
                           (rel-b (%list-prefix-until (%pf-barriers f) base-barriers))
                           (rel-h (%list-prefix-until (%pf-handlers f) base-handlers)))
                      (loop (cdr fs)
                            (cons (%make-mc-frame-9 (%pf-kind f)
                                                    (%pf-tag f)
                                                    fh
                                                    (%pf-escape-k f)
                                                    rel-m
                                                    rel-b
                                                    rel-h
                                                    (%pf-eh-scope f)
                                                    (%pf-unwind-hook f))
                                  acc))))))))))

;; Re-base a relativized metacontinuation prefix onto a replayed extent's live
;; `(new-marks, new-barriers, new-handlers)` anchored at `(base-marks, base-barriers,
;; base-handlers)`. Every re-based prompt/underflow frame receives exact `eq?`
;; tails inside `new-marks`/`new-barriers`/`new-handlers` so inner prompt returns,
;; aborts, continuation-mark queries, and barrier checks preserve the resumer's
;; full dynamic extent across single-shot, multi-shot, and nested replays.
(define (%mc-rebase-prefix prefix
                           cap-marks new-marks base-marks
                           cap-barriers new-barriers base-barriers
                           cap-handlers new-handlers base-handlers)
  (if (null? prefix)
      '()
      (let ((cm-len (length cap-marks))
            (cb-len (length cap-barriers))
            (ch-len (length cap-handlers)))
        (let loop ((fs prefix) (acc '()))
          (if (null? fs)
              (reverse acc)
              (let ((f (car fs)))
                (if (eq? (%pf-kind f) 'unwind-guard)
                    (loop (cdr fs) (cons f acc))
                    (loop (cdr fs)
                          (cons (%make-mc-frame-9
                                 (%pf-kind f)
                                 (%pf-tag f)
                                 (%pf-handler f)
                                 (%pf-escape-k f)
                                 (%tail-for-rel (%pf-marks f) cm-len new-marks base-marks)
                                 (%tail-for-rel (%pf-barriers f) cb-len new-barriers base-barriers)
                                 (%tail-for-rel (%pf-handlers f) ch-len new-handlers base-handlers)
                                 (%pf-eh-scope f)
                                 (%pf-unwind-hook f))
                                acc)))))))))

(define (%entering-barrier? captured-barriers current-barriers)
  (if (eq? captured-barriers current-barriers)
      #f
      (let loop ((bs captured-barriers))
        (cond
          ((null? bs) #f)
          ((memq (car bs) current-barriers) (loop (cdr bs)))
          (else #t)))))

(define (%barrier-between? current-barriers pframe-barriers)
  (not (eq? current-barriers pframe-barriers)))

;;;----------------------------------------------------------------------------
;;; Prompts & Barriers (Zero-Closure <=4-Arg Capture)

(define (%prompt-cont! escape-k proc tag handler)
  (let ((st (%tc-fast)))
    (%mc-win-push-prompt! st 'prompt tag handler escape-k #f)
    (%mc-return1 (proc))))

;; Zero-closure direct scoped prompt entry: `escape-k` automatically captures
;; the outer `denv` (restored on normal return, in-place rewind, or abort),
;; while installing `tdenv` directly with zero closure allocation and zero
;; redundant `denv-cache1/2/3` writes since `tdenv` shares `cur-denv.local`.
;; `(%mc-return1 (proc))` preserves 0/1/2/N multiple values transparently via
;; Gambit's first-class `##values` representation without `call-with-values`.
(define (%prompt-cont-scoped! escape-k proc tag handler)
  (let* ((st (%tc-fast))
         (thr (macro-current-thread))
         (cur-denv (macro-thread-denv thr))
         (cur-eh (##cdr (macro-denv-exception-handler cur-denv)))
         (tdenv (%mc-ensure-tramp-denv-fast st cur-denv cur-eh))
         (tramp (%st-eh-tramp-proc st)))
    (macro-thread-denv-set! thr tdenv)
    (%mc-win-push-prompt! st 'prompt tag handler escape-k tramp)
    (%mc-return1 (proc))))

(define (call-with-continuation-prompt proc
                                       #!optional
                                       (tag %default-prompt-tag)
                                       (handler %DEFAULT-PROMPT-HANDLER))
  (if (not (procedure? proc))
      (error "call-with-continuation-prompt: expected procedure" proc))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "call-with-continuation-prompt: expected continuation-prompt-tag" tag))
  (let ((h (if (not handler) %DEFAULT-PROMPT-HANDLER handler)))
    (if (not (or (eq? h %DEFAULT-PROMPT-HANDLER) (procedure? h)))
        (error "call-with-continuation-prompt: expected handler procedure or #f" handler))
    (let ((cur-eh (macro-current-exception-handler)))
      (if (%mc-eh-trampoline-fast? cur-eh)
          (##continuation-capture %prompt-cont! proc tag h)
          (##continuation-capture %prompt-cont-scoped! proc tag h)))))

;; Torn-free lock-free prompt-availability inspection for a continuation cell.
(define (%cell-prompt-available? tag cell)
  (let ((st1 (%osc-load-state cell)))
    (if (fx= st1 %CONT-ONE-SHOT-CONSUMED)
        #f
        (if (and (eq? (%osc-kind-fast cell) 'noncomp)
                 (eq? (%osc-tag-fast cell) tag))
            #t
            (let ((prefix (%osc-load-prefix-acq cell)))
              (if (and (fx= st1 %CONT-ONE-SHOT-LIVE)
                       (fx= (%osc-load-state-seq cell) %CONT-ONE-SHOT-CONSUMED))
                  #f
                  (let loop ((cur prefix))
                    (cond
                      ((null? cur) #f)
                      ((and (eq? (%pf-kind (car cur)) 'prompt)
                            (eq? (%pf-tag (car cur)) tag))
                       #t)
                      (else (loop (cdr cur)))))))))))

(define (continuation-prompt-available? tag #!optional (cont %ABSENT))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "continuation-prompt-available?: expected continuation-prompt-tag" tag))
  (if (eq? cont %ABSENT)
      (if (eq? tag %default-prompt-tag)
          #t
          (let ((st (%tc-current)))
            (if (fx>= (%mc-win-find-prompt-idx st 'prompt tag) 0)
                #t
                (let loop ((cur (%st-mc-tail st)))
                  (cond
                    ((null? cur) #f)
                    ((and (eq? (%pf-kind (car cur)) 'prompt)
                          (eq? (%pf-tag (car cur)) tag))
                     #t)
                    (else (loop (cdr cur))))))))
      (let ((cell (%extract-any-cont-cell cont)))
        (if cell
            (%cell-prompt-available? tag cell)
            (if (##continuation? cont)
                #f
                (error "continuation-prompt-available?: expected continuation" cont))))))

(define (one-shot-continuation-prompt-available? tag cont)
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "one-shot-continuation-prompt-available?: expected continuation-prompt-tag" tag))
  (let ((cell (%extract-one-shot-cell cont)))
    (if (not cell)
        (error "one-shot-continuation-prompt-available?: expected one-shot continuation" cont)
        (%cell-prompt-available? tag cell))))

(define (%invoke-abort-handler handler tag a1 a2 a3 more)
  (if (or (eq? handler %DEFAULT-PROMPT-HANDLER)
          (eq? handler %FROZEN-DEFAULT-PROMPT-HANDLER))
      (if (and (not (eq? a1 %ABSENT)) (eq? a2 %ABSENT))
          (call-with-continuation-prompt a1 tag)
          (let ((h (%default-prompt-handler tag)))
            (cond
              ((eq? a1 %ABSENT) (h))
              ((eq? a3 %ABSENT) (h a1 a2))
              ((null? more) (h a1 a2 a3))
              (else (apply h a1 a2 a3 more)))))
      (cond
        ((eq? a1 %ABSENT) (handler))
        ((eq? a2 %ABSENT) (handler a1))
        ((eq? a3 %ABSENT) (handler a1 a2))
        ((null? more) (handler a1 a2 a3))
        (else (apply handler a1 a2 a3 more)))))

;; Transactional abort: when no dynamic-wind frames separate the current
;; point from `escape-k` (common fast path), commit `st` directly with zero
;; extra allocation; otherwise defer `st` commit to the post-unwind landing
;; thunk so `dynamic-wind` after-thunks observe intact prompts/marks/handlers
;; and raising inside an after-thunk never corrupts `st`.
(define (%abort-to-pframe! st prefix pframe rest tag a1 a2 a3 more)
  (let ((escape-k (%pf-escape-k pframe))
        (handler (%pf-handler pframe)))
    (if (%tc-rewind-escape st) (%tc-rewind-escape-set! st #f))
    (if (%mc-same-dynwind-fast? escape-k)
        (begin
          (%st-mc-set! st rest)
          (%st-restore-mbh! st (%pf-marks pframe) (%pf-barriers pframe) (%pf-handlers pframe))
          (if (pair? prefix) (%mc-run-unwind-hooks! prefix 'unwind))
          (let ((uh (%pf-unwind-hook pframe)))
            (if (procedure? uh) (uh 'unwind)))
          (if (or (eq? handler %DEFAULT-PROMPT-HANDLER)
                  (eq? handler %FROZEN-DEFAULT-PROMPT-HANDLER))
              (if (and (not (eq? a1 %ABSENT)) (eq? a2 %ABSENT))
                  (##continuation-graft escape-k call-with-continuation-prompt a1 tag)
                  (let ((h (%default-prompt-handler tag)))
                    (cond
                      ((eq? a1 %ABSENT) (##continuation-graft escape-k h))
                      ((eq? a3 %ABSENT) (##continuation-graft escape-k h a1 a2))
                      ((null? more) (##continuation-graft escape-k h a1 a2 a3))
                      (else (##continuation-graft escape-k ##apply h
                                                  (cons a1 (cons a2 (cons a3 more))))))))
              (cond
                ((eq? a1 %ABSENT)
                 (##continuation-graft escape-k handler))
                ((eq? a2 %ABSENT)
                 (##continuation-graft escape-k handler a1))
                ((eq? a3 %ABSENT)
                 (##continuation-graft escape-k handler a1 a2))
                ((null? more)
                 (##continuation-graft escape-k handler a1 a2 a3))
                (else
                 (##continuation-graft escape-k ##apply handler
                                       (cons a1 (cons a2 (cons a3 more))))))))
        (##continuation-graft
         escape-k
         (lambda ()
           (let ((st2 (%tc-fast)))
             (%st-mc-set! st2 rest)
             (%st-marks-set! st2 (%pf-marks pframe))
             (%st-barriers-set! st2 (%pf-barriers pframe))
             (%st-handlers-set! st2 (%pf-handlers pframe)))
           (if (pair? prefix) (%mc-run-unwind-hooks! prefix 'unwind))
           (let ((uh (%pf-unwind-hook pframe)))
             (if (procedure? uh) (uh 'unwind)))
           (%invoke-abort-handler handler tag a1 a2 a3 more))))))

(define (abort-current-continuation tag
                                    #!optional
                                    (a1 %ABSENT)
                                    (a2 %ABSENT)
                                    (a3 %ABSENT)
                                    #!rest
                                    more)
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "abort-current-continuation: expected continuation-prompt-tag" tag))
  (let* ((st (%tc-fast))
         (widx (%mc-win-find-prompt-idx st 'prompt tag)))
    (if (and (fx>= widx 0)
             (%mc-same-dynwind-fast? (##vector-ref (%st-win-slots st) (fx+ (fx* widx 9) 3))))
        (call-with-values
         (lambda () (%mc-win-abort-at-idx! st widx))
         (lambda (prefix escape-k handler uh)
           (if (pair? prefix) (%mc-run-unwind-hooks! prefix 'unwind))
           (if (procedure? uh) (uh 'unwind))
           (if (or (eq? handler %DEFAULT-PROMPT-HANDLER)
                   (eq? handler %FROZEN-DEFAULT-PROMPT-HANDLER))
               (if (and (not (eq? a1 %ABSENT)) (eq? a2 %ABSENT))
                   (##continuation-graft escape-k call-with-continuation-prompt a1 tag)
                   (let ((h (%default-prompt-handler tag)))
                     (cond
                       ((eq? a1 %ABSENT) (##continuation-graft escape-k h))
                       ((eq? a3 %ABSENT) (##continuation-graft escape-k h a1 a2))
                       ((null? more) (##continuation-graft escape-k h a1 a2 a3))
                       (else (##continuation-graft escape-k ##apply h
                                                   (cons a1 (cons a2 (cons a3 more))))))))
               (cond
                 ((eq? a1 %ABSENT) (##continuation-graft escape-k handler))
                 ((eq? a2 %ABSENT) (##continuation-graft escape-k handler a1))
                 ((eq? a3 %ABSENT) (##continuation-graft escape-k handler a1 a2))
                 ((null? more) (##continuation-graft escape-k handler a1 a2 a3))
                 (else (##continuation-graft escape-k ##apply handler
                                             (cons a1 (cons a2 (cons a3 more)))))))))
        (let ((mc (%st-mc st)))
          (if (and (pair? mc)
                   (eq? (%pf-kind (car mc)) 'prompt)
                   (eq? (%pf-tag (car mc)) tag))
              (%abort-to-pframe! st '() (car mc) (cdr mc) tag a1 a2 a3 more)
              (let ((found (%mc-find-tail-slow mc tag)))
                (if (not found)
                    (%raise-continuation-violation tag)
                  (let ((tail (cdr found)))
                    (%abort-to-pframe! st (car found) (car tail) (cdr tail) tag a1 a2 a3 more)))))))))

(define (%pop-barrier-token! st token)
  (let ((bs (%st-barriers st)))
    (if (and (pair? bs) (eq? (car bs) token))
        (%st-barriers-set! st (cdr bs))
        (let loop ((cur bs))
          (cond
            ((null? cur) #!void)
            ((eq? (car cur) token)
             (%st-barriers-set! st (cdr cur)))
            (else (loop (cdr cur))))))))

;; Native transactional continuation-barrier frame:
;; Installs a unique barrier token on `st.barriers` without entering a
;; `dynamic-wind` extent so composable continuations, effect resumptions, and
;; generators replayed inside the barrier preserve exact barrier linearity
;; (zero duplicate tokens on return), keep the barrier live across target
;; `dynamic-wind` before-thunks (preventing cross-barrier capture bypass), and
;; unwind inner `dynamic-wind` after-thunks before popping the barrier on
;; escaping exceptions via `%mc-make-cleanup-eh`.
(define (call-with-continuation-barrier thunk)
  (if (not (procedure? thunk))
      (error "call-with-continuation-barrier: expected procedure" thunk))
  (let* ((st (%tc-fast))
         (saved-barriers (%st-barriers st))
         (barrier-token (list 'continuation-barrier))
         (cur-eh (macro-current-exception-handler)))
    (%st-barriers-set! st (cons barrier-token saved-barriers))
    (cond
      ((%mc-eh-trampoline-fast? cur-eh)
       (let ((res (thunk)))
         (%pop-barrier-token! (%tc-fast) barrier-token)
         res))
      ((and (fx= (%st-win-sp st) 0) (null? (%st-mc-tail st)))
       ;; Zero-closure direct scoped top-level barrier entry: installs cached
       ;; trampoline `tdenv` without `##dynamic-env-bind` (preserving `denv.local`
       ;; parameter cache coherence) and records `entry-dw` in `gframe.tag`
       ;; while keeping `gframe.escape-k = #f`.
       (let* ((thr (macro-current-thread))
              (cur-denv (macro-thread-denv thr))
              (entry-dw (macro-denv-dynwind cur-denv))
              (tdenv (%mc-ensure-tramp-denv-fast st cur-denv cur-eh))
              (tramp (%st-eh-tramp-proc st)))
         (macro-thread-denv-set! thr tdenv)
         (%mc-win-push-guard! st 'unwind-guard entry-dw saved-barriers tramp)
         (let ((res (thunk)))
           (let ((cst (%tc-fast)))
             (%pop-barrier-token! cst barrier-token)
             (if (not (%mc-win-pop-top-guard! cst 'unwind-guard entry-dw tramp))
                 (let ((mc (%st-mc cst)))
                   (if (and (pair? mc)
                            (eq? (%pf-kind (car mc)) 'unwind-guard)
                            (eq? (%pf-tag (car mc)) entry-dw)
                            (eq? (%pf-eh-scope (car mc)) tramp))
                       (%st-mc-tail-set! cst (cdr mc))))))
           (let* ((thr2 (macro-current-thread))
                  (d2 (macro-thread-denv thr2)))
             (if (eq? d2 tdenv)
                 (macro-thread-denv-set! thr2 cur-denv)
                 (macro-thread-denv-set! thr2 (macro-denv-set d2 exception-handler cur-eh))))
           res)))
      (else
       (let ((entry-dw (macro-denv-dynwind (macro-thread-denv (macro-current-thread)))))
         (macro-dynamic-bind
          exception-handler
          (%mc-make-cleanup-eh
           cur-eh
           entry-dw
           (lambda ()
             (let* ((cst (%tc-fast))
                    (saved (%st-barriers cst)))
               (%pop-barrier-token! cst barrier-token)
               saved))
           (lambda (saved)
             (%st-barriers-set! (%tc-fast) saved)))
          (lambda ()
            (let ((res (thunk)))
              (%pop-barrier-token! (%tc-fast) barrier-token)
              res))))))))

;;;============================================================================
