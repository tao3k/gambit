;;;============================================================================

;;; File: "channel-batch.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Batched Lock-Free Channel Operations & Non-Blocking Bulk Drain

;; Publish woken peer(s) from private LIFO onto the stealable local deque so
;; multi-item batch producer/consumer pipelines run in parallel across cores.
(define (%ch-flush-lifo-to-dq!)
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (let ((prev (%wctx-lifo ctx)))
          (if prev
              (let ((prev-n (%wctx-lifo-n ctx)))
                (%wctx-lifo-set! ctx #f)
                (%wctx-lifo-n-set! ctx #f)
                (%sched-push-dq-pair! ctx prev prev-n)))))))

;; Batched waiter wakeups for lock-free batched Vyukov/SPSC ring operations.
;; Always invokes the first wake when k > 0 so stale rx_wait / tx_wait bits
;; are cleared via Dekker re-check when no waiters remain. Single-waiter wakes
;; stay core-local in ctx.lifo; multi-waiter wakes spill automatically via LIFO
;; eviction inside %wake-fk!.
(define (%ch-wake-n-receivers! ch k)
  (if (fx> k 0)
      (begin
        (%ch-wake-one-receiver! ch)
        (let loop ((rem (fx- k 1)))
          (if (and (fx> rem 0) (%ch-rx-any-waiters-seq? ch))
              (begin
                (%ch-wake-one-receiver! ch)
                (loop (fx- rem 1))))))))

(define (%ch-wake-n-senders! ch k)
  (if (fx> k 0)
      (begin
        (%ch-wake-one-sender! ch)
        (let loop ((rem (fx- k 1)))
          (if (and (fx> rem 0) (%ch-tx-any-waiters-seq? ch))
              (begin
                (%ch-wake-one-sender! ch)
                (loop (fx- rem 1))))))))

;; Fence-amortized single-CAS batched push of up to min(count, cap) items from
;; vec[start .. start+count-1] into a bounded Vyukov/SPSC ring channel.
;; Zero per-slot LDAR/STLR, zero seq_cst fences on uncontended batches.
(define (%ch-try-send-batch-c! ch vec start count)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___tail_base = ___BODY_AS(___f[5], ___tVECTOR);
     ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___tail_base);
     ___WORD ___raw_t0 = ___INT(___atomic_word_load(___tail_p, 0));
     if (___raw_t0 & 1) {
       ___RESULT = ___FIX(-1);
     } else {
       ___WORD ___cap = ___INT(___f[1]);
       if (___cap <= 0) {
         ___RESULT = ___FIX(-3);
       } else {
         ___WORD ___mask = ___INT(___f[2]);
         ___SCMOBJ ___buf = ___f[3];
         ___SCMOBJ ___seq = ___f[4];
         ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
         ___WORD *___vec_p = ___BODY_AS(___ARG2, ___tVECTOR);
         ___WORD ___start = ___INT(___ARG3);
         ___WORD ___count = ___INT(___ARG4);
         ___WORD ___limit = (___count < ___cap) ? ___count : ___cap;
         ___SCMOBJ ___out = ___FIX(-2);
         if (___seq == ___FAL) {
           /* Zero-seq[] cached-index SPSC batch push: 1 single release CAS for k items */
           ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[6], ___tVECTOR));
           int ___tries;
           for (___tries = 0; ___tries < 64; ___tries++) {
             ___WORD ___raw_t = (___tries == 0) ? ___raw_t0 : ___INT(___atomic_word_load(___tail_p, 0));
             if (___raw_t & 1) { ___out = ___FIX(-1); break; }
             ___WORD ___pos = ___raw_t >> 2;
             ___WORD ___chd = ___INT(___tail_base[1]);
             ___WORD ___avail = ___cap - (___pos - ___chd);
             if (___avail < ___limit) {
               ___chd = ___INT(___atomic_word_load(___head_p, 1)) >> 1;
               ___tail_base[1] = ___FIX(___chd);
               ___avail = ___cap - (___pos - ___chd);
             }
             if (___avail <= 0) { ___out = ___FIX(0); break; }
             ___WORD ___k = (___limit < ___avail) ? ___limit : ___avail;
             int ___satb = (___ps->mem.satb_active_ != 0);
             ___WORD ___i;
             for (___i = 0; ___i < ___k; ___i++) {
               ___WORD ___p = ___pos + ___i;
               ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
               ___WORD *___slot = ___buf_p + ___idx;
               ___SCMOBJ ___v = ___vec_p[___start + ___i];
               if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___v)) {
                 ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___v);
               }
               ___WORD_STORE_RELAXED(___slot, ___v);
             }
             ___WORD ___new_t = ((___pos + ___k) << 2) | (___raw_t & 2);
             if (___atomic_word_cas(___tail_p, ___FIX(___raw_t), ___FIX(___new_t), 2) == ___FIX(___raw_t)) {
               ___out = (___raw_t & 2) ? ___FIX(-(___k + 10)) : ___FIX(___k);
               break;
             }
           }
         } else {
           ___VOLATILE ___WORD *___seq_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR));
           int ___tries;
           for (___tries = 0; ___tries < 64; ___tries++) {
             ___WORD ___raw_t = (___tries == 0) ? ___raw_t0 : ___INT(___atomic_word_load(___tail_p, 0));
             if (___raw_t & 1) {
               ___out = ___FIX(-1);
               break;
             }
             ___WORD ___pos = ___raw_t >> 2;
             ___WORD ___k = 0;
             ___WORD ___first_dif = 0;
             while (___k < ___limit) {
               ___WORD ___p = ___pos + ___k;
               ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
               ___WORD ___s = ___INT(___atomic_word_load(___seq_p + ___idx, 0));
               ___WORD ___exp = ___p << 1;
               ___WORD ___dif = ___s - ___exp;
               if (___dif == 0) {
                 ___k++;
               } else {
                 if (___k == 0) ___first_dif = ___dif;
                 break;
               }
             }
             if (___k == 0) {
               if (___first_dif < 0) {
                 ___out = ___FIX(0);
                 break;
               }
               continue;
             }
             ___WORD ___new_t = ((___pos + ___k) << 2) | (___raw_t & 2);
             if (___atomic_word_cas(___tail_p, ___FIX(___raw_t), ___FIX(___new_t), 0) == ___FIX(___raw_t)) {
               __atomic_thread_fence(__ATOMIC_ACQUIRE);
               int ___satb = (___ps->mem.satb_active_ != 0);
               ___WORD ___i;
               for (___i = 0; ___i < ___k; ___i++) {
                 ___WORD ___p = ___pos + ___i;
                 ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
                 ___WORD *___slot = ___buf_p + ___idx;
                 ___SCMOBJ ___v = ___vec_p[___start + ___i];
                 if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___v)) {
                   ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___v);
                 }
                 ___WORD_STORE_RELAXED(___slot, ___v);
               }
               __atomic_thread_fence(__ATOMIC_RELEASE);
               for (___i = 0; ___i < ___k; ___i++) {
                 ___WORD ___p = ___pos + ___i;
                 ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
                 ___atomic_word_store(___seq_p + ___idx, ___FIX((___p << 1) + 1), 0);
               }
               ___out = (___raw_t & 2) ? ___FIX(-(___k + 10)) : ___FIX(___k);
               break;
             }
           }
         }
         ___RESULT = ___out;
       }
     }"
    ch vec start count)
   (if (%ch-closed-seq? ch)
       -1
       (if (fx<= (%ch-cap ch) 0)
           -3
           (let loop ((i 0))
             (if (fx= i count)
                 (if (and (fx> i 0) (%ch-rx-any-waiters-seq? ch))
                     (fx- 0 (fx+ i 10))
                     i)
                 (let ((st (%vyukov-try-push-c! ch (vector-ref vec (fx+ start i)))))
                   (cond
                     ((or (fx= st 0) (fx= st 1)) (loop (fx+ i 1)))
                     ((fx= st 6) (if (fx= i 0) -1 (if (%ch-rx-any-waiters-seq? ch) (fx- 0 (fx+ i 10)) i)))
                     ((fx= st 3) (loop i))
                     (else
                      (if (and (fx> i 0) (%ch-rx-any-waiters-seq? ch))
                          (fx- 0 (fx+ i 10))
                          i))))))))))

;; Fence-amortized batched pop of up to min(count, cap) committed items
;; from a bounded Vyukov/SPSC ring channel into vec[start .. start+k-1].
;; SPSC uses wait-free release fetch_add(head, k << 1) (zero CAS retries, zero rollbacks).
(define (%ch-try-recv-batch-c! ch vec start count)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___cap = ___INT(___f[1]);
     if (___cap <= 0) {
       ___RESULT = ___FIX(-3);
     } else {
       ___WORD ___mask = ___INT(___f[2]);
       ___SCMOBJ ___buf = ___f[3];
       ___SCMOBJ ___seq = ___f[4];
       ___WORD *___head_base = ___BODY_AS(___f[6], ___tVECTOR);
       ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___head_base);
       ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
       ___SCMOBJ ___vec = ___ARG2;
       ___WORD *___vec_p = ___BODY_AS(___vec, ___tVECTOR);
       ___WORD ___start = ___INT(___ARG3);
       ___WORD ___count = ___INT(___ARG4);
       ___WORD ___limit = (___count < ___cap) ? ___count : ___cap;
       ___SCMOBJ ___out = ___FIX(-2);
       if (___seq == ___FAL) {
         /* Wait-free zero-CAS SPSC batch pop via release fetch_add(head, k << 1) */
         ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[5], ___tVECTOR));
         ___WORD ___raw_h0 = ___INT(___atomic_word_load(___head_p, 0));
         ___WORD ___pos = ___raw_h0 >> 1;
         ___WORD ___ctl = ___INT(___head_base[1]);
         ___WORD ___avail = ___ctl - ___pos;
         if (___avail < ___limit) {
           ___WORD ___nt = ___INT(___atomic_word_load(___tail_p, 0)) >> 2;
           if (___nt > ___ctl) {
             __atomic_thread_fence(__ATOMIC_ACQUIRE);
             ___head_base[1] = ___FIX(___nt);
             ___ctl = ___nt;
             ___avail = ___ctl - ___pos;
           }
         }
         if (___avail <= 0) {
           ___out = ___FIX(0);
         } else {
           ___WORD ___k = (___limit < ___avail) ? ___limit : ___avail;
           int ___satb = (___ps->mem.satb_active_ != 0);
           ___WORD ___i;
           for (___i = 0; ___i < ___k; ___i++) {
             ___WORD ___p = ___pos + ___i;
             ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
             ___WORD *___slot = ___buf_p + ___idx;
             ___SCMOBJ ___item = ___WORD_LOAD_RELAXED(___slot);
             ___WORD *___dst = ___vec_p + ___start + ___i;
             if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___item)) {
               ___GC_WRITE_BARRIER(___ps, ___vec, ___dst, ___item);
             }
             ___WORD_STORE_RELAXED(___dst, ___item);
             if (___EXPECT_FALSE(___satb)) {
               ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___FAL);
             }
             ___WORD_STORE_RELAXED(___slot, ___FAL);
           }
           ___WORD ___old_h = ___INT(___CAST(___SCMOBJ,
             ___atomic_uword_fetch_add(___head_p, ___CAST(___WORD, ___FIX(___k << 1)), 2)));
           ___out = (___old_h & 1) ? ___FIX(-(___k + 10)) : ___FIX(___k);
         }
       } else {
         ___VOLATILE ___WORD *___seq_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR));
         int ___tries;
         for (___tries = 0; ___tries < 64; ___tries++) {
           ___WORD ___raw_h = ___INT(___atomic_word_load(___head_p, 0));
           ___WORD ___pos = ___raw_h >> 1;
           ___WORD ___k = 0;
           ___WORD ___first_dif = 0;
           while (___k < ___limit) {
             ___WORD ___p = ___pos + ___k;
             ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
             ___WORD ___s = ___INT(___atomic_word_load(___seq_p + ___idx, 0));
             ___WORD ___exp = (___p << 1) + 1;
             ___WORD ___dif = ___s - ___exp;
             if (___dif == 0) {
               ___k++;
             } else {
               if (___k == 0) ___first_dif = ___dif;
               break;
             }
           }
           if (___k == 0) {
             if (___first_dif < 0) {
               ___out = ___FIX(0);
               break;
             }
             continue;
           }
           ___WORD ___new_h = ((___pos + ___k) << 1) | (___raw_h & 1);
           if (___atomic_word_cas(___head_p, ___FIX(___raw_h), ___FIX(___new_h), 0) == ___FIX(___raw_h)) {
             __atomic_thread_fence(__ATOMIC_ACQUIRE);
             int ___satb = (___ps->mem.satb_active_ != 0);
             ___WORD ___i;
             for (___i = 0; ___i < ___k; ___i++) {
               ___WORD ___p = ___pos + ___i;
               ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
               ___WORD *___slot = ___buf_p + ___idx;
               ___SCMOBJ ___item = ___WORD_LOAD_RELAXED(___slot);
               ___WORD *___dst = ___vec_p + ___start + ___i;
               if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___item)) {
                 ___GC_WRITE_BARRIER(___ps, ___vec, ___dst, ___item);
               }
               ___WORD_STORE_RELAXED(___dst, ___item);
               if (___EXPECT_FALSE(___satb)) {
                 ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___FAL);
               }
               ___WORD_STORE_RELAXED(___slot, ___FAL);
             }
             __atomic_thread_fence(__ATOMIC_RELEASE);
             for (___i = 0; ___i < ___k; ___i++) {
               ___WORD ___p = ___pos + ___i;
               ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
               ___atomic_word_store(___seq_p + ___idx, ___FIX((___p + ___cap) << 1), 0);
             }
             ___out = (___raw_h & 1) ? ___FIX(-(___k + 10)) : ___FIX(___k);
             break;
           }
         }
       }
       ___RESULT = ___out;
     }"
    ch vec start count)
   (if (fx<= (%ch-cap ch) 0)
       -3
       (let loop ((i 0))
         (if (fx= i count)
             (if (and (fx> i 0) (%ch-tx-any-waiters-seq? ch))
                 (fx- 0 (fx+ i 10))
                 i)
             (let ((item (%vyukov-try-pop-c! ch %CH-EMPTY %CH-RETRY)))
               (cond
                 ((eq? item %CH-EMPTY)
                  (if (and (fx> i 0) (%ch-tx-any-waiters-seq? ch))
                      (fx- 0 (fx+ i 10))
                      i))
                 ((eq? item %CH-RETRY) (loop i))
                 (else
                  (vector-set! vec (fx+ start i) item)
                  (loop (fx+ i 1))))))))))

(define (fiber-try-send-batch! ch vec #!optional (start 0) (count #f))
  (if (not (fiber-channel? ch))
      (error "fiber-try-send-batch!: expected fiber-channel" ch))
  (if (not (vector? vec))
      (error "fiber-try-send-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (cnt (if count count (if (fixnum? start) (fx- vlen start) -1))))
    (if (not (and (fixnum? start) (fixnum? cnt)
                  (fx>= start 0) (fx>= cnt 0)
                  (fx<= start vlen) (fx<= cnt (fx- vlen start))))
        (error "fiber-try-send-batch!: invalid range" vec start cnt))
    (if (fx= cnt 0)
        (if (%ch-closed-seq? ch)
            (error "fiber-try-send-batch!: channel closed" ch)
            0)
        (let loop ()
          (let ((r (%ch-try-send-batch-c! ch vec start cnt)))
            (cond
              ((fx> r 0) r)
              ((fx= r 0) 0)
              ((fx= r -1) (error "fiber-try-send-batch!: channel closed" ch))
              ((fx= r -2) (loop))
              ((fx<= r -10)
               (let ((k (fx- (fx- 0 r) 10)))
                 (%ch-wake-n-receivers! ch k)
                 k))
              (else
               ;; Unbuffered channel fallback (cap == 0): hand off directly to parked receivers
               (let uloop ((i 0))
                 (if (fx= i cnt)
                     i
                     (if (and (fx> i 0) (%ch-closed-seq? ch))
                         i
                         (if (fiber-try-send! ch (vector-ref vec (fx+ start i)))
                             (uloop (fx+ i 1))
                             i)))))))))))

(define (fiber-try-recv-batch! ch vec #!optional (start 0) (count #f))
  (if (not (fiber-channel? ch))
      (error "fiber-try-recv-batch!: expected fiber-channel" ch))
  (if (not (vector? vec))
      (error "fiber-try-recv-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (cnt (if count count (if (fixnum? start) (fx- vlen start) -1))))
    (if (not (and (fixnum? start) (fixnum? cnt)
                  (fx>= start 0) (fx>= cnt 0)
                  (fx<= start vlen) (fx<= cnt (fx- vlen start))))
        (error "fiber-try-recv-batch!: invalid range" vec start cnt))
    (if (fx= cnt 0)
        0
        (let loop ()
          (let ((r (%ch-try-recv-batch-c! ch vec start cnt)))
            (cond
              ((fx> r 0) r)
              ((fx= r 0)
               (if (%ch-closed-seq? ch)
                   (let ((v0 (%ch-drain-closed-or-eof! ch)))
                     (if (eof-object? v0)
                         #!eof
                         (begin
                           (vector-set! vec start v0)
                           (if (fx= cnt 1)
                               1
                               (let ((r2 (%ch-try-recv-batch-c! ch vec (fx+ start 1) (fx- cnt 1))))
                                 (cond
                                   ((fx> r2 0) (fx+ 1 r2))
                                   ((fx<= r2 -10)
                                    (let ((k2 (fx- (fx- 0 r2) 10)))
                                      (%ch-wake-n-senders! ch k2)
                                      (fx+ 1 k2)))
                                   (else 1)))))))
                   0))
              ((fx= r -2) (loop))
              ((fx<= r -10)
               (let ((k (fx- (fx- 0 r) 10)))
                 (%ch-wake-n-senders! ch k)
                 k))
              (else
               ;; Unbuffered channel fallback (cap == 0)
               (let uloop ((i 0))
                 (if (fx= i cnt)
                     i
                     (let ((v (fiber-try-recv! ch %CH-EMPTY)))
                       (cond
                         ((eof-object? v) (if (fx= i 0) #!eof i))
                         ((eq? v %CH-EMPTY) i)
                         (else
                          (vector-set! vec (fx+ start i) v)
                          (uloop (fx+ i 1))))))))))))))

;; Blocking batched send: delivers all `count` items from vec[start .. start+count-1]
;; using single-CAS ring chunks and blocking via fiber-send! only when the ring is
;; temporarily full. Raises on closed channel; returns `count` on full delivery.
(define (fiber-send-batch! ch vec #!optional (start 0) (count #f))
  (if (not (fiber-channel? ch))
      (error "fiber-send-batch!: expected fiber-channel" ch))
  (if (not (vector? vec))
      (error "fiber-send-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (cnt (if count count (if (fixnum? start) (fx- vlen start) -1))))
    (if (not (and (fixnum? start) (fixnum? cnt)
                  (fx>= start 0) (fx>= cnt 0)
                  (fx<= start vlen) (fx<= cnt (fx- vlen start))))
        (error "fiber-send-batch!: invalid range" vec start cnt))
    (if (fx= cnt 0)
        (if (%ch-closed-seq? ch)
            (error "fiber-send-batch!: channel closed" ch)
            0)
        (let loop ((off 0))
          (if (fx= off cnt)
              cnt
              (let ((r (%ch-try-send-batch-c! ch vec (fx+ start off) (fx- cnt off))))
                (cond
                  ((fx> r 0) (loop (fx+ off r)))
                  ((fx= r 0)
                   (fiber-send! ch (vector-ref vec (fx+ start off)))
                   (loop (fx+ off 1)))
                  ((fx= r -1) (error "fiber-send-batch!: channel closed" ch))
                  ((fx= r -2) (loop off))
                  ((fx<= r -10)
                   (let ((k (fx- (fx- 0 r) 10)))
                     (%ch-wake-n-receivers! ch k)
                     (loop (fx+ off k))))
                  (else
                   ;; Unbuffered channel (cap == 0): deliver every item via rendezvous
                   (let uloop ((i off))
                     (if (fx= i cnt)
                         cnt
                         (begin
                           (fiber-send! ch (vector-ref vec (fx+ start i)))
                           (uloop (fx+ i 1)))))))))))))

;; Blocking batched receive: receives between 1 and `count` items into
;; vec[start .. start+k-1] (0 when count == 0), blocking via fiber-recv! only
;; when empty and opportunistically draining additional buffered items in one
;; batch call once woken. Returns #!eof strictly when closed and completely drained.
(define (fiber-recv-batch! ch vec #!optional (start 0) (count #f))
  (if (not (fiber-channel? ch))
      (error "fiber-recv-batch!: expected fiber-channel" ch))
  (if (not (vector? vec))
      (error "fiber-recv-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (cnt (if count count (if (fixnum? start) (fx- vlen start) -1))))
    (if (not (and (fixnum? start) (fixnum? cnt)
                  (fx>= start 0) (fx>= cnt 0)
                  (fx<= start vlen) (fx<= cnt (fx- vlen start))))
        (error "fiber-recv-batch!: invalid range" vec start cnt))
    (if (fx= cnt 0)
        0
        (let loop ()
          (let ((r (%ch-try-recv-batch-c! ch vec start cnt)))
            (cond
              ((fx> r 0) r)
              ((fx= r 0)
               (let ((v0 (fiber-recv! ch)))
                 (if (eof-object? v0)
                     #!eof
                     (begin
                       (vector-set! vec start v0)
                       (if (fx= cnt 1)
                           1
                           (let ((r2 (%ch-try-recv-batch-c! ch vec (fx+ start 1) (fx- cnt 1))))
                             (cond
                               ((fx> r2 0) (fx+ 1 r2))
                               ((fx<= r2 -10)
                                (let ((k2 (fx- (fx- 0 r2) 10)))
                                  (%ch-wake-n-senders! ch k2)
                                  (fx+ 1 k2)))
                               (else 1))))))))
              ((fx= r -2) (loop))
              ((fx<= r -10)
               (let ((k (fx- (fx- 0 r) 10)))
                 (%ch-wake-n-senders! ch k)
                 k))
              (else
               ;; Unbuffered channel (cap == 0): block for first item, then grab any ready senders
               (let ((v0 (fiber-recv! ch)))
                 (if (eof-object? v0)
                     #!eof
                     (begin
                       (vector-set! vec start v0)
                       (let uloop ((i 1))
                         (if (fx= i cnt)
                             i
                             (let ((v (fiber-try-recv! ch %CH-EMPTY)))
                               (if (or (eof-object? v) (eq? v %CH-EMPTY))
                                   i
                                   (begin
                                     (vector-set! vec (fx+ start i) v)
                                     (uloop (fx+ i 1)))))))))))))))))

;; Non-blocking bulk drain: greedily drains all immediately available items
;; up to `max-count` (defaulting to remaining vector length) into
;; vec[start .. start+k-1] across multiple ring chunks if needed.
;; Returns total items drained (>= 0), or #!eof if closed and empty.
(define (fiber-channel-drain! ch vec #!optional (start 0) (max-count #f))
  (if (not (fiber-channel? ch))
      (error "fiber-channel-drain!: expected fiber-channel" ch))
  (if (not (vector? vec))
      (error "fiber-channel-drain!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (cnt (if max-count max-count (if (fixnum? start) (fx- vlen start) -1))))
    (if (not (and (fixnum? start) (fixnum? cnt)
                  (fx>= start 0) (fx>= cnt 0)
                  (fx<= start vlen) (fx<= cnt (fx- vlen start))))
        (error "fiber-channel-drain!: invalid range" vec start cnt))
    (if (fx= cnt 0)
        0
        (let loop ((got 0))
          (if (fx= got cnt)
              got
              (let ((r (fiber-try-recv-batch! ch vec (fx+ start got) (fx- cnt got))))
                (cond
                  ((eof-object? r) (if (fx= got 0) #!eof got))
                  ((fx> r 0) (loop (fx+ got r)))
                  (else got))))))))

(define %CH-BATCH-TO (list 'ch-batch-timeout))

;; Deadline-bounded batched send across bounded MPMC, SPSC, and unbuffered
;; channels. Fast path avoids reading `real-time` when the full batch fits.
;; Returns exact number of items sent (0..count; partial count on timeout), or
;; raises immediately if the channel is (or becomes) closed.
(define (fiber-send-batch-timeout! ch vec timeout-secs #!optional (start 0) (count #f))
  (if (not (fiber-channel? ch))
      (error "fiber-send-batch-timeout!: expected fiber-channel" ch))
  (if (not (vector? vec))
      (error "fiber-send-batch-timeout!: expected vector" vec))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-send-batch-timeout!: expected non-negative real timeout" timeout-secs))
  (let* ((vlen (vector-length vec))
         (cnt (if count count (if (fixnum? start) (fx- vlen start) -1))))
    (if (not (and (fixnum? start) (fixnum? cnt)
                  (fx>= start 0) (fx>= cnt 0)
                  (fx<= start vlen) (fx<= cnt (fx- vlen start))))
        (error "fiber-send-batch-timeout!: invalid range" vec start cnt))
    (if (fx= cnt 0)
        (if (%ch-closed-seq? ch)
            (error "fiber-send-batch-timeout!: channel closed" ch)
            0)
        (let ((deadline #f))
          (let loop ((off 0))
            (if (fx= off cnt)
                cnt
                (let ((r (%ch-try-send-batch-c! ch vec (fx+ start off) (fx- cnt off))))
                  (cond
                    ((fx> r 0) (loop (fx+ off r)))
                    ((fx<= r -10)
                     (let ((k (fx- (fx- 0 r) 10)))
                       (%ch-wake-n-receivers! ch k)
                       (loop (fx+ off k))))
                    ((fx= r -1)
                     (error "fiber-send-batch-timeout!: channel closed" ch))
                    ((fx= r -2)
                     (loop off))
                    ((fx= r 0)
                     (if (= timeout-secs 0)
                         off
                         (let* ((dl (if deadline
                                        deadline
                                        (let ((d (+ (real-time) timeout-secs)))
                                          (set! deadline d)
                                          d)))
                                (rem (- dl (real-time))))
                           (if (<= rem 0.0)
                               off
                               (let ((res (fiber-send-timeout! ch
                                                               (vector-ref vec (fx+ start off))
                                                               rem
                                                               %CH-BATCH-TO)))
                                 (if (eq? res %CH-BATCH-TO)
                                     off
                                     (loop (fx+ off 1))))))))
                    (else
                     ;; Unbuffered channel (cap == 0): deliver items up to shared deadline
                     (let uloop ((i off))
                       (if (fx= i cnt)
                           cnt
                           (cond
                             ((%ch-closed-seq? ch)
                              (error "fiber-send-batch-timeout!: channel closed" ch))
                             ((fiber-try-send! ch (vector-ref vec (fx+ start i)))
                              (uloop (fx+ i 1)))
                             ((%ch-closed-seq? ch)
                              (error "fiber-send-batch-timeout!: channel closed" ch))
                             ((= timeout-secs 0) i)
                             (else
                              (let* ((dl (if deadline
                                             deadline
                                             (let ((d (+ (real-time) timeout-secs)))
                                               (set! deadline d)
                                               d)))
                                     (rem (- dl (real-time))))
                                (if (<= rem 0.0)
                                    i
                                    (let ((res (fiber-send-timeout! ch
                                                                    (vector-ref vec (fx+ start i))
                                                                    rem
                                                                    %CH-BATCH-TO)))
                                      (if (eq? res %CH-BATCH-TO)
                                          i
                                          (uloop (fx+ i 1)))))))))))))))))))

;; Deadline-bounded batched receive across bounded MPMC, SPSC, and unbuffered
;; channels. Fast path avoids reading `real-time` when items are ready.
;; Returns positive fixnum count (or 0 when count == 0 and open), #!eof strictly
;; when closed and completely drained, or `timeout-val` (default #f) on expiration.
(define (fiber-recv-batch-timeout! ch vec timeout-secs
                                   #!optional (timeout-val #f)
                                              (start 0)
                                              (count #f))
  (if (not (fiber-channel? ch))
      (error "fiber-recv-batch-timeout!: expected fiber-channel" ch))
  (if (not (vector? vec))
      (error "fiber-recv-batch-timeout!: expected vector" vec))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-recv-batch-timeout!: expected non-negative real timeout" timeout-secs))
  (let* ((vlen (vector-length vec))
         (cnt (if count count (if (fixnum? start) (fx- vlen start) -1))))
    (if (not (and (fixnum? start) (fixnum? cnt)
                  (fx>= start 0) (fx>= cnt 0)
                  (fx<= start vlen) (fx<= cnt (fx- vlen start))))
        (error "fiber-recv-batch-timeout!: invalid range" vec start cnt))
    (if (fx= cnt 0)
        (if (and (%ch-closed-seq? ch) (fx= (fiber-channel-len ch) 0))
            #!eof
            0)
        (let loop ()
          (let ((r (%ch-try-recv-batch-c! ch vec start cnt)))
            (cond
              ((fx> r 0) r)
              ((fx<= r -10)
               (let ((k (fx- (fx- 0 r) 10)))
                 (%ch-wake-n-senders! ch k)
                 k))
              ((fx= r -2) (loop))
              ((fx= r 0)
               (let ((v0 (fiber-recv-timeout! ch timeout-secs %CH-BATCH-TO)))
                 (cond
                   ((eq? v0 %CH-BATCH-TO) timeout-val)
                   ((eof-object? v0) #!eof)
                   (else
                    (vector-set! vec start v0)
                    (if (fx= cnt 1)
                        1
                        (let ((r2 (%ch-try-recv-batch-c! ch vec (fx+ start 1) (fx- cnt 1))))
                          (cond
                            ((fx> r2 0) (fx+ 1 r2))
                            ((fx<= r2 -10)
                             (let ((k2 (fx- (fx- 0 r2) 10)))
                               (%ch-wake-n-senders! ch k2)
                               (fx+ 1 k2)))
                            (else 1))))))))
              (else
               ;; Unbuffered channel (cap == 0): timed wait for first item, then grab any ready senders
               (let ((v0 (fiber-recv-timeout! ch timeout-secs %CH-BATCH-TO)))
                 (cond
                   ((eq? v0 %CH-BATCH-TO) timeout-val)
                   ((eof-object? v0) #!eof)
                   (else
                    (vector-set! vec start v0)
                    (let uloop ((i 1))
                      (if (fx= i cnt)
                          i
                          (let ((v (fiber-try-recv! ch %CH-EMPTY)))
                            (if (or (eof-object? v) (eq? v %CH-EMPTY))
                                i
                                (begin
                                  (vector-set! vec (fx+ start i) v)
                                  (uloop (fx+ i 1)))))))))))))))))

;;;============================================================================
