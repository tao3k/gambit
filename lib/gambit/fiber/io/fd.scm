;;;============================================================================

;;; File: "io/fd.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Public Non-Blocking Pipe & Raw File-Descriptor Async I/O Primitives

(define (fiber-io-fd-wait-readable! fd #!optional (timeout-secs #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-io-fd-wait-readable!: expected non-negative fixnum fd" fd))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-io-fd-wait-readable!: expected non-negative real timeout or #f" timeout-secs))
  (%io-wait-fd! fd #f (if timeout-secs (%timer-deadline-us timeout-secs) #f)))

(define (fiber-io-fd-wait-writable! fd #!optional (timeout-secs #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-io-fd-wait-writable!: expected non-negative fixnum fd" fd))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-io-fd-wait-writable!: expected non-negative real timeout or #f" timeout-secs))
  (%io-wait-fd! fd #t (if timeout-secs (%timer-deadline-us timeout-secs) #f)))

;; Non-blocking OS pipe pair `(cons read-fd write-fd)` + direct fd read/write/close
(define (fiber-pipe)
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (v (%io-c-pipe))
         (rfd (s32vector-ref v 0))
         (wfd (s32vector-ref v 1)))
    (if (fx< rfd 0)
        (error "fiber-pipe: failed to create pipe"))
    (%io-prearm-fd-mask! sched rfd 5)
    (cons rfd wfd)))

(define (fiber-fd-read! fd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-read!: expected non-negative fixnum fd" fd))
  (if (not (u8vector? u8))
      (error "fiber-fd-read!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-fd-read!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-fd-read!: expected non-negative real timeout or #f" timeout-secs))
    (if (fx= start e)
        0
        (let* ((ctx0 (%current-wctx))
               (sched (%wctx-sched ctx0))
               (ior0 (%sched-io sched))
               (first (macro-if-c-compiled
                       (##c-code
                        "int ___fd = ___INT(___ARG2);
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
                         }"
                        ior0 fd u8 start e)
                       -1)))
          (cond
            ((fx>= first 0) first)
            ((and (fx< first -1) (fx> first -1000000))
             (error "fiber-fd-read!: I/O error" (fx- -2 first)))
            (else
             (let ((deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f)))
               (if (and (fx<= first -1000000)
                        (not (%io-wait-fd-edge! sched fd #f (fx- (fx- -1000000 first) 1) deadline)))
                   timeout-val
                   (let* ((ctx1 (if (fx<= first -1000000) (%current-wctx) ctx0))
                          (ior1 (if ior0 ior0 (%sched-io sched))))
                     (let lp ((cur-ctx ctx1) (pvec (if ior1 (%ior-ptr-vec ior1) #f)))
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
                   (if (%io-wait-fd-edge! sched fd #f seen-gen deadline)
                       (let* ((nctx (%current-wctx))
                              (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                         (lp nctx npvec))
                       timeout-val)))
                (else
                 (error "fiber-fd-read!: I/O error" (fx- -2 n)))))))))))))))

(define (fiber-fd-write! fd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-write!: expected non-negative fixnum fd" fd))
  (if (not (u8vector? u8))
      (error "fiber-fd-write!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-fd-write!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-fd-write!: expected non-negative real timeout or #f" timeout-secs))
    (if (fx= start e)
        0
        (let ((first (macro-if-c-compiled
                      (##c-code
                       "const ___U8 *___buf = ___CAST(const ___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR)) + ___INT(___ARG3);
                        size_t ___len = (size_t)(___INT(___ARG4) - ___INT(___ARG3));
                        ssize_t ___n = fiber_io_write_raw_nb(___INT(___ARG1), ___buf, ___len);
                        if (___n >= 0) ___RESULT = ___FIX((int)___n);
                        else if (errno == EAGAIN || errno == EWOULDBLOCK) ___RESULT = ___FIX(-1);
                        else ___RESULT = ___FIX(-2 - errno);"
                       fd u8 start e)
                      (%io-c-fd-write-nb fd u8 start e))))
          (cond
            ((fx>= first 0) first)
            ((fx< first -1)
             (error "fiber-fd-write!: I/O error" (fx- -2 first)))
            (else
             (let* ((deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f))
                    (ctx0 (%current-wctx))
                    (sched (%wctx-sched ctx0))
                    (ior0 (%sched-io sched)))
               (let lp ((cur-ctx ctx0) (pvec (if ior0 (%ior-ptr-vec ior0) #f)))
                 (let ((n (%io-c-fd-write-gen-nb pvec fd u8 start e cur-ctx)))
                   (cond
                     ((fx>= n 0) n)
                     ((fx= n -1)
                      (let ((seen-gen (%wctx-picked-n cur-ctx)))
                        (%wctx-picked-n-set! cur-ctx #f)
                        (if (%io-wait-fd-edge! sched fd #t seen-gen deadline)
                            (let* ((nctx (%current-wctx))
                                   (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                              (lp nctx npvec))
                            timeout-val)))
                     (else
                      (error "fiber-fd-write!: I/O error" (fx- -2 n)))))))))))))

(define (fiber-fd-read-exact! fd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-read-exact!: expected non-negative fixnum fd" fd))
  (if (not (u8vector? u8))
      (error "fiber-fd-read-exact!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-fd-read-exact!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-fd-read-exact!: expected non-negative real timeout or #f" timeout-secs))
    (if (fx= start e)
        0
        (let* ((ctx0 (%current-wctx))
               (sched (%wctx-sched ctx0))
               (ior0 (%sched-io sched))
               (first (if (fx< (fx- e start) 100000000)
                          (macro-if-c-compiled
                           (##c-code
                            "int ___fd = ___INT(___ARG2);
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
                             else ___RESULT = ___FIX(___rc);"
                            ior0 fd u8 start e)
                           -1)
                          -1)))
          (cond
            ((and (fx>= first 0) (fx< first 100000000)) first)
            ((and (fx< first -1) (fx> first -1000000))
             (error "fiber-fd-read-exact!: I/O error" (fx- -2 first)))
            (else
             (let ((deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f)))
               (if (and (fx<= first -1000000)
                        (not (%io-wait-fd-edge! sched fd #f (fx- (fx- -1000000 first) 1) deadline)))
                   timeout-val
                   (let* ((start2 (if (fx>= first 100000000) (fx+ start (fx- first 100000000)) start))
                          (ctx1 (if (fx<= first -1000000) (%current-wctx) ctx0))
                          (ior1 (if ior0 ior0 (%sched-io sched))))
                     (let lp ((pos start2) (cur-ctx ctx1) (pvec (if ior1 (%ior-ptr-vec ior1) #f)))
            (if (fx>= pos e)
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
                        (if (%io-wait-fd-edge! sched fd #f seen-gen deadline)
                            (let* ((nctx (%current-wctx))
                                   (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                              (lp new-pos nctx npvec))
                            timeout-val)))
                     ((fx= rc -1)
                      (let ((new-pos (%wctx-picked-n cur-ctx)))
                        (%wctx-picked-n-set! cur-ctx #f)
                        (fx- new-pos start)))
                     (else
                      (error "fiber-fd-read-exact!: I/O error" (fx- -2 rc)))))
                 (let ((n (%io-c-fd-read-exact-gen-nb pvec fd u8 pos e cur-ctx)))
                   (cond
                     ((fx> n 0) (lp (fx+ pos n) cur-ctx pvec))
                     ((fx= n 0) (fx- pos start))
                     ((fx= n -1)
                      (let ((seen-gen (%wctx-picked-n cur-ctx)))
                        (%wctx-picked-n-set! cur-ctx #f)
                        (if (%io-wait-fd-edge! sched fd #f seen-gen deadline)
                            (let* ((nctx (%current-wctx))
                                   (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                              (lp pos nctx npvec))
                            timeout-val)))
                     (else
                      (error "fiber-fd-read-exact!: I/O error" (fx- -2 n)))))))))))))))))

(define (fiber-fd-write-all! fd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-write-all!: expected non-negative fixnum fd" fd))
  (if (not (u8vector? u8))
      (error "fiber-fd-write-all!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-fd-write-all!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-fd-write-all!: expected non-negative real timeout or #f" timeout-secs))
    (if (fx= start e)
        0
        (let ((first (macro-if-c-compiled
                      (##c-code
                       "const ___U8 *___buf = ___CAST(const ___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR)) + ___INT(___ARG3);
                        size_t ___len = (size_t)(___INT(___ARG4) - ___INT(___ARG3));
                        ssize_t ___n = fiber_io_write_raw_nb(___INT(___ARG1), ___buf, ___len);
                        if (___n >= 0) ___RESULT = ___FIX((int)___n);
                        else if (errno == EAGAIN || errno == EWOULDBLOCK) ___RESULT = ___FIX(-1);
                        else ___RESULT = ___FIX(-2 - errno);"
                       fd u8 start e)
                      (%io-c-fd-write-nb fd u8 start e))))
          (cond
            ((fx= first (fx- e start)) first)
            ((fx= first 0)
             (error "fiber-fd-write-all!: short zero write" fd))
            ((fx< first -1)
             (error "fiber-fd-write-all!: I/O error" (fx- -2 first)))
            (else
             (let* ((start2 (if (fx> first 0) (fx+ start first) start))
                    (deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f))
                    (ctx0 (%current-wctx))
                    (sched (%wctx-sched ctx0))
                    (ior0 (%sched-io sched)))
               (let lp ((pos start2) (cur-ctx ctx0) (pvec (if ior0 (%ior-ptr-vec ior0) #f)))
                 (if (fx>= pos e)
                     (fx- e start)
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
                             (if (%io-wait-fd-edge! sched fd #t seen-gen deadline)
                                 (let* ((nctx (%current-wctx))
                                        (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                                   (lp new-pos nctx npvec))
                                 timeout-val)))
                          ((fx= rc -1)
                           (error "fiber-fd-write-all!: short zero write" fd))
                          (else
                           (error "fiber-fd-write-all!: I/O error" (fx- -2 rc)))))
                      (let ((n (%io-c-fd-write-all-gen-nb pvec fd u8 pos e cur-ctx)))
                        (cond
                          ((fx> n 0) (lp (fx+ pos n) cur-ctx pvec))
                          ((fx= n -1)
                           (let ((seen-gen (%wctx-picked-n cur-ctx)))
                             (%wctx-picked-n-set! cur-ctx #f)
                             (if (%io-wait-fd-edge! sched fd #t seen-gen deadline)
                                 (let* ((nctx (%current-wctx))
                                        (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                                   (lp pos nctx npvec))
                                 timeout-val)))
                          ((fx= n 0)
                           (error "fiber-fd-write-all!: short zero write" fd))
                          (else
                           (error "fiber-fd-write-all!: I/O error" (fx- -2 n)))))))))))))))

(define (fiber-fd-close! fd)
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-close!: expected non-negative fixnum fd" fd))
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (%io-close-fd! (%wctx-sched ctx) fd)
        (%io-c-fd-close! fd)))
  #!void)

;; Managed, lifecycle-safe async FD/Pipe stream endpoint (zero-duplication
;; delegation to `io/stream.scm` + native zero-syscall `fiber-select` endpoint).
(define-type fiber-fd-stream
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000003B
  constructor: %make-fiber-fd-stream
  predicate: fiber-fd-stream?
  (fd     %ffds-fd)
  (sched  %ffds-sched)
  (closed %ffds-closed)) ;; fxatom: 0=OPEN, 1=CLOSED

(define (make-fiber-fd-stream fd #!optional (mode 'both))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "make-fiber-fd-stream: expected non-negative fixnum fd" fd))
  (let* ((mask (cond
                 ((eq? mode 'read) 1)
                 ((eq? mode 'write) 2)
                 ((eq? mode 'both) 3)
                 (else (error "make-fiber-fd-stream: expected 'read, 'write, or 'both" mode))))
         (sched (%wctx-sched (%current-wctx))))
    (%io-prearm-fd-mask! sched fd mask)
    (%make-fiber-fd-stream fd sched (%make-fxatom 0))))

(define (fiber-pipe-streams)
  (let* ((sched (%wctx-sched (%current-wctx)))
         (v (%io-c-pipe))
         (rfd (s32vector-ref v 0))
         (wfd (s32vector-ref v 1)))
    (if (fx< rfd 0)
        (error "fiber-pipe-streams: failed to create pipe"))
    (%io-prearm-fd-mask! sched rfd 5)
    (values (%make-fiber-fd-stream rfd sched (%make-fxatom 0))
            (%make-fiber-fd-stream wfd sched (%make-fxatom 0)))))

(define (fiber-fd-stream-fd s)
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-fd: expected fiber-fd-stream" s))
  (%ffds-fd s))

(define (fiber-fd-stream-closed? s)
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-closed?: expected fiber-fd-stream" s))
  (not (fx= (%fxatom-load-acq (%ffds-closed s)) 0)))

(define (fiber-fd-stream-close! s)
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-close!: expected fiber-fd-stream" s))
  (if (fx= (%fxatom-cas-seq! (%ffds-closed s) 0 1) 0)
      (%io-close-fd! (%ffds-sched s) (%ffds-fd s)))
  #!void)

(define (%ffds-try-read-chunk! s empty)
  (%io-stream-try-read-chunk! (%ffds-fd s) (%ffds-closed s) "fiber-fd-stream-read!" empty))

(define (fiber-fd-stream-read! s u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-read!: expected fiber-fd-stream" s))
  (%io-stream-read! (%ffds-sched s) (%ffds-fd s) (%ffds-closed s)
                    u8 start end timeout-secs timeout-val "fiber-fd-stream-read!"))

(define (fiber-fd-stream-read-exact! s u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-read-exact!: expected fiber-fd-stream" s))
  (%io-stream-read-exact! (%ffds-sched s) (%ffds-fd s) (%ffds-closed s)
                          u8 start end timeout-secs timeout-val "fiber-fd-stream-read-exact!"))

(define (fiber-fd-stream-readv! s bufs #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-readv!: expected fiber-fd-stream" s))
  (%io-stream-readv! (%ffds-sched s) (%ffds-fd s) (%ffds-closed s)
                     bufs timeout-secs timeout-val "fiber-fd-stream-readv!"))

(define (fiber-fd-stream-write! s u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-write!: expected fiber-fd-stream" s))
  (%io-stream-write! (%ffds-sched s) (%ffds-fd s) (%ffds-closed s)
                     u8 start end timeout-secs timeout-val "fiber-fd-stream-write!" s))

(define (fiber-fd-stream-write-all! s u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-write-all!: expected fiber-fd-stream" s))
  (%io-stream-write-all! (%ffds-sched s) (%ffds-fd s) (%ffds-closed s)
                         u8 start end timeout-secs timeout-val "fiber-fd-stream-write-all!" s))

(define (fiber-fd-stream-writev! s bufs #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-writev!: expected fiber-fd-stream" s))
  (%io-stream-writev! (%ffds-sched s) (%ffds-fd s) (%ffds-closed s)
                      bufs timeout-secs timeout-val "fiber-fd-stream-writev!" s))

(define (with-fiber-fd-stream s proc)
  (if (not (fiber-fd-stream? s))
      (error "with-fiber-fd-stream: expected fiber-fd-stream" s))
  (if (not (procedure? proc))
      (error "with-fiber-fd-stream: expected procedure" proc))
  (with-finally
   (lambda () (proc s))
   (lambda () (fiber-fd-stream-close! s))))

;;;============================================================================
