;;;============================================================================

;;; File: "state-types.scm"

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
  constructor: %make-tc-state-18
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
  (mark-sp       %tc-mark-sp       %tc-mark-sp-set!)
  (srfi-thread   %tc-srfi-thread   %tc-srfi-thread-set!))

(define (%make-tc-state mc marks barriers handlers rewind-escape rewind-frame
                        eh-outer-denv eh-outer-proc eh-tramp-denv eh-tramp-proc
                        pctx-eh pctx-dw win-slots win-sp shaded-epoch
                        mark-slots mark-sp #!optional (srfi-thread #f))
  (%make-tc-state-18 mc marks barriers handlers rewind-escape rewind-frame
                     eh-outer-denv eh-outer-proc eh-tramp-denv eh-tramp-proc
                     pctx-eh pctx-dw win-slots win-sp shaded-epoch
                     mark-slots mark-sp srfi-thread))

(define (%tc-current-satb-epoch)
  (macro-if-c-compiled
   (##c-code
    "___RESULT = (___SRFI226_SATB_ACTIVE(___ps))
       ? ___SRFI226_SATB_EPOCH(___ps)
       : ___FIX(0);")
   0))

(define (%tc-alloc-slow!)
  (declare (not inline))
  (let ((fresh (%make-tc-state '() '() '() '() #f #f #f #f #f #f #f #f
                               (make-vector 144 #f) 0 (%tc-current-satb-epoch)
                               (make-vector 48 #f) 0)))
    (macro-thread-control-state-set! (macro-current-thread) fresh)
    fresh))

;; Dynamically discover and register thread->control-state and %tc-state
;; thread-private shadow-vector slot indices with the generational GC runtime
;; (zero hardcoded struct sizes or field offsets in C or Scheme).
(let* ((thr (macro-current-thread))
       (prev (macro-thread-control-state thr))
       (probe (##make-vector 1 #f))
       (tn (##structure-length thr)))
  (macro-thread-control-state-set! thr probe)
  (let lp ((i 1))
    (if (##fx< i tn)
        (if (##eq? (##unchecked-structure-ref thr i #f #f) probe)
            (##gc-register-thread-control-state-slot! i)
            (lp (##fx+ i 1)))))
  (macro-thread-control-state-set! thr prev)
  (let* ((win-tag (##make-vector 1 'win))
         (mark-tag (##make-vector 1 'mark))
         (proto (%make-tc-state '() '() '() '() #f #f #f #f #f #f #f #f
                                win-tag 0 0 mark-tag 0))
         (pn (##structure-length proto)))
    (let lp2 ((j 1))
      (if (##fx< j pn)
          (let ((v (##unchecked-structure-ref proto j #f #f)))
            (if (or (##eq? v win-tag) (##eq? v mark-tag))
                (##gc-register-tc-private-slot! j))
            (lp2 (##fx+ j 1)))))))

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
             ___SCMOBJ ___mv = ___tcf[16];
             ___WORD *___sb = ___BODY_AS(___mv, ___tVECTOR);
             ___WORD ___nw = ___sp * 3;
             ___WORD_STORE_RELAXED(&___tcf[17], ___FIX(0));
             for (___WORD ___i = 0; ___i < ___nw; ___i++)
               ___srfi226_slot_store(___ps, ___mv, &___sb[___i], ___FAL);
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
               ___SCMOBJ ___mv = ___tcf[16];
               ___WORD *___sb = ___BODY_AS(___mv, ___tVECTOR);
               for (int ___k = 0; ___k < 24; ___k++) {
                 ___srfi226_slot_store(___ps, ___mv, &___sb[___k], ___sb[___k + 24]);
                 ___srfi226_slot_store(___ps, ___mv, &___sb[___k + 24], ___FAL);
               }
               ___WORD_STORE_RELAXED(&___tcf[17], ___FIX(8));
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
     ___SCMOBJ ___mv = ___tcf[16];
     ___WORD *___sb = ___BODY_AS(___mv, ___tVECTOR) + (___sp * 3);
     ___srfi226_slot_store(___ps, ___mv, &___sb[0], ___ARG2);
     ___srfi226_slot_store(___ps, ___mv, &___sb[1], ___ARG3);
     ___srfi226_slot_store(___ps, ___mv, &___sb[2], ___ARG4);
     ___WORD_STORE_RELAXED(&___tcf[17], ___FIX(___sp + 1));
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
     ___SCMOBJ ___mv = ___tcf[16];
     ___WORD *___sb = ___BODY_AS(___mv, ___tVECTOR) + (___sp * 3);
     ___WORD_STORE_RELAXED(&___tcf[17], ___FIX(___sp));
     ___srfi226_slot_store(___ps, ___mv, &___sb[0], ___FAL);
     ___srfi226_slot_store(___ps, ___mv, &___sb[1], ___FAL);
     ___srfi226_slot_store(___ps, ___mv, &___sb[2], ___FAL);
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
           ___srfi226_slot_store(___ps, ___ARG1, &___sb[1], ___ARG3);
           ___RESULT = ___VOID;"
          slots b val)
         (##vector-set! slots (fx+ b 1) val))
        (let ((new-ex (%alist-replace (##vector-ref slots (fx+ b 2)) key val)))
          (macro-if-c-compiled
           (##c-code
            "___WORD *___sb = ___BODY_AS(___ARG1, ___tVECTOR) + ___INT(___ARG2);
             ___srfi226_slot_store(___ps, ___ARG1, &___sb[2], ___ARG3);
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
             ___WORD_STORE_RELAXED(&___tcf[14], ___FIX(0));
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
                  (%tc-clear-window! st)
                  tail)))))))

