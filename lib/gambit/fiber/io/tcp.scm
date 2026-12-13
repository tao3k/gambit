;;;============================================================================

;;; File: "io/tcp.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Non-Blocking Async TCP Listener & Stream (Native fiber-select & Vectored I/O)

(define-type fiber-tcp-listener
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000032
  constructor: %make-fiber-tcp-listener
  predicate: fiber-tcp-listener?
  (fd     %ftcpl-fd)
  (port   %ftcpl-port)
  (sched  %ftcpl-sched)
  (closed %ftcpl-closed))  ;; fxatom: 0=OPEN, 1=CLOSED

(define-type fiber-tcp-stream
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000033
  constructor: %make-fiber-tcp-stream
  predicate: fiber-tcp-stream?
  (fd     %ftcps-fd)
  (sched  %ftcps-sched)
  (closed %ftcps-closed))  ;; fxatom: 0=OPEN, 1=CLOSED

(define (fiber-tcp-listen host port #!optional (backlog 128) (reuseport? #f))
  (if (not (string? host))
      (error "fiber-tcp-listen: expected host string" host))
  (if (or (not (fixnum? port)) (fx< port 0) (fx> port 65535))
      (error "fiber-tcp-listen: expected port 0..65535" port))
  (if (or (not (fixnum? backlog)) (fx< backlog 1))
      (error "fiber-tcp-listen: expected positive backlog" backlog))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (res (%io-c-tcp-listen host port backlog reuseport?))
         (fd (s32vector-ref res 0))
         (bport (s32vector-ref res 1)))
    (if (fx< fd 0)
        (error "fiber-tcp-listen: failed to bind/listen" host port))
    (%io-prearm-fd-mask! sched fd 1)
    (%make-fiber-tcp-listener fd bport sched (%make-fxatom 0))))

(define (fiber-tcp-listener-port listener)
  (if (not (fiber-tcp-listener? listener))
      (error "fiber-tcp-listener-port: expected fiber-tcp-listener" listener))
  (%ftcpl-port listener))

(define (fiber-tcp-listener-closed? listener)
  (if (not (fiber-tcp-listener? listener))
      (error "fiber-tcp-listener-closed?: expected fiber-tcp-listener" listener))
  (not (fx= (%fxatom-load-acq (%ftcpl-closed listener)) 0)))

(define (fiber-tcp-listener-close! listener)
  (if (not (fiber-tcp-listener? listener))
      (error "fiber-tcp-listener-close!: expected fiber-tcp-listener" listener))
  (if (fx= (%fxatom-cas-seq! (%ftcpl-closed listener) 0 1) 0)
      (%io-close-fd! (%ftcpl-sched listener) (%ftcpl-fd listener)))
  #!void)

;; Non-blocking accept helper for fiber-select: returns `fiber-tcp-stream`,
;; `#!eof` iff listener is closed, or `empty` on EAGAIN.
(define (%ftcp-try-accept! listener empty)
  (if (not (fx= (%fxatom-load-acq (%ftcpl-closed listener)) 0))
      #!eof
      (let ((cfd (%io-c-tcp-accept-nb (%ftcpl-fd listener))))
        (cond
          ((fx>= cfd 0)
           (let ((sched (%ftcpl-sched listener)))
             (%io-prearm-tcp-fd! sched cfd)
             (%make-fiber-tcp-stream cfd sched (%make-fxatom 0))))
          ((fx= cfd -1)
           (if (not (fx= (%fxatom-load-acq (%ftcpl-closed listener)) 0))
               #!eof
               empty))
          (else
           (if (not (fx= (%fxatom-load-acq (%ftcpl-closed listener)) 0))
               #!eof
               (error "fiber-tcp-accept!: accept failed" (fx- -2 cfd))))))))

(define %TCP-EAGAIN-TAG (list 'tcp-eagain))

(define (fiber-tcp-accept! listener #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-listener? listener))
      (error "fiber-tcp-accept!: expected fiber-tcp-listener" listener))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-tcp-accept!: expected non-negative real timeout or #f" timeout-secs))
  (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
        (sched (%ftcpl-sched listener))
        (fd (%ftcpl-fd listener))
        (closed (%ftcpl-closed listener))
        (empty-tag %TCP-EAGAIN-TAG))
    (let lp ()
      (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
             (r (%ftcp-try-accept! listener empty-tag)))
        (if (eq? r empty-tag)
            (if (%io-wait-fd-edge! sched fd #f seen-gen deadline closed)
                (lp)
                (if (not (fx= (%fxatom-load-acq closed) 0))
                    #!eof
                    timeout-val))
            r)))))

(define (fiber-tcp-connect! host port #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (string? host))
      (error "fiber-tcp-connect!: expected host string" host))
  (if (or (not (fixnum? port)) (fx< port 1) (fx> port 65535))
      (error "fiber-tcp-connect!: expected port 1..65535" port))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-tcp-connect!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
         (res (%io-c-tcp-connect-nb host port))
         (fd (s32vector-ref res 0))
         (st (s32vector-ref res 1)))
    (cond
      ((fx< fd 0)
       (error "fiber-tcp-connect!: connect failed" host port st))
      ((fx= st 0)
       (%io-prearm-tcp-fd! sched fd)
       (%make-fiber-tcp-stream fd sched (%make-fxatom 0)))
      (else
       ;; EINPROGRESS: arm persistent read + one-shot write (snapshotting w_gen
       ;; before arming), await writable edge, then verify SO_ERROR == 0 AND
       ;; getpeername() == 0 (guards against stale recycled-FD w_gen bumps).
       (let clp ((seen-w (%io-prearm-tcp-fd-gen! sched fd)))
         (if (%io-wait-connect-write! sched fd seen-w deadline)
             (let ((cst (%io-c-fd-connect-status fd)))
               (cond
                 ((fx= cst 0)
                  (%make-fiber-tcp-stream fd sched (%make-fxatom 0)))
                 ((fx= cst -1)
                  (clp (%io-prearm-tcp-fd-gen! sched fd)))
                 (else
                  (%io-close-fd! sched fd)
                  (error "fiber-tcp-connect!: async connect failed" host port cst))))
             (begin
               (%io-close-fd! sched fd)
               timeout-val)))))))

(define (fiber-tcp-stream-closed? stream)
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-stream-closed?: expected fiber-tcp-stream" stream))
  (not (fx= (%fxatom-load-acq (%ftcps-closed stream)) 0)))

(define (fiber-tcp-close! stream)
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-close!: expected fiber-tcp-stream" stream))
  (if (fx= (%fxatom-cas-seq! (%ftcps-closed stream) 0 1) 0)
      (%io-close-fd! (%ftcps-sched stream) (%ftcps-fd stream)))
  #!void)

(define (fiber-tcp-shutdown! stream #!optional (how 'write))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-shutdown!: expected fiber-tcp-stream" stream))
  (let ((mask (cond
                ((eq? how 'read) 1)
                ((eq? how 'write) 2)
                ((eq? how 'both) 3)
                (else (error "fiber-tcp-shutdown!: expected 'read, 'write, or 'both" how)))))
    (%io-shutdown-fd! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream) mask "fiber-tcp-shutdown!")))

(define (fiber-tcp-set-nodelay! stream flag)
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-set-nodelay!: expected fiber-tcp-stream" stream))
  (%io-set-nodelay-fd! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream) flag "fiber-tcp-set-nodelay!"))

(define (fiber-tcp-split stream)
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-split: expected fiber-tcp-stream" stream))
  (%io-split-stream (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream) "fiber-tcp-split" stream))

(define (%ftcp-try-read-chunk! stream empty)
  (%io-stream-try-read-chunk! (%ftcps-fd stream) (%ftcps-closed stream) "fiber-tcp-read!" empty))

;; Single-C-call fused non-blocking poll across 1..4 fiber-tcp-stream recv arms
;; with pre-read C-slab r_gen snapshotting into `gens-s32`.
;; `sk` packs `(start << 3) | k` (`1 <= k <= 4`, `0 <= start < k`).
;; Returns:
;;   > 0        : hit! `idx = rc >> 20`, `n = rc & #xfffff` (bytes in `rx-buf[0..n)`)
;;   -1 .. -4   : EOF/closed on `idx = (-rc) - 1`
;;   0          : all `k` streams returned EAGAIN (`gens-s32[0..k-1]` populated)
;;   <= -100    : real read error on `idx = (-rc) - 100` (or -200 on non-C target)
(define (%io-select-tcp4-poll-c! pvec rx-buf sk s0 s1 s2 s3 gens-s32)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (___ARG1 != ___FAL)
       ? (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0]
       : NULL;
     unsigned char *___rx = ___CAST(unsigned char*, ___BODY_AS(___ARG2, ___tU8VECTOR));
     ___WORD ___sk = ___INT(___ARG3);
     int ___start = (int)(___sk >> 3);
     int ___k = (int)(___sk & 7);
     ___SCMOBJ ___ss[4];
     ___ss[0] = ___ARG4;
     ___ss[1] = ___ARG5;
     ___ss[2] = ___ARG6;
     ___ss[3] = ___ARG7;
     ___S32 *___g = (___ARG8 != ___FAL) ? ___CAST(___S32*, ___BODY_AS(___ARG8, ___tS32VECTOR)) : NULL;
     ___WORD ___rc = 0;
     for (int ___step = 0; ___step < ___k; ___step++) {
       int ___idx = ___start + ___step;
       if (___idx >= ___k) ___idx -= ___k;
       ___WORD *___sf = ___BODY_AS(___ss[___idx], ___tSTRUCTURE);
       int ___fd = (int)___INT(___sf[1]);
       ___VOLATILE ___WORD *___cl_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sf[3], ___tVECTOR));
       if (___INT(___atomic_word_load(___cl_p, 1)) != 0) {
         ___rc = -((___WORD)(___idx + 1));
         break;
       }
       fiber_io_fd_state_t *___st = ___r ? fiber_io_fd_state_get(___r, ___fd, 0) : NULL;
       int ___seen = -1;
       if (___g) {
         if (!___st || ((__atomic_load_n(&___st->armed, __ATOMIC_ACQUIRE) & 1) == 0)) {
           ___g[___idx] = -1;
         } else {
           int ___rdy = fiber_io_st_peek_ready_acq(___st, 0, &___seen);
           ___g[___idx] = (___S32)___seen;
           if (!___rdy) continue;
         }
       }
       ssize_t ___n;
       do {
         ___n = read(___fd, ___rx, 4096);
       } while (___n < 0 && errno == EINTR);
       if (___n > 0) {
         if (___st && ___seen >= 0) fiber_io_st_consume_read(___st, ___seen, ___n, 4096u);
         ___rc = (((___WORD)___idx) << 20) | (___WORD)___n;
         break;
       } else if (___n == 0) {
         ___rc = -((___WORD)(___idx + 1));
         break;
       } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
         if (___st && ___seen >= 0) fiber_io_st_clear_ready_at(___st, 0, ___seen);
         if (___INT(___atomic_word_load(___cl_p, 1)) != 0) {
           ___rc = -((___WORD)(___idx + 1));
           break;
         }
       } else {
         if (___INT(___atomic_word_load(___cl_p, 1)) != 0) {
           ___rc = -((___WORD)(___idx + 1));
         } else {
           ___rc = -((___WORD)(100 + ___idx));
         }
         break;
       }
     }
     ___RESULT = ___FIX(___rc);"
    pvec rx-buf sk s0 s1 s2 s3 gens-s32)
   -200))

;; Single-C-call fused Dekker registration of 1..4 distinct pre-armed
;; fiber-tcp-stream recv arms into `slot[8]` (`r-sel-fast`) with automatic
;; prefix rollback and co-resident `has_waiter` preservation.
;; Returns:
;;   1       : all k streams registered cleanly
;;   0       : early abort (closed or r_gen advanced), prefix already rolled back
;;   -1      : slow fallback needed (unarmed, co-resident r-sel-fast, or busy lock), prefix rolled back
;;   10..13  : early abort, caller must unregister prefix (rc - 10) in Scheme
;;   20..23  : slow fallback, caller must unregister prefix (rc - 20) in Scheme
(define (%io-sel-reg-tcp4-c! ior entry k s0 s1 s2 s3 io-gens)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ior_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___chunks  = ___BODY_AS(___ior_f[4], ___tVECTOR);
     fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ior_f[1], ___tU64VECTOR)))[0];
     int ___k = (int)___INT(___ARG3);
     ___SCMOBJ ___ss[4];
     ___ss[0] = ___ARG4;
     ___ss[1] = ___ARG5;
     ___ss[2] = ___ARG6;
     ___ss[3] = ___ARG7;
     ___WORD *___gens_p = ___BODY_AS(___ARG8, ___tVECTOR);
     ___SCMOBJ ___reg_slots[4];
     int ___reg_cnt = 0;
     uint32_t ___smask = 0u;
     int ___rc = 1;
     for (int ___i = 0; ___i < ___k; ___i++) {
       ___WORD *___sf = ___BODY_AS(___ss[___i], ___tSTRUCTURE);
       ___WORD ___fd = ___INT(___sf[1]);
       ___VOLATILE ___WORD *___cl_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sf[3], ___tVECTOR));
       ___WORD ___seen = ___INT(___gens_p[___i]);
       if (___fd < 0 || (___fd >> 10) >= 1024 || ___seen < 0) {
         ___rc = -1;
         break;
       }
       if (___INT(___atomic_word_load(___cl_p, 1)) != 0) {
         ___rc = 0;
         break;
       }
       fiber_io_fd_state_t *___st = ___r ? fiber_io_fd_state_get(___r, (int)___fd, 0) : NULL;
       if (!___st || ((__atomic_load_n(&___st->armed, __ATOMIC_ACQUIRE) & 1u) == 0u)) {
         ___rc = -1;
         break;
       }
       if ((___WORD)fiber_io_st_gen_acq(___st, 0) != ___seen) {
         ___rc = 0;
         break;
       }
       ___SCMOBJ ___chunk = ___gc_atomic_slot_load(___chunks + (___fd >> 10), 1);
       ___SCMOBJ ___slot = (___chunk != ___FAL)
                           ? ___gc_atomic_slot_load(___BODY_AS(___chunk, ___tVECTOR) + (___fd & 1023), 1)
                           : ___FAL;
       if (___slot == ___FAL) {
         ___rc = -1;
         break;
       }
       ___WORD *___sl = ___BODY_AS(___slot, ___tVECTOR);
       if (___gc_atomic_slot_load(&___sl[8], 0) != ___FAL ||
           ___gc_atomic_slot_cas(___ps, ___slot, &___sl[8], ___FAL, ___ARG2, 4,
                                 ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val)) != ___FAL) {
         ___rc = -1;
         break;
       }
       int ___g = fiber_io_st_publish_waiter_and_gen(___st, 0);
       int ___cl = (___INT(___atomic_word_load(___cl_p, 4)) != 0);
       uint8_t ___arm = __atomic_load_n(&___st->armed, __ATOMIC_SEQ_CST);
       if ((___WORD)___g != ___seen || ___cl || (___arm & 1u) == 0u) {
         if (___gc_atomic_slot_cas(___ps, ___slot, &___sl[8], ___ARG2, ___FAL, 4,
                                   ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val)) == ___ARG2 &&
             ___gc_atomic_slot_load(&___sl[6], 1) == ___FAL) {
           fiber_io_st_clear_waiter(___st, 1);
         }
         ___rc = (___cl || (___WORD)___g != ___seen) ? 0 : -1;
         break;
       }
       ___reg_slots[___reg_cnt++] = ___slot;
       ___smask |= (1u << (unsigned int)fiber_io_fd_shard(___r, (int)___fd));
     }
     if (___rc == 1) {
       /* Fused 4-state commit (0 -> 1 PARKED): if an event already set EARLY_SIGNAL(3),
        * roll back all registered slot[8] entries in-place with zero extra slot lookups. */
       ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___CAR(___ARG2), ___tVECTOR));
       if (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(1), 4) != ___FIX(0)) {
         ___rc = 0;
       } else if (___r) {
         for (int ___s = 0; ___s < ___r->num_shards; ___s++) {
           if ((___smask & (1u << (unsigned int)___s)) != 0u &&
               ___EXPECT_FALSE(__atomic_load_n(&___r->shards[___s].driver_locked, __ATOMIC_SEQ_CST) == 0u)) {
             fiber_io_ensure_shard_covered(___r, &___r->shards[___s]);
           }
         }
       }
     }
     if (___rc != 1) {
       ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___CAR(___ARG2), ___tVECTOR));
       ___atomic_word_store(___st_p, ___FIX(3), 4);
       for (int ___j = 0; ___j < ___reg_cnt; ___j++) {
         ___SCMOBJ ___slot = ___reg_slots[___j];
         ___WORD *___sl = ___BODY_AS(___slot, ___tVECTOR);
         (void)___gc_atomic_slot_cas(___ps, ___slot, &___sl[8], ___ARG2, ___FAL, 4,
                                     ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
       }
     }
     ___RESULT = ___FIX(___rc);"
    ior entry k s0 s1 s2 s3 io-gens)
   -1))

;; Lock-free single-C-call fused unregistration of 1..4 fiber-tcp-stream arms
;; from `slot[8]` via atomic CAS (0 per-FD spinlocks, 0 fallbacks).
(define (%io-sel-unreg-tcp4-c! ior entry k s0 s1 s2 s3)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ior_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___chunks  = ___BODY_AS(___ior_f[4], ___tVECTOR);
     int ___k = (int)___INT(___ARG3);
     ___SCMOBJ ___ss[4];
     ___ss[0] = ___ARG4;
     ___ss[1] = ___ARG5;
     ___ss[2] = ___ARG6;
     ___ss[3] = ___ARG7;
     for (int ___i = 0; ___i < ___k; ___i++) {
       ___WORD *___sf = ___BODY_AS(___ss[___i], ___tSTRUCTURE);
       ___WORD ___fd = ___INT(___sf[1]);
       if (___fd < 0 || (___fd >> 10) >= 1024) continue;
       ___SCMOBJ ___chunk = ___gc_atomic_slot_load(___chunks + (___fd >> 10), 1);
       ___SCMOBJ ___slot = (___chunk != ___FAL)
                           ? ___gc_atomic_slot_load(___BODY_AS(___chunk, ___tVECTOR) + (___fd & 1023), 1)
                           : ___FAL;
       if (___slot == ___FAL) continue;
       ___WORD *___sl = ___BODY_AS(___slot, ___tVECTOR);
       if (___gc_atomic_slot_load(&___sl[8], 1) == ___ARG2) {
         (void)___gc_atomic_slot_cas(___ps, ___slot, &___sl[8], ___ARG2, ___FAL, 4,
                                     ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
       }
     }
     ___RESULT = ___FIX(0);"
    ior entry k s0 s1 s2 s3)
   15))

;; Frame-minimal 3/4-live-variable zero-start no-timeout TCP leaf loops:
;; keep only `stream` (which carries sched/fd/closed), `u8`, `e` (and `pos`)
;; across a single inlined `%io-wait-fd-edge-fast!` capture site.
(define (%ftcp-read-0-notimeout! stream u8 e)
  (let lp ()
    (let ((rc (macro-if-c-compiled
               (##c-code "___RESULT = fiber_stream_read_nb_c(___ARG1, ___INT(___ARG2), ___ARG3, 0, ___INT(___ARG4), ___ARG5);"
                         (%sched-io (%ftcps-sched stream)) (%ftcps-fd stream) u8 e (%ftcps-closed stream))
               -1)))
      (cond
        ((fx>= rc 200000000) (fiber-yield) (fx- rc 200000000))
        ((fx>= rc 0) rc)
        ((fx<= rc -1000000)
         (if (%io-wait-fd-edge-fast! (fxarithmetic-shift-left (%ftcps-fd stream) 1) (fx- (fx- -1000000 rc) 1) (%ftcps-closed stream))
             (lp)
             0))
        ((fx= rc -1)
         (%io-stream-read-notimeout! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream) u8 0 e "fiber-tcp-read!"))
        (else
         (if (not (fx= (%fxatom-load-acq (%ftcps-closed stream)) 0)) 0 (error "fiber-tcp-read!: read failed" (fx- -2 rc))))))))

(define (%ftcp-read-exact-0-notimeout! stream u8 e)
  (let lp ((pos 0))
    (if (fx>= pos e)
        pos
        (let ((rc (if (fx< (fx- e pos) 100000000)
                      (macro-if-c-compiled
                       (##c-code "___RESULT = fiber_stream_read_exact_nb_c(___ARG1, ___INT(___ARG2), ___ARG3, ___INT(___ARG4), ___INT(___ARG5), ___ARG6);"
                                 (%sched-io (%ftcps-sched stream)) (%ftcps-fd stream) u8 pos e (%ftcps-closed stream))
                       -1)
                      -1)))
          (cond
            ((fx>= rc 200000000) (fiber-yield) (fx+ pos (fx- rc 200000000)))
            ((and (fx>= rc 0) (fx< rc 100000000)) (fx+ pos rc))
            ((fx>= rc 100000000) (lp (fx+ pos (fx- rc 100000000))))
            ((fx<= rc -1000000)
             (if (%io-wait-fd-edge-fast! (fxarithmetic-shift-left (%ftcps-fd stream) 1) (fx- (fx- -1000000 rc) 1) (%ftcps-closed stream))
                 (lp pos)
                 pos))
            ((fx= rc -1)
             (fx+ pos (%io-stream-read-exact-notimeout! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream) u8 pos e "fiber-tcp-read-exact!")))
            (else
             (if (not (fx= (%fxatom-load-acq (%ftcps-closed stream)) 0)) pos (error "fiber-tcp-read-exact!: read failed" (fx- -2 rc)))))))))

(define (%ftcp-write-all-0-notimeout! stream u8 e)
  (let lp ((pos 0))
    (if (fx>= pos e)
        e
        (let ((rc (if (fx< (fx- e pos) 100000000)
                      (macro-if-c-compiled
                       (##c-code "___RESULT = fiber_stream_write_all_nb_c(___ARG1, ___INT(___ARG2), ___ARG3, ___INT(___ARG4), ___INT(___ARG5), ___ARG6);"
                                 (%sched-io (%ftcps-sched stream)) (%ftcps-fd stream) u8 pos e (%ftcps-closed stream))
                       -1)
                      -1)))
          (cond
            ((fx>= rc 200000000) (fiber-yield) e)
            ((and (fx> rc 0) (fx< rc 100000000)) e)
            ((fx>= rc 100000000) (lp (fx+ pos (fx- rc 100000000))))
            ((fx= rc -999999) (error "fiber-tcp-write-all!: stream is closed" stream))
            ((fx= rc 0) (error "fiber-tcp-write-all!: short zero write" stream))
            ((fx<= rc -1000000)
             (if (%io-wait-fd-edge-fast! (fxior (fxarithmetic-shift-left (%ftcps-fd stream) 1) 1) (fx- (fx- -1000000 rc) 1) (%ftcps-closed stream))
                 (lp pos)
                 (error "fiber-tcp-write-all!: stream is closed" stream)))
            ((fx= rc -1)
             (%io-stream-write-all-notimeout! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream) u8 pos e "fiber-tcp-write-all!" stream)
             e)
            (else (error "fiber-tcp-write-all!: write failed" (fx- -2 rc))))))))

(define (fiber-tcp-read! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-read!: expected fiber-tcp-stream" stream))
  (if (and (not timeout-secs) (fx= start 0) (u8vector? u8))
      (let* ((ulen (u8vector-length u8))
             (e (if end end ulen)))
        (if (and (fixnum? e) (fx> e 0) (fx<= e ulen))
            (%ftcp-read-0-notimeout! stream u8 e)
            (%io-stream-read! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                              u8 start end timeout-secs timeout-val "fiber-tcp-read!")))
      (%io-stream-read! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                        u8 start end timeout-secs timeout-val "fiber-tcp-read!")))

(define (fiber-tcp-write! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-write!: expected fiber-tcp-stream" stream))
  (%io-stream-write! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                     u8 start end timeout-secs timeout-val "fiber-tcp-write!" stream))

(define (fiber-tcp-read-exact! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-read-exact!: expected fiber-tcp-stream" stream))
  (if (and (not timeout-secs) (fx= start 0) (u8vector? u8))
      (let* ((ulen (u8vector-length u8))
             (e (if end end ulen)))
        (if (and (fixnum? e) (fx> e 0) (fx<= e ulen))
            (%ftcp-read-exact-0-notimeout! stream u8 e)
            (%io-stream-read-exact! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                                    u8 start end timeout-secs timeout-val "fiber-tcp-read-exact!")))
      (%io-stream-read-exact! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                              u8 start end timeout-secs timeout-val "fiber-tcp-read-exact!")))

(define (fiber-tcp-write-all! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-write-all!: expected fiber-tcp-stream" stream))
  (if (and (not timeout-secs) (fx= start 0) (u8vector? u8))
      (let* ((ulen (u8vector-length u8))
             (e (if end end ulen)))
        (if (and (fixnum? e) (fx> e 0) (fx<= e ulen))
            (%ftcp-write-all-0-notimeout! stream u8 e)
            (%io-stream-write-all! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                                   u8 start end timeout-secs timeout-val "fiber-tcp-write-all!" stream)))
      (%io-stream-write-all! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                             u8 start end timeout-secs timeout-val "fiber-tcp-write-all!" stream)))

(define (fiber-tcp-readv! stream bufs #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-readv!: expected fiber-tcp-stream" stream))
  (%io-stream-readv! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                     bufs timeout-secs timeout-val "fiber-tcp-readv!"))

(define (fiber-tcp-writev! stream bufs #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-writev!: expected fiber-tcp-stream" stream))
  (%io-stream-writev! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                      bufs timeout-secs timeout-val "fiber-tcp-writev!" stream))

(define (with-fiber-tcp-listener host port proc #!optional (backlog 128) (reuseport? #f))
  (if (not (procedure? proc))
      (error "with-fiber-tcp-listener: expected procedure" proc))
  (let ((ln (fiber-tcp-listen host port backlog reuseport?)))
    (with-finally
     (lambda () (proc ln))
     (lambda () (fiber-tcp-listener-close! ln)))))

(define (with-fiber-tcp-stream stream proc)
  (if (not (fiber-tcp-stream? stream))
      (error "with-fiber-tcp-stream: expected fiber-tcp-stream" stream))
  (if (not (procedure? proc))
      (error "with-fiber-tcp-stream: expected procedure" proc))
  (with-finally
   (lambda () (proc stream))
   (lambda () (fiber-tcp-close! stream))))

;;;============================================================================
