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

;; Immutable `%mc-frame` type descriptor exported for inline zero-call
;; `##structure` allocation across cooperating control libraries.
(define %mc-frame-type
  (##structure-type (%make-mc-frame-9 #f #f #f #f '() '() '() #f #f)))

(define-type %tc-state
  id: 8B1F3A70-9C24-4D6B-A5E1-226000000004
  constructor: %make-tc-state
  predicate: %tc-state?
  (mc            %tc-mc-raw        %tc-mc-raw-set!)
  (marks         %tc-marks-raw     %tc-marks-raw-set!)
  (barriers      %tc-barriers      %tc-barriers-set!)
  (handlers      %tc-handlers      %tc-handlers-set!)
  (rewind-escape %tc-rewind-escape %tc-rewind-escape-set!)
  (rewind-frame  %tc-rewind-frame  %tc-rewind-frame-set!)
  (eh-outer-denv %tc-eh-outer-denv %tc-eh-outer-denv-set!)
  (eh-outer-proc %tc-eh-outer-proc %tc-eh-outer-proc-set!)
  (eh-tramp-denv %tc-eh-tramp-denv %tc-eh-tramp-denv-set!)
  (eh-tramp-proc %tc-eh-tramp-proc %tc-eh-tramp-proc-set!)
  (pctx-eh       %tc-pctx-eh       %tc-pctx-eh-set!)
  (pctx-dw       %tc-pctx-dw       %tc-pctx-dw-set!)
  (win-slots     %tc-win-slots)
  (win-sp        %tc-win-sp        %tc-win-sp-set!)
  (shaded-epoch  %tc-shaded-epoch  %tc-shaded-epoch-set!)
  (mark-slots    %tc-mark-slots)
  (mark-sp       %tc-mark-sp       %tc-mark-sp-set!))

(define (%tc-current-satb-epoch)
  (macro-if-c-compiled
   (##c-code
    "___RESULT = (___ps->mem.satb_active_ != 0)
       ? ___FIX(___CAST(___WORD, ___ps->mem.stack_watermark_epoch_ & ___CAST(___UWORD, ___MAX_FIX)))
       : ___FIX(0);")
   0))

(define (%tc-alloc-slow!)
  (declare (not inline))
  (let ((fresh (%make-tc-state '() '() '() '() #f #f #f #f #f #f #f #f
                               (make-vector 144 #f) 0 (%tc-current-satb-epoch)
                               (make-vector 48 #f) 0)))
    (macro-thread-control-state-set! (macro-current-thread) fresh)
    fresh))

;; Barrier-free raw clear of the mutable shadow mark window `mark-slots[0..mark_sp*3-1]`
;; to `___FAL` (zero SATB barriers, zero zombie references).
(define (%tc-clear-marks! st)
  (let ((sp (%st-mark-sp st)))
    (if (fx> sp 0)
        (macro-if-c-compiled
         (##c-code
          "___WORD *___tcf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
           ___WORD ___sp = ___INT(___tcf[17]);
           if (___sp > 0) {
             ___WORD *___sb = ___BODY_AS(___tcf[16], ___tVECTOR);
             ___WORD ___nw = ___sp * 3;
             ___tcf[17] = ___FIX(0);
             for (___WORD ___i = 0; ___i < ___nw; ___i++)
               ___WORD_STORE_RELAXED(&___sb[___i], ___FAL);
           }
           ___RESULT = ___VOID;"
          st)
         (let ((slots (%st-mark-slots st))
               (nw (fx* sp 3)))
           (%st-mark-sp-set! st 0)
           (let lp ((i 0))
             (if (fx< i nw)
                 (begin (##vector-set! slots i #f) (lp (fx+ i 1))))))))))

;; Materialize the private mutable shadow mark window `mark-slots[0..mark_sp-1]`
;; into immutable `(fid . alist)` entries prepended onto `st.marks` (`mark-tail`),
;; barrier-free raw-clear `mark-slots` to `#f`, and reset `mark_sp = 0`.
(define (%tc-freeze-marks! st)
  (declare (not inline))
  (let ((sp (%st-mark-sp st)))
    (if (fx<= sp 0)
        (%st-mark-tail st)
        (let ((slots (%st-mark-slots st)))
          (let lp ((i 0) (tail (%st-mark-tail st)))
            (if (fx< i sp)
                (let* ((b (fx* i 3))
                       (kv (cons (##vector-ref slots b)
                                 (##vector-ref slots (fx+ b 1))))
                       (ex (##vector-ref slots (fx+ b 2)))
                       (al (if (null? ex) (list kv) (cons kv ex))))
                  (lp (fx+ i 1) (cons (cons kv al) tail)))
                (begin
                  (%st-mark-tail-set! st tail)
                  (%tc-clear-marks! st)
                  tail)))))))

;; Half-window hysteresis spill (`CAP=16, HALF=8, STRIDE=3`): materialize only
;; the bottom cold half `mark-slots[0..7]` onto immutable `mark-tail`, shift
;; the hot top half `[8..15]` down to `[0..7]`, raw-clear `[8..15]` to `#f`,
;; and set `mark_sp = 8`.
(define (%mark-win-spill-half! st)
  (declare (not inline))
  (let ((slots (%st-mark-slots st)))
    (let lp ((i 0) (tail (%st-mark-tail st)))
      (if (fx< i 8)
          (let* ((b (fx* i 3))
                 (kv (cons (##vector-ref slots b)
                           (##vector-ref slots (fx+ b 1))))
                 (ex (##vector-ref slots (fx+ b 2)))
                 (al (if (null? ex) (list kv) (cons kv ex))))
            (lp (fx+ i 1) (cons (cons kv al) tail)))
          (begin
            (%st-mark-tail-set! st tail)
            (macro-if-c-compiled
             (##c-code
              "___WORD *___tcf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
               ___WORD *___sb = ___BODY_AS(___tcf[16], ___tVECTOR);
               for (int ___k = 0; ___k < 24; ___k++) {
                 ___WORD_STORE_RELAXED(&___sb[___k], ___sb[___k + 24]);
                 ___WORD_STORE_RELAXED(&___sb[___k + 24], ___FAL);
               }
               ___tcf[17] = ___FIX(8);
               ___RESULT = ___VOID;"
              st)
             (begin
               (let slp ((k 0))
                 (if (fx< k 24)
                     (begin
                       (##vector-set! slots k (##vector-ref slots (fx+ k 24)))
                       (##vector-set! slots (fx+ k 24) #f)
                       (slp (fx+ k 1)))))
               (%st-mark-sp-set! st 8))))))))

;; Barrier-free, zero-allocation mark frame push onto the mounted shadow mark window.
(define (%mark-win-push-raw! st key val extra)
  (if (fx>= (%st-mark-sp st) 16)
      (%mark-win-spill-half! st))
  (macro-if-c-compiled
   (##c-code
    "___WORD *___tcf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___sp = ___INT(___tcf[17]);
     ___WORD *___sb = ___BODY_AS(___tcf[16], ___tVECTOR) + (___sp * 3);
     ___WORD_STORE_RELAXED(&___sb[0], ___ARG2);
     ___WORD_STORE_RELAXED(&___sb[1], ___ARG3);
     ___WORD_STORE_RELAXED(&___sb[2], ___ARG4);
     ___tcf[17] = ___FIX(___sp + 1);
     ___RESULT = ___VOID;"
    st key val extra)
   (let* ((sp (%st-mark-sp st))
          (slots (%st-mark-slots st))
          (b (fx* sp 3)))
     (##vector-set! slots b key)
     (##vector-set! slots (fx+ b 1) val)
     (##vector-set! slots (fx+ b 2) extra)
     (%st-mark-sp-set! st (fx+ sp 1)))))

;; Barrier-free, zero-allocation mark frame pop with immediate `___FAL` clear.
(define (%mark-win-pop-raw! st)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___tcf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___sp = ___INT(___tcf[17]) - 1;
     ___WORD *___sb = ___BODY_AS(___tcf[16], ___tVECTOR) + (___sp * 3);
     ___tcf[17] = ___FIX(___sp);
     ___WORD_STORE_RELAXED(&___sb[0], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[1], ___FAL);
     ___WORD_STORE_RELAXED(&___sb[2], ___FAL);
     ___RESULT = ___VOID;"
    st)
   (let* ((sp (fx- (%st-mark-sp st) 1))
          (slots (%st-mark-slots st))
          (b (fx* sp 3)))
     (%st-mark-sp-set! st sp)
     (##vector-set! slots b #f)
     (##vector-set! slots (fx+ b 1) #f)
     (##vector-set! slots (fx+ b 2) #f))))

;; O(1) barrier-free in-place tail-call mark replacement on top of `mark-slots`:
;; 0 B on same-key replacement; updates disjoint `extra` alist for distinct keys.
(define (%mark-win-replace-top! st key val)
  (let* ((sp (%st-mark-sp st))
         (slots (%st-mark-slots st))
         (b (fx* (fx- sp 1) 3)))
    (if (eq? (##vector-ref slots b) key)
        (macro-if-c-compiled
         (##c-code
          "___WORD *___sb = ___BODY_AS(___ARG1, ___tVECTOR) + ___INT(___ARG2);
           ___WORD_STORE_RELAXED(&___sb[1], ___ARG3);
           ___RESULT = ___VOID;"
          slots b val)
         (##vector-set! slots (fx+ b 1) val))
        (let ((new-ex (%alist-replace (##vector-ref slots (fx+ b 2)) key val)))
          (macro-if-c-compiled
           (##c-code
            "___WORD *___sb = ___BODY_AS(___ARG1, ___tVECTOR) + ___INT(___ARG2);
             ___WORD_STORE_RELAXED(&___sb[2], ___ARG3);
             ___RESULT = ___VOID;"
            slots b new-ex)
           (##vector-set! slots (fx+ b 2) new-ex))))))

(define (%mark-win-replace-top-many! st kvs)
  (let loop ((xs kvs))
    (if (pair? xs)
        (let ((kv (car xs)))
          (%mark-win-replace-top! st (car kv) (cdr kv))
          (loop (cdr xs))))))

;; Zero-freeze, zero-allocation reverse L1 scan of `mark-slots[mark_sp-1..0]`
;; for `key`. Returns the bound value or `%ABSENT` on miss.
(define (%mark-win-find-first st key)
  (let ((slots (%st-mark-slots st)))
    (let lp ((i (fx- (%st-mark-sp st) 1)))
      (if (fx< i 0)
          %ABSENT
          (let ((b (fx* i 3)))
            (if (eq? (##vector-ref slots b) key)
                (##vector-ref slots (fx+ b 1))
                (let ((ex (##vector-ref slots (fx+ b 2))))
                  (if (pair? ex)
                      (let ((hit (assq key ex)))
                        (if hit (cdr hit) (lp (fx- i 1))))
                      (lp (fx- i 1))))))))))

;; Zero-freeze, zero-allocation lookup on the top frame `mark-slots[mark_sp-1]`.
(define (%mark-win-lookup-top st key default)
  (let* ((slots (%st-mark-slots st))
         (b (fx* (fx- (%st-mark-sp st) 1) 3)))
    (if (eq? (##vector-ref slots b) key)
        (##vector-ref slots (fx+ b 1))
        (let ((ex (##vector-ref slots (fx+ b 2))))
          (if (pair? ex)
              (let ((hit (assq key ex)))
                (if hit (cdr hit) default))
              default)))))

(define (%tc-clear-window! st)
  (let ((sp (%st-win-sp st)))
    (if (fx> sp 0)
        (macro-if-c-compiled
         (##c-code
          "___WORD *___tcf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
           ___WORD ___sp = ___INT(___tcf[14]);
           if (___sp > 0) {
             ___WORD *___sb = ___BODY_AS(___tcf[13], ___tVECTOR);
             ___WORD ___nw = ___sp * 9;
             for (___WORD ___i = 0; ___i < ___nw; ___i++)
               ___WORD_STORE_RELAXED(&___sb[___i], ___FAL);
             ___tcf[14] = ___FIX(0);
           }
           ___RESULT = ___VOID;"
          st)
         (let ((slots (%st-win-slots st))
               (nw (fx* sp 9)))
           (let lp ((i 0))
             (if (fx< i nw)
                 (begin (##vector-set! slots i #f) (lp (fx+ i 1)))))
           (%st-win-sp-set! st 0))))))

;; Materialize the entire private mutable shadow window `slots[0..win_sp-1]`
;; into immutable `%mc-frame` nodes prepended onto `st.mc` (`mc_tail`),
;; barrier-free raw-clear the window to `#f`, and reset `win_sp = 0`.
(define (%tc-freeze-window! st)
  (declare (not inline))
  (let ((sp (%st-win-sp st)))
    (if (fx<= sp 0)
        (%st-mc-tail st)
        (let ((slots (%st-win-slots st)))
          (let lp ((i 0) (tail (%st-mc-tail st)))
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
                  (lp (fx+ i 1) (cons fr tail)))
                (begin
                  (%st-mc-tail-set! st tail)
                  (%tc-clear-window! st)
                  tail)))))))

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
            (lp (fx+ i 1) (cons fr tail)))
          (begin
            (%st-mc-tail-set! st tail)
            (macro-if-c-compiled
             (##c-code
              "___WORD *___tcf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
               ___WORD *___sb = ___BODY_AS(___tcf[13], ___tVECTOR);
               for (int ___k = 0; ___k < 72; ___k++) {
                 ___WORD_STORE_RELAXED(&___sb[___k], ___sb[___k + 72]);
                 ___WORD_STORE_RELAXED(&___sb[___k + 72], ___FAL);
               }
               ___tcf[14] = ___FIX(8);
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
           ___WORD *___sb = ___BODY_AS(___tcf[13], ___tVECTOR) + (___sp * 9);
           ___WORD_STORE_RELAXED(&___sb[0], ___ARG2);
           ___WORD_STORE_RELAXED(&___sb[1], ___ARG3);
           ___WORD_STORE_RELAXED(&___sb[2], ___ARG4);
           ___WORD_STORE_RELAXED(&___sb[3], ___ARG5);
           ___WORD_STORE_RELAXED(&___sb[4], ___tcf[2]);
           ___WORD_STORE_RELAXED(&___sb[5], ___tcf[3]);
           ___WORD_STORE_RELAXED(&___sb[6], ___tcf[4]);
           ___WORD_STORE_RELAXED(&___sb[7], ___ARG6);
           ___WORD_STORE_RELAXED(&___sb[8], ___FAL);
           ___tcf[14] = ___FIX(___sp + 1);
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
           ___WORD *___sb = ___BODY_AS(___tcf[13], ___tVECTOR) + (___sp * 9);
           ___WORD_STORE_RELAXED(&___sb[0], ___ARG2);
           ___WORD_STORE_RELAXED(&___sb[1], ___ARG3);
           ___WORD_STORE_RELAXED(&___sb[2], ___TRU);
           ___WORD_STORE_RELAXED(&___sb[3], ___FAL);
           ___WORD_STORE_RELAXED(&___sb[4], ___tcf[2]);
           ___WORD_STORE_RELAXED(&___sb[5], ___ARG4);
           ___WORD_STORE_RELAXED(&___sb[6], ___tcf[4]);
           ___WORD_STORE_RELAXED(&___sb[7], ___ARG5);
           ___WORD_STORE_RELAXED(&___sb[8], ___FAL);
           ___tcf[14] = ___FIX(___sp + 1);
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
         ___tcf[14] = ___FIX(___sp - 1);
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
     ___SCMOBJ ___ek = ___sb[3];
     ___SCMOBJ ___m  = ___sb[4];
     ___SCMOBJ ___b  = ___sb[5];
     ___SCMOBJ ___h  = ___sb[6];
     ___SCMOBJ ___uh = ___sb[8];
     ___tcf[14] = ___FIX(___sp - 1);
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
         ___tcf[17] = ___FIX(0);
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
             (___VECTORREF(___cur_d, ___FIX(1L)) == ___VECTORREF(___cont_d, ___FIX(1L)) &&
              ___VECTORREF(___cur_d, ___FIX(0L)) == ___VECTORREF(___cont_d, ___FIX(0L)) &&
              ___VECTORREF(___cur_d, ___FIX(2L)) == ___VECTORREF(___cont_d, ___FIX(2L)))) {
           ___WORD ___ra;
           ___WORD *___new_fp;
           if (___EXT(___try_return_oneshot_fiber_cont)(___ps, ___ek, &___ra, &___new_fp)) {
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
     ___tcf[14] = ___FIX(___sp - 1);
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
         ___tcf[17] = ___FIX(0);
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
       ___tcf[14] = ___FIX(___idx);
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

;; Clear captured continuation/frame/mark/handler/denv-delta heap references
;; from an exclusively consumed one-shot cell with SATB-safe atomic release
;; stores so retaining the consumed closure cannot pin stack frames, marks, or
;; parameter values, and concurrent readers observe DRF-0 torn-free snapshots.
;; Skips redundant store-release barriers and SATB checks on metadata slots
;; (prefix/marks/handlers/denv-delta) that were already initialized empty.
;; Keep the immutable `barriers` token list intact so concurrent pre-CAS
;; barrier checks remain lock-free and data-race-free.
(define (%osc-clear-consumed! c)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___f4 = ___f[4];
     ___WORD ___f5 = ___f[5];
     ___WORD ___f7 = ___f[7];
     ___WORD ___f9 = ___f[9];
     if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[3], ___FAL);
       if (___f4 != ___CAST(___WORD, ___NUL)) ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[4], ___NUL);
       if (___f5 != ___CAST(___WORD, ___NUL)) ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[5], ___NUL);
       if (___f7 != ___CAST(___WORD, ___NUL)) ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[7], ___NUL);
       if (___f9 != ___CAST(___WORD, ___FAL)) ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[9], ___FAL);
     }
     __atomic_store_n(&___f[3], ___CAST(___WORD, ___FAL), __ATOMIC_RELEASE);
     if (___EXPECT_FALSE(___f4 != ___CAST(___WORD, ___NUL)))
       __atomic_store_n(&___f[4], ___CAST(___WORD, ___NUL), __ATOMIC_RELEASE);
     if (___EXPECT_FALSE(___f5 != ___CAST(___WORD, ___NUL)))
       __atomic_store_n(&___f[5], ___CAST(___WORD, ___NUL), __ATOMIC_RELEASE);
     if (___EXPECT_FALSE(___f7 != ___CAST(___WORD, ___NUL)))
       __atomic_store_n(&___f[7], ___CAST(___WORD, ___NUL), __ATOMIC_RELEASE);
     if (___EXPECT_FALSE(___f9 != ___CAST(___WORD, ___FAL)))
       __atomic_store_n(&___f[9], ___CAST(___WORD, ___FAL), __ATOMIC_RELEASE);
     ___RESULT = ___VOID;"
    c)
   (begin
     (%osc-sub-k-set! c #f)
     (if (not (null? (%osc-prefix-fast c))) (%osc-prefix-set! c '()))
     (if (not (null? (%osc-marks-fast c))) (%osc-marks-set! c '()))
     (if (not (null? (%osc-handlers-fast c))) (%osc-handlers-set! c '()))
     (if (%osc-denv-delta-fast c) (%osc-denv-delta-set! c #f)))))

;;;----------------------------------------------------------------------------
;;; Delimited Dynamic Environment Relativization & Rebasing

;; Compute relative dynamic-environment delta from `prompt-denv` to `cap-denv`.
;; Parameterizations (`parameterize`, `current-input-port`, `current-output-port`)
;; installed outside the delimiting prompt are excluded; bindings installed
;; inside the prompt are captured as a minimal delta. Zero-allocation fast path
;; returns `#f` whenever `local`, `input-port`, and `output-port` match `prompt-denv`.
(define (%mc-denv-relativize-slow cap-local prompt-local cap-in prompt-in cap-out prompt-out)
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
             (eq? out-delta %ABSENT))
        #f
        (##vector local-delta in-delta out-delta #f))))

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
               prefix-deltas))
    (else
     (##vector '() %ABSENT %ABSENT prefix-deltas))))

;; Rebase a captured continuation `sub-k` onto `base-denv` plus any prompt-local
;; `denv-delta`. Zero-allocation O(1) fast path when no delta exists and `sub-k`'s
;; `local` / ports already match `base-denv`.
(define (%mc-rebase-cont-denv-slow sub-k denv-delta base-denv)
  (declare (not inline))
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
