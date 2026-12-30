;;;============================================================================

;;; File: "unwind.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Scope-Bound Exception Unwind Trampoline for `(srfi 226)` & `(gambit effect)`.
;;;
;;; Keeps `st.mc`, `st.marks`, `st.barriers`, `st.handlers`, and generator
;;; unwind hooks coherent whenever an uncaught exception escapes through an
;;; enclosing `with-exception-catcher` or `with-exception-handler`.

(define (%mc-dw-parent d)
  (if (eq? (macro-dynwind-after d) '##mutex-guard)
      (macro-dynwind-cont d)
      (macro-denv-dynwind (##continuation-denv (macro-dynwind-cont d)))))

;; Return #t iff winding from `cur-dw` to `sub-dw` will execute at least one
;; target `dynamic-wind` before-thunk (i.e., `sub-dw` is NOT an ancestor of
;; `cur-dw`). O(1) `#f` whenever `(macro-dynwind-level sub-dw) == 0`.
(define (%mc-dw-has-before? cur-dw sub-dw)
  (let ((sub-lvl (macro-dynwind-level sub-dw)))
    (if (fx= sub-lvl 0)
        #f
        (let ((cur-lvl (macro-dynwind-level cur-dw)))
          (if (fx< cur-lvl sub-lvl)
              #t
              (let loop ((c cur-dw) (cl cur-lvl))
                (cond
                  ((eq? c sub-dw) #f)
                  ((fx<= cl sub-lvl) #t)
                  (else
                   (let ((nc (%mc-dw-parent c)))
                     (loop nc (macro-dynwind-level nc)))))))))))

;; Compute the lowest common ancestor (LCA) of two dynamic-wind chains
;; `cur-dw` and `sub-dw` in O(depth) with zero heap allocation.
(define (%mc-dw-lca cur-dw sub-dw)
  (let loop ((c cur-dw) (cl (macro-dynwind-level cur-dw))
             (s sub-dw) (sl (macro-dynwind-level sub-dw)))
    (cond
      ((eq? c s) c)
      ((fx> cl sl)
       (let ((nc (%mc-dw-parent c)))
         (loop nc (macro-dynwind-level nc) s sl)))
      ((fx> sl cl)
       (let ((ns (%mc-dw-parent s)))
         (loop c cl ns (macro-dynwind-level ns))))
      ((fx= cl 0) c)
      (else
       (let ((nc (%mc-dw-parent c))
             (ns (%mc-dw-parent s)))
         (loop nc (macro-dynwind-level nc) ns (macro-dynwind-level ns)))))))

;; Two-phase split winding graft:
;;   Phase 1 unwinds caller `dynamic-wind` after-thunks from `cur-dw` to `lca`
;;   without `gframe` on `st.mc` so a bare caller after-thunk raising to a bare
;;   exception catcher never leaks `gframe` onto `st.mc`. When `on-caller-abort`
;;   is non-#f, each caller after-thunk runs inside a suspending-aware cleanup
;;   guard so any non-local exception/escape cleanly aborts caller resources.
;;   Phase 2 executes only after all caller after-thunks succeed: if target
;;   `sub-dw` has pending before-thunks beyond `lca`, installs `gframe` on
;;   `st.mc`, winds target before-thunks outermost-to-innermost, pops `gframe`
;;   on landing, and invokes `landing-thunk` on `sub-k`.
(define (%mc-graft-with-winding-guard! sub-k landing-thunk gframe on-caller-abort)
  (let* ((cur-dw (macro-denv-dynwind (macro-thread-denv (macro-current-thread))))
         (sub-dw (macro-denv-dynwind (##continuation-denv sub-k)))
         (lca (%mc-dw-lca cur-dw sub-dw))
         (before-chain
          (let collect ((d sub-dw) (acc '()))
            (if (or (eq? d lca) (fx= (macro-dynwind-level d) 0))
                acc
                (collect (%mc-dw-parent d)
                         (cons d acc))))))
    (define (phase2-wind!)
      (if (null? before-chain)
          (##continuation-graft-no-winding sub-k landing-thunk)
          (begin
            (if gframe
                (let ((st (%tc-current)))
                  (%st-mc-set! st (cons gframe (%st-mc st)))))
            (let wind-loop ((bs before-chain))
              (if (null? bs)
                  (##continuation-graft-no-winding
                   sub-k
                   (lambda ()
                     (if gframe
                         (let* ((st2 (%tc-current))
                                (mc2 (%st-mc st2)))
                           (if (and (pair? mc2) (eq? (car mc2) gframe))
                               (%st-mc-set! st2 (cdr mc2)))))
                     (landing-thunk)))
                  (let ((d (car bs))
                        (rest-bs (cdr bs)))
                    (if (eq? (macro-dynwind-after d) '##mutex-guard)
                        (begin
                          (##mutex-lock-defer! (macro-dynwind-before d))
                          (wind-loop rest-bs))
                        (##continuation-graft-no-winding
                         (macro-dynwind-cont d)
                         (lambda ()
                           ((macro-dynwind-before d))
                           (wind-loop rest-bs))))))))))
    (let unwind-loop ((c cur-dw))
      (if (or (eq? c lca) (fx= (macro-dynwind-level c) 0))
          (phase2-wind!)
          (let ((c-cont (macro-dynwind-cont c))
                (c-after (macro-dynwind-after c)))
            (if (eq? c-after '##mutex-guard)
                (begin
                  (##dynamic-env-bind
                   (macro-denv-set (macro-thread-denv (macro-current-thread))
                                   dynwind
                                   c-cont)
                   (lambda ()
                     (##mutex-unlock-defer! (macro-dynwind-before c))))
                  (unwind-loop c-cont))
                (##continuation-graft-no-winding
                 c-cont
                 (lambda ()
                   (if on-caller-abort
                       (let ((ok? #f))
                         (##dynamic-wind
                           (lambda () #!void)
                           (lambda ()
                             (c-after)
                             (set! ok? #t))
                           (lambda ()
                             (if (and (not ok?)
                                      (not (%tc-rewind-suspending?
                                            (macro-thread-control-state (macro-current-thread)))))
                                 (on-caller-abort)))))
                       (c-after))
                   (unwind-loop (macro-denv-dynwind (##continuation-denv c-cont)))))))))))

;; Return #t iff the current thread is actively unwinding a suspending
;; `perform`/yield whose target `escape-k` dynwind level is <= the current
;; dynwind level.
(define (%tc-rewind-suspending? tc)
  (if tc
      (let ((re (%tc-rewind-escape tc)))
        (and (fixnum? re)
             (fx>= (macro-dynwind-level
                    (macro-denv-dynwind (macro-thread-denv (macro-current-thread))))
                   re)))
      #f))

;; Invoke procedural unwind hooks ('unwind or 'restore) on every metacontinuation
;; frame in `frames` that carries one. Zero allocation; O(1) skip on empty list.
(define (%mc-run-unwind-hooks! frames phase)
  (let loop ((fs frames))
    (if (pair? fs)
        (let ((hook (%pf-unwind-hook (car fs))))
          (if (procedure? hook)
              (hook phase))
          (loop (cdr fs))))))

;; Unwind dynamic-wind after-thunks from `cur-dw` up to `lca(cur-dw, target-dw)`
;; while keeping metacontinuation, marks, barriers, handlers, and capabilities
;; intact, then invoke `continue-thunk` at the `lca` dynamic-wind boundary.
(define (%mc-unwind-dw-to! cur-dw target-dw continue-thunk)
  (let ((lca (%mc-dw-lca cur-dw target-dw)))
    (let loop ((c cur-dw))
      (if (or (eq? c lca) (fx= (macro-dynwind-level c) 0))
          (continue-thunk)
          (let ((c-cont (macro-dynwind-cont c))
                (c-after (macro-dynwind-after c)))
            (if (eq? c-after '##mutex-guard)
                (begin
                  (##dynamic-env-bind
                   (macro-denv-set (macro-thread-denv (macro-current-thread))
                                   dynwind
                                   c-cont)
                   (lambda ()
                     (##mutex-unlock-defer! (macro-dynwind-before c))))
                  (loop c-cont))
                (##continuation-graft-no-winding
                 c-cont
                 (lambda ()
                   (c-after)
                   (loop (macro-denv-dynwind (##continuation-denv c-cont)))))))))))

;; Closure code of Gambit's built-in ##with-exception-catcher handler.
(define %gambit-catcher-eh-code
  (with-exception-catcher
   (lambda (e) e)
   (lambda ()
     (let ((eh (macro-current-exception-handler)))
       (and (##closure? eh) (##closure-code eh))))))

(define (%make-escaping-cleanup-eh-raw cur-eh entry-dw cleanup! restore!)
  (lambda (exc)
    (let ((cur-dw (macro-denv-dynwind (macro-thread-denv (macro-current-thread)))))
      (if (and (not (eq? cur-dw entry-dw))
               (fx> (macro-dynwind-level cur-dw) (macro-dynwind-level entry-dw)))
          (%mc-unwind-dw-to!
           cur-dw
           entry-dw
           (lambda ()
             (let ((saved (cleanup!)))
               (let ((r (macro-dynamic-bind
                         exception-handler
                         cur-eh
                         (lambda () (cur-eh exc)))))
                 (restore! saved)
                 r))))
          (let ((saved (cleanup!)))
            (let ((r (macro-dynamic-bind
                      exception-handler
                      cur-eh
                      (lambda () (cur-eh exc)))))
              (restore! saved)
              r))))))

(define %mc-escaping-cleanup-eh-code
  (let ()
    (declare (inlining-limit 0))
    (##closure-code (%make-escaping-cleanup-eh-raw #f #f #f #f))))

;; Extra non-returning escaping exception-handler closure codes (or fixed
;; top-level procedures) registered by cooperating runtime libraries such as
;; `(gambit fiber)` at module load time.
(define %mc-extra-escaping-eh-codes '())

(define (%mc-register-escaping-eh-code! code)
  (if (and code (not (##memq code %mc-extra-escaping-eh-codes)))
      (set! %mc-extra-escaping-eh-codes
            (cons code %mc-extra-escaping-eh-codes))))

;; Return #t iff `proc` is a known non-returning escaping exception handler
;; (Gambit's built-in `with-exception-catcher`, a chained escaping cleanup
;; wrapper created by `%mc-make-cleanup-eh`, or a registered runtime handler).
(define (%mc-escaping-eh? proc)
  (or (and (##closure? proc)
           (let ((code (##closure-code proc)))
             (or (and %gambit-catcher-eh-code (##eq? code %gambit-catcher-eh-code))
                 (##eq? code %mc-escaping-cleanup-eh-code)
                 (and (pair? %mc-extra-escaping-eh-codes)
                      (##memq code %mc-extra-escaping-eh-codes)
                      #t))))
      (and (pair? %mc-extra-escaping-eh-codes)
           (##memq proc %mc-extra-escaping-eh-codes)
           #t)))

;; Wrap `cur-eh` in a scope-cleanup handler preserving `%mc-escaping-eh?`.
;; When `cur-eh` is known to escape and inner `dynamic-wind` frames exist deeper
;; than `entry-dw`, unwinds inner `dynamic-wind` after-thunks first while the
;; scope remains live, then executes `cleanup!` and delegates to `cur-eh`.
(define (%mc-make-cleanup-eh cur-eh entry-dw cleanup! restore!)
  (if (%mc-escaping-eh? cur-eh)
      (let ()
        (declare (inlining-limit 0))
        (%make-escaping-cleanup-eh-raw cur-eh entry-dw cleanup! restore!))
      (lambda (exc)
        (let ((saved (cleanup!)))
          (let ((r (macro-dynamic-bind
                    exception-handler
                    cur-eh
                    (lambda () (cur-eh exc)))))
            (restore! saved)
            r)))))

(define (%make-mc-eh-trampoline prev-eh)
  (let ((box (cons prev-eh #f)))
    (let ((fn (lambda (exc)
                (%mc-unwind-and-raise! exc box))))
      (set-cdr! box fn)
      fn)))

(define %mc-eh-trampoline-code
  (let ()
    (declare (inlining-limit 0))
    (##closure-code (%make-mc-eh-trampoline #f))))

(define (%mc-eh-trampoline? proc)
  (%mc-eh-trampoline-fast? proc))

(define (%mc-eh-trampoline-prev proc)
  (car (##closure-ref proc 1)))

(define (%mc-ensure-tramp-denv-slow st cur-denv cur-eh)
  (declare (not inline))
  (let* ((tramp (let () (declare (inlining-limit 0)) (%make-mc-eh-trampoline cur-eh)))
         (tdenv (macro-denv-set cur-denv exception-handler tramp)))
    (%st-eh-outer-denv-set! st cur-denv)
    (%st-eh-outer-proc-set! st cur-eh)
    (%st-eh-tramp-denv-set! st tdenv)
    (%st-eh-tramp-proc-set! st tramp)
    tdenv))

(define (%mc-ensure-tramp-denv st cur-denv cur-eh)
  (%mc-ensure-tramp-denv-fast st cur-denv cur-eh))

;; Remove an active guard frame from `st.mc` (O(1) top-hit fast path, zero alloc).
(define (%remove-mc-frame! st frame)
  (let ((mc (%st-mc st)))
    (cond
      ((null? mc) #!void)
      ((eq? (car mc) frame)
       (%st-mc-set! st (cdr mc)))
      (else
       (let loop ((cur (cdr mc)) (acc (list (car mc))))
         (cond
           ((null? cur) #!void)
           ((eq? (car cur) frame)
            (%st-mc-set! st (append (reverse acc) (cdr cur))))
           (else
            (loop (cdr cur) (cons (car cur) acc)))))))))

(define (%mc-unwind-and-raise! exc box)
  (let* ((fallback-eh (car box))
         (self-tramp (cdr box))
         (st (%tc-current))
         (cur-mc (%st-mc st))
         (cur-marks (%st-marks st))
         (cur-barriers (%st-barriers st))
         (cur-handlers (%st-handlers st))
         (cur-re (%tc-rewind-escape st)))
    (let loop ((cur cur-mc) (hooks '()) (crossed-replay? #f))
      (if (null? cur)
          (begin
            (if cur-re (%tc-rewind-escape-set! st #f))
            (let ((res
                   (macro-dynamic-bind
                    exception-handler
                    fallback-eh
                    (lambda () (fallback-eh exc)))))
              (if cur-re (%tc-rewind-escape-set! st cur-re))
              res))
          (let* ((f (car cur))
                 (rest (cdr cur))
                 (kind (%pf-kind f))
                 (hook (%pf-unwind-hook f))
                 (next-hooks (if (procedure? hook) (cons hook hooks) hooks))
                 (next-crossed? (or crossed-replay?
                                    hook
                                    (eq? kind 'underflow)))
                 (scope (%pf-eh-scope f)))
            (if (and scope (not (eq? scope 'replay)))
                (let ((scope-is-tramp (%mc-eh-trampoline? scope)))
                  (if (or (eq? scope self-tramp)
                          (not scope-is-tramp)
                          crossed-replay?)
                      (let* ((target-eh
                              (if scope-is-tramp
                                  (%mc-eh-trampoline-prev scope)
                                  scope))
                             (f-ek (%pf-escape-k f))
                             (cur-dw (macro-denv-dynwind (macro-thread-denv (macro-current-thread))))
                             (f-dw (cond
                                     (f-ek (macro-denv-dynwind (##continuation-denv f-ek)))
                                     ((eq? kind 'unwind-guard) (%pf-tag f))
                                     (else #f))))
                        (if (and f-dw
                                 (not (eq? cur-dw f-dw))
                                 (fx> (macro-dynwind-level cur-dw) (macro-dynwind-level f-dw))
                                 (%mc-escaping-eh? target-eh))
                            ;; Transactional unwind: keep prompt/marks/barriers/handlers intact
                            ;; while inner dynamic-wind after-thunks run up to `f-dw`, then pop
                            ;; `f`, run unwind hooks in strict LIFO order, and delegate.
                            (%mc-unwind-dw-to!
                             cur-dw
                             f-dw
                             (lambda ()
                               (let ((st2 (%tc-current)))
                                 (%st-mc-set! st2 rest)
                                 (%st-marks-set! st2 (%pf-marks f))
                                 (%st-barriers-set! st2 (%pf-barriers f))
                                 (%st-handlers-set! st2 (%pf-handlers f))
                                 (if (%tc-rewind-escape st2) (%tc-rewind-escape-set! st2 #f))
                                 (let hloop ((hs (reverse next-hooks)))
                                   (if (pair? hs)
                                       (begin
                                         ((car hs) 'unwind)
                                         (hloop (cdr hs)))))
                                 (macro-dynamic-bind
                                  exception-handler
                                  target-eh
                                  (lambda () (target-eh exc))))))
                            (begin
                              (%st-mc-set! st rest)
                              (%st-marks-set! st (%pf-marks f))
                              (%st-barriers-set! st (%pf-barriers f))
                              (%st-handlers-set! st (%pf-handlers f))
                              (if cur-re (%tc-rewind-escape-set! st #f))
                              (let hloop ((hs (reverse next-hooks)))
                                (if (pair? hs)
                                    (begin
                                      ((car hs) 'unwind)
                                      (hloop (cdr hs)))))
                              (let ((res
                                     (macro-dynamic-bind
                                      exception-handler
                                      target-eh
                                      (lambda () (target-eh exc)))))
                                (%st-mc-set! st cur-mc)
                                (%st-marks-set! st cur-marks)
                                (%st-barriers-set! st cur-barriers)
                                (%st-handlers-set! st cur-handlers)
                                (if cur-re (%tc-rewind-escape-set! st cur-re))
                                (let rloop ((hs next-hooks))
                                  (if (pair? hs)
                                      (begin
                                        ((car hs) 'restore)
                                        (rloop (cdr hs)))))
                                res))))
                      ;; Foreign outer trampoline with no intervening replay/generator:
                      ;; our own prompt was already popped; delegate without popping outer mc.
                      (begin
                        (if cur-re (%tc-rewind-escape-set! st #f))
                        (let ((res
                               (macro-dynamic-bind
                                exception-handler
                                fallback-eh
                                (lambda () (fallback-eh exc)))))
                          (if cur-re (%tc-rewind-escape-set! st cur-re))
                          res))))
                (loop rest next-hooks (or next-crossed? (eq? scope 'replay)))))))))

;; Return #t iff raising through prompt trampoline `self-tramp` will delegate
;; to a known escaping exception handler (`%mc-escaping-eh?`). Allows cleanup
;; guards captured under a non-escaping handler and resumed under an escaping
;; catcher to delegate directly to `%mc-unwind-and-raise!` in strict LIFO order.
(define (%mc-trampoline-escaping? self-tramp)
  (if (not (%mc-eh-trampoline? self-tramp))
      #f
      (let ((st (macro-thread-control-state (##current-thread))))
        (if (not st)
            (%mc-escaping-eh? (%mc-eh-trampoline-prev self-tramp))
            (let loop ((cur (%st-mc st)) (crossed-replay? #f))
              (if (null? cur)
                  (%mc-escaping-eh? (%mc-eh-trampoline-prev self-tramp))
                  (let* ((f (car cur))
                         (kind (%pf-kind f))
                         (hook (%pf-unwind-hook f))
                         (next-crossed? (or crossed-replay? hook (eq? kind 'underflow)))
                         (scope (%pf-eh-scope f)))
                    (if (and scope (not (eq? scope 'replay)))
                        (let ((scope-is-tramp (%mc-eh-trampoline? scope)))
                          (if (or (eq? scope self-tramp)
                                  (not scope-is-tramp)
                                  crossed-replay?)
                              (%mc-escaping-eh?
                               (if scope-is-tramp
                                   (%mc-eh-trampoline-prev scope)
                                   scope))
                              (%mc-escaping-eh? (%mc-eh-trampoline-prev self-tramp))))
                        (loop (cdr cur) (or next-crossed? (eq? scope 'replay)))))))))))

;; Capture an immutable (marks . handlers) snapshot for structured parallel
;; fork-join tasks and spawned dynamic fibers. Returns #f with zero allocation
;; when no marks or effect handlers are active. Never copies parent prompts or
;; continuation barriers across thread/fiber boundaries.
(define (%tc-capture-parallel-ctx)
  (let ((st (macro-thread-control-state (##current-thread))))
    (if (not st)
        #f
        (let ((ms (%st-marks st))
              (hs (%st-handlers st)))
          (if (and (null? ms) (null? hs))
              #f
              (cons ms hs))))))

;; Run `thunk` under an inherited immutable `(marks . handlers)` snapshot `pctx`
;; on a parallel worker or spawned fiber, restoring the worker's prior marks,
;; handlers, and scope-matched elision metadata on normal return and exception
;; unwind so pooled workers never leak context across unrelated tasks.
(define (%tc-with-parallel-ctx pctx thunk)
  (if (not pctx)
      (thunk)
      (let* ((st (%tc-current))
             (prev-ms (%st-marks st))
             (prev-hs (%st-handlers st))
             (new-ms (car pctx))
             (new-hs (cdr pctx)))
        (if (and (eq? prev-ms new-ms) (eq? prev-hs new-hs))
            (thunk)
            (let* ((prev-pctx-eh (%st-pctx-eh st))
                   (prev-pctx-dw (%st-pctx-dw st))
                   (cur-eh (macro-current-exception-handler))
                   (entry-dw (macro-denv-dynwind (macro-thread-denv (macro-current-thread))))
                   (cleanup-eh
                    (%mc-make-cleanup-eh
                     cur-eh
                     entry-dw
                     (lambda ()
                       (let* ((cst (%tc-current))
                              (saved (##vector (%st-marks cst)
                                               (%st-handlers cst)
                                               (%st-pctx-eh cst)
                                               (%st-pctx-dw cst))))
                         (%st-marks-set! cst prev-ms)
                         (%st-handlers-set! cst prev-hs)
                         (%st-pctx-eh-set! cst prev-pctx-eh)
                         (%st-pctx-dw-set! cst prev-pctx-dw)
                         saved))
                     (lambda (saved)
                       (let ((cst (%tc-current)))
                         (%st-marks-set! cst (##vector-ref saved 0))
                         (%st-handlers-set! cst (##vector-ref saved 1))
                         (%st-pctx-eh-set! cst (##vector-ref saved 2))
                         (%st-pctx-dw-set! cst (##vector-ref saved 3)))))))
              (%st-marks-set! st new-ms)
              (%st-handlers-set! st new-hs)
              (%st-pctx-eh-set! st cleanup-eh)
              (%st-pctx-dw-set! st entry-dw)
              (let ((res
                     (macro-dynamic-bind
                      exception-handler
                      cleanup-eh
                      thunk)))
                (let ((cst (%tc-current)))
                  (%st-marks-set! cst prev-ms)
                  (%st-handlers-set! cst prev-hs)
                  (%st-pctx-eh-set! cst prev-pctx-eh)
                  (%st-pctx-dw-set! cst prev-pctx-dw))
                res))))))

;; Wipe all mutable fields of a completed fiber's `%tc-state` so it can be
;; safely recycled on the carrier worker with zero GC retention and zero
;; cross-fiber contamination. Refuses to recycle if `mc` or `barriers` is
;; non-empty (returns `#f`).
(define (%tc-wipe-for-recycle! st)
  (if (and (fx= (%st-win-sp st) 0)
           (fx= (%st-mark-sp st) 0)
           (null? (%st-mc-tail st))
           (null? (%st-barriers st)))
      (begin
        (%st-mark-tail-set! st '())
        (%st-handlers-set! st '())
        (%tc-rewind-escape-set! st #f)
        (%tc-rewind-frame-set! st #f)
        (%st-eh-outer-denv-set! st #f)
        (%st-eh-outer-proc-set! st #f)
        (%st-eh-tramp-denv-set! st #f)
        (%st-eh-tramp-proc-set! st #f)
        (%st-pctx-eh-set! st #f)
        (%st-pctx-dw-set! st #f)
        st)
      #f))

;; Fiber-native parallel context entry: when a newly launched child fiber starts
;; on a clean carrier (control-state == #f) already guarded by the scheduler's
;; top-level escaping exception handler (which always clears control-state on
;; normal completion and abort), install the inherited `(marks . handlers)` and
;; carrier scope-matched elision metadata directly in tail position with zero
;; `macro-dynamic-bind`, zero cleanup-handler closure allocations, and (when a
;; carrier-cached clean `%tc-state` is supplied) zero struct allocation.
(define (%tc-run-fiber-with-parallel-ctx pctx thunk #!optional (cached-tc #f))
  (if (not pctx)
      (thunk)
      (let ((existing (macro-thread-control-state (##current-thread))))
        (if existing
            (%tc-with-parallel-ctx pctx thunk)
            (let* ((cur-eh (macro-current-exception-handler))
                   (cur-dw (macro-denv-dynwind (macro-thread-denv (macro-current-thread))))
                   (st (if cached-tc
                           (begin
                             (%st-marks-set! cached-tc (car pctx))
                             (%st-handlers-set! cached-tc (cdr pctx))
                             (%st-pctx-eh-set! cached-tc cur-eh)
                             (%st-pctx-dw-set! cached-tc cur-dw)
                             (%st-shaded-epoch-set! cached-tc (%tc-current-satb-epoch))
                             cached-tc)
                           (%make-tc-state '() (car pctx) '() (cdr pctx)
                                           #f #f #f #f #f #f
                                           cur-eh cur-dw
                                           (make-vector 144 #f) 0 (%tc-current-satb-epoch)
                                           (make-vector 48 #f) 0))))
              (macro-thread-control-state-set! (macro-current-thread) st)
              (thunk))))))

;;;============================================================================
