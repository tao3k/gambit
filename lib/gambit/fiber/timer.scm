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
  (inbox      %tw-inbox      %tw-inbox-set!)     ;; intrusive #f-terminated list via node[5]
  (wake-dl    %tw-wake-dl    %tw-wake-dl-set!)   ;; fx us target: -1=awake, 0=parked-empty, >0=parked-dl
  (heap-lock  %tw-heap-lock)                     ;; fxatom trylock protecting heap & len
  (next-dl-us %tw-next-dl-us)                    ;; fxatom earliest pending deadline in us (0=none)
  (had-work?  %tw-had-work?  %tw-had-work?-set!)) ;; recorded under heap-lock for %timer-loop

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
         (k (let scan ((i 0) (k 0))
              (if (fx< i len)
                  (let ((node (vector-ref heap i)))
                    (if (fx= (%timer-node-state-rlx node) 0)
                        (begin
                          (if (not (fx= k i))
                              (vector-set! heap k node))
                          (scan (fx+ i 1) (fx+ k 1)))
                        (scan (fx+ i 1) k)))
                  k))))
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
  (let ((len0 (%tw-len tw))
        (cap0 (vector-length (%tw-heap tw))))
    (if (or (fx= len0 cap0)
            (and (fx>= len0 32)
                 (fx>= (fx* (%fxatom-load-rlx (%tw-dead tw)) 2) len0)))
        (%th-compact! tw)))
  (let* ((heap0 (%tw-heap tw))
         (len (%tw-len tw))
         (cap (vector-length heap0))
         (heap (if (fx= len cap)
                   (let ((nheap (make-vector (fx* cap 2) #f)))
                     (let cp ((i 0))
                       (if (fx< i len)
                           (begin
                             (vector-set! nheap i (vector-ref heap0 i))
                             (cp (fx+ i 1)))))
                     (%tw-heap-set! tw nheap)
                     nheap)
                   heap0)))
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
           (%wake-fk-affinity! payload)
           (let ((ctx (%carrier-wctx)))
             (if (%worker-ctx? ctx) (%free-sleep-node! ctx node))))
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

;; Drain intrusive inbox into heap and collect expired live nodes under
;; caller-held `heap-lock`. Returns intrusive `#f`-terminated `to-fire` list
;; (linked via node[5]) or `'stop`; records `had-work?` in `tw` with 0 conses.
(define (%tw-drain-locked! tw now-us set-awake?)
  (let ((in-lock (%tw-in-lock tw)))
    (%spin-lock! in-lock)
    (let ((batch (%tw-inbox tw))
          (stop? (%tw-stop? tw)))
      (%tw-inbox-set! tw #f)
      (if set-awake? (%tw-wake-dl-set! tw -1))
      (%spin-unlock! in-lock)
      (if (and set-awake? stop?)
          'stop
          (begin
            (let ing ((nd batch))
              (if nd
                  (let ((nxt (##vector-ref nd 5)))
                    (##vector-set! nd 5 #f)
                    (if (fx= (%timer-node-state-rlx nd) 0) (%th-push! tw nd))
                    (ing nxt))))
            (let ((to-fire
                   (let drain ((acc #f))
                     (if (fx> (%tw-len tw) 0)
                         (let ((root (vector-ref (%tw-heap tw) 0)))
                           (cond
                             ((not (fx= (%timer-node-state-rlx root) 0))
                              (%th-pop! tw)
                              (drain acc))
                             ((fx<= (vector-ref root 0) now-us)
                              (let ((nd (%th-pop! tw)))
                                (##vector-set! nd 5 acc)
                                (drain nd)))
                             (else acc)))
                         acc))))
              (let ((heap-dl (if (fx> (%tw-len tw) 0)
                                 (vector-ref (vector-ref (%tw-heap tw) 0) 0)
                                 0)))
                (if (fx= heap-dl 0) (%fxatom-set-rlx! (%tw-dead tw) 0))
                (%spin-lock! in-lock)
                (let ((min-dl
                       (let scan ((nd (%tw-inbox tw)) (m heap-dl))
                         (if nd
                             (let ((d (vector-ref nd 0)))
                               (scan (##vector-ref nd 5)
                                     (if (or (fx= m 0) (fx< d m)) d m)))
                             m))))
                  (%fxatom-set-seq! (%tw-next-dl-us tw) min-dl))
                (%spin-unlock! in-lock))
              (%tw-had-work?-set! tw (if (or batch to-fire) #t #f))
              to-fire))))))

(define (%timer-poll-shard! sched tw now-us)
  (let ((ndl (%fxatom-load-rlx (%tw-next-dl-us tw))))
    (if (and (fx> ndl 0) (fx<= ndl now-us))
        (let ((hl (%tw-heap-lock tw)))
          (if (fx= (%fxatom-cas-seq! hl 0 1) 0)
              (let ((res (%tw-drain-locked! tw now-us #f)))
                (%fxatom-set-rel! hl 0)
                (let flp ((nd res))
                  (if nd
                      (let ((nxt (##vector-ref nd 5)))
                        (##vector-set! nd 5 #f)
                        (%timer-fire-node! sched nd)
                        (flp nxt))))))))))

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

(define (%timer-republish-global-min-c! parker shards)
  (macro-if-c-compiled
   (if parker
       (##c-code
        "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
         if (___p) {
           ___WORD *___sv = ___BODY_AS(___ARG2, ___tVECTOR), ___n = ___INT(___VECTORLENGTH(___ARG2));
           for (int ___att = 0; ___att < 4; ___att++) {
             uint64_t ___cur = __atomic_load_n(&___p->timer_state, __ATOMIC_SEQ_CST), ___cdl = ___cur & FIBER_TIMER_DL_MASK;
             if (___cdl == 0ULL || (___cdl > (uint64_t)fiber_monotonic_us() && (___cur & FIBER_TIMER_SCAN_BIT) == 0ULL)) break;
             uint64_t ___old_st = __atomic_fetch_or(&___p->timer_state, FIBER_TIMER_SCAN_BIT, __ATOMIC_SEQ_CST) | FIBER_TIMER_SCAN_BIT;
             uint64_t ___min_dl = 0ULL;
             for (___WORD ___i = 0; ___i < ___n; ___i++) {
               ___SCMOBJ ___tw = ___sv[___i];
               if (___tw != ___FAL) {
                 ___WORD ___ndl = ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___BODY_AS(___tw, ___tSTRUCTURE)[10], ___tVECTOR)), 4));
                 if (___ndl > 0 && (___min_dl == 0ULL || (uint64_t)___ndl < ___min_dl)) ___min_dl = (uint64_t)___ndl;
               }
             }
             if (fiber_timer_republish_cas(___p, ___old_st, ___min_dl)) break;
             if (___att == 3) { __atomic_fetch_and(&___p->timer_state, ~FIBER_TIMER_SCAN_BIT, __ATOMIC_SEQ_CST); if (___min_dl != 0ULL) fiber_timer_tighten_global_min(___p, ___min_dl); }
           }
         }
         ___RESULT = ___VOID;"
        parker shards))
   #!void))

;; Fast O(1) check whether `parker->timer_state` min_dl is currently due.
(define (%timer-global-due-c? parker)
  (macro-if-c-compiled
   (if parker
       (##c-code
        "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
         if (!___p) {
           ___RESULT = ___TRU;
         } else {
           uint64_t ___mdl = __atomic_load_n(&___p->timer_state, __ATOMIC_ACQUIRE) & FIBER_TIMER_DL_MASK;
           ___RESULT = (___mdl != 0ULL && ___mdl <= fiber_monotonic_us()) ? ___TRU : ___FAL;
         }"
        parker)
       #t)
   #t))

;; Poll all active timer shards for expired timers (called on carrier idle/wake).
;; O(1) fast-skip via `parker->timer_min_dl_us` when no timer across any shard is due.
(define (%timer-poll-all-due! sched)
  (let ((shards (%sched-timer sched)))
    (if shards
        (let ((parker (%sched-parker sched)))
          (if (%timer-global-due-c? parker)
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
                              (lp (fx+ i 1)))))))
                (%timer-republish-global-min-c! parker shards)))))))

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
;; O(1) fast path via `parker->timer_min_dl_us` on native builds.
(define (%timer-earliest-wait-us sched max-us)
  (let ((shards (%sched-timer sched)))
    (if (not shards)
        max-us
        (let ((parker (macro-if-c-compiled (%sched-parker sched) #f)))
          (if parker
              (macro-if-c-compiled
               (##c-code
                "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
                 ___WORD ___maxu = ___INT(___ARG2);
                 uint64_t ___min_dl = ___p ? (__atomic_load_n(&___p->timer_state, __ATOMIC_ACQUIRE) & FIBER_TIMER_DL_MASK) : 0ULL;
                 if (___min_dl == 0ULL) {
                   ___RESULT = ___ARG2;
                 } else {
                   uint64_t ___now = fiber_monotonic_us();
                   if (___min_dl <= ___now) ___RESULT = ___FIX(0);
                   else {
                     uint64_t ___rem = ___min_dl - ___now;
                     ___RESULT = (___rem >= (uint64_t)___maxu) ? ___ARG2 : ((___rem < 25ULL) ? ___FIX(25) : ___FIX((___WORD)___rem));
                   }
                 }"
                parker max-us)
               max-us)
              (let* ((n (vector-length shards))
                     (min-dl
                      (let lp ((i 0) (m 0))
                        (if (fx< i n)
                            (let ((tw (##vector-ref shards i)))
                              (lp (fx+ i 1)
                                  (if tw
                                      (let ((ndl (%fxatom-load-rlx (%tw-next-dl-us tw))))
                                        (if (and (fx> ndl 0) (or (fx= m 0) (fx< ndl m))) ndl m))
                                      m)))
                            m))))
                (if (fx= min-dl 0)
                    max-us
                    (let ((rem (fx- min-dl (%timer-now-us))))
                      (cond
                        ((fx<= rem 0) 0)
                        ((fx>= rem max-us) max-us)
                        ((fx< rem 25) 25)
                        (else rem))))))))))

(define (%timer-loop sched tw)
  (let ((in-lock (%tw-in-lock tw))
        (hl (%tw-heap-lock tw)))
    (let loop ()
      (let ((now-us (%timer-now-us))
            (res #f)
            (had-work? #f)
            (target-dl 0))
        (%spin-lock! hl)
        (set! res (%tw-drain-locked! tw now-us #t))
        (if (not (eq? res 'stop))
            (begin
              (set! had-work? (%tw-had-work? tw))
              (set! target-dl (if (fx> (%tw-len tw) 0)
                                  (vector-ref (vector-ref (%tw-heap tw) 0) 0)
                                  0))))
        (%spin-unlock! hl)
        (if (eq? res 'stop)
            #!void
            (begin
              (let flp ((nd res))
                (if nd
                    (let ((nxt (##vector-ref nd 5)))
                      (##vector-set! nd 5 #f)
                      (%timer-fire-node! sched nd)
                      (flp nxt))))
              (let flush ()
                (if (thread-receive 0 #f) (flush)))
              (let* ((sleep-dl (if (and (fx= target-dl 0) had-work?)
                                   (fx+ (%timer-now-us) 5000)
                                   target-dl))
                     (retry? #f))
                (%spin-lock! in-lock)
                (if (or (%tw-stop? tw) (%tw-inbox tw))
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
                         #f
                         -1
                         (%make-fxatom 0)
                         (%make-fxatom 0)
                         #f))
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

(define (%timer-enqueue-cell! sched tw dl-us rem-us node)
  (let ((in-lock (%tw-in-lock tw)))
    (%spin-lock! in-lock)
    (##vector-set! node 5 (%tw-inbox tw))
    (%tw-inbox-set! tw node)
    (let* ((wdl (%tw-wake-dl tw))
           (wake? (if (or (fx= wdl 0) (and (fx> wdl 0) (fx< dl-us wdl)))
                      (begin (%tw-wake-dl-set! tw -1) #t)
                      #f)))
      (%spin-unlock! in-lock)
      (let ((tightened? (%tw-update-next-dl! tw dl-us)))
        (if wake?
            (let ((thr (%tw-thread tw)))
              (if thr (thread-send thr #t))))
        (let ((global-tightened?
               (macro-if-c-compiled
                (let ((pk (%sched-parker sched)))
                  (if pk
                      (##c-code
                       "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
                        int ___gt = fiber_timer_tighten_global_min(___p, (uint64_t)___INT(___ARG2));
                        if (___gt && ___INT(___ARG3) < 2000) fiber_parker_wake_one_uncond_ptr(___p);
                        ___RESULT = ___gt ? ___TRU : ___FAL;"
                       pk dl-us rem-us)
                      (begin (if (and tightened? (fx< rem-us 2000)) (%parker-wake-one! sched)) tightened?)))
                (begin (if (and tightened? (fx< rem-us 2000)) (%parker-wake-one! sched)) tightened?))))
          (if (or tightened? global-tightened?)
              (let ((bp (%sched-blocking sched)))
                (if (and bp (fx> (%fxatom-load-seq (%bp-car-waiters bp)) 0))
                    (%bp-wake-all-carriers! bp)))))))))

(define (%timer-schedule-us! sched dl-us rem-us kind payload)
  (let* ((raw-ctx (%carrier-wctx))
         (wid (if (%worker-ctx? raw-ctx) (%wctx-wid raw-ctx) 0))
         (tw (%sched-ensure-timer-shard! sched wid))
         (node (vector dl-us kind 0 payload tw #f)))
    (%timer-enqueue-cell! sched tw dl-us rem-us node)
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

;; Single-C-block fused zero-graft `fiber-sleep!` park + timer-shard enqueue +
;; epoch-guarded global min-deadline update + direct oneshot continuation switch.
;; Never publishes `raw-k` while still on `raw-k`'s stack unless an inline
;; zero-hop %fiber-k switch (from private lifo, affinity inbox, or local dq)
;; is eligible with stack headroom.
;; Returns:
;;   (never returns on inline zero-hop %fiber-k switch)
;;   1 : sleep scheduled cleanly, inline switch fell through; caller grafts to sched-k & calls %sched-switch-next!
;;   5 : pre-check declined or in-lock contended BEFORE publishing raw-k; caller grafts to sched-k & schedules cleanly
;;   6 : sleep scheduled cleanly, popped slow/non-oneshot task in ctx.picked-n; caller grafts to sched-k & runs it
(define (%sleep-park-and-pop-c! ctx raw-k rem-us cell)
  (##declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "do {
     ___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     if (___INT(___ctx_f[14]) > 0 || ___ctx_f[10] == ___FAL) {
       ___RESULT = ___FIX(5);
       break;
     }
     ___SCMOBJ ___fk = ___ctx_f[10];
     ___WORD *___fk_head_f = ___BODY_AS(___fk, ___tSTRUCTURE);
     if (fiber_fk_pool_flush_if_mature(___ps, ___ARG1, ___ctx_f, ___fk_head_f)) {
       ___RESULT = ___FIX(5);
       break;
     }
     ___WORD ___ticks0 = ___INT(___ctx_f[8]);
     ___WORD *___sch0 = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
     if (___sch0[11] == ___FAL || ___sch0[16] != ___FAL ||
         fiber_tick_needs_sched(___ctx_f, ___sch0, ___ticks0, 1)) {
       ___RESULT = ___FIX(5);
       break;
     }
     if (!___ps->context || !___ps->context->stack_break || !___ps->mem.alloc_stack_limit_ ||
         ___ps->context->stack_break <= ___ps->mem.alloc_stack_limit_ + 768) {
       ___RESULT = ___FIX(5);
       break;
     }
     ___SCMOBJ ___fk_type0 = ___fk_head_f[0];
     ___SCMOBJ ___lifo0 = ___ctx_f[6];
     ___WORD ___str0 = ___INT(___ctx_f[7]);
     ___WORD *___dq0 = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
     ___VOLATILE ___WORD *___dh0 = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq0[2], ___tVECTOR));
     ___VOLATILE ___WORD *___dt0 = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq0[3], ___tVECTOR));
     ___WORD ___h0 = ___INT(___atomic_word_load(___dh0, 1));
     ___WORD ___t0 = ___INT(___atomic_word_load(___dt0, 0));
     fiber_os_parker_t *___pp0 = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___sch0[11], ___tU64VECTOR)))[0];
     if (!___pp0) { ___RESULT = ___FIX(5); break; }
     int ___wid0 = (int)___INT(___ctx_f[2]);
     int ___has_ib0 = (___wid0 >= 0 && ___wid0 < FIBER_MAX_DIRECT_WORKERS &&
                       __atomic_load_n(&___pp0->workers[___wid0].inbox_count, __ATOMIC_ACQUIRE) > 0);
     int ___can_lifo0 = 0;
     if (___lifo0 != ___FAL && ___STRUCTUREP(___lifo0) && (___str0 < 8 || (___t0 <= ___h0 && !___has_ib0))) {
       ___WORD *___lf0 = ___BODY_AS(___lifo0, ___tSTRUCTURE);
       if (___lf0[0] == ___fk_type0 && ___lf0[2] == ___FAL) ___can_lifo0 = 1;
     }
     int ___can_ib0 = (!___can_lifo0 && ___has_ib0);
     int ___can_dq0 = 0;
     if (!___can_lifo0 && !___can_ib0 && ___h0 < ___t0) {
       ___SCMOBJ ___peek0 = ___gc_atomic_slot_load(___BODY_AS(___dq0[1], ___tVECTOR) + (___h0 & 4095), 1);
       if (___STRUCTUREP(___peek0) && ___BODY_AS(___peek0, ___tSTRUCTURE)[0] == ___fk_type0 &&
           ___BODY_AS(___peek0, ___tSTRUCTURE)[2] == ___FAL) ___can_dq0 = 1;
     }
     if (!___can_lifo0 && !___can_ib0 && !___can_dq0) { ___RESULT = ___FIX(5); break; }
     ___SCMOBJ ___node = ___ARG4;
     ___WORD *___node_p = ___BODY_AS(___node, ___tVECTOR);
     ___WORD ___dl_us = ___INT(___node_p[0]);
     /* If this sleep strictly tightens a sub-2ms global min, take the clean
      * sched-k slow path so no OS wake syscall runs on raw-k's stack. */
     uint64_t ___mdl0 = __atomic_load_n(&___pp0->timer_state, __ATOMIC_RELAXED) & FIBER_TIMER_DL_MASK;
     if (___INT(___ARG3) < 2000 && (___mdl0 == 0ULL || (uint64_t)___dl_us < ___mdl0)) {
       ___RESULT = ___FIX(5);
       break;
     }
     ___SCMOBJ ___next_fk = ___FAL;
     int ___from_lifo = 0;
     int ___satb = (___ps->mem.satb_active_ != 0);
     if (___can_lifo0) {
       ___next_fk = ___lifo0; ___from_lifo = 1;
     } else {
       if (___can_ib0) {
         ___SCMOBJ ___ib_fk = fiber_inbox_try_pop(___ps, ___sch0[31], ___pp0, ___wid0);
         if (___ib_fk != ___FAL) {
           if (___STRUCTUREP(___ib_fk) && ___BODY_AS(___ib_fk, ___tSTRUCTURE)[0] == ___fk_type0 &&
               ___BODY_AS(___ib_fk, ___tSTRUCTURE)[2] == ___FAL) {
             ___next_fk = ___ib_fk;
           } else {
             /* Put non-oneshot inbox task into lifo (if empty) or picked-n, bail before publish */
             if (___ctx_f[6] == ___FAL) {
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___ib_fk);
               ___WORD_STORE_RELAXED(&___ctx_f[6], ___ib_fk);
               if (___ctx_f[15] != ___FAL) {
                 ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[15], ___FAL);
                 ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
               }
             } else {
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___ib_fk);
               ___WORD_STORE_RELAXED(&___ctx_f[16], ___ib_fk);
               ___RESULT = ___FIX(6);
               break;
             }
             ___RESULT = ___FIX(5);
             break;
           }
         }
       }
       if (___next_fk == ___FAL && ___h0 < ___t0) {
         ___SCMOBJ ___buf = ___dq0[1], ___nbuf = ___dq0[4];
         ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR), *___nbuf_p = ___BODY_AS(___nbuf, ___tVECTOR);
         for (int ___tries = 0; ___tries < 16; ___tries++) {
           ___WORD ___ch = ___INT(___atomic_word_load(___dh0, 1));
           if (___ch >= ___t0) break;
           ___WORD ___cidx = ___ch & 4095, *___s = ___buf_p + ___cidx, *___ns = ___nbuf_p + ___cidx;
           ___SCMOBJ ___item = ___gc_atomic_slot_load(___s, 1);
           if (!___STRUCTUREP(___item)) break;
           ___WORD *___if = ___BODY_AS(___item, ___tSTRUCTURE);
           if (___if[0] != ___fk_type0 || ___if[2] != ___FAL) break;
           if (___atomic_word_cas(___dh0, ___FIX(___ch), ___FIX(___ch + 1), 3) == ___FIX(___ch)) {
             if (___EXPECT_FALSE(___satb)) {
               ___GC_WRITE_BARRIER(___ps, ___buf, ___s, ___FAL); ___GC_WRITE_BARRIER(___ps, ___nbuf, ___ns, ___FAL);
             }
             ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___FAL), 0);
             ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___ns), ___CAST(___WORD, ___FAL), 0);
             ___next_fk = ___item;
             break;
           }
         }
       }
     }
     if (___next_fk == ___FAL) { ___RESULT = ___FIX(5); break; }
     ___SCMOBJ ___tw = ___node_p[4];
     ___WORD *___tw_f = ___BODY_AS(___tw, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___ilock_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___tw_f[6], ___tVECTOR));
     int ___got = 0;
     for (int ___i = 0; ___i < 64; ___i++) {
       if (___atomic_word_cas(___ilock_p, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) { ___got = 1; break; }
#if defined(__aarch64__)
       __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
       __asm__ __volatile__(\"pause\");
#endif
     }
     if (!___got) {
       if (!___from_lifo) {
         if (___ctx_f[6] == ___FAL) {
           ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___next_fk);
           ___WORD_STORE_RELAXED(&___ctx_f[6], ___next_fk);
           if (___ctx_f[15] != ___FAL) {
             ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[15], ___FAL);
             ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
           }
         } else {
           ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___next_fk);
           ___WORD_STORE_RELAXED(&___ctx_f[16], ___next_fk);
           ___RESULT = ___FIX(6);
           break;
         }
       }
       ___RESULT = ___FIX(5);
       break;
     }
     ___SCMOBJ ___saved_pnxt = ___fk_head_f[4];
     ___WORD ___saved_plen = ___INT(___ctx_f[11]);
     if (___EXPECT_FALSE(___satb)) {
       ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_head_f[1], ___ARG2);
       ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_head_f[2], ___FAL);
       ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_head_f[3], ___VOID);
       ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_head_f[4], ___FAL);
     }
     ___WORD_STORE_RELAXED(&___fk_head_f[1], ___ARG2);
     ___WORD_STORE_RELAXED(&___fk_head_f[2], ___FAL);
     ___WORD_STORE_RELAXED(&___fk_head_f[3], ___VOID);
     ___WORD_STORE_RELAXED(&___fk_head_f[4], ___FAL);
     ___fk_head_f[6] = ___ctx_f[2];
     ___GC_WRITE_BARRIER(___ps, ___node, &___node_p[3], ___fk);
     ___WORD_STORE_RELAXED(&___node_p[3], ___fk);
     ___SCMOBJ ___old_ib = ___tw_f[7];
     ___GC_WRITE_BARRIER(___ps, ___node, &___node_p[5], ___old_ib);
     ___WORD_STORE_RELAXED(&___node_p[5], ___old_ib);
     ___GC_WRITE_BARRIER(___ps, ___tw, &___tw_f[7], ___node);
     ___WORD_STORE_RELAXED(&___tw_f[7], ___node);
     ___WORD ___wdl = ___INT(___tw_f[8]);
     if (___wdl == 0 || (___wdl > 0 && ___dl_us < ___wdl)) ___tw_f[8] = ___FIX(-1);
     ___atomic_word_store(___ilock_p, ___FIX(0), 2);
     /* Tighten per-shard next_dl_us (SEQ_CST), bump publish epoch, and tighten global min. */
     ___VOLATILE ___WORD *___ndl_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___tw_f[10], ___tVECTOR));
     for (;;) {
       ___WORD ___cur_d = ___INT(___atomic_word_load(___ndl_p, 0));
       if (___cur_d != 0 && ___cur_d <= ___dl_us) break;
       if (___atomic_word_cas(___ndl_p, ___FIX(___cur_d), ___FIX(___dl_us), 4) == ___FIX(___cur_d)) break;
     }
     if (fiber_timer_tighten_global_min(___pp0, (uint64_t)___dl_us) && ___INT(___ARG3) < 2000) {
       fiber_parker_wake_one_uncond_ptr(___pp0);
     }
     if (___t0 > ___h0 + (___from_lifo ? 0 : 1)) {
       ___VOLATILE ___WORD *___srch_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch0[9], ___tVECTOR));
       if (___sch0[18] != ___FAL) {
         if (___INT(___atomic_word_load(___srch_p, 4)) == 0) fiber_parker_wake_sleeper_only(___pp0);
       } else {
         fiber_parker_wake_one_ptr(___pp0, ___srch_p);
       }
     }
     ___WORD *___lf = ___BODY_AS(___next_fk, ___tSTRUCTURE);
     ___ctx_f[8] = ___FIX(___ticks0 + 1);
     if (___from_lifo) {
       if (___EXPECT_FALSE(___satb)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___FAL);
         ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[15], ___FAL);
       }
       ___WORD_STORE_RELAXED(&___ctx_f[6], ___FAL);
       ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
       ___ctx_f[7] = ___FIX((___str0 < 8) ? (___str0 + 1) : 1);
     } else {
       ___ctx_f[7] = ___FIX(0);
     }
     FIBER_FK_SWAP_POOL_AND_TRY_ONESHOT_RETURN(___ps, ___ARG1, ___ctx_f, ___next_fk, ___lf, ___saved_pnxt, ___saved_plen - 1);
     if (___from_lifo) {
       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___next_fk);
       ___WORD_STORE_RELAXED(&___ctx_f[6], ___next_fk);
       ___RESULT = ___FIX(1);
     } else {
       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___next_fk);
       ___WORD_STORE_RELAXED(&___ctx_f[16], ___next_fk);
       ___RESULT = ___FIX(7);
     }
    } while (0);"
    ctx raw-k rem-us cell)
   5))

(define (%sleep-park-prealloc-publish! ctx raw-k node)
  (let* ((sched (%wctx-sched ctx))
         (dl-us (vector-ref node 0))
         (rem0 (fx- dl-us (%timer-now-us)))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #!void)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! node 3 fk)
    (%timer-enqueue-cell! sched (vector-ref node 4) dl-us (if (fx<= rem0 0) 0 rem0) node)))

(define (%sleep-park-prealloc-on-sched! ctx raw-k cell)
  (%sleep-park-prealloc-publish! ctx raw-k cell)
  (%sched-switch-next! ctx))

(define (%sleep-park-prealloc-with-picked-on-sched! ctx raw-k cell)
  (let ((picked (%wctx-picked-n ctx)))
    (%wctx-picked-n-set! ctx #f)
    (%sleep-park-prealloc-publish! ctx raw-k cell)
    (%worker-run-task ctx picked #f)))

(define (%sleep-park-run-picked! ctx)
  (let ((t (%wctx-picked-n ctx)))
    (%wctx-picked-n-set! ctx #f)
    (%worker-run-task ctx t #f)))

(define (%sleep-park-fast-cont! raw-k ctx rem-us cell)
  (let ((rc (%sleep-park-and-pop-c! ctx raw-k rem-us cell)))
    (cond
      ((fx= rc 5)
       (##continuation-graft-no-winding
        (%wctx-sched-k ctx) %sleep-park-prealloc-on-sched! ctx raw-k cell))
      ((fx= rc 6)
       (##continuation-graft-no-winding
        (%wctx-sched-k ctx) %sleep-park-prealloc-with-picked-on-sched! ctx raw-k cell))
      ((fx= rc 7)
       (##continuation-graft-no-winding
        (%wctx-sched-k ctx) %sleep-park-run-picked! ctx))
      (else
       (##continuation-graft-no-winding
        (%wctx-sched-k ctx) %sched-switch-next! ctx)))))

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
       (let* ((sched (%wctx-sched ctx))
              (s (if (or (fixnum? seconds) (flonum? seconds)) seconds (exact->inexact seconds)))
              (rem-us (%timer-rel-us-c s)))
         (if (fx<= rem-us 0)
             (begin (fiber-yield) #!void)
             (let* ((dl-us (fx+ (%timer-now-us) rem-us))
                    (tw (%sched-ensure-timer-shard! sched (%wctx-wid ctx))))
               (if (and (not (%get-tc))
                        (not (%tw-thread tw)))
                   (begin
                     (if (not (%wctx-fk-pool ctx))
                         (%free-fk! ctx (%make-fiber-k #f #f #f #f sched -1)))
                     (let ((node (%alloc-sleep-node! ctx dl-us tw)))
                       (##continuation-capture %sleep-park-fast-cont! ctx rem-us node)))
                   (##continuation-capture %sleep-park-cont! seconds))))))
      (else
       (thread-sleep! seconds)
       #!void))))

;;;============================================================================
