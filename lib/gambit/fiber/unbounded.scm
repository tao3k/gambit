;;;============================================================================

;;; File: "unbounded.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Lock-Free Unbounded MPSC/MPMC Fiber Channel
;;;
;;; Built on the segmented lock-free MPMC queue from `(gambit concurrent)` with
;;; a single cache-line-padded packed state word:
;;;   state = (len << 2) | (rx_wait << 1) | closed
;;;
;;; - `fiber-unbounded-send!` is non-blocking and lock-free: it atomically
;;;   admits an item while `closed == 0` (`len += 1`), enqueues into the
;;;   segmented `lf-queue`, executes a full Dekker fence, and wakes a parked
;;;   receiver only when `rx_wait == 1`.
;;; - `fiber-unbounded-try-recv!`, `fiber-unbounded-recv!`, and
;;;   `fiber-unbounded-recv-timeout!` handle arbitrary Scheme payloads including
;;;   `#f` and `#!eof` with zero wrapper allocation, never return `#!eof` while
;;;   admitted in-flight items remain (`closed == 1 && len == 0` required), and
;;;   broadcast remaining waiters if the final item drains after close.

(define %UCH-EMPTY   (list 'uch-empty))
(define %UCH-RETRY   (list 'uch-retry))
(define %UCH-TIMEOUT (list 'uch-timeout))

(define-type fiber-unbounded-channel
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000018
  constructor: %make-fiber-unbounded-channel
  predicate: fiber-unbounded-channel?
  (q       %uch-q)                        ;; (gambit concurrent) lock-free lf-queue
  (state   %uch-state)                    ;; 128B-padded fxatom: (len << 2) | (rx_wait << 1) | closed
  (rx-lock %uch-rx-lock)                  ;; fxatom spinlock for rx-head / rx-tail / sel-rx & bit 1
  (rx-head %uch-rx-head %uch-rx-head-set!) ;; FIFO list of %fiber-k or #(est fk %UCH-TIMEOUT)
  (rx-tail %uch-rx-tail %uch-rx-tail-set!)
  (sel-rx  %uch-sel-rx  %uch-sel-rx-set!)) ;; list of 4-state fiber-select entries (state . fk)

(define (make-fiber-unbounded-channel)
  (%make-fiber-unbounded-channel
   (make-lf-queue)
   (%make-padded-fxatom 0)
   (%make-fxatom 0)
   #f
   #f
   '()))

(define (%uch-set-rx-wait-bit! st)
  (let lp ()
    (let ((s (%fxatom-load-rlx st)))
      (if (not (fx= (fxand s 2) 0))
          (%seq-cst-fence!)
          (if (not (fx= (%fxatom-cas-seq! st s (fxior s 2)) s))
              (lp))))))

(define (%uch-clear-rx-wait-bit! st)
  (let lp ()
    (let ((s (%fxatom-load-rlx st)))
      (if (not (fx= (fxand s 2) 0))
          (if (not (fx= (%fxatom-cas-seq! st s (fxand s -3)) s))
              (lp))))))

(define (%uch-set-closed-bit! st)
  (let lp ()
    (let ((s (%fxatom-load-acq st)))
      (if (fx= (fxand s 1) 0)
          (if (not (fx= (%fxatom-cas-seq! st s (fxior s 1)) s))
              (lp))))))

;; Wait-free LSE fetch_add (+4) admission with closed-bit rollback:
;; avoids multi-producer CAS retry storms on `ch.state` under SMP contention.
;; Returns: 0 (admitted), -1 (closed), -2 (closed & transient rollback dropped len 1->0).
(define (%uch-admit-send-fast-c! st)
  (macro-if-c-compiled
   (##c-code
    "___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR));
     if ((___INT(___atomic_word_load(___p, 0)) & 1) != 0) {
       ___RESULT = ___FIX(-1);
     } else {
       ___WORD ___old = ___INT(___atomic_uword_fetch_add(___p, ___CAST(___WORD, ___FIX(4)), 4));
       if ((___old & 1) == 0) {
         ___RESULT = ___FIX(0);
       } else {
         ___WORD ___prev = ___INT(___atomic_uword_fetch_sub(___p, ___CAST(___WORD, ___FIX(4)), 4));
         ___RESULT = ((___prev >> 2) == 1) ? ___FIX(-2) : ___FIX(-1);
       }
     }"
    st)
   (if (%uch-admit-send! st) 0 -1)))

;; Wait-free LSE fetch_add (+(n<<2)) batch admission with closed-bit rollback.
;; Returns: 0 (admitted), -1 (closed), -2 (closed & transient rollback dropped len n->0).
(define (%uch-admit-send-n-fast-c! st n)
  (macro-if-c-compiled
   (##c-code
    "___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR));
     ___WORD ___n = ___INT(___ARG2);
     if ((___INT(___atomic_word_load(___p, 0)) & 1) != 0) {
       ___RESULT = ___FIX(-1);
     } else {
       ___WORD ___delta = ___CAST(___WORD, ___FIX(___n << 2));
       ___WORD ___old = ___INT(___atomic_uword_fetch_add(___p, ___delta, 4));
       if ((___old & 1) == 0) {
         ___RESULT = ___FIX(0);
       } else {
         ___WORD ___prev = ___INT(___atomic_uword_fetch_sub(___p, ___delta, 4));
         ___RESULT = ((___prev >> 2) == ___n) ? ___FIX(-2) : ___FIX(-1);
       }
     }"
    st n)
   (if (%uch-admit-send-n! st n) 0 -1)))

;; Bounded SMP idle micro-spin for blocking unbounded receivers before setting
;; `rx_wait` bit 1 and parking on `rx-lock`.
(define (%uch-spin-wait-c! ch ctx)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
     ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
     ___SCMOBJ ___out = ___FAL;
     if (___INT(___sch_f[1]) > 1 && ___ctx_f[6] == ___FAL) {
       ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
       ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
       ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
       if (___INT(___atomic_word_load(___dt_p, 0)) <= ___INT(___atomic_word_load(___dh_p, 0))) {
         ___WORD *___cf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
         ___VOLATILE ___WORD *___stp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___cf[2], ___tVECTOR));
         int ___sp;
         for (___sp = 0; ___sp < 48; ___sp++) {
           ___WORD ___pmax = (___sp < 4) ? (((___WORD)1) << ___sp) : 16;
           ___WORD ___p;
           for (___p = 0; ___p < ___pmax; ___p++) {
#if defined(__aarch64__)
             __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
             __asm__ __volatile__(\"pause\");
#endif
           }
           ___WORD ___s0 = ___INT(___atomic_word_load(___stp, 0));
           if ((___s0 >> 2) > 0 || (___s0 & 1) != 0) {
             ___out = ___TRU;
             break;
           }
           if (___ctx_f[6] != ___FAL ||
               ___INT(___atomic_word_load(___dt_p, 0)) > ___INT(___atomic_word_load(___dh_p, 0))) {
             break;
           }
         }
       }
     }
     ___RESULT = ___out;"
    ch ctx)
   #f))

(define (%uch-admit-send! st)
  (let lp ()
    (let ((s (%fxatom-load-acq st)))
      (if (not (fx= (fxand s 1) 0))
          #f
          (if (fx= (%fxatom-cas-seq! st s (fx+ s 4)) s)
              #t
              (lp))))))

(define (%uch-admit-send-n! st n)
  (let ((delta (fxarithmetic-shift-left n 2)))
    (let lp ()
      (let ((s (%fxatom-load-acq st)))
        (if (not (fx= (fxand s 1) 0))
            #f
            (if (fx= (%fxatom-cas-seq! st s (fx+ s delta)) s)
                #t
                (lp)))))))

(define (%uch-wake-one-receiver! ch)
  (let ((lock (%uch-rx-lock ch))
        (st (%uch-state ch)))
    (let retry ()
      (let ((wake-fk #f)
            (sel #f))
        (%spin-lock! lock)
        (let lp ()
          (let ((h (%uch-rx-head ch)))
            (if h
                (let ((item (car h))
                      (nxt (cdr h)))
                  (%uch-rx-head-set! ch nxt)
                  (if (not nxt) (%uch-rx-tail-set! ch #f))
                  (if (%fiber-k? item)
                      (set! wake-fk item)
                      (let ((c (%timed-entry-claim! item)))
                        (cond
                          ((eq? c 'early) #!void)
                          ((%fiber-k? c) (set! wake-fk c))
                          (else (lp))))))
                (let ((sr (%uch-sel-rx ch)))
                  (if (pair? sr)
                      (begin
                        (set! sel (car sr))
                        (%uch-sel-rx-set! ch (cdr sr))))))))
        (if (and (not (%uch-rx-head ch)) (null? (%uch-sel-rx ch)))
            (%uch-clear-rx-wait-bit! st))
        (%spin-unlock! lock)
        (cond
          (wake-fk
           (%fk-val-set! wake-fk %UCH-RETRY)
           (%wake-fk! wake-fk))
          (sel
           (if (and (not (%ch-sel-wake-entry! sel))
                    (not (fx= (fxand (%fxatom-load-seq st) 2) 0)))
               (retry))))))))

(define (%uch-wake-n-receivers! ch n)
  (let ((lock (%uch-rx-lock ch))
        (st (%uch-state ch))
        (woken '())
        (sels '()))
    (%spin-lock! lock)
    (let lp ((rem n))
      (if (fx> rem 0)
          (let ((h (%uch-rx-head ch)))
            (if h
                (let ((item (car h))
                      (nxt (cdr h)))
                  (%uch-rx-head-set! ch nxt)
                  (if (not nxt) (%uch-rx-tail-set! ch #f))
                  (if (%fiber-k? item)
                      (begin
                        (set! woken (cons item woken))
                        (lp (fx- rem 1)))
                      (let ((c (%timed-entry-claim! item)))
                        (cond
                          ((eq? c 'early)
                           (lp (fx- rem 1)))
                          ((%fiber-k? c)
                           (set! woken (cons c woken))
                           (lp (fx- rem 1)))
                          (else (lp rem))))))
                (let ((sr (%uch-sel-rx ch)))
                  (if (pair? sr)
                      (begin
                        (set! sels (cons (car sr) sels))
                        (%uch-sel-rx-set! ch (cdr sr))
                        (lp (fx- rem 1)))))))))
    (if (and (not (%uch-rx-head ch)) (null? (%uch-sel-rx ch)))
        (%uch-clear-rx-wait-bit! st))
    (%spin-unlock! lock)
    (let wake ((ws woken))
      (if (pair? ws)
          (let ((fk (car ws)))
            (%fk-val-set! fk %UCH-RETRY)
            (%wake-fk! fk)
            (wake (cdr ws)))))
    (let swake ((ss sels))
      (if (pair? ss)
          (begin
            (%ch-sel-wake-entry! (car ss))
            (swake (cdr ss)))))))

(define (%uch-wake-all-receivers! ch)
  (let ((lock (%uch-rx-lock ch))
        (st (%uch-state ch))
        (woken '())
        (sels '()))
    (%spin-lock! lock)
    (let ((h (%uch-rx-head ch)))
      (%uch-rx-head-set! ch #f)
      (%uch-rx-tail-set! ch #f)
      (set! sels (%uch-sel-rx ch))
      (%uch-sel-rx-set! ch '())
      (%uch-clear-rx-wait-bit! st)
      (set! woken (%drain-mixed-waiters! h '())))
    (%spin-unlock! lock)
    (%wake-waiter-list! woken %UCH-RETRY)
    (%wake-select-list! sels)))

(define (%uch-unlink-entry! ch entry)
  (let ((lock (%uch-rx-lock ch))
        (st (%uch-state ch)))
    (%spin-lock! lock)
    (let lp ((cur (%uch-rx-head ch)) (prev #f))
      (cond
        ((not cur) #!void)
        ((eq? (car cur) entry)
         (let ((nxt (cdr cur)))
           (if prev
               (set-cdr! prev nxt)
               (%uch-rx-head-set! ch nxt))
           (if (not nxt)
               (%uch-rx-tail-set! ch prev))))
        (else (lp (cdr cur) cur))))
    (if (and (not (%uch-rx-head ch)) (null? (%uch-sel-rx ch)))
        (%uch-clear-rx-wait-bit! st))
    (%spin-unlock! lock)))

(define (%uch-dec-len-and-check-close! ch)
  (let ((prev (%fxatom-sub-seq! (%uch-state ch) 4)))
    (if (and (not (fx= (fxand prev 1) 0))
             (fx= (fxarithmetic-shift-right prev 2) 1))
        (%uch-wake-all-receivers! ch))))

(define (%uch-dec-len-n-and-check-close! ch n)
  (let ((prev (%fxatom-sub-seq! (%uch-state ch) (fxarithmetic-shift-left n 2))))
    (if (and (not (fx= (fxand prev 1) 0))
             (fx= (fxarithmetic-shift-right prev 2) n))
        (%uch-wake-all-receivers! ch))))

(define (%uch-try-pop-or! ch default)
  (let ((v (lf-queue-try-dequeue-or! (%uch-q ch) %UCH-EMPTY)))
    (if (not (eq? v %UCH-EMPTY))
        (begin
          (%uch-dec-len-and-check-close! ch)
          v)
        default)))

(define (fiber-unbounded-closed? ch)
  (if (not (fiber-unbounded-channel? ch))
      (error "fiber-unbounded-closed?: expected fiber-unbounded-channel" ch))
  (not (fx= (fxand (%fxatom-load-acq (%uch-state ch)) 1) 0)))

(define (fiber-unbounded-len ch)
  (if (not (fiber-unbounded-channel? ch))
      (error "fiber-unbounded-len: expected fiber-unbounded-channel" ch))
  (fxarithmetic-shift-right (%fxatom-load-acq (%uch-state ch)) 2))

(define (fiber-unbounded-empty? ch)
  (if (not (fiber-unbounded-channel? ch))
      (error "fiber-unbounded-empty?: expected fiber-unbounded-channel" ch))
  (fx= (fxarithmetic-shift-right (%fxatom-load-acq (%uch-state ch)) 2) 0))

(define (fiber-unbounded-close! ch)
  (if (not (fiber-unbounded-channel? ch))
      (error "fiber-unbounded-close!: expected fiber-unbounded-channel" ch))
  (%uch-set-closed-bit! (%uch-state ch))
  (%uch-wake-all-receivers! ch)
  #!void)

(define (fiber-unbounded-send! ch val)
  (if (not (fiber-unbounded-channel? ch))
      (error "fiber-unbounded-send!: expected fiber-unbounded-channel" ch))
  (let* ((st (%uch-state ch))
         (rc (%uch-admit-send-fast-c! st)))
    (cond
      ((fx= rc 0)
       (lf-queue-enqueue! (%uch-q ch) val)
       (%seq-cst-fence!)
       (if (not (fx= (fxand (%fxatom-load-rlx st) 2) 0))
           (%uch-wake-one-receiver! ch))
       #t)
      ((fx= rc -2)
       (%uch-wake-all-receivers! ch)
       #f)
      (else #f))))

(define (fiber-unbounded-try-recv! ch #!optional (default #f))
  (if (not (fiber-unbounded-channel? ch))
      (error "fiber-unbounded-try-recv!: expected fiber-unbounded-channel" ch))
  (let ((v (%uch-try-pop-or! ch %UCH-EMPTY)))
    (if (not (eq? v %UCH-EMPTY))
        v
        (let ((s (%fxatom-load-seq (%uch-state ch))))
          (if (and (not (fx= (fxand s 1) 0))
                   (fx= (fxarithmetic-shift-right s 2) 0))
              #!eof
              default)))))

(define (%uch-park-recv-on-sched! ctx raw-k ch)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc %UCH-RETRY))
         (lock (%uch-rx-lock ch))
         (st (%uch-state ch))
         (q (%uch-q ch))
         (parked? #f)
         (direct-val %UCH-EMPTY)
         (got-item? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (%uch-set-rx-wait-bit! st)
    (let ((v (lf-queue-try-dequeue-or! q %UCH-EMPTY)))
      (if (not (eq? v %UCH-EMPTY))
          (begin
            (set! direct-val v)
            (set! got-item? #t)
            (if (and (not (%uch-rx-head ch)) (null? (%uch-sel-rx ch)))
                (%uch-clear-rx-wait-bit! st)))
          (let ((s (%fxatom-load-seq st)))
            (if (and (not (fx= (fxand s 1) 0))
                     (fx= (fxarithmetic-shift-right s 2) 0))
                (begin
                  (set! direct-val #!eof)
                  (if (and (not (%uch-rx-head ch)) (null? (%uch-sel-rx ch)))
                      (%uch-clear-rx-wait-bit! st)))
                (let ((cell (cons fk #f))
                      (t (%uch-rx-tail ch)))
                  (if t
                      (set-cdr! t cell)
                      (%uch-rx-head-set! ch cell))
                  (%uch-rx-tail-set! ch cell)
                  (set! parked? #t))))))
    (%spin-unlock! lock)
    (if parked?
        (%sched-switch-next! ctx)
        (begin
          (if got-item? (%uch-dec-len-and-check-close! ch))
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k direct-val)))))

(define (%uch-park-recv-cont! raw-k ch)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %uch-park-recv-on-sched! ctx raw-k ch)))

(define (fiber-unbounded-recv! ch)
  (if (not (fiber-unbounded-channel? ch))
      (error "fiber-unbounded-recv!: expected fiber-unbounded-channel" ch))
  (let ((st (%uch-state ch)))
    (let loop ()
      (let ((v (%uch-try-pop-or! ch %UCH-EMPTY)))
        (if (not (eq? v %UCH-EMPTY))
            v
            (let ((s (%fxatom-load-seq st)))
              (if (and (not (fx= (fxand s 1) 0))
                       (fx= (fxarithmetic-shift-right s 2) 0))
                  #!eof
                  (let ((w (%carrier-wctx)))
                    (if (%worker-ctx? w)
                        (if (%uch-spin-wait-c! ch w)
                            (loop)
                            (let ((res (##continuation-capture %uch-park-recv-cont! ch)))
                              (if (eq? res %UCH-RETRY)
                                  (loop)
                                  res)))
                        (begin
                          (thread-yield!)
                          (loop)))))))))))

(define (%uch-park-recv-timeout-on-sched! ctx raw-k args)
  (let* ((ch (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc %UCH-RETRY))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (lock (%uch-rx-lock ch))
         (st (%uch-state ch))
         (q (%uch-q ch))
         (parked? #f)
         (direct-val %UCH-EMPTY)
         (got-item? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (%uch-set-rx-wait-bit! st)
    (let ((v (lf-queue-try-dequeue-or! q %UCH-EMPTY)))
      (if (not (eq? v %UCH-EMPTY))
          (begin
            (set! direct-val v)
            (set! got-item? #t)
            (if (and (not (%uch-rx-head ch)) (null? (%uch-sel-rx ch)))
                (%uch-clear-rx-wait-bit! st)))
          (let ((s (%fxatom-load-seq st)))
            (if (and (not (fx= (fxand s 1) 0))
                     (fx= (fxarithmetic-shift-right s 2) 0))
                (begin
                  (set! direct-val #!eof)
                  (if (and (not (%uch-rx-head ch)) (null? (%uch-sel-rx ch)))
                      (%uch-clear-rx-wait-bit! st)))
                (let ((cell (cons entry #f))
                      (t (%uch-rx-tail ch)))
                  (if t
                      (set-cdr! t cell)
                      (%uch-rx-head-set! ch cell))
                  (%uch-rx-tail-set! ch cell)
                  (set! parked? #t))))))
    (%spin-unlock! lock)
    (if (not parked?)
        (begin
          (if got-item? (%uch-dec-len-and-check-close! ch))
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k direct-val))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (not (fx= prev 3))
                      (%uch-unlink-entry! ch entry))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (if (fx= prev 3) %UCH-RETRY %UCH-TIMEOUT)))))))))

(define (%uch-park-recv-timeout-cont! raw-k ch info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %uch-park-recv-timeout-on-sched! ctx raw-k (cons ch info))))

(define (fiber-unbounded-recv-timeout! ch timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-unbounded-channel? ch))
      (error "fiber-unbounded-recv-timeout!: expected fiber-unbounded-channel" ch))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-unbounded-recv-timeout!: expected non-negative real timeout" timeout-secs))
  (let ((st (%uch-state ch)))
    (let ((v (%uch-try-pop-or! ch %UCH-EMPTY)))
      (if (not (eq? v %UCH-EMPTY))
          v
          (let ((s (%fxatom-load-seq st)))
            (cond
              ((and (not (fx= (fxand s 1) 0))
                    (fx= (fxarithmetic-shift-right s 2) 0))
               #!eof)
              ((= timeout-secs 0)
               timeout-val)
              (else
               (let ((deadline (+ (real-time) timeout-secs)))
                 (let loop ()
                   (let ((v2 (%uch-try-pop-or! ch %UCH-EMPTY)))
                     (if (not (eq? v2 %UCH-EMPTY))
                         v2
                         (let ((s2 (%fxatom-load-seq st)))
                           (cond
                             ((and (not (fx= (fxand s2 1) 0))
                                   (fx= (fxarithmetic-shift-right s2 2) 0))
                              #!eof)
                             ((<= (- deadline (real-time)) 0.0)
                              timeout-val)
                             ((%worker-ctx? (%carrier-wctx))
                              (let* ((entry (vector (%make-fxatom 0) #f %UCH-TIMEOUT))
                                     (tbox (cons #f #f))
                                     (info (vector entry deadline tbox))
                                     (res (##continuation-capture
                                           %uch-park-recv-timeout-cont! ch info)))
                                (if (car tbox)
                                    (begin
                                      (%timer-cancel! (car tbox))
                                      (set-car! tbox #f)))
                                (cond
                                  ((eq? res %UCH-RETRY)
                                   (loop))
                                  ((eq? res %UCH-TIMEOUT)
                                   (%uch-unlink-entry! ch entry)
                                   timeout-val)
                                  (else res))))
                             (else
                              (thread-yield!)
                              (loop)))))))))))))))

;; Amortized lock-free batch send: single atomic len admission CAS for `count`
;; elements + batched segmented lf-queue enqueue + single Dekker wake pass.
;; Returns `count` on success, or `#f` if the channel is closed.
(define (fiber-unbounded-send-batch! ch vec
                                     #!optional (start 0) (count #f))
  (if (not (fiber-unbounded-channel? ch))
      (error "fiber-unbounded-send-batch!: expected fiber-unbounded-channel" ch))
  (if (not (vector? vec))
      (error "fiber-unbounded-send-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (cnt (if count count (fx- vlen start))))
    (if (or (not (fixnum? start)) (not (fixnum? cnt))
            (fx< start 0) (fx< cnt 0) (fx> (fx+ start cnt) vlen))
        (error "fiber-unbounded-send-batch!: invalid slice range" start cnt vlen))
    (let ((st (%uch-state ch)))
      (cond
        ((fx= cnt 0)
         (if (fx= (fxand (%fxatom-load-acq st) 1) 0) 0 #f))
        (else
         (let ((rc (%uch-admit-send-n-fast-c! st cnt)))
           (cond
             ((fx= rc 0)
              (lf-queue-enqueue-batch! (%uch-q ch) vec start cnt)
              (%seq-cst-fence!)
              (if (not (fx= (fxand (%fxatom-load-rlx st) 2) 0))
                  (%uch-wake-n-receivers! ch cnt))
              cnt)
             ((fx= rc -2)
              (%uch-wake-all-receivers! ch)
              #f)
             (else #f))))))))

;; Amortized lock-free non-blocking batch receive into `vec` starting at `start`.
;; Returns exact number of items dequeued (0..max-n), or `#!eof` iff closed and empty.
(define (fiber-unbounded-try-recv-batch! ch vec
                                         #!optional (start 0) (max-n #f))
  (if (not (fiber-unbounded-channel? ch))
      (error "fiber-unbounded-try-recv-batch!: expected fiber-unbounded-channel" ch))
  (if (not (vector? vec))
      (error "fiber-unbounded-try-recv-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (lim (if max-n max-n (fx- vlen start))))
    (if (or (not (fixnum? start)) (not (fixnum? lim))
            (fx< start 0) (fx< lim 0) (fx> (fx+ start lim) vlen))
        (error "fiber-unbounded-try-recv-batch!: invalid slice range" start lim vlen))
    (let ((st (%uch-state ch)))
      (if (fx= lim 0)
          (let ((s (%fxatom-load-seq st)))
            (if (and (not (fx= (fxand s 1) 0))
                     (fx= (fxarithmetic-shift-right s 2) 0))
                #!eof
                0))
          (let ((got (lf-queue-try-dequeue-batch! (%uch-q ch) vec start lim)))
            (if (fx> got 0)
                (begin
                  (%uch-dec-len-n-and-check-close! ch got)
                  got)
                (let ((s (%fxatom-load-seq st)))
                  (if (and (not (fx= (fxand s 1) 0))
                           (fx= (fxarithmetic-shift-right s 2) 0))
                      #!eof
                      0))))))))

;; Non-blocking bulk drain companion to `fiber-channel-drain!`.
(define (fiber-unbounded-drain! ch vec #!optional (start 0) (max-n #f))
  (if (not (fiber-unbounded-channel? ch))
      (error "fiber-unbounded-drain!: expected fiber-unbounded-channel" ch))
  (if (not (vector? vec))
      (error "fiber-unbounded-drain!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (lim (if max-n max-n (fx- vlen start))))
    (if (or (not (fixnum? start)) (not (fixnum? lim))
            (fx< start 0) (fx< lim 0) (fx> (fx+ start lim) vlen))
        (error "fiber-unbounded-drain!: invalid slice range" start lim vlen))
    (fiber-unbounded-try-recv-batch! ch vec start lim)))

;; Blocking batched receive park helper: performs the Dekker batch dequeue
;; recheck under rx-lock into vec[start..start+lim-1], returning a positive
;; fixnum count on direct dequeue, #!eof if closed and drained, or %UCH-RETRY
;; when woken after parking.
(define (%uch-park-recv-batch-on-sched! ctx raw-k args)
  (let* ((ch (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc %UCH-RETRY))
         (vec (vector-ref info 0))
         (start (vector-ref info 1))
         (lim (vector-ref info 2))
         (lock (%uch-rx-lock ch))
         (st (%uch-state ch))
         (q (%uch-q ch))
         (parked? #f)
         (direct-res %UCH-EMPTY)
         (got 0))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (%uch-set-rx-wait-bit! st)
    (let ((n (lf-queue-try-dequeue-batch! q vec start lim)))
      (if (fx> n 0)
          (begin
            (set! got n)
            (set! direct-res n)
            (if (and (not (%uch-rx-head ch)) (null? (%uch-sel-rx ch)))
                (%uch-clear-rx-wait-bit! st)))
          (let ((s (%fxatom-load-seq st)))
            (if (and (not (fx= (fxand s 1) 0))
                     (fx= (fxarithmetic-shift-right s 2) 0))
                (begin
                  (set! direct-res #!eof)
                  (if (and (not (%uch-rx-head ch)) (null? (%uch-sel-rx ch)))
                      (%uch-clear-rx-wait-bit! st)))
                (let ((cell (cons fk #f))
                      (t (%uch-rx-tail ch)))
                  (if t
                      (set-cdr! t cell)
                      (%uch-rx-head-set! ch cell))
                  (%uch-rx-tail-set! ch cell)
                  (set! parked? #t))))))
    (%spin-unlock! lock)
    (if parked?
        (%sched-switch-next! ctx)
        (begin
          (if (fx> got 0) (%uch-dec-len-n-and-check-close! ch got))
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k direct-res)))))

(define (%uch-park-recv-batch-cont! raw-k ch info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %uch-park-recv-batch-on-sched! ctx raw-k (cons ch info))))

;; Blocking batched receive into `vec` starting at `start`: drains 1..lim items
;; in one amortized lock-free batch, parking only when empty. Returns fixnum
;; count (0 when lim == 0 and open) or #!eof strictly when closed and empty.
(define (fiber-unbounded-recv-batch! ch vec #!optional (start 0) (max-n #f))
  (if (not (fiber-unbounded-channel? ch))
      (error "fiber-unbounded-recv-batch!: expected fiber-unbounded-channel" ch))
  (if (not (vector? vec))
      (error "fiber-unbounded-recv-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (lim (if max-n max-n (if (fixnum? start) (fx- vlen start) -1))))
    (if (or (not (fixnum? start)) (not (fixnum? lim))
            (fx< start 0) (fx< lim 0) (fx> (fx+ start lim) vlen))
        (error "fiber-unbounded-recv-batch!: invalid slice range" start lim vlen))
    (let ((st (%uch-state ch))
          (q (%uch-q ch)))
      (if (fx= lim 0)
          (let ((s (%fxatom-load-seq st)))
            (if (and (not (fx= (fxand s 1) 0))
                     (fx= (fxarithmetic-shift-right s 2) 0))
                #!eof
                0))
          (let ((info #f))
            (let loop ()
              (let ((got (lf-queue-try-dequeue-batch! q vec start lim)))
                (if (fx> got 0)
                    (begin
                      (%uch-dec-len-n-and-check-close! ch got)
                      got)
                    (let ((s (%fxatom-load-seq st)))
                      (if (and (not (fx= (fxand s 1) 0))
                               (fx= (fxarithmetic-shift-right s 2) 0))
                          #!eof
                          (let ((w (%carrier-wctx)))
                            (if (%worker-ctx? w)
                                (if (%uch-spin-wait-c! ch w)
                                    (loop)
                                    (begin
                                      (if (not info) (set! info (vector vec start lim)))
                                      (let ((res (##continuation-capture
                                                  %uch-park-recv-batch-cont! ch info)))
                                        (if (eq? res %UCH-RETRY)
                                            (loop)
                                            res))))
                                (begin
                                  (thread-yield!)
                                  (loop))))))))))))))

;; Timed blocking batched receive park helper using the 5-state timed entry.
(define (%uch-park-recv-batch-timeout-on-sched! ctx raw-k args)
  (let* ((ch (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc %UCH-RETRY))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (vec (vector-ref info 3))
         (start (vector-ref info 4))
         (lim (vector-ref info 5))
         (est (vector-ref entry 0))
         (lock (%uch-rx-lock ch))
         (st (%uch-state ch))
         (q (%uch-q ch))
         (parked? #f)
         (direct-res %UCH-EMPTY)
         (got 0))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (%uch-set-rx-wait-bit! st)
    (let ((n (lf-queue-try-dequeue-batch! q vec start lim)))
      (if (fx> n 0)
          (begin
            (set! got n)
            (set! direct-res n)
            (if (and (not (%uch-rx-head ch)) (null? (%uch-sel-rx ch)))
                (%uch-clear-rx-wait-bit! st)))
          (let ((s (%fxatom-load-seq st)))
            (if (and (not (fx= (fxand s 1) 0))
                     (fx= (fxarithmetic-shift-right s 2) 0))
                (begin
                  (set! direct-res #!eof)
                  (if (and (not (%uch-rx-head ch)) (null? (%uch-sel-rx ch)))
                      (%uch-clear-rx-wait-bit! st)))
                (let ((cell (cons entry #f))
                      (t (%uch-rx-tail ch)))
                  (if t
                      (set-cdr! t cell)
                      (%uch-rx-head-set! ch cell))
                  (%uch-rx-tail-set! ch cell)
                  (set! parked? #t))))))
    (%spin-unlock! lock)
    (if (not parked?)
        (begin
          (if (fx> got 0) (%uch-dec-len-n-and-check-close! ch got))
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k direct-res))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (not (fx= prev 3))
                      (%uch-unlink-entry! ch entry))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (if (fx= prev 3) %UCH-RETRY %UCH-TIMEOUT)))))))))

(define (%uch-park-recv-batch-timeout-cont! raw-k ch info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %uch-park-recv-batch-timeout-on-sched! ctx raw-k (cons ch info))))

;; Timed blocking batched receive into `vec` starting at `start`.
;; Returns positive fixnum count (or 0 when lim == 0 and open), #!eof iff closed
;; and completely drained, or `timeout-val` (default #f) when `timeout-secs`
;; elapses before any item arrives.
(define (fiber-unbounded-recv-batch-timeout! ch vec timeout-secs
                                             #!optional (timeout-val #f)
                                                        (start 0)
                                                        (max-n #f))
  (if (not (fiber-unbounded-channel? ch))
      (error "fiber-unbounded-recv-batch-timeout!: expected fiber-unbounded-channel" ch))
  (if (not (vector? vec))
      (error "fiber-unbounded-recv-batch-timeout!: expected vector" vec))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-unbounded-recv-batch-timeout!: expected non-negative real timeout" timeout-secs))
  (let* ((vlen (vector-length vec))
         (lim (if max-n max-n (if (fixnum? start) (fx- vlen start) -1))))
    (if (or (not (fixnum? start)) (not (fixnum? lim))
            (fx< start 0) (fx< lim 0) (fx> (fx+ start lim) vlen))
        (error "fiber-unbounded-recv-batch-timeout!: invalid slice range" start lim vlen))
    (let ((st (%uch-state ch))
          (q (%uch-q ch)))
      (if (fx= lim 0)
          (let ((s (%fxatom-load-seq st)))
            (if (and (not (fx= (fxand s 1) 0))
                     (fx= (fxarithmetic-shift-right s 2) 0))
                #!eof
                0))
          (let ((got (lf-queue-try-dequeue-batch! q vec start lim)))
            (if (fx> got 0)
                (begin
                  (%uch-dec-len-n-and-check-close! ch got)
                  got)
                (let ((s (%fxatom-load-seq st)))
                  (cond
                    ((and (not (fx= (fxand s 1) 0))
                          (fx= (fxarithmetic-shift-right s 2) 0))
                     #!eof)
                    ((= timeout-secs 0)
                     timeout-val)
                    (else
                     (let ((deadline (+ (real-time) timeout-secs)))
                       (let loop ((first? #t))
                         (let ((got2 (if first? 0 (lf-queue-try-dequeue-batch! q vec start lim))))
                           (if (fx> got2 0)
                               (begin
                                 (%uch-dec-len-n-and-check-close! ch got2)
                                 got2)
                               (let ((s2 (if first? s (%fxatom-load-seq st))))
                                 (cond
                                   ((and (not first?)
                                         (not (fx= (fxand s2 1) 0))
                                         (fx= (fxarithmetic-shift-right s2 2) 0))
                                    #!eof)
                                   ((and (not first?) (<= (- deadline (real-time)) 0.0))
                                    timeout-val)
                                   ((%worker-ctx? (%carrier-wctx))
                                    (let* ((entry (vector (%make-fxatom 0) #f %UCH-TIMEOUT))
                                           (tbox (cons #f #f))
                                           (info (vector entry deadline tbox vec start lim))
                                           (res (##continuation-capture
                                                 %uch-park-recv-batch-timeout-cont! ch info)))
                                      (if (car tbox)
                                          (begin
                                            (%timer-cancel! (car tbox))
                                            (set-car! tbox #f)))
                                      (cond
                                        ((eq? res %UCH-RETRY)
                                         (loop #f))
                                        ((eq? res %UCH-TIMEOUT)
                                         (%uch-unlink-entry! ch entry)
                                         timeout-val)
                                        (else res))))
                                   (else
                                    (thread-yield!)
                                    (loop #f)))))))))))))))))

;;;============================================================================
