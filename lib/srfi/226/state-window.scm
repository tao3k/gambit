;; Half-window hysteresis spill (`CAP=16`, `HALF=8`): materialize only the
;; bottom cold half `slots[0..7]` onto immutable `mc_tail`, shift the hot top
;; half `slots[8..15]` down to `slots[0..7]` with barrier-free raw word copies,
;; raw-clear `slots[8..15]` to `#f` (zero zombies), and set `win_sp = 8`.
(define (%mc-win-spill-half! st)
  (declare (not inline))
  (let ((slots (%st-win-slots st)))
    (let lp ((i 0) (tail (%st-mc-tail st)))
      (if (fx< i 8)
          (let* ((b (fx* i 9))
                 (k (##vector-ref slots b))
                 (fr (%make-mc-frame-9
                      k
                      (if (eq? k 'underflow) #f (##vector-ref slots (fx+ b 1)))
                      (##vector-ref slots (fx+ b 2))
                      (##vector-ref slots (fx+ b 3))
                      (##vector-ref slots (fx+ b 4))
                      (##vector-ref slots (fx+ b 5))
                      (##vector-ref slots (fx+ b 6))
                      (##vector-ref slots (fx+ b 7))
                      (##vector-ref slots (fx+ b 8)))))
            (lp (fx+ i 1) (cons fr tail)))
          (begin
            (%st-mc-tail-set! st tail)
            (macro-if-c-compiled
             (##c-code
              "___WORD *___tcf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
               ___SCMOBJ ___wv = ___tcf[13];
               ___WORD *___sb = ___BODY_AS(___wv, ___tVECTOR);
               for (int ___k = 0; ___k < 72; ___k++) {
                 ___srfi226_slot_store(___ps, ___wv, &___sb[___k], ___sb[___k + 72]);
                 ___srfi226_slot_store(___ps, ___wv, &___sb[___k + 72], ___FAL);
               }
               ___WORD_STORE_RELAXED(&___tcf[14], ___FIX(8));
               ___RESULT = ___VOID;"
              st)
             (begin
               (let slp ((k 0))
                 (if (fx< k 72)
                     (begin
                       (##vector-set! slots k (##vector-ref slots (fx+ k 72)))
                       (##vector-set! slots (fx+ k 72) #f)
                       (slp (fx+ k 1)))))
               (%st-win-sp-set! st 8))))))))

;; Cold-path helper invoked before pushing onto `win-slots` only when either
;; `mark-sp > 0` (enforce Invariant I-STOP) or `win-sp >= 16` (half-window spill).
;; Keeping this single cold call keeps `%mc-win-push-prompt!` compact & inlinable.
(define (%mc-win-prepare-push! st)
  (declare (not inline))
  (if (fx> (%st-mark-sp st) 0)
      (%tc-freeze-marks! st))
  (if (fx>= (%st-win-sp st) 16)
      (%mc-win-spill-half! st)))

;; Barrier-free, zero-allocation prompt frame push onto the mounted shadow
;; window. Copies current `(marks, barriers, handlers)` directly from `st`.
(define (%mc-win-push-prompt! st kind tag handler ek eh-scope)
  (macro-if-c-compiled
   (if (##c-code
        "___WORD *___tcf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
         ___WORD ___sp = ___INT(___tcf[14]);
         if (___EXPECT_FALSE(___tcf[17] != ___FIX(0) || ___sp >= 16)) {
           ___RESULT = ___TRU;
         } else {
           ___SCMOBJ ___wv = ___tcf[13];
           ___WORD *___sb = ___BODY_AS(___wv, ___tVECTOR) + (___sp * 9);
           ___srfi226_slot_store(___ps, ___wv, &___sb[0], ___ARG2);
           ___srfi226_slot_store(___ps, ___wv, &___sb[1], ___ARG3);
           ___srfi226_slot_store(___ps, ___wv, &___sb[2], ___ARG4);
           ___srfi226_slot_store(___ps, ___wv, &___sb[3], ___ARG5);
           ___srfi226_slot_store(___ps, ___wv, &___sb[4], ___tcf[2]);
           ___srfi226_slot_store(___ps, ___wv, &___sb[5], ___tcf[3]);
           ___srfi226_slot_store(___ps, ___wv, &___sb[6], ___tcf[4]);
           ___srfi226_slot_store(___ps, ___wv, &___sb[7], ___ARG6);
           ___srfi226_slot_store(___ps, ___wv, &___sb[8], ___FAL);
           ___WORD_STORE_RELAXED(&___tcf[14], ___FIX(___sp + 1));
           ___RESULT = ___FAL;
         }"
        st kind tag handler ek eh-scope)
       (begin
         (%mc-win-prepare-push! st)
         (%mc-win-push-prompt! st kind tag handler ek eh-scope)))
   (begin
     (if (or (fx> (%st-mark-sp st) 0) (fx>= (%st-win-sp st) 16))
         (%mc-win-prepare-push! st))
     (let* ((sp (%st-win-sp st))
            (slots (%st-win-slots st))
            (b (fx* sp 9)))
       (##vector-set! slots b kind)
       (##vector-set! slots (fx+ b 1) tag)
       (##vector-set! slots (fx+ b 2) handler)
       (##vector-set! slots (fx+ b 3) ek)
       (##vector-set! slots (fx+ b 4) (%st-mark-tail st))
       (##vector-set! slots (fx+ b 5) (%st-barriers st))
       (##vector-set! slots (fx+ b 6) (%st-handlers st))
       (##vector-set! slots (fx+ b 7) eh-scope)
       (##vector-set! slots (fx+ b 8) #f)
       (%st-win-sp-set! st (fx+ sp 1))))))

;; Barrier-free, zero-allocation top-level unwind-guard push for
;; `with-continuation-mark` / `call-with-continuation-barrier`.
(define (%mc-win-push-guard! st kind entry-dw saved-barriers tramp)
  (macro-if-c-compiled
   (if (##c-code
        "___WORD *___tcf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
         ___WORD ___sp = ___INT(___tcf[14]);
         if (___EXPECT_FALSE(___tcf[17] != ___FIX(0) || ___sp >= 16)) {
           ___RESULT = ___TRU;
         } else {
           ___SCMOBJ ___wv = ___tcf[13];
           ___WORD *___sb = ___BODY_AS(___wv, ___tVECTOR) + (___sp * 9);
           ___srfi226_slot_store(___ps, ___wv, &___sb[0], ___ARG2);
           ___srfi226_slot_store(___ps, ___wv, &___sb[1], ___ARG3);
           ___srfi226_slot_store(___ps, ___wv, &___sb[2], ___TRU);
           ___srfi226_slot_store(___ps, ___wv, &___sb[3], ___FAL);
           ___srfi226_slot_store(___ps, ___wv, &___sb[4], ___tcf[2]);
           ___srfi226_slot_store(___ps, ___wv, &___sb[5], ___ARG4);
           ___srfi226_slot_store(___ps, ___wv, &___sb[6], ___tcf[4]);
           ___srfi226_slot_store(___ps, ___wv, &___sb[7], ___ARG5);
           ___srfi226_slot_store(___ps, ___wv, &___sb[8], ___FAL);
           ___WORD_STORE_RELAXED(&___tcf[14], ___FIX(___sp + 1));
           ___RESULT = ___FAL;
         }"
        st kind entry-dw saved-barriers tramp)
       (begin
         (%mc-win-prepare-push! st)
         (%mc-win-push-guard! st kind entry-dw saved-barriers tramp)))
   (begin
     (if (or (fx> (%st-mark-sp st) 0) (fx>= (%st-win-sp st) 16))
         (%mc-win-prepare-push! st))
     (let* ((sp (%st-win-sp st))
            (slots (%st-win-slots st))
            (b (fx* sp 9)))
       (##vector-set! slots b kind)
       (##vector-set! slots (fx+ b 1) entry-dw)
       (##vector-set! slots (fx+ b 2) #t)
       (##vector-set! slots (fx+ b 3) #f)
       (##vector-set! slots (fx+ b 4) (%st-mark-tail st))
       (##vector-set! slots (fx+ b 5) saved-barriers)
       (##vector-set! slots (fx+ b 6) (%st-handlers st))
       (##vector-set! slots (fx+ b 7) tramp)
       (##vector-set! slots (fx+ b 8) #f)
       (%st-win-sp-set! st (fx+ sp 1))))))

;; Barrier-free pop of a top-level unwind-guard from the shadow window;
;; returns `#t` if popped cleanly from top of window, `#f` if the window
;; was frozen/migrated into `mc_tail`.
(define (%mc-win-pop-top-guard! st kind entry-dw tramp)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___tcf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___sp = ___INT(___tcf[14]);
     if (___sp > 0) {
       ___WORD *___sb = ___BODY_AS(___tcf[13], ___tVECTOR) + ((___sp - 1) * 9);
       if (___sb[0] == ___ARG2 && ___sb[1] == ___ARG3 && ___sb[3] == ___FAL && ___sb[7] == ___ARG4) {
         ___WORD_STORE_RELAXED(&___tcf[14], ___FIX(___sp - 1));
         ___WORD_STORE_RELAXED(&___sb[0], ___FAL);
         ___WORD_STORE_RELAXED(&___sb[1], ___FAL);
         ___WORD_STORE_RELAXED(&___sb[2], ___FAL);
         ___WORD_STORE_RELAXED(&___sb[3], ___FAL);
         ___WORD_STORE_RELAXED(&___sb[4], ___FAL);
         ___WORD_STORE_RELAXED(&___sb[5], ___FAL);
         ___WORD_STORE_RELAXED(&___sb[6], ___FAL);
         ___WORD_STORE_RELAXED(&___sb[7], ___FAL);
         ___WORD_STORE_RELAXED(&___sb[8], ___FAL);
         ___RESULT = ___TRU;
       } else {
         ___RESULT = ___FAL;
       }
     } else {
       ___RESULT = ___FAL;
     }"
    st kind entry-dw tramp)
   (let ((sp (%st-win-sp st)))
     (if (fx> sp 0)
         (let* ((slots (%st-win-slots st))
                (b (fx* (fx- sp 1) 9)))
           (if (and (eq? (##vector-ref slots b) kind)
                    (eq? (##vector-ref slots (fx+ b 1)) entry-dw)
                    (not (##vector-ref slots (fx+ b 3)))
                    (eq? (##vector-ref slots (fx+ b 7)) tramp))
               (begin
                 (%st-win-sp-set! st (fx- sp 1))
                 (let lp ((k 0))
                   (if (fx< k 9)
                       (begin (##vector-set! slots (fx+ b k) #f) (lp (fx+ k 1)))))
                 #t)
               #f))
         #f))))

;; Fused barrier-free shadow-window pop + in-place one-shot stack span reclaim
;; for `%mc-return1`: pops the top unfrozen frame (guaranteed unaliased because
;; every capture freezes/slices the window first), raw-clears all 9 slots to
;; `___FAL` (zero SATB barriers, zero zombies), restores `(marks, barriers,
;; handlers)`, and rewinds `escape-k` in-place with zero heap allocation.
;; Returns `ek` if fallback `##continuation-return` is needed, or `unwind-hook`
;; if the popped frame was an `'unwind-guard` (`ek == #f`).
(define (%mc-win-pop-or-return1! st val)
  (##declare (not inline))
  (macro-if-c-compiled
   (let ()
     (##declare (not interrupts-enabled))
     (##c-code
    "___SCMOBJ ___st = ___ARG1;
     ___SCMOBJ ___val = ___ARG2;
     ___WORD *___tcf = ___BODY_AS(___st, ___tSTRUCTURE);
     ___WORD ___sp = ___INT(___tcf[14]);
     ___WORD *___sb = ___BODY_AS(___tcf[13], ___tVECTOR) + ((___sp - 1) * 9);
     ___SCMOBJ ___tag = ___sb[1];
     ___SCMOBJ ___ek = ___sb[3];
     ___SCMOBJ ___m  = ___sb[4];
     ___SCMOBJ ___b  = ___sb[5];
     ___SCMOBJ ___h  = ___sb[6];
     ___SCMOBJ ___uh = ___sb[8];
     ___WORD_STORE_RELAXED(&___tcf[14], ___FIX(___sp - 1));
     ___WORD_STORE_RELAXED(&___sb[0], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[1], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[2], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[3], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[4], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[5], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[6], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[7], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[8], ___FAL);
     if (___ek == ___FAL) {
       ___RESULT = ___uh;
     } else {
       if (___EXPECT_FALSE(___tcf[5] != ___FAL)) {
         ___GC_WRITE_BARRIER(___ps, ___st, &___tcf[5], ___FAL);
         ___WORD_STORE_RELAXED(&___tcf[5], ___FAL);
       }
       if (___EXPECT_FALSE(___tcf[17] != ___FIX(0))) {
         ___WORD ___msp = ___INT(___tcf[17]);
         ___WORD *___msb = ___BODY_AS(___tcf[16], ___tVECTOR);
         ___WORD_STORE_RELAXED(&___tcf[17], ___FIX(0));
         for (___WORD ___mk = 0; ___mk < ___msp * 3; ___mk++)
           ___WORD_STORE_RELAXED(&___msb[___mk], ___FAL);
       }
       if (___EXPECT_FALSE(___tcf[2] != ___m)) {
         ___GC_WRITE_BARRIER(___ps, ___st, &___tcf[2], ___m);
         ___WORD_STORE_RELAXED(&___tcf[2], ___m);
       }
       if (___EXPECT_FALSE(___tcf[3] != ___b)) {
         ___GC_WRITE_BARRIER(___ps, ___st, &___tcf[3], ___b);
         ___WORD_STORE_RELAXED(&___tcf[3], ___b);
       }
       if (___EXPECT_FALSE(___tcf[4] != ___h)) {
         ___GC_WRITE_BARRIER(___ps, ___st, &___tcf[4], ___h);
         ___WORD_STORE_RELAXED(&___tcf[4], ___h);
       }
       if (___TESTTYPE(___ek, ___tCONTINUATION)) {
         ___SCMOBJ ___thr    = ___CURRENTTHREAD;
         ___SCMOBJ ___cur_d  = ___THREAD_DENV_FIELD(___thr);
         ___SCMOBJ ___cont_d = ___CONTINUATION_DENV_FIELD(___ek);
         if (___cur_d == ___cont_d ||
             (___DENV_DYNWIND_FIELD(___cur_d) == ___DENV_DYNWIND_FIELD(___cont_d) &&
              ___DENV_INTERRUPT_MASK_FIELD(___cur_d) == ___DENV_INTERRUPT_MASK_FIELD(___cont_d))) {
           ___WORD ___ra;
           ___WORD *___new_fp;
#ifdef ___SRFI226_HAS_ONESHOT_RECLAIM
           if (___CONTINUATIONP(___tag)
                 ? ___EXT(___try_return_oneshot_underflow_cont)(___ps, ___ek, ___tag, &___ra, &___new_fp)
                 : ___EXT(___try_return_oneshot_fiber_cont)(___ps, ___ek, &___ra, &___new_fp)) {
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
        ___RESULT = ___ek;
      }"
     st val))
   (let* ((sp (fx- (%st-win-sp st) 1))
          (slots (%st-win-slots st))
          (b (fx* sp 9))
          (ek (##vector-ref slots (fx+ b 3)))
          (m  (##vector-ref slots (fx+ b 4)))
          (br (##vector-ref slots (fx+ b 5)))
          (h  (##vector-ref slots (fx+ b 6)))
          (uh (##vector-ref slots (fx+ b 8))))
     (%st-win-sp-set! st sp)
     (let lp ((k 0))
       (if (fx< k 9)
           (begin (##vector-set! slots (fx+ b k) #f) (lp (fx+ k 1)))))
     (if (not ek)
         uh
         (begin
           (if (%tc-rewind-escape st) (%tc-rewind-escape-set! st #f))
           (%st-restore-mbh! st m br h)
           ek)))))

;; Barrier-free shadow-window pop for multi-value `%mc-return-vals`: pops the
;; top frame, raw-clears all 9 words to `___FAL`, restores `(marks, barriers,
;; handlers)` when `ek != #f`, and returns `ek` (continuation) or `uh`.
(define (%mc-win-pop-vals-raw! st)
  (macro-if-c-compiled
   (##c-code
    "___SCMOBJ ___st = ___ARG1;
     ___WORD *___tcf = ___BODY_AS(___st, ___tSTRUCTURE);
     ___WORD ___sp = ___INT(___tcf[14]);
     ___WORD *___sb = ___BODY_AS(___tcf[13], ___tVECTOR) + ((___sp - 1) * 9);
     ___SCMOBJ ___ek = ___sb[3];
     ___SCMOBJ ___m  = ___sb[4];
     ___SCMOBJ ___b  = ___sb[5];
     ___SCMOBJ ___h  = ___sb[6];
     ___SCMOBJ ___uh = ___sb[8];
     ___WORD_STORE_RELAXED(&___tcf[14], ___FIX(___sp - 1));
     ___WORD_STORE_RELAXED(&___sb[0], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[1], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[2], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[3], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[4], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[5], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[6], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[7], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[8], ___FAL);
     if (___ek == ___FAL) {
       ___RESULT = ___uh;
     } else {
       if (___EXPECT_FALSE(___tcf[5] != ___FAL)) {
         ___GC_WRITE_BARRIER(___ps, ___st, &___tcf[5], ___FAL);
         ___WORD_STORE_RELAXED(&___tcf[5], ___FAL);
       }
       if (___EXPECT_FALSE(___tcf[17] != ___FIX(0))) {
         ___WORD ___msp = ___INT(___tcf[17]);
         ___WORD *___msb = ___BODY_AS(___tcf[16], ___tVECTOR);
         ___WORD_STORE_RELAXED(&___tcf[17], ___FIX(0));
         for (___WORD ___mk = 0; ___mk < ___msp * 3; ___mk++)
           ___WORD_STORE_RELAXED(&___msb[___mk], ___FAL);
       }
       if (___EXPECT_FALSE(___tcf[2] != ___m)) {
         ___GC_WRITE_BARRIER(___ps, ___st, &___tcf[2], ___m);
         ___WORD_STORE_RELAXED(&___tcf[2], ___m);
       }
       if (___EXPECT_FALSE(___tcf[3] != ___b)) {
         ___GC_WRITE_BARRIER(___ps, ___st, &___tcf[3], ___b);
         ___WORD_STORE_RELAXED(&___tcf[3], ___b);
       }
       if (___EXPECT_FALSE(___tcf[4] != ___h)) {
         ___GC_WRITE_BARRIER(___ps, ___st, &___tcf[4], ___h);
         ___WORD_STORE_RELAXED(&___tcf[4], ___h);
       }
       ___RESULT = ___ek;
     }"
    st)
   (let* ((sp (fx- (%st-win-sp st) 1))
          (slots (%st-win-slots st))
          (b (fx* sp 9))
          (ek (##vector-ref slots (fx+ b 3)))
          (m  (##vector-ref slots (fx+ b 4)))
          (br (##vector-ref slots (fx+ b 5)))
          (h  (##vector-ref slots (fx+ b 6)))
          (uh (##vector-ref slots (fx+ b 8))))
     (%st-win-sp-set! st sp)
     (let lp ((k 0))
       (if (fx< k 9)
           (begin (##vector-set! slots (fx+ b k) #f) (lp (fx+ k 1)))))
     (if (not ek)
         uh
         (begin
           (if (%tc-rewind-escape st) (%tc-rewind-escape-set! st #f))
           (%st-restore-mbh! st m br h)
           ek)))))

;; Reverse linear scan in L1-contiguous `win-slots` for the innermost prompt
;; matching `tag`. Returns frame index `0 <= idx < win_sp`, or `-1` on miss.
(define (%mc-win-find-prompt-idx st kind-prompt tag)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___tcf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___sp = ___INT(___tcf[14]);
     ___WORD *___sb = ___BODY_AS(___tcf[13], ___tVECTOR);
     ___WORD ___res = -1;
     for (___WORD ___i = ___sp - 1; ___i >= 0; ___i--) {
       ___WORD *___f = ___sb + (___i * 9);
       if (___f[0] == ___ARG2 && ___f[1] == ___ARG3) {
         ___res = ___i;
         break;
       }
     }
     ___RESULT = ___FIX(___res);"
    st kind-prompt tag)
   (let ((slots (%st-win-slots st)))
     (let lp ((i (fx- (%st-win-sp st) 1)))
       (cond
         ((fx< i 0) -1)
         ((and (eq? (##vector-ref slots (fx* i 9)) kind-prompt)
               (eq? (##vector-ref slots (fx+ (fx* i 9) 1)) tag))
          i)
         (else (lp (fx- i 1))))))))

;; Destructive window slice for same-dynwind abort at index `idx`: materializes
;; only the inner suffix `[idx+1 .. sp-1]` (empty `'()` when `idx == sp-1`),
;; restores `(marks, barriers, handlers)` from frame `idx`, raw-clears
;; `[idx .. sp-1]` to `#f` keeping outer `[0 .. idx-1]` live in the window, and
;; returns `(values prefix escape-k handler unwind-hook)`.
(define (%mc-win-abort-at-idx! st idx)
  (let* ((sp (%st-win-sp st))
         (slots (%st-win-slots st))
         (prefix
          (if (fx= (fx+ idx 1) sp)
              '()
              (let lp ((i (fx+ idx 1)) (acc '()))
                (if (fx< i sp)
                    (let* ((b (fx* i 9))
                           (fr (%make-mc-frame-9
                                (##vector-ref slots b)
                                (##vector-ref slots (fx+ b 1))
                                (##vector-ref slots (fx+ b 2))
                                (##vector-ref slots (fx+ b 3))
                                (##vector-ref slots (fx+ b 4))
                                (##vector-ref slots (fx+ b 5))
                                (##vector-ref slots (fx+ b 6))
                                (##vector-ref slots (fx+ b 7))
                                (##vector-ref slots (fx+ b 8)))))
                      (lp (fx+ i 1) (cons fr acc)))
                    acc))))
         (tb (fx* idx 9))
         (ek (##vector-ref slots (fx+ tb 3)))
         (h  (##vector-ref slots (fx+ tb 2)))
         (m  (##vector-ref slots (fx+ tb 4)))
         (br (##vector-ref slots (fx+ tb 5)))
         (hd (##vector-ref slots (fx+ tb 6)))
         (uh (##vector-ref slots (fx+ tb 8))))
    (macro-if-c-compiled
     (##c-code
      "___WORD *___tcf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
       ___WORD ___idx = ___INT(___ARG2);
       ___WORD ___sp = ___INT(___tcf[14]);
       ___WORD *___sb = ___BODY_AS(___tcf[13], ___tVECTOR);
       ___WORD_STORE_RELAXED(&___tcf[14], ___FIX(___idx));
       for (___WORD ___k = ___idx * 9; ___k < ___sp * 9; ___k++)
         ___WORD_STORE_RELAXED(&___sb[___k], ___FAL);
       ___RESULT = ___VOID;"
      st idx)
     (begin
       (%st-win-sp-set! st idx)
       (let lp ((k (fx* idx 9)) (end (fx* sp 9)))
         (if (fx< k end)
             (begin (##vector-set! slots k #f) (lp (fx+ k 1) end))))))
    (if (%tc-rewind-escape st) (%tc-rewind-escape-set! st #f))
    (%st-restore-mbh! st m br hd)
    (values prefix ek h uh)))

;; Fused zero-allocation in-place abort for top-of-window same-dynwind prompts:
;; reclaims `escape-k` via `___try_return_oneshot_fiber_cont` BEFORE popping
;; `win-slots`, then restores `(marks, barriers, handlers)` and tail-jumps into
;; `handler` (or `call-with-continuation-prompt` for default handler) with zero
;; closure/values allocation and O(1) stack-break conservation.
;; Returns `#f` without modifying `win-slots` if in-place reclaim declines
;; (e.g. SATB active, inner live capture, unwind-hook present, or `more` non-empty).
(define (%mc-win-abort-top-fast! st tag a1 a2 a3 absent def1 def2 cwcp)
  (##declare (not inline))
  (macro-if-c-compiled
   (let ()
     (##declare (not interrupts-enabled))
     (##c-code
      "___SCMOBJ ___st     = ___ARG1;
       ___SCMOBJ ___tag    = ___ARG2;
       ___SCMOBJ ___a1     = ___ARG3;
       ___SCMOBJ ___a2     = ___ARG4;
       ___SCMOBJ ___a3     = ___ARG5;
       ___SCMOBJ ___absent = ___ARG6;
       ___SCMOBJ ___def1   = ___ARG7;
       ___SCMOBJ ___def2   = ___ARG8;
       ___SCMOBJ ___cwcp   = ___ARG9;
       ___WORD *___tcf = ___BODY_AS(___st, ___tSTRUCTURE);
       ___WORD ___sp = ___INT(___tcf[14]);
       if (___sp > 0) {
         ___WORD *___sb = ___BODY_AS(___tcf[13], ___tVECTOR) + ((___sp - 1) * 9);
         ___SCMOBJ ___h  = ___sb[2];
         ___SCMOBJ ___ek = ___sb[3];
         ___SCMOBJ ___uh = ___sb[8];
         if (___uh == ___FAL && ___TESTTYPE(___ek, ___tCONTINUATION)) {
           ___SCMOBJ ___target = ___FAL;
           int ___nargs = -1;
           ___SCMOBJ ___p1 = ___FAL;
           ___SCMOBJ ___p2 = ___FAL;
           ___SCMOBJ ___p3 = ___FAL;
           if (___h == ___def1 || ___h == ___def2) {
             if (___a1 != ___absent && ___a2 == ___absent) {
               ___target = ___cwcp;
               ___nargs = 2;
               ___p1 = ___a1;
               ___p2 = ___tag;
             }
           } else if (___PROCEDUREP(___h)) {
             ___target = ___h;
             if (___a1 == ___absent) {
               ___nargs = 0;
             } else if (___a2 == ___absent) {
               ___nargs = 1;
               ___p1 = ___a1;
             } else if (___a3 == ___absent) {
               ___nargs = 2;
               ___p1 = ___a1;
               ___p2 = ___a2;
             } else {
               ___nargs = 3;
               ___p1 = ___a1;
               ___p2 = ___a2;
               ___p3 = ___a3;
             }
           }
           if (___nargs >= 0) {
             ___SCMOBJ ___thr    = ___CURRENTTHREAD;
             ___SCMOBJ ___cur_d  = ___THREAD_DENV_FIELD(___thr);
             ___SCMOBJ ___cont_d = ___CONTINUATION_DENV_FIELD(___ek);
             if (___cur_d == ___cont_d ||
                 (___DENV_DYNWIND_FIELD(___cur_d) == ___DENV_DYNWIND_FIELD(___cont_d) &&
                  ___DENV_INTERRUPT_MASK_FIELD(___cur_d) == ___DENV_INTERRUPT_MASK_FIELD(___cont_d))) {
               ___WORD ___ra;
               ___WORD *___new_fp;
#ifdef ___SRFI226_HAS_ONESHOT_RECLAIM
               if (___EXT(___try_return_oneshot_fiber_cont)(___ps, ___ek, &___ra, &___new_fp)) {
                 ___SCMOBJ ___m = ___sb[4];
                 ___SCMOBJ ___b = ___sb[5];
                 ___SCMOBJ ___hd = ___sb[6];
                 ___WORD_STORE_RELAXED(&___tcf[14], ___FIX(___sp - 1));
                 ___WORD_STORE_RELAXED(&___sb[0], ___FAL);
                 ___WORD_STORE_RELAXED(&___sb[1], ___FAL);
                 ___WORD_STORE_RELAXED(&___sb[2], ___FAL);
                 ___WORD_STORE_RELAXED(&___sb[3], ___FAL);
                 ___WORD_STORE_RELAXED(&___sb[4], ___FAL);
                 ___WORD_STORE_RELAXED(&___sb[5], ___FAL);
                 ___WORD_STORE_RELAXED(&___sb[6], ___FAL);
                 ___WORD_STORE_RELAXED(&___sb[7], ___FAL);
                 ___WORD_STORE_RELAXED(&___sb[8], ___FAL);
                 if (___EXPECT_FALSE(___tcf[5] != ___FAL)) {
                   ___GC_WRITE_BARRIER(___ps, ___st, &___tcf[5], ___FAL);
                   ___WORD_STORE_RELAXED(&___tcf[5], ___FAL);
                 }
                 if (___EXPECT_FALSE(___tcf[17] != ___FIX(0))) {
                   ___WORD ___msp = ___INT(___tcf[17]);
                   ___WORD *___msb = ___BODY_AS(___tcf[16], ___tVECTOR);
                   ___WORD_STORE_RELAXED(&___tcf[17], ___FIX(0));
                   for (___WORD ___mk = 0; ___mk < ___msp * 3; ___mk++)
                     ___WORD_STORE_RELAXED(&___msb[___mk], ___FAL);
                 }
                 if (___EXPECT_FALSE(___tcf[2] != ___m)) {
                   ___GC_WRITE_BARRIER(___ps, ___st, &___tcf[2], ___m);
                   ___WORD_STORE_RELAXED(&___tcf[2], ___m);
                 }
                 if (___EXPECT_FALSE(___tcf[3] != ___b)) {
                   ___GC_WRITE_BARRIER(___ps, ___st, &___tcf[3], ___b);
                   ___WORD_STORE_RELAXED(&___tcf[3], ___b);
                 }
                 if (___EXPECT_FALSE(___tcf[4] != ___hd)) {
                   ___GC_WRITE_BARRIER(___ps, ___st, &___tcf[4], ___hd);
                   ___WORD_STORE_RELAXED(&___tcf[4], ___hd);
                 }
                 ___SET_FP(___new_fp)
                 ___SET_R0(___ra)
#if ___NB_GVM_REGS > 1
                 ___SET_R1(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 2
                 ___SET_R2(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 3
                 ___SET_R3(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 4
                 ___SET_R4(___FIX(0L))
#endif
                 if (___nargs == 0) {
                   ___JUMPEXTNOTSAFE(___SET_NARGS(0), ___target)
                 } else if (___nargs == 1) {
                   ___PUSH_ARGS1(___p1)
                   ___JUMPEXTNOTSAFE(___SET_NARGS(1), ___target)
                 } else if (___nargs == 2) {
                   ___PUSH_ARGS2(___p1, ___p2)
                   ___JUMPEXTNOTSAFE(___SET_NARGS(2), ___target)
                 } else {
                   ___PUSH_ARGS3(___p1, ___p2, ___p3)
                   ___JUMPEXTNOTSAFE(___SET_NARGS(3), ___target)
                 }
               }
#endif
             }
           }
         }
       }
       ___RESULT = ___FAL;"
      st tag a1 a2 a3 absent def1 def2 cwcp))
   #f))

;; Zero-closure window abort fallback (handles nested window frames, SATB-active
;; fallback, unwind hooks, and 4+ arguments without `call-with-values`).
(define (%mc-win-abort-fallback! st idx tag a1 a2 a3 more)
  (let* ((sp (%st-win-sp st))
         (slots (%st-win-slots st))
         (prefix
          (if (fx= (fx+ idx 1) sp)
              '()
              (let lp ((i (fx+ idx 1)) (acc '()))
                (if (fx< i sp)
                    (let* ((b (fx* i 9))
                           (fr (%make-mc-frame-9
                                (##vector-ref slots b)
                                (##vector-ref slots (fx+ b 1))
                                (##vector-ref slots (fx+ b 2))
                                (##vector-ref slots (fx+ b 3))
                                (##vector-ref slots (fx+ b 4))
                                (##vector-ref slots (fx+ b 5))
                                (##vector-ref slots (fx+ b 6))
                                (##vector-ref slots (fx+ b 7))
                                (##vector-ref slots (fx+ b 8)))))
                      (lp (fx+ i 1) (cons fr acc)))
                    acc))))
         (tb (fx* idx 9))
         (ek (##vector-ref slots (fx+ tb 3)))
         (handler (##vector-ref slots (fx+ tb 2)))
         (m  (##vector-ref slots (fx+ tb 4)))
         (br (##vector-ref slots (fx+ tb 5)))
         (hd (##vector-ref slots (fx+ tb 6)))
         (uh (##vector-ref slots (fx+ tb 8))))
    (macro-if-c-compiled
     (##c-code
      "___WORD *___tcf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
       ___WORD ___idx = ___INT(___ARG2);
       ___WORD ___sp = ___INT(___tcf[14]);
       ___WORD *___sb = ___BODY_AS(___tcf[13], ___tVECTOR);
       ___WORD_STORE_RELAXED(&___tcf[14], ___FIX(___idx));
       for (___WORD ___k = ___idx * 9; ___k < ___sp * 9; ___k++)
         ___WORD_STORE_RELAXED(&___sb[___k], ___FAL);
       ___RESULT = ___VOID;"
      st idx)
     (begin
       (%st-win-sp-set! st idx)
       (let lp ((k (fx* idx 9)) (end (fx* sp 9)))
         (if (fx< k end)
             (begin (##vector-set! slots k #f) (lp (fx+ k 1) end))))))
    (if (%tc-rewind-escape st) (%tc-rewind-escape-set! st #f))
    (%st-restore-mbh! st m br hd)
    (if (pair? prefix) (%mc-run-unwind-hooks! prefix 'unwind))
    (if (procedure? uh) (uh 'unwind))
    (if (or (eq? handler %DEFAULT-PROMPT-HANDLER)
            (eq? handler %FROZEN-DEFAULT-PROMPT-HANDLER))
        (if (and (not (eq? a1 %ABSENT)) (eq? a2 %ABSENT))
            (##continuation-graft ek call-with-continuation-prompt a1 tag)
            (let ((h (%default-prompt-handler tag)))
              (cond
                ((eq? a1 %ABSENT) (##continuation-graft ek h))
                ((eq? a3 %ABSENT) (##continuation-graft ek h a1 a2))
                ((null? more) (##continuation-graft ek h a1 a2 a3))
                (else (##continuation-graft ek ##apply h
                                            (cons a1 (cons a2 (cons a3 more))))))))
        (cond
          ((eq? a1 %ABSENT) (##continuation-graft ek handler))
          ((eq? a2 %ABSENT) (##continuation-graft ek handler a1))
          ((eq? a3 %ABSENT) (##continuation-graft ek handler a1 a2))
          ((null? more) (##continuation-graft ek handler a1 a2 a3))
          (else (##continuation-graft ek ##apply handler
                                      (cons a1 (cons a2 (cons a3 more)))))))))

;; Abstraction-preserving public accessors for `%tc-state.mc`:
;; materializes any live shadow window frames before returning the immutable list.
(define (%tc-mc st)
  (if (fx> (%st-win-sp st) 0)
      (%tc-freeze-window! st)
      (%st-mc-tail st)))

(define (%tc-mc-set! st v)
  (if (fx> (%st-win-sp st) 0)
      (%tc-clear-window! st))
  (%st-mc-tail-set! st v))

(define (%tc-marks st)
  (if (fx> (%st-mark-sp st) 0)
      (%tc-freeze-marks! st)
      (%st-mark-tail st)))

(define (%tc-marks-set! st v)
  (if (fx> (%st-mark-sp st) 0)
      (%tc-clear-marks! st))
  (%st-mark-tail-set! st v))

(define (%tc-current)
  (%tc-fast))

(define (%mc-same-dynwind? cont)
  (%mc-same-dynwind-fast? cont))

