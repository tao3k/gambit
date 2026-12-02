;;;============================================================================

;;; File: "handler.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Dynamic effect handler installation, Koka tail-resumptive fast path,
;;; zero-closure suspending capture receivers, and `perform`.

(define (%entries-all-tail? entries)
  (let loop ((es entries))
    (cond
      ((null? es) #t)
      ((eq? (%entry-kind (car es)) 'tail) (loop (cdr es)))
      (else #f))))

(define (%find-entry-in-frame eff entries)
  (if (and (pair? entries) (eq? (%entry-effect (car entries)) eff))
      (car entries)
      (let loop ((es (if (pair? entries) (cdr entries) '())))
        (cond
          ((null? es) #f)
          ((eq? (%entry-effect (car es)) eff) (car es))
          (else (loop (cdr es)))))))

(define (%handlers-prefix-before handlers frame)
  (if (or (null? handlers) (eq? (car handlers) frame))
      '()
      (let loop ((cur handlers) (acc '()))
        (if (or (null? cur) (eq? (car cur) frame))
            (reverse acc)
            (loop (cdr cur) (cons (car cur) acc))))))

;; Pop the active handler prompt frame and restore outer control state BEFORE
;; invoking `return-fn` in tail position on `escape-k`, supporting 0/1/N
;; multiple values with zero overhead on the single-value fast path and
;; skipping any leading `'unwind-guard` frames (whose `escape-k` is `#f`).
(define (%mc-return1-with-fn val return-fn)
  (let loop ()
    (let* ((st (%tc-fast))
           (mc (%st-mc st)))
      (if (null? mc)
          (if (##values? val)
              (##call-with-values (lambda () val) return-fn)
              (return-fn val))
          (let* ((top (car mc))
                 (rest (cdr mc))
                 (ek (%pf-escape-k top)))
            (%st-mc-set! st rest)
            (if (not ek)
                (let ((uh (%pf-unwind-hook top)))
                  (if (procedure? uh) (uh 'unwind))
                  (loop))
                (begin
                  (if (%tc-rewind-escape st) (%tc-rewind-escape-set! st #f))
                  (%st-restore-mbh! st (%pf-marks top) (%pf-barriers top) (%pf-handlers top))
                  (if (##values? val)
                      (##continuation-graft
                       ek
                       (lambda ()
                         (##call-with-values (lambda () val) return-fn)))
                      (##continuation-graft ek return-fn val)))))))))

;; Zero-closure multi-arg capture receivers for suspending with-handler (<= 4 args)
(define (%install-handler-cont! escape-k frame return-fn thunk)
  (let* ((st (%tc-fast))
         (cur-denv (macro-thread-denv (macro-current-thread)))
         (cur-eh (##cdr (macro-denv-exception-handler cur-denv)))
         (cur-dw (macro-denv-dynwind cur-denv))
         (tag (%frame-tag frame))
         (saved-mc (%st-mc st))
         (saved-marks (%st-marks st))
         (saved-barriers (%st-barriers st))
         (saved-handlers (%st-handlers st))
         (pframe (%make-mc-frame-fast 'prompt
                                   tag
                                   #t
                                   escape-k
                                   saved-marks
                                   saved-barriers
                                   saved-handlers
                                   #f
                                   #f)))
    (%frame-eh-set! frame cur-eh)
    (%frame-dw-set! frame cur-dw)
    (%st-mc-set! st (cons pframe saved-mc))
    (%st-handlers-set! st (cons frame saved-handlers))
    (if return-fn
        (let ((res (thunk)))
          (%mc-return1-with-fn res return-fn))
        (%mc-return1 (thunk)))))

;; Zero-closure direct scoped handler entry: `escape-k` captures outer `denv`
;; while `tdenv` (identical `local`/ports) is installed directly with zero
;; `##dynamic-env-bind` closure and zero redundant `denv-cache` write barriers.
(define (%install-handler-cont-scoped! escape-k frame return-fn thunk)
  (let* ((st (%tc-fast))
         (thr (macro-current-thread))
         (cur-denv (macro-thread-denv thr))
         (cur-eh (##cdr (macro-denv-exception-handler cur-denv)))
         (tdenv (%mc-ensure-tramp-denv-fast st cur-denv cur-eh))
         (tramp (%st-eh-tramp-proc st))
         (cur-dw (macro-denv-dynwind cur-denv))
         (tag (%frame-tag frame))
         (saved-mc (%st-mc st))
         (saved-marks (%st-marks st))
         (saved-barriers (%st-barriers st))
         (saved-handlers (%st-handlers st))
         (pframe (%make-mc-frame-fast 'prompt
                                   tag
                                   #t
                                   escape-k
                                   saved-marks
                                   saved-barriers
                                   saved-handlers
                                   tramp
                                   #f)))
    (macro-thread-denv-set! thr tdenv)
    (%frame-eh-set! frame tramp)
    (%frame-dw-set! frame cur-dw)
    (%st-mc-set! st (cons pframe saved-mc))
    (%st-handlers-set! st (cons frame saved-handlers))
    (if return-fn
        (let ((res (thunk)))
          (%mc-return1-with-fn res return-fn))
        (%mc-return1 (thunk)))))

;; Dynamically pop `frame` (and any unpopped inner frames above it on exception
;; unwind) from the current thread's handler stack instead of restoring a stale
;; capture-time snapshot. O(1) pointer compare on the normal-return fast path;
;; preserves any outer handlers installed around a resumed continuation.
(define (%pop-handler-frame! st frame)
  (let ((hs (%st-handlers st)))
    (if (and (pair? hs) (eq? (car hs) frame))
        (%st-handlers-set! st (cdr hs))
        (let loop ((cur hs))
          (cond
            ((null? cur) #!void)
            ((eq? (car cur) frame)
             (%st-handlers-set! st (cdr cur)))
            (else (loop (cdr cur))))))))

(define (%call-with-handler-entries entries return-fn thunk)
  (if (%entries-all-tail-fast? entries)
      ;; Tail-Resumptive Fast Path:
      ;; Zero prompt, zero continuation capture, continuable-exception safe
      ;; via direct cached trampoline + `'unwind-guard` when top-level (`mc`
      ;; empty), zero-overhead bypass when already enclosed by a trampoline,
      ;; or cleanup wrapper when nested under a non-trampoline user handler.
      (let* ((frame (%make-handler-frame #f entries))
             (st (%tc-fast))
             (thr (macro-current-thread))
             (cur-denv (macro-thread-denv thr))
             (cur-eh (##cdr (macro-denv-exception-handler cur-denv)))
             (entry-dw (macro-denv-dynwind cur-denv))
             (saved-handlers (%st-handlers st)))
        (let ((res
               (cond
                 ((%eh-trampoline-fast? st cur-eh)
                  (%frame-eh-set! frame cur-eh)
                  (%frame-dw-set! frame entry-dw)
                  (%st-handlers-set! st (cons frame saved-handlers))
                  (let ((r (thunk)))
                    (%pop-handler-frame-fast! (%tc-fast) frame)
                    r))
                 ((null? (%st-mc st))
                  ;; Zero-closure direct scoped top-level tail handler:
                  ;; installs cached `tdenv` + `'unwind-guard` (`escape-k = #f`,
                  ;; `tag = entry-dw`, `eh-scope = tramp`) with zero closure or
                  ;; `denv` vector allocations and transactional `dynamic-wind`
                  ;; and continuable-exception coherency.
                  (let* ((tdenv (%mc-ensure-tramp-denv-fast st cur-denv cur-eh))
                         (tramp (%st-eh-tramp-proc st))
                         (gframe (%make-mc-frame-fast 'unwind-guard
                                                   entry-dw
                                                   #t
                                                   #f
                                                   (%st-marks st)
                                                   (%st-barriers st)
                                                   saved-handlers
                                                   tramp
                                                   #f)))
                    (%frame-eh-set! frame tramp)
                    (%frame-dw-set! frame entry-dw)
                    (%st-mc-set! st (cons gframe '()))
                    (%st-handlers-set! st (cons frame saved-handlers))
                    (macro-thread-denv-set! thr tdenv)
                    (let ((r (thunk)))
                      (macro-thread-denv-set! (macro-current-thread) cur-denv)
                      (let ((cst (%tc-fast)))
                        (%remove-mc-frame-fast! cst gframe)
                        (%pop-handler-frame-fast! cst frame))
                      r)))
                 (else
                  (let* ((cleanup-eh
                          (%mc-make-cleanup-eh
                           cur-eh
                           entry-dw
                           (lambda ()
                             (let* ((cst (%tc-fast))
                                    (saved (%st-handlers cst)))
                               (%pop-handler-frame-fast! cst frame)
                               saved))
                           (lambda (saved)
                             (%st-handlers-set! (%tc-fast) saved))))
                         (new-denv (macro-denv-set cur-denv exception-handler cleanup-eh)))
                    (%frame-eh-set! frame cleanup-eh)
                    (%frame-dw-set! frame entry-dw)
                    (%st-handlers-set! st (cons frame saved-handlers))
                    (macro-thread-denv-set! thr new-denv)
                    (let ((r (thunk)))
                      (macro-thread-denv-set! (macro-current-thread) cur-denv)
                      (%pop-handler-frame-fast! (%tc-fast) frame)
                      r))))))
          (if return-fn
              (if (##values? res)
                  (##call-with-values (lambda () res) return-fn)
                  (return-fn res))
              res)))
      ;; Native Single-Capture Deep Effect Handler on SRFI-226 metacontinuation
      ;; with zero-closure direct scoped exception trampoline installation.
      (let* ((tag (make-continuation-prompt-tag 'effect-handler))
             (frame (%make-handler-frame tag entries))
             (st (%tc-fast))
             (cur-eh (macro-current-exception-handler)))
        (if (%eh-trampoline-fast? st cur-eh)
            (##continuation-capture %install-handler-cont! frame return-fn thunk)
            (##continuation-capture %install-handler-cont-scoped!
                                    frame return-fn thunk)))))

;; Functional API:
;; (call-with-effect-handler '((tail: eff proc) (eff proc)) return-fn thunk)
(define (call-with-effect-handler specs return-fn thunk)
  (if (not (list? specs))
      (error "call-with-effect-handler: expected list of handler specs" specs))
  (if (and return-fn (not (procedure? return-fn)))
      (error "call-with-effect-handler: expected procedure or #f for return handler" return-fn))
  (if (not (procedure? thunk))
      (error "call-with-effect-handler: expected procedure" thunk))
  (let ((entries
         (map (lambda (spec)
                (if (not (and (pair? spec) (pair? (cdr spec))))
                    (error "call-with-effect-handler: malformed handler spec" spec))
                (if (eq? (car spec) 'tail:)
                    (if (not (and (pair? (cddr spec)) (effect? (cadr spec)) (procedure? (caddr spec))))
                        (error "call-with-effect-handler: malformed tail handler spec" spec)
                        (%make-handler-entry (cadr spec) 'tail (caddr spec)))
                    (if (not (and (effect? (car spec)) (procedure? (cadr spec))))
                        (error "call-with-effect-handler: malformed handler spec" spec)
                        (%make-handler-entry (car spec) 'suspend (cadr spec)))))
              specs)))
    (%call-with-handler-entries entries return-fn thunk)))

;;;----------------------------------------------------------------------------
;;; Zero-Closure Multi-Arg Perform Capture Receivers (all <= 4 args)

(define (%perform-fast-cap-0! sub-k frame proc)
  (let* ((st (%tc-fast))
         (mc (%st-mc st))
         (pframe (car mc))
         (rest (cdr mc))
         (escape-k (%pf-escape-k pframe))
         (cur-marks (%st-marks st))
         (pf-marks (%pf-marks pframe))
         (cap-marks (if (eq? cur-marks pf-marks)
                        '()
                        (%list-prefix-until cur-marks pf-marks)))
         (handlers (%st-handlers st))
         (cap-handlers (if (eq? (car handlers) frame)
                           '()
                           (%handlers-prefix-before handlers frame)))
         (ek (%make-effect-continuation sub-k pframe '() cap-marks cap-handlers frame (%make-ec-state))))
    (if (eq? (macro-denv-dynwind (macro-thread-denv (macro-current-thread)))
             (macro-denv-dynwind (##continuation-denv escape-k)))
        (begin
          (%st-mc-set! st rest)
          (%st-restore-mbh! st pf-marks (%pf-barriers pframe) (%pf-handlers pframe))
          (##continuation-graft escape-k proc ek))
        (let ((prev-re (%tc-rewind-escape st)))
          (%tc-rewind-escape-set!
           st (macro-dynwind-level (macro-denv-dynwind (##continuation-denv escape-k))))
          (##continuation-graft
           escape-k
           (lambda ()
             (let ((st2 (%tc-fast)))
               (%tc-rewind-escape-set! st2 prev-re)
               (%st-mc-set! st2 rest)
               (%st-marks-set! st2 pf-marks)
               (%st-barriers-set! st2 (%pf-barriers pframe))
               (%st-handlers-set! st2 (%pf-handlers pframe)))
             (proc ek)))))))

(define (%perform-fast-cap-1! sub-k frame proc a1)
  (let* ((st (%tc-fast))
         (mc (%st-mc st))
         (pframe (car mc))
         (rest (cdr mc))
         (escape-k (%pf-escape-k pframe))
         (cur-marks (%st-marks st))
         (pf-marks (%pf-marks pframe))
         (cap-marks (if (eq? cur-marks pf-marks)
                        '()
                        (%list-prefix-until cur-marks pf-marks)))
         (handlers (%st-handlers st))
         (cap-handlers (if (eq? (car handlers) frame)
                           '()
                           (%handlers-prefix-before handlers frame)))
         (ek (%make-effect-continuation sub-k pframe '() cap-marks cap-handlers frame (%make-ec-state))))
    (if (eq? (macro-denv-dynwind (macro-thread-denv (macro-current-thread)))
             (macro-denv-dynwind (##continuation-denv escape-k)))
        (begin
          (%st-mc-set! st rest)
          (%st-restore-mbh! st pf-marks (%pf-barriers pframe) (%pf-handlers pframe))
          (##continuation-graft escape-k proc ek a1))
        (let ((prev-re (%tc-rewind-escape st)))
          (%tc-rewind-escape-set!
           st (macro-dynwind-level (macro-denv-dynwind (##continuation-denv escape-k))))
          (##continuation-graft
           escape-k
           (lambda ()
             (let ((st2 (%tc-fast)))
               (%tc-rewind-escape-set! st2 prev-re)
               (%st-mc-set! st2 rest)
               (%st-marks-set! st2 pf-marks)
               (%st-barriers-set! st2 (%pf-barriers pframe))
               (%st-handlers-set! st2 (%pf-handlers pframe)))
             (proc ek a1)))))))

(define (%perform-fast-cap-n! sub-k frame proc args)
  (let* ((st (%tc-fast))
         (mc (%st-mc st))
         (pframe (car mc))
         (rest (cdr mc))
         (escape-k (%pf-escape-k pframe))
         (cur-marks (%st-marks st))
         (pf-marks (%pf-marks pframe))
         (cap-marks (if (eq? cur-marks pf-marks)
                        '()
                        (%list-prefix-until cur-marks pf-marks)))
         (handlers (%st-handlers st))
         (cap-handlers (if (eq? (car handlers) frame)
                           '()
                           (%handlers-prefix-before handlers frame)))
         (ek (%make-effect-continuation sub-k pframe '() cap-marks cap-handlers frame (%make-ec-state))))
    (if (eq? (macro-denv-dynwind (macro-thread-denv (macro-current-thread)))
             (macro-denv-dynwind (##continuation-denv escape-k)))
        (begin
          (%st-mc-set! st rest)
          (%st-restore-mbh! st pf-marks (%pf-barriers pframe) (%pf-handlers pframe))
          (##continuation-graft escape-k ##apply proc (cons ek args)))
        (let ((prev-re (%tc-rewind-escape st)))
          (%tc-rewind-escape-set!
           st (macro-dynwind-level (macro-denv-dynwind (##continuation-denv escape-k))))
          (##continuation-graft
           escape-k
           (lambda ()
             (let ((st2 (%tc-fast)))
               (%tc-rewind-escape-set! st2 prev-re)
               (%st-mc-set! st2 rest)
               (%st-marks-set! st2 pf-marks)
               (%st-barriers-set! st2 (%pf-barriers pframe))
               (%st-handlers-set! st2 (%pf-handlers pframe)))
             (##apply proc (cons ek args))))))))

(define (%perform-suspend-dispatch st handlers frame proc a1 a2 more)
  (let ((tag (%frame-tag frame))
        (mc (%st-mc st)))
    ;; Fast path: handler's prompt is at the very top of mc
    (if (and (pair? mc)
             (let ((pframe (car mc)))
               (and (eq? (%pf-kind pframe) 'prompt)
                    (eq? (%pf-tag pframe) tag)
                    (eq? (%st-barriers st) (%pf-barriers pframe)))))
        (cond
          ((eq? a1 %ABSENT)
           (##continuation-capture %perform-fast-cap-0! frame proc))
          ((eq? a2 %ABSENT)
           (##continuation-capture %perform-fast-cap-1! frame proc a1))
          (else
           (##continuation-capture %perform-fast-cap-n! frame proc
                                   (cons a1 (cons a2 more)))))
        ;; General nested-prompt path
        (call-with-values
          (lambda () (%mc-split-at-tag mc tag))
          (lambda (prefix pframe rest)
            (if (not pframe)
                (error "perform: handler prompt not active"))
            (if (not (eq? (%st-barriers st) (%pf-barriers pframe)))
                (error "perform: cannot suspend across continuation barrier"))
            (let* ((base-h (or (memq frame handlers) (%pf-handlers pframe)))
                   (rel-prefix
                    (if (pair? prefix)
                        (%mc-relativize-prefix prefix
                                               (%pf-marks pframe)
                                               (%pf-barriers pframe)
                                               base-h)
                        '()))
                   (cap-marks (%list-prefix-until (%st-marks st) (%pf-marks pframe)))
                   (cap-handlers (%handlers-prefix-before handlers frame))
                   (escape-k (%pf-escape-k pframe)))
              (##continuation-capture
               (lambda (sub-k)
                 (let ((ek (%make-effect-continuation sub-k pframe rel-prefix cap-marks cap-handlers frame (%make-ec-state))))
                   (if (eq? (macro-denv-dynwind (macro-thread-denv (macro-current-thread)))
                            (macro-denv-dynwind (##continuation-denv escape-k)))
                       (begin
                         (%st-mc-set! st rest)
                         (%st-restore-mbh! st (%pf-marks pframe) (%pf-barriers pframe) (%pf-handlers pframe))
                         (if (pair? prefix) (%mc-run-unwind-hooks! prefix 'suspend))
                         (cond
                           ((eq? a1 %ABSENT) (##continuation-graft escape-k proc ek))
                           ((eq? a2 %ABSENT) (##continuation-graft escape-k proc ek a1))
                           ((null? more)     (##continuation-graft escape-k proc ek a1 a2))
                           (else             (##continuation-graft escape-k ##apply proc
                                                                   (cons ek (cons a1 (cons a2 more)))))))
                       (let ((prev-re (%tc-rewind-escape st)))
                         (%tc-rewind-escape-set!
                          st (macro-dynwind-level (macro-denv-dynwind (##continuation-denv escape-k))))
                         (##continuation-graft
                          escape-k
                          (lambda ()
                            (let ((st2 (%tc-fast)))
                              (%tc-rewind-escape-set! st2 prev-re)
                              (%st-mc-set! st2 rest)
                              (%st-marks-set! st2 (%pf-marks pframe))
                              (%st-barriers-set! st2 (%pf-barriers pframe))
                              (%st-handlers-set! st2 (%pf-handlers pframe)))
                            (if (pair? prefix) (%mc-run-unwind-hooks! prefix 'suspend))
                            (cond
                              ((eq? a1 %ABSENT) (proc ek))
                              ((eq? a2 %ABSENT) (proc ek a1))
                              ((null? more)     (proc ek a1 a2))
                              (else             (##apply proc (cons ek (cons a1 (cons a2 more)))))))))))))))))))

;;;----------------------------------------------------------------------------
;;; Perform (Specialized 0/1/2/N-arg Fast Path — Zero Rest-Arg Consing)

(define (perform eff
                 #!optional
                 (a1 %ABSENT)
                 (a2 %ABSENT)
                 #!rest
                 more)
  (if (not (effect? eff))
      (error "perform: expected effect" eff))
  (let* ((st (%tc-fast))
         (handlers (%st-handlers st)))
    (let loop ((fs handlers))
      (if (null? fs)
          (error "perform: unhandled effect" (effect-name eff))
          (let* ((frame (car fs))
                 (entry (%find-entry-in-frame-fast eff (%frame-entries frame))))
            (if (not entry)
                (loop (cdr fs))
                (let ((kind (%entry-kind entry)))
                  (cond
                    ((eq? kind 'tail)
                     ;; Koka Tail-Resumptive Fast Path with exact deep-handler
                     ;; dynamic scope isolation: temporarily shift `st.handlers`
                     ;; to `(cdr fs)` so delegating `(perform eff ...)` reaches
                     ;; outer handlers (zero self-recursion) and inner handlers
                     ;; never hijack the outer clause's scope; splice paused
                     ;; prefix on return if an outer suspending effect resumed
                     ;; under additional handlers, and preserve handler stack
                     ;; coherency across escaping and continuable exceptions.
                     (let* ((proc (%entry-proc entry))
                            (outer-handlers (cdr fs))
                            (cur-denv (macro-thread-denv (macro-current-thread)))
                            (cur-eh (##cdr (macro-denv-exception-handler cur-denv)))
                            (cur-dw (macro-denv-dynwind cur-denv)))
                       (%st-handlers-set! st outer-handlers)
                       (let ((res
                              (if (or (and (eq? cur-eh (%frame-eh frame))
                                           (eq? cur-dw (%frame-dw frame)))
                                      (and (eq? cur-eh (%st-pctx-eh st))
                                           (eq? cur-dw (%st-pctx-dw st))))
                                  ;; Scope-matched zero-allocation fast path: no exception
                                  ;; handler or dynamic-wind intervenes between the enclosing
                                  ;; handler / parallel-ctx boundary and this perform.
                                  (cond
                                    ((eq? a1 %ABSENT) (proc))
                                    ((eq? a2 %ABSENT) (proc a1))
                                    ((null? more)     (proc a1 a2))
                                    (else             (apply proc a1 a2 more)))
                                  (macro-dynamic-bind
                                   exception-handler
                                   (%mc-make-cleanup-eh
                                    cur-eh
                                    cur-dw
                                    (lambda ()
                                      (let* ((cst (%tc-fast))
                                             (saved-h (%st-handlers cst)))
                                        (%st-handlers-set!
                                         cst
                                         (if (eq? saved-h outer-handlers)
                                             handlers
                                             (append (%list-prefix-until handlers outer-handlers)
                                                     saved-h)))
                                        saved-h))
                                    (lambda (saved-h)
                                      (%st-handlers-set! (%tc-fast) saved-h)))
                                   (lambda ()
                                     (cond
                                       ((eq? a1 %ABSENT) (proc))
                                       ((eq? a2 %ABSENT) (proc a1))
                                       ((null? more)     (proc a1 a2))
                                       (else             (apply proc a1 a2 more))))))))
                         (let* ((cst (%tc-fast))
                                (cur-h (%st-handlers cst)))
                           (%st-handlers-set!
                            cst
                            (if (eq? cur-h outer-handlers)
                                handlers
                                (append (%list-prefix-until handlers outer-handlers) cur-h))))
                         res)))
                    ((eq? kind 'gen)
                     ;; Direct-Style Symmetric Generator Fast Path (0 alloc!)
                     (let* ((gen (%entry-proc entry))
                            (tag (%frame-tag frame))
                            (mc (%st-mc st)))
                       (if (and (not (eq? a1 %ABSENT))
                                (eq? a2 %ABSENT)
                                (pair? mc)
                                (eq? (car handlers) frame)
                                (let ((pf (car mc)))
                                  (and (eq? (%pf-kind pf) 'prompt)
                                       (eq? (%pf-tag pf) tag)
                                       (let ((h (%pf-handler pf)))
                                         (or (not h) (eq? h 'init)))
                                       (eq? (%st-barriers st) (%pf-barriers pf))
                                       (eq? (%st-marks st) (%pf-marks pf)))))
                           (##continuation-capture %gen-yield-swap-cont! gen a1)
                           (%perform-suspend-dispatch st handlers frame
                                                      (%gen-yield-slow-handler gen)
                                                      a1 a2 more))))
                    (else
                     (%perform-suspend-dispatch st handlers frame
                                                (%entry-proc entry)
                                                a1 a2 more))))))))))

;;;============================================================================
