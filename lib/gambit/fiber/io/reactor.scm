;;;============================================================================

;;; File: "io/reactor.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Scheduler-Owned Per-FD Cache-Line-Isolated Async I/O Reactor & 2-Level Chunked FD Directory
;;;
;;; Uses a unified 2-level lazy chunked Scheme FD directory (1024 chunks x 1024
;;; slots = 1,048,576 FDs) mirroring the C-side FD slab, eliminating hardcoded
;;; fixed-size FD ceilings and overflow hash-table dual truth. On C builds,
;;; per-FD exclusion lives directly inside each 128-byte fiber_io_fd_state_t
;;; cache line (zero stripe collisions and zero extra cache misses).

;; Must match FIBER_IO_EVENT_BATCH in io/c-driver.scm.
(define %IO-EVENT-BATCH 128)

;; Per-fd waiter slot (10 fields; lock, readiness epochs & waiter bits live in C FD slab):
;;   #(r-waiters w-waiters r-sels w-sels closed? armed-mask r-fast w-fast r-sel-fast w-sel-fast)
(define-type %io-reactor
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000031
  constructor: %make-io-reactor
  predicate: %io-reactor?
  (ptr-vec   %ior-ptr-vec)
  (lock      %ior-lock)      ;; chunk-directory install spinlock (once per 1024-FD chunk)
  (stripes   %ior-stripes)   ;; #f on C (uses C-slab per-fd lock); 64 stripes on JS fallback
  (fd-chunks %ior-fd-chunks) ;; 1024-slot directory of lazy 1024-slot FD chunks (1,048,576 FDs)
  (poll-bufs %ior-poll-bufs) ;; per-worker s32vector(2*BATCH) [0..B-1]=fds [B..2B-1]=masks
  (rx-bufs   %ior-rx-bufs)   ;; per-worker reusable 4096B u8vector for select chunk reads
  (peer-bufs %ior-peer-bufs));; per-worker reusable s32vector(6) [af(4|6), port, w0..w3] for zero-alloc IPv4/IPv6 UDP recv

(define (%io-stripe-lock ior fd)
  (##vector-ref (%ior-stripes ior) (fxand fd 63)))

(define (%io-fd-lock! ior fd)
  (macro-if-c-compiled
   (if (and (fx>= fd 0) (fx< (fxarithmetic-shift-right fd 10) 1024))
       (let ((pvec (%ior-ptr-vec ior)))
         (let lp ()
           (if (not (%io-c-fd-trylock! pvec fd))
               (begin
                 (thread-yield!)
                 (lp))))))
   (%spin-lock! (%io-stripe-lock ior fd))))

(define (%io-fd-unlock! ior fd)
  (macro-if-c-compiled
   (%io-c-fd-unlock! (%ior-ptr-vec ior) fd)
   (%spin-unlock! (%io-stripe-lock ior fd))))

;; Lock-free chunk-directory lookup under per-fd stripe lock.
(define (%io-find-slot-locked ior fd)
  (let ((ci (fxarithmetic-shift-right fd 10)))
    (if (or (fx< fd 0) (fx>= ci 1024))
        #f
        (let ((chunk (%dq-slot-load-acq (%ior-fd-chunks ior) ci)))
          (if chunk
              (##vector-ref chunk (fxand fd 1023))
              #f)))))

;; Get or lazily allocate the 8-field waiter slot for `fd` under its stripe lock.
(define (%io-get-slot-locked! ior fd)
  (let ((ci (fxarithmetic-shift-right fd 10)))
    (if (or (fx< fd 0) (fx>= ci 1024))
        (error "fiber async I/O: fd exceeds chunk directory capacity" fd))
    (let* ((chunks (%ior-fd-chunks ior))
           (chunk (let ((c (%dq-slot-load-acq chunks ci)))
                    (if c
                        c
                        (let ((tl (%ior-lock ior)))
                          (%spin-lock! tl)
                          (let ((c2 (##vector-ref chunks ci)))
                            (if c2
                                (begin (%spin-unlock! tl) c2)
                                (let ((fresh (make-vector 1024 #f)))
                                  (%seq-cst-fence!)
                                  (##vector-set! chunks ci fresh)
                                  (%spin-unlock! tl)
                                  fresh)))))))
           (off (fxand fd 1023))
           (slot (##vector-ref chunk off)))
      (if slot
          slot
          (let ((ns (vector '() '() '() '() #f 0 #f #f #f #f)))
            (%io-c-ensure-fd-state! (%ior-ptr-vec ior) fd)
            (%vec-slot-store-seq! chunk off ns)
            ns)))))

(define (%io-clear-slot-locked! ior fd)
  (let ((ci (fxarithmetic-shift-right fd 10)))
    (if (and (fx>= fd 0) (fx< ci 1024))
        (let ((chunk (%dq-slot-load-acq (%ior-fd-chunks ior) ci)))
          (if chunk
              (%vec-slot-store-seq! chunk (fxand fd 1023) #f))))))

;; Single source of truth for whether any direct or select waiter remains parked
;; on `slot` in direction `write?` (guards conditional C-slab has_waiter clearing).
(define (%io-slot-has-waiters? slot write?)
  (if write?
      (or (vector-ref slot 7)
          (vector-ref slot 9)
          (pair? (vector-ref slot 1))
          (pair? (vector-ref slot 3)))
      (or (vector-ref slot 6)
          (vector-ref slot 8)
          (pair? (vector-ref slot 0))
          (pair? (vector-ref slot 2)))))

;; Lock-free acquire snapshot of the per-fd readiness epoch directly from the
;; dynamic C-side chunked FD slab (0 Scheme vector hops, works for all OS FDs).
(define (%io-peek-gen-acq sched fd write?)
  (let ((ior (%sched-io sched)))
    (if ior
        (%io-c-peek-gen-acq (%ior-ptr-vec ior) fd write?)
        -1)))

;; Pre-arm persistent EV_CLEAR / EPOLLET (bits 0..1=r/w mask; bit 2=byte-stream credit-eligible).
(define (%io-prearm-fd-mask! sched fd mask)
  (let* ((ior (%sched-ensure-io-reactor! sched))
         (pvec (%ior-ptr-vec ior))
         (eff-mask (fxand mask 3)))
    (%io-fd-lock! ior fd)
    (let* ((slot (%io-get-slot-locked! ior fd))
           (armed (vector-ref slot 5)))
      (if (not (fx= (fxand armed eff-mask) eff-mask))
          (let* ((new-mask (fxior armed eff-mask))
                 (rc (%io-c-arm-edge! pvec fd (fxior new-mask (fxand mask 4)))))
            (if (fx>= rc 0)
                (begin
                  (%vec-fx-store-seq! slot 5 new-mask)
                  (%io-c-set-armed! pvec fd new-mask))))))
    (%io-fd-unlock! ior fd)))

;; Pre-arm connected TCP/Unix sockets READ-ONLY + byte-stream credit-eligible (mask=5):
;; eliminates spurious EVFILT_WRITE wakeups on every RPC ACK while preserving lazy write
;; promotion (armed: 1 -> 3) on the first bulk write EAGAIN.
(define (%io-prearm-tcp-fd! sched fd)
  (%io-prearm-fd-mask! sched fd 5))

;; Arm EINPROGRESS connect in one syscall (read persistent + write one-shot on
;; kqueue, returning persistent mask 1; edge mask 3 on epoll) and return the
;; pre-arm w_gen epoch snapshotted BEFORE the kernel arm syscall (or -1 on error).
(define (%io-prearm-tcp-fd-gen! sched fd)
  (let* ((ior (%sched-ensure-io-reactor! sched))
         (pvec (%ior-ptr-vec ior))
         (seen-w 0))
    (%io-fd-lock! ior fd)
    (let ((slot (%io-get-slot-locked! ior fd)))
      (set! seen-w (%io-c-get-gen-seq pvec fd #t))
      (let ((armed-out (%io-c-arm-connect-einprogress! pvec fd)))
        (if (fx> armed-out 0)
            (begin
              (%vec-fx-store-seq! slot 5 armed-out)
              (%io-c-set-armed! pvec fd armed-out))
            (set! seen-w -1))))
    (%io-fd-unlock! ior fd)
    seen-w))

;; Dispatch one ready (fd, mask) residual event under its per-fd lock, waking
;; direct r-fast/w-fast/r-sel-fast single waiters quietly onto `ctx` (zero
;; per-event parker syscall storm) and returning count of locally queued tasks.
;; Fast-path single-waiter events are handled up front by fiber_io_dispatch_batch_inline.
(define (%io-dispatch-fd-event! ior ctx fd mask)
  (%io-fd-lock! ior fd)
  (let ((slot (%io-find-slot-locked ior fd)))
    (if (not slot)
        (begin (%io-fd-unlock! ior fd) 0)
        (let* ((rd? (not (fx= (fxand mask 1) 0)))
               (wr? (not (fx= (fxand mask 2) 0)))
               (rf (if rd? (%vec-slot-xchg-seq! slot 6 #f) #f))
               (rsf (if rd? (%vec-slot-xchg-seq! slot 8 #f) #f))
               (rw (if rd? (vector-ref slot 0) '()))
               (rs (if rd? (vector-ref slot 2) '()))
               (wf0 (if (and rd? (pair? rw))
                        (begin (%vec-slot-store-seq! slot 0 '()) (%drain-mixed-waiters! rw '()))
                        '()))
               (ws0 (if (and rd? (pair? rs))
                        (begin (%vec-slot-store-seq! slot 2 '()) rs)
                        '()))
               (wf (if wr? (%vec-slot-xchg-seq! slot 7 #f) #f))
               (wsf (if wr? (%vec-slot-xchg-seq! slot 9 #f) #f))
               (ww (if wr? (vector-ref slot 1) '()))
               (ws (if wr? (vector-ref slot 3) '()))
               (woken-fk (if (and wr? (pair? ww))
                             (begin (%vec-slot-store-seq! slot 1 '()) (%drain-mixed-waiters! ww wf0))
                             wf0))
               (woken-sel (if (and wr? (pair? ws))
                              (begin (%vec-slot-store-seq! slot 3 '()) (append ws ws0))
                              ws0)))
          (%io-fd-unlock! ior fd)
          (let* ((w1 (if rf (begin (%fk-val-set! rf #t) (%wake-fk-quiet! ctx rf)) 0))
                 (w2 (if wf (begin (%fk-val-set! wf #t) (%wake-fk-quiet! ctx wf)) 0)))
            (if rsf (%ch-sel-wake-entry! rsf))
            (if wsf (%ch-sel-wake-entry! wsf))
            (if (pair? woken-fk) (%wake-waiter-list! woken-fk #t))
            (if (pair? woken-sel) (%wake-select-list! woken-sel))
            (fx+ w1 w2))))))

;; Shared C inline lock-free batch dispatcher (used by both %io-dispatch-batch-fast-c!
;; and %io-park-edge-c-sched! inline harvest). Returns packed `(woken << 10) | slow_n`.
(macro-if-c-compiled
 (c-declare "
static inline ___WORD fiber_io_dispatch_batch_inline(___processor_state ___ps,
                                                     ___SCMOBJ ___ior,
                                                     ___SCMOBJ ___ctx,
                                                     ___S32 *___b,
                                                     int ___nev,
                                                     ___SCMOBJ *___direct_out) {
  ___SCMOBJ ___temp;
  (void)___temp;
  ___WORD *___ior_f = ___BODY_AS(___ior, ___tSTRUCTURE);
  ___WORD *___ctx_f = ___BODY_AS(___ctx, ___tSTRUCTURE);
  ___WORD *___chunks = ___BODY_AS(___ior_f[4], ___tVECTOR);
  ___SCMOBJ ___sched = ___ctx_f[1];
  ___WORD *___sch_f = ___BODY_AS(___sched, ___tSTRUCTURE);
  int ___nw = (int)___INT(___sch_f[1]);
  int ___pc = (int)___INT(___sch_f[12]);
  int ___wid = (int)___INT(___ctx_f[2]);
  ___SCMOBJ ___inboxes = ___sch_f[31];
  ___SCMOBJ ___pk_obj = ___sch_f[11];
  fiber_os_parker_t *___pp = (___pk_obj != ___FAL)
                             ? (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___pk_obj, ___tU64VECTOR)))[0]
                             : NULL;
  uint64_t ___self_bit = (___wid >= 0 && ___wid < FIBER_MAX_DIRECT_WORKERS) ? (1ULL << (unsigned int)___wid) : 0ULL;
  uint64_t ___pm_all = ___pp ? (uint64_t)(uint32_t)__atomic_load_n(&___pp->p_bits, __ATOMIC_RELAXED) : 0ULL;
  uint64_t ___io_drv = ___pp ? __atomic_load_n(&___pp->io_driver_bits, __ATOMIC_RELAXED) : 0ULL;
  uint64_t ___pm_free = ___pm_all & ~___self_bit;
  uint64_t ___away_mask = ___pm_free | ___io_drv;
  int ___eff_pc = (___nw < ___pc) ? ___nw : ___pc;
  uint64_t ___pcore_mask = (___eff_pc >= 64) ? ~0ULL : ((1ULL << (unsigned int)___eff_pc) - 1ULL);
  int ___half_p = (___eff_pc > 1) ? ((___eff_pc + 1) >> 1) : 1;
  int ___has_bulk = 0;
  for (int ___wi = 0; ___wi < ___nev; ___wi++) { if ((___b[___wi + FIBER_IO_EVENT_BATCH] & 6) != 0) { ___has_bulk = 1; break; } }
  int ___is_bulk = (___has_bulk || (___pp != NULL && fiber_parker_io_bulk(___pp)));
  uint64_t ___c0_mask = (___half_p >= 64) ? ~0ULL : ((1ULL << (unsigned int)___half_p) - 1ULL);
  uint64_t ___c1_mask = ___pcore_mask & ~___c0_mask;
  int ___ecore_poller = (___wid >= ___eff_pc && ___eff_pc > 0);
  int ___spread_p = ___is_bulk;
  int ___c0_no_idle = ((___pm_all & ___c0_mask) == 0ULL);
  int ___high_fanout = (!___is_bulk && ___pp != NULL &&
                        fiber_parker_io_armed_count(___pp) >= FIBER_IO_HIGH_FANOUT_FDS);
  int ___target_p = (___is_bulk || ___high_fanout || ___nev >= 16 || (___c0_no_idle && ___nev >= 4)) ? ___eff_pc : ___half_p;
  int ___poller_route_all = ___ecore_poller || (!___is_bulk && ___target_p == ___half_p && ___wid >= ___half_p && ___eff_pc > ___half_p);
  int ___active_p = ___eff_pc - __builtin_popcountll((___pm_all | ___io_drv) & ___pcore_mask);
  if (___active_p < 1) ___active_p = 1;
  uint64_t ___routed_mask = 0ULL;
  ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
  ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
  ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
  ___SCMOBJ ___dq_buf  = ___dq_f[1];
  ___SCMOBJ ___dq_nbuf = ___dq_f[4];
  ___WORD *___dq_buf_p  = ___BODY_AS(___dq_buf, ___tVECTOR);
  ___WORD *___dq_nbuf_p = ___BODY_AS(___dq_nbuf, ___tVECTOR);
  int ___satb = (___ps->mem.satb_active_ != 0);
  ___WORD ___dt_orig = ___INT(___atomic_word_load(___dt_p, 0));
  ___WORD ___dt = ___dt_orig;
  ___SCMOBJ ___orig_lifo = ___ctx_f[6];
  ___SCMOBJ ___cur_lifo = ___orig_lifo;
  ___SCMOBJ ___cur_lifo_n = ___ctx_f[15];
  ___WORD ___woken = 0;
  int ___slow_n = 0;
  for (int ___i = 0; ___i < ___nev; ___i++) {
    ___WORD ___fd = (___WORD)___b[___i];
    ___WORD ___mask = (___WORD)(___b[___i + FIBER_IO_EVENT_BATCH] & 3);
    if (___fd < 0 || (___fd >> 10) >= 1024) {
      ___b[___slow_n] = (___S32)___fd;
      ___b[___slow_n + FIBER_IO_EVENT_BATCH] = (___S32)___mask;
      ___slow_n++;
      continue;
    }
    ___SCMOBJ ___chunk = ___gc_atomic_slot_load(___chunks + (___fd >> 10), 1);
    ___SCMOBJ ___slot = (___chunk != ___FAL)
                        ? ___gc_atomic_slot_load(___BODY_AS(___chunk, ___tVECTOR) + (___fd & 1023), 1)
                        : ___FAL;
    if (___slot == ___FAL) continue;
    ___WORD *___sf = ___BODY_AS(___slot, ___tVECTOR);
    int ___slow = 0;
    if ((___mask & 1) && (___gc_atomic_slot_load(&___sf[0], 1) != ___NUL ||
                          ___gc_atomic_slot_load(&___sf[2], 1) != ___NUL)) ___slow = 1;
    if ((___mask & 2) && (___gc_atomic_slot_load(&___sf[1], 1) != ___NUL ||
                          ___gc_atomic_slot_load(&___sf[3], 1) != ___NUL)) ___slow = 1;
    ___SCMOBJ ___rf = (___mask & 1) ? ___gc_atomic_slot_load(&___sf[6], 1) : ___FAL;
    ___SCMOBJ ___wf = (___mask & 2) ? ___gc_atomic_slot_load(&___sf[7], 1) : ___FAL;
    ___SCMOBJ ___rsf = (___mask & 1) ? ___gc_atomic_slot_load(&___sf[8], 1) : ___FAL;
    ___SCMOBJ ___wsf = (___mask & 2) ? ___gc_atomic_slot_load(&___sf[9], 1) : ___FAL;
    if (!___slow) {
      if (___rf != ___FAL && ___BODY_AS(___rf, ___tSTRUCTURE)[5] != ___sched) ___slow = 1;
      if (___wf != ___FAL && ___BODY_AS(___wf, ___tSTRUCTURE)[5] != ___sched) ___slow = 1;
      if (___rsf != ___FAL) {
        if (!___PAIRP(___rsf)) {
          ___slow = 1;
        } else {
          ___SCMOBJ ___rfk = ___CDR(___rsf);
          if (___rfk == ___FAL || ___BODY_AS(___rfk, ___tSTRUCTURE)[5] != ___sched) ___slow = 1;
        }
      }
      if (___wsf != ___FAL) {
        if (!___PAIRP(___wsf)) {
          ___slow = 1;
        } else {
          ___SCMOBJ ___wfk = ___CDR(___wsf);
          if (___wfk == ___FAL || ___BODY_AS(___wfk, ___tSTRUCTURE)[5] != ___sched) ___slow = 1;
        }
      }
    }
    if (!___slow && (___rf != ___FAL || ___wf != ___FAL || ___rsf != ___FAL || ___wsf != ___FAL)) {
      ___WORD ___dh = ___INT(___atomic_word_load(___dh_p, 1));
      if ((___dt - ___dh) >= 4092) ___slow = 1;
    }
    if (___slow) {
      ___b[___slow_n] = (___S32)___fd;
      ___b[___slow_n + FIBER_IO_EVENT_BATCH] = (___S32)___mask;
      ___slow_n++;
      continue;
    }
    int ___retry_slow = 0;
    if (___rf != ___FAL) {
      ___SCMOBJ ___p = ___gc_atomic_slot_cas(___ps, ___slot, &___sf[6], ___rf, ___FAL, 4,
                                             ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
      if (___p != ___rf) { ___rf = ___FAL; if (___p != ___FAL) ___retry_slow = 1; }
    }
    if (___wf != ___FAL) {
      ___SCMOBJ ___p = ___gc_atomic_slot_cas(___ps, ___slot, &___sf[7], ___wf, ___FAL, 4,
                                             ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
      if (___p != ___wf) { ___wf = ___FAL; if (___p != ___FAL) ___retry_slow = 1; }
    }
    if (___rsf != ___FAL) {
      ___SCMOBJ ___p = ___gc_atomic_slot_cas(___ps, ___slot, &___sf[8], ___rsf, ___FAL, 4,
                                             ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
      if (___p != ___rsf) { ___rsf = ___FAL; if (___p != ___FAL) ___retry_slow = 1; }
    }
    if (___wsf != ___FAL) {
      ___SCMOBJ ___p = ___gc_atomic_slot_cas(___ps, ___slot, &___sf[9], ___wsf, ___FAL, 4,
                                             ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
      if (___p != ___wsf) { ___wsf = ___FAL; if (___p != ___FAL) ___retry_slow = 1; }
    }
    if (___retry_slow) {
      ___b[___slow_n] = (___S32)___fd;
      ___b[___slow_n + FIBER_IO_EVENT_BATCH] = (___S32)___mask;
      ___slow_n++;
    }
    ___SCMOBJ ___rsf_wfk = ___FAL;
    if (___rsf != ___FAL) {
      ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___CAR(___rsf), ___tVECTOR));
      for (int ___try = 0; ___try < 4; ___try++) {
        ___WORD ___cur = ___INT(___atomic_word_load(___st_p, 4));
        if (___cur == 1) {
          if (___atomic_word_cas(___st_p, ___FIX(1), ___FIX(2), 4) == ___FIX(1)) {
            ___rsf_wfk = ___CDR(___rsf);
            break;
          }
        } else if (___cur == 0) {
          if (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(3), 4) == ___FIX(0)) break;
        } else {
          break;
        }
      }
    }
    ___SCMOBJ ___wsf_wfk = ___FAL;
    if (___wsf != ___FAL) {
      ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___CAR(___wsf), ___tVECTOR));
      for (int ___try = 0; ___try < 4; ___try++) {
        ___WORD ___cur = ___INT(___atomic_word_load(___st_p, 4));
        if (___cur == 1) {
          if (___atomic_word_cas(___st_p, ___FIX(1), ___FIX(2), 4) == ___FIX(1)) {
            ___wsf_wfk = ___CDR(___wsf);
            break;
          }
        } else if (___cur == 0) {
          if (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(3), 4) == ___FIX(0)) break;
        } else {
          break;
        }
      }
    }
    ___SCMOBJ ___fks[4];
    ___fks[0] = ___rf; ___fks[1] = ___wf; ___fks[2] = ___rsf_wfk; ___fks[3] = ___wsf_wfk;
    for (int ___k = 0; ___k < 4; ___k++) {
      ___SCMOBJ ___fk = ___fks[___k];
      if (___fk == ___FAL) continue;
      ___WORD *___fk_f = ___BODY_AS(___fk, ___tSTRUCTURE);
      if (___EXPECT_FALSE(___satb)) ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[3], ___TRU);
      ___WORD_STORE_RELAXED(&___fk_f[3], ___TRU);
      if ((___cur_lifo != ___FAL || ___poller_route_all) && ___nw > 1 && ___pp != NULL && ___FIXNUMP(___fk_f[6])) {
        int ___own = (int)___INT(___fk_f[6]);
        int ___c0_only = (!___ecore_poller && ___poller_route_all);
        int ___lim_p = ___c0_only ? ___half_p : ___eff_pc;
        int ___own_ok = (___own >= 0 && ___own < ___lim_p && ___own < ___nw &&
                         ___own != ___wid && ___own < FIBER_MAX_DIRECT_WORKERS);
        uint64_t ___pfree = ___c0_only ? (___pm_free & ___c0_mask) : ___pm_free;
        int ___tgt = -1, ___waking_new = 0;
        if (___spread_p && ___active_p < ___target_p && ___pfree != 0ULL) {
          ___tgt = fiber_pick_bulk_pfree(___pp, ___pfree, ___io_drv, ___c0_mask, ___c1_mask, ___own, ___own_ok, ___half_p, ___eff_pc);
          ___waking_new = 1;
        } else if (___own_ok && (___away_mask & (1ULL << (unsigned int)___own)) == 0ULL &&
                   __atomic_load_n(&___pp->workers[___own].inbox_count, __ATOMIC_RELAXED) == 0) {
          ___tgt = ___own;
        } else if (___active_p < ___target_p && ___pfree != 0ULL) {
          ___tgt = (___own_ok && (___pfree & (1ULL << (unsigned int)___own)) != 0ULL) ? ___own
                   : ((___spread_p || ___target_p > ___half_p) ? fiber_pick_pfree_rr_cursor(___pp, ___pfree, ___eff_pc) : __builtin_ctzll(___pfree));
          ___waking_new = 1;
        } else if (___own_ok && (___away_mask & (1ULL << (unsigned int)___own)) == 0ULL &&
                   __atomic_load_n(&___pp->workers[___own].inbox_count, __ATOMIC_RELAXED) < 2) {
          ___tgt = ___own;
        } else if (___is_bulk || ___high_fanout || ___ecore_poller) {
          int ___rlim = (___ecore_poller && ___target_p < ___eff_pc) ? ___target_p : ___eff_pc;
          int ___best = -1, ___best_ic = ___ecore_poller ? FIBER_INBOX_SLOTS : (___is_bulk ? 2 : 1);
          int ___rstart = (___is_bulk && ___rlim > 0)
            ? (int)(__atomic_fetch_add(&___pp->bulk_rr_cursor, 1u, __ATOMIC_RELAXED) % (uint32_t)___rlim)
            : (___wid + 1 + ___i);
          for (int ___ci = 0; ___ci < ___rlim; ___ci++) {
            int ___cand = (___rstart + ___ci) % ___rlim;
            if (___cand == ___wid || ___cand >= FIBER_MAX_DIRECT_WORKERS) continue;
            if (!___ecore_poller && (___away_mask & (1ULL << (unsigned int)___cand)) != 0ULL) continue;
            int ___ic = __atomic_load_n(&___pp->workers[___cand].inbox_count, __ATOMIC_RELAXED);
            if (___ic < ___best_ic) { ___best_ic = ___ic; ___best = ___cand; if (___ic == 0) break; }
          }
          if (___best < 0 && ___ecore_poller && ___rlim < ___eff_pc) {
            for (int ___ci = ___rlim; ___ci < ___eff_pc; ___ci++) {
              int ___ic = __atomic_load_n(&___pp->workers[___ci].inbox_count, __ATOMIC_RELAXED);
              if (___ic < ___best_ic) { ___best_ic = ___ic; ___best = ___ci; if (___ic == 0) break; }
            }
          }
          ___tgt = ___best;
          if (___tgt >= 0 && (___pm_free & (1ULL << (unsigned int)___tgt)) != 0ULL) ___waking_new = 1;
        } else if (___poller_route_all) {
          for (int ___ci = 0; ___ci < ___half_p; ___ci++) {
            if ((___away_mask & (1ULL << (unsigned int)___ci)) == 0ULL &&
                __atomic_load_n(&___pp->workers[___ci].inbox_count, __ATOMIC_RELAXED) < 2) { ___tgt = ___ci; break; }
          }
          if (___tgt < 0 && ___pfree != 0ULL) { ___tgt = __builtin_ctzll(___pfree); ___waking_new = 1; }
        }
        if (___tgt >= 0 && ___tgt < ___pc && ___tgt < ___nw && ___tgt != ___wid &&
            ___tgt < FIBER_MAX_DIRECT_WORKERS &&
            fiber_inbox_try_push(___ps, ___inboxes, ___pp, ___tgt, ___fk)) {
          uint64_t ___tbit = (1ULL << (unsigned int)___tgt);
          if (___waking_new) { ___pm_free &= ~___tbit; ___active_p++; }
          ___routed_mask |= ___tbit;
          continue;
        }
        if (___own == ___wid && ___cur_lifo_n == ___FAL && ___STRUCTUREP(___cur_lifo)) {
          ___WORD *___cl_f = ___BODY_AS(___cur_lifo, ___tSTRUCTURE);
          if (___cl_f[0] == ___fk_f[0] && ___FIXNUMP(___cl_f[6])) {
            int ___cown = (int)___INT(___cl_f[6]);
            int ___cown_ok = (___cown >= 0 && ___cown < ___pc && ___cown < ___nw &&
                              ___cown != ___wid && ___cown < FIBER_MAX_DIRECT_WORKERS);
            int ___ctgt = -1;
            int ___cwaking = 0;
            if (___spread_p && ___active_p < ___target_p && ___pm_free != 0ULL) {
              ___ctgt = fiber_pick_bulk_pfree(___pp, ___pm_free, ___io_drv, ___c0_mask, ___c1_mask, ___cown, ___cown_ok, ___half_p, ___eff_pc);
              ___cwaking = 1;
            } else if (___cown_ok && (___away_mask & (1ULL << (unsigned int)___cown)) == 0ULL &&
                       __atomic_load_n(&___pp->workers[___cown].inbox_count, __ATOMIC_RELAXED) == 0) {
              ___ctgt = ___cown;
            } else if (___active_p < ___target_p && ___pm_free != 0ULL) {
              ___ctgt = (___cown_ok && (___pm_free & (1ULL << (unsigned int)___cown)) != 0ULL) ? ___cown
                        : ((___spread_p || ___target_p > ___half_p) ? fiber_pick_pfree_rr_cursor(___pp, ___pm_free, ___eff_pc) : __builtin_ctzll(___pm_free));
              ___cwaking = 1;
            } else if (___cown_ok && (___away_mask & (1ULL << (unsigned int)___cown)) == 0ULL &&
                       __atomic_load_n(&___pp->workers[___cown].inbox_count, __ATOMIC_RELAXED) < 2) {
              ___ctgt = ___cown;
            }
            if (___ctgt >= 0 && ___ctgt < ___pc && ___ctgt < ___nw && ___ctgt != ___wid &&
                ___ctgt < FIBER_MAX_DIRECT_WORKERS &&
                fiber_inbox_try_push(___ps, ___inboxes, ___pp, ___ctgt, ___cur_lifo)) {
              uint64_t ___cbit = (1ULL << (unsigned int)___ctgt);
              if (___cwaking) { ___pm_free &= ~___cbit; ___active_p++; }
              ___routed_mask |= ___cbit;
              ___cur_lifo = ___fk;
              continue;
            }
          }
        }
      }
      if (___cur_lifo != ___FAL) {
        ___WORD ___idx = ___dt & 4095;
        ___WORD *___s  = ___dq_buf_p + ___idx;
        ___WORD *___ns = ___dq_nbuf_p + ___idx;
        ___GC_WRITE_BARRIER(___ps, ___dq_buf, ___s, ___cur_lifo);
        ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___cur_lifo), 0);
        if (___EXPECT_FALSE(___satb) || ___cur_lifo_n != ___FAL) {
          ___GC_WRITE_BARRIER(___ps, ___dq_nbuf, ___ns, ___cur_lifo_n);
        }
        ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___ns), ___CAST(___WORD, ___cur_lifo_n), 0);
        ___dt++;
      }
      ___cur_lifo = ___fk;
      ___cur_lifo_n = ___FAL;
      ___woken++;
    }
  }
  if (___routed_mask != 0ULL) {
    uint64_t ___pm_post = (uint64_t)(uint32_t)__atomic_load_n(&___pp->p_bits, __ATOMIC_SEQ_CST);
    uint64_t ___to_wake = ___routed_mask & ___pm_post;
    if (___to_wake != 0ULL) fiber_parker_wake_mask(___pp, ___to_wake);
    uint64_t ___io_hit = ___routed_mask & __atomic_load_n(&___pp->io_driver_bits, __ATOMIC_SEQ_CST);
    if (___io_hit != 0ULL) fiber_parker_wake_io_drivers_for_mask(___pp, ___io_hit);
  }
  if (___dt != ___dt_orig) {
    ___atomic_word_store(___dt_p, ___FIX(___dt), 2);
  }
  if (___direct_out != NULL && ___slow_n == 0 && ___orig_lifo == ___FAL && ___cur_lifo != ___FAL) {
    *___direct_out = ___cur_lifo;
  } else if (___cur_lifo != ___orig_lifo) {
    ___GC_WRITE_BARRIER(___ps, ___ctx, &___ctx_f[6], ___cur_lifo);
    ___WORD_STORE_RELAXED(&___ctx_f[6], ___cur_lifo);
    if (___EXPECT_FALSE(___satb) && ___ctx_f[15] != ___FAL) {
      ___GC_WRITE_BARRIER(___ps, ___ctx, &___ctx_f[15], ___FAL);
    }
    ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
  }
  return (___woken << 10) | (___WORD)___slow_n;
}

/* Shared lock-free single-waiter edge park helper (returns 1=parked, 2=retry, 3=slow, 4=closed).
 * When pnxt_out != NULL, defers committing ctx_f[10..11] pop on rc==1 so the caller
 * can perform a single-barrier FIBER_FK_SWAP_POOL_AND_TRY_ONESHOT_RETURN (or commit on fallback). */
static inline int fiber_io_try_park_fast_inline(___processor_state ___ps,
                                                ___SCMOBJ ___ctx,
                                                ___WORD *___ctx_f,
                                                ___WORD *___ior_f,
                                                ___SCMOBJ ___raw_k,
                                                fiber_io_fd_state_t *___st,
                                                ___WORD ___fd,
                                                int ___write,
                                                ___WORD ___seen_gen,
                                                ___SCMOBJ ___closed_atom,
                                                ___SCMOBJ *___pnxt_out,
                                                ___WORD *___plen_out) {
  uint8_t ___mask = ___write ? 2u : 1u;
  int ___fast_idx = ___write ? 7 : 6;
  if ((__atomic_load_n(&___st->armed, __ATOMIC_ACQUIRE) & ___mask) == 0u) return 3;
  ___WORD *___chunks = ___BODY_AS(___ior_f[4], ___tVECTOR);
  ___SCMOBJ ___chunk = ___gc_atomic_slot_load(___chunks + (___fd >> 10), 1);
  ___SCMOBJ ___slot = (___chunk != ___FAL)
                      ? ___gc_atomic_slot_load(___BODY_AS(___chunk, ___tVECTOR) + (___fd & 1023), 1)
                      : ___FAL;
  if (___slot == ___FAL) return 3;
  ___WORD *___sf = ___BODY_AS(___slot, ___tVECTOR);
  if (___gc_atomic_slot_load(&___sf[___fast_idx], 0) != ___FAL) return 3;
  ___SCMOBJ ___fk = ___ctx_f[10];
  ___WORD *___fk_f = ___BODY_AS(___fk, ___tSTRUCTURE);
  ___SCMOBJ ___pool_nxt = ___fk_f[4];
  ___WORD ___plen = ___INT(___ctx_f[11]);
  int ___satb = (___ps->mem.satb_active_ != 0);
  ___SCMOBJ ___cur_tc = fiber_detach_tc_inline(___ps);
  if (___EXPECT_FALSE(___satb)) {
    ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[1], ___raw_k);
    ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[2], ___cur_tc);
    ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[3], ___FAL);
    ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[4], ___FAL);
  } else if (___MEM_ALLOCATED(___cur_tc)) {
    ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[2], ___cur_tc);
  }
  ___WORD_STORE_RELAXED(&___fk_f[1], ___raw_k);
  ___WORD_STORE_RELAXED(&___fk_f[2], ___cur_tc);
  ___WORD_STORE_RELAXED(&___fk_f[3], ___FAL);
  ___WORD_STORE_RELAXED(&___fk_f[4], ___FAL);
  ___fk_f[6] = ___ctx_f[2];
  if (___gc_atomic_slot_cas(___ps, ___slot, &___sf[___fast_idx], ___FAL, ___fk, 4,
                            ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val)) != ___FAL) {
    if (___EXPECT_FALSE(___satb)) {
      ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[1], ___FAL);
      if (___cur_tc != ___FAL) ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[2], ___FAL);
      ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[4], ___pool_nxt);
    }
    ___WORD_STORE_RELAXED(&___fk_f[1], ___FAL);
    ___WORD_STORE_RELAXED(&___fk_f[2], ___FAL);
    ___WORD_STORE_RELAXED(&___fk_f[4], ___pool_nxt);
    if (___cur_tc != ___FAL) fiber_set_tc_inline(___ps, ___cur_tc);
    return 3;
  }
  int ___g = fiber_io_st_publish_waiter_and_gen(___st, ___write);
  int ___cl = (___closed_atom != ___FAL &&
               ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___closed_atom, ___tVECTOR)), 4)) != 0);
  uint8_t ___arm = __atomic_load_n(&___st->armed, __ATOMIC_SEQ_CST);
  if ((___WORD)___g == ___seen_gen && !___cl && (___arm & ___mask) != 0u) {
    if (___pnxt_out != NULL) {
      *___pnxt_out = ___pool_nxt;
      *___plen_out = ___plen;
    } else {
      ___GC_WRITE_BARRIER(___ps, ___ctx, &___ctx_f[10], ___pool_nxt);
      ___WORD_STORE_RELAXED(&___ctx_f[10], ___pool_nxt);
      ___ctx_f[11] = ___FIX(___plen - 1);
    }
    return 1;
  }
  ___SCMOBJ ___prev = ___gc_atomic_slot_cas(___ps, ___slot, &___sf[___fast_idx], ___fk, ___FAL, 4,
                                            ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
  if (___prev == ___fk) {
    fiber_io_st_clear_waiter(___st, ___mask);
    if (___EXPECT_FALSE(___satb)) {
      ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[1], ___FAL);
      if (___cur_tc != ___FAL) ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[2], ___FAL);
      ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[4], ___pool_nxt);
    }
    ___WORD_STORE_RELAXED(&___fk_f[1], ___FAL);
    ___WORD_STORE_RELAXED(&___fk_f[2], ___FAL);
    ___WORD_STORE_RELAXED(&___fk_f[4], ___pool_nxt);
    if (___cur_tc != ___FAL) fiber_set_tc_inline(___ps, ___cur_tc);
    return ___cl ? 4 : (((___arm & ___mask) == 0u) ? 3 : 2);
  }
  if (___pnxt_out != NULL) {
    *___pnxt_out = ___pool_nxt;
    *___plen_out = ___plen;
  } else {
    ___GC_WRITE_BARRIER(___ps, ___ctx, &___ctx_f[10], ___pool_nxt);
    ___WORD_STORE_RELAXED(&___ctx_f[10], ___pool_nxt);
    ___ctx_f[11] = ___FIX(___plen - 1);
  }
  return 1;
}

/* Out-of-line fused empty-queue sched-k inline sticky-victim steal + home-shard
 * I/O harvest (strictly Steal-Before-IoPoll, 0 searching-counter RMW).
 * Returns:
 *   5  : lifo/dq non-empty or tick&15==15 (caller runs %sched-switch-next!)
 *   1  : global/caller0/batch-steal/empty-home fallback (caller runs %worker-dispatch ctx 0)
 *   8  : slow_n > 0 residual events (packed stored in ctx.picked-n)
 *   10 : single ready task in *next_fk_out (caller jumps directly if oneshot %fiber-k) */
static int fiber_io_sched_empty_harvest(___processor_state ___ps,
                                        ___SCMOBJ ___ctx,
                                        ___SCMOBJ ___ior,
                                        ___WORD *___ctx_f,
                                        ___WORD *___ior_f,
                                        fiber_io_reactor_t *___r,
                                        ___SCMOBJ ___fk_type,
                                        ___SCMOBJ *___next_fk_out) {
  ___SCMOBJ ___temp;
  (void)___temp;
  ___WORD ___ticks = ___INT(___ctx_f[8]);
  ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
  ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
  ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
  int ___dq_empty = (___INT(___atomic_word_load(___dt_p, 0)) <= ___INT(___atomic_word_load(___dh_p, 0)));
  if (___ctx_f[6] != ___FAL || !___dq_empty || (___ticks & 15) == 15) {
    return 5;
  }
  ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
  int ___wid = (int)___INT(___ctx_f[2]);
  fiber_os_parker_t *___pph = (___sch_f[11] != ___FAL)
    ? (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___sch_f[11], ___tU64VECTOR)))[0] : NULL;
  if (___pph != NULL) {
    ___SCMOBJ ___ib_fk = fiber_inbox_try_pop(___ps, ___sch_f[31], ___pph, ___wid);
    if (___ib_fk != ___FAL) { *___next_fk_out = ___ib_fk; return 10; }
  }
  if (___wid == 0 && ___sch_f[20] != ___FAL) {
    ___VOLATILE ___WORD *___cd_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch_f[28], ___tVECTOR));
    if (___INT(___atomic_word_load(___cd_p, 0)) != 0) return 1;
  }
  ___VOLATILE ___WORD *___gp_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch_f[4], ___tVECTOR));
  if (___INT(___atomic_word_load(___gp_p, 0)) > 0) return 1;
  /* Step 1 (Steal-Before-IoPoll): sticky-victim direct 1-task %fiber-k steal */
  int ___nw = (int)___INT(___sch_f[1]);
  int ___pc = (int)___INT(___sch_f[12]);
  int ___eff_pc = (___nw < ___pc) ? ___nw : ___pc;
  int ___half_p = (___eff_pc > 1) ? ((___eff_pc + 1) >> 1) : 1;
  int ___tier_io = (___wid >= ___half_p && ___pph != NULL && fiber_parker_io_armed(___pph));
  if (___nw > 1) {
    ___WORD *___dqs = ___BODY_AS(___sch_f[2], ___tVECTOR);
    int ___start = (int)___INT(___ctx_f[12]);
    if (___start < 0 || ___start >= ___nw) ___start = (___wid + 1) % ___nw;
    int ___v = ___start;
    for (int ___tried = 1; ___tried < ___nw; ___tried++) {
      if (___v == ___wid) {
        ___v++;
        if (___v >= ___nw) ___v = 0;
      }
      ___WORD *___pdq = ___BODY_AS(___dqs[___v], ___tSTRUCTURE);
      ___VOLATILE ___WORD *___ph = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___pdq[2], ___tVECTOR));
      ___VOLATILE ___WORD *___pt = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___pdq[3], ___tVECTOR));
      ___WORD ___vh = ___INT(___atomic_word_load(___ph, 1));
      ___WORD ___vt = ___INT(___atomic_word_load(___pt, 1));
      ___WORD ___avail = ___vt - ___vh;
      if (___avail > 0) {
        if (___tier_io && fiber_io_steal_skip(___pph, ___wid, ___pc, ___nw, (int)___avail)) {
          if (___wid >= ___eff_pc && (uint32_t)__atomic_load_n(&___pph->p_bits, __ATOMIC_RELAXED) != 0u) return 1;
          ___v++; if (___v >= ___nw) ___v = 0; continue;
        }
        if (___avail <= 12) {
          ___WORD *___vbuf_p = ___BODY_AS(___pdq[1], ___tVECTOR);
          ___SCMOBJ ___item = ___gc_atomic_slot_load(___vbuf_p + (___vh & 4095), 1);
          if (___STRUCTUREP(___item)) {
            ___WORD *___if = ___BODY_AS(___item, ___tSTRUCTURE);
            if (___if[0] == ___fk_type &&
                ___atomic_word_cas(___ph, ___FIX(___vh), ___FIX(___vh + 1), 3) == ___FIX(___vh)) {
              ___ctx_f[12] = ___FIX(___v);
              if (___avail > 1) {
                ___SCMOBJ ___pk = ___sch_f[11];
                if (___pk != ___FAL) {
                  fiber_os_parker_t *___pp = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___pk, ___tU64VECTOR)))[0];
                  ___VOLATILE ___WORD *___srch_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch_f[9], ___tVECTOR));
                  fiber_io_wake_sleeper_elastic(___pp, ___srch_p, ___pc, ___nw, ___avail - 1);
                }
              }
              *___next_fk_out = ___item;
              return 10;
            }
          }
        }
        return 1;
      }
      ___v++;
      if (___v >= ___nw) ___v = 0;
    }
    ___ctx_f[12] = ___FIX((___start * 5 + 1) % ___nw);
  }
  /* Step 2: All local/global/peer queues empty -> defer kevent(0) to single-entry
   * %io-park-and-poll-driver! under driver_locked (eliminates duplicate kevent(0)
   * churn and XNU kq_lock contention across concurrent carriers). */
  (void)___ior; (void)___ior_f; (void)___r;
  return 1;
}
")
 (begin))

(define (%io-sched-empty-harvest-c! ctx ior fk-proto)
  (##declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___ior_f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
     fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ior_f[1], ___tU64VECTOR)))[0];
     ___SCMOBJ ___fk_type = ___BODY_AS(___ARG3, ___tSTRUCTURE)[0];
     ___SCMOBJ ___nxt = ___FAL;
     int ___hr = fiber_io_sched_empty_harvest(___ps, ___ARG1, ___ARG2, ___ctx_f, ___ior_f, ___r, ___fk_type, &___nxt);
     if (___hr == 10) {
       if (___STRUCTUREP(___nxt)) {
         ___WORD *___nf = ___BODY_AS(___nxt, ___tSTRUCTURE);
         if (___nf[0] == ___fk_type) {
           ___ctx_f[8] = ___FIX(___INT(___ctx_f[8]) + 1);
           ___ctx_f[7] = ___FIX(0);
           FIBER_FK_RECYCLE_AND_TRY_ONESHOT_RETURN(___ps, ___ARG1, ___ctx_f, ___nxt, ___nf);
           ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___nxt);
           ___WORD_STORE_RELAXED(&___ctx_f[6], ___nxt);
         }
       }
       ___hr = 5;
     }
     ___RESULT = ___FIX(___hr);"
    ctx ior fk-proto)
   1))

(define (%io-sched-finish-harvest! ctx ior rc)
  (cond
    ((fx= rc 1) (%worker-dispatch ctx 0))
    ((fx= rc 9) (%worker-dispatch ctx -1))
    ((fx= rc 5) (%sched-switch-next! ctx))
    (else
     (let* ((packed (%wctx-picked-n ctx))
            (w0 (fxarithmetic-shift-right packed 10))
            (slow-n (fxand packed 1023))
            (buf (##vector-ref (%ior-poll-bufs ior) (%wctx-wid ctx))))
       (%wctx-picked-n-set! ctx #f)
       (let lp ((i 0) (w w0))
         (if (fx< i slow-n)
             (lp (fx+ i 1)
                 (fx+ w (%io-dispatch-fd-event!
                         ior ctx
                         (s32vector-ref buf i)
                         (s32vector-ref buf (fx+ i %IO-EVENT-BATCH)))))
             (begin
               (if (fx> w 1)
                   (%parker-wake-sleepers-io! (%wctx-sched ctx) (if (fx>= w 16) 3 (if (fx>= w 8) 2 1)) 0))
               (%sched-switch-next! ctx))))))))

(define (%io-dispatch-batch-fast-c! ior ctx buf nev)
  (macro-if-c-compiled
   (##c-code
    "___S32 *___b = ___CAST(___S32*, ___BODY_AS(___ARG3, ___tS32VECTOR));
     ___RESULT = ___FIX(fiber_io_dispatch_batch_inline(___ps, ___ARG1, ___ARG2, ___b, ___INT(___ARG4), NULL));"
    ior ctx buf nev)
   nev))

(define (%io-dispatch-batch! ior ctx buf nev)
  (let* ((packed (%io-dispatch-batch-fast-c! ior ctx buf nev))
         (woken (fxarithmetic-shift-right packed 10))
         (slow-n (fxand packed 1023)))
    (if (fx= slow-n 0)
        woken
        (let lp ((i 0) (w woken))
          (if (fx< i slow-n)
              (lp (fx+ i 1)
                  (fx+ w (%io-dispatch-fd-event!
                          ior ctx
                          (s32vector-ref buf i)
                          (s32vector-ref buf (fx+ i %IO-EVENT-BATCH)))))
              w)))))

;; Cooperative in-band poll: runs trylock non-blocking kevent(0)/epoll_wait(0)
;; on the carrier's home shard (and optionally free sibling shards) using its
;; private scratch s32vector. Dispatches all ready events in one fused C batch
;; and issues an amortized wakeup of ceil(surplus / 2) peers.
(define (%io-poll-ready! ior ctx poll-mode)
  (let* ((sched (%wctx-sched ctx))
         (wid (%wctx-wid ctx))
         (sib? (eq? poll-mode 3)))
    (if (not (and sib? (fx< (%sched-num-workers sched) 4)))
        (let* ((pvec (%ior-ptr-vec ior))
               (buf (##vector-ref (%ior-poll-bufs ior) wid))
               (pwid (if sib? (fx+ wid 1) wid))
               (scan-all? (and (not sib?) (if (boolean? poll-mode) poll-mode (eq? poll-mode 2))))
               (nev (%io-c-poll-nowait! pvec pwid scan-all? buf)))
          (if (fx> nev 0)
              (let* ((was-busy? (or (%wctx-lifo ctx) (not (%dq-empty-rlx? (%wctx-dq ctx)))))
                     (woken (%io-dispatch-batch! ior ctx buf nev))
                     (surplus (if was-busy? woken (fx- woken 1))))
                (if (fx> surplus 0)
                    (%parker-wake-sleepers-io! sched (if (fx>= surplus 8) 3 (if (fx>= surplus 4) 2 1)) 0))))))))

;; Leaf C-inline driver wakeup dispatch, surplus/uncovered sleeper wake, and
;; zero-hop direct oneshot jump (reads directly from worker_evs when from-wev?
;; is #t, copying only rare slow_n residual events into `buf`).
(define (%io-driver-dispatch-fast-c! ior ctx sched pvec buf nev fk-proto from-wev?)
  (##declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
     ___WORD *___sch_f = ___BODY_AS(___ARG3, ___tSTRUCTURE);
     fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG4, ___tU64VECTOR)))[0];
     ___S32 *___sbuf = ___CAST(___S32*, ___BODY_AS(___ARG5, ___tS32VECTOR));
     int ___use_wev = (___ARG8 != ___FAL && ___r && ___r->worker_evs);
     int ___wid = (int)___INT(___ctx_f[2]);
     ___S32 *___b = (___use_wev && ___wid >= 0 && ___wid < ___r->num_workers)
                    ? (___S32 *)(___r->worker_evs + ((size_t)___wid * (2u * FIBER_IO_EVENT_BATCH)))
                    : ___sbuf;
     int ___nev_in = (int)___INT(___ARG6), ___has_bulk = 0;
     for (int ___bi = 0; ___bi < ___nev_in; ___bi++) { if ((___b[___bi + FIBER_IO_EVENT_BATCH] & 6) != 0) { ___has_bulk = 1; break; } }
     ___SCMOBJ ___direct_fk = ___FAL;
     ___WORD ___packed = fiber_io_dispatch_batch_inline(___ps, ___ARG1, ___ARG2, ___b, ___nev_in, &___direct_fk);
     ___WORD ___woken = ___packed >> 10, ___sn = ___packed & 1023;
     if (___sn == 0) {
       int ___surplus = (___woken >= 12) ? 4 : ((___woken >= 6) ? 2 : ((___woken >= 3) ? 1 : 0));
       fiber_os_parker_t *___ppd = (___sch_f[11] != ___FAL)
         ? (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___sch_f[11], ___tU64VECTOR)))[0] : NULL;
       int ___epd = ((int)___INT(___sch_f[1]) < (int)___INT(___sch_f[12])) ? (int)___INT(___sch_f[1]) : (int)___INT(___sch_f[12]);
       if (___surplus > 0 && ___ppd) { if (___epd > 0) fiber_parker_wake_p_only_n_ptr(___ppd, ___surplus); else fiber_parker_wake_sleepers_io(___ppd, ___surplus, 0); }
       int ___allow_e = (___epd <= 0 || ___has_bulk || (___ppd && fiber_parker_io_bulk(___ppd)));
       if (___direct_fk != ___FAL && ___ppd &&
           ((uint32_t)__atomic_load_n(&___ppd->p_bits, __ATOMIC_ACQUIRE) != 0u || ___allow_e)) {
         fiber_io_ensure_all_shards_covered_ex(___r, ___allow_e);
       }
       if (___direct_fk != ___FAL) {
         int ___cd = (___INT(___ctx_f[2]) == 0 && ___sch_f[20] != ___FAL &&
                      ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch_f[28], ___tVECTOR)), 4)) != 0);
         if (!___cd && ___STRUCTUREP(___direct_fk)) {
           ___WORD *___nf = ___BODY_AS(___direct_fk, ___tSTRUCTURE);
           ___SCMOBJ ___fk_type = ___BODY_AS(___ARG7, ___tSTRUCTURE)[0];
           if (___nf[0] == ___fk_type) {
             ___ctx_f[7] = ___FIX(0);
             ___ctx_f[8] = ___FIX(___INT(___ctx_f[8]) + 1);
             FIBER_FK_RECYCLE_AND_TRY_ONESHOT_RETURN(___ps, ___ARG2, ___ctx_f, ___direct_fk, ___nf);
           }
         }
         ___GC_WRITE_BARRIER(___ps, ___ARG2, &___ctx_f[6], ___direct_fk);
         ___WORD_STORE_RELAXED(&___ctx_f[6], ___direct_fk);
       }
       ___RESULT = ___FIX(0);
     } else {
       if (___b != ___sbuf && ___sn > 0) {
         memcpy(___sbuf, ___b, (size_t)___sn * sizeof(int32_t));
         memcpy(___sbuf + FIBER_IO_EVENT_BATCH, ___b + FIBER_IO_EVENT_BATCH, (size_t)___sn * sizeof(int32_t));
       }
       ___RESULT = ___FIX(___packed);
     }"
    ior ctx sched pvec buf nev fk-proto from-wev?)
   -1))

;; Fused driver wakeup dispatch, surplus/uncovered sleeper wake, and zero-hop
;; C-inline oneshot jump (active even when timers are installed as long as no
;; due timer populated ctx.lifo).
(define (%io-driver-finish-batch! ior ctx sched pvec buf nev from-wev?)
  (if (%sched-timer sched)
      (%timer-poll-all-due! sched))
  (let ((rem (if (not (%wctx-lifo ctx))
                 (%io-driver-dispatch-fast-c! ior ctx sched pvec buf nev %FK-TYPE-PROTO from-wev?)
                 -1)))
    (if (not (fx= rem 0))
        (let* ((woken (if (fx> rem 0)
                          (let ((w0 (fxarithmetic-shift-right rem 10))
                                (sn (fxand rem 1023)))
                            (let lp ((i 0) (w w0))
                              (if (fx< i sn)
                                  (lp (fx+ i 1)
                                      (fx+ w (%io-dispatch-fd-event!
                                              ior ctx
                                              (s32vector-ref buf i)
                                              (s32vector-ref buf (fx+ i %IO-EVENT-BATCH)))))
                                  w)))
                          (begin
                            (if from-wev? (%io-c-finish-driver! pvec (%wctx-wid ctx) buf nev))
                            (%io-dispatch-batch! ior ctx buf nev))))
               (surplus (if (fx>= woken 16) 3 (if (fx>= woken 8) 2 (if (fx>= woken 3) 1 0)))))
          (if (fx> surplus 0) (%parker-wake-sleepers-io! sched surplus 0))
          (%io-c-ensure-covered! pvec)))))

;; Sharded blocking driver park called from %worker-dispatch when a carrier
;; goes idle or holds a dedicated cover token (`force-cover? = #t`).
(define (%io-park-and-poll-driver! ior ctx sched #!optional (force-cover? #f) (target-shard -1))
  (let ((rt-idle? (and (%sched-persistent? sched)
                       (or (fx<= (%sched-num-workers sched) 1)
                           (fx= (%fxatom-load-rlx (%sched-caller-slot sched)) 0)
                           (fx> (%sched-num-workers sched) (##current-vm-processor-count))))))
    (if rt-idle? (thread-yield!))
    (if (or (%sched-caller0-done? ctx sched)
            (%sched-check-quiescent-or-exit! sched)
            (and (not force-cover?) (%sched-any-work-visible? sched)))
        #t
        (let* ((pvec (%ior-ptr-vec ior))
               (wid (%wctx-wid ctx))
               (buf (##vector-ref (%ior-poll-bufs ior) wid))
               (cd-atom (if (and (%sched-persistent? sched) (fx= wid 0))
                            (%sched-caller-done sched)
                            #f))
               (rc (%io-c-acquire-or-poll-driver! pvec wid buf target-shard
                                                  (%sched-global-pending sched)
                                                  cd-atom)))
          (cond
            ((fx> rc 0)
             (%io-driver-finish-batch! ior ctx sched pvec buf rc #f)
             #t)
            ((fx< rc 0)
             (let ((si (fx- (fx- 0 rc) 1)))
               (if (or (%sched-caller0-done? ctx sched)
                       (%sched-check-quiescent-or-exit! sched)
                       (if force-cover?
                           (or (%wctx-lifo ctx) (not (%dq-empty-rlx? (%wctx-dq ctx))) (%parker-own-inbox? (%sched-parker sched) wid))
                           (%sched-any-work-visible? sched)))
                   (begin (%io-c-abort-driver! pvec si) #t)
                   (let ((wait-us (%timer-earliest-wait-us sched 2000)))
                     (if (fx= wait-us 0)
                         (begin
                           (%io-c-abort-driver! pvec si)
                           (%timer-poll-all-due! sched)
                           #t)
                         (let ((nev (%io-c-wait-driver-ffi! (u64vector-ref pvec 0) si wid wait-us)))
                           (if (fx> nev 0)
                               (begin
                                 (%io-driver-finish-batch! ior ctx sched pvec buf nev #t)
                                 (if (and (not (%wctx-lifo ctx)) (%dq-empty-rlx? (%wctx-dq ctx))
                                          (not (%parker-own-inbox? (%sched-parker sched) wid)))
                                     (%io-park-and-poll-driver! ior ctx sched force-cover? si)
                                     #t))
                               (begin
                                 (if (%sched-timer sched) (begin (%timer-poll-all-due! sched) (if (%wctx-lifo ctx) (%io-c-ensure-covered! pvec))))
                                 #t))))))))
            (else #f))))))

(define (%sched-ensure-io-reactor! sched)
  (let ((existing (%sched-io sched)))
    (if existing existing
        (let ((lock (%sched-io-lock sched)) (res #f))
          (%spin-lock! lock)
          (let ((cur (%sched-io sched)))
            (if cur (set! res cur)
                (let* ((w (%sched-num-workers sched))
                       (stripes (macro-if-c-compiled #f
                                  (let ((v (make-vector 64 #f)))
                                    (let lp ((i 0)) (if (fx< i 64) (begin (##vector-set! v i (%make-padded-fxatom 0)) (lp (fx+ i 1))))) v)))
                       (pbufs (let ((v (make-vector w #f)) (blen (fxarithmetic-shift-left %IO-EVENT-BATCH 1)))
                                (let lp ((i 0)) (if (fx< i w) (begin (##vector-set! v i (make-s32vector blen 0)) (lp (fx+ i 1))))) v))
                       (rxbufs (let ((v (make-vector w #f)))
                                 (let lp ((i 0)) (if (fx< i w) (begin (##vector-set! v i (make-u8vector 4096 0)) (lp (fx+ i 1))))) v))
                       (peerbufs (let ((v (make-vector w #f)))
                                   (let lp ((i 0)) (if (fx< i w) (begin (##vector-set! v i (make-s32vector 6 0)) (lp (fx+ i 1))))) v))
                       (pvec (%io-c-create (%sched-parker sched) w))
                       (ior (%make-io-reactor pvec (%make-fxatom 0) stripes (make-vector 1024 #f) pbufs rxbufs peerbufs)))
                  (%seq-cst-fence!)
                  (%sched-io-set! sched ior)
                  (set! res ior))))
          (%spin-unlock! lock)
          res))))

(define (%io-shutdown! sched)
  (let ((ior (%sched-io sched)))
    (if ior
        (%io-c-destroy! (%ior-ptr-vec ior)))))

;;;============================================================================
