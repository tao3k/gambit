;;;============================================================================

;;; File: "capability.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Lexa OOPSLA '24 / Effekt OOPSLA '23 O(1) Lexical Capability Handles
;;; with scope-bound exception-unwind coherency.

(define (%cap-pop-guard! guard-frame)
  (let* ((st (%tc-fast))
         (mc (%st-mc st)))
    (if (pair? mc)
        (if (eq? (car mc) guard-frame)
            (%st-mc-set! st (cdr mc))
            (let loop ((cur mc) (acc '()))
              (cond
                ((null? cur) #!void)
                ((eq? (car cur) guard-frame)
                 (%st-mc-set! st (append (reverse acc) (cdr cur))))
                (else
                 (loop (cdr cur) (cons (car cur) acc)))))))))

;; Split `cur-h` at the creation-site `outer-handlers` boundary.
;; Returns `(values prefix target-h)` where `target-h` is the handler stack
;; active during the capability body and `prefix` is the paused inner handler
;; prefix to splice back on return (or `#f` if `outer-handlers` is not present
;; in `cur-h`).
(define (%cap-split-handlers cur-h outer-handlers)
  (if (null? outer-handlers)
      (values cur-h '())
      (let ((top-frame (car outer-handlers)))
        (let loop ((p cur-h) (acc '()))
          (cond
            ((null? p)
             (values #f outer-handlers))
            ((eq? (car p) top-frame)
             (values (reverse acc) p))
            (else
             (loop (cdr p) (cons (car p) acc))))))))

(define (call-with-tail-capability handler-proc body-proc)
  (if (not (procedure? handler-proc))
      (error "call-with-tail-capability: expected procedure" handler-proc))
  (if (not (procedure? body-proc))
      (error "call-with-tail-capability: expected procedure" body-proc))
  (let* ((st (%tc-fast))
         (thr (macro-current-thread))
         (cur-denv (macro-thread-denv thr))
         (cur-eh (##cdr (macro-denv-exception-handler cur-denv)))
         (entry-dw (macro-denv-dynwind cur-denv))
         (outer-handlers (%st-handlers st))
         (saved-mc (%st-mc st))
         ;; 3-slot region metadata: #(live? owner-tc outer-handlers)
         ;; Enforces O(1) thread/fiber region confinement while preserving
         ;; same-fiber carrier migration and affine continuation restore.
         (meta (##vector #t st outer-handlers))
         (cap (%make-capability 'tail handler-proc meta))
         (unwind-hook
          (lambda (phase)
            (if (eq? phase 'restore)
                (begin
                  (##vector-set! meta 1 (%tc-fast))
                  (##vector-set! meta 0 #t))
                (##vector-set! meta 0 #f)))))
    (cond
      ((%eh-trampoline-fast? st cur-eh)
       (let ((guard-frame (%make-mc-frame-fast 'unwind-guard
                                            #f
                                            #t
                                            #f
                                            (%st-marks st)
                                            (%st-barriers st)
                                            outer-handlers
                                            #f
                                            unwind-hook)))
         (%st-mc-set! st (cons guard-frame saved-mc))
         (let ((r (body-proc cap)))
           (%remove-mc-frame-fast! (%tc-fast) guard-frame)
           (##vector-set! meta 0 #f)
           r)))
      ((null? saved-mc)
       ;; Zero-closure direct scoped top-level tail capability:
       ;; reuses the region `guard-frame` with `tag = entry-dw` and
       ;; `eh-scope = tramp` alongside cached `tdenv`, eliminating
       ;; `%mc-make-cleanup-eh`, two cleanup closures, and `denv` allocation.
       (let* ((tdenv (%mc-ensure-tramp-denv-fast st cur-denv cur-eh))
              (tramp (%st-eh-tramp-proc st))
              (guard-frame (%make-mc-frame-fast 'unwind-guard
                                             entry-dw
                                             #t
                                             #f
                                             (%st-marks st)
                                             (%st-barriers st)
                                             outer-handlers
                                             tramp
                                             unwind-hook)))
         (%st-mc-set! st (cons guard-frame '()))
         (macro-thread-denv-set! thr tdenv)
         (let ((r (body-proc cap)))
           (macro-thread-denv-set! (macro-current-thread) cur-denv)
           (%remove-mc-frame-fast! (%tc-fast) guard-frame)
           (##vector-set! meta 0 #f)
           r)))
      (else
       (let* ((guard-frame (%make-mc-frame-fast 'unwind-guard
                                             #f
                                             #t
                                             #f
                                             (%st-marks st)
                                             (%st-barriers st)
                                             outer-handlers
                                             #f
                                             unwind-hook))
              (cleanup-eh
               (%mc-make-cleanup-eh
                cur-eh
                entry-dw
                (lambda ()
                  (let* ((prev (##vector-ref meta 0))
                         (cst (%tc-fast))
                         (cur-mc (%st-mc cst)))
                    (##vector-set! meta 0 #f)
                    (%remove-mc-frame-fast! cst guard-frame)
                    (cons prev cur-mc)))
                (lambda (saved)
                  (%st-mc-set! (%tc-fast) (cdr saved))
                  (##vector-set! meta 0 (car saved)))))
              (new-denv (macro-denv-set cur-denv exception-handler cleanup-eh)))
         (%st-mc-set! st (cons guard-frame saved-mc))
         (macro-thread-denv-set! thr new-denv)
         (let ((r (body-proc cap)))
           (macro-thread-denv-set! (macro-current-thread) cur-denv)
           (%remove-mc-frame-fast! (%tc-fast) guard-frame)
           (##vector-set! meta 0 #f)
           r))))))

(define (%install-cap-cont! escape-k cap body-proc)
  (let* ((st (%tc-fast))
         (frame (%cap-frame cap))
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
    (%st-mc-set! st (cons pframe saved-mc))
    (%st-handlers-set! st (cons frame saved-handlers))
    (%mc-return1 (body-proc cap))))

;; Zero-closure direct scoped capability entry: `escape-k` captures outer `denv`
;; while `tdenv` (identical `local`/ports) is installed directly with zero
;; `##dynamic-env-bind` closure and zero redundant `denv-cache` write barriers.
(define (%install-cap-cont-scoped! escape-k cap body-proc)
  (let* ((st (%tc-fast))
         (thr (macro-current-thread))
         (cur-denv (macro-thread-denv thr))
         (cur-eh (##cdr (macro-denv-exception-handler cur-denv)))
         (tdenv (%mc-ensure-tramp-denv-fast st cur-denv cur-eh))
         (tramp (%st-eh-tramp-proc st))
         (frame (%cap-frame cap))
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
    (%st-mc-set! st (cons pframe saved-mc))
    (%st-handlers-set! st (cons frame saved-handlers))
    (%mc-return1 (body-proc cap))))

(define (call-with-suspend-capability handler-proc body-proc)
  (if (not (procedure? handler-proc))
      (error "call-with-suspend-capability: expected procedure" handler-proc))
  (if (not (procedure? body-proc))
      (error "call-with-suspend-capability: expected procedure" body-proc))
  (let* ((eff (%make-effect 'capability))
         (tag (make-continuation-prompt-tag 'cap-handler))
         (entry (%make-handler-entry eff 'suspend handler-proc))
         (frame (%make-handler-frame tag (list entry)))
         (cap (%make-capability 'suspend handler-proc frame))
         (st (%tc-fast))
         (cur-eh (macro-current-exception-handler)))
    (if (%eh-trampoline-fast? st cur-eh)
        (##continuation-capture %install-cap-cont! cap body-proc)
        (##continuation-capture %install-cap-cont-scoped! cap body-proc))))

(define (perform-cap cap
                     #!optional
                     (a1 %ABSENT)
                     (a2 %ABSENT)
                     #!rest
                     more)
  (if (not (effect-capability? cap))
      (error "perform-cap: expected effect-capability" cap))
  (if (eq? (%cap-kind cap) 'tail)
      ;; O(1) direct dispatch with lexical scope liveness & thread/fiber region
      ;; ownership guard and creation-site dynamic handler scope isolation:
      ;; zero mutation/allocation when no inner handlers intervene; otherwise
      ;; temporarily shifts `st.handlers` to the creation-site scope and splices
      ;; any paused inner prefix back on return.
      (let* ((meta (%cap-frame cap))
             (st (macro-thread-control-state (##current-thread))))
        (if (not (and (##vector-ref meta 0)
                      (eq? st (##vector-ref meta 1))))
            (error "perform-cap: capability handler no longer active" cap))
        (let* ((proc (%cap-proc cap))
               (outer-handlers (##vector-ref meta 2))
               (cur-h (%st-handlers st)))
          (if (eq? cur-h outer-handlers)
              (cond
                ((eq? a1 %ABSENT) (proc))
                ((eq? a2 %ABSENT) (proc a1))
                ((null? more)     (proc a1 a2))
                (else             (apply proc a1 a2 more)))
              (call-with-values
                (lambda () (%cap-split-handlers cur-h outer-handlers))
                (lambda (prefix target-h)
                  (if (eq? target-h cur-h)
                      (cond
                        ((eq? a1 %ABSENT) (proc))
                        ((eq? a2 %ABSENT) (proc a1))
                        ((null? more)     (proc a1 a2))
                        (else             (apply proc a1 a2 more)))
                      (let* ((st2 (or st (%tc-fast)))
                             (cur-denv (macro-thread-denv (macro-current-thread)))
                             (cur-eh (##cdr (macro-denv-exception-handler cur-denv))))
                        (%st-handlers-set! st2 target-h)
                        (let ((res
                               (if (%eh-trampoline-fast? st2 cur-eh)
                                   (cond
                                     ((eq? a1 %ABSENT) (proc))
                                     ((eq? a2 %ABSENT) (proc a1))
                                     ((null? more)     (proc a1 a2))
                                     (else             (apply proc a1 a2 more)))
                                   (let ((entry-dw (macro-denv-dynwind cur-denv)))
                                     (macro-dynamic-bind
                                      exception-handler
                                      (%mc-make-cleanup-eh
                                       cur-eh
                                       entry-dw
                                       (lambda ()
                                         (let* ((cst (%tc-fast))
                                                (saved-h (%st-handlers cst)))
                                           (%st-handlers-set!
                                            cst
                                            (if (eq? saved-h target-h)
                                                cur-h
                                                (if prefix
                                                    (append prefix saved-h)
                                                    saved-h)))
                                           saved-h))
                                       (lambda (saved-h)
                                         (%st-handlers-set! (%tc-fast) saved-h)))
                                      (lambda ()
                                        (cond
                                          ((eq? a1 %ABSENT) (proc))
                                          ((eq? a2 %ABSENT) (proc a1))
                                          ((null? more)     (proc a1 a2))
                                          (else             (apply proc a1 a2 more)))))))))
                          (let* ((cst (%tc-fast))
                                 (after-h (%st-handlers cst)))
                            (%st-handlers-set!
                             cst
                             (if (eq? after-h target-h)
                                 cur-h
                                 (if prefix
                                     (append prefix after-h)
                                     after-h))))
                          res))))))))
      ;; Direct suspending capability dispatch (zero-closure capture)
      (let* ((st (%tc-fast))
             (frame (%cap-frame cap))
             (handlers (%st-handlers st)))
        (%perform-suspend-dispatch st handlers frame (%cap-proc cap) a1 a2 more))))

;;;============================================================================
