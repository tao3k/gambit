;;;============================================================================

;;; File: "timer.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Sharded Per-Worker Lazy Min-Heap Timer Wheels & Non-Blocking fiber-sleep!
;;;
;;; Lazily spawns at most ONE lightweight timer shard per worker that schedules
;;; timers (0 threads when timers are unused). Each shard uses a worker-local
;;; spinlock inbox + coalesced buffered `thread-send` / `thread-receive` wakeup
;;; so fiber continuation-capture paths never block on a contended mutex,
;;; fast-cancelled timers skip the min-heap completely, live heaps self-compact
;;; in O(K) Floyd time, idle shards yield VM processors at 0% CPU, and all
;;; shards join cleanly before `run-fibers` returns.

(define-type %timer-wheel
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000007
  constructor: %make-timer-wheel
  predicate: %timer-wheel?
  (heap    %tw-heap    %tw-heap-set!)       ;; min-heap vector owned solely by %timer-loop
  (len     %tw-len     %tw-len-set!)        ;; active heap length
  (stop?   %tw-stop?   %tw-stop?-set!)      ;; shutdown flag under in-lock
  (thread  %tw-thread  %tw-thread-set!)     ;; shard thread
  (dead    %tw-dead)                        ;; padded fxatom cancelled count for compaction
  (in-lock %tw-in-lock)                     ;; fxatom spinlock for inbox & wake-dl
  (inbox   %tw-inbox   %tw-inbox-set!)      ;; list of newly scheduled timer nodes
  (wake-dl %tw-wake-dl %tw-wake-dl-set!))   ;; flonum earliest sleep target (-1.0 when awake)

;; Timer node layout: #(deadline-flonum kind state-fxatom payload tw)
;;   kind: 'sleep (payload = fk), 'select (payload = sel-entry),
;;         'cancel (payload = nursery), 'cancel-token (payload = fiber-cancel-token),
;;         'cv-timeout (payload = cv-entry),
;;         'oneshot-timeout (payload = #(os fk tstate)),
;;         'sem-timeout (payload = #(est need fk)),
;;         or 'timed-entry (payload = #(est fk timeout-val))
;;   state: 0 = ACTIVE, 1 = FIRED/CANCELLED

;; Shared 5-state timed waiter entry protocol: #(est fk timeout-val)
;;   est: 0=ARMING, 1=PARKED, 2=WOKEN, 3=EARLY_WOKEN, 4=TIMED_OUT
(define (%timed-entry-claim! entry)
  (let ((est (vector-ref entry 0)))
    (let lp ()
      (let ((s (%fxatom-load-acq est)))
        (cond
          ((fx= s 1)
           (if (fx= (%fxatom-cas-seq! est 1 2) 1)
               (vector-ref entry 1)
               (lp)))
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! est 0 3) 0)
               'early
               (lp)))
          (else #f))))))

(define (%timed-entry-timeout! entry)
  (let ((est (vector-ref entry 0)))
    (let lp ()
      (let ((s (%fxatom-load-acq est)))
        (cond
          ((fx= s 1)
           (if (fx= (%fxatom-cas-seq! est 1 4) 1)
               (let ((fk (vector-ref entry 1)))
                 (%fk-val-set! fk (vector-ref entry 2))
                 (%wake-fk! fk))
               (lp)))
          ((fx= s 0)
           (if (not (fx= (%fxatom-cas-seq! est 0 4) 0))
               (lp)))
          (else #!void))))))

;; In-place O(K) Floyd heap compaction owned by %timer-loop: drops all
;; cancelled/fired entries (state != 0), releases dead references for GC,
;; and restores min-heap order.
(define (%th-compact! tw)
  (let* ((heap (%tw-heap tw))
         (len (%tw-len tw))
         (k 0))
    (let scan ((i 0))
      (if (fx< i len)
          (let ((node (vector-ref heap i)))
            (if (fx= (%fxatom-load-rlx (vector-ref node 2)) 0)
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
                                          (< (vector-ref (vector-ref heap r) 0)
                                             (vector-ref (vector-ref heap l) 0)))
                                     r l))
                           (bnode (vector-ref heap best)))
                      (if (< (vector-ref bnode 0) dl)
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
    ;; Sift up by deadline (index 0)
    (let ((dl (vector-ref node 0)))
      (let up ((i len))
        (if (fx> i 0)
            (let* ((p (fxarithmetic-shift-right (fx- i 1) 1))
                   (pnode (vector-ref heap p)))
              (if (< dl (vector-ref pnode 0))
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
                                          (< (vector-ref (vector-ref heap r) 0)
                                             (vector-ref (vector-ref heap l) 0)))
                                     r l))
                           (bnode (vector-ref heap best)))
                      (if (< (vector-ref bnode 0) dl)
                          (begin
                            (vector-set! heap i bnode)
                            (vector-set! heap best last)
                            (down best))))))))))
    root))

(define (%timer-fire-node! sched node)
  (let ((st (vector-ref node 2)))
    (if (fx= (%fxatom-cas-seq! st 0 1) 0)
        (let ((kind (vector-ref node 1))
              (payload (vector-ref node 3)))
          (vector-set! node 3 #f)
          (cond
            ((eq? kind 'sleep)
             (%fk-val-set! payload #!void)
             (%sched-enqueue-global! sched payload))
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
             (%ch-sel-wake-entry! payload)))))))

(define (%timer-loop sched tw)
  (let ((in-lock (%tw-in-lock tw)))
    (let loop ()
      (let ((batch '())
            (stop? #f))
        (%spin-lock! in-lock)
        (set! batch (%tw-inbox tw))
        (%tw-inbox-set! tw '())
        (set! stop? (%tw-stop? tw))
        (%tw-wake-dl-set! tw -1.0)
        (%spin-unlock! in-lock)
        (if stop?
            #!void
            (begin
              ;; Ingest only still-live nodes (fast-cancelled nodes skip the heap!)
              (let ing ((xs batch))
                (if (pair? xs)
                    (let ((nd (car xs)))
                      (if (fx= (%fxatom-load-rlx (vector-ref nd 2)) 0)
                          (%th-push! tw nd))
                      (ing (cdr xs)))))
              ;; Fire all expired or dead heap roots
              (let ((now (real-time)))
                (let drain ()
                  (if (fx> (%tw-len tw) 0)
                      (let* ((root (vector-ref (%tw-heap tw) 0))
                             (st (vector-ref root 2)))
                        (cond
                          ((not (fx= (%fxatom-load-rlx st) 0))
                           (%th-pop! tw)
                           (drain))
                          ((<= (vector-ref root 0) now)
                           (let ((nd (%th-pop! tw)))
                             (%timer-fire-node! sched nd)
                             (drain)))
                          (else #!void))))))
              ;; Flush coalesced wake tokens, then publish wake-dl under in-lock
              (let flush ()
                (if (thread-receive 0 #f) (flush)))
              (let* ((has-live? (fx> (%tw-len tw) 0))
                     (target-dl (if has-live?
                                    (vector-ref (vector-ref (%tw-heap tw) 0) 0)
                                    +inf.0))
                     (retry? #f))
                (if (not has-live?)
                    (%fxatom-set-rlx! (%tw-dead tw) 0))
                (%spin-lock! in-lock)
                (if (or (%tw-stop? tw) (pair? (%tw-inbox tw)))
                    (set! retry? #t)
                    (%tw-wake-dl-set! tw target-dl))
                (%spin-unlock! in-lock)
                (cond
                  (retry? (loop))
                  ((not has-live?)
                   (thread-receive)
                   (loop))
                  (else
                   (let ((rem (- target-dl (real-time))))
                     (if (> rem 0.0)
                         (thread-receive rem #f))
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
                         -1.0))
                   (thr (make-thread (lambda () (%timer-loop sched ntw)))))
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

(define (%timer-schedule! sched deadline kind payload)
  (let* ((raw-ctx (%carrier-wctx))
         (wid (if (%worker-ctx? raw-ctx) (%wctx-wid raw-ctx) 0))
         (tw (%sched-ensure-timer-shard! sched wid))
         (in-lock (%tw-in-lock tw))
         (node (vector deadline kind (%make-fxatom 0) payload tw))
         (wake? #f))
    (%spin-lock! in-lock)
    (%tw-inbox-set! tw (cons node (%tw-inbox tw)))
    (if (< deadline (%tw-wake-dl tw))
        (begin
          (%tw-wake-dl-set! tw -1.0)
          (set! wake? #t)))
    (%spin-unlock! in-lock)
    (if wake?
        (let ((thr (%tw-thread tw)))
          (if thr (thread-send thr #t))))
    node))

;; O(1) lock-free cancellation: only the winner of CAS(0 -> 1) clears the
;; payload reference and increments dead count for amortized heap compaction.
(define (%timer-cancel! node)
  (if node
      (if (fx= (%fxatom-cas-seq! (vector-ref node 2) 0 1) 0)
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

(define (%sleep-park-cont! raw-k deadline)
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #!void)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%timer-schedule! sched deadline 'sleep fk)
    (%sched-switch-next! ctx)))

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
       (##continuation-capture %sleep-park-cont! (+ (real-time) seconds))
       #!void)
      (else
       (thread-sleep! seconds)
       #!void))))

;;;============================================================================
