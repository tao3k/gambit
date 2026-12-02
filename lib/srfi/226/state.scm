;;;============================================================================

;;; File: "state.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Core control-state types, prompt tags, metacontinuation frames, lock-free
;;; one-shot continuation cells, inline C23 atomic operations, and SATB-safe
;;; in-place stack continuation reclamation for `(srfi 226)`.

;;;----------------------------------------------------------------------------
;;; Atomic One-Shot Continuation States & Sentinels

(define %CONT-ONE-SHOT-LIVE     0)
(define %CONT-ONE-SHOT-CONSUMED 1)
(define %CONT-MULTISHOT-COW     2)

(define %ABSENT (list 'srfi-226-absent))
(define %DEFAULT-PROMPT-HANDLER (list 'srfi-226-default-handler))
(define %FROZEN-DEFAULT-PROMPT-HANDLER (list 'srfi-226-frozen-default-handler))

;;;----------------------------------------------------------------------------
;;; Prompt Tags & Mark Keys

(define-type continuation-prompt-tag
  id: 8B1F3A70-9C24-4D6B-A5E1-226000000001
  opaque:
  constructor: %make-prompt-tag
  predicate: continuation-prompt-tag?
  (name %prompt-tag-name))

(define (make-continuation-prompt-tag #!optional (name 'prompt))
  (%make-prompt-tag name))

(define %default-prompt-tag (%make-prompt-tag 'default))

(define (default-continuation-prompt-tag)
  %default-prompt-tag)

(define-type continuation-mark-key
  id: 8B1F3A70-9C24-4D6B-A5E1-226000000006
  opaque:
  constructor: %make-mark-key
  predicate: continuation-mark-key?
  (name %mark-key-name))

(define (make-continuation-mark-key #!optional (name 'mark-key))
  (%make-mark-key name))

;;;----------------------------------------------------------------------------
;;; Consumed One-Shot Continuation Condition

(define-type consumed-continuation-error
  id: 8B1F3A70-9C24-4D6B-A5E1-226000000007
  opaque:
  constructor: %make-consumed-continuation-error
  predicate: consumed-continuation-error?
  (message      consumed-continuation-error-message)
  (continuation consumed-continuation-error-continuation))

(define (make-consumed-continuation-error message #!optional (cont #f))
  (if (not (string? message))
      (error "make-consumed-continuation-error: expected string" message))
  (%make-consumed-continuation-error message cont))

;;;----------------------------------------------------------------------------
;;; Metacontinuation Frames & Native Per-Thread Control State

(define-type %mc-frame
  id: 8B1F3A70-9C24-4D6B-A5E1-226000000002
  constructor: %make-mc-frame-9
  predicate: %mc-frame?
  (kind        %mc-frame-kind)     ;; 'prompt or 'underflow
  (tag         %mc-frame-tag)      ;; prompt-tag (or #f for underflow)
  (handler     %mc-frame-handler     %mc-frame-handler-set!)
  (escape-k    %mc-frame-escape-k    %mc-frame-escape-k-set!)
  (marks       %mc-frame-marks)
  (barriers    %mc-frame-barriers)
  (handlers    %mc-frame-handlers)
  (eh-scope    %mc-frame-eh-scope    %mc-frame-eh-scope-set!)
  (unwind-hook %mc-frame-unwind-hook %mc-frame-unwind-hook-set!))

(define (%make-mc-frame kind tag handler escape-k marks barriers handlers
                        #!optional (eh-scope #f) (unwind-hook #f))
  (%make-mc-frame-9 kind tag handler escape-k marks barriers handlers eh-scope unwind-hook))

(define-type %tc-state
  id: 8B1F3A70-9C24-4D6B-A5E1-226000000004
  constructor: %make-tc-state
  predicate: %tc-state?
  (mc            %tc-mc            %tc-mc-set!)
  (marks         %tc-marks         %tc-marks-set!)
  (barriers      %tc-barriers      %tc-barriers-set!)
  (handlers      %tc-handlers      %tc-handlers-set!)
  (rewind-escape %tc-rewind-escape %tc-rewind-escape-set!)
  (rewind-frame  %tc-rewind-frame  %tc-rewind-frame-set!)
  (eh-outer-denv %tc-eh-outer-denv %tc-eh-outer-denv-set!)
  (eh-outer-proc %tc-eh-outer-proc %tc-eh-outer-proc-set!)
  (eh-tramp-denv %tc-eh-tramp-denv %tc-eh-tramp-denv-set!)
  (eh-tramp-proc %tc-eh-tramp-proc %tc-eh-tramp-proc-set!)
  (pctx-eh       %tc-pctx-eh       %tc-pctx-eh-set!)
  (pctx-dw       %tc-pctx-dw       %tc-pctx-dw-set!))

(define (%st-mc st)                    (##unchecked-structure-ref st 1 #f #f))
(define (%st-mc-set! st v)             (##unchecked-structure-set! st v 1 #f #f))
(define (%st-marks st)                 (##unchecked-structure-ref st 2 #f #f))
(define (%st-marks-set! st v)          (##unchecked-structure-set! st v 2 #f #f))
(define (%st-barriers st)              (##unchecked-structure-ref st 3 #f #f))
(define (%st-barriers-set! st v)       (##unchecked-structure-set! st v 3 #f #f))
(define (%st-handlers st)              (##unchecked-structure-ref st 4 #f #f))
(define (%st-handlers-set! st v)       (##unchecked-structure-set! st v 4 #f #f))
(define (%st-eh-outer-denv st)         (##unchecked-structure-ref st 7 #f #f))
(define (%st-eh-outer-denv-set! st v)  (##unchecked-structure-set! st v 7 #f #f))
(define (%st-eh-outer-proc st)         (##unchecked-structure-ref st 8 #f #f))
(define (%st-eh-outer-proc-set! st v)  (##unchecked-structure-set! st v 8 #f #f))
(define (%st-eh-tramp-denv st)         (##unchecked-structure-ref st 9 #f #f))
(define (%st-eh-tramp-denv-set! st v)  (##unchecked-structure-set! st v 9 #f #f))
(define (%st-eh-tramp-proc st)         (##unchecked-structure-ref st 10 #f #f))
(define (%st-eh-tramp-proc-set! st v)  (##unchecked-structure-set! st v 10 #f #f))
(define (%st-pctx-eh st)               (##unchecked-structure-ref st 11 #f #f))
(define (%st-pctx-eh-set! st v)        (##unchecked-structure-set! st v 11 #f #f))
(define (%st-pctx-dw st)               (##unchecked-structure-ref st 12 #f #f))
(define (%st-pctx-dw-set! st v)        (##unchecked-structure-set! st v 12 #f #f))

(define (%pf-kind pf)                  (##unchecked-structure-ref pf 1 #f #f))
(define (%pf-tag pf)                   (##unchecked-structure-ref pf 2 #f #f))
(define (%pf-handler pf)               (##unchecked-structure-ref pf 3 #f #f))
(define (%pf-handler-set! pf v)        (##unchecked-structure-set! pf v 3 #f #f))
(define (%pf-escape-k pf)              (##unchecked-structure-ref pf 4 #f #f))
(define (%pf-escape-k-set! pf v)       (##unchecked-structure-set! pf v 4 #f #f))
(define (%pf-marks pf)                 (##unchecked-structure-ref pf 5 #f #f))
(define (%pf-barriers pf)              (##unchecked-structure-ref pf 6 #f #f))
(define (%pf-handlers pf)              (##unchecked-structure-ref pf 7 #f #f))
(define (%pf-eh-scope pf)              (##unchecked-structure-ref pf 8 #f #f))
(define (%pf-eh-scope-set! pf v)       (##unchecked-structure-set! pf v 8 #f #f))
(define (%pf-unwind-hook pf)           (##unchecked-structure-ref pf 9 #f #f))
(define (%pf-unwind-hook-set! pf v)    (##unchecked-structure-set! pf v 9 #f #f))

(define (%tc-current)
  (let ((st (macro-thread-control-state (macro-current-thread))))
    (if st
        st
        (let ((fresh (%make-tc-state '() '() '() '() #f #f #f #f #f #f #f #f)))
          (macro-thread-control-state-set! (macro-current-thread) fresh)
          fresh))))

(define (%mc-same-dynwind? cont)
  (eq? (macro-denv-dynwind (macro-thread-denv (macro-current-thread)))
       (macro-denv-dynwind (##continuation-denv cont))))

;;;----------------------------------------------------------------------------
;;; Continuation Mark Sets

(define-type continuation-mark-set
  id: 8B1F3A70-9C24-4D6B-A5E1-226000000003
  constructor: %make-mark-set-2
  predicate: continuation-mark-set?
  (frames  %mark-set-frames)
  (prompts %mark-set-prompts))

(define (%make-mark-set frames #!optional (prompts '()))
  (%make-mark-set-2 frames prompts))

;;;----------------------------------------------------------------------------
;;; Lock-Free One-Shot & Multi-Shot Continuation Cell

(define-type %one-shot-cell
  id: 8B1F3A70-9C24-4D6B-A5E1-226000000005
  constructor: %make-one-shot-cell-9
  predicate: %one-shot-cell?
  (state      %osc-state)       ;; slot 1: atomic fixnum 0=LIVE, 1=CONSUMED, 2=MULTISHOT_COW
  (kind       %osc-kind)        ;; slot 2: 'composable, 'noncomp, or 'raw
  (sub-k      %osc-sub-k)       ;; slot 3: native Gambit continuation
  (prefix     %osc-prefix)      ;; slot 4: captured mc prefix
  (marks      %osc-marks)       ;; slot 5: captured continuation marks
  (barriers   %osc-barriers)    ;; slot 6: captured barriers
  (handlers   %osc-handlers)    ;; slot 7: captured effect handlers
  (tag        %osc-tag)         ;; slot 8: target prompt tag (for 'noncomp)
  (denv-delta %osc-denv-delta)) ;; slot 9: #f or #(local-delta in-delta out-delta prefix-deltas)

(define (%make-one-shot-cell state kind sub-k prefix marks barriers handlers tag
                             #!optional (denv-delta #f))
  (%make-one-shot-cell-9 state kind sub-k prefix marks barriers handlers tag denv-delta))

(define (%osc-cas-state! cell expected desired)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___RESULT = ___CAST(___SCMOBJ,
       ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, &___f[1]),
                          ___CAST(___WORD, ___ARG2),
                          ___CAST(___WORD, ___ARG3), 4));"
    cell expected desired)
   (let ((prev (##unchecked-structure-ref cell 1 #f #f)))
     (if (fx= prev expected)
         (##unchecked-structure-set! cell desired 1 #f #f))
     prev)))

(define (%osc-load-state cell)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___RESULT = ___CAST(___SCMOBJ,
       __atomic_load_n(&___f[1], __ATOMIC_ACQUIRE));"
    cell)
   (##unchecked-structure-ref cell 1 #f #f)))

(define (%osc-load-state-seq cell)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     __atomic_thread_fence(__ATOMIC_SEQ_CST);
     ___RESULT = ___CAST(___SCMOBJ,
       __atomic_load_n(&___f[1], __ATOMIC_ACQUIRE));"
    cell)
   (##unchecked-structure-ref cell 1 #f #f)))

(define (%osc-load-prefix-acq cell)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___RESULT = ___CAST(___SCMOBJ,
       __atomic_load_n(&___f[4], __ATOMIC_ACQUIRE));"
    cell)
   (##unchecked-structure-ref cell 4 #f #f)))

(define (%osc-load-marks-acq cell)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___RESULT = ___CAST(___SCMOBJ,
       __atomic_load_n(&___f[5], __ATOMIC_ACQUIRE));"
    cell)
   (##unchecked-structure-ref cell 5 #f #f)))

(define (%osc-kind-fast c)      (##unchecked-structure-ref c 2 #f #f))
(define (%osc-sub-k-fast c)     (##unchecked-structure-ref c 3 #f #f))
(define (%osc-sub-k-set! c v)   (##unchecked-structure-set! c v 3 #f #f))
(define (%osc-prefix-fast c)    (##unchecked-structure-ref c 4 #f #f))
(define (%osc-prefix-set! c v)  (##unchecked-structure-set! c v 4 #f #f))
(define (%osc-marks-fast c)     (##unchecked-structure-ref c 5 #f #f))
(define (%osc-marks-set! c v)   (##unchecked-structure-set! c v 5 #f #f))
(define (%osc-barriers-fast c)  (##unchecked-structure-ref c 6 #f #f))
(define (%osc-barriers-set! c v)(##unchecked-structure-set! c v 6 #f #f))
(define (%osc-handlers-fast c)  (##unchecked-structure-ref c 7 #f #f))
(define (%osc-handlers-set! c v)(##unchecked-structure-set! c v 7 #f #f))
(define (%osc-tag-fast c)       (##unchecked-structure-ref c 8 #f #f))
(define (%osc-denv-delta-fast c) (##unchecked-structure-ref c 9 #f #f))
(define (%osc-denv-delta-set! c v) (##unchecked-structure-set! c v 9 #f #f))

;; Clear captured continuation/frame/mark/handler/denv-delta heap references
;; from an exclusively consumed one-shot cell with SATB-safe atomic release
;; stores so retaining the consumed closure cannot pin stack frames, marks, or
;; parameter values, and concurrent readers observe DRF-0 torn-free snapshots.
;; Keep the immutable `barriers` token list intact so concurrent pre-CAS
;; barrier checks remain lock-free and data-race-free.
(define (%osc-clear-consumed! c)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[3], ___FAL);
       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[4], ___NUL);
       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[5], ___NUL);
       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[7], ___NUL);
       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[9], ___FAL);
     }
     __atomic_store_n(&___f[3], ___CAST(___WORD, ___FAL), __ATOMIC_RELEASE);
     __atomic_store_n(&___f[4], ___CAST(___WORD, ___NUL), __ATOMIC_RELEASE);
     __atomic_store_n(&___f[5], ___CAST(___WORD, ___NUL), __ATOMIC_RELEASE);
     __atomic_store_n(&___f[7], ___CAST(___WORD, ___NUL), __ATOMIC_RELEASE);
     __atomic_store_n(&___f[9], ___CAST(___WORD, ___FAL), __ATOMIC_RELEASE);
     ___RESULT = ___VOID;"
    c)
   (begin
     (%osc-sub-k-set! c #f)
     (%osc-prefix-set! c '())
     (%osc-marks-set! c '())
     (%osc-handlers-set! c '())
     (%osc-denv-delta-set! c #f))))

;;;----------------------------------------------------------------------------
;;; Delimited Dynamic Environment Relativization & Rebasing

;; Compute relative dynamic-environment delta from `prompt-denv` to `cap-denv`.
;; Parameterizations (`parameterize`, `current-input-port`, `current-output-port`)
;; installed outside the delimiting prompt are excluded; bindings installed
;; inside the prompt are captured as a minimal delta. Zero-allocation fast path
;; returns `#f` whenever `local`, `input-port`, and `output-port` match `prompt-denv`.
(define (%mc-denv-relativize cap-denv prompt-denv)
  (if (or (not cap-denv) (not prompt-denv) (eq? cap-denv prompt-denv))
      #f
      (let* ((cap-local (macro-denv-local cap-denv))
             (prompt-local (macro-denv-local prompt-denv))
             (cap-in (macro-denv-input-port cap-denv))
             (prompt-in (macro-denv-input-port prompt-denv))
             (cap-out (macro-denv-output-port cap-denv))
             (prompt-out (macro-denv-output-port prompt-denv)))
        (if (and (eq? cap-local prompt-local)
                 (eq? cap-in prompt-in)
                 (eq? cap-out prompt-out))
            #f
            (let ((local-delta
                   (if (eq? cap-local prompt-local)
                       '()
                       (let loop ((xs (##env-flatten cap-local '())) (acc '()))
                         (if (null? xs)
                             acc
                             (let* ((pv (car xs))
                                    (p-entry (##env-lookup prompt-local (car pv))))
                               (loop (cdr xs)
                                     (if (eq? pv p-entry) acc (cons pv acc))))))))
                  (in-delta (if (eq? cap-in prompt-in) %ABSENT cap-in))
                  (out-delta (if (eq? cap-out prompt-out) %ABSENT cap-out)))
              (if (and (null? local-delta)
                       (eq? in-delta %ABSENT)
                       (eq? out-delta %ABSENT))
                  #f
                  (##vector local-delta in-delta out-delta #f)))))))

;; Compute relativized denv deltas for inner prompt frames in `prefix` relative
;; to `prompt-denv`. Returns `#f` with zero extra work if no inner prompt frame
;; has a non-empty delta relative to `prompt-denv`.
(define (%mc-relativize-prefix-denv prefix prompt-denv)
  (if (or (null? prefix) (not prompt-denv))
      #f
      (let loop ((fs prefix) (acc '()) (any? #f))
        (if (null? fs)
            (if any? (reverse acc) #f)
            (let* ((f (car fs))
                   (ek (if (eq? (%pf-kind f) 'unwind-guard) #f (%pf-escape-k f)))
                   (d (if (and ek (##continuation? ek))
                          (%mc-denv-relativize (##continuation-denv ek) prompt-denv)
                          #f)))
              (loop (cdr fs) (cons d acc) (or any? (if d #t #f))))))))

;; Pack `sub-delta` and optional `prefix-deltas` into a single `denv-delta` slot.
(define (%mc-pack-denv-delta sub-delta prefix-deltas)
  (cond
    ((not prefix-deltas) sub-delta)
    (sub-delta
     (##vector (##vector-ref sub-delta 0)
               (##vector-ref sub-delta 1)
               (##vector-ref sub-delta 2)
               prefix-deltas))
    (else
     (##vector '() %ABSENT %ABSENT prefix-deltas))))

;; Rebase a captured continuation `sub-k` onto `base-denv` plus any prompt-local
;; `denv-delta`. Zero-allocation O(1) fast path when no delta exists and `sub-k`'s
;; `local` / ports already match `base-denv`.
(define (%mc-rebase-cont-denv sub-k denv-delta base-denv)
  (if (or (not base-denv) (not (##continuation? sub-k)))
      sub-k
      (let* ((sub-denv (##continuation-denv sub-k))
             (base-local (macro-denv-local base-denv))
             (base-in (macro-denv-input-port base-denv))
             (base-out (macro-denv-output-port base-denv))
             (local-delta (if denv-delta (##vector-ref denv-delta 0) '()))
             (in-delta (if denv-delta (##vector-ref denv-delta 1) %ABSENT))
             (out-delta (if denv-delta (##vector-ref denv-delta 2) %ABSENT)))
        (if (and (null? local-delta)
                 (eq? in-delta %ABSENT)
                 (eq? out-delta %ABSENT)
                 (eq? (macro-denv-local sub-denv) base-local)
                 (eq? (macro-denv-input-port sub-denv) base-in)
                 (eq? (macro-denv-output-port sub-denv) base-out))
            sub-k
            (let* ((new-local
                    (let loop ((ds local-delta) (env base-local))
                      (if (null? ds)
                          env
                          (loop (cdr ds) (##env-insert env (car ds))))))
                   (new-in (if (eq? in-delta %ABSENT) base-in in-delta))
                   (new-out (if (eq? out-delta %ABSENT) base-out out-delta))
                   (new-denv
                    (macro-make-denv
                     new-local
                     (macro-denv-dynwind sub-denv)
                     (macro-denv-interrupt-mask base-denv)
                     (macro-denv-debugging-settings base-denv)
                     (macro-denv-exception-handler sub-denv)
                     new-in
                     new-out
                     (macro-denv-repl-context base-denv))))
              (##make-continuation (##continuation-frame sub-k) new-denv))))))

;; Rebase the `escape-k` denv of freshly-cloned frames in `rprefix` onto
;; `base-denv` using optional `prefix-deltas` (from `denv-delta` slot 3).
(define (%mc-rebase-prefix-denv! rprefix denv-delta base-denv)
  (if (and (pair? rprefix) base-denv)
      (let ((pdeltas (and denv-delta (##vector-ref denv-delta 3))))
        (let loop ((fs rprefix) (ds pdeltas))
          (if (pair? fs)
              (let ((f (car fs))
                    (d (if (pair? ds) (car ds) #f)))
                (if (not (eq? (%pf-kind f) 'unwind-guard))
                    (let ((ek (%pf-escape-k f)))
                      (if (and ek (##continuation? ek))
                          (let ((rek (%mc-rebase-cont-denv ek d base-denv)))
                            (if (not (eq? rek ek))
                                (%pf-escape-k-set! f rek))))))
                (loop (cdr fs) (if (pair? ds) (cdr ds) #f)))))))
  rprefix)

;; Convenience helpers for `(gambit effect)` continuations that retain their
;; capture-time `orig-pframe`: compute the prompt-local delta lazily and rebase
;; `sub-k` and freshly-cloned `rprefix` onto `base-denv`.
(define (%mc-rebase-cont-denv-from-pframe sub-k orig-pframe base-denv)
  (let* ((ek (and orig-pframe (%pf-escape-k orig-pframe)))
         (prompt-denv (and ek (##continuation-denv ek))))
    (if (not prompt-denv)
        sub-k
        (let ((delta (%mc-denv-relativize (##continuation-denv sub-k) prompt-denv)))
          (%mc-rebase-cont-denv sub-k delta base-denv)))))

(define (%mc-rebase-prefix-denv-from-pframe! rprefix orig-pframe base-denv)
  (if (and (pair? rprefix) orig-pframe base-denv)
      (let* ((ek (%pf-escape-k orig-pframe))
             (prompt-denv (and ek (##continuation-denv ek))))
        (if prompt-denv
            (let loop ((fs rprefix))
              (if (pair? fs)
                  (let ((f (car fs)))
                    (if (not (eq? (%pf-kind f) 'unwind-guard))
                        (let ((fek (%pf-escape-k f)))
                          (if (and fek (##continuation? fek))
                              (let* ((d (%mc-denv-relativize (##continuation-denv fek) prompt-denv))
                                     (rfek (%mc-rebase-cont-denv fek d base-denv)))
                                (if (not (eq? rfek fek))
                                    (%pf-escape-k-set! f rfek))))))
                    (loop (cdr fs))))))))
  rprefix)

;;;----------------------------------------------------------------------------
;;; Metacontinuation Frame Freezing & SATB-Safe One-Shot Direct Return

(define (%freeze-mc-frame! f)
  (let ((h (%pf-handler f)))
    (cond
      ((not h)
       (%pf-handler-set! f #t))
      ((eq? h %DEFAULT-PROMPT-HANDLER)
       (%pf-handler-set! f %FROZEN-DEFAULT-PROMPT-HANDLER)))))

(define (%freeze-mc-prefix! prefix)
  (let loop ((fs prefix))
    (if (pair? fs)
        (begin
          (%freeze-mc-frame! (car fs))
          (loop (cdr fs)))))
  prefix)

(define (%mc-try-reclaim-return! pframe ek val)
  (##declare (not inline) (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "___SCMOBJ ___pf = ___ARG1;
     ___SCMOBJ ___cont = ___ARG2;
     ___SCMOBJ ___val = ___ARG3;
     if (___TESTTYPE(___cont, ___tCONTINUATION)) {
       ___SCMOBJ ___thr    = ___CURRENTTHREAD;
       ___SCMOBJ ___cur_d  = ___THREAD_DENV_FIELD(___thr);
       ___SCMOBJ ___cont_d = ___CONTINUATION_DENV_FIELD(___cont);
       if (___cur_d == ___cont_d ||
           (___VECTORREF(___cur_d, ___FIX(1L)) == ___VECTORREF(___cont_d, ___FIX(1L)) &&
            ___VECTORREF(___cur_d, ___FIX(0L)) == ___VECTORREF(___cont_d, ___FIX(0L)) &&
            ___VECTORREF(___cur_d, ___FIX(2L)) == ___VECTORREF(___cont_d, ___FIX(2L)))) {
         ___WORD *___pf_f = ___BODY_AS(___pf, ___tSTRUCTURE);
         if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
           ___GC_WRITE_BARRIER(___ps, ___pf, &___pf_f[4], ___FAL);
         }
         ___WORD_STORE_RELAXED(&___pf_f[4], ___FAL);
         ___WORD ___ra;
         ___WORD *___new_fp;
         if (___EXT(___try_return_oneshot_fiber_cont)(___ps, ___cont, &___ra, &___new_fp)) {
           if (___cur_d != ___cont_d) {
             ___GC_WRITE_BARRIER(___ps, ___thr, &___THREAD_DENV_FIELD(___thr), ___cont_d);
             ___WORD_STORE_RELAXED(&___THREAD_DENV_FIELD(___thr), ___cont_d);
           }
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
         ___GC_WRITE_BARRIER(___ps, ___pf, &___pf_f[4], ___cont);
         ___WORD_STORE_RELAXED(&___pf_f[4], ___cont);
       }
     }
     ___RESULT = ___FAL;"
    pframe ek val)
   #f))

(define (%return-oneshot-same-dynwind! cont val)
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
               if (___cur_d != ___cont_d) {
                 ___GC_WRITE_BARRIER(___ps, ___thr, &___THREAD_DENV_FIELD(___thr), ___cont_d);
                 ___WORD_STORE_RELAXED(&___THREAD_DENV_FIELD(___thr), ___cont_d);
               }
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
