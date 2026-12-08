;;;============================================================================

;;; File: "broadcast.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Bounded Multi-Subscriber Broadcast Channel API & Waiter Parking

(define (%fbc-unlink-waiter! bc entry)
  (let ((slock (%fbc-sel-lock bc))
        (scnt (%fbc-sel-cnt bc)))
    (%spin-lock! slock)
    (let rm ((cur (%fbc-wait-q bc)) (prev #f))
      (cond
        ((null? cur) #!void)
        ((eq? (car cur) entry)
         (if prev
             (set-cdr! prev (cdr cur))
             (%fbc-wait-q-set! bc (cdr cur)))
         (%fxatom-set-seq! scnt (fx- (##vector-ref scnt 0) 1)))
        (else (rm (cdr cur) cur))))
    (%spin-unlock! slock)))

;; Dekker lock-free fiber parker for broadcast subscribers: never acquires
;; `bc.mtx` on park or wake, eliminating producer-subscriber mutex convoys.
(define (%fbc-park-on-sched! ctx raw-k sub)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (bc (%fbcrx-bc sub))
         (nxt (%fbcrx-next sub))
         (slock (%fbc-sel-lock bc))
         (scnt (%fbc-sel-cnt bc))
         (st (%fbc-state bc))
         (parked? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! slock)
    (%fxatom-set-seq! scnt (fx+ (##vector-ref scnt 0) 1))
    (%seq-cst-fence!)
    (let ((s (%fxatom-load-seq st)))
      (if (or (fx> (fxarithmetic-shift-right s 1) nxt)
              (fx= (fxand s 1) 1))
          (%fxatom-set-seq! scnt (fx- (##vector-ref scnt 0) 1))
          (begin
            (%fbc-wait-q-set! bc (cons fk (%fbc-wait-q bc)))
            (set! parked? #t))))
    (%spin-unlock! slock)
    (if parked?
        (%sched-switch-next! ctx)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k #t)))))

(define (%fbc-park-cont! raw-k sub)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fbc-park-on-sched! ctx raw-k sub)))

(define (%fbc-park-timeout-on-sched! ctx raw-k args)
  (let* ((sub (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (bc (%fbcrx-bc sub))
         (nxt (%fbcrx-next sub))
         (slock (%fbc-sel-lock bc))
         (scnt (%fbc-sel-cnt bc))
         (st (%fbc-state bc))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (parked? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! slock)
    (%fxatom-set-seq! scnt (fx+ (##vector-ref scnt 0) 1))
    (%seq-cst-fence!)
    (let ((s (%fxatom-load-seq st)))
      (if (or (fx> (fxarithmetic-shift-right s 1) nxt)
              (fx= (fxand s 1) 1))
          (%fxatom-set-seq! scnt (fx- (##vector-ref scnt 0) 1))
          (begin
            (%fbc-wait-q-set! bc (cons entry (%fbc-wait-q bc)))
            (set! parked? #t))))
    (%spin-unlock! slock)
    (if (not parked?)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k #t))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (not (fx= prev 3))
                      (%fbc-unlink-waiter! bc entry))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (fx= prev 3)))))))))

(define (%fbc-park-timeout-cont! raw-k sub info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fbc-park-timeout-on-sched! ctx raw-k (cons sub info))))

(define (%fbc-wake-selects! bc)
  (let ((slock (%fbc-sel-lock bc))
        (sels '())
        (ws '()))
    (%spin-lock! slock)
    (set! sels (%fbc-sel-rx bc))
    (set! ws (%fbc-wait-q bc))
    (if (pair? sels) (%fbc-sel-rx-set! bc '()))
    (if (pair? ws) (%fbc-wait-q-set! bc '()))
    (%fxatom-set-seq! (%fbc-sel-cnt bc) 0)
    (%spin-unlock! slock)
    (if (pair? sels) (%wake-select-list! sels))
    (let wloop ((cur ws))
      (if (pair? cur)
          (let ((w (car cur)))
            (if (%fiber-k? w)
                (begin
                  (%fk-val-set! w #t)
                  (%wake-fk! w))
                (let ((c (%timed-entry-claim! w)))
                  (if (%fiber-k? c)
                      (begin
                        (%fk-val-set! c #t)
                        (%wake-fk! c)))))
            (wloop (cdr cur)))))))

(define (fiber-broadcast-closed? bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-closed?: expected fiber-broadcast" bc))
  (fx= (fxand (%fxatom-load-acq (%fbc-state bc)) 1) 1))

(define (fiber-broadcast-capacity bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-capacity: expected fiber-broadcast" bc))
  (%fbc-cap bc))

(define (fiber-broadcast-subscribe bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-subscribe: expected fiber-broadcast" bc))
  (let ((t (fxarithmetic-shift-right (%fxatom-load-acq (%fbc-state bc)) 1)))
    (%make-fiber-broadcast-receiver bc t 0)))

(define (fiber-broadcast-lagged-count sub)
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-lagged-count: expected fiber-broadcast-receiver" sub))
  (%fbcrx-lagged sub))

(define (fiber-broadcast-len sub)
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-len: expected fiber-broadcast-receiver" sub))
  (let* ((bc (%fbcrx-bc sub))
         (cap (%fbc-cap bc))
         (t (fxarithmetic-shift-right (%fxatom-load-acq (%fbc-state bc)) 1))
         (oldest (if (fx> t cap) (fx- t cap) 0))
         (nxt (%fbcrx-next sub))
         (clamped (if (fx< nxt oldest) oldest nxt)))
    (if (fx< clamped t) (fx- t clamped) 0)))

(define (fiber-broadcast-send! bc val)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-send!: expected fiber-broadcast" bc))
  (let ((st-rc (%fbc-send-fast-c! bc val)))
    (cond
      ((fx= st-rc 0) #!void)
      ((fx= st-rc 1)
       (%fbc-wake-selects! bc)
       #!void)
      ((fx= st-rc 2)
       (fiber-condvar-broadcast! (%fbc-cv bc))
       (%fmtx-unlock-fast! (%fbc-mtx bc))
       (%seq-cst-fence!)
       (if (fx> (%fxatom-load-rlx (%fbc-sel-cnt bc)) 0)
           (%fbc-wake-selects! bc))
       #!void)
      ((fx= st-rc 3)
       (%fmtx-unlock-checked! (%fbc-mtx bc))
       (%seq-cst-fence!)
       (if (fx> (%fxatom-load-rlx (%fbc-sel-cnt bc)) 0)
           (%fbc-wake-selects! bc))
       #!void)
      ((fx= st-rc -2)
       (error "fiber-broadcast-send!: broadcast is closed" bc))
      ((fx= st-rc -3)
       (%fmtx-unlock-checked! (%fbc-mtx bc))
       (error "fiber-broadcast-send!: broadcast is closed" bc))
      (else
       (let ((mtx (%fbc-mtx bc))
             (closed? #f))
         (fiber-mutex-lock! mtx)
         (let* ((st (%fbc-state bc))
                (s (%fxatom-load-rlx st)))
           (if (fx= (fxand s 1) 1)
               (set! closed? #t)
               (let ((t (fxarithmetic-shift-right s 1)))
                 (%fbc-write-slot-c! bc (fxand t (%fbc-mask bc)) t val)
                 (%fxatom-set-seq! st (fxarithmetic-shift-left (fx+ t 1) 1))
                 (if (fx> (%fbc-waiters bc) 0)
                     (fiber-condvar-broadcast! (%fbc-cv bc))))))
         (%fmtx-unlock-fast! mtx)
         (if closed?
             (error "fiber-broadcast-send!: broadcast is closed" bc))
         (%seq-cst-fence!)
         (if (fx> (%fxatom-load-rlx (%fbc-sel-cnt bc)) 0)
             (%fbc-wake-selects! bc))
         #!void)))))

(define (fiber-broadcast-close! bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-close!: expected fiber-broadcast" bc))
  (let ((mtx (%fbc-mtx bc))
        (did-close? #f))
    (%fmtx-lock-fast! mtx)
    (let* ((st (%fbc-state bc))
           (s (%fxatom-load-rlx st)))
      (if (fx= (fxand s 1) 0)
          (begin
            (%fxatom-set-seq! st (fxior s 1))
            (set! did-close? #t)
            (if (fx> (%fbc-waiters bc) 0)
                (fiber-condvar-broadcast! (%fbc-cv bc))))))
    (%fmtx-unlock-fast! mtx)
    (if did-close?
        (begin
          (%seq-cst-fence!)
          (if (fx> (%fxatom-load-rlx (%fbc-sel-cnt bc)) 0)
              (%fbc-wake-selects! bc)))))
  #!void)

(define (fiber-broadcast-try-recv! sub #!optional (default #f))
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-try-recv!: expected fiber-broadcast-receiver" sub))
  (let ((r (%fbc-try-read-lf-c! sub %FBC-EMPTY %FBC-RETRY)))
    (cond
      ((eq? r %FBC-EMPTY) default)
      ((not (eq? r %FBC-RETRY)) r)
      (else
       (let* ((bc (%fbcrx-bc sub))
              (st (%fbc-state bc))
              (mtx (%fbc-mtx bc))
              (cap (%fbc-cap bc))
              (mask (%fbc-mask bc))
              (buf (%fbc-buf bc))
              (out default))
         (%fmtx-lock-fast! mtx)
         (let* ((s (%fxatom-load-rlx st))
                (t (fxarithmetic-shift-right s 1))
                (oldest (if (fx> t cap) (fx- t cap) 0))
                (nxt (%fbcrx-next sub)))
           (if (fx< nxt oldest)
               (begin
                 (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
                 (set! nxt oldest)
                 (%fbcrx-next-set! sub nxt)))
           (cond
             ((fx< nxt t)
              (set! out (vector-ref buf (fxand nxt mask)))
              (%fbcrx-next-set! sub (fx+ nxt 1)))
             ((fx= (fxand s 1) 1)
              (set! out #!eof))))
         (%fmtx-unlock-fast! mtx)
         out)))))

(define (fiber-broadcast-recv! sub #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-recv!: expected fiber-broadcast-receiver" sub))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-broadcast-recv!: expected non-negative real timeout or #f" timeout-secs))
  (let ((r (%fbc-try-read-lf-c! sub %FBC-EMPTY %FBC-RETRY)))
    (cond
      ((and (not (eq? r %FBC-EMPTY)) (not (eq? r %FBC-RETRY)))
       r)
      ((and (eq? r %FBC-EMPTY) timeout-secs (= timeout-secs 0))
       timeout-val)
      (else
       (let ((w (%carrier-wctx)))
         (if (%worker-ctx? w)
             ;; Lock-free fiber path: zero bc.mtx on park or wake!
             (let ((bc (%fbcrx-bc sub))
                   (deadline (if (and timeout-secs (not (= timeout-secs 0)))
                                 (+ (real-time) timeout-secs)
                                 #f)))
               (let loop ((cur r))
                 (cond
                   ((and (not (eq? cur %FBC-EMPTY)) (not (eq? cur %FBC-RETRY)))
                    cur)
                   ((eq? cur %FBC-RETRY)
                    (let* ((mtx (%fbc-mtx bc))
                           (st (%fbc-state bc))
                           (cap (%fbc-cap bc))
                           (mask (%fbc-mask bc))
                           (buf (%fbc-buf bc))
                           (got? #f)
                           (val #f))
                      (%fmtx-lock-fast! mtx)
                      (let* ((s (%fxatom-load-rlx st))
                             (t (fxarithmetic-shift-right s 1))
                             (oldest (if (fx> t cap) (fx- t cap) 0))
                             (nxt (%fbcrx-next sub)))
                        (if (fx< nxt oldest)
                            (begin
                              (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
                              (set! nxt oldest)
                              (%fbcrx-next-set! sub nxt)))
                        (cond
                          ((fx< nxt t)
                           (set! val (vector-ref buf (fxand nxt mask)))
                           (%fbcrx-next-set! sub (fx+ nxt 1))
                           (set! got? #t))
                          ((fx= (fxand s 1) 1)
                           (set! val #!eof)
                           (set! got? #t))))
                      (%fmtx-unlock-fast! mtx)
                      (if got?
                          val
                          (if (and timeout-secs (= timeout-secs 0))
                              timeout-val
                              (loop %FBC-EMPTY)))))
                   (else
                    (let ((sr (%fbc-spin-read-lf-c! sub (%carrier-wctx) %FBC-EMPTY %FBC-RETRY)))
                      (cond
                        ((and (not (eq? sr %FBC-EMPTY)) (not (eq? sr %FBC-RETRY)))
                         sr)
                        ((eq? sr %FBC-RETRY)
                         (loop %FBC-RETRY))
                        (deadline
                         (if (<= (- deadline (real-time)) 0.0)
                             timeout-val
                             (let* ((entry (vector (%make-fxatom 0) #f #f))
                                    (tbox (cons #f #f))
                                    (info (vector entry deadline tbox))
                                    (res (##continuation-capture %fbc-park-timeout-cont! sub info)))
                               (if (car tbox)
                                   (begin
                                     (%timer-cancel! (car tbox))
                                     (set-car! tbox #f)))
                               (if (eq? res #t)
                                   (loop (%fbc-try-read-lf-c! sub %FBC-EMPTY %FBC-RETRY))
                                   (begin
                                     (%fbc-unlink-waiter! bc entry)
                                     timeout-val)))))
                        (else
                         (##continuation-capture %fbc-park-cont! sub)
                         (loop (%fbc-try-read-lf-c! sub %FBC-EMPTY %FBC-RETRY)))))))))
             ;; Non-fiber OS-thread fallback path
             (let* ((bc (%fbcrx-bc sub))
                    (mtx (%fbc-mtx bc))
                    (cv (%fbc-cv bc))
                    (cap (%fbc-cap bc))
                    (mask (%fbc-mask bc))
                    (buf (%fbc-buf bc))
                    (st (%fbc-state bc))
                    (got? #f)
                    (fast-val #f))
               (if (eq? r %FBC-RETRY)
                   (begin
                     (%fmtx-lock-fast! mtx)
                     (let* ((s (%fxatom-load-rlx st))
                            (t (fxarithmetic-shift-right s 1))
                            (oldest (if (fx> t cap) (fx- t cap) 0))
                            (nxt (%fbcrx-next sub)))
                       (if (fx< nxt oldest)
                           (begin
                             (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
                             (set! nxt oldest)
                             (%fbcrx-next-set! sub nxt)))
                       (cond
                         ((fx< nxt t)
                          (set! fast-val (vector-ref buf (fxand nxt mask)))
                          (%fbcrx-next-set! sub (fx+ nxt 1))
                          (set! got? #t))
                         ((fx= (fxand s 1) 1)
                          (set! fast-val #!eof)
                          (set! got? #t))))
                     (%fmtx-unlock-fast! mtx)))
               (cond
                 (got? fast-val)
                 ((and timeout-secs (= timeout-secs 0)) timeout-val)
                 (else
                  (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
                    (with-fiber-mutex
                     mtx
                     (lambda ()
                       (%fbc-waiters-set! bc (fx+ (%fbc-waiters bc) 1))
                       (with-finally
                        (lambda ()
                          (let loop ()
                            (let* ((s (%fxatom-load-rlx st))
                                   (t (fxarithmetic-shift-right s 1))
                                   (oldest (if (fx> t cap) (fx- t cap) 0))
                                   (nxt (%fbcrx-next sub)))
                              (if (fx< nxt oldest)
                                  (begin
                                    (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
                                    (set! nxt oldest)
                                    (%fbcrx-next-set! sub nxt)))
                              (cond
                                ((fx< nxt t)
                                 (let ((v (vector-ref buf (fxand nxt mask))))
                                   (%fbcrx-next-set! sub (fx+ nxt 1))
                                   v))
                                ((fx= (fxand s 1) 1)
                                 #!eof)
                                (deadline
                                 (let ((rem (- deadline (real-time))))
                                   (if (<= rem 0.0)
                                       timeout-val
                                       (begin
                                         (fiber-condvar-wait! cv mtx rem)
                                         (loop)))))
                                (else
                                 (fiber-condvar-wait! cv mtx)
                                 (loop))))))
                        (lambda ()
                          (%fbc-waiters-set! bc (fx- (%fbc-waiters bc) 1))))))))))))))))

;; Publish `len` items from `vec[start..start+len)` under a single lock
;; acquisition and single broadcast wakeup. Returns `len`.
(define (fiber-broadcast-send-batch! bc vec #!optional (start 0) (len #f))
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-send-batch!: expected fiber-broadcast" bc))
  (if (not (vector? vec))
      (error "fiber-broadcast-send-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (n (if len len (fx- vlen start))))
    (if (or (not (fixnum? start)) (fx< start 0)
            (not (fixnum? n)) (fx< n 0)
            (fx> (fx+ start n) vlen))
        (error "fiber-broadcast-send-batch!: invalid range" start n vlen))
    (let ((mtx (%fbc-mtx bc))
          (closed? #f))
      (%fmtx-lock-fast! mtx)
      (let* ((st (%fbc-state bc))
             (s (%fxatom-load-rlx st)))
        (if (fx= (fxand s 1) 1)
            (set! closed? #t)
            (if (fx> n 0)
                (let* ((t (fxarithmetic-shift-right s 1))
                       (cap (%fbc-cap bc))
                       (mask (%fbc-mask bc))
                       (i0 (if (fx> n cap) (fx- n cap) 0)))
                  (let copy ((i i0))
                    (if (fx< i n)
                        (begin
                          (%fbc-write-slot-c! bc
                                              (fxand (fx+ t i) mask)
                                              (fx+ t i)
                                              (vector-ref vec (fx+ start i)))
                          (copy (fx+ i 1)))))
                  (%fxatom-set-seq! st (fxarithmetic-shift-left (fx+ t n) 1))
                  (if (fx> (%fbc-waiters bc) 0)
                      (fiber-condvar-broadcast! (%fbc-cv bc)))))))
      (%fmtx-unlock-fast! mtx)
      (if closed?
          (error "fiber-broadcast-send-batch!: broadcast is closed" bc))
      (if (fx> n 0)
          (begin
            (%seq-cst-fence!)
            (if (fx> (%fxatom-load-rlx (%fbc-sel-cnt bc)) 0)
                (%fbc-wake-selects! bc))))
      n)))

;; Internal helper: drains up to `len` items into `vec[start..]` while holding
;; `(%fbc-mtx bc)`. Returns count `1..len`, `#!eof` iff closed and empty, or `0`.
(define (%fbc-drain-batch-locked! sub bc vec start len)
  (let* ((st (%fbc-state bc))
         (s (%fxatom-load-rlx st))
         (t (fxarithmetic-shift-right s 1))
         (cap (%fbc-cap bc))
         (oldest (if (fx> t cap) (fx- t cap) 0))
         (nxt (%fbcrx-next sub)))
    (if (fx< nxt oldest)
        (begin
          (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
          (set! nxt oldest)
          (%fbcrx-next-set! sub nxt)))
    (let ((avail (fx- t nxt)))
      (cond
        ((fx> avail 0)
         (let ((take (if (fx< avail len) avail len))
               (buf (%fbc-buf bc))
               (mask (%fbc-mask bc)))
           (let copy ((i 0))
             (if (fx< i take)
                 (begin
                   (vector-set! vec (fx+ start i) (vector-ref buf (fxand (fx+ nxt i) mask)))
                   (copy (fx+ i 1)))))
           (%fbcrx-next-set! sub (fx+ nxt take))
           take))
        ((fx= (fxand s 1) 1)
         #!eof)
        (else 0)))))

;; Non-blocking batched receive into `vec[start..start+len)`. Lock-free per-slot
;; seqlock drain on the common path; falls back to locked drain only on retry.
(define (fiber-broadcast-try-recv-batch! sub vec #!optional (start 0) (len #f))
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-try-recv-batch!: expected fiber-broadcast-receiver" sub))
  (if (not (vector? vec))
      (error "fiber-broadcast-try-recv-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (n (if len len (fx- vlen start))))
    (if (or (not (fixnum? start)) (fx< start 0)
            (not (fixnum? n)) (fx< n 0)
            (fx> (fx+ start n) vlen))
        (error "fiber-broadcast-try-recv-batch!: invalid range" start n vlen))
    (if (fx= n 0)
        0
        (let ((r (%fbc-try-read-batch-lf-c! sub vec start n)))
          (cond
            ((fx>= r 0) r)
            ((fx= r -2) #!eof)
            (else
             (let* ((bc (%fbcrx-bc sub))
                    (mtx (%fbc-mtx bc))
                    (res 0))
               (%fmtx-lock-fast! mtx)
               (set! res (%fbc-drain-batch-locked! sub bc vec start n))
               (%fmtx-unlock-fast! mtx)
               res)))))))

;; Blocking / timed batched receive into `vec[start..start+len)`: lock-free
;; per-slot seqlock drain on fast hit, bounded SMP micro-spin when open & empty,
;; parking under mutex/condvar only if still empty.
(define (fiber-broadcast-recv-batch! sub vec #!optional (start 0) (len #f) (timeout-secs #f))
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-recv-batch!: expected fiber-broadcast-receiver" sub))
  (if (not (vector? vec))
      (error "fiber-broadcast-recv-batch!: expected vector" vec))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-broadcast-recv-batch!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((vlen (vector-length vec))
         (n (if len len (fx- vlen start))))
    (if (or (not (fixnum? start)) (fx< start 0)
            (not (fixnum? n)) (fx< n 0)
            (fx> (fx+ start n) vlen))
        (error "fiber-broadcast-recv-batch!: invalid range" start n vlen))
    (if (fx= n 0)
        0
        (let ((r (%fbc-try-read-batch-lf-c! sub vec start n)))
          (cond
            ((fx> r 0) r)
            ((fx= r -2) #!eof)
            ((and (fx= r 0) timeout-secs (= timeout-secs 0)) 0)
            (else
             (let ((w (%carrier-wctx)))
               (if (%worker-ctx? w)
                   ;; Lock-free fiber path: zero bc.mtx on park or wake!
                   (let ((bc (%fbcrx-bc sub))
                         (deadline (if (and timeout-secs (not (= timeout-secs 0)))
                                       (+ (real-time) timeout-secs)
                                       #f)))
                     (let loop ((cur r))
                       (cond
                         ((fx> cur 0) cur)
                         ((fx= cur -2) #!eof)
                         ((fx= cur -1)
                          (let ((mtx (%fbc-mtx bc))
                                (res 0))
                            (%fmtx-lock-fast! mtx)
                            (set! res (%fbc-drain-batch-locked! sub bc vec start n))
                            (%fmtx-unlock-fast! mtx)
                            (if (not (eq? res 0))
                                res
                                (if (and timeout-secs (= timeout-secs 0))
                                    0
                                    (loop 0)))))
                         (else
                          (let ((sr (%fbc-spin-read-batch-lf-c! sub (%carrier-wctx) vec start n)))
                            (cond
                              ((fx> sr 0) sr)
                              ((fx= sr -2) #!eof)
                              ((fx= sr -1) (loop -1))
                              (deadline
                               (if (<= (- deadline (real-time)) 0.0)
                                   0
                                   (let* ((entry (vector (%make-fxatom 0) #f #f))
                                          (tbox (cons #f #f))
                                          (info (vector entry deadline tbox))
                                          (res (##continuation-capture %fbc-park-timeout-cont! sub info)))
                                     (if (car tbox)
                                         (begin
                                           (%timer-cancel! (car tbox))
                                           (set-car! tbox #f)))
                                     (if (eq? res #t)
                                         (loop (%fbc-try-read-batch-lf-c! sub vec start n))
                                         (begin
                                           (%fbc-unlink-waiter! bc entry)
                                           0)))))
                              (else
                               (##continuation-capture %fbc-park-cont! sub)
                               (loop (%fbc-try-read-batch-lf-c! sub vec start n)))))))))
                   ;; Non-fiber OS-thread fallback path
                   (let* ((bc (%fbcrx-bc sub))
                          (mtx (%fbc-mtx bc))
                          (cv (%fbc-cv bc))
                          (fast-res 0))
                     (if (fx= r -1)
                         (begin
                           (%fmtx-lock-fast! mtx)
                           (set! fast-res (%fbc-drain-batch-locked! sub bc vec start n))
                           (%fmtx-unlock-fast! mtx)))
                     (cond
                       ((not (eq? fast-res 0)) fast-res)
                       ((and timeout-secs (= timeout-secs 0)) 0)
                       (else
                        (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
                          (with-fiber-mutex
                           mtx
                           (lambda ()
                             (%fbc-waiters-set! bc (fx+ (%fbc-waiters bc) 1))
                             (with-finally
                              (lambda ()
                                (let loop ()
                                  (let ((res (%fbc-drain-batch-locked! sub bc vec start n)))
                                    (cond
                                      ((not (eq? res 0)) res)
                                      (deadline
                                       (let ((rem (- deadline (real-time))))
                                         (if (<= rem 0.0)
                                             0
                                             (begin
                                               (fiber-condvar-wait! cv mtx rem)
                                               (loop)))))
                                      (else
                                       (fiber-condvar-wait! cv mtx)
                                       (loop))))))
                              (lambda ()
                                (%fbc-waiters-set! bc (fx- (%fbc-waiters bc) 1))))))))))))))))))

;;;============================================================================
