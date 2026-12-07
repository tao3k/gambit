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
      (else
       (let* ((ior0 (%sched-io sched))
              (first (macro-if-c-compiled
                      (##c-code
                       "if (___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG6, ___tVECTOR)), 1)) != 0) {
                          ___RESULT = ___FIX(0);
                        } else {
                          int ___fd = ___INT(___ARG2);
                          int ___seen = -1, ___ready = 1;
                          fiber_io_fd_state_t *___st = NULL;
                          if (___ARG1 != ___FAL) {
                            ___SCMOBJ ___pv = ___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                            fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___pv, ___tU64VECTOR)))[0];
                            ___st = fiber_io_fd_state_get(___r, ___fd, 0);
                            if (___st) ___ready = fiber_io_st_peek_ready_acq(___st, 0, &___seen);
                          }
                          if (!___ready) {
                            ___RESULT = (___seen >= -1 && ___seen < 100000000) ? ___FIX(-1000000 - (___seen + 1)) : ___FIX(-1);
                          } else {
                            ___U8 *___buf = ___CAST(___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR)) + ___INT(___ARG4);
                            size_t ___len = (size_t)(___INT(___ARG5) - ___INT(___ARG4));
                            ssize_t ___n;
                            do { ___n = read(___fd, ___buf, ___len); } while (___n < 0 && errno == EINTR);
                            if (___n > 0) {
                              if (___st && ___seen >= 0) fiber_io_st_consume_read(___st, ___seen, ___n, ___len);
                              ___RESULT = ___FIX((int)___n);
                            } else if (___n == 0) {
                              ___RESULT = ___FIX(0);
                            } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
                              if (___st && ___seen >= 0) fiber_io_st_clear_ready_at(___st, 0, ___seen);
                              ___RESULT = (___seen >= -1 && ___seen < 100000000) ? ___FIX(-1000000 - (___seen + 1)) : ___FIX(-1);
                            } else ___RESULT = ___FIX(-2 - errno);
                          }
                        }"
                       ior0 fd u8 start e closed)
                      (if (not (fx= (%fxatom-load-acq closed) 0)) 0 -1))))
         (cond
           ((fx>= first 0) first)
           ((and (fx< first -1) (fx> first -1000000))
            (if (not (fx= (%fxatom-load-acq closed) 0))
                0
                (error (string-append who ": read failed") (fx- -2 first))))
           (else
            (let ((deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f)))
              (if (and (fx<= first -1000000)
                       (not (%io-wait-fd-edge! sched fd #f (fx- (fx- -1000000 first) 1) deadline closed)))
                  (if (not (fx= (%fxatom-load-acq closed) 0)) 0 timeout-val)
                  (let* ((ctx0 (%current-wctx))
                         (ior1 (if ior0 ior0 (%sched-io sched))))
                    (let lp ((cur-ctx ctx0) (pvec (if ior1 (%ior-ptr-vec ior1) #f)))
                      (if (not (fx= (%fxatom-load-acq closed) 0))
                          0
                          (let ((n (macro-if-c-compiled
                                    (##c-code
                                     "int ___fd = ___INT(___ARG2);
                                      int ___seen = -1, ___ready = 1;
                                      fiber_io_fd_state_t *___st = NULL;
                                      if (___ARG1 != ___FAL) {
                                        fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
                                        ___st = fiber_io_fd_state_get(___r, ___fd, 0);
                                        if (___st) ___ready = fiber_io_st_peek_ready_acq(___st, 0, &___seen);
                                      }
                                      if (!___ready) {
                                        ___WORD *___cf = ___BODY_AS(___ARG6, ___tSTRUCTURE);
                                        if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                                          ___GC_WRITE_BARRIER(___ps, ___ARG6, &___cf[16], ___FIX(___seen));
                                        }
                                        ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
                                        ___RESULT = ___FIX(-1);
                                      } else {
                                        ___U8 *___buf = ___CAST(___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR)) + ___INT(___ARG4);
                                        size_t ___len = (size_t)(___INT(___ARG5) - ___INT(___ARG4));
                                        ssize_t ___n;
                                        do { ___n = read(___fd, ___buf, ___len); } while (___n < 0 && errno == EINTR);
                                        if (___n > 0) {
                                          if (___st && ___seen >= 0) fiber_io_st_consume_read(___st, ___seen, ___n, ___len);
                                          ___RESULT = ___FIX((int)___n);
                                        } else if (___n == 0) {
                                          ___RESULT = ___FIX(0);
                                        } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
                                          if (___st && ___seen >= 0) fiber_io_st_clear_ready_at(___st, 0, ___seen);
                                          ___WORD *___cf = ___BODY_AS(___ARG6, ___tSTRUCTURE);
                                          if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                                            ___GC_WRITE_BARRIER(___ps, ___ARG6, &___cf[16], ___FIX(___seen));
                                          }
                                          ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
                                          ___RESULT = ___FIX(-1);
                                        } else {
                                          ___RESULT = ___FIX(-2 - errno);
                                        }
                                      }"
                                     pvec fd u8 start e cur-ctx)
                                    (%io-c-fd-read-gen-nb pvec fd u8 start e cur-ctx))))
                            (cond
                              ((fx>= n 0) n)
                              ((fx= n -1)
                               (let ((seen-gen (%wctx-picked-n cur-ctx)))
                                 (%wctx-picked-n-set! cur-ctx #f)
                                 (if (%io-wait-fd-edge! sched fd #f seen-gen deadline closed)
                                     (let* ((nctx (%current-wctx))
                                            (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                                       (lp nctx npvec))
                                     (if (not (fx= (%fxatom-load-acq closed) 0))
                                         0
                                         timeout-val))))
                              (else
                               (if (not (fx= (%fxatom-load-acq closed) 0))
                                   0
                                   (error (string-append who ": read failed") (fx- -2 n))))))))))))))))))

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
      (else
       (let* ((ior0 (%sched-io sched))
              (first (macro-if-c-compiled
                      (##c-code
                       "if (___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG6, ___tVECTOR)), 1)) != 0) {
                          ___RESULT = ___FIX(-999999);
                        } else {
                          int ___fd = ___INT(___ARG2);
                          int ___seen = -1, ___ready = 1;
                          fiber_io_fd_state_t *___st = NULL;
                          if (___ARG1 != ___FAL) {
                            ___SCMOBJ ___pv = ___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                            fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___pv, ___tU64VECTOR)))[0];
                            ___st = fiber_io_fd_state_get(___r, ___fd, 0);
                            if (___st) ___ready = fiber_io_st_peek_ready_acq(___st, 1, &___seen);
                          }
                          if (!___ready) {
                            ___RESULT = (___seen >= -1 && ___seen < 100000000) ? ___FIX(-1000000 - (___seen + 1)) : ___FIX(-1);
                          } else {
                            const ___U8 *___buf = ___CAST(const ___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR)) + ___INT(___ARG4);
                            size_t ___len = (size_t)(___INT(___ARG5) - ___INT(___ARG4));
                            ssize_t ___n = fiber_io_write_raw_nb(___fd, ___buf, ___len);
                            if (___n >= 0) ___RESULT = ___FIX((int)___n);
                            else if (errno == EAGAIN || errno == EWOULDBLOCK) {
                              if (___st && ___seen >= 0) fiber_io_st_clear_ready_at(___st, 1, ___seen);
                              ___RESULT = (___seen >= -1 && ___seen < 100000000) ? ___FIX(-1000000 - (___seen + 1)) : ___FIX(-1);
                            } else ___RESULT = ___FIX(-2 - errno);
                          }
                        }"
                       ior0 fd u8 start e closed)
                      (if (not (fx= (%fxatom-load-acq closed) 0)) -999999 (%io-c-fd-write-nb fd u8 start e)))))
         (cond
           ((fx>= first 0) first)
           ((fx= first -999999)
            (error (string-append who ": stream is closed") stream))
           ((and (fx< first -1) (fx> first -999999))
            (error (string-append who ": write failed") (fx- -2 first)))
           (else
            (let ((deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f)))
              (if (and (fx<= first -1000000)
                       (not (%io-wait-fd-edge! sched fd #t (fx- (fx- -1000000 first) 1) deadline closed)))
                  timeout-val
                  (let* ((ctx0 (%current-wctx))
                         (ior1 (if ior0 ior0 (%sched-io sched))))
                    (let lp ((cur-ctx ctx0) (pvec (if ior1 (%ior-ptr-vec ior1) #f)))
                      (if (not (fx= (%fxatom-load-acq closed) 0))
                          (error (string-append who ": stream is closed") stream)
                          (let ((n (%io-c-fd-write-gen-nb pvec fd u8 start e cur-ctx)))
                            (cond
                              ((fx>= n 0) n)
                              ((fx= n -1)
                               (let ((seen-gen (%wctx-picked-n cur-ctx)))
                                 (%wctx-picked-n-set! cur-ctx #f)
                                 (if (%io-wait-fd-edge! sched fd #t seen-gen deadline closed)
                                     (let* ((nctx (%current-wctx))
                                            (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                                       (lp nctx npvec))
                                     timeout-val)))
                              (else
                               (error (string-append who ": write failed") (fx- -2 n)))))))))))))))))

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
      (else
       (let* ((ior0 (%sched-io sched))
              (first (if (fx< (fx- e start) 100000000)
                         (macro-if-c-compiled
                          (##c-code
                           "if (___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG6, ___tVECTOR)), 1)) != 0) {
                              ___RESULT = ___FIX(0);
                            } else {
                              int ___fd = ___INT(___ARG2);
                              fiber_io_fd_state_t *___st = NULL;
                              if (___ARG1 != ___FAL) {
                                ___SCMOBJ ___pv = ___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                                fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___pv, ___tU64VECTOR)))[0];
                                ___st = fiber_io_fd_state_get(___r, ___fd, 0);
                              }
                              ___U8 *___base = ___CAST(___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR));
                              int ___st0 = ___INT(___ARG4), ___pos = ___st0, ___end = ___INT(___ARG5), ___seen = -1;
                              ___WORD ___rc = 0;
                              while (___pos < ___end) {
                                ___seen = -1;
                                if (___st && !fiber_io_st_peek_ready_acq(___st, 0, &___seen)) {
                                  ___rc = (___pos == ___st0 && ___seen >= -1 && ___seen < 100000000)
                                          ? (-1000000 - (___seen + 1)) : -1;
                                  break;
                                }
                                ssize_t ___n;
                                do { ___n = read(___fd, ___base + ___pos, (size_t)(___end - ___pos)); } while (___n < 0 && errno == EINTR);
                                if (___n > 0) {
                                  if (___st && ___seen >= 0) fiber_io_st_consume_read(___st, ___seen, ___n, (size_t)(___end - ___pos));
                                  ___pos += (int)___n;
                                } else if (___n == 0) {
                                  ___rc = ___pos - ___st0;
                                  break;
                                } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
                                  if (___st && ___seen >= 0) fiber_io_st_clear_ready_at(___st, 0, ___seen);
                                  ___rc = (___pos == ___st0 && ___seen >= -1 && ___seen < 100000000)
                                          ? (-1000000 - (___seen + 1)) : -1;
                                  break;
                                } else {
                                  ___rc = -2 - errno;
                                  break;
                                }
                              }
                              if (___pos >= ___end) ___RESULT = ___FIX(___end - ___st0);
                              else if (___rc == -1 && ___pos > ___st0) ___RESULT = ___FIX(100000000 + (___pos - ___st0));
                              else ___RESULT = ___FIX(___rc);
                            }"
                           ior0 fd u8 start e closed)
                          (if (not (fx= (%fxatom-load-acq closed) 0)) 0 -1))
                         (if (not (fx= (%fxatom-load-acq closed) 0)) 0 -1))))
         (cond
           ((and (fx>= first 0) (fx< first 100000000)) first)
           ((and (fx< first -1) (fx> first -1000000))
            (if (not (fx= (%fxatom-load-acq closed) 0))
                0
                (error (string-append who ": read failed") (fx- -2 first))))
           (else
            (let ((deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f)))
              (if (and (fx<= first -1000000)
                       (not (%io-wait-fd-edge! sched fd #f (fx- (fx- -1000000 first) 1) deadline closed)))
                  (if (not (fx= (%fxatom-load-acq closed) 0)) 0 timeout-val)
                  (let* ((start2 (if (fx>= first 100000000) (fx+ start (fx- first 100000000)) start))
                         (ctx0 (%current-wctx))
                         (ior1 (if ior0 ior0 (%sched-io sched))))
                    (let lp ((pos start2) (cur-ctx ctx0) (pvec (if ior1 (%ior-ptr-vec ior1) #f)))
           (if (fx>= pos e)
               (fx- pos start)
               (if (not (fx= (%fxatom-load-acq closed) 0))
                   (fx- pos start)
                   (macro-if-c-compiled
                    (let ((rc (##c-code
                               "int ___fd = ___INT(___ARG2);
                                fiber_io_fd_state_t *___st = NULL;
                                if (___ARG1 != ___FAL) {
                                  fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
                                  ___st = fiber_io_fd_state_get(___r, ___fd, 0);
                                }
                                ___U8 *___base = ___CAST(___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR));
                                int ___pos = ___INT(___ARG4), ___end = ___INT(___ARG5), ___rc = 0, ___seen = -1;
                                while (___pos < ___end) {
                                  ___seen = -1;
                                  if (___st && !fiber_io_st_peek_ready_acq(___st, 0, &___seen)) { ___rc = ___pos + 1; break; }
                                  ssize_t ___n;
                                  do { ___n = read(___fd, ___base + ___pos, (size_t)(___end - ___pos)); } while (___n < 0 && errno == EINTR);
                                  if (___n > 0) {
                                    if (___st && ___seen >= 0) fiber_io_st_consume_read(___st, ___seen, ___n, (size_t)(___end - ___pos));
                                    ___pos += (int)___n;
                                  }
                                  else if (___n == 0) { ___rc = -1; break; }
                                  else if (errno == EAGAIN || errno == EWOULDBLOCK) {
                                    if (___st && ___seen >= 0) fiber_io_st_clear_ready_at(___st, 0, ___seen);
                                    ___rc = ___pos + 1; break;
                                  }
                                  else { ___rc = -2 - errno; break; }
                                }
                                if (___rc > 0) {
                                  ___WORD *___cf = ___BODY_AS(___ARG6, ___tSTRUCTURE);
                                  if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                                    ___GC_WRITE_BARRIER(___ps, ___ARG6, &___cf[16], ___FIX(___seen));
                                  }
                                  ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
                                } else if (___rc == -1) {
                                  ___WORD *___cf = ___BODY_AS(___ARG6, ___tSTRUCTURE);
                                  if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                                    ___GC_WRITE_BARRIER(___ps, ___ARG6, &___cf[16], ___FIX(___pos));
                                  }
                                  ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___pos));
                                }
                                ___RESULT = ___FIX(___rc);"
                               pvec fd u8 pos e cur-ctx)))
                      (cond
                        ((fx= rc 0) (fx- e start))
                        ((fx> rc 0)
                         (let ((new-pos (fx- rc 1))
                               (seen-gen (%wctx-picked-n cur-ctx)))
                           (%wctx-picked-n-set! cur-ctx #f)
                           (if (%io-wait-fd-edge! sched fd #f seen-gen deadline closed)
                               (let* ((nctx (%current-wctx))
                                      (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                                 (lp new-pos nctx npvec))
                               (if (not (fx= (%fxatom-load-acq closed) 0))
                                   (fx- new-pos start)
                                   timeout-val))))
                        ((fx= rc -1)
                         (let ((new-pos (%wctx-picked-n cur-ctx)))
                           (%wctx-picked-n-set! cur-ctx #f)
                           (fx- new-pos start)))
                        (else
                         (if (not (fx= (%fxatom-load-acq closed) 0))
                             (fx- pos start)
                             (error (string-append who ": read failed") (fx- -2 rc))))))
                    (let ((n (%io-c-fd-read-exact-gen-nb pvec fd u8 pos e cur-ctx)))
                      (cond
                        ((fx> n 0) (lp (fx+ pos n) cur-ctx pvec))
                        ((fx= n 0) (fx- pos start))
                        ((fx= n -1)
                         (let ((seen-gen (%wctx-picked-n cur-ctx)))
                           (%wctx-picked-n-set! cur-ctx #f)
                           (if (%io-wait-fd-edge! sched fd #f seen-gen deadline closed)
                               (let* ((nctx (%current-wctx))
                                      (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                                 (lp pos nctx npvec))
                               (if (not (fx= (%fxatom-load-acq closed) 0))
                                   (fx- pos start)
                                   timeout-val))))
                        (else
                         (if (not (fx= (%fxatom-load-acq closed) 0))
                             (fx- pos start)
                             (error (string-append who ": read failed") (fx- -2 n))))))))))))))))))))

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
      (else
       (let* ((ior0 (%sched-io sched))
              (first (macro-if-c-compiled
                      (##c-code
                       "if (___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG6, ___tVECTOR)), 1)) != 0) {
                          ___RESULT = ___FIX(-999999);
                        } else {
                          int ___fd = ___INT(___ARG2);
                          int ___seen = -1, ___ready = 1;
                          fiber_io_fd_state_t *___st = NULL;
                          if (___ARG1 != ___FAL) {
                            ___SCMOBJ ___pv = ___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                            fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___pv, ___tU64VECTOR)))[0];
                            ___st = fiber_io_fd_state_get(___r, ___fd, 0);
                            if (___st) ___ready = fiber_io_st_peek_ready_acq(___st, 1, &___seen);
                          }
                          if (!___ready) {
                            ___RESULT = (___seen >= -1 && ___seen < 100000000) ? ___FIX(-1000000 - (___seen + 1)) : ___FIX(-1);
                          } else {
                            const ___U8 *___buf = ___CAST(const ___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR)) + ___INT(___ARG4);
                            size_t ___len = (size_t)(___INT(___ARG5) - ___INT(___ARG4));
                            ssize_t ___n = fiber_io_write_raw_nb(___fd, ___buf, ___len);
                            if (___n >= 0) ___RESULT = ___FIX((int)___n);
                            else if (errno == EAGAIN || errno == EWOULDBLOCK) {
                              if (___st && ___seen >= 0) fiber_io_st_clear_ready_at(___st, 1, ___seen);
                              ___RESULT = (___seen >= -1 && ___seen < 100000000) ? ___FIX(-1000000 - (___seen + 1)) : ___FIX(-1);
                            } else ___RESULT = ___FIX(-2 - errno);
                          }
                        }"
                       ior0 fd u8 start e closed)
                      (if (not (fx= (%fxatom-load-acq closed) 0)) -999999 (%io-c-fd-write-nb fd u8 start e)))))
         (cond
           ((fx= first (fx- e start)) first)
           ((fx= first -999999)
            (error (string-append who ": stream is closed") stream))
           ((fx= first 0)
            (error (string-append who ": short zero write") stream))
           ((and (fx< first -1) (fx> first -999999))
            (error (string-append who ": write failed") (fx- -2 first)))
           (else
            (let ((deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f)))
              (if (and (fx<= first -1000000)
                       (not (%io-wait-fd-edge! sched fd #t (fx- (fx- -1000000 first) 1) deadline closed)))
                  timeout-val
                  (let* ((start2 (if (fx> first 0) (fx+ start first) start))
                         (ctx0 (%current-wctx))
                         (ior1 (if ior0 ior0 (%sched-io sched))))
                    (let lp ((pos start2) (cur-ctx ctx0) (pvec (if ior1 (%ior-ptr-vec ior1) #f)))
                (if (fx>= pos e)
                    (fx- e start)
                    (if (not (fx= (%fxatom-load-acq closed) 0))
                        (error (string-append who ": stream is closed") stream)
                        (macro-if-c-compiled
                         (let ((rc (##c-code
                                    "int ___fd = ___INT(___ARG2);
                                     fiber_io_fd_state_t *___st = NULL;
                                     if (___ARG1 != ___FAL) {
                                       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
                                       ___st = fiber_io_fd_state_get(___r, ___fd, 0);
                                     }
                                     const ___U8 *___base = ___CAST(const ___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR));
                                     int ___pos = ___INT(___ARG4), ___end = ___INT(___ARG5), ___rc = 0, ___seen = -1;
                                     while (___pos < ___end) {
                                       ___seen = -1;
                                       if (___st && !fiber_io_st_peek_ready_acq(___st, 1, &___seen)) { ___rc = ___pos + 1; break; }
                                       ssize_t ___n = fiber_io_write_raw_nb(___fd, ___base + ___pos, (size_t)(___end - ___pos));
                                       if (___n > 0) { ___pos += (int)___n; }
                                       else if (___n == 0) { ___rc = -1; break; }
                                       else if (errno == EAGAIN || errno == EWOULDBLOCK) {
                                         if (___st && ___seen >= 0) fiber_io_st_clear_ready_at(___st, 1, ___seen);
                                         ___rc = ___pos + 1; break;
                                       }
                                       else { ___rc = -2 - errno; break; }
                                     }
                                     if (___rc > 0) {
                                       ___WORD *___cf = ___BODY_AS(___ARG6, ___tSTRUCTURE);
                                       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                                         ___GC_WRITE_BARRIER(___ps, ___ARG6, &___cf[16], ___FIX(___seen));
                                       }
                                       ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
                                     }
                                     ___RESULT = ___FIX(___rc);"
                                    pvec fd u8 pos e cur-ctx)))
                           (cond
                             ((fx= rc 0) (fx- e start))
                             ((fx> rc 0)
                              (let ((new-pos (fx- rc 1))
                                    (seen-gen (%wctx-picked-n cur-ctx)))
                                (%wctx-picked-n-set! cur-ctx #f)
                                (if (%io-wait-fd-edge! sched fd #t seen-gen deadline closed)
                                    (let* ((nctx (%current-wctx))
                                           (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                                      (lp new-pos nctx npvec))
                                    timeout-val)))
                             ((fx= rc -1)
                              (error (string-append who ": short zero write") stream))
                             (else
                              (error (string-append who ": write failed") (fx- -2 rc)))))
                         (let ((n (%io-c-fd-write-all-gen-nb pvec fd u8 pos e cur-ctx)))
                           (cond
                             ((fx> n 0) (lp (fx+ pos n) cur-ctx pvec))
                             ((fx= n -1)
                              (let ((seen-gen (%wctx-picked-n cur-ctx)))
                                (%wctx-picked-n-set! cur-ctx #f)
                                (if (%io-wait-fd-edge! sched fd #t seen-gen deadline closed)
                                    (let* ((nctx (%current-wctx))
                                           (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                                      (lp pos nctx npvec))
                                    timeout-val)))
                             ((fx= n 0)
                              (error (string-append who ": short zero write") stream))
                             (else
                              (error (string-append who ": write failed") (fx- -2 n)))))))))))))))))))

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

(define (%io-stream-readv! sched fd closed bufs timeout-secs timeout-val who)
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error (string-append who ": expected non-negative real timeout or #f") timeout-secs))
  (let* ((vec (%io-normalize-u8vecs who bufs))
         (nvec (vector-length vec)))
    (cond
      ((fx= nvec 0) 0)
      ((not (fx= (%fxatom-load-acq closed) 0)) 0)
      (else
       (let ((deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f)))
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
                                  (error (string-append who ": readv failed") (fx- -2 n))))))))))))))))

(define (%io-stream-writev! sched fd closed bufs timeout-secs timeout-val who stream)
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error (string-append who ": expected non-negative real timeout or #f") timeout-secs))
  (let* ((vec (%io-normalize-u8vecs who bufs))
         (nvec (vector-length vec)))
    (cond
      ((fx= nvec 0) 0)
      ((not (fx= (%fxatom-load-acq closed) 0))
       (error (string-append who ": stream is closed") stream))
      (else
       (let ((deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f)))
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
                              (error (string-append who ": writev failed") (fx- -2 n)))))))))))))))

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
