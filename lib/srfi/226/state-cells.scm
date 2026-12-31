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
  constructor: %make-one-shot-cell-5
  predicate: %one-shot-cell?
  (state %osc-state) ;; slot 1: atomic fixnum 0=LIVE, 1=CONSUMED, 2=MULTISHOT_COW
  (kind  %osc-kind)  ;; slot 2: 'composable, 'noncomp, or 'raw
  (sub-k %osc-sub-k) ;; slot 3: native Gambit continuation
  (tag   %osc-tag)   ;; slot 4: target prompt tag (for 'noncomp) or #f
  (ext   %osc-ext))  ;; slot 5: #f on fast path, or #(prefix marks barriers handlers denv-delta)

(define (%make-one-shot-cell-9 state kind sub-k prefix marks barriers handlers tag denv-delta)
  (if (and (null? prefix) (null? marks) (null? barriers) (null? handlers) (not denv-delta))
      (%make-one-shot-cell-5 state kind sub-k tag #f)
      (%make-one-shot-cell-5 state kind sub-k tag
                             (##vector prefix marks barriers handlers denv-delta))))

(define (%make-one-shot-cell state kind sub-k prefix marks barriers handlers tag
                             #!optional (denv-delta #f))
  (%make-one-shot-cell-9 state kind sub-k prefix marks barriers handlers tag denv-delta))

(define %osc-has-kernel-atomics?
  (##not (##unbound? (##global-var-ref (##make-global-var '##atomic-box-ref)))))

;; Unified dual-mode (C-compiled, interpreted SMP, mixed-mode, and JS target)
;; lock-free hardware CAS + C11 DRF-0 acquire/release + Yuasa SATB-safe slot
;; operations on `%one-shot-cell`. Both `___srfi226_cas_word(&___f[1], ...)` and
;; `(##unchecked-structure-cas! cell desired expected 1 #f #f)` execute hardware
;; `___COMPARE_AND_SWAP_WORD` on the exact same structure word, preventing
;; double-resume races even across mixed compiled and interpreted SMP callers.
(define (%osc-cas-state! cell expected desired)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___RESULT = ___CAST(___SCMOBJ,
       ___srfi226_cas_word(___CAST(___VOLATILE ___WORD*, &___f[1]),
                           ___CAST(___WORD, ___ARG2),
                           ___CAST(___WORD, ___ARG3)));"
    cell expected desired)
   (##unchecked-structure-cas! cell desired expected 1 #f #f)))

(define (%osc-load-state cell)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___RESULT = ___CAST(___SCMOBJ,
       __atomic_load_n(&___f[1], __ATOMIC_ACQUIRE));"
    cell)
   (if %osc-has-kernel-atomics?
       (##atomic-box-ref cell 1)
       (##unchecked-structure-ref cell 1 #f #f))))

(define (%osc-load-state-seq cell)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     __atomic_thread_fence(__ATOMIC_SEQ_CST);
     ___RESULT = ___CAST(___SCMOBJ,
       __atomic_load_n(&___f[1], __ATOMIC_ACQUIRE));"
    cell)
   (if %osc-has-kernel-atomics?
       (##atomic-box-ref cell 4)
       (##unchecked-structure-ref cell 1 #f #f))))

(define (%osc-load-prefix-acq cell)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___ext = __atomic_load_n(&___f[5], __ATOMIC_ACQUIRE);
     if (___ext == ___FAL) {
       ___RESULT = ___NUL;
     } else {
       ___WORD *___ev = ___BODY_AS(___ext, ___tVECTOR);
       ___RESULT = ___CAST(___SCMOBJ, __atomic_load_n(&___ev[0], __ATOMIC_ACQUIRE));
     }"
    cell)
   (let ((ext (##unchecked-structure-cas! cell %ABSENT %ABSENT 5 #f #f)))
     (if ext (##vector-cas! ext %ABSENT %ABSENT 0) '()))))

(define (%osc-load-marks-acq cell)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___ext = __atomic_load_n(&___f[5], __ATOMIC_ACQUIRE);
     if (___ext == ___FAL) {
       ___RESULT = ___NUL;
     } else {
       ___WORD *___ev = ___BODY_AS(___ext, ___tVECTOR);
       ___RESULT = ___CAST(___SCMOBJ, __atomic_load_n(&___ev[1], __ATOMIC_ACQUIRE));
     }"
    cell)
   (let ((ext (##unchecked-structure-cas! cell %ABSENT %ABSENT 5 #f #f)))
     (if ext (##vector-cas! ext %ABSENT %ABSENT 1) '()))))

;; Clear captured continuation/frame/mark/handler/denv-delta heap references
;; from an exclusively consumed one-shot cell with SATB-safe atomic release
;; stores so retaining the consumed closure cannot pin stack frames, marks, or
;; parameter values, and concurrent readers observe DRF-0 torn-free snapshots.
;; Fast path (`ext == #f`) executes a single release store clearing `sub-k`.
;; Keep the immutable `barriers` token list intact inside `ext[2]` so
;; concurrent pre-CAS barrier checks remain lock-free and data-race-free.
(define (%osc-clear-consumed! c)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___ext = ___f[5];
     if (___EXPECT_FALSE(___SRFI226_SATB_ACTIVE(___ps))) {
       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[3], ___FAL);
       if (___ext != ___FAL) {
         ___WORD *___ev = ___BODY_AS(___ext, ___tVECTOR);
         if (___ev[0] != ___CAST(___WORD, ___NUL)) ___GC_WRITE_BARRIER(___ps, ___ext, &___ev[0], ___NUL);
         if (___ev[1] != ___CAST(___WORD, ___NUL)) ___GC_WRITE_BARRIER(___ps, ___ext, &___ev[1], ___NUL);
         if (___ev[3] != ___CAST(___WORD, ___NUL)) ___GC_WRITE_BARRIER(___ps, ___ext, &___ev[3], ___NUL);
         if (___ev[4] != ___CAST(___WORD, ___FAL)) ___GC_WRITE_BARRIER(___ps, ___ext, &___ev[4], ___FAL);
       }
     }
     __atomic_store_n(&___f[3], ___CAST(___WORD, ___FAL), __ATOMIC_RELEASE);
     if (___EXPECT_FALSE(___ext != ___FAL)) {
       ___WORD *___ev = ___BODY_AS(___ext, ___tVECTOR);
       if (___ev[0] != ___CAST(___WORD, ___NUL))
         __atomic_store_n(&___ev[0], ___CAST(___WORD, ___NUL), __ATOMIC_RELEASE);
       if (___ev[1] != ___CAST(___WORD, ___NUL))
         __atomic_store_n(&___ev[1], ___CAST(___WORD, ___NUL), __ATOMIC_RELEASE);
       if (___ev[3] != ___CAST(___WORD, ___NUL))
         __atomic_store_n(&___ev[3], ___CAST(___WORD, ___NUL), __ATOMIC_RELEASE);
       if (___ev[4] != ___CAST(___WORD, ___FAL))
         __atomic_store_n(&___ev[4], ___CAST(___WORD, ___FAL), __ATOMIC_RELEASE);
     }
     ___RESULT = ___VOID;"
    c)
   (let ((f3 (%osc-sub-k-fast c))
         (ext (%osc-ext-fast c)))
     (##unchecked-structure-cas! c #f f3 3 #f #f)
     (if ext
         (let ((e0 (##vector-ref ext 0))
               (e1 (##vector-ref ext 1))
               (e3 (##vector-ref ext 3))
               (e4 (##vector-ref ext 4)))
           (if (not (null? e0)) (##vector-cas! ext '() e0 0))
           (if (not (null? e1)) (##vector-cas! ext '() e1 1))
           (if (not (null? e3)) (##vector-cas! ext '() e3 3))
           (if e4 (##vector-cas! ext #f e4 4))))
     (##void))))

;;;----------------------------------------------------------------------------
;;; Delimited Dynamic Environment Relativization & Rebasing

;; Compute relative dynamic-environment delta from `prompt-denv` to `cap-denv`.
;; Parameterizations (`parameterize`, `current-input-port`, `current-output-port`)
;; installed outside the delimiting prompt are excluded; bindings installed
;; inside the prompt are captured as a minimal delta. Zero-allocation fast path
;; returns `#f` whenever `local`, `input-port`, and `output-port` match `prompt-denv`.
(define (%mc-denv-relativize-slow cap-local prompt-local cap-in prompt-in cap-out prompt-out own-dw?)
  (declare (not inline))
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
             (eq? out-delta %ABSENT)
             (not own-dw?))
        #f
        (##vector local-delta in-delta out-delta #f own-dw?))))

(define (%mc-denv-relativize cap-denv prompt-denv)
  (%mc-denv-relativize-fast cap-denv prompt-denv))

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
               prefix-deltas
               (##vector-ref sub-delta 4)))
    (else
     (##vector '() %ABSENT %ABSENT prefix-deltas #f))))

;; Rebase a captured continuation `sub-k` onto `base-denv` plus any prompt-local
;; `denv-delta`. Zero-allocation O(1) fast path when no delta exists and `sub-k`'s
;; `local` / `dynwind` / ports already match `base-denv`.
(define (%mc-rebase-cont-denv-slow sub-k denv-delta base-denv)
  (declare (not inline))
  (let* ((sub-denv (##continuation-denv sub-k))
         (base-local (macro-denv-local base-denv))
         (base-in (macro-denv-input-port base-denv))
         (base-out (macro-denv-output-port base-denv))
         (local-delta (if denv-delta (##vector-ref denv-delta 0) '()))
         (in-delta (if denv-delta (##vector-ref denv-delta 1) %ABSENT))
         (out-delta (if denv-delta (##vector-ref denv-delta 2) %ABSENT))
         (own-dw? (and denv-delta (##vector-ref denv-delta 4)))
         (new-dw (if own-dw?
                     (macro-denv-dynwind sub-denv)
                     (macro-denv-dynwind base-denv))))
    (if (and (null? local-delta)
             (eq? in-delta %ABSENT)
             (eq? out-delta %ABSENT)
             (eq? (macro-denv-local sub-denv) base-local)
             (eq? (macro-denv-dynwind sub-denv) new-dw)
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
                 new-dw
                 (macro-denv-interrupt-mask base-denv)
                 (macro-denv-debugging-settings base-denv)
                 (macro-denv-exception-handler sub-denv)
                 new-in
                 new-out
                 (macro-denv-repl-context base-denv))))
          (##make-continuation (##continuation-frame sub-k) new-denv)))))

(define (%mc-rebase-cont-denv sub-k denv-delta base-denv)
  (%mc-rebase-cont-denv-fast sub-k denv-delta base-denv))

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
    (if (not h)
        (%pf-handler-set! f #t)
        (if (eq? h %DEFAULT-PROMPT-HANDLER)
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
           (___DENV_DYNWIND_FIELD(___cur_d) == ___DENV_DYNWIND_FIELD(___cont_d) &&
            ___DENV_INTERRUPT_MASK_FIELD(___cur_d) == ___DENV_INTERRUPT_MASK_FIELD(___cont_d))) {
         ___WORD *___pf_f = ___BODY_AS(___pf, ___tSTRUCTURE);
         if (___EXPECT_FALSE(___SRFI226_SATB_ACTIVE(___ps))) {
           ___GC_WRITE_BARRIER(___ps, ___pf, &___pf_f[4], ___FAL);
         }
         ___WORD_STORE_RELAXED(&___pf_f[4], ___FAL);
         ___WORD ___ra;
         ___WORD *___new_fp;
#ifdef ___SRFI226_HAS_ONESHOT_RECLAIM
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
#endif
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
               (___DENV_DYNWIND_FIELD(___cur_d) == ___DENV_DYNWIND_FIELD(___cont_d) &&
                ___DENV_INTERRUPT_MASK_FIELD(___cur_d) == ___DENV_INTERRUPT_MASK_FIELD(___cont_d))) {
             ___WORD ___ra;
             ___WORD *___new_fp;
#ifdef ___SRFI226_HAS_ONESHOT_RECLAIM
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
#endif
           }
         }
         ___RESULT = ___FAL;"
        cont val)
       (##void)
       (##continuation-return cont val))
   (##continuation-return cont val)))

;;;============================================================================
