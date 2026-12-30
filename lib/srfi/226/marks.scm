;;;============================================================================

;;; File: "marks.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; True O(1) Tail-Call-Preserving Continuation Marks & Captured-Continuation
;;; Mark Inspection (`with-continuation-mark`, `current-continuation-marks`,
;;; `continuation-marks`, `continuation-mark-set->list*`,
;;; `call-with-immediate-continuation-mark`) for `(srfi 226)`.
;;;
;;; Each entry on `st.marks` is an immutable `(fid . alist)` pair where `fid`
;;; identifies the dynamic `with-continuation-mark` frame and is preserved
;;; across tail-position mark replacements. Exception unwinding pops by `fid`
;;; on the invoking thread's current control state so composable continuation
;;; replay (same-thread or cross-thread) preserves resumer marks and never
;;; mutates another thread's state.

(define %mark-pop-ra #f)

(define (%alist-replace alist key val)
  (if (and (pair? alist) (eq? (caar alist) key))
      (cons (cons key val) (cdr alist))
      (let loop ((xs alist) (acc '()))
        (cond
          ((null? xs) (cons (cons key val) (reverse acc)))
          ((eq? (caar xs) key)
           (append (reverse acc) (cons (cons key val) (cdr xs))))
          (else
           (loop (cdr xs) (cons (car xs) acc)))))))

(define (%alist-replace-many alist kvs)
  (let loop ((xs kvs) (res alist))
    (if (null? xs)
        res
        (let ((kv (car xs)))
          (loop (cdr xs) (%alist-replace res (car kv) (cdr kv)))))))

;; O(1) dynamic mark-frame pop by frame identity (`fid`). Fast-paths the top
;; frame in a single pointer compare; unwinds any unpopped inner mark frames
;; above `fid`, and leaves `ms` untouched if `fid` is absent.
(define (%pop-mark-frame-by-id ms fid)
  (if (null? ms)
      ms
      (if (eq? (caar ms) fid)
          (cdr ms)
          (let loop ((cur (cdr ms)))
            (cond
              ((null? cur) ms)
              ((eq? (caar cur) fid) (cdr cur))
              (else (loop (cdr cur))))))))

(define (%mark-pop-frame res)
  (let ((st (%tc-fast)))
    (if (fx> (%st-mark-sp st) 0)
        (%mark-win-pop-raw! st)
        (let ((mt (%st-mark-tail st)))
          (if (pair? mt)
              (%st-mark-tail-set! st (cdr mt)))))
    res))

;; Single canonical return site for all `with-continuation-mark(s)` entries so
;; `%mark-pop-ra` is shared across fast shadow-window, top-level unwind-guard,
;; and slow non-trampoline exception-handler paths.
(define (%mark-run-thunk-and-pop! thunk)
  (##declare (not inline))
  (%mark-pop-frame (thunk)))

(define (%mark-dispatch caller-r0 key val thunk)
  (##declare (not inline))
  (let ((st (%tc-fast)))
    (if (and %mark-pop-ra (eq? caller-r0 %mark-pop-ra))
        (cond
          ((fx> (%st-mark-sp st) 0)
           (%mark-win-replace-top! st key val)
           (thunk))
          ((pair? (%st-mark-tail st))
           (let* ((ms (%st-mark-tail st))
                  (top (car ms)))
             (%st-mark-tail-set!
              st
              (cons (cons (car top) (%alist-replace (cdr top) key val))
                    (cdr ms)))
             (thunk)))
          (else
           (let ((cur-eh (macro-current-exception-handler)))
             (if (%mc-eh-trampoline-fast? cur-eh)
                 (begin
                   (%mark-win-push-raw! st key val '())
                   (let () (declare (inlining-limit 0)) (%mark-run-thunk-and-pop! thunk)))
                 (%mark-dispatch #f key val thunk)))))
        (let ((cur-eh (macro-current-exception-handler)))
          (cond
            ((%mc-eh-trampoline-fast? cur-eh)
             (%mark-win-push-raw! st key val '())
             (let () (declare (inlining-limit 0)) (%mark-run-thunk-and-pop! thunk)))
            ((and (fx= (%st-win-sp st) 0) (null? (%st-mc-tail st)))
             ;; Zero-closure, zero-allocation scoped top-level mark entry:
             ;; pushes an unwind-guard onto `win-slots` (enforcing I-STOP),
             ;; pushes the mark onto `mark-slots`, and pops both barrier-free.
             (let* ((thr (macro-current-thread))
                    (cur-denv (macro-thread-denv thr))
                    (entry-dw (macro-denv-dynwind cur-denv))
                    (tdenv (%mc-ensure-tramp-denv-fast st cur-denv cur-eh))
                    (tramp (%st-eh-tramp-proc st)))
               (macro-thread-denv-set! thr tdenv)
               (%mc-win-push-guard! st 'unwind-guard entry-dw (%st-barriers st) tramp)
               (%mark-win-push-raw! st key val '())
               (let ((res (let () (declare (inlining-limit 0))
                            (%mark-run-thunk-and-pop! thunk))))
                 (let ((cst (%tc-fast)))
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
             (let ((entry-dw (macro-denv-dynwind (macro-thread-denv (macro-current-thread))))
                   (kv (cons key val)))
               (macro-dynamic-bind
                exception-handler
                (%mc-make-cleanup-eh
                 cur-eh
                 entry-dw
                 (lambda ()
                   (let* ((cst (%tc-fast))
                          (saved (%st-marks cst))
                          (rest (%pop-mark-frame-by-id saved kv)))
                     (%st-marks-set! cst rest)
                     saved))
                 (lambda (saved)
                   (%st-marks-set! (%tc-fast) saved)))
                (lambda ()
                  (let* ((cst (%tc-fast))
                         (ms (%st-marks cst)))
                    (%st-mark-tail-set! cst (cons (cons kv (list kv)) ms))
                    (let () (declare (inlining-limit 0)) (%mark-run-thunk-and-pop! thunk))))))))))))

(define (%mark-dispatch-pair caller-r0 kv thunk)
  (%mark-dispatch caller-r0 (car kv) (cdr kv) thunk))

(define (%marks-dispatch caller-r0 kvs thunk)
  (##declare (not inline))
  (if (null? kvs)
      (thunk)
      (let ((st (%tc-fast)))
        (if (and %mark-pop-ra (eq? caller-r0 %mark-pop-ra))
            (cond
              ((fx> (%st-mark-sp st) 0)
               (%mark-win-replace-top-many! st kvs)
               (thunk))
              ((pair? (%st-mark-tail st))
               (let* ((ms (%st-mark-tail st))
                      (top (car ms)))
                 (%st-mark-tail-set!
                  st
                  (cons (cons (car top) (%alist-replace-many (cdr top) kvs))
                        (cdr ms)))
                 (thunk)))
              (else
               (%marks-dispatch #f kvs thunk)))
            (let ((cur-eh (macro-current-exception-handler))
                  (merged (%alist-replace-many '() kvs)))
              (cond
                ((%mc-eh-trampoline-fast? cur-eh)
                 (%mark-win-push-raw! st (caar merged) (cdar merged) (cdr merged))
                 (let () (declare (inlining-limit 0)) (%mark-run-thunk-and-pop! thunk)))
                ((and (fx= (%st-win-sp st) 0) (null? (%st-mc-tail st)))
                 (let* ((thr (macro-current-thread))
                        (cur-denv (macro-thread-denv thr))
                        (entry-dw (macro-denv-dynwind cur-denv))
                        (tdenv (%mc-ensure-tramp-denv-fast st cur-denv cur-eh))
                        (tramp (%st-eh-tramp-proc st)))
                   (macro-thread-denv-set! thr tdenv)
                   (%mc-win-push-guard! st 'unwind-guard entry-dw (%st-barriers st) tramp)
                   (%mark-win-push-raw! st (caar merged) (cdar merged) (cdr merged))
                   (let ((res (let () (declare (inlining-limit 0))
                                (%mark-run-thunk-and-pop! thunk))))
                     (let ((cst (%tc-fast)))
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
                              (saved (%st-marks cst))
                              (rest (%pop-mark-frame-by-id saved kvs)))
                         (%st-marks-set! cst rest)
                         saved))
                     (lambda (saved)
                       (%st-marks-set! (%tc-fast) saved)))
                    (lambda ()
                      (let* ((cst (%tc-fast))
                             (ms (%st-marks cst)))
                        (%st-mark-tail-set! cst (cons (cons kvs merged) ms))
                        (let () (declare (inlining-limit 0)) (%mark-run-thunk-and-pop! thunk)))))))))))))

(define %call-with-continuation-mark #f)
(set! %call-with-continuation-mark
  (lambda (key val thunk)
    (macro-if-c-compiled
     (let ((r0 (let () (##declare (not interrupts-enabled)) (##c-code "___RESULT = ___R0;"))))
       (%mark-dispatch r0 key val thunk))
     (##tail-call-with-r0 %mark-dispatch-pair (cons key val) thunk))))

(define %call-with-continuation-marks #f)
(set! %call-with-continuation-marks
  (lambda (kvs thunk)
    (macro-if-c-compiled
     (let ((r0 (let () (##declare (not interrupts-enabled)) (##c-code "___RESULT = ___R0;"))))
       (%marks-dispatch r0 kvs thunk))
     (##tail-call-with-r0 %marks-dispatch kvs thunk))))

;; Capture the exact Gambit C return label of `(thunk)` inside `%mark-push-and-run!`
;; once at module load time so tail-recursive `with-continuation-mark` and
;; `call-with-immediate-continuation-mark` are O(1) and tail-exact.
(%call-with-continuation-mark
 '%srfi226-init
 #t
 (lambda ()
   (##tail-call-with-r0
    (lambda (r0 _ __) (set! %mark-pop-ra r0))
    #f
    #f)))

(define (%marks-tail-matches-prefix? xs stop)
  (let loop ((a xs) (b stop))
    (cond
      ((null? a) #t)
      ((null? b) #f)
      ((eq? (car a) (car b)) (loop (cdr a) (cdr b)))
      (else #f))))

;; Exact prompt-tag mark slicing on captured continuations (handles both raw
;; tail-shared mark lists and copied composable/non-composable mark prefixes,
;; including nested multi-shot self-replay with repeated frames).
(define (%marks-slice-until-stop marks stop)
  (if (null? stop)
      marks
      (let loop ((xs marks) (acc '()))
        (cond
          ((null? xs) marks)
          ((or (eq? xs stop) (%marks-tail-matches-prefix? xs stop))
           (reverse acc))
          (else
           (loop (cdr xs) (cons (car xs) acc)))))))

(define (%list-prefix-len xs stop-tail)
  (let loop ((cur xs) (n 0))
    (cond
      ((eq? cur stop-tail) n)
      ((null? cur) #f)
      (else (loop (cdr cur) (fx+ n 1))))))

(define (%take-n-frames xs n)
  (let loop ((cur xs) (k n) (acc '()))
    (if (or (fx<= k 0) (null? cur))
        (reverse acc)
        (loop (cdr cur) (fx- k 1) (cons (car cur) acc)))))

;; Record intermediate prompt boundaries in `prefix` as `(tag . frame-count)`
;; relative to live `all-marks`. Zero allocation when `prefix` is empty.
(define (%collect-prompt-stops-live prefix all-marks)
  (if (null? prefix)
      '()
      (let loop ((fs prefix) (acc '()))
        (if (null? fs)
            (reverse acc)
            (let ((f (car fs)))
              (if (eq? (%pf-kind f) 'prompt)
                  (let ((n (%list-prefix-len all-marks (%pf-marks f))))
                    (loop (cdr fs)
                          (if n (cons (cons (%pf-tag f) n) acc) acc)))
                  (loop (cdr fs) acc)))))))

;; Record intermediate prompt boundaries in `prefix` as `(tag . frame-count)`
;; relative to captured `marks` (handles both raw `eq?`-shared tails and
;; relativized copied mark prefixes).
(define (%collect-prompt-stops-captured prefix marks)
  (if (null? prefix)
      '()
      (let ((total (length marks)))
        (let loop ((fs prefix) (acc '()))
          (if (null? fs)
              (reverse acc)
              (let ((f (car fs)))
                (if (eq? (%pf-kind f) 'prompt)
                    (let* ((pfm (%pf-marks f))
                           (n (or (%list-prefix-len marks pfm)
                                  (let ((d (fx- total (length pfm))))
                                    (if (fx< d 0) 0 d)))))
                      (loop (cdr fs) (cons (cons (%pf-tag f) n) acc)))
                    (loop (cdr fs) acc))))))))

;; Slice a `continuation-mark-set`'s frames up to the nearest recorded
;; intermediate prompt matching `tag`, if any (SRFI 226 §Continuation Marks).
(define (%mark-set-frames-for-tag ms tag)
  (let ((prompts (%ms-prompts-fast ms))
        (frames (%ms-frames-fast ms)))
    (if (null? prompts)
        frames
        (let ((hit (assq tag prompts)))
          (if hit
              (%take-n-frames frames (cdr hit))
              frames)))))

;; Collect intermediate prompt stops directly from `win-slots[sp-1 .. stop-idx+1]`
;; without freezing the shadow window.
(define (%collect-prompt-stops-win slots sp stop-idx all-marks acc)
  (let loop ((i (fx- sp 1)) (res acc))
    (if (fx<= i stop-idx)
        res
        (let ((b (fx* i 9)))
          (if (eq? (##vector-ref slots b) 'prompt)
              (let ((n (%list-prefix-len all-marks (##vector-ref slots (fx+ b 4)))))
                (loop (fx- i 1)
                      (if n (cons (cons (##vector-ref slots (fx+ b 1)) n) res) res)))
              (loop (fx- i 1) res))))))

(define (current-continuation-marks #!optional (tag %default-prompt-tag))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "current-continuation-marks: expected continuation-prompt-tag" tag))
  (let* ((st (%tc-fast))
         (sp (%st-win-sp st))
         (tail (%st-mc-tail st))
         (all-marks (%st-marks st)))
    (if (fx= sp 0)
        (cond
          ((or (null? tail)
               (and (eq? (%pf-kind (car tail)) 'unwind-guard) (null? (cdr tail))))
           (%make-mark-set-2 all-marks '()))
          ((and (eq? (%pf-kind (car tail)) 'prompt)
                (eq? (%pf-tag (car tail)) tag))
           (%make-mark-set-2 (%list-prefix-until-fast all-marks (%pf-marks (car tail))) '()))
          (else
           (let ((found (%mc-find-tail-slow tail tag)))
             (if found
                 (%make-mark-set-2 (%list-prefix-until-fast all-marks (%pf-marks (cadr found)))
                                   (%collect-prompt-stops-live (car found) all-marks))
                 (%make-mark-set-2 all-marks
                                   (%collect-prompt-stops-live tail all-marks))))))
        (let* ((slots (%st-win-slots st))
               (top-b (fx* (fx- sp 1) 9))
               (top-k (##vector-ref slots top-b)))
          (cond
            ((and (fx= sp 1) (eq? top-k 'unwind-guard) (null? tail))
             (%make-mark-set-2 all-marks '()))
            ((and (eq? top-k 'prompt) (eq? (##vector-ref slots (fx+ top-b 1)) tag))
             (%make-mark-set-2
              (%list-prefix-until-fast all-marks (##vector-ref slots (fx+ top-b 4)))
              '()))
            (else
             (let ((widx (%mc-win-find-prompt-idx st 'prompt tag)))
               (if (fx>= widx 0)
                   (let* ((wb (fx* widx 9))
                          (stop-m (##vector-ref slots (fx+ wb 4)))
                          (stops (reverse (%collect-prompt-stops-win slots sp widx all-marks '()))))
                     (%make-mark-set-2 (%list-prefix-until-fast all-marks stop-m) stops))
                   (let ((found (%mc-find-tail-slow tail tag))
                         (win-rev (%collect-prompt-stops-win slots sp -1 all-marks '())))
                     (if found
                         (let ((tail-stops (%collect-prompt-stops-live (car found) all-marks)))
                           (%make-mark-set-2
                            (%list-prefix-until-fast all-marks (%pf-marks (cadr found)))
                            (append (reverse win-rev) tail-stops)))
                         (let ((tail-stops (%collect-prompt-stops-live tail all-marks)))
                           (%make-mark-set-2
                            all-marks
                            (append (reverse win-rev) tail-stops)))))))))))))

;; Torn-free lock-free mark inspection for a continuation cell (concurrently
;; linearizable against one-shot consumption clearing).
(define (%cell-continuation-marks cell tag)
  (let ((st1 (%osc-load-state cell)))
    (if (fx= st1 %CONT-ONE-SHOT-CONSUMED)
        (%make-mark-set '() '())
        (let* ((marks (%osc-load-marks-acq cell))
               (prefix (%osc-load-prefix-acq cell)))
          (if (and (fx= st1 %CONT-ONE-SHOT-LIVE)
                   (fx= (%osc-load-state-seq cell) %CONT-ONE-SHOT-CONSUMED))
              (%make-mark-set '() '())
              (if (null? prefix)
                  (%make-mark-set marks '())
                  (let ((found (%mc-find-tail-slow prefix tag)))
                    (if found
                        (let ((sliced (%marks-slice-until-stop marks (%pf-marks (cadr found)))))
                          (%make-mark-set sliced
                                          (%collect-prompt-stops-captured (car found) sliced)))
                        (%make-mark-set marks
                                        (%collect-prompt-stops-captured prefix marks))))))))))

(define (continuation-marks cont #!optional (tag %default-prompt-tag))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "continuation-marks: expected continuation-prompt-tag" tag))
  (cond
    ((continuation-mark-set? cont) cont)
    ((%extract-any-cont-cell cont)
     => (lambda (cell) (%cell-continuation-marks cell tag)))
    ((or (not cont) (##continuation? cont))
     (current-continuation-marks tag))
    (else
     (error "continuation-marks: expected continuation or continuation-mark-set" cont))))

(define (one-shot-continuation-marks cont #!optional (tag %default-prompt-tag))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "one-shot-continuation-marks: expected continuation-prompt-tag" tag))
  (let ((cell (%extract-one-shot-cell cont)))
    (if (not cell)
        (error "one-shot-continuation-marks: expected one-shot continuation" cont)
        (%cell-continuation-marks cell tag))))

(define (continuation-mark-set->list mark-set key #!optional (tag %default-prompt-tag))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "continuation-mark-set->list: expected continuation-prompt-tag" tag))
  (let ((frames (if (continuation-mark-set? mark-set)
                    (%mark-set-frames-for-tag mark-set tag)
                    (%mark-set-frames-for-tag (continuation-marks mark-set tag) tag))))
    (let loop ((fs frames) (acc '()))
      (if (null? fs)
          (reverse acc)
          (let ((entry (assq key (cdar fs))))
            (loop (cdr fs)
                  (if entry (cons (cdr entry) acc) acc)))))))

(define (continuation-mark-set->list* mark-set key-list
                                      #!optional
                                      (none-v #f)
                                      (tag %default-prompt-tag))
  (if (not (list? key-list))
      (error "continuation-mark-set->list*: expected proper list of keys" key-list))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "continuation-mark-set->list*: expected continuation-prompt-tag" tag))
  (let ((frames (if (continuation-mark-set? mark-set)
                    (%mark-set-frames-for-tag mark-set tag)
                    (%mark-set-frames-for-tag (continuation-marks mark-set tag) tag)))
        (n (length key-list)))
    (let loop ((fs frames) (acc '()))
      (if (null? fs)
          (reverse acc)
          (let ((alist (cdar fs))
                (vec (make-vector n none-v))
                (found? #f))
            (let kloop ((ks key-list) (i 0))
              (if (pair? ks)
                  (let ((entry (assq (car ks) alist)))
                    (if entry
                        (begin
                          (vector-set! vec i (cdr entry))
                          (set! found? #t)))
                    (kloop (cdr ks) (fx+ i 1)))))
            (loop (cdr fs)
                  (if found? (cons vec acc) acc)))))))

(define (continuation-mark-set->iterator mark-set key-list
                                         #!optional
                                         (none-v #f)
                                         (tag %default-prompt-tag))
  (let ((lst (continuation-mark-set->list* mark-set key-list none-v tag)))
    (let make-iter ((xs lst))
      (lambda ()
        (if (null? xs)
            (values #f
                    (lambda ()
                      (error "continuation-mark-set->iterator: attempt to iterate past the end")))
            (values (car xs) (make-iter (cdr xs))))))))

(define (continuation-mark-set-first mark-set key
                                     #!optional
                                     (none-v #f)
                                     (tag %default-prompt-tag))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "continuation-mark-set-first: expected continuation-prompt-tag" tag))
  (cond
    ((not mark-set)
     ;; Zero-allocation, zero-freeze live-stack scan: by Invariant I-STOP every
     ;; frame in `mark-slots[0..mark_sp-1]` is strictly innermost to every prompt
     ;; in `win-slots` and `mc_tail`, so an L1 hit returns immediately without
     ;; even searching for `tag`; on miss, scan `mark-tail` down to `stop`.
     (let* ((st (%tc-fast))
            (msp (%st-mark-sp st))
            (wh (if (fx> msp 0)
                    (let* ((mslots (%st-mark-slots st))
                           (top-b (fx* (fx- msp 1) 3)))
                      (if (eq? (##vector-ref mslots top-b) key)
                          (##vector-ref mslots (fx+ top-b 1))
                          (%mark-win-find-first st key)))
                    %ABSENT)))
       (if (not (eq? wh %ABSENT))
           wh
           (let ((mt (%st-mark-tail st)))
             (if (null? mt)
                 none-v
                 (let* ((sp (%st-win-sp st))
                        (widx (if (fx> sp 0) (%mc-win-find-prompt-idx st 'prompt tag) -1))
                        (stop (if (fx>= widx 0)
                                  (##vector-ref (%st-win-slots st) (fx+ (fx* widx 9) 4))
                                  (let ((mc (%st-mc-tail st)))
                                    (cond
                                      ((or (null? mc)
                                           (and (eq? (%pf-kind (car mc)) 'unwind-guard) (null? (cdr mc))))
                                       '())
                                      ((and (eq? (%pf-kind (car mc)) 'prompt)
                                            (eq? (%pf-tag (car mc)) tag))
                                       (%pf-marks (car mc)))
                                      (else
                                       (let ((found (%mc-find-tail-slow mc tag)))
                                         (if found (%pf-marks (cadr found)) '()))))))))
                   (let loop ((fs mt))
                     (if (or (null? fs) (eq? fs stop))
                         none-v
                         (let ((al (cdar fs)))
                           (if (and (pair? al) (eq? (caar al) key))
                               (cdar al)
                               (let ((entry (and (pair? al) (assq key (cdr al)))))
                                 (if entry (cdr entry) (loop (cdr fs))))))))))))))
    ((continuation-mark-set? mark-set)
     (let ((frames (if (null? (%ms-prompts-fast mark-set))
                       (%ms-frames-fast mark-set)
                       (%mark-set-frames-for-tag mark-set tag))))
       (let loop ((fs frames))
         (if (null? fs)
             none-v
             (let ((al (cdar fs)))
               (if (and (pair? al) (eq? (caar al) key))
                   (cdar al)
                   (let ((entry (and (pair? al) (assq key (cdr al)))))
                     (if entry (cdr entry) (loop (cdr fs))))))))))
    (else
     (let ((frames (%mark-set-frames-for-tag (continuation-marks mark-set tag) tag)))
       (let loop ((fs frames))
         (if (null? fs)
             none-v
             (let ((al (cdar fs)))
               (if (and (pair? al) (eq? (caar al) key))
                   (cdar al)
                   (let ((entry (and (pair? al) (assq key (cdr al)))))
                     (if entry (cdr entry) (loop (cdr fs))))))))))))

(define (%immediate-mark-dispatch-3 caller-r0 key default proc)
  (if (not (procedure? proc))
      (error "call-with-immediate-continuation-mark: expected procedure" proc))
  (if (and %mark-pop-ra (eq? caller-r0 %mark-pop-ra))
      (let ((st (%tc-fast)))
        (if (fx> (%st-mark-sp st) 0)
            (proc (%mark-win-lookup-top st key default))
            (let ((mt (%st-mark-tail st)))
              (if (pair? mt)
                  (let ((al (cdar mt)))
                    (if (and (pair? al) (eq? (caar al) key))
                        (proc (cdar al))
                        (let ((entry (and (pair? al) (assq key (cdr al)))))
                          (proc (if entry (cdr entry) default)))))
                  (proc default)))))
      (proc default)))

(define (%immediate-mark-dispatch-default-f caller-r0 key proc)
  (%immediate-mark-dispatch-3 caller-r0 key #f proc))

(define (%immediate-mark-dispatch caller-r0 kd proc)
  (%immediate-mark-dispatch-3 caller-r0 (car kd) (cdr kd) proc))

(define call-with-immediate-continuation-mark #f)
(set! call-with-immediate-continuation-mark
  (lambda (key proc #!optional (default #f))
    (macro-if-c-compiled
     (let ((r0 (let () (##declare (not interrupts-enabled)) (##c-code "___RESULT = ___R0;"))))
       (%immediate-mark-dispatch-3 r0 key default proc))
     (begin
       (if (not (procedure? proc))
           (error "call-with-immediate-continuation-mark: expected procedure" proc))
       (if (eq? default #f)
           (##tail-call-with-r0 %immediate-mark-dispatch-default-f key proc)
           (##tail-call-with-r0 %immediate-mark-dispatch (cons key default) proc))))))

;;;============================================================================
