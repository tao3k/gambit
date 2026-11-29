;;;============================================================================

;;; File: "barriers.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Fiber Barrier, Condvar, Once, Latch, Permit-Storing Notify & One-Shot Channel

;;;----------------------------------------------------------------------------
;;; Reusable Multi-Generation Fiber Barrier (Exact Single-Leader Election)

(define-type fiber-barrier
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000B
  constructor: %make-fiber-barrier
  predicate: fiber-barrier?
  (parties   %fbar-parties)                      ;; fixnum >= 1
  (remaining %fbar-remaining %fbar-remaining-set!) ;; fixnum 1..parties
  (gen       %fbar-gen)                          ;; 128B-padded fxatom generation
  (lock      %fbar-lock)                         ;; fxatom spinlock
  (wait-q    %fbar-wait-q))                      ;; intrusive %wait-q

(define (make-fiber-barrier parties)
  (if (or (not (fixnum? parties)) (fx< parties 1))
      (error "make-fiber-barrier: expected positive fixnum parties" parties))
  (%make-fiber-barrier
   parties
   parties
   (%make-padded-fxatom 0)
   (%make-fxatom 0)
   (%make-wait-q #f #f)))

(define (%bar-park-cont! raw-k bar)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%fbar-lock bar))
         (wq (%fbar-wait-q bar)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (let ((rem (%fbar-remaining bar)))
      (if (fx= rem 1)
          (let ((woken '())
                (gen (%fbar-gen bar)))
            (%fbar-remaining-set! bar (%fbar-parties bar))
            (%fxatom-set-seq! gen (fx+ (##vector-ref gen 0) 1))
            (let drain ()
              (if (not (%wq-empty? wq))
                  (begin
                    (set! woken (cons (%wq-pop! wq) woken))
                    (drain))))
            (%spin-unlock! lock)
            (let wake ((ws woken))
              (if (pair? ws)
                  (let ((wfk (car ws)))
                    (%fk-val-set! wfk #f)
                    (%wake-fk! wfk)
                    (wake (cdr ws)))))
            (%free-fk! ctx fk)
            (if tc (%set-tc! tc))
            (##continuation-return raw-k #t))
          (begin
            (%fbar-remaining-set! bar (fx- rem 1))
            (%wq-push! wq fk)
            (%spin-unlock! lock)
            (%sched-switch-next! ctx))))))

(define (fiber-barrier-wait! bar)
  (if (not (fiber-barrier? bar))
      (error "fiber-barrier-wait!: expected fiber-barrier" bar))
  (cond
    ((fx= (%fbar-parties bar) 1)
     (%fxatom-add-acqrel! (%fbar-gen bar) 1)
     #t)
    ((%worker-ctx? (%carrier-wctx))
     (##continuation-capture %bar-park-cont! bar))
    (else
     (let ((lock (%fbar-lock bar))
           (gen (%fbar-gen bar))
           (wq (%fbar-wait-q bar))
           (leader? #f)
           (my-gen 0)
           (woken '()))
       (%spin-lock! lock)
       (set! my-gen (%fxatom-load-rlx gen))
       (let ((rem (%fbar-remaining bar)))
         (if (fx= rem 1)
             (begin
               (set! leader? #t)
               (%fbar-remaining-set! bar (%fbar-parties bar))
               (%fxatom-set-seq! gen (fx+ (##vector-ref gen 0) 1))
               (let drain ()
                 (if (not (%wq-empty? wq))
                     (begin
                       (set! woken (cons (%wq-pop! wq) woken))
                       (drain)))))
             (%fbar-remaining-set! bar (fx- rem 1))))
       (%spin-unlock! lock)
       (if leader?
           (begin
             (let wake ((ws woken))
               (if (pair? ws)
                   (let ((wfk (car ws)))
                     (%fk-val-set! wfk #f)
                     (%wake-fk! wfk)
                     (wake (cdr ws)))))
             #t)
           (let spin ()
             (thread-yield!)
             (if (fx= (%fxatom-load-acq gen) my-gen)
                 (spin)
                 #f)))))))

;;;----------------------------------------------------------------------------
;;; Fiber Condition Variable (5-State Unlock-Before-Park + Optional Timeout)
;;;
;;; Entry layout: (state-fxatom . fk)
;;;   0 = REGISTERING   (enqueued on cv before mutex unlock)
;;;   1 = PARKED        (fiber parked; signal or timeout wins CAS 1 -> 2)
;;;   2 = CLAIMED       (fk woken at most once; fk.val = #t signal, #f timeout)
;;;   3 = EARLY_SIGNAL  (signaled before park completed -> return #t)
;;;   4 = EARLY_TIMEOUT (timed out before park completed -> return #f)

(define-type fiber-condvar
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000D
  constructor: %make-fiber-condvar
  predicate: fiber-condvar?
  (lock %fcv-lock)
  (head %fcv-head %fcv-head-set!)
  (tail %fcv-tail %fcv-tail-set!))

(define (make-fiber-condvar)
  (%make-fiber-condvar (%make-fxatom 0) #f #f))

(define (%cv-enqueue! cv entry)
  (let ((lock (%fcv-lock cv))
        (cell (cons entry #f)))
    (%spin-lock! lock)
    (let ((t (%fcv-tail cv)))
      (if t
          (set-cdr! t cell)
          (%fcv-head-set! cv cell))
      (%fcv-tail-set! cv cell))
    (%spin-unlock! lock)))

(define (%cv-unlink! cv entry)
  (let ((lock (%fcv-lock cv)))
    (%spin-lock! lock)
    (let lp ((cur (%fcv-head cv)) (prev #f))
      (cond
        ((not cur) #!void)
        ((eq? (car cur) entry)
         (let ((nxt (cdr cur)))
           (if prev
               (set-cdr! prev nxt)
               (%fcv-head-set! cv nxt))
           (if (not nxt)
               (%fcv-tail-set! cv prev))))
        (else (lp (cdr cur) cur))))
    (%spin-unlock! lock)))

(define (%cv-signal-entry! entry)
  (let ((state (car entry)))
    (let loop ()
      (let ((s (%fxatom-load-seq state)))
        (cond
          ((fx= s 1)
           (if (fx= (%fxatom-cas-seq! state 1 2) 1)
               (let ((fk (cdr entry)))
                 (%fk-val-set! fk #t)
                 (%wake-fk! fk)
                 #t)
               (loop)))
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! state 0 3) 0)
               #t
               (loop)))
          (else #f))))))

(define (%cv-timeout-entry! entry)
  (let ((state (car entry)))
    (let loop ()
      (let ((s (%fxatom-load-seq state)))
        (cond
          ((fx= s 1)
           (if (fx= (%fxatom-cas-seq! state 1 2) 1)
               (let ((fk (cdr entry)))
                 (%fk-val-set! fk #f)
                 (%wake-fk! fk)
                 #t)
               (loop)))
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! state 0 4) 0)
               #t
               (loop)))
          (else #f))))))

(define (%cv-wait-park-cont! raw-k cv mtx info)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (car info))
         (timer-info (cdr info))
         (state (car entry))
         (deadline (and timer-info (car timer-info))))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (set-cdr! entry fk)
    ;; Enqueue entry (state=0) BEFORE unlocking mutex so no signal can be lost.
    (%cv-enqueue! cv entry)
    (fiber-mutex-unlock! mtx)
    (if deadline
        (set-cdr! timer-info (%timer-schedule! (%wctx-sched ctx) deadline 'cv-timeout entry)))
    (let ((prev (%fxatom-cas-seq! state 0 1)))
      (if (fx= prev 0)
          (%sched-switch-next! ctx)
          (begin
            (if (and timer-info (cdr timer-info))
                (begin
                  (%timer-cancel! (cdr timer-info))
                  (set-cdr! timer-info #f)))
            (%cv-unlink! cv entry)
            (%free-fk! ctx fk)
            (if tc (%set-tc! tc))
            (##continuation-return raw-k (fx= prev 3)))))))

;; Atomically release `mtx`, park on `cv` until signaled/broadcast (or optional
;; relative `timeout-secs` expires), and re-acquire `mtx` before returning.
;; Returns #t if woken by signal/broadcast, #f if timed out.
(define (fiber-condvar-wait! cv mtx #!optional (timeout-secs #f))
  (if (not (fiber-condvar? cv))
      (error "fiber-condvar-wait!: expected fiber-condvar" cv))
  (if (not (fiber-mutex? mtx))
      (error "fiber-condvar-wait!: expected fiber-mutex" mtx))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-condvar-wait!: expected non-negative real timeout or #f" timeout-secs))
  (if (fx= (%fxatom-load-acq (%fmtx-locked mtx)) 0)
      (error "fiber-condvar-wait!: mutex not locked" mtx))
  (cond
    ((and timeout-secs (= timeout-secs 0))
     (fiber-mutex-unlock! mtx)
     (if (%worker-ctx? (%carrier-wctx)) (fiber-yield) (thread-yield!))
     (fiber-mutex-lock! mtx)
     #f)
    ((%worker-ctx? (%carrier-wctx))
     (let* ((entry (cons (%make-fxatom 0) #f))
            (timer-info (if timeout-secs (cons (+ (real-time) timeout-secs) #f) #f))
            (info (cons entry timer-info))
            (signaled? (##continuation-capture %cv-wait-park-cont! cv mtx info)))
       (if (and timer-info (cdr timer-info))
           (begin
             (%timer-cancel! (cdr timer-info))
             (set-cdr! timer-info #f)))
       (if (not signaled?)
           (%cv-unlink! cv entry))
       (fiber-mutex-lock! mtx)
       signaled?))
    (else
     (let* ((state (%make-fxatom 0))
            (entry (cons state #f))
            (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
       (%cv-enqueue! cv entry)
       (fiber-mutex-unlock! mtx)
       (let spin ()
         (let ((s (%fxatom-load-acq state)))
           (cond
             ((fx= s 3)
              (fiber-mutex-lock! mtx)
              #t)
             ((and deadline (>= (real-time) deadline))
              (let ((prev (%fxatom-cas-seq! state 0 4)))
                (%cv-unlink! cv entry)
                (fiber-mutex-lock! mtx)
                (fx= prev 3)))
             (else
              (thread-yield!)
              (spin)))))))))

(define (fiber-condvar-signal! cv)
  (if (not (fiber-condvar? cv))
      (error "fiber-condvar-signal!: expected fiber-condvar" cv))
  (let ((lock (%fcv-lock cv)))
    (let loop ()
      (let ((entry #f))
        (%spin-lock! lock)
        (let ((h (%fcv-head cv)))
          (if h
              (let ((nxt (cdr h)))
                (set! entry (car h))
                (%fcv-head-set! cv nxt)
                (if (not nxt) (%fcv-tail-set! cv #f)))))
        (%spin-unlock! lock)
        (if entry
            (if (not (%cv-signal-entry! entry))
                (loop))))))
  #!void)

(define (fiber-condvar-broadcast! cv)
  (if (not (fiber-condvar? cv))
      (error "fiber-condvar-broadcast!: expected fiber-condvar" cv))
  (let ((lock (%fcv-lock cv))
        (all #f))
    (%spin-lock! lock)
    (set! all (%fcv-head cv))
    (%fcv-head-set! cv #f)
    (%fcv-tail-set! cv #f)
    (%spin-unlock! lock)
    (let wake ((cur all))
      (if cur
          (begin
            (%cv-signal-entry! (car cur))
            (wake (cdr cur))))))
  #!void)

;;;----------------------------------------------------------------------------
;;; Poison-Free Single-Initialization Cell (fiber-once)
;;;
;;; State encoding:
;;;   0 = UNINIT, 1 = RUNNING (unique CAS winner), 2 = DONE
;;; If the winning initializer raises or unwinds non-locally, state rolls back
;;; to 0 and all parked waiters are woken so the next caller retries cleanly.

(define-type fiber-once
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000F
  constructor: %make-fiber-once
  predicate: fiber-once?
  (state  %fonce-state)
  (val    %fonce-val %fonce-val-set!)
  (lock   %fonce-lock)
  (wait-q %fonce-wait-q))

(define (make-fiber-once)
  (%make-fiber-once
   (%make-padded-fxatom 0)
   #f
   (%make-fxatom 0)
   (%make-wait-q #f #f)))

(define (fiber-once-done? once)
  (if (not (fiber-once? once))
      (error "fiber-once-done?: expected fiber-once" once))
  (fx= (%fxatom-load-acq (%fonce-state once)) 2))

(define (%once-wake-all! once val)
  (let ((lock (%fonce-lock once))
        (wq (%fonce-wait-q once))
        (woken '()))
    (%spin-lock! lock)
    (let drain ()
      (if (not (%wq-empty? wq))
          (begin
            (set! woken (cons (%wq-pop! wq) woken))
            (drain))))
    (%spin-unlock! lock)
    (let wake ((ws woken))
      (if (pair? ws)
          (let ((fk (car ws)))
            (%fk-val-set! fk val)
            (%wake-fk! fk)
            (wake (cdr ws)))))))

(define (%once-park-cont! raw-k once)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (state (%fonce-state once))
         (lock (%fonce-lock once))
         (wq (%fonce-wait-q once)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (%seq-cst-fence!)
    (if (not (fx= (%fxatom-load-seq state) 1))
        (begin
          (%spin-unlock! lock)
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (##continuation-return raw-k 'retry))
        (begin
          (%wq-push! wq fk)
          (%spin-unlock! lock)
          (%sched-switch-next! ctx)))))

(define (fiber-once-call! once thunk)
  (if (not (fiber-once? once))
      (error "fiber-once-call!: expected fiber-once" once))
  (if (not (procedure? thunk))
      (error "fiber-once-call!: expected procedure" thunk))
  (let ((state (%fonce-state once)))
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (cond
          ((fx= s 2)
           (%fonce-val once))
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! state 0 1) 0)
               (let ((committed? #f)
                     (res #f))
                 (with-finally
                  (lambda ()
                    (set! res (thunk))
                    (%fonce-val-set! once res)
                    (%fxatom-set-seq! state 2)
                    (set! committed? #t)
                    (%once-wake-all! once #t)
                    res)
                  (lambda ()
                    (if (not committed?)
                        (begin
                          (%fxatom-set-seq! state 0)
                          (%once-wake-all! once #f))))))
               (loop)))
          (else
           (if (%worker-ctx? (%carrier-wctx))
               (##continuation-capture %once-park-cont! once)
               (thread-yield!))
           (loop)))))))

;;;----------------------------------------------------------------------------
;;; Lock-Free Countdown Latch (fiber-latch)
;;;
;;; Monotonic atomic countdown clamped at 0; crossing >0 -> 0 closes the
;;; broadcast unbuffered done-ch (composable with fiber-select & timeout:).

(define-type fiber-latch
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000010
  constructor: %make-fiber-latch
  predicate: fiber-latch?
  (count   %flatch-count)
  (done-ch %flatch-done-ch))

(define (make-fiber-latch initial-count)
  (if (or (not (fixnum? initial-count)) (fx< initial-count 0))
      (error "make-fiber-latch: expected non-negative fixnum count" initial-count))
  (let ((ch (make-fiber-channel 0)))
    (if (fx= initial-count 0)
        (fiber-channel-close! ch))
    (%make-fiber-latch (%make-padded-fxatom initial-count) ch)))

(define (fiber-latch-count latch)
  (if (not (fiber-latch? latch))
      (error "fiber-latch-count: expected fiber-latch" latch))
  (%fxatom-load-acq (%flatch-count latch)))

(define (fiber-latch-channel latch)
  (if (not (fiber-latch? latch))
      (error "fiber-latch-channel: expected fiber-latch" latch))
  (%flatch-done-ch latch))

(define (fiber-latch-count-down! latch #!optional (delta 1))
  (if (not (fiber-latch? latch))
      (error "fiber-latch-count-down!: expected fiber-latch" latch))
  (if (or (not (fixnum? delta)) (fx< delta 0))
      (error "fiber-latch-count-down!: expected non-negative fixnum delta" delta))
  (if (fx= delta 0)
      #f
      (let ((cnt (%flatch-count latch)))
        (let loop ()
          (let ((cur (%fxatom-load-acq cnt)))
            (if (fx= cur 0)
                #f
                (let ((nxt (if (fx<= cur delta) 0 (fx- cur delta))))
                  (if (fx= (%fxatom-cas-seq! cnt cur nxt) cur)
                      (if (fx= nxt 0)
                          (begin
                            (fiber-channel-close! (%flatch-done-ch latch))
                            #t)
                          #f)
                      (loop)))))))))

(define (fiber-latch-wait! latch)
  (if (not (fiber-latch? latch))
      (error "fiber-latch-wait!: expected fiber-latch" latch))
  (if (fx> (%fxatom-load-acq (%flatch-count latch)) 0)
      (fiber-recv! (%flatch-done-ch latch)))
  #!void)

;;;----------------------------------------------------------------------------
;;; Permit-Storing Event Notify (fiber-notify)
;;;
;;; Single-permit event notification supporting both `fiber-notify-one!` (stores
;;; at most one permit when no waiters are parked, or wakes one parked waiter)
;;; and `fiber-notify-waiters!` (wakes all currently parked waiters via monotonic
;;; broadcast generation without storing a lingering permit).

(define-type fiber-notify
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000016
  constructor: %make-fiber-notify
  predicate: fiber-notify?
  (mtx       %fnot-mtx)
  (cv        %fnot-cv)
  (stored    %fnot-stored    %fnot-stored-set!)
  (waiters   %fnot-waiters   %fnot-waiters-set!)
  (tickets   %fnot-tickets   %fnot-tickets-set!)
  (bcast-gen %fnot-bcast-gen %fnot-bcast-gen-set!))

(define (make-fiber-notify)
  (%make-fiber-notify (make-fiber-mutex) (make-fiber-condvar) #f 0 0 0))

(define (fiber-notify-one! n)
  (if (not (fiber-notify? n))
      (error "fiber-notify-one!: expected fiber-notify" n))
  (with-fiber-mutex
   (%fnot-mtx n)
   (lambda ()
     (if (fx< (%fnot-tickets n) (%fnot-waiters n))
         (begin
           (%fnot-tickets-set! n (fx+ (%fnot-tickets n) 1))
           (fiber-condvar-signal! (%fnot-cv n)))
         (%fnot-stored-set! n #t))))
  #!void)

(define (fiber-notify-waiters! n)
  (if (not (fiber-notify? n))
      (error "fiber-notify-waiters!: expected fiber-notify" n))
  (with-fiber-mutex
   (%fnot-mtx n)
   (lambda ()
     (if (fx> (%fnot-waiters n) 0)
         (begin
           (%fnot-bcast-gen-set! n (fx+ (%fnot-bcast-gen n) 1))
           (fiber-condvar-broadcast! (%fnot-cv n))))))
  #!void)

(define (fiber-notify-wait! n #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-notify? n))
      (error "fiber-notify-wait!: expected fiber-notify" n))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-notify-wait!: expected non-negative real timeout or #f" timeout-secs))
  (let ((mtx (%fnot-mtx n))
        (cv (%fnot-cv n))
        (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
    (with-fiber-mutex
     mtx
     (lambda ()
       (if (%fnot-stored n)
           (begin
             (%fnot-stored-set! n #f)
             #t)
           (let ((my-gen (%fnot-bcast-gen n))
                 (done? #f))
             (%fnot-waiters-set! n (fx+ (%fnot-waiters n) 1))
             (with-finally
              (lambda ()
                (let loop ()
                  (cond
                    ((fx> (%fnot-bcast-gen n) my-gen)
                     (set! done? #t)
                     (let ((w (fx- (%fnot-waiters n) 1)))
                       (%fnot-waiters-set! n w)
                       (if (fx> (%fnot-tickets n) w)
                           (%fnot-tickets-set! n w)))
                     #t)
                    ((fx> (%fnot-tickets n) 0)
                     (set! done? #t)
                     (%fnot-tickets-set! n (fx- (%fnot-tickets n) 1))
                     (%fnot-waiters-set! n (fx- (%fnot-waiters n) 1))
                     #t)
                    ((%fnot-stored n)
                     (set! done? #t)
                     (%fnot-stored-set! n #f)
                     (%fnot-waiters-set! n (fx- (%fnot-waiters n) 1))
                     #t)
                    (deadline
                     (let ((rem (- deadline (real-time))))
                       (if (<= rem 0.0)
                           (begin
                             (set! done? #t)
                             (let ((w (fx- (%fnot-waiters n) 1)))
                               (%fnot-waiters-set! n w)
                               (if (fx> (%fnot-tickets n) w)
                                   (begin
                                     (%fnot-tickets-set! n w)
                                     (%fnot-stored-set! n #t))))
                             timeout-val)
                           (begin
                             (fiber-condvar-wait! cv mtx rem)
                             (loop)))))
                    (else
                     (fiber-condvar-wait! cv mtx)
                     (loop)))))
              (lambda ()
                (if (not done?)
                    (let ((w (fx- (%fnot-waiters n) 1)))
                      (%fnot-waiters-set! n w)
                      (if (fx> (%fnot-tickets n) w)
                          (begin
                            (%fnot-tickets-set! n w)
                            (%fnot-stored-set! n #t)))))))))))))

;;;----------------------------------------------------------------------------
;;; Lock-Free Single-Word One-Shot Channel (fiber-oneshot)
;;;
;;; Zero-ring, zero-spinlock single-producer / single-consumer one-shot channel.
;;; State encoding in word 0 of `slot` (word 1 holds parked %fiber-k):
;;;   0 = EMPTY, 1 = SENDING, 2 = SENT (val ready), 3 = PARKING,
;;;   4 = WAITING (waiter-fk published), 5 = HANDOFF_VAL,
;;;   6 = CLOSED (eof ready), 7 = HANDOFF_CLOSED.

(define-type fiber-oneshot
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000001A
  constructor: %make-fiber-oneshot
  predicate: fiber-oneshot?
  (slot %fos-slot)              ;; 2-word vector: #(state waiter-fk)
  (val  %fos-val %fos-val-set!));; payload value when state == 2

(define (make-fiber-oneshot)
  (%make-fiber-oneshot (vector 0 #f) #f))

;; Returns #t if delivered (or placed into empty ctx.lifo), #f if already resolved/closed,
;; or %fiber-k if parked receiver needs Scheme-side wakeup.
(define (%oneshot-send-c! os val ctx)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___svec = ___f[1];
     ___WORD *___sbase = ___BODY_AS(___svec, ___tVECTOR);
     ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___sbase);
     ___WORD *___fk_p = ___sbase + 1;
     ___SCMOBJ ___out = ___FAL;
     for (;;) {
       ___WORD ___s = ___INT(___atomic_word_load(___st_p, 1));
       if (___s == 0) {
         if (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) {
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___ARG2)) {
             ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[2], ___ARG2);
           }
           ___WORD_STORE_RELAXED(&___f[2], ___ARG2);
           ___atomic_word_store(___st_p, ___FIX(2), 2);
           ___out = ___TRU;
           break;
         }
       } else if (___s == 3) {
#if defined(__aarch64__)
         __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
         __asm__ __volatile__(\"pause\");
#endif
       } else if (___s == 4) {
         if (___atomic_word_cas(___st_p, ___FIX(4), ___FIX(5), 3) == ___FIX(4)) {
           ___SCMOBJ ___fk = ___WORD_LOAD_RELAXED(___fk_p);
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
             ___GC_WRITE_BARRIER(___ps, ___svec, ___fk_p, ___FAL);
           }
           ___WORD_STORE_RELAXED(___fk_p, ___FAL);
           ___WORD *___fk_f = ___BODY_AS(___fk, ___tSTRUCTURE);
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___ARG2)) {
             ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[3], ___ARG2);
           }
           ___WORD_STORE_RELAXED(&___fk_f[3], ___ARG2);
           if (___ARG3 != ___FAL) {
             ___WORD *___ctx_f = ___BODY_AS(___ARG3, ___tSTRUCTURE);
             if (___ctx_f[1] == ___fk_f[5] && ___ctx_f[6] == ___FAL) {
               ___GC_WRITE_BARRIER(___ps, ___ARG3, &___ctx_f[6], ___fk);
               ___WORD_STORE_RELAXED(&___ctx_f[6], ___fk);
               if (___ctx_f[15] != ___FAL) {
                 ___GC_WRITE_BARRIER(___ps, ___ARG3, &___ctx_f[15], ___FAL);
                 ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
               }
               ___out = ___TRU;
               break;
             }
           }
           ___out = ___fk;
           break;
         }
       } else {
         ___out = ___FAL;
         break;
       }
     }
     ___RESULT = ___out;"
    os val ctx)
   (let ((svec (%fos-slot os)))
     (let loop ()
       (let ((s (%fxatom-load-acq svec)))
         (cond
           ((fx= s 0)
            (if (fx= (%fxatom-cas-seq! svec 0 1) 0)
                (begin
                  (%fos-val-set! os val)
                  (%fxatom-set-seq! svec 2)
                  #t)
                (loop)))
           ((fx= s 3) (thread-yield!) (loop))
           ((fx= s 4)
            (if (fx= (%fxatom-cas-seq! svec 4 5) 4)
                (let ((fk (##vector-ref svec 1)))
                  (##vector-set! svec 1 #f)
                  (%fk-val-set! fk val)
                  fk)
                (loop)))
           (else #f)))))))

;; Returns #t if closed cleanly from EMPTY, #f if already resolved/closed,
;; or %fiber-k if a parked receiver was claimed and must be woken with #!eof.
(define (%oneshot-close-c! os)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___svec = ___f[1];
     ___WORD *___sbase = ___BODY_AS(___svec, ___tVECTOR);
     ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___sbase);
     ___WORD *___fk_p = ___sbase + 1;
     ___SCMOBJ ___out = ___FAL;
     for (;;) {
       ___WORD ___s = ___INT(___atomic_word_load(___st_p, 1));
       if (___s == 0) {
         if (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(6), 2) == ___FIX(0)) {
           ___out = ___TRU;
           break;
         }
       } else if (___s == 3) {
#if defined(__aarch64__)
         __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
         __asm__ __volatile__(\"pause\");
#endif
       } else if (___s == 4) {
         if (___atomic_word_cas(___st_p, ___FIX(4), ___FIX(7), 3) == ___FIX(4)) {
           ___SCMOBJ ___fk = ___WORD_LOAD_RELAXED(___fk_p);
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
             ___GC_WRITE_BARRIER(___ps, ___svec, ___fk_p, ___FAL);
           }
           ___WORD_STORE_RELAXED(___fk_p, ___FAL);
           ___WORD *___fk_f = ___BODY_AS(___fk, ___tSTRUCTURE);
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
             ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[3], ___EOF);
           }
           ___WORD_STORE_RELAXED(&___fk_f[3], ___EOF);
           ___out = ___fk;
           break;
         }
       } else {
         ___out = ___FAL;
         break;
       }
     }
     ___RESULT = ___out;"
    os)
   (let ((svec (%fos-slot os)))
     (let loop ()
       (let ((s (%fxatom-load-acq svec)))
         (cond
           ((fx= s 0)
            (if (fx= (%fxatom-cas-seq! svec 0 6) 0) #t (loop)))
           ((fx= s 3) (thread-yield!) (loop))
           ((fx= s 4)
            (if (fx= (%fxatom-cas-seq! svec 4 7) 4)
                (let ((fk (##vector-ref svec 1)))
                  (##vector-set! svec 1 #f)
                  (%fk-val-set! fk #!eof)
                  fk)
                (loop)))
           (else #f)))))))

;; Fast acquire read for try-recv / recv:
;; Returns payload (state==2), #!eof (state==6), `empty-tag` (state==0),
;; or `dup-tag` (state in {3,4,5,7}).
(define (%oneshot-recv-fast-c! os empty-tag dup-tag)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___SCMOBJ ___out = ___ARG2;
     for (;;) {
       ___WORD ___s = ___INT(___atomic_word_load(___st_p, 1));
       if (___s == 2) {
         ___out = ___f[2];
         break;
       } else if (___s == 6) {
         ___out = ___EOF;
         break;
       } else if (___s == 1) {
#if defined(__aarch64__)
         __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
         __asm__ __volatile__(\"pause\");
#endif
       } else if (___s == 0) {
         ___out = ___ARG2;
         break;
       } else {
         ___out = ___ARG3;
         break;
       }
     }
     ___RESULT = ___out;"
    os empty-tag dup-tag)
   (let ((svec (%fos-slot os)))
     (let loop ()
       (let ((s (%fxatom-load-acq svec)))
         (cond
           ((fx= s 2) (%fos-val os))
           ((fx= s 6) #!eof)
           ((fx= s 1) (thread-yield!) (loop))
           ((fx= s 0) empty-tag)
           (else dup-tag)))))))

;; Atomic receiver park CAS(0 -> 3 -> 4):
;;   0 = parked cleanly in WAITING(4)
;;   1 = already SENT(2)
;;   2 = already CLOSED(6)
;;   3 = duplicate receiver (state >= 3)
(define (%oneshot-park-c! os fk)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___svec = ___f[1];
     ___WORD *___sbase = ___BODY_AS(___svec, ___tVECTOR);
     ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___sbase);
     ___WORD *___fk_p = ___sbase + 1;
     ___WORD ___out = 3;
     for (;;) {
       ___WORD ___s = ___INT(___atomic_word_load(___st_p, 1));
       if (___s == 0) {
         if (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(3), 1) == ___FIX(0)) {
           ___GC_WRITE_BARRIER(___ps, ___svec, ___fk_p, ___ARG2);
           ___WORD_STORE_RELAXED(___fk_p, ___ARG2);
           ___atomic_word_store(___st_p, ___FIX(4), 2);
           ___out = 0;
           break;
         }
       } else if (___s == 1) {
#if defined(__aarch64__)
         __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
         __asm__ __volatile__(\"pause\");
#endif
       } else if (___s == 2) {
         ___out = 1;
         break;
       } else if (___s == 6) {
         ___out = 2;
         break;
       } else {
         ___out = 3;
         break;
       }
     }
     ___RESULT = ___FIX(___out);"
    os fk)
   (let ((svec (%fos-slot os)))
     (let loop ()
       (let ((s (%fxatom-load-acq svec)))
         (cond
           ((fx= s 0)
            (if (fx= (%fxatom-cas-seq! svec 0 3) 0)
                (begin
                  (##vector-set! svec 1 fk)
                  (%fxatom-set-seq! svec 4)
                  0)
                (loop)))
           ((fx= s 1) (thread-yield!) (loop))
           ((fx= s 2) 1)
           ((fx= s 6) 2)
           (else 3)))))))

(define (%oneshot-park-cont! raw-k os)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (let ((st (%oneshot-park-c! os fk)))
      (cond
        ((fx= st 0)
         (%sched-switch-next! ctx))
        ((fx= st 1)
         (%free-fk! ctx fk)
         (if tc (%set-tc! tc))
         (%return-oneshot! raw-k (%fos-val os)))
        ((fx= st 2)
         (%free-fk! ctx fk)
         (if tc (%set-tc! tc))
         (%return-oneshot! raw-k #!eof))
        (else
         (%free-fk! ctx fk)
         (if tc (%set-tc! tc))
         (%return-oneshot! raw-k %CH-RETRY))))))

(define (fiber-oneshot-send! os val)
  (if (not (fiber-oneshot? os))
      (error "fiber-oneshot-send!: expected fiber-oneshot" os))
  (let* ((raw-ctx (%carrier-wctx))
         (ctx (if (%worker-ctx? raw-ctx) raw-ctx #f))
         (r (%oneshot-send-c! os val ctx)))
    (cond
      ((eq? r #t) #t)
      ((not r) #f)
      (else
       (%wake-fk! r)
       #t))))

(define (fiber-oneshot-close! os)
  (if (not (fiber-oneshot? os))
      (error "fiber-oneshot-close!: expected fiber-oneshot" os))
  (let ((r (%oneshot-close-c! os)))
    (cond
      ((eq? r #t) #t)
      ((not r) #f)
      (else
       (%wake-fk! r)
       #t))))

(define (fiber-oneshot-closed? os)
  (if (not (fiber-oneshot? os))
      (error "fiber-oneshot-closed?: expected fiber-oneshot" os))
  (let ((s (%fxatom-load-acq (%fos-slot os))))
    (or (fx= s 6) (fx= s 7))))

(define (fiber-oneshot-ready? os)
  (if (not (fiber-oneshot? os))
      (error "fiber-oneshot-ready?: expected fiber-oneshot" os))
  (let ((s (%fxatom-load-acq (%fos-slot os))))
    (or (fx= s 2) (fx= s 6))))

(define (fiber-oneshot-try-recv! os #!optional (default #f))
  (if (not (fiber-oneshot? os))
      (error "fiber-oneshot-try-recv!: expected fiber-oneshot" os))
  (let ((v (%oneshot-recv-fast-c! os %CH-EMPTY %CH-RETRY)))
    (if (or (eq? v %CH-EMPTY) (eq? v %CH-RETRY))
        default
        v)))

(define (fiber-oneshot-recv! os)
  (if (not (fiber-oneshot? os))
      (error "fiber-oneshot-recv!: expected fiber-oneshot" os))
  (let ((v (%oneshot-recv-fast-c! os %CH-EMPTY %CH-RETRY)))
    (cond
      ((eq? v %CH-EMPTY)
       (if (%worker-ctx? (%carrier-wctx))
           (let ((res (##continuation-capture %oneshot-park-cont! os)))
             (if (eq? res %CH-RETRY)
                 (error "fiber-oneshot-recv!: oneshot already has a receiver" os)
                 res))
           (let loop ()
             (thread-yield!)
             (let ((v2 (%oneshot-recv-fast-c! os %CH-EMPTY %CH-RETRY)))
               (cond
                 ((eq? v2 %CH-EMPTY) (loop))
                 ((eq? v2 %CH-RETRY)
                  (error "fiber-oneshot-recv!: oneshot already has a receiver" os))
                 (else v2))))))
      ((eq? v %CH-RETRY)
       (error "fiber-oneshot-recv!: oneshot already has a receiver" os))
      (else v))))

;;;============================================================================

