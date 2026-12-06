;;;============================================================================

;;; File: "timer.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Sharded Per-Worker Lazy Min-Heap Timer Wheels & Driver-Integrated Firing
;;;
;;; Lazily initializes per-worker monotonic microsecond min-heap timer shards
;;; on first timer use. On native builds with an OS parker, zero background
;;; timer threads are spawned: carriers poll expired timers in-band and arm
;;; exact microsecond deadlines directly in kqueue/epoll/ulock waits. On
;;; targets without an OS parker, a fallback shard thread guarantees progress.
;;; Fast-cancelled timers skip the min-heap completely, live heaps self-compact
;;; in O(K) Floyd time, and any fallback shards join cleanly on shutdown.

(define-type %timer-wheel
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000007
  constructor: %make-timer-wheel
  predicate: %timer-wheel?
  (heap       %tw-heap       %tw-heap-set!)      ;; min-heap vector guarded by heap-lock
  (len        %tw-len        %tw-len-set!)       ;; active heap length
  (stop?      %tw-stop?      %tw-stop?-set!)     ;; shutdown flag under in-lock
  (thread     %tw-thread     %tw-thread-set!)    ;; shard thread
  (dead       %tw-dead)                          ;; padded fxatom cancelled count for compaction
  (in-lock    %tw-in-lock)                       ;; fxatom spinlock for inbox & wake-dl
  (inbox      %tw-inbox      %tw-inbox-set!)     ;; list of newly scheduled timer nodes
  (wake-dl    %tw-wake-dl    %tw-wake-dl-set!)   ;; fx us target: -1=awake, 0=parked-empty, >0=parked-dl
  (heap-lock  %tw-heap-lock)                     ;; fxatom trylock protecting heap & len
  (next-dl-us %tw-next-dl-us))                   ;; fxatom earliest pending deadline in us (0=none)

;; Monotonic microsecond clock (always >= 1 so 0 unambiguously denotes empty).
(define (%timer-now-us)
  (macro-if-c-compiled
   (##c-code "___RESULT = ___FIX((___WORD)fiber_monotonic_us());")
   (fx+ (inexact->exact (floor (* (real-time) 1000000.0))) 1)))

;; Convert non-negative relative seconds (fixnum or flonum) to clamped
;; microseconds fixnum in [0, 31536000000000] without boxing flonums.
(define (%timer-rel-us-c secs)
  (macro-if-c-compiled
   (##c-code
    "double ___s = ___FIXNUMP(___ARG1) ? (double)___INT(___ARG1) : ___F64UNBOX(___ARG1);
     ___WORD ___u = 0;
     if (___s > 0.0) {
       double ___us = ___s * 1000000.0;
       if (___us >= 31536000000000.0) {
         ___u = (___WORD)31536000000000LL;
       } else {
         ___WORD ___fl = (___WORD)___us;
         ___u = ((double)___fl < ___us) ? (___fl + 1) : ___fl;
       }
     }
     ___RESULT = ___FIX(___u);"
    secs)
   (if (<= secs 0.0)
       0
       (let ((u (inexact->exact (ceiling (* secs 1000000.0)))))
         (if (> u 31536000000000) 31536000000000 u)))))

;; Compute monotonic microsecond deadline fixnum from non-negative relative seconds.
(define (%timer-deadline-us secs)
  (let ((s (if (or (fixnum? secs) (flonum? secs)) secs (exact->inexact secs))))
    (fx+ (%timer-now-us) (%timer-rel-us-c s))))

;; Timer node layout: #(deadline-us kind state-fx payload tw)
;;   state-fx (slot 2): embedded atomic fixnum: 0 = ACTIVE, 1 = FIRED/CANCELLED
;;   kind: 'sleep (payload = fk), 'select (payload = sel-entry),
;;         'cancel (payload = nursery), 'cancel-token (payload = fiber-cancel-token),
;;         'cv-timeout (payload = cv-entry),
;;         'oneshot-timeout (payload = #(os fk tstate)),
;;         'sem-timeout (payload = #(est need fk)),
;;         'barrier-timeout (payload = (bar . entry)),
;;         or 'timed-entry (payload = #(est fk timeout-val))

(define (%timer-node-state-rlx node)
  (macro-if-c-compiled
   (##c-code
    "___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)) + 2;
     ___RESULT = ___atomic_word_load(___p, 0);"
    node)
   (##vector-ref node 2)))

(define (%timer-node-claim-c! node)
  (macro-if-c-compiled
   (##c-code
    "___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)) + 2;
     ___RESULT = (___atomic_word_cas(___p, ___FIX(0), ___FIX(1), 4) == ___FIX(0))
                 ? ___TRU : ___FAL;"
    node)
   (if (fx= (##vector-ref node 2) 0)
       (begin (##vector-set! node 2 1) #t)
       #f)))

;; Shared 5-state timed waiter entry protocol (%timed-entry-claim!,
;; %timed-entry-timeout!, %timed-entry-park!) is provided by waiter.scm.

;; Atomically lower `next-dl-us` to `dl-us` when earlier than current earliest.
;; Returns #t iff `dl-us` actually tightened `next-dl-us` (0 -> dl or dl < cur).
(define (%tw-update-next-dl! tw dl-us)
  (let ((atom (%tw-next-dl-us tw)))
    (let loop ()
      (let ((cur (%fxatom-load-rlx atom)))
        (if (or (fx= cur 0) (fx< dl-us cur))
            (if (fx= (%fxatom-cas-seq! atom cur dl-us) cur)
                #t
                (loop))
            #f)))))

;; In-place O(K) Floyd heap compaction under heap-lock: drops all
;; cancelled/fired entries (state != 0), releases dead references for GC,
;; and restores min-heap order.
(define (%th-compact! tw)
  (let* ((heap (%tw-heap tw))
         (len (%tw-len tw))
         (k 0))
    (let scan ((i 0))
      (if (fx< i len)
          (let ((node (vector-ref heap i)))
            (if (fx= (%timer-node-state-rlx node) 0)
                (begin
                  (if (not (fx= k i))
                      (vector-set! heap k node))
                  (set! k (fx+ k 1))))
            (scan (fx+ i 1)))))
    (let clr ((i k))
      (if (fx< i len)
          (begin
            (vector-set! heap i #f)
            (clr (fx+ i 1)))))
    (%tw-len-set! tw k)
    (%fxatom-set-rlx! (%tw-dead tw) 0)
    ;; Floyd bottom-up sift-down
    (let build ((i (fx- (fxarithmetic-shift-right k 1) 1)))
      (if (fx>= i 0)
          (let* ((node (vector-ref heap i))
                 (dl (vector-ref node 0)))
            (let down ((j i))
              (let ((l (fx+ (fx* j 2) 1)))
                (if (fx< l k)
                    (let* ((r (fx+ l 1))
                           (best (if (and (fx< r k)
                                          (fx< (vector-ref (vector-ref heap r) 0)
                                               (vector-ref (vector-ref heap l) 0)))
                                     r l))
                           (bnode (vector-ref heap best)))
                      (if (fx< (vector-ref bnode 0) dl)
                          (begin
                            (vector-set! heap j bnode)
                            (vector-set! heap best node)
                            (down best)))))))
            (build (fx- i 1)))))))

(define (%th-push! tw node)
  (let* ((heap (%tw-heap tw))
         (len (%tw-len tw))
         (cap (vector-length heap)))
    (if (or (fx= len cap)
            (and (fx>= len 32)
                 (fx>= (fx* (%fxatom-load-rlx (%tw-dead tw)) 2) len)))
        (begin
          (%th-compact! tw)
          (set! len (%tw-len tw))))
    (if (fx= len cap)
        (let ((nheap (make-vector (fx* cap 2) #f)))
          (let cp ((i 0))
            (if (fx< i len)
                (begin
                  (vector-set! nheap i (vector-ref heap i))
                  (cp (fx+ i 1)))))
          (%tw-heap-set! tw nheap)
          (set! heap nheap)))
    (vector-set! heap len node)
    (%tw-len-set! tw (fx+ len 1))
    ;; Sift up by monotonic microsecond deadline (index 0)
    (let ((dl (vector-ref node 0)))
      (let up ((i len))
        (if (fx> i 0)
            (let* ((p (fxarithmetic-shift-right (fx- i 1) 1))
                   (pnode (vector-ref heap p)))
              (if (fx< dl (vector-ref pnode 0))
                  (begin
                    (vector-set! heap i pnode)
                    (vector-set! heap p node)
                    (up p)))))))))

(define (%th-pop! tw)
  (let* ((heap (%tw-heap tw))
         (len (%tw-len tw))
         (root (vector-ref heap 0))
         (nlen (fx- len 1)))
    (%tw-len-set! tw nlen)
    (if (fx= nlen 0)
        (vector-set! heap 0 #f)
        (let ((last (vector-ref heap nlen)))
          (vector-set! heap nlen #f)
          (vector-set! heap 0 last)
          (let ((dl (vector-ref last 0)))
            (let down ((i 0))
              (let ((l (fx+ (fx* i 2) 1)))
                (if (fx< l nlen)
                    (let* ((r (fx+ l 1))
                           (best (if (and (fx< r nlen)
                                          (fx< (vector-ref (vector-ref heap r) 0)
                                               (vector-ref (vector-ref heap l) 0)))
                                     r l))
                           (bnode (vector-ref heap best)))
                      (if (fx< (vector-ref bnode 0) dl)
                          (begin
                            (vector-set! heap i bnode)
                            (vector-set! heap best last)
                            (down best))))))))))
    root))

(define (%timer-fire-node! sched node)
  (if (%timer-node-claim-c! node)
      (let ((kind (vector-ref node 1))
            (payload (vector-ref node 3)))
        (vector-set! node 3 #f)
        (cond
          ((eq? kind 'sleep)
           (%fk-val-set! payload #!void)
           (%wake-fk-affinity! payload))
          ((eq? kind 'cancel)
           (nursery-cancel! payload))
          ((eq? kind 'cancel-token)
           (fiber-cancel-token-cancel! payload))
          ((eq? kind 'cv-timeout)
           (%cv-timeout-entry! payload))
          ((eq? kind 'oneshot-timeout)
           (%oneshot-timeout-wake! payload))
          ((eq? kind 'sem-timeout)
           (%fsem-timeout-entry! payload))
          ((eq? kind 'barrier-timeout)
           (%bar-timeout-entry! payload))
          ((eq? kind 'timed-entry)
           (%timed-entry-timeout! payload))
          (else
           (%ch-sel-wake-entry! payload))))))

;; Drain inbox into heap and collect all expired live nodes under caller-held
;; `heap-lock`. Updates `next-dl-us` atomically before returning `(to-fire . had-work?)`
;; (or `'stop` when `set-awake?` is #t and shutdown was requested).
(define (%tw-drain-locked! tw now-us set-awake?)
  (let ((in-lock (%tw-in-lock tw))
        (batch '())
        (stop? #f))
    (%spin-lock! in-lock)
    (set! batch (%tw-inbox tw))
    (%tw-inbox-set! tw '())
    (set! stop? (%tw-stop? tw))
    (if set-awake? (%tw-wake-dl-set! tw -1))
    (%spin-unlock! in-lock)
    (if (and set-awake? stop?)
        'stop
        (begin
          ;; Ingest only still-live nodes (fast-cancelled nodes skip the heap!)
          (let ing ((xs batch))
            (if (pair? xs)
                (let ((nd (car xs)))
                  (if (fx= (%timer-node-state-rlx nd) 0)
                      (%th-push! tw nd))
                  (ing (cdr xs)))))
          ;; Collect all expired roots; discard already-cancelled roots
          (let ((to-fire '()))
            (let drain ()
              (if (fx> (%tw-len tw) 0)
                  (let ((root (vector-ref (%tw-heap tw) 0)))
                    (cond
                      ((not (fx= (%timer-node-state-rlx root) 0))
                       (%th-pop! tw)
                       (drain))
                      ((fx<= (vector-ref root 0) now-us)
                       (let ((nd (%th-pop! tw)))
                         (set! to-fire (cons nd to-fire))
                         (drain)))
                      (else #!void)))))
            ;; Publish accurate earliest remaining deadline across heap & inbox
            (let ((heap-dl (if (fx> (%tw-len tw) 0)
                               (vector-ref (vector-ref (%tw-heap tw) 0) 0)
                               0)))
              (if (fx= heap-dl 0)
                  (%fxatom-set-rlx! (%tw-dead tw) 0))
              (%spin-lock! in-lock)
              (let ((min-dl
                     (let scan ((xs (%tw-inbox tw)) (m heap-dl))
                       (if (pair? xs)
                           (let ((d (vector-ref (car xs) 0)))
                             (scan (cdr xs)
                                   (if (or (fx= m 0) (fx< d m)) d m)))
                           m))))
                (%fxatom-set-seq! (%tw-next-dl-us tw) min-dl))
              (%spin-unlock! in-lock))
            (cons to-fire (or (pair? batch) (pair? to-fire))))))))

;; Non-blocking carrier in-band timer poll for one shard: 1 relaxed load when
;; no timer is due; trylocks `heap-lock` so carriers never block on `%timer-loop`.
(define (%timer-poll-shard! sched tw now-us)
  (let ((ndl (%fxatom-load-rlx (%tw-next-dl-us tw))))
    (if (and (fx> ndl 0) (fx<= ndl now-us))
        (let ((hl (%tw-heap-lock tw)))
          (if (fx= (%fxatom-cas-seq! hl 0 1) 0)
              (let ((res (%tw-drain-locked! tw now-us #f)))
                (%fxatom-set-rel! hl 0)
                (if (pair? res)
                    (let flp ((xs (car res)))
                      (if (pair? xs)
                          (begin
                            (%timer-fire-node! sched (car xs))
                            (flp (cdr xs))))))))))))

;; Poll the calling carrier's own timer shard in-band (0 overhead if unused).
(define (%timer-poll-local! ctx)
  (let* ((sched (%wctx-sched ctx))
         (shards (%sched-timer sched)))
    (if shards
        (let ((tw (##vector-ref shards (%wctx-wid ctx))))
          (if tw
              (let ((ndl (%fxatom-load-rlx (%tw-next-dl-us tw))))
                (if (fx> ndl 0)
                    (%timer-poll-shard! sched tw (%timer-now-us)))))))))

;; Fast C pre-scan returning the first shard index with an expired deadline
;; (or -1 if no shard is due), reading the monotonic clock at most once.
(define (%timer-first-due-c shards)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___sv = ___BODY_AS(___ARG1, ___tVECTOR);
     ___WORD ___n = ___INT(___VECTORLENGTH(___ARG1));
     ___WORD ___now = 0;
     ___WORD ___found = -1;
     for (___WORD ___i = 0; ___i < ___n; ___i++) {
       ___SCMOBJ ___tw = ___sv[___i];
       if (___tw != ___FAL) {
         ___WORD *___tf = ___BODY_AS(___tw, ___tSTRUCTURE);
         ___VOLATILE ___WORD *___np = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___tf[10], ___tVECTOR));
         ___WORD ___ndl = ___INT(___atomic_word_load(___np, 0));
         if (___ndl > 0) {
           if (___now == 0) ___now = (___WORD)fiber_monotonic_us();
           if (___ndl <= ___now) { ___found = ___i; break; }
         }
       }
     }
     ___RESULT = ___FIX(___found);"
    shards)
   0))

;; Poll all active timer shards for expired timers (called on carrier idle/wake).
(define (%timer-poll-all-due! sched)
  (let ((shards (%sched-timer sched)))
    (if shards
        (let ((start (%timer-first-due-c shards)))
          (if (fx>= start 0)
              (let ((n (vector-length shards))
                    (now-us (%timer-now-us)))
                (let lp ((i start))
                  (if (fx< i n)
                      (let ((tw (##vector-ref shards i)))
                        (if tw
                            (let ((ndl (%fxatom-load-rlx (%tw-next-dl-us tw))))
                              (if (and (fx> ndl 0) (fx<= ndl now-us))
                                  (%timer-poll-shard! sched tw now-us))))
                        (lp (fx+ i 1)))))))))))

;; Fast O(W) check whether any timer shard currently has a pending deadline.
(define (%timer-any-pending? sched)
  (let ((shards (%sched-timer sched)))
    (if (not shards)
        #f
        (macro-if-c-compiled
         (##c-code
          "___WORD *___sv = ___BODY_AS(___ARG1, ___tVECTOR);
           ___WORD ___n = ___INT(___VECTORLENGTH(___ARG1));
           ___SCMOBJ ___res = ___FAL;
           for (___WORD ___i = 0; ___i < ___n; ___i++) {
             ___SCMOBJ ___tw = ___sv[___i];
             if (___tw != ___FAL) {
               ___WORD *___tf = ___BODY_AS(___tw, ___tSTRUCTURE);
               ___VOLATILE ___WORD *___np = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___tf[10], ___tVECTOR));
               if (___INT(___atomic_word_load(___np, 1)) > 0) { ___res = ___TRU; break; }
             }
           }
           ___RESULT = ___res;"
          shards)
         (let ((n (vector-length shards)))
           (let lp ((i 0))
             (if (fx< i n)
                 (let ((tw (##vector-ref shards i)))
                   (if (and tw (fx> (%fxatom-load-acq (%tw-next-dl-us tw)) 0))
                       #t
                       (lp (fx+ i 1))))
                 #f)))))))

;; Compute earliest remaining wait in microseconds across all active timer
;; shards, clamped to [25, max-us], or 0 if a timer is already expired.
(define (%timer-earliest-wait-us sched max-us)
  (let ((shards (%sched-timer sched)))
    (if (not shards)
        max-us
        (macro-if-c-compiled
         (##c-code
          "___WORD *___sv = ___BODY_AS(___ARG1, ___tVECTOR);
           ___WORD ___n = ___INT(___VECTORLENGTH(___ARG1));
           ___WORD ___maxu = ___INT(___ARG2);
           ___WORD ___min_dl = 0;
           for (___WORD ___i = 0; ___i < ___n; ___i++) {
             ___SCMOBJ ___tw = ___sv[___i];
             if (___tw != ___FAL) {
               ___WORD *___tf = ___BODY_AS(___tw, ___tSTRUCTURE);
               ___VOLATILE ___WORD *___np = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___tf[10], ___tVECTOR));
               ___WORD ___ndl = ___INT(___atomic_word_load(___np, 0));
               if (___ndl > 0 && (___min_dl == 0 || ___ndl < ___min_dl)) ___min_dl = ___ndl;
             }
           }
           if (___min_dl == 0) {
             ___RESULT = ___ARG2;
           } else {
             ___WORD ___rem = ___min_dl - (___WORD)fiber_monotonic_us();
             if (___rem <= 0) ___RESULT = ___FIX(0);
             else if (___rem >= ___maxu) ___RESULT = ___ARG2;
             else if (___rem < 25) ___RESULT = ___FIX(25);
             else ___RESULT = ___FIX(___rem);
           }"
          shards max-us)
         (let ((n (vector-length shards))
               (min-dl 0))
           (let lp ((i 0))
             (if (fx< i n)
                 (let ((tw (##vector-ref shards i)))
                   (if tw
                       (let ((ndl (%fxatom-load-rlx (%tw-next-dl-us tw))))
                         (if (and (fx> ndl 0) (or (fx= min-dl 0) (fx< ndl min-dl)))
                             (set! min-dl ndl))))
                   (lp (fx+ i 1)))))
           (if (fx= min-dl 0)
               max-us
               (let ((rem (fx- min-dl (%timer-now-us))))
                 (cond
                   ((fx<= rem 0) 0)
                   ((fx>= rem max-us) max-us)
                   ((fx< rem 25) 25)
                   (else rem)))))))))

(define (%timer-loop sched tw)
  (let ((in-lock (%tw-in-lock tw))
        (hl (%tw-heap-lock tw)))
    (let loop ()
      (let ((now-us (%timer-now-us))
            (res #f)
            (target-dl 0))
        (%spin-lock! hl)
        (set! res (%tw-drain-locked! tw now-us #t))
        (if (not (eq? res 'stop))
            (set! target-dl (if (fx> (%tw-len tw) 0)
                                (vector-ref (vector-ref (%tw-heap tw) 0) 0)
                                0)))
        (%spin-unlock! hl)
        (if (eq? res 'stop)
            #!void
            (let ((to-fire (car res))
                  (had-work? (cdr res)))
              ;; Fire expired timers outside heap-lock to prevent lock nesting
              (let flp ((xs to-fire))
                (if (pair? xs)
                    (begin
                      (%timer-fire-node! sched (car xs))
                      (flp (cdr xs)))))
              ;; Flush coalesced wake tokens, then publish wake-dl under in-lock.
              ;; 5ms grace-window hysteresis: when heap empties after active
              ;; timer traffic, sleep with wdl = now + 5ms so subsequent >=5ms
              ;; fast-cancelled timers skip `thread-send` wakeups completely;
              ;; if no timers arrive during the 5ms window, enter 0%-CPU idle.
              (let flush ()
                (if (thread-receive 0 #f) (flush)))
              (let* ((sleep-dl (if (and (fx= target-dl 0) had-work?)
                                   (fx+ (%timer-now-us) 5000)
                                   target-dl))
                     (retry? #f))
                (%spin-lock! in-lock)
                (if (or (%tw-stop? tw) (pair? (%tw-inbox tw)))
                    (set! retry? #t)
                    (%tw-wake-dl-set! tw sleep-dl))
                (%spin-unlock! in-lock)
                (cond
                  (retry? (loop))
                  ((fx= sleep-dl 0)
                   (thread-receive)
                   (loop))
                  (else
                   (let ((rem-us (fx- sleep-dl (%timer-now-us))))
                     (if (fx> rem-us 0)
                         (thread-receive (* rem-us 1e-6) #f))
                     (loop)))))))))))

;; Lazy per-worker sharded timer bank: allocates the shard vector and each
;; worker's timer wheel thread strictly on first timer use by that worker
;; (0 threads when timers are unused; zero cross-core timer lock contention).
(define (%sched-init-timer-shard! sched wid)
  (let ((tlock (%sched-timer-lock sched))
        (start-thr #f)
        (result #f))
    (%spin-lock! tlock)
    (let ((shards (%sched-timer sched)))
      (if (not shards)
          (let ((nv (make-vector (%sched-num-workers sched) #f)))
            (%seq-cst-fence!)
            (%sched-timer-set! sched nv)
            (set! shards nv)))
      (let ((existing (##vector-ref shards wid)))
        (if existing
            (set! result existing)
            (let* ((ntw (%make-timer-wheel
                         (make-vector 16 #f)
                         0
                         #f
                         #f
                         (%make-padded-fxatom 0)
                         (%make-fxatom 0)
                         '()
                         -1
                         (%make-fxatom 0)
                         (%make-fxatom 0)))
                   (thr (if (%sched-parker sched)
                            #f
                            (make-thread (lambda () (%timer-loop sched ntw))))))
              (%tw-thread-set! ntw thr)
              (%seq-cst-fence!)
              (##vector-set! shards wid ntw)
              (set! start-thr thr)
              (set! result ntw)))))
    (%spin-unlock! tlock)
    (if start-thr (thread-start! start-thr))
    result))

(define (%sched-ensure-timer-shard! sched wid)
  (let ((shards (%sched-timer sched)))
    (if shards
        (let ((tw (##vector-ref shards wid)))
          (if tw tw (%sched-init-timer-shard! sched wid)))
        (%sched-init-timer-shard! sched wid))))

(define (%timer-schedule-us! sched dl-us rem-us kind payload)
  (let* ((raw-ctx (%carrier-wctx))
         (wid (if (%worker-ctx? raw-ctx) (%wctx-wid raw-ctx) 0))
         (tw (%sched-ensure-timer-shard! sched wid))
         (in-lock (%tw-in-lock tw))
         (node (vector dl-us kind 0 payload tw))
         (wake? #f))
    (%spin-lock! in-lock)
    (%tw-inbox-set! tw (cons node (%tw-inbox tw)))
    (let ((wdl (%tw-wake-dl tw)))
      (if (or (fx= wdl 0) (and (fx> wdl 0) (fx< dl-us wdl)))
          (begin
            (%tw-wake-dl-set! tw -1)
            (set! wake? #t))))
    (%spin-unlock! in-lock)
    (let ((tightened? (%tw-update-next-dl! tw dl-us)))
      (if wake?
          (let ((thr (%tw-thread tw)))
            (if thr (thread-send thr #t))))
      ;; Smart wake: only wake a sleeping OS parker/driver when `dl-us` actually
      ;; tightened the shard's earliest deadline below the 2ms park ceiling, and
      ;; wake carriers parked on blocking-pool condvar via Dekker handshake so
      ;; Carrier 0 transitions to the timed parker for exact timeout firing.
      (if tightened?
          (begin
            (if (fx< rem-us 2000)
                (macro-if-c-compiled
                 (let ((pk (%sched-parker sched)))
                   (if pk
                       (##c-code
                        "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
                         fiber_parker_wake_one_uncond_ptr(___p);
                         ___RESULT = ___VOID;"
                        pk)))
                 (%parker-wake-one! sched)))
            (let ((bp (%sched-blocking sched)))
              (if (and bp (fx> (%fxatom-load-seq (%bp-car-waiters bp)) 0))
                  (%bp-wake-all-carriers! bp))))))
    node))

(define (%timer-schedule-dl-us! sched dl-us kind payload)
  (let ((rem (fx- dl-us (%timer-now-us))))
    (%timer-schedule-us! sched dl-us (if (fx<= rem 0) 0 rem) kind payload)))

(define (%timer-schedule-rel! sched secs kind payload)
  (let* ((s (if (or (fixnum? secs) (flonum? secs)) secs (exact->inexact secs)))
         (raw-us (%timer-rel-us-c s))
         (dl-us (fx+ (%timer-now-us) raw-us)))
    (%timer-schedule-us! sched dl-us raw-us kind payload)))

(define (%timer-schedule! sched deadline kind payload)
  (if (fixnum? deadline)
      (%timer-schedule-dl-us! sched deadline kind payload)
      (let ((rem-s (- deadline (real-time))))
        (%timer-schedule-rel! sched (if (<= rem-s 0.0) 0.0 rem-s) kind payload))))

;; O(1) lock-free cancellation: only the winner of embedded CAS(0 -> 1) clears
;; the payload reference and increments dead count for amortized heap compaction.
(define (%timer-cancel! node)
  (if node
      (if (%timer-node-claim-c! node)
          (begin
            (vector-set! node 3 #f)
            (%fxatom-add-acqrel! (%tw-dead (vector-ref node 4)) 1)))))

(define (%timer-shutdown! sched)
  (let ((shards (%sched-timer sched)))
    (if (vector? shards)
        (let ((n (vector-length shards)))
          ;; Signal all active shards to stop in parallel
          (let slp ((i 0))
            (if (fx< i n)
                (let ((tw (##vector-ref shards i)))
                  (if tw
                      (let ((in-lock (%tw-in-lock tw))
                            (thr (%tw-thread tw)))
                        (%spin-lock! in-lock)
                        (%tw-stop?-set! tw #t)
                        (%spin-unlock! in-lock)
                        (if thr (thread-send thr #t))))
                  (slp (fx+ i 1)))))
          ;; Join all materialized shard threads cleanly
          (let jlp ((i 0))
            (if (fx< i n)
                (let ((tw (##vector-ref shards i)))
                  (if tw
                      (let ((thr (%tw-thread tw)))
                        (if thr (thread-join! thr))))
                  (jlp (fx+ i 1)))))))))

(define (%sleep-park-on-sched! ctx raw-k seconds)
  (let* ((sched (%wctx-sched ctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #!void)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%timer-schedule-rel! sched seconds 'sleep fk)
    (%sched-switch-next! ctx)))

(define (%sleep-park-cont! raw-k seconds)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %sleep-park-on-sched! ctx raw-k seconds)))

;; Non-blocking fiber sleep: parks only the calling fiber on the calling
;; worker's lazy min-heap timer shard without blocking any OS carrier thread.
(define (fiber-sleep! seconds)
  (if (or (not (real? seconds)) (< seconds 0))
      (error "fiber-sleep!: expected non-negative real seconds" seconds))
  (let ((ctx (%carrier-wctx)))
    (cond
      ((= seconds 0)
       (if (%worker-ctx? ctx) (fiber-yield) (thread-yield!))
       #!void)
      ((%worker-ctx? ctx)
       (##continuation-capture %sleep-park-cont! seconds)
       #!void)
      (else
       (thread-sleep! seconds)
       #!void))))

;;;============================================================================
