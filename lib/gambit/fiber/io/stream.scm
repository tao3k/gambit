;;;============================================================================

;;; File: "io/stream.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Shared Non-Blocking Async Byte-Stream Core (TCP & Unix Domain Streams)
;;;
;;; Single source of truth for non-blocking edge-triggered read, write,
;;; read-exact, write-all, POSIX scatter/gather readv/writev, and zero-alloc
;;; `fiber-select` chunk polling across all byte-stream socket types.

;; Non-blocking chunk read helper for `fiber-select` on byte-stream sockets:
;; reads into the carrier's reusable 4096B scratch buffer first so empty EAGAIN
;; polls allocate ZERO bytes; only allocates exact n-byte u8vector when n > 0.
(define (%io-stream-try-read-chunk! fd closed who empty)
  (if (not (fx= (%fxatom-load-acq closed) 0))
      #!eof
      (let* ((ctx (%carrier-wctx))
             (ior (and (%worker-ctx? ctx) (%sched-io (%wctx-sched ctx))))
             (scratch (if ior (##vector-ref (%ior-rx-bufs ior) (%wctx-wid ctx)) (make-u8vector 4096)))
             (n (%io-c-fd-read-nb fd scratch 0 4096)))
        (cond
          ((fx> n 0)
           (if (and (not ior) (fx= n 4096))
               scratch
               (subu8vector scratch 0 n)))
          ((fx= n 0) #!eof)
          ((fx= n -1)
           (if (not (fx= (%fxatom-load-acq closed) 0))
               #!eof
               empty))
          (else
           (if (not (fx= (%fxatom-load-acq closed) 0))
               #!eof
               (error (string-append who ": read failed") (fx- -2 n))))))))

;; Single-source-of-truth C fast paths for non-blocking byte-stream I/O.
;; Shared across no-timeout, timed, and zero-start TCP leaf loops.
(macro-if-c-compiled
 (c-declare "
static inline ___WORD fiber_stream_read_nb_c(___SCMOBJ ior, int fd, ___SCMOBJ u8, int start, int end, ___SCMOBJ closed) {
  if (___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(closed, ___tVECTOR)), 1)) != 0) return ___FIX(0);
  int seen = -1, ready = 1;
  fiber_io_fd_state_t *st = NULL;
  if (ior != ___FAL) {
    ___SCMOBJ pv = ___BODY_AS(ior, ___tSTRUCTURE)[1];
    fiber_io_reactor_t *r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(pv, ___tU64VECTOR)))[0];
    st = fiber_io_fd_state_get(r, fd, 0);
    if (st) ready = fiber_io_st_peek_ready_acq(st, 0, &seen);
  }
  if (!ready) {
    if (st) __atomic_store_n(&st->r_coop, 0u, __ATOMIC_RELAXED);
    return (seen >= -1 && seen < 100000000) ? ___FIX(-1000000 - (seen + 1)) : ___FIX(-1);
  }
  ___U8 *buf = ___CAST(___U8*, ___BODY_AS(u8, ___tU8VECTOR)) + start;
  size_t len = (size_t)(end - start);
  ssize_t n;
  do { n = read(fd, buf, len); } while (n < 0 && errno == EINTR);
  if (n > 0) {
    if (st && seen >= 0) fiber_io_st_consume_read(st, seen, n, len);
    if (st && (size_t)n >= FIBER_IO_COOP_MIN_BYTES && n < 100000000) {
      uint8_t co = (uint8_t)(__atomic_load_n(&st->r_coop, __ATOMIC_RELAXED) + 1u);
      if (co >= FIBER_IO_COOP_BUDGET) { __atomic_store_n(&st->r_coop, 0u, __ATOMIC_RELAXED); return ___FIX(200000000 + (int)n); }
      __atomic_store_n(&st->r_coop, co, __ATOMIC_RELAXED);
    }
    return ___FIX((int)n);
  }
  if (n == 0) return ___FIX(0);
  if (errno == EAGAIN || errno == EWOULDBLOCK) {
    if (st) { __atomic_store_n(&st->r_coop, 0u, __ATOMIC_RELAXED); if (seen >= 0) fiber_io_st_clear_ready_at(st, 0, seen); }
    return (seen >= -1 && seen < 100000000) ? ___FIX(-1000000 - (seen + 1)) : ___FIX(-1);
  }
  return ___FIX(-2 - errno);
}

static inline ___WORD fiber_stream_write_nb_c(___SCMOBJ ior, int fd, ___SCMOBJ u8, int start, int end, ___SCMOBJ closed) {
  if (___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(closed, ___tVECTOR)), 1)) != 0) return ___FIX(-999999);
  int seen = -1, ready = 1;
  fiber_io_fd_state_t *st = NULL;
  if (ior != ___FAL) {
    ___SCMOBJ pv = ___BODY_AS(ior, ___tSTRUCTURE)[1];
    fiber_io_reactor_t *r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(pv, ___tU64VECTOR)))[0];
    st = fiber_io_fd_state_get(r, fd, 0);
    if (st) ready = fiber_io_st_peek_ready_acq(st, 1, &seen);
  }
  if (!ready) {
    if (st) __atomic_store_n(&st->w_coop, 0u, __ATOMIC_RELAXED);
    return (seen >= -1 && seen < 100000000) ? ___FIX(-1000000 - (seen + 1)) : ___FIX(-1);
  }
  const ___U8 *buf = ___CAST(const ___U8*, ___BODY_AS(u8, ___tU8VECTOR)) + start;
  size_t len = (size_t)(end - start);
  ssize_t n = fiber_io_write_raw_nb(fd, buf, len);
  if (n >= 0) {
    if (st && (size_t)n >= FIBER_IO_COOP_MIN_BYTES && n < 100000000) {
      uint8_t co = (uint8_t)(__atomic_load_n(&st->w_coop, __ATOMIC_RELAXED) + 1u);
      if (co >= FIBER_IO_COOP_BUDGET) { __atomic_store_n(&st->w_coop, 0u, __ATOMIC_RELAXED); return ___FIX(200000000 + (int)n); }
      __atomic_store_n(&st->w_coop, co, __ATOMIC_RELAXED);
    }
    return ___FIX((int)n);
  }
  if (errno == EAGAIN || errno == EWOULDBLOCK) {
    if (st) { __atomic_store_n(&st->w_coop, 0u, __ATOMIC_RELAXED); if (seen >= 0) fiber_io_st_clear_ready_at(st, 1, seen); }
    return (seen >= -1 && seen < 100000000) ? ___FIX(-1000000 - (seen + 1)) : ___FIX(-1);
  }
  return ___FIX(-2 - errno);
}

static inline ___WORD fiber_stream_read_exact_nb_c(___SCMOBJ ior, int fd, ___SCMOBJ u8, int st0, int end, ___SCMOBJ closed) {
  if (___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(closed, ___tVECTOR)), 1)) != 0) return ___FIX(0);
  fiber_io_fd_state_t *st = NULL;
  if (ior != ___FAL) {
    ___SCMOBJ pv = ___BODY_AS(ior, ___tSTRUCTURE)[1];
    fiber_io_reactor_t *r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(pv, ___tU64VECTOR)))[0];
    st = fiber_io_fd_state_get(r, fd, 0);
  }
  ___U8 *base = ___CAST(___U8*, ___BODY_AS(u8, ___tU8VECTOR));
  int pos = st0, seen = -1;
  ___WORD rc = 0;
  while (pos < end) {
    seen = -1;
    if (st && !fiber_io_st_peek_ready_acq(st, 0, &seen)) {
      __atomic_store_n(&st->r_coop, 0u, __ATOMIC_RELAXED);
      rc = (pos == st0 && seen >= -1 && seen < 100000000) ? (-1000000 - (seen + 1)) : -1;
      break;
    }
    ssize_t n;
    do { n = read(fd, base + pos, (size_t)(end - pos)); } while (n < 0 && errno == EINTR);
    if (n > 0) {
      if (st && seen >= 0) fiber_io_st_consume_read(st, seen, n, (size_t)(end - pos));
      pos += (int)n;
    } else if (n == 0) {
      rc = pos - st0; break;
    } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
      if (st) { __atomic_store_n(&st->r_coop, 0u, __ATOMIC_RELAXED); if (seen >= 0) fiber_io_st_clear_ready_at(st, 0, seen); }
      rc = (pos == st0 && seen >= -1 && seen < 100000000) ? (-1000000 - (seen + 1)) : -1;
      break;
    } else { rc = -2 - errno; break; }
  }
  if (pos >= end) {
    int got = end - st0;
    if (st && (size_t)got >= FIBER_IO_COOP_MIN_BYTES && got < 100000000) {
      uint8_t co = (uint8_t)(__atomic_load_n(&st->r_coop, __ATOMIC_RELAXED) + 1u);
      if (co >= FIBER_IO_COOP_BUDGET) { __atomic_store_n(&st->r_coop, 0u, __ATOMIC_RELAXED); return ___FIX(200000000 + got); }
      __atomic_store_n(&st->r_coop, co, __ATOMIC_RELAXED);
    }
    return ___FIX(got);
  }
  if (rc == -1 && pos > st0) return ___FIX(100000000 + (pos - st0));
  return ___FIX(rc);
}

static inline ___WORD fiber_stream_write_all_nb_c(___SCMOBJ ior, int fd, ___SCMOBJ u8, int st0, int end, ___SCMOBJ closed) {
  if (___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(closed, ___tVECTOR)), 1)) != 0) return ___FIX(-999999);
  fiber_io_fd_state_t *st = NULL;
  if (ior != ___FAL) {
    ___SCMOBJ pv = ___BODY_AS(ior, ___tSTRUCTURE)[1];
    fiber_io_reactor_t *r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(pv, ___tU64VECTOR)))[0];
    st = fiber_io_fd_state_get(r, fd, 0);
  }
  const ___U8 *base = ___CAST(const ___U8*, ___BODY_AS(u8, ___tU8VECTOR));
  int pos = st0, seen = -1;
  ___WORD rc = 0;
  while (pos < end) {
    seen = -1;
    if (st && !fiber_io_st_peek_ready_acq(st, 1, &seen)) {
      __atomic_store_n(&st->w_coop, 0u, __ATOMIC_RELAXED);
      rc = (pos == st0 && seen >= -1 && seen < 100000000) ? (-1000000 - (seen + 1)) : -1;
      break;
    }
    ssize_t n = fiber_io_write_raw_nb(fd, base + pos, (size_t)(end - pos));
    if (n > 0) { pos += (int)n; }
    else if (n == 0) { rc = 0; break; }
    else if (errno == EAGAIN || errno == EWOULDBLOCK) {
      if (st) { __atomic_store_n(&st->w_coop, 0u, __ATOMIC_RELAXED); if (seen >= 0) fiber_io_st_clear_ready_at(st, 1, seen); }
      rc = (pos == st0 && seen >= -1 && seen < 100000000) ? (-1000000 - (seen + 1)) : -1;
      break;
    } else { rc = -2 - errno; break; }
  }
  if (pos >= end) {
    int wrote = end - st0;
    if (st && (size_t)wrote >= FIBER_IO_COOP_MIN_BYTES && wrote < 100000000) {
      uint8_t co = (uint8_t)(__atomic_load_n(&st->w_coop, __ATOMIC_RELAXED) + 1u);
      if (co >= FIBER_IO_COOP_BUDGET) { __atomic_store_n(&st->w_coop, 0u, __ATOMIC_RELAXED); return ___FIX(200000000 + wrote); }
      __atomic_store_n(&st->w_coop, co, __ATOMIC_RELAXED);
    }
    return ___FIX(wrote);
  }
  if (rc == -1 && pos > st0) return ___FIX(100000000 + (pos - st0));
  return ___FIX(rc);
}
")
 (begin))

;; Cold fallback/error exits for no-timeout byte-stream loops (0 ___OFD in hot leaves).
(define (%io-stream-read-notimeout-slow! sched fd closed u8 start e who rc)
  (if (fx= rc -1)
      (let* ((ctx (%current-wctx))
             (ior1 (%sched-io sched))
             (pvec (if ior1 (%ior-ptr-vec ior1) #f))
             (n (%io-c-fd-read-gen-nb pvec fd u8 start e ctx)))
        (cond
          ((fx>= n 0) n)
          ((fx= n -1)
           (let ((seen-gen (%wctx-picked-n ctx)))
             (%wctx-picked-n-set! ctx #f)
             (if (%io-wait-fd-edge-fast! (fxarithmetic-shift-left fd 1) seen-gen closed)
                 (%io-stream-read-notimeout! sched fd closed u8 start e who)
                 0)))
          ((not (fx= (%fxatom-load-acq closed) 0)) 0)
          (else (error (string-append who ": read failed") (fx- -2 n)))))
      (if (not (fx= (%fxatom-load-acq closed) 0))
          0
          (error (string-append who ": read failed") (fx- -2 rc)))))

;; Frame-minimal no-timeout stream read loop (0 ___OFD).
(define (%io-stream-read-notimeout! sched fd closed u8 start e who)
  (let lp ()
    (let ((rc (macro-if-c-compiled
               (##c-code "___RESULT = fiber_stream_read_nb_c(___ARG1, ___INT(___ARG2), ___ARG3, ___INT(___ARG4), ___INT(___ARG5), ___ARG6);"
                         (%sched-io sched) fd u8 start e closed)
               (if (not (fx= (%fxatom-load-acq closed) 0)) 0 -1))))
      (cond
        ((fx>= rc 200000000) (fiber-yield) (fx- rc 200000000))
        ((fx>= rc 0) rc)
        ((fx<= rc -1000000)
         (if (%io-wait-fd-edge-fast! (fxarithmetic-shift-left fd 1) (fx- (fx- -1000000 rc) 1) closed)
             (lp)
             0))
        (else (%io-stream-read-notimeout-slow! sched fd closed u8 start e who rc))))))

(define (%io-stream-read-timed! sched fd closed u8 start e timeout-secs timeout-val who)
  (let lp ((ior (%sched-io sched)) (deadline #f))
    (let ((rc (macro-if-c-compiled
               (##c-code "___RESULT = fiber_stream_read_nb_c(___ARG1, ___INT(___ARG2), ___ARG3, ___INT(___ARG4), ___INT(___ARG5), ___ARG6);"
                         ior fd u8 start e closed)
               (if (not (fx= (%fxatom-load-acq closed) 0)) 0 -1))))
      (cond
        ((fx>= rc 200000000) (fiber-yield) (fx- rc 200000000))
        ((fx>= rc 0) rc)
        ((fx<= rc -1000000)
         (let ((dl (if deadline deadline (%timer-deadline-us timeout-secs))))
           (if (%io-wait-fd-edge! sched fd #f (fx- (fx- -1000000 rc) 1) dl closed)
               (lp (if ior ior (%sched-io sched)) dl)
               (if (not (fx= (%fxatom-load-acq closed) 0)) 0 timeout-val))))
        ((fx= rc -1)
         (let* ((dl (if deadline deadline (%timer-deadline-us timeout-secs)))
                (ctx (%current-wctx))
                (ior1 (if ior ior (%sched-io sched)))
                (pvec (if ior1 (%ior-ptr-vec ior1) #f))
                (n (%io-c-fd-read-gen-nb pvec fd u8 start e ctx)))
           (cond
             ((fx>= n 0) n)
             ((fx= n -1)
              (let ((seen-gen (%wctx-picked-n ctx)))
                (%wctx-picked-n-set! ctx #f)
                (if (%io-wait-fd-edge! sched fd #f seen-gen dl closed)
                    (lp (if ior1 ior1 (%sched-io sched)) dl)
                    (if (not (fx= (%fxatom-load-acq closed) 0)) 0 timeout-val))))
             (else
              (if (not (fx= (%fxatom-load-acq closed) 0)) 0 (error (string-append who ": read failed") (fx- -2 n)))))))
        (else
         (if (not (fx= (%fxatom-load-acq closed) 0)) 0 (error (string-append who ": read failed") (fx- -2 rc))))))))

(define (%io-stream-read! sched fd closed u8 start end timeout-secs timeout-val who)
  (if (not (u8vector? u8))
      (error (string-append who ": expected u8vector") u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error (string-append who ": invalid slice bounds") start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error (string-append who ": expected non-negative real timeout or #f") timeout-secs))
    (cond
      ((fx= start e) 0)
      ((not timeout-secs)
       (%io-stream-read-notimeout! sched fd closed u8 start e who))
      (else
       (%io-stream-read-timed! sched fd closed u8 start e timeout-secs timeout-val who)))))

(define (%io-stream-write-notimeout-slow! sched fd closed u8 start e who stream rc)
  (cond
    ((fx= rc -999999) (error (string-append who ": stream is closed") stream))
    ((fx= rc -1)
     (let* ((ctx (%current-wctx))
            (ior1 (%sched-io sched))
            (pvec (if ior1 (%ior-ptr-vec ior1) #f))
            (n (%io-c-fd-write-gen-nb pvec fd u8 start e ctx)))
       (cond
         ((fx>= n 0) n)
         ((fx= n -1)
          (let ((seen-gen (%wctx-picked-n ctx)))
            (%wctx-picked-n-set! ctx #f)
            (if (%io-wait-fd-edge-fast! (fxior (fxarithmetic-shift-left fd 1) 1) seen-gen closed)
                (%io-stream-write-notimeout! sched fd closed u8 start e who stream)
                (error (string-append who ": stream is closed") stream))))
         (else (error (string-append who ": write failed") (fx- -2 n))))))
    (else (error (string-append who ": write failed") (fx- -2 rc)))))

;; Frame-minimal no-timeout stream write loop (0 ___OFD).
(define (%io-stream-write-notimeout! sched fd closed u8 start e who stream)
  (let lp ()
    (let ((rc (macro-if-c-compiled
               (##c-code "___RESULT = fiber_stream_write_nb_c(___ARG1, ___INT(___ARG2), ___ARG3, ___INT(___ARG4), ___INT(___ARG5), ___ARG6);"
                         (%sched-io sched) fd u8 start e closed)
               (if (not (fx= (%fxatom-load-acq closed) 0)) -999999 (%io-c-fd-write-nb fd u8 start e)))))
      (cond
        ((fx>= rc 200000000) (fiber-yield) (fx- rc 200000000))
        ((fx>= rc 0) rc)
        ((fx<= rc -1000000)
         (if (%io-wait-fd-edge-fast! (fxior (fxarithmetic-shift-left fd 1) 1) (fx- (fx- -1000000 rc) 1) closed)
             (lp)
             (%io-stream-write-notimeout-slow! sched fd closed u8 start e who stream -999999)))
        (else (%io-stream-write-notimeout-slow! sched fd closed u8 start e who stream rc))))))

(define (%io-stream-write-timed! sched fd closed u8 start e timeout-secs timeout-val who stream)
  (let lp ((ior (%sched-io sched)) (deadline #f))
    (let ((rc (macro-if-c-compiled
               (##c-code "___RESULT = fiber_stream_write_nb_c(___ARG1, ___INT(___ARG2), ___ARG3, ___INT(___ARG4), ___INT(___ARG5), ___ARG6);"
                         ior fd u8 start e closed)
               (if (not (fx= (%fxatom-load-acq closed) 0)) -999999 (%io-c-fd-write-nb fd u8 start e)))))
      (cond
        ((fx>= rc 200000000) (fiber-yield) (fx- rc 200000000))
        ((fx>= rc 0) rc)
        ((fx= rc -999999) (error (string-append who ": stream is closed") stream))
        ((fx<= rc -1000000)
         (let ((dl (if deadline deadline (%timer-deadline-us timeout-secs))))
           (if (%io-wait-fd-edge! sched fd #t (fx- (fx- -1000000 rc) 1) dl closed)
               (lp (if ior ior (%sched-io sched)) dl)
               timeout-val)))
        ((fx= rc -1)
         (let* ((dl (if deadline deadline (%timer-deadline-us timeout-secs)))
                (ctx (%current-wctx))
                (ior1 (if ior ior (%sched-io sched)))
                (pvec (if ior1 (%ior-ptr-vec ior1) #f))
                (n (%io-c-fd-write-gen-nb pvec fd u8 start e ctx)))
           (cond
             ((fx>= n 0) n)
             ((fx= n -1)
              (let ((seen-gen (%wctx-picked-n ctx)))
                (%wctx-picked-n-set! ctx #f)
                (if (%io-wait-fd-edge! sched fd #t seen-gen dl closed)
                    (lp (if ior1 ior1 (%sched-io sched)) dl)
                    timeout-val)))
             (else (error (string-append who ": write failed") (fx- -2 n))))))
        (else (error (string-append who ": write failed") (fx- -2 rc)))))))

(define (%io-stream-write! sched fd closed u8 start end timeout-secs timeout-val who stream)
  (if (not (u8vector? u8))
      (error (string-append who ": expected u8vector") u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error (string-append who ": invalid slice bounds") start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error (string-append who ": expected non-negative real timeout or #f") timeout-secs))
    (cond
      ((fx= start e) 0)
      ((not timeout-secs)
       (%io-stream-write-notimeout! sched fd closed u8 start e who stream))
      (else
       (%io-stream-write-timed! sched fd closed u8 start e timeout-secs timeout-val who stream)))))

(define (%io-stream-read-exact-notimeout-slow! sched fd closed u8 start pos e who rc)
  (if (fx= rc -1)
      (let* ((ctx (%current-wctx))
             (ior1 (%sched-io sched))
             (pvec (if ior1 (%ior-ptr-vec ior1) #f))
             (n (%io-c-fd-read-exact-gen-nb pvec fd u8 pos e ctx)))
        (cond
          ((fx> n 0)
           (fx+ (fx- (fx+ pos n) start)
                (%io-stream-read-exact-notimeout! sched fd closed u8 (fx+ pos n) e who)))
          ((fx= n 0) (fx- pos start))
          ((fx= n -1)
           (let ((seen-gen (%wctx-picked-n ctx)))
             (%wctx-picked-n-set! ctx #f)
             (if (%io-wait-fd-edge-fast! (fxarithmetic-shift-left fd 1) seen-gen closed)
                 (fx+ (fx- pos start)
                      (%io-stream-read-exact-notimeout! sched fd closed u8 pos e who))
                 (fx- pos start))))
          ((not (fx= (%fxatom-load-acq closed) 0)) (fx- pos start))
          (else (error (string-append who ": read failed") (fx- -2 n)))))
      (if (not (fx= (%fxatom-load-acq closed) 0))
          (fx- pos start)
          (error (string-append who ": read failed") (fx- -2 rc)))))

;; Frame-minimal no-timeout stream read-exact loop (0 ___OFD).
(define (%io-stream-read-exact-notimeout! sched fd closed u8 start e who)
  (let lp ((pos start))
    (if (fx>= pos e)
        (fx- pos start)
        (let ((rc (if (fx< (fx- e pos) 100000000)
                      (macro-if-c-compiled
                       (##c-code "___RESULT = fiber_stream_read_exact_nb_c(___ARG1, ___INT(___ARG2), ___ARG3, ___INT(___ARG4), ___INT(___ARG5), ___ARG6);"
                                 (%sched-io sched) fd u8 pos e closed)
                       (if (not (fx= (%fxatom-load-acq closed) 0)) 0 -1))
                      (if (not (fx= (%fxatom-load-acq closed) 0)) 0 -1))))
          (cond
            ((fx>= rc 200000000) (fiber-yield) (fx- (fx+ pos (fx- rc 200000000)) start))
            ((and (fx>= rc 0) (fx< rc 100000000)) (fx- (fx+ pos rc) start))
            ((fx>= rc 100000000) (lp (fx+ pos (fx- rc 100000000))))
            ((fx<= rc -1000000)
             (if (%io-wait-fd-edge-fast! (fxarithmetic-shift-left fd 1) (fx- (fx- -1000000 rc) 1) closed)
                 (lp pos)
                 (fx- pos start)))
            (else (%io-stream-read-exact-notimeout-slow! sched fd closed u8 start pos e who rc)))))))

(define (%io-stream-read-exact-timed! sched fd closed u8 start e timeout-secs timeout-val who)
  (let lp ((pos start) (ior (%sched-io sched)) (deadline #f))
    (if (fx>= pos e)
        (fx- pos start)
        (let ((rc (if (fx< (fx- e pos) 100000000)
                      (macro-if-c-compiled
                       (##c-code "___RESULT = fiber_stream_read_exact_nb_c(___ARG1, ___INT(___ARG2), ___ARG3, ___INT(___ARG4), ___INT(___ARG5), ___ARG6);"
                                 ior fd u8 pos e closed)
                       (if (not (fx= (%fxatom-load-acq closed) 0)) 0 -1))
                      (if (not (fx= (%fxatom-load-acq closed) 0)) 0 -1))))
          (cond
            ((fx>= rc 200000000) (fiber-yield) (fx- (fx+ pos (fx- rc 200000000)) start))
            ((and (fx>= rc 0) (fx< rc 100000000)) (fx- (fx+ pos rc) start))
            ((fx>= rc 100000000) (lp (fx+ pos (fx- rc 100000000)) ior deadline))
            ((fx<= rc -1000000)
             (let ((dl (if deadline deadline (%timer-deadline-us timeout-secs))))
               (if (%io-wait-fd-edge! sched fd #f (fx- (fx- -1000000 rc) 1) dl closed)
                   (lp pos (if ior ior (%sched-io sched)) dl)
                   (if (not (fx= (%fxatom-load-acq closed) 0)) (fx- pos start) timeout-val))))
            ((fx= rc -1)
             (let* ((dl (if deadline deadline (%timer-deadline-us timeout-secs)))
                    (ctx (%current-wctx))
                    (ior1 (if ior ior (%sched-io sched)))
                    (pvec (if ior1 (%ior-ptr-vec ior1) #f))
                    (n (%io-c-fd-read-exact-gen-nb pvec fd u8 pos e ctx)))
               (cond
                 ((fx> n 0) (lp (fx+ pos n) ior1 dl))
                 ((fx= n 0) (fx- pos start))
                 ((fx= n -1)
                  (let ((seen-gen (%wctx-picked-n ctx)))
                    (%wctx-picked-n-set! ctx #f)
                    (if (%io-wait-fd-edge! sched fd #f seen-gen dl closed)
                        (lp pos (if ior1 ior1 (%sched-io sched)) dl)
                        (if (not (fx= (%fxatom-load-acq closed) 0)) (fx- pos start) timeout-val))))
                 (else
                  (if (not (fx= (%fxatom-load-acq closed) 0)) (fx- pos start) (error (string-append who ": read failed") (fx- -2 n)))))))
            (else
             (if (not (fx= (%fxatom-load-acq closed) 0)) (fx- pos start) (error (string-append who ": read failed") (fx- -2 rc)))))))))

(define (%io-stream-read-exact! sched fd closed u8 start end timeout-secs timeout-val who)
  (if (not (u8vector? u8))
      (error (string-append who ": expected u8vector") u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error (string-append who ": invalid slice bounds") start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error (string-append who ": expected non-negative real timeout or #f") timeout-secs))
    (cond
      ((fx= start e) 0)
      ((not timeout-secs)
       (%io-stream-read-exact-notimeout! sched fd closed u8 start e who))
      (else
       (%io-stream-read-exact-timed! sched fd closed u8 start e timeout-secs timeout-val who)))))

(define (%io-stream-write-all-notimeout-slow! sched fd closed u8 start pos e who stream rc)
  (cond
    ((fx= rc -999999) (error (string-append who ": stream is closed") stream))
    ((fx= rc 0) (error (string-append who ": short zero write") stream))
    ((fx= rc -1)
     (let* ((ctx (%current-wctx))
            (ior1 (%sched-io sched))
            (pvec (if ior1 (%ior-ptr-vec ior1) #f))
            (n (%io-c-fd-write-all-gen-nb pvec fd u8 pos e ctx)))
       (cond
         ((fx> n 0)
          (%io-stream-write-all-notimeout! sched fd closed u8 (fx+ pos n) e who stream)
          (fx- e start))
         ((fx= n -1)
          (let ((seen-gen (%wctx-picked-n ctx)))
            (%wctx-picked-n-set! ctx #f)
            (if (%io-wait-fd-edge-fast! (fxior (fxarithmetic-shift-left fd 1) 1) seen-gen closed)
                (begin
                  (%io-stream-write-all-notimeout! sched fd closed u8 pos e who stream)
                  (fx- e start))
                (error (string-append who ": stream is closed") stream))))
         ((fx= n 0) (error (string-append who ": short zero write") stream))
         (else (error (string-append who ": write failed") (fx- -2 n))))))
    (else (error (string-append who ": write failed") (fx- -2 rc)))))

;; Frame-minimal no-timeout stream write-all loop (0 ___OFD).
(define (%io-stream-write-all-notimeout! sched fd closed u8 start e who stream)
  (let lp ((pos start))
    (if (fx>= pos e)
        (fx- e start)
        (let ((rc (if (fx< (fx- e pos) 100000000)
                      (macro-if-c-compiled
                       (##c-code "___RESULT = fiber_stream_write_all_nb_c(___ARG1, ___INT(___ARG2), ___ARG3, ___INT(___ARG4), ___INT(___ARG5), ___ARG6);"
                                 (%sched-io sched) fd u8 pos e closed)
                       (if (not (fx= (%fxatom-load-acq closed) 0)) -999999 -1))
                      (if (not (fx= (%fxatom-load-acq closed) 0)) -999999 -1))))
          (cond
            ((fx>= rc 200000000) (fiber-yield) (fx- e start))
            ((and (fx> rc 0) (fx< rc 100000000)) (fx- e start))
            ((fx>= rc 100000000) (lp (fx+ pos (fx- rc 100000000))))
            ((fx<= rc -1000000)
             (if (%io-wait-fd-edge-fast! (fxior (fxarithmetic-shift-left fd 1) 1) (fx- (fx- -1000000 rc) 1) closed)
                 (lp pos)
                 (%io-stream-write-all-notimeout-slow! sched fd closed u8 start pos e who stream -999999)))
            (else (%io-stream-write-all-notimeout-slow! sched fd closed u8 start pos e who stream rc)))))))

(define (%io-stream-write-all-timed! sched fd closed u8 start e timeout-secs timeout-val who stream)
  (let lp ((pos start) (ior (%sched-io sched)) (deadline #f))
    (if (fx>= pos e)
        (fx- e start)
        (let ((rc (if (fx< (fx- e pos) 100000000)
                      (macro-if-c-compiled
                       (##c-code "___RESULT = fiber_stream_write_all_nb_c(___ARG1, ___INT(___ARG2), ___ARG3, ___INT(___ARG4), ___INT(___ARG5), ___ARG6);"
                                 ior fd u8 pos e closed)
                       (if (not (fx= (%fxatom-load-acq closed) 0)) -999999 -1))
                      (if (not (fx= (%fxatom-load-acq closed) 0)) -999999 -1))))
          (cond
            ((fx>= rc 200000000) (fiber-yield) (fx- e start))
            ((and (fx> rc 0) (fx< rc 100000000)) (fx- e start))
            ((fx>= rc 100000000) (lp (fx+ pos (fx- rc 100000000)) ior deadline))
            ((fx= rc -999999) (error (string-append who ": stream is closed") stream))
            ((fx= rc 0) (error (string-append who ": short zero write") stream))
            ((fx<= rc -1000000)
             (let ((dl (if deadline deadline (%timer-deadline-us timeout-secs))))
               (if (%io-wait-fd-edge! sched fd #t (fx- (fx- -1000000 rc) 1) dl closed)
                   (lp pos (if ior ior (%sched-io sched)) dl)
                   timeout-val)))
            ((fx= rc -1)
             (let* ((dl (if deadline deadline (%timer-deadline-us timeout-secs)))
                    (ctx (%current-wctx))
                    (ior1 (if ior ior (%sched-io sched)))
                    (pvec (if ior1 (%ior-ptr-vec ior1) #f))
                    (n (%io-c-fd-write-all-gen-nb pvec fd u8 pos e ctx)))
               (cond
                 ((fx> n 0) (lp (fx+ pos n) ior1 dl))
                 ((fx= n -1)
                  (let ((seen-gen (%wctx-picked-n ctx)))
                    (%wctx-picked-n-set! ctx #f)
                    (if (%io-wait-fd-edge! sched fd #t seen-gen dl closed)
                        (lp pos (if ior1 ior1 (%sched-io sched)) dl)
                        timeout-val)))
                 ((fx= n 0) (error (string-append who ": short zero write") stream))
                 (else (error (string-append who ": write failed") (fx- -2 n))))))
            (else (error (string-append who ": write failed") (fx- -2 rc))))))))

(define (%io-stream-write-all! sched fd closed u8 start end timeout-secs timeout-val who stream)
  (if (not (u8vector? u8))
      (error (string-append who ": expected u8vector") u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error (string-append who ": invalid slice bounds") start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error (string-append who ": expected non-negative real timeout or #f") timeout-secs))
    (cond
      ((fx= start e) 0)
      ((not timeout-secs)
       (%io-stream-write-all-notimeout! sched fd closed u8 start e who stream))
      (else
       (%io-stream-write-all-timed! sched fd closed u8 start e timeout-secs timeout-val who stream)))))

;; Helper normalizing a list or vector of u8vectors for POSIX readv/writev.
(define (%io-normalize-u8vecs who bufs)
  (let ((vec (cond
               ((vector? bufs) bufs)
               ((list? bufs) (list->vector bufs))
               (else (error (string-append who ": expected vector or list of u8vectors") bufs)))))
    (let ((n (vector-length vec)))
      (let lp ((i 0))
        (if (fx< i n)
            (if (u8vector? (vector-ref vec i))
                (lp (fx+ i 1))
                (error (string-append who ": expected u8vector element") (vector-ref vec i))))))
    vec))

;; Advance (idx, off) cursor across `vec` of u8vectors by `n` bytes.
(define (%io-iov-advance vec nvec idx off delta)
  (let lp ((i idx) (o off) (rem delta))
    (if (or (fx<= rem 0) (fx>= i nvec))
        (values i o)
        (let ((avail (fx- (u8vector-length (vector-ref vec i)) o)))
          (if (fx< rem avail)
              (values i (fx+ o rem))
              (lp (fx+ i 1) 0 (fx- rem avail)))))))

;; Zero-OFD, zero-closure no-timeout scatter readv park loop using lazily
;; allocated 6-slot `vctx` `#(sched fd closed vec nvec who)` and 3-arg
;; `%io-wait-fd-edge-fast!`. Entered only after the first EAGAIN.
(define (%io-stream-readv-notimeout! vctx idx0 off0 tot0 seen0)
  (let lp ((idx idx0) (off off0) (tot tot0) (first-seen seen0))
    (if (and first-seen
             (not (%io-wait-fd-edge-fast!
                   (fxarithmetic-shift-left (##vector-ref vctx 1) 1)
                   first-seen
                   (##vector-ref vctx 2))))
        tot
        (let ((nvec (##vector-ref vctx 4)))
          (if (fx>= idx nvec)
              tot
              (let* ((vec (##vector-ref vctx 3))
                     (u (##vector-ref vec idx)))
                (if (fx>= off (u8vector-length u))
                    (lp (fx+ idx 1) 0 tot #f)
                    (let ((closed (##vector-ref vctx 2)))
                      (if (not (fx= (%fxatom-load-acq closed) 0))
                          tot
                          (let* ((fd (##vector-ref vctx 1))
                                 (seen-gen (%io-peek-gen-acq (##vector-ref vctx 0) fd #f))
                                 (rem-v (fx- nvec idx))
                                 (cnt (if (fx< rem-v 64) rem-v 64))
                                 (n (%io-c-fd-readv-nb fd vec idx cnt off)))
                            (cond
                              ((fx> n 0)
                               (let adv ((i idx) (o off) (rem n))
                                 (if (or (fx<= rem 0) (fx>= i nvec))
                                     (lp i o (fx+ tot n) #f)
                                     (let ((avail (fx- (u8vector-length (##vector-ref vec i)) o)))
                                       (if (fx< rem avail)
                                           (lp i (fx+ o rem) (fx+ tot n) #f)
                                           (adv (fx+ i 1) 0 (fx- rem avail)))))))
                              ((fx= n 0) tot)
                              ((fx= n -1)
                               (lp idx off tot seen-gen))
                              ((not (fx= (%fxatom-load-acq closed) 0)) tot)
                              (else (error (string-append (##vector-ref vctx 5) ": readv failed") (fx- -2 n))))))))))))))

(define (%io-stream-readv-timed! sched fd closed vec nvec deadline timeout-val who)
  (let lp ((idx 0) (off 0) (tot 0))
    (if (fx>= idx nvec)
        tot
        (let ((u (vector-ref vec idx)))
          (if (fx>= off (u8vector-length u))
              (lp (fx+ idx 1) 0 tot)
              (if (not (fx= (%fxatom-load-acq closed) 0))
                  tot
                  (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
                         (cnt (min 64 (fx- nvec idx)))
                         (n (%io-c-fd-readv-nb fd vec idx cnt off)))
                    (cond
                      ((fx> n 0)
                       (call-with-values
                        (lambda () (%io-iov-advance vec nvec idx off n))
                        (lambda (ni no) (lp ni no (fx+ tot n)))))
                      ((fx= n 0) tot)
                      ((fx= n -1)
                       (if (%io-wait-fd-edge! sched fd #f seen-gen deadline closed)
                           (lp idx off tot)
                           (if (or (fx> tot 0) (not (fx= (%fxatom-load-acq closed) 0)))
                               tot
                               timeout-val)))
                      (else
                       (if (not (fx= (%fxatom-load-acq closed) 0))
                           tot
                           (error (string-append who ": readv failed") (fx- -2 n))))))))))))

(define (%io-stream-readv! sched fd closed bufs timeout-secs timeout-val who)
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error (string-append who ": expected non-negative real timeout or #f") timeout-secs))
  (let* ((vec (%io-normalize-u8vecs who bufs))
         (nvec (vector-length vec)))
    (cond
      ((fx= nvec 0) 0)
      ((not (fx= (%fxatom-load-acq closed) 0)) 0)
      ((not timeout-secs)
       ;; Zero-allocation fast non-blocking loop; lazily allocates `vctx` only on EAGAIN.
       (let fast ((idx 0) (off 0) (tot 0))
         (if (fx>= idx nvec)
             tot
             (let ((u (##vector-ref vec idx)))
               (if (fx>= off (u8vector-length u))
                   (fast (fx+ idx 1) 0 tot)
                   (if (not (fx= (%fxatom-load-acq closed) 0))
                       tot
                       (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
                              (rem-v (fx- nvec idx))
                              (cnt (if (fx< rem-v 64) rem-v 64))
                              (n (%io-c-fd-readv-nb fd vec idx cnt off)))
                         (cond
                           ((fx> n 0)
                            (let adv ((i idx) (o off) (rem n))
                              (if (or (fx<= rem 0) (fx>= i nvec))
                                  (fast i o (fx+ tot n))
                                  (let ((avail (fx- (u8vector-length (##vector-ref vec i)) o)))
                                    (if (fx< rem avail)
                                        (fast i (fx+ o rem) (fx+ tot n))
                                        (adv (fx+ i 1) 0 (fx- rem avail)))))))
                           ((fx= n 0) tot)
                           ((fx= n -1)
                            (%io-stream-readv-notimeout! (vector sched fd closed vec nvec who) idx off tot seen-gen))
                           ((not (fx= (%fxatom-load-acq closed) 0)) tot)
                           (else (error (string-append who ": readv failed") (fx- -2 n)))))))))))
      (else
       (%io-stream-readv-timed! sched fd closed vec nvec (%timer-deadline-us timeout-secs) timeout-val who)))))

;; Zero-OFD, zero-closure no-timeout gather writev park loop using lazily
;; allocated 7-slot `vctx` `#(sched fd closed vec nvec who stream)` and 3-arg
;; `%io-wait-fd-edge-fast!`. Entered only after the first EAGAIN.
(define (%io-stream-writev-notimeout! vctx idx0 off0 tot0 seen0)
  (let lp ((idx idx0) (off off0) (tot tot0) (first-seen seen0))
    (if (and first-seen
             (not (%io-wait-fd-edge-fast!
                   (fxior (fxarithmetic-shift-left (##vector-ref vctx 1) 1) 1)
                   first-seen
                   (##vector-ref vctx 2))))
        (error (string-append (##vector-ref vctx 5) ": stream is closed") (##vector-ref vctx 6))
        (let ((nvec (##vector-ref vctx 4)))
          (if (fx>= idx nvec)
              tot
              (let* ((vec (##vector-ref vctx 3))
                     (u (##vector-ref vec idx)))
                (if (fx>= off (u8vector-length u))
                    (lp (fx+ idx 1) 0 tot #f)
                    (let ((closed (##vector-ref vctx 2)))
                      (if (not (fx= (%fxatom-load-acq closed) 0))
                          (error (string-append (##vector-ref vctx 5) ": stream is closed") (##vector-ref vctx 6))
                          (let* ((fd (##vector-ref vctx 1))
                                 (seen-gen (%io-peek-gen-acq (##vector-ref vctx 0) fd #t))
                                 (rem-v (fx- nvec idx))
                                 (cnt (if (fx< rem-v 64) rem-v 64))
                                 (n (%io-c-fd-writev-nb fd vec idx cnt off)))
                            (cond
                              ((fx> n 0)
                               (let adv ((i idx) (o off) (rem n))
                                 (if (or (fx<= rem 0) (fx>= i nvec))
                                     (lp i o (fx+ tot n) #f)
                                     (let ((avail (fx- (u8vector-length (##vector-ref vec i)) o)))
                                       (if (fx< rem avail)
                                           (lp i (fx+ o rem) (fx+ tot n) #f)
                                           (adv (fx+ i 1) 0 (fx- rem avail)))))))
                              ((fx= n -1)
                               (lp idx off tot seen-gen))
                              ((fx= n 0)
                               (error (string-append (##vector-ref vctx 5) ": short zero writev") (##vector-ref vctx 6)))
                              (else
                               (error (string-append (##vector-ref vctx 5) ": writev failed") (fx- -2 n))))))))))))))

(define (%io-stream-writev-timed! sched fd closed vec nvec deadline timeout-val who stream)
  (let lp ((idx 0) (off 0) (tot 0))
    (if (fx>= idx nvec)
        tot
        (let ((u (vector-ref vec idx)))
          (if (fx>= off (u8vector-length u))
              (lp (fx+ idx 1) 0 tot)
              (if (not (fx= (%fxatom-load-acq closed) 0))
                  (error (string-append who ": stream is closed") stream)
                  (let* ((seen-gen (%io-peek-gen-acq sched fd #t))
                         (cnt (min 64 (fx- nvec idx)))
                         (n (%io-c-fd-writev-nb fd vec idx cnt off)))
                    (cond
                      ((fx> n 0)
                       (call-with-values
                        (lambda () (%io-iov-advance vec nvec idx off n))
                        (lambda (ni no) (lp ni no (fx+ tot n)))))
                      ((fx= n -1)
                       (if (%io-wait-fd-edge! sched fd #t seen-gen deadline closed)
                           (lp idx off tot)
                           timeout-val))
                      ((fx= n 0)
                       (error (string-append who ": short zero writev") stream))
                      (else
                       (error (string-append who ": writev failed") (fx- -2 n)))))))))))

(define (%io-stream-writev! sched fd closed bufs timeout-secs timeout-val who stream)
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error (string-append who ": expected non-negative real timeout or #f") timeout-secs))
  (let* ((vec (%io-normalize-u8vecs who bufs))
         (nvec (vector-length vec)))
    (cond
      ((fx= nvec 0) 0)
      ((not (fx= (%fxatom-load-acq closed) 0))
       (error (string-append who ": stream is closed") stream))
      ((not timeout-secs)
       ;; Zero-allocation fast non-blocking loop; lazily allocates `vctx` only on EAGAIN.
       (let fast ((idx 0) (off 0) (tot 0))
         (if (fx>= idx nvec)
             tot
             (let ((u (##vector-ref vec idx)))
               (if (fx>= off (u8vector-length u))
                   (fast (fx+ idx 1) 0 tot)
                   (if (not (fx= (%fxatom-load-acq closed) 0))
                       (error (string-append who ": stream is closed") stream)
                       (let* ((seen-gen (%io-peek-gen-acq sched fd #t))
                              (rem-v (fx- nvec idx))
                              (cnt (if (fx< rem-v 64) rem-v 64))
                              (n (%io-c-fd-writev-nb fd vec idx cnt off)))
                         (cond
                           ((fx> n 0)
                            (let adv ((i idx) (o off) (rem n))
                              (if (or (fx<= rem 0) (fx>= i nvec))
                                  (fast i o (fx+ tot n))
                                  (let ((avail (fx- (u8vector-length (##vector-ref vec i)) o)))
                                    (if (fx< rem avail)
                                        (fast i (fx+ o rem) (fx+ tot n))
                                        (adv (fx+ i 1) 0 (fx- rem avail)))))))
                           ((fx= n -1)
                            (%io-stream-writev-notimeout! (vector sched fd closed vec nvec who stream) idx off tot seen-gen))
                           ((fx= n 0)
                            (error (string-append who ": short zero writev") stream))
                           (else
                            (error (string-append who ": writev failed") (fx- -2 n)))))))))))
      (else
       (%io-stream-writev-timed! sched fd closed vec nvec (%timer-deadline-us timeout-secs) timeout-val who stream)))))

;; Zero-dup Refcounted Full-Duplex Split Halves (`fiber-stream-reader` / `fiber-stream-writer`)
;; Shared across TCP and Unix Domain Streams:
;;   - Each half has a single-winner CAS close flag (`half-closed`: 0 -> 1).
;;   - Closing a half performs stripe-locked `shutdown(SHUT_RD / SHUT_WR)` strictly
;;     BEFORE `fetch_sub_seq(refs, 1)` so the sibling half remains active and no
;;     stale shutdown can ever touch an OS-recycled FD.
;;   - Only the last surviving half (`prev == 1`) performs single-winner CAS
;;     `fd-closed: 0 -> 1` and closes the underlying OS FD once.

(define-type fiber-stream-reader
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000039
  constructor: %make-fiber-stream-reader
  predicate: fiber-stream-reader?
  (fd          %fstrr-fd)
  (sched       %fstrr-sched)
  (fd-closed   %fstrr-fd-closed)   ;; shared fxatom with writer & parent stream
  (half-closed %fstrr-half-closed) ;; fxatom: 0=OPEN, 1=CLOSED
  (refs        %fstrr-refs))       ;; shared fxatom: 2 -> 1 -> 0

(define-type fiber-stream-writer
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000003A
  constructor: %make-fiber-stream-writer
  predicate: fiber-stream-writer?
  (fd          %fstrw-fd)
  (sched       %fstrw-sched)
  (fd-closed   %fstrw-fd-closed)   ;; shared fxatom with reader & parent stream
  (half-closed %fstrw-half-closed) ;; fxatom: 0=OPEN, 1=CLOSED
  (refs        %fstrw-refs))       ;; shared fxatom: 2 -> 1 -> 0

(define (%io-split-stream sched fd fd-closed who stream)
  (if (not (fx= (%fxatom-load-acq fd-closed) 0))
      (error (string-append who ": stream is closed") stream))
  (let ((refs (%make-fxatom 2)))
    (values (%make-fiber-stream-reader fd sched fd-closed (%make-fxatom 0) refs)
            (%make-fiber-stream-writer fd sched fd-closed (%make-fxatom 0) refs))))

(define (fiber-stream-reader-closed? rd)
  (if (not (fiber-stream-reader? rd))
      (error "fiber-stream-reader-closed?: expected fiber-stream-reader" rd))
  (or (not (fx= (%fxatom-load-acq (%fstrr-half-closed rd)) 0))
      (not (fx= (%fxatom-load-acq (%fstrr-fd-closed rd)) 0))))

(define (fiber-stream-reader-close! rd)
  (if (not (fiber-stream-reader? rd))
      (error "fiber-stream-reader-close!: expected fiber-stream-reader" rd))
  (if (fx= (%fxatom-cas-seq! (%fstrr-half-closed rd) 0 1) 0)
      (let ((sched (%fstrr-sched rd))
            (fd (%fstrr-fd rd))
            (fd-closed (%fstrr-fd-closed rd)))
        (%io-shutdown-fd! sched fd fd-closed 1 "fiber-stream-reader-close!")
        (if (fx= (%fxatom-sub-seq! (%fstrr-refs rd) 1) 1)
            (if (fx= (%fxatom-cas-seq! fd-closed 0 1) 0)
                (%io-close-fd! sched fd)))))
  #!void)

(define (%fstrr-try-read-chunk! rd empty)
  (if (not (fx= (%fxatom-load-acq (%fstrr-fd-closed rd)) 0))
      #!eof
      (%io-stream-try-read-chunk! (%fstrr-fd rd) (%fstrr-half-closed rd) "fiber-stream-read!" empty)))

(define (fiber-stream-read! rd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-stream-reader? rd))
      (error "fiber-stream-read!: expected fiber-stream-reader" rd))
  (if (not (fx= (%fxatom-load-acq (%fstrr-fd-closed rd)) 0))
      0
      (%io-stream-read! (%fstrr-sched rd) (%fstrr-fd rd) (%fstrr-half-closed rd)
                        u8 start end timeout-secs timeout-val "fiber-stream-read!")))

(define (fiber-stream-read-exact! rd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-stream-reader? rd))
      (error "fiber-stream-read-exact!: expected fiber-stream-reader" rd))
  (if (not (fx= (%fxatom-load-acq (%fstrr-fd-closed rd)) 0))
      0
      (%io-stream-read-exact! (%fstrr-sched rd) (%fstrr-fd rd) (%fstrr-half-closed rd)
                              u8 start end timeout-secs timeout-val "fiber-stream-read-exact!")))

(define (fiber-stream-readv! rd bufs #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-stream-reader? rd))
      (error "fiber-stream-readv!: expected fiber-stream-reader" rd))
  (if (not (fx= (%fxatom-load-acq (%fstrr-fd-closed rd)) 0))
      0
      (%io-stream-readv! (%fstrr-sched rd) (%fstrr-fd rd) (%fstrr-half-closed rd)
                         bufs timeout-secs timeout-val "fiber-stream-readv!")))

(define (with-fiber-stream-reader rd proc)
  (if (not (fiber-stream-reader? rd))
      (error "with-fiber-stream-reader: expected fiber-stream-reader" rd))
  (if (not (procedure? proc))
      (error "with-fiber-stream-reader: expected procedure" proc))
  (with-finally
   (lambda () (proc rd))
   (lambda () (fiber-stream-reader-close! rd))))

(define (fiber-stream-writer-closed? wr)
  (if (not (fiber-stream-writer? wr))
      (error "fiber-stream-writer-closed?: expected fiber-stream-writer" wr))
  (or (not (fx= (%fxatom-load-acq (%fstrw-half-closed wr)) 0))
      (not (fx= (%fxatom-load-acq (%fstrw-fd-closed wr)) 0))))

(define (fiber-stream-writer-shutdown! wr)
  (if (not (fiber-stream-writer? wr))
      (error "fiber-stream-writer-shutdown!: expected fiber-stream-writer" wr))
  (%io-shutdown-fd! (%fstrw-sched wr) (%fstrw-fd wr) (%fstrw-fd-closed wr) 2 "fiber-stream-writer-shutdown!"))

(define (fiber-stream-writer-close! wr)
  (if (not (fiber-stream-writer? wr))
      (error "fiber-stream-writer-close!: expected fiber-stream-writer" wr))
  (if (fx= (%fxatom-cas-seq! (%fstrw-half-closed wr) 0 1) 0)
      (let ((sched (%fstrw-sched wr))
            (fd (%fstrw-fd wr))
            (fd-closed (%fstrw-fd-closed wr)))
        (%io-shutdown-fd! sched fd fd-closed 2 "fiber-stream-writer-close!")
        (if (fx= (%fxatom-sub-seq! (%fstrw-refs wr) 1) 1)
            (if (fx= (%fxatom-cas-seq! fd-closed 0 1) 0)
                (%io-close-fd! sched fd)))))
  #!void)

(define (fiber-stream-write! wr u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-stream-writer? wr))
      (error "fiber-stream-write!: expected fiber-stream-writer" wr))
  (if (not (fx= (%fxatom-load-acq (%fstrw-fd-closed wr)) 0))
      (error "fiber-stream-write!: stream is closed" wr))
  (%io-stream-write! (%fstrw-sched wr) (%fstrw-fd wr) (%fstrw-half-closed wr)
                     u8 start end timeout-secs timeout-val "fiber-stream-write!" wr))

(define (fiber-stream-write-all! wr u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-stream-writer? wr))
      (error "fiber-stream-write-all!: expected fiber-stream-writer" wr))
  (if (not (fx= (%fxatom-load-acq (%fstrw-fd-closed wr)) 0))
      (error "fiber-stream-write-all!: stream is closed" wr))
  (%io-stream-write-all! (%fstrw-sched wr) (%fstrw-fd wr) (%fstrw-half-closed wr)
                         u8 start end timeout-secs timeout-val "fiber-stream-write-all!" wr))

(define (fiber-stream-writev! wr bufs #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-stream-writer? wr))
      (error "fiber-stream-writev!: expected fiber-stream-writer" wr))
  (if (not (fx= (%fxatom-load-acq (%fstrw-fd-closed wr)) 0))
      (error "fiber-stream-writev!: stream is closed" wr))
  (%io-stream-writev! (%fstrw-sched wr) (%fstrw-fd wr) (%fstrw-half-closed wr)
                      bufs timeout-secs timeout-val "fiber-stream-writev!" wr))

(define (with-fiber-stream-writer wr proc)
  (if (not (fiber-stream-writer? wr))
      (error "with-fiber-stream-writer: expected fiber-stream-writer" wr))
  (if (not (procedure? proc))
      (error "with-fiber-stream-writer: expected procedure" proc))
  (with-finally
   (lambda () (proc wr))
   (lambda () (fiber-stream-writer-close! wr))))

;;;============================================================================
