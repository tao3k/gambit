;;;============================================================================

;;; File: "joinset.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Structured Dynamic Task Set (fiber-join-set)

;;;----------------------------------------------------------------------------
;;; Structured Dynamic Task Set (fiber-join-set)
;;;
;;; Dynamically spawns an unbounded set of tasks, streams completed results in
;;; completion order via `fiber-join-set-join-next!` / `try-join-next!`, and
;;; guarantees zero-orphan cancellation + complete drain on `abort-all!` and
;;; `with-fiber-join-set` exit.

(define-type fiber-join-set
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000001B
  constructor: %make-fiber-join-set
  predicate: fiber-join-set?
  (lock       %fjs-lock)
  (pending    %fjs-pending)                       ;; fxatom: active + buffered done results
  (done-head  %fjs-done-head %fjs-done-head-set!) ;; FIFO head of ((tag . val) . next)
  (done-tail  %fjs-done-tail %fjs-done-tail-set!) ;; FIFO tail
  (whead      %fjs-whead     %fjs-whead-set!)     ;; FIFO list of %fiber-k or #(est fk 'timeout)
  (wtail      %fjs-wtail     %fjs-wtail-set!)
  (cancel-tok %fjs-cancel-tok)                    ;; fiber-cancel-token for abort-all!
  (sel-rx     %fjs-sel-rx    %fjs-sel-rx-set!))   ;; list of 4-state fiber-select entries

(define (make-fiber-join-set)
  (%make-fiber-join-set
   (%make-fxatom 0)
   (%make-fxatom 0)
   #f
   #f
   #f
   #f
   (make-fiber-cancel-token)
   '()))

(define (fiber-join-set-cancel-token js)
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-cancel-token: expected fiber-join-set" js))
  (%fjs-cancel-tok js))

(define (fiber-join-set-len js)
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-len: expected fiber-join-set" js))
  (%fxatom-load-acq (%fjs-pending js)))

(define (fiber-join-set-empty? js)
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-empty?: expected fiber-join-set" js))
  (fx= (%fxatom-load-acq (%fjs-pending js)) 0))

(define (%fjs-push-result! js tag val)
  (let ((lock (%fjs-lock js))
        (cell (cons (cons tag val) #f))
        (wfk #f)
        (sel #f)
        (early? #f))
    (%spin-lock! lock)
    (let ((t (%fjs-done-tail js)))
      (if t
          (set-cdr! t cell)
          (%fjs-done-head-set! js cell))
      (%fjs-done-tail-set! js cell))
    (let lp ()
      (let ((h (%fjs-whead js)))
        (if h
            (let ((item (car h))
                  (nxt (cdr h)))
              (%fjs-whead-set! js nxt)
              (if (not nxt) (%fjs-wtail-set! js #f))
              (if (%fiber-k? item)
                  (set! wfk item)
                  (let ((c (%timed-entry-claim! item)))
                    (cond
                      ((eq? c 'early) (set! early? #t))
                      ((%fiber-k? c) (set! wfk c))
                      (else (lp))))))
            (let ((sr (%fjs-sel-rx js)))
              (if (pair? sr)
                  (begin
                    (set! sel (car sr))
                    (%fjs-sel-rx-set! js (cdr sr))))))))
    (%spin-unlock! lock)
    (cond
      (wfk
       (%fk-val-set! wfk #t)
       (%wake-fk! wfk))
      (sel
       (let retry ((e sel))
         (if (not (%ch-sel-wake-entry! e))
             (let ((next-sel #f))
               (%spin-lock! lock)
               (let ((sr (%fjs-sel-rx js)))
                 (if (pair? sr)
                     (begin
                       (set! next-sel (car sr))
                       (%fjs-sel-rx-set! js (cdr sr)))))
               (%spin-unlock! lock)
               (if next-sel (retry next-sel)))))))))

(define (%fjs-wake-all! ws)
  (%wake-waiter-list! ws #t))

(define (%fjs-unlink-entry! js entry)
  (let ((lock (%fjs-lock js)))
    (%spin-lock! lock)
    (let lp ((cur (%fjs-whead js)) (prev #f))
      (cond
        ((not cur) #!void)
        ((eq? (car cur) entry)
         (let ((nxt (cdr cur)))
           (if prev
               (set-cdr! prev nxt)
               (%fjs-whead-set! js nxt))
           (if (not nxt)
               (%fjs-wtail-set! js prev))))
        (else (lp (cdr cur) cur))))
    (%spin-unlock! lock)))

(define (%fjs-pop-locked! js)
  (let ((h (%fjs-done-head js)))
    (if h
        (let ((nxt (cdr h))
              (res (car h)))
          (%fjs-done-head-set! js nxt)
          (if (not nxt) (%fjs-done-tail-set! js #f))
          (let ((prev (%fxatom-sub-acqrel! (%fjs-pending js) 1)))
            (if (fx= prev 1)
                ;; Pending just hit 0: drain any concurrent join-next! & fiber-select waiters
                (let ((wh (%fjs-whead js))
                      (sels (%fjs-sel-rx js)))
                  (%fjs-whead-set! js #f)
                  (%fjs-wtail-set! js #f)
                  (if (pair? sels) (%fjs-sel-rx-set! js '()))
                  (cons res (%drain-mixed-waiters! wh sels)))
                (cons res '()))))
        #f)))

;; Non-blocking select helper for fiber-join-set: returns next completed result
;; (re-raising on task error), #!eof iff pending == 0, or `empty` if tasks remain
;; in flight with no buffered completion yet.
(define (%fjs-try-select-recv! js empty)
  (let ((lock (%fjs-lock js))
        (popped #f)
        (eof? #f))
    (%spin-lock! lock)
    (set! popped (%fjs-pop-locked! js))
    (if (and (not popped) (fx= (%fxatom-load-acq (%fjs-pending js)) 0))
        (set! eof? #t))
    (%spin-unlock! lock)
    (cond
      (popped
       (let ((res (car popped))
             (woken (cdr popped)))
         (if (pair? woken) (%fjs-wake-all! woken))
         (if (eq? (car res) 'ok)
             (cdr res)
             (raise (cdr res)))))
      (eof? #!eof)
      (else empty))))

(define (%fjs-select-ready? js)
  (let ((lock (%fjs-lock js))
        (ready? #f))
    (%spin-lock! lock)
    (if (or (%fjs-done-head js)
            (fx= (%fxatom-load-acq (%fjs-pending js)) 0))
        (set! ready? #t))
    (%spin-unlock! lock)
    ready?))

(define (fiber-join-set-spawn! js thunk)
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-spawn!: expected fiber-join-set" js))
  (if (not (procedure? thunk))
      (error "fiber-join-set-spawn!: expected procedure" thunk))
  (%current-wctx)
  (%fxatom-add-acqrel! (%fjs-pending js) 1)
  (fiber-spawn
   (lambda ()
     (let ((ok? #f)
           (out #f))
       (with-exception-catcher
        (lambda (e)
          (%fjs-push-result! js 'err e))
        (lambda ()
          (set! out (thunk))
          (set! ok? #t)))
       (if ok?
           (%fjs-push-result! js 'ok out)))))
  #!void)

;; Spawn a proper list or vector of thunks into `js`, reserving `pending += count`
;; with a single atomic add before launching tasks. Returns `count`.
(define (fiber-join-set-spawn-batch! js thunks)
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-spawn-batch!: expected fiber-join-set" js))
  (let* ((is-vec? (vector? thunks))
         (count
          (if is-vec?
              (let ((n (vector-length thunks)))
                (let chk ((i 0))
                  (if (fx< i n)
                      (if (procedure? (vector-ref thunks i))
                          (chk (fx+ i 1))
                          (error "fiber-join-set-spawn-batch!: expected vector of procedures" thunks))
                      n)))
              (let chk ((xs thunks) (n 0))
                (cond
                  ((null? xs) n)
                  ((and (pair? xs) (procedure? (car xs)))
                   (chk (cdr xs) (fx+ n 1)))
                  (else
                   (error "fiber-join-set-spawn-batch!: expected proper list or vector of procedures" thunks)))))))
    (if (fx> count 0)
        (begin
          (%current-wctx)
          (%fxatom-add-acqrel! (%fjs-pending js) count)
          (if is-vec?
              (let slp ((i 0))
                (if (fx< i count)
                    (let ((fn (vector-ref thunks i)))
                      (fiber-spawn
                       (lambda ()
                         (let ((ok? #f)
                               (out #f))
                           (with-exception-catcher
                            (lambda (e)
                              (%fjs-push-result! js 'err e))
                            (lambda ()
                              (set! out (fn))
                              (set! ok? #t)))
                           (if ok?
                               (%fjs-push-result! js 'ok out)))))
                      (slp (fx+ i 1)))))
              (let slp ((xs thunks))
                (if (pair? xs)
                    (let ((fn (car xs)))
                      (fiber-spawn
                       (lambda ()
                         (let ((ok? #f)
                               (out #f))
                           (with-exception-catcher
                            (lambda (e)
                              (%fjs-push-result! js 'err e))
                            (lambda ()
                              (set! out (fn))
                              (set! ok? #t)))
                           (if ok?
                               (%fjs-push-result! js 'ok out)))))
                      (slp (cdr xs))))))))
    count))

;; Non-blocking exception-safe batch drain of currently completed results in
;; completion order (up to optional `max-count`). Stops before an error node if
;; prior OK results were collected (preserving zero-loss order), or pops and
;; re-raises a leading error node.
(define (fiber-join-set-drain-ready! js #!optional (max-count #f))
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-drain-ready!: expected fiber-join-set" js))
  (if (and max-count (or (not (fixnum? max-count)) (fx< max-count 0)))
      (error "fiber-join-set-drain-ready!: expected non-negative fixnum max-count or #f" max-count))
  (cond
    ((and max-count (fx= max-count 0)) '())
    ((fx= (%fxatom-load-acq (%fjs-pending js)) 0) '())
    (else
     (let ((lock (%fjs-lock js))
           (acc '())
           (popped 0)
           (has-err? #f)
           (err-val #f)
           (woken '()))
       (%spin-lock! lock)
       (let lp ()
         (let ((h (%fjs-done-head js)))
           (if (and h (or (not max-count) (fx< popped max-count)))
               (let ((res (car h)))
                 (if (eq? (car res) 'ok)
                     (let ((nxt (cdr h)))
                       (%fjs-done-head-set! js nxt)
                       (if (not nxt) (%fjs-done-tail-set! js #f))
                       (set! acc (cons (cdr res) acc))
                       (set! popped (fx+ popped 1))
                       (lp))
                     (if (fx= popped 0)
                         (let ((nxt (cdr h)))
                           (%fjs-done-head-set! js nxt)
                           (if (not nxt) (%fjs-done-tail-set! js #f))
                           (set! has-err? #t)
                           (set! err-val (cdr res))
                           (set! popped 1))))))))
       (if (fx> popped 0)
           (let ((prev (%fxatom-sub-acqrel! (%fjs-pending js) popped)))
             (if (fx= prev popped)
                 (let ((wh (%fjs-whead js))
                       (sels (%fjs-sel-rx js)))
                   (%fjs-whead-set! js #f)
                   (%fjs-wtail-set! js #f)
                   (if (pair? sels) (%fjs-sel-rx-set! js '()))
                   (set! woken (%drain-mixed-waiters! wh sels))))))
       (%spin-unlock! lock)
       (if (pair? woken) (%fjs-wake-all! woken))
       (if has-err?
           (raise err-val)
           (reverse acc))))))

(define (fiber-join-set-try-join-next! js #!optional (empty-val #f))
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-try-join-next!: expected fiber-join-set" js))
  (let ((lock (%fjs-lock js))
        (popped #f))
    (%spin-lock! lock)
    (set! popped (%fjs-pop-locked! js))
    (%spin-unlock! lock)
    (if popped
        (let ((res (car popped))
              (woken (cdr popped)))
          (if (pair? woken) (%fjs-wake-all! woken))
          (if (eq? (car res) 'ok)
              (cdr res)
              (raise (cdr res))))
        empty-val)))

(define (%fjs-park-on-sched! ctx raw-k js)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%fjs-lock js))
         (popped #f)
         (empty? #f)
         (parked? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (set! popped (%fjs-pop-locked! js))
    (cond
      (popped #!void)
      ((fx= (%fxatom-load-acq (%fjs-pending js)) 0)
       (set! empty? #t))
      (else
       (let ((cell (cons fk #f))
             (t (%fjs-wtail js)))
         (if t
             (set-cdr! t cell)
             (%fjs-whead-set! js cell))
         (%fjs-wtail-set! js cell)
         (set! parked? #t))))
    (%spin-unlock! lock)
    (if parked?
        (%sched-switch-next! ctx)
        (begin
          (if (and popped (pair? (cdr popped)))
              (%fjs-wake-all! (cdr popped)))
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k (if empty? 'empty (cons 'res (car popped))))))))

(define (%fjs-park-cont! raw-k js)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fjs-park-on-sched! ctx raw-k js)))

(define (%fjs-park-timeout-on-sched! ctx raw-k args)
  (let* ((js (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (lock (%fjs-lock js))
         (popped #f)
         (empty? #f)
         (parked? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (set! popped (%fjs-pop-locked! js))
    (cond
      (popped #!void)
      ((fx= (%fxatom-load-acq (%fjs-pending js)) 0)
       (set! empty? #t))
      (else
       (let ((cell (cons entry #f))
             (t (%fjs-wtail js)))
         (if t
             (set-cdr! t cell)
             (%fjs-whead-set! js cell))
         (%fjs-wtail-set! js cell)
         (set! parked? #t))))
    (%spin-unlock! lock)
    (if (not parked?)
        (begin
          (if (and popped (pair? (cdr popped)))
              (%fjs-wake-all! (cdr popped)))
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k (if empty? 'empty (cons 'res (car popped)))))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (not (fx= prev 3))
                      (%fjs-unlink-entry! js entry))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (if (fx= prev 3) #t 'timeout)))))))))

(define (%fjs-park-timeout-cont! raw-k js info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fjs-park-timeout-on-sched! ctx raw-k (cons js info))))

(define (fiber-join-set-join-next! js #!optional (done-val #!eof))
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-join-next!: expected fiber-join-set" js))
  (let ((lock (%fjs-lock js)))
    (let loop ()
      (let ((popped #f)
            (empty? #f))
        (%spin-lock! lock)
        (set! popped (%fjs-pop-locked! js))
        (if (and (not popped) (fx= (%fxatom-load-acq (%fjs-pending js)) 0))
            (set! empty? #t))
        (%spin-unlock! lock)
        (cond
          (popped
           (let ((res (car popped))
                 (woken (cdr popped)))
             (if (pair? woken) (%fjs-wake-all! woken))
             (if (eq? (car res) 'ok)
                 (cdr res)
                 (raise (cdr res)))))
          (empty? done-val)
          ((%worker-ctx? (%carrier-wctx))
           (let ((r (##continuation-capture %fjs-park-cont! js)))
             (cond
               ((eq? r 'empty) done-val)
               ((and (pair? r) (eq? (car r) 'res))
                (let ((res (cdr r)))
                  (if (eq? (car res) 'ok)
                      (cdr res)
                      (raise (cdr res)))))
               (else (loop)))))
          (else
           (thread-yield!)
           (loop)))))))

(define (fiber-join-set-join-next-timeout! js timeout-secs
                                           #!optional (done-val #!eof) (timeout-val #f))
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-join-next-timeout!: expected fiber-join-set" js))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-join-set-join-next-timeout!: expected non-negative real timeout" timeout-secs))
  (let ((lock (%fjs-lock js))
        (deadline (if (= timeout-secs 0) 0.0 (+ (real-time) timeout-secs))))
    (let loop ()
      (let ((popped #f)
            (empty? #f))
        (%spin-lock! lock)
        (set! popped (%fjs-pop-locked! js))
        (if (and (not popped) (fx= (%fxatom-load-acq (%fjs-pending js)) 0))
            (set! empty? #t))
        (%spin-unlock! lock)
        (cond
          (popped
           (let ((res (car popped))
                 (woken (cdr popped)))
             (if (pair? woken) (%fjs-wake-all! woken))
             (if (eq? (car res) 'ok)
                 (cdr res)
                 (raise (cdr res)))))
          (empty? done-val)
          ((= timeout-secs 0) timeout-val)
          ((<= (- deadline (real-time)) 0.0) timeout-val)
          ((%worker-ctx? (%carrier-wctx))
           (let* ((entry (vector (%make-fxatom 0) #f 'timeout))
                  (tbox (cons #f #f))
                  (info (vector entry deadline tbox))
                  (r (##continuation-capture %fjs-park-timeout-cont! js info)))
             (if (car tbox)
                 (begin
                   (%timer-cancel! (car tbox))
                   (set-car! tbox #f)))
             (cond
               ((eq? r 'empty) done-val)
               ((eq? r 'timeout)
                (%fjs-unlink-entry! js entry)
                timeout-val)
               ((and (pair? r) (eq? (car r) 'res))
                (let ((res (cdr r)))
                  (if (eq? (car res) 'ok)
                      (cdr res)
                      (raise (cdr res)))))
               (else (loop)))))
          (else
           (thread-yield!)
           (loop)))))))

(define (fiber-join-set-abort-all! js)
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-abort-all!: expected fiber-join-set" js))
  (fiber-cancel-token-cancel! (%fjs-cancel-tok js))
  (let ((sentinel (list 'fjs-done)))
    (let drain ()
      (let ((r (with-exception-catcher
                (lambda (_) 'ignored)
                (lambda () (fiber-join-set-join-next! js sentinel)))))
        (if (not (eq? r sentinel))
            (drain)))))
  #!void)

;; Drain all remaining tasks in `js` in completion order, returning a list of
;; all results (including #f), re-raising on task failure, or returning
;; `timeout-val` if optional relative `timeout-secs` expires first.
(define (fiber-join-set-join-all! js #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-join-all!: expected fiber-join-set" js))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-join-set-join-all!: expected non-negative real timeout or #f" timeout-secs))
  (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
        (done-sent (list 'fjs-all-done))
        (to-sent (list 'fjs-all-to)))
    (let loop ((rev-acc '()))
      (let ((batch (fiber-join-set-drain-ready! js)))
        (let ((next-acc
               (let push ((bs batch) (a rev-acc))
                 (if (pair? bs)
                     (push (cdr bs) (cons (car bs) a))
                     a))))
          (cond
            ((fx= (%fxatom-load-acq (%fjs-pending js)) 0)
             (reverse next-acc))
            (deadline
             (let ((rem (- deadline (real-time))))
               (if (<= rem 0.0)
                   timeout-val
                   (let ((v (fiber-join-set-join-next-timeout! js rem done-sent to-sent)))
                     (cond
                       ((eq? v done-sent) (reverse next-acc))
                       ((eq? v to-sent) timeout-val)
                       (else (loop (cons v next-acc))))))))
            (else
             (let ((v (fiber-join-set-join-next! js done-sent)))
               (if (eq? v done-sent)
                   (reverse next-acc)
                   (loop (cons v next-acc)))))))))))

(define (with-fiber-join-set proc)
  (if (not (procedure? proc))
      (error "with-fiber-join-set: expected procedure" proc))
  (let ((js (make-fiber-join-set)))
    (with-finally
     (lambda () (proc js))
     (lambda () (fiber-join-set-abort-all! js)))))
