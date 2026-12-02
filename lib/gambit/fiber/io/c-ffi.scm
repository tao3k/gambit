;;;============================================================================

;;; File: "io/c-ffi.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Low-Level C FFI Wrappers for Cooperative I/O Driver, FD Slab & POSIX Syscalls

(define (%io-c-create parker-vec num-workers)
  (macro-if-c-compiled
   (let ((v (make-u64vector 1 0)))
     (##c-code
      "fiber_os_parker_t *___p = (___ARG2 == ___FAL) ? NULL :
         (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG2, ___tU64VECTOR)))[0];
       fiber_io_reactor_t *___r = fiber_io_reactor_create(___p, ___INT(___ARG3));
       (___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0] = (___U64)(uintptr_t)___r;
       ___RESULT = ___r ? ___TRU : ___FAL;"
      v parker-vec num-workers)
     (if (= (u64vector-ref v 0) 0)
         (error "fiber async I/O: failed to initialize OS reactor")
         v))
   #f))

(define (%io-c-destroy! ptr-vec)
  (macro-if-c-compiled
   (if ptr-vec
       (##c-code
        "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
         (___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0] = 0;
         fiber_io_reactor_destroy(___r);
         ___RESULT = ___VOID;"
        ptr-vec))
   #!void))

(define (%io-c-wake! ptr-vec)
  (macro-if-c-compiled
   (if ptr-vec
       (##c-code
        "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
         fiber_io_reactor_wake(___r);
         ___RESULT = ___VOID;"
        ptr-vec))
   #!void))

(define (%io-c-arm! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___rc = fiber_io_reactor_arm(___r, ___INT(___ARG2), ___INT(___ARG3));
     ___RESULT = ___FIX(___rc);"
    ptr-vec fd mask)
   0))

(define (%io-c-arm-edge! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___rc = fiber_io_reactor_arm_edge(___r, ___INT(___ARG2), ___INT(___ARG3));
     ___RESULT = ___FIX(___rc);"
    ptr-vec fd mask)
   0))

(define (%io-c-disarm! ptr-vec fd)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_reactor_disarm(___r, ___INT(___ARG2));
     ___RESULT = ___VOID;"
    ptr-vec fd)
   #!void))

;; Sharded blocking wait FFI (releases Gambit VM processor during kevent/epoll_wait)
(define %io-c-wait-driver-ffi!
  (macro-if-c-compiled
   (c-lambda (unsigned-int64 int unsigned-int32) int
     "fiber_io_reactor_t *r = (fiber_io_reactor_t *)(uintptr_t)___arg1;
      int shard_idx = ___arg2;
      uint32_t timeout_us = ___arg3;
      int nev = 0;
      if (r) {
        ___BEGIN_BLOCKING_FFI;
        nev = fiber_io_reactor_wait_owned(r, shard_idx, timeout_us);
        ___END_BLOCKING_FFI;
      }
      ___return(nev);")
   (lambda (addr shard-idx timeout-us) (thread-yield!) 0)))

(define (%io-c-driver-free? ptr-vec wid)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     if (!___r) {
       ___RESULT = ___FAL;
     } else {
       int ___ns = ___r->num_shards;
       int ___si = (___ns <= 1) ? 0 : (int)((unsigned int)___INT(___ARG2) % (unsigned int)___ns);
       ___RESULT = (__atomic_load_n(&___r->shards[___si].driver_sleeping, __ATOMIC_RELAXED) == 0u &&
                    __atomic_load_n(&___r->shards[___si].nowait_locked, __ATOMIC_RELAXED) == 0u) ? ___TRU : ___FAL;
     }"
    ptr-vec wid)
   #f))

(define (%io-c-try-acquire-driver! ptr-vec wid)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     ___RESULT = ___FIX(fiber_io_reactor_try_acquire_shard(___r, ___INT(___ARG2)));"
    ptr-vec wid)
   -1))

(define (%io-c-abort-driver! ptr-vec shard-idx)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___si = ___INT(___ARG2);
     if (___r && ___si >= 0 && ___si < ___r->num_shards) {
       __atomic_store_n(&___r->shards[___si].driver_sleeping, 0u, __ATOMIC_RELAXED);
       __atomic_store_n(&___r->shards[___si].driver_locked, 0u, __ATOMIC_RELEASE);
     }
     ___RESULT = ___VOID;"
    ptr-vec shard-idx)
   #!void))

(define (%io-c-finish-driver! ptr-vec shard-idx buf nev)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___si = ___INT(___ARG2);
     ___S32 *___b = ___CAST(___S32*, ___BODY_AS(___ARG3, ___tS32VECTOR));
     int ___n = ___INT(___ARG4);
     if (___r && ___si >= 0 && ___si < ___r->num_shards) {
       fiber_io_shard_t *___sh = &___r->shards[___si];
       for (int ___i = 0; ___i < ___n; ___i++) {
         ___b[___i] = ___sh->wait_fds[___i];
         ___b[___i + FIBER_IO_EVENT_BATCH] = ___sh->wait_masks[___i];
       }
       __atomic_store_n(&___sh->driver_sleeping, 0u, __ATOMIC_RELAXED);
       __atomic_store_n(&___sh->driver_locked, 0u, __ATOMIC_RELEASE);
     }
     ___RESULT = ___VOID;"
    ptr-vec shard-idx buf nev)
   #!void))

;; Sharded cooperative in-band non-blocking kevent(0)/epoll_wait(0) into caller-private
;; s32vector(2*BATCH): [0..B-1]=fds, [B..2B-1]=masks.
(define (%io-c-poll-nowait! ptr-vec wid scan-all? buf)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     ___S32 *___b = ___CAST(___S32*, ___BODY_AS(___ARG4, ___tS32VECTOR));
     ___RESULT = ___FIX(fiber_io_reactor_poll_nowait(___r, ___INT(___ARG2), (___ARG3 != ___FAL) ? 1 : 0, ___b, ___b + FIBER_IO_EVENT_BATCH, FIBER_IO_EVENT_BATCH));"
    ptr-vec wid scan-all? buf)
   0))

;; Dynamic C-side per-fd slab helpers (single source of truth for r_gen/w_gen/has_waiter/armed
;; across arbitrary OS FDs via lazy 1024-entry chunks).
(define (%io-c-ensure-fd-state! ptr-vec fd)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     (void)fiber_io_fd_state_get(___r, ___INT(___ARG2), 1);
     ___RESULT = ___VOID;"
    ptr-vec fd)
   #!void))

(define (%io-c-set-armed! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 1);
     if (___st) __atomic_store_n(&___st->armed, (uint8_t)___INT(___ARG3), __ATOMIC_SEQ_CST);
     ___RESULT = ___VOID;"
    ptr-vec fd mask)
   #!void))

(define (%io-c-set-waiter-bit! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 1);
     if (___st) __atomic_fetch_or(&___st->has_waiter, (uint8_t)___INT(___ARG3), __ATOMIC_SEQ_CST);
     ___RESULT = ___VOID;"
    ptr-vec fd mask)
   #!void))

(define (%io-c-clear-waiter-bit! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 0);
     if (___st) __atomic_fetch_and(&___st->has_waiter, (uint8_t)(~___INT(___ARG3)), __ATOMIC_SEQ_CST);
     ___RESULT = ___VOID;"
    ptr-vec fd mask)
   #!void))

(define (%io-c-peek-gen-acq ptr-vec fd write?)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 0);
     int ___w = (___ARG3 != ___FAL);
     if (!___st || ((__atomic_load_n(&___st->armed, __ATOMIC_ACQUIRE) & (___w ? 2 : 1)) == 0)) {
       ___RESULT = ___FIX(-1);
     } else {
       uint32_t ___g = __atomic_load_n(___w ? &___st->w_gen : &___st->r_gen, __ATOMIC_ACQUIRE);
       ___RESULT = ___FIX((int)(___g & 0x3fffffffu));
     }"
    ptr-vec fd write?)
   -1))

(define (%io-c-get-gen-seq ptr-vec fd write?)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 0);
     int ___w = (___ARG3 != ___FAL);
     if (!___st) {
       ___RESULT = ___FIX(0);
     } else {
       uint32_t ___g = __atomic_load_n(___w ? &___st->w_gen : &___st->r_gen, __ATOMIC_SEQ_CST);
       ___RESULT = ___FIX((int)(___g & 0x3fffffffu));
     }"
    ptr-vec fd write?)
   0))

(define (%io-string->c-u8 str)
  (let* ((len (string-length str))
         (u8 (make-u8vector (fx+ len 1) 0)))
    (let lp ((i 0))
      (if (fx< i len)
          (begin
            (u8vector-set! u8 i (char->integer (string-ref str i)))
            (lp (fx+ i 1)))))
    u8))

(define (%io-c-u8->string u8 len)
  (let ((s (make-string len)))
    (let lp ((i 0))
      (if (fx< i len)
          (begin
            (string-set! s i (integer->char (u8vector-ref u8 i)))
            (lp (fx+ i 1)))))
    s))

;; Non-blocking socket & pipe C primitives (IPv4 & dual-stack IPv6 via fiber_parse_sockaddr)
(define (%io-c-tcp-listen host port backlog reuseport?)
  (macro-if-c-compiled
   (let ((res-vec (make-s32vector 2 -1)))
     (##c-code
      "const char *___host = ___CAST(const char*, ___BODY_AS(___ARG1, ___tU8VECTOR));
       int ___port = ___INT(___ARG2);
       int ___backlog = ___INT(___ARG3);
       int ___reusep = (___ARG4 != ___FAL);
       ___S32 *___out = ___CAST(___S32*, ___BODY_AS(___ARG5, ___tS32VECTOR));
       ___out[0] = -1; ___out[1] = 0;
       struct sockaddr_storage ___ss;
       socklen_t ___slen = 0;
       int ___fam = AF_INET, ___v6any = 0;
       if (fiber_parse_sockaddr(___host, ___port, 1, &___ss, &___slen, &___fam, &___v6any)) {
         int ___fd = socket(___fam, SOCK_STREAM, 0);
         if (___fd >= 0) {
           int ___one = 1;
           (void)setsockopt(___fd, SOL_SOCKET, SO_REUSEADDR, &___one, sizeof(___one));
#ifdef SO_REUSEPORT
           if (___reusep) {
             (void)setsockopt(___fd, SOL_SOCKET, SO_REUSEPORT, &___one, sizeof(___one));
           }
#else
           (void)___reusep;
#endif
#ifdef IPV6_V6ONLY
           if (___v6any) {
             int ___zero = 0;
             (void)setsockopt(___fd, IPPROTO_IPV6, IPV6_V6ONLY, &___zero, sizeof(___zero));
           }
#endif
           if (bind(___fd, (struct sockaddr *)&___ss, ___slen) != 0 ||
               listen(___fd, ___backlog) != 0 ||
               fiber_set_nonblock_and_nosigpipe(___fd) != 0) {
             close(___fd);
           } else {
             struct sockaddr_storage ___bound;
             socklen_t ___blen = sizeof(___bound);
             if (getsockname(___fd, (struct sockaddr *)&___bound, &___blen) == 0) {
               ___out[0] = ___fd;
               ___out[1] = fiber_sockaddr_port(&___bound);
             } else {
               close(___fd);
             }
           }
         }
       }
       ___RESULT = ___VOID;"
      (%io-string->c-u8 host)
      port backlog reuseport? res-vec)
     res-vec)
   (make-s32vector 2 -1)))

(define (%io-c-tcp-accept-nb listen-fd)
  (macro-if-c-compiled
   (##c-code
    "int ___cfd;
     do {
       ___cfd = accept(___INT(___ARG1), NULL, NULL);
     } while (___cfd < 0 && errno == EINTR);
     if (___cfd >= 0) {
       (void)fiber_set_nonblock_and_nosigpipe(___cfd);
       int ___one = 1;
       (void)setsockopt(___cfd, IPPROTO_TCP, TCP_NODELAY, &___one, sizeof(___one));
       ___RESULT = ___FIX(___cfd);
     } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    listen-fd)
   -2))

(define (%io-c-tcp-connect-nb host port)
  (macro-if-c-compiled
   (let ((res-vec (make-s32vector 2 -1)))
     (##c-code
      "const char *___host = ___CAST(const char*, ___BODY_AS(___ARG1, ___tU8VECTOR));
       int ___port = ___INT(___ARG2);
       ___S32 *___out = ___CAST(___S32*, ___BODY_AS(___ARG3, ___tS32VECTOR));
       ___out[0] = -1; ___out[1] = -EINVAL;
       struct sockaddr_storage ___ss;
       socklen_t ___slen = 0;
       int ___fam = AF_INET;
       if (fiber_parse_sockaddr(___host, ___port, 0, &___ss, &___slen, &___fam, NULL)) {
         int ___fd = socket(___fam, SOCK_STREAM, 0);
         if (___fd >= 0) {
           if (fiber_set_nonblock_and_nosigpipe(___fd) != 0) {
             ___out[1] = -errno;
             close(___fd);
           } else {
             int ___one = 1;
             (void)setsockopt(___fd, IPPROTO_TCP, TCP_NODELAY, &___one, sizeof(___one));
             int ___rc = connect(___fd, (struct sockaddr *)&___ss, ___slen);
             if (___rc == 0) {
               ___out[0] = ___fd; ___out[1] = 0;
             } else if (errno == EINPROGRESS) {
               ___out[0] = ___fd; ___out[1] = 1;
             } else {
               ___out[1] = -errno;
               close(___fd);
             }
           }
         } else {
           ___out[1] = -errno;
         }
       }
       ___RESULT = ___VOID;"
      (%io-string->c-u8 host)
      port res-vec)
     res-vec)
   (make-s32vector 2 -1)))

(define (%io-c-fd-so-error fd)
  (macro-if-c-compiled
   (##c-code
    "int ___err = 0;
     socklen_t ___len = sizeof(___err);
     if (getsockopt(___INT(___ARG1), SOL_SOCKET, SO_ERROR, &___err, &___len) != 0) {
       ___RESULT = ___FIX(errno);
     } else {
       ___RESULT = ___FIX(___err);
     }"
    fd)
   0))

(define (%io-c-fd-read-nb fd u8 start end)
  (macro-if-c-compiled
   (##c-code
    "___U8 *___buf = ___CAST(___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR)) + ___INT(___ARG3);
     size_t ___len = (size_t)(___INT(___ARG4) - ___INT(___ARG3));
     ssize_t ___n;
     do {
       ___n = read(___INT(___ARG1), ___buf, ___len);
     } while (___n < 0 && errno == EINTR);
     if (___n >= 0) {
       ___RESULT = ___FIX((int)___n);
     } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    fd u8 start end)
   -2))

(define (%io-c-fd-write-nb fd u8 start end)
  (macro-if-c-compiled
   (##c-code
    "const ___U8 *___buf = ___CAST(const ___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR)) + ___INT(___ARG3);
     size_t ___len = (size_t)(___INT(___ARG4) - ___INT(___ARG3));
     ssize_t ___n;
     do {
#if defined(MSG_NOSIGNAL) && !defined(SO_NOSIGPIPE)
       ___n = send(___INT(___ARG1), ___buf, ___len, MSG_NOSIGNAL);
       if (___n < 0 && errno == ENOTSOCK) {
         ___n = write(___INT(___ARG1), ___buf, ___len);
       }
#else
       ___n = write(___INT(___ARG1), ___buf, ___len);
#endif
     } while (___n < 0 && errno == EINTR);
     if (___n >= 0) {
       ___RESULT = ___FIX((int)___n);
     } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    fd u8 start end)
   -2))

;; Fused non-blocking C read loop: reads until end, EOF, or EAGAIN.
;; Returns >0 bytes read, 0 on EOF at 0 bytes, -1 on EAGAIN at 0 bytes, <=-2 on error.
(define (%io-c-fd-read-exact-nb fd u8 start end)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG1);
     ___U8 *___base = ___CAST(___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR));
     int ___pos = ___INT(___ARG3);
     int ___end = ___INT(___ARG4);
     int ___tot = 0;
     int ___rc = 0;
     while (___pos < ___end) {
       ssize_t ___n;
       do {
         ___n = read(___fd, ___base + ___pos, (size_t)(___end - ___pos));
       } while (___n < 0 && errno == EINTR);
       if (___n > 0) {
         ___pos += (int)___n;
         ___tot += (int)___n;
       } else if (___n == 0) {
         break;
       } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
         if (___tot == 0) ___rc = -1;
         break;
       } else {
         if (___tot == 0) ___rc = -2 - errno;
         break;
       }
     }
     ___RESULT = ___FIX(___tot > 0 ? ___tot : ___rc);"
    fd u8 start end)
   -2))

;; Fused non-blocking C write loop: writes until end or EAGAIN.
;; Returns >0 bytes written, -1 on EAGAIN at 0 bytes, <=-2 on error.
(define (%io-c-fd-write-all-nb fd u8 start end)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG1);
     const ___U8 *___base = ___CAST(const ___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR));
     int ___pos = ___INT(___ARG3);
     int ___end = ___INT(___ARG4);
     int ___tot = 0;
     int ___rc = 0;
     while (___pos < ___end) {
       ssize_t ___n;
       do {
#if defined(MSG_NOSIGNAL) && !defined(SO_NOSIGPIPE)
         ___n = send(___fd, ___base + ___pos, (size_t)(___end - ___pos), MSG_NOSIGNAL);
         if (___n < 0 && errno == ENOTSOCK) {
           ___n = write(___fd, ___base + ___pos, (size_t)(___end - ___pos));
         }
#else
         ___n = write(___fd, ___base + ___pos, (size_t)(___end - ___pos));
#endif
       } while (___n < 0 && errno == EINTR);
       if (___n > 0) {
         ___pos += (int)___n;
         ___tot += (int)___n;
       } else if (___n == 0) {
         break;
       } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
         if (___tot == 0) ___rc = -1;
         break;
       } else {
         if (___tot == 0) ___rc = -2 - errno;
         break;
       }
     }
     ___RESULT = ___FIX(___tot > 0 ? ___tot : ___rc);"
    fd u8 start end)
   -2))

;; Fused single-C-call Dekker peek_gen(ACQUIRE) + non-blocking read/write.
;; Snapshots C-slab r_gen/w_gen BEFORE the syscall; stores seen_gen (fixnum)
;; into ctx.picked-n (slot 16) ONLY on EAGAIN (-1).
(define (%io-c-fd-read-gen-nb pvec fd u8 start end ctx)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG2);
     int ___seen = -1;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___fd, 0);
       if (___st) ___seen = (int)(__atomic_load_n(&___st->r_gen, __ATOMIC_ACQUIRE) & 0x3fffffffu);
     }
     ___U8 *___buf = ___CAST(___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR)) + ___INT(___ARG4);
     size_t ___len = (size_t)(___INT(___ARG5) - ___INT(___ARG4));
     ssize_t ___n;
     do {
       ___n = read(___fd, ___buf, ___len);
     } while (___n < 0 && errno == EINTR);
     if (___n >= 0) {
       ___RESULT = ___FIX((int)___n);
     } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
       ___WORD *___cf = ___BODY_AS(___ARG6, ___tSTRUCTURE);
       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG6, &___cf[16], ___FIX(___seen));
       }
       ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    pvec fd u8 start end ctx)
   -2))

(define (%io-c-fd-write-gen-nb pvec fd u8 start end ctx)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG2);
     int ___seen = -1;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___fd, 0);
       if (___st) ___seen = (int)(__atomic_load_n(&___st->w_gen, __ATOMIC_ACQUIRE) & 0x3fffffffu);
     }
     const ___U8 *___buf = ___CAST(const ___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR)) + ___INT(___ARG4);
     size_t ___len = (size_t)(___INT(___ARG5) - ___INT(___ARG4));
     ssize_t ___n;
     do {
#if defined(MSG_NOSIGNAL) && !defined(SO_NOSIGPIPE)
       ___n = send(___fd, ___buf, ___len, MSG_NOSIGNAL);
       if (___n < 0 && errno == ENOTSOCK) {
         ___n = write(___fd, ___buf, ___len);
       }
#else
       ___n = write(___fd, ___buf, ___len);
#endif
     } while (___n < 0 && errno == EINTR);
     if (___n >= 0) {
       ___RESULT = ___FIX((int)___n);
     } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
       ___WORD *___cf = ___BODY_AS(___ARG6, ___tSTRUCTURE);
       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG6, &___cf[16], ___FIX(___seen));
       }
       ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    pvec fd u8 start end ctx)
   -2))

(define (%io-c-fd-read-exact-gen-nb pvec fd u8 start end ctx)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG2);
     int ___seen = -1;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___fd, 0);
       if (___st) ___seen = (int)(__atomic_load_n(&___st->r_gen, __ATOMIC_ACQUIRE) & 0x3fffffffu);
     }
     ___U8 *___base = ___CAST(___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR));
     int ___pos = ___INT(___ARG4);
     int ___end = ___INT(___ARG5);
     int ___tot = 0;
     int ___rc = 0;
     while (___pos < ___end) {
       ssize_t ___n;
       do {
         ___n = read(___fd, ___base + ___pos, (size_t)(___end - ___pos));
       } while (___n < 0 && errno == EINTR);
       if (___n > 0) {
         ___pos += (int)___n;
         ___tot += (int)___n;
       } else if (___n == 0) {
         break;
       } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
         if (___tot == 0) ___rc = -1;
         break;
       } else {
         if (___tot == 0) ___rc = -2 - errno;
         break;
       }
     }
     if (___tot == 0 && ___rc == -1) {
       ___WORD *___cf = ___BODY_AS(___ARG6, ___tSTRUCTURE);
       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG6, &___cf[16], ___FIX(___seen));
       }
       ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
     }
     ___RESULT = ___FIX(___tot > 0 ? ___tot : ___rc);"
    pvec fd u8 start end ctx)
   -2))

(define (%io-c-fd-write-all-gen-nb pvec fd u8 start end ctx)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG2);
     int ___seen = -1;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___fd, 0);
       if (___st) ___seen = (int)(__atomic_load_n(&___st->w_gen, __ATOMIC_ACQUIRE) & 0x3fffffffu);
     }
     const ___U8 *___base = ___CAST(const ___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR));
     int ___pos = ___INT(___ARG4);
     int ___end = ___INT(___ARG5);
     int ___tot = 0;
     int ___rc = 0;
     while (___pos < ___end) {
       ssize_t ___n;
       do {
#if defined(MSG_NOSIGNAL) && !defined(SO_NOSIGPIPE)
         ___n = send(___fd, ___base + ___pos, (size_t)(___end - ___pos), MSG_NOSIGNAL);
         if (___n < 0 && errno == ENOTSOCK) {
           ___n = write(___fd, ___base + ___pos, (size_t)(___end - ___pos));
         }
#else
         ___n = write(___fd, ___base + ___pos, (size_t)(___end - ___pos));
#endif
       } while (___n < 0 && errno == EINTR);
       if (___n > 0) {
         ___pos += (int)___n;
         ___tot += (int)___n;
       } else if (___n == 0) {
         break;
       } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
         if (___tot == 0) ___rc = -1;
         break;
       } else {
         if (___tot == 0) ___rc = -2 - errno;
         break;
       }
     }
     if (___tot == 0 && ___rc == -1) {
       ___WORD *___cf = ___BODY_AS(___ARG6, ___tSTRUCTURE);
       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG6, &___cf[16], ___FIX(___seen));
       }
       ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
     }
     ___RESULT = ___FIX(___tot > 0 ? ___tot : ___rc);"
    pvec fd u8 start end ctx)
   -2))

;; Fused single-C-call non-blocking FD-to-FD copy loop with dual-FD Dekker
;; snapshots and exact partial-write byte conservation.
;; `state` is an s32vector(3): [0]=rem_pos, [1]=rem_len, [2]=written_this_call.
;; Returns:
;;    0       : clean src EOF with rem_len == 0
;;    1       : chunk budget reached (continue loop)
;;   -1       : src read EAGAIN (ctx.picked-n holds src seen r_gen)
;;   -2       : dst write EAGAIN (ctx.picked-n holds dst seen w_gen; rem preserved)
;;  <=-10     : error (-10 - errno for src read, -10000 - errno for dst write)
(define (%io-c-fd-copy-nb! pvec src-fd dst-fd u8 cap state ctx)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (___ARG1 != ___FAL)
       ? (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0]
       : NULL;
     int ___sfd = ___INT(___ARG2);
     int ___dfd = ___INT(___ARG3);
     ___U8 *___buf = ___CAST(___U8*, ___BODY_AS(___ARG4, ___tU8VECTOR));
     int ___cap = ___INT(___ARG5);
     ___S32 *___st = ___CAST(___S32*, ___BODY_AS(___ARG6, ___tS32VECTOR));
     int ___rpos = (int)___st[0];
     int ___rlen = (int)___st[1];
     int ___tot = 0;
     int ___rc = 1;
     int ___seen = -1;
     int ___done = 0;
     fiber_io_fd_state_t *___sst = ___r ? fiber_io_fd_state_get(___r, ___sfd, 0) : NULL;
     fiber_io_fd_state_t *___dst = ___r ? fiber_io_fd_state_get(___r, ___dfd, 0) : NULL;
     for (int ___iter = 0; ___iter < 16 && ___tot < 1048576 && !___done; ___iter++) {
       if (___rlen > 0) {
         while (___rlen > 0) {
           if (___dst) ___seen = (int)(__atomic_load_n(&___dst->w_gen, __ATOMIC_ACQUIRE) & 0x3fffffffu);
           ssize_t ___wn;
           do {
#if defined(MSG_NOSIGNAL) && !defined(SO_NOSIGPIPE)
             ___wn = send(___dfd, ___buf + ___rpos, (size_t)___rlen, MSG_NOSIGNAL);
             if (___wn < 0 && errno == ENOTSOCK) {
               ___wn = write(___dfd, ___buf + ___rpos, (size_t)___rlen);
             }
#else
             ___wn = write(___dfd, ___buf + ___rpos, (size_t)___rlen);
#endif
           } while (___wn < 0 && errno == EINTR);
           if (___wn > 0) {
             ___rpos += (int)___wn;
             ___rlen -= (int)___wn;
             ___tot += (int)___wn;
           } else if (___wn == 0) {
             ___rc = -10000; ___done = 1; break;
           } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
             ___rc = -2; ___done = 1; break;
           } else {
             ___rc = -10000 - errno; ___done = 1; break;
           }
         }
         if (___done) break;
         ___rpos = 0;
       }
       if (___sst) ___seen = (int)(__atomic_load_n(&___sst->r_gen, __ATOMIC_ACQUIRE) & 0x3fffffffu);
       ssize_t ___rn;
       do {
         ___rn = read(___sfd, ___buf, (size_t)___cap);
       } while (___rn < 0 && errno == EINTR);
       if (___rn > 0) {
         ___rpos = 0;
         ___rlen = (int)___rn;
       } else if (___rn == 0) {
         ___rc = 0; ___done = 1; break;
       } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
         ___rc = -1; ___done = 1; break;
       } else {
         ___rc = -10 - errno; ___done = 1; break;
       }
     }
     if (!___done) {
       while (___rlen > 0) {
         if (___dst) ___seen = (int)(__atomic_load_n(&___dst->w_gen, __ATOMIC_ACQUIRE) & 0x3fffffffu);
         ssize_t ___wn;
         do {
#if defined(MSG_NOSIGNAL) && !defined(SO_NOSIGPIPE)
           ___wn = send(___dfd, ___buf + ___rpos, (size_t)___rlen, MSG_NOSIGNAL);
           if (___wn < 0 && errno == ENOTSOCK) {
             ___wn = write(___dfd, ___buf + ___rpos, (size_t)___rlen);
           }
#else
           ___wn = write(___dfd, ___buf + ___rpos, (size_t)___rlen);
#endif
         } while (___wn < 0 && errno == EINTR);
         if (___wn > 0) {
           ___rpos += (int)___wn;
           ___rlen -= (int)___wn;
           ___tot += (int)___wn;
         } else if (___wn == 0) {
           ___rc = -10000; break;
         } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
           ___rc = -2; break;
         } else {
           ___rc = -10000 - errno; break;
         }
       }
       if (___rlen == 0) ___rpos = 0;
     }
     ___st[0] = (___S32)___rpos;
     ___st[1] = (___S32)___rlen;
     ___st[2] = (___S32)___tot;
     if (___rc == -1 || ___rc == -2) {
       ___WORD *___cf = ___BODY_AS(___ARG7, ___tSTRUCTURE);
       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG7, &___cf[16], ___FIX(___seen));
       }
       ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
     }
     ___RESULT = ___FIX(___rc);"
    pvec src-fd dst-fd u8 cap state ctx)
   -10))

;; Non-blocking POSIX readv(2) scatter read across vecs[idx .. idx + cnt)
;; with byte offset `first-off` into vecs[idx] (cnt <= 64, 0 heap allocation).
(define (%io-c-fd-readv-nb fd vecs idx cnt first-off)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG1);
     int ___idx = ___INT(___ARG3);
     int ___cnt = ___INT(___ARG4);
     int ___foff = ___INT(___ARG5);
     if (___cnt > 64) ___cnt = 64;
     struct iovec ___iov[64];
     int ___niov = 0;
     for (int ___i = 0; ___i < ___cnt; ___i++) {
       ___SCMOBJ ___u = ___VECTORREF(___ARG2, ___FIX(___idx + ___i));
       ___WORD ___len = ___U8VECTORLENGTH(___u) >> ___TB;
       int ___off = (___i == 0) ? ___foff : 0;
       if (___off < (int)___len) {
         ___iov[___niov].iov_base = ___CAST(___U8*, ___BODY_AS(___u, ___tU8VECTOR)) + ___off;
         ___iov[___niov].iov_len = (size_t)((int)___len - ___off);
         ___niov++;
       }
     }
     if (___niov == 0) {
       ___RESULT = ___FIX(0);
     } else {
       ssize_t ___n;
       do {
         ___n = readv(___fd, ___iov, ___niov);
       } while (___n < 0 && errno == EINTR);
       if (___n >= 0) ___RESULT = ___FIX((int)___n);
       else if (errno == EAGAIN || errno == EWOULDBLOCK) ___RESULT = ___FIX(-1);
       else ___RESULT = ___FIX(-2 - errno);
     }"
    fd vecs idx cnt first-off)
   -2))

;; Non-blocking POSIX writev(2) gather write across vecs[idx .. idx + cnt)
;; with byte offset `first-off` into vecs[idx] (cnt <= 64, 0 heap allocation).
(define (%io-c-fd-writev-nb fd vecs idx cnt first-off)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG1);
     int ___idx = ___INT(___ARG3);
     int ___cnt = ___INT(___ARG4);
     int ___foff = ___INT(___ARG5);
     if (___cnt > 64) ___cnt = 64;
     struct iovec ___iov[64];
     int ___niov = 0;
     for (int ___i = 0; ___i < ___cnt; ___i++) {
       ___SCMOBJ ___u = ___VECTORREF(___ARG2, ___FIX(___idx + ___i));
       ___WORD ___len = ___U8VECTORLENGTH(___u) >> ___TB;
       int ___off = (___i == 0) ? ___foff : 0;
       if (___off < (int)___len) {
         ___iov[___niov].iov_base = ___CAST(___U8*, ___BODY_AS(___u, ___tU8VECTOR)) + ___off;
         ___iov[___niov].iov_len = (size_t)((int)___len - ___off);
         ___niov++;
       }
     }
     if (___niov == 0) {
       ___RESULT = ___FIX(0);
     } else {
       ssize_t ___n;
       do {
         ___n = writev(___fd, ___iov, ___niov);
       } while (___n < 0 && errno == EINTR);
       if (___n >= 0) ___RESULT = ___FIX((int)___n);
       else if (errno == EAGAIN || errno == EWOULDBLOCK) ___RESULT = ___FIX(-1);
       else ___RESULT = ___FIX(-2 - errno);
     }"
    fd vecs idx cnt first-off)
   -2))

(define (%io-c-fd-close! fd)
  (macro-if-c-compiled
   (##c-code "close(___INT(___ARG1)); ___RESULT = ___VOID;" fd)
   #!void))

(define (%io-c-fd-shutdown! fd how-mask)
  (macro-if-c-compiled
   (##c-code
    "int ___hm = ___INT(___ARG2);
     int ___how = (___hm == 1) ? SHUT_RD : ((___hm == 2) ? SHUT_WR : SHUT_RDWR);
     if (shutdown(___INT(___ARG1), ___how) == 0 || errno == ENOTCONN) {
       ___RESULT = ___FIX(0);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    fd how-mask)
   0))

(define (%io-c-tcp-set-nodelay! fd enable)
  (macro-if-c-compiled
   (##c-code
    "int ___v = ___INT(___ARG2) ? 1 : 0;
     if (setsockopt(___INT(___ARG1), IPPROTO_TCP, TCP_NODELAY, &___v, sizeof(___v)) == 0) {
       ___RESULT = ___FIX(0);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    fd enable)
   0))

(define (%io-c-pipe)
  (macro-if-c-compiled
   (let ((v (make-s32vector 2 -1)))
     (##c-code
      "int ___p[2];
       ___S32 *___out = ___CAST(___S32*, ___BODY_AS(___ARG1, ___tS32VECTOR));
       if (pipe(___p) == 0) {
         (void)fiber_set_nonblock_and_nosigpipe(___p[0]);
         (void)fiber_set_nonblock_and_nosigpipe(___p[1]);
         ___out[0] = ___p[0]; ___out[1] = ___p[1];
       } else {
         ___out[0] = -1; ___out[1] = -1;
       }
       ___RESULT = ___VOID;"
      v)
     v)
   (make-s32vector 2 -1)))

;; Non-blocking UDP socket C primitives (IPv4 & dual-stack IPv6)
(define (%io-c-udp-bind host port reuseport?)
  (macro-if-c-compiled
   (let ((res-vec (make-s32vector 2 -1)))
     (##c-code
      "const char *___host = ___CAST(const char*, ___BODY_AS(___ARG1, ___tU8VECTOR));
       int ___port = ___INT(___ARG2);
       int ___reusep = (___ARG3 != ___FAL);
       ___S32 *___out = ___CAST(___S32*, ___BODY_AS(___ARG4, ___tS32VECTOR));
       ___out[0] = -1; ___out[1] = 0;
       struct sockaddr_storage ___ss;
       socklen_t ___slen = 0;
       int ___fam = AF_INET, ___v6any = 0;
       if (fiber_parse_sockaddr(___host, ___port, 1, &___ss, &___slen, &___fam, &___v6any)) {
         int ___fd = socket(___fam, SOCK_DGRAM, 0);
         if (___fd >= 0) {
           int ___one = 1;
           (void)setsockopt(___fd, SOL_SOCKET, SO_REUSEADDR, &___one, sizeof(___one));
#ifdef SO_REUSEPORT
           if (___reusep) {
             (void)setsockopt(___fd, SOL_SOCKET, SO_REUSEPORT, &___one, sizeof(___one));
           }
#else
           (void)___reusep;
#endif
#ifdef IPV6_V6ONLY
           if (___v6any) {
             int ___zero = 0;
             (void)setsockopt(___fd, IPPROTO_IPV6, IPV6_V6ONLY, &___zero, sizeof(___zero));
           }
#endif
           if (bind(___fd, (struct sockaddr *)&___ss, ___slen) != 0 ||
               fiber_set_nonblock_and_nosigpipe(___fd) != 0) {
             close(___fd);
           } else {
             struct sockaddr_storage ___bound;
             socklen_t ___blen = sizeof(___bound);
             if (getsockname(___fd, (struct sockaddr *)&___bound, &___blen) == 0) {
               ___out[0] = ___fd;
               ___out[1] = fiber_sockaddr_port(&___bound);
             } else {
               close(___fd);
             }
           }
         }
       }
       ___RESULT = ___VOID;"
      (%io-string->c-u8 host) port reuseport? res-vec)
     res-vec)
   (make-s32vector 2 -1)))

;; Zero-allocation non-blocking UDP sendto (IPv4 & IPv6): parses Scheme host
;; directly into stack char[64] via fiber_parse_sockaddr (zero heap allocation).
(define (%io-c-udp-send-to-nb fd u8 start end host port)
  (macro-if-c-compiled
   (##c-code
    "const ___U8 *___buf = ___CAST(const ___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR)) + ___INT(___ARG3);
     size_t ___len = (size_t)(___INT(___ARG4) - ___INT(___ARG3));
     ___WORD ___hlen = ___INT(___STRINGLENGTH(___ARG5));
     int ___port = ___INT(___ARG6);
     struct sockaddr_storage ___ss;
     socklen_t ___slen = 0;
     int ___fam = AF_INET, ___ok = 0;
     if (___hlen > 0 && ___hlen < 64) {
       char ___hbuf[64];
       for (___WORD ___i = 0; ___i < ___hlen; ___i++) {
         ___hbuf[___i] = (char)___ORD(___STRINGREF(___ARG5, ___FIX(___i)));
       }
       ___hbuf[___hlen] = '\\0';
       ___ok = fiber_parse_sockaddr(___hbuf, ___port, 0, &___ss, &___slen, &___fam, NULL);
     }
     if (!___ok) {
       ___RESULT = ___FIX(-2 - EINVAL);
     } else {
       ssize_t ___n;
       do {
#ifdef MSG_NOSIGNAL
         ___n = sendto(___INT(___ARG1), ___buf, ___len, MSG_NOSIGNAL,
                       (struct sockaddr *)&___ss, ___slen);
#else
         ___n = sendto(___INT(___ARG1), ___buf, ___len, 0,
                       (struct sockaddr *)&___ss, ___slen);
#endif
       } while (___n < 0 && errno == EINTR);
       if (___n >= 0) ___RESULT = ___FIX((int)___n);
       else if (errno == EAGAIN || errno == EWOULDBLOCK) ___RESULT = ___FIX(-1);
       else ___RESULT = ___FIX(-2 - errno);
     }"
    fd u8 start end host port)
   -2))

;; Zero-allocation non-blocking UDP recvfrom (IPv4 & IPv6): writes raw family,
;; port, and address words into carrier-private s32vector(6) `peer-meta`.
(define (%io-c-udp-recv-from-nb fd u8 start end peer-meta)
  (macro-if-c-compiled
   (##c-code
    "___U8 *___buf = ___CAST(___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR)) + ___INT(___ARG3);
     size_t ___len = (size_t)(___INT(___ARG4) - ___INT(___ARG3));
     ___S32 *___meta = ___CAST(___S32*, ___BODY_AS(___ARG5, ___tS32VECTOR));
     struct sockaddr_storage ___src;
     socklen_t ___slen = sizeof(___src);
     ssize_t ___n;
     do {
       ___n = recvfrom(___INT(___ARG1), ___buf, ___len, 0,
                       (struct sockaddr *)&___src, &___slen);
     } while (___n < 0 && errno == EINTR);
     if (___n >= 0) {
       if (___src.ss_family == AF_INET6) {
         const struct sockaddr_in6 *___s6 = (const struct sockaddr_in6 *)&___src;
         uint32_t ___w[4];
         memcpy(___w, &___s6->sin6_addr, 16);
         ___meta[0] = 6;
         ___meta[1] = (___S32)ntohs(___s6->sin6_port);
         ___meta[2] = (___S32)___w[0];
         ___meta[3] = (___S32)___w[1];
         ___meta[4] = (___S32)___w[2];
         ___meta[5] = (___S32)___w[3];
       } else {
         const struct sockaddr_in *___s4 = (const struct sockaddr_in *)&___src;
         ___meta[0] = 4;
         ___meta[1] = (___S32)ntohs(___s4->sin_port);
         ___meta[2] = (___S32)___s4->sin_addr.s_addr;
       }
       ___RESULT = ___FIX((int)___n);
     } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    fd u8 start end peer-meta)
   -2))

;; Cold-path IPv4/IPv6 formatter (called only on peer-cache miss).
(define (%io-c-ip-meta->string peer-meta)
  (macro-if-c-compiled
   (let* ((u8 (make-u8vector 64 0))
          (n (##c-code
              "const ___S32 *___meta = ___CAST(const ___S32*, ___BODY_AS(___ARG1, ___tS32VECTOR));
               char *___pbuf = ___CAST(char*, ___BODY_AS(___ARG2, ___tU8VECTOR));
               if (___meta[0] == 6) {
                 struct in6_addr ___a6;
                 uint32_t ___w[4];
                 ___w[0] = (uint32_t)___meta[2];
                 ___w[1] = (uint32_t)___meta[3];
                 ___w[2] = (uint32_t)___meta[4];
                 ___w[3] = (uint32_t)___meta[5];
                 memcpy(&___a6, ___w, 16);
                 if (inet_ntop(AF_INET6, &___a6, ___pbuf, INET6_ADDRSTRLEN) != NULL) {
                   ___RESULT = ___FIX((int)strlen(___pbuf));
                 } else {
                   ___RESULT = ___FIX(0);
                 }
               } else {
                 struct in_addr ___ia;
                 ___ia.s_addr = (uint32_t)___meta[2];
                 if (inet_ntop(AF_INET, &___ia, ___pbuf, INET_ADDRSTRLEN) != NULL) {
                   ___RESULT = ___FIX((int)strlen(___pbuf));
                 } else {
                   ___RESULT = ___FIX(0);
                 }
               }"
              peer-meta u8)))
     (%io-c-u8->string u8 n))
   "0.0.0.0"))

;; Connected UDP C primitives (IPv4 & IPv6 connect, zero-sockaddr send/recv).
(define (%io-c-udp-connect! fd host port)
  (macro-if-c-compiled
   (##c-code
    "___WORD ___hlen = ___INT(___STRINGLENGTH(___ARG2));
     int ___port = ___INT(___ARG3);
     struct sockaddr_storage ___ss;
     socklen_t ___slen = 0;
     int ___fam = AF_INET, ___ok = 0;
     if (___hlen > 0 && ___hlen < 64) {
       char ___hbuf[64];
       for (___WORD ___i = 0; ___i < ___hlen; ___i++) {
         ___hbuf[___i] = (char)___ORD(___STRINGREF(___ARG2, ___FIX(___i)));
       }
       ___hbuf[___hlen] = '\\0';
       ___ok = fiber_parse_sockaddr(___hbuf, ___port, 0, &___ss, &___slen, &___fam, NULL);
     }
     if (!___ok) {
       ___RESULT = ___FIX(-2 - EINVAL);
     } else if (connect(___INT(___ARG1), (struct sockaddr *)&___ss, ___slen) == 0) {
       ___RESULT = ___FIX(0);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    fd host port)
   -2))

(define (%io-c-udp-send-nb fd u8 start end)
  (macro-if-c-compiled
   (##c-code
    "const ___U8 *___buf = ___CAST(const ___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR)) + ___INT(___ARG3);
     size_t ___len = (size_t)(___INT(___ARG4) - ___INT(___ARG3));
     ssize_t ___n;
     do {
#ifdef MSG_NOSIGNAL
       ___n = send(___INT(___ARG1), ___buf, ___len, MSG_NOSIGNAL);
#else
       ___n = send(___INT(___ARG1), ___buf, ___len, 0);
#endif
     } while (___n < 0 && errno == EINTR);
     if (___n >= 0) ___RESULT = ___FIX((int)___n);
     else if (errno == EAGAIN || errno == EWOULDBLOCK) ___RESULT = ___FIX(-1);
     else ___RESULT = ___FIX(-2 - errno);"
    fd u8 start end)
   -2))

(define (%io-c-udp-recv-nb fd u8 start end)
  (macro-if-c-compiled
   (##c-code
    "___U8 *___buf = ___CAST(___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR)) + ___INT(___ARG3);
     size_t ___len = (size_t)(___INT(___ARG4) - ___INT(___ARG3));
     ssize_t ___n;
     do {
       ___n = recv(___INT(___ARG1), ___buf, ___len, 0);
     } while (___n < 0 && errno == EINTR);
     if (___n >= 0) ___RESULT = ___FIX((int)___n);
     else if (errno == EAGAIN || errno == EWOULDBLOCK) ___RESULT = ___FIX(-1);
     else ___RESULT = ___FIX(-2 - errno);"
    fd u8 start end)
   -2))

;; Fused single-C-call Dekker peek_gen(ACQUIRE) + non-blocking UDP ops.
;; Snapshots C-slab r_gen/w_gen BEFORE the syscall; stores seen_gen (fixnum)
;; into ctx.picked-n (slot 16) ONLY on EAGAIN (-1).
(define (%io-c-udp-send-to-gen-nb pvec fd u8 start end host port ctx)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG2);
     int ___seen = -1;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___fd, 0);
       if (___st) ___seen = (int)(__atomic_load_n(&___st->w_gen, __ATOMIC_ACQUIRE) & 0x3fffffffu);
     }
     const ___U8 *___buf = ___CAST(const ___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR)) + ___INT(___ARG4);
     size_t ___len = (size_t)(___INT(___ARG5) - ___INT(___ARG4));
     ___WORD ___hlen = ___INT(___STRINGLENGTH(___ARG6));
     int ___port = ___INT(___ARG7);
     struct sockaddr_storage ___ss;
     socklen_t ___slen = 0;
     int ___fam = AF_INET, ___ok = 0;
     if (___hlen > 0 && ___hlen < 64) {
       char ___hbuf[64];
       for (___WORD ___i = 0; ___i < ___hlen; ___i++) {
         ___hbuf[___i] = (char)___ORD(___STRINGREF(___ARG6, ___FIX(___i)));
       }
       ___hbuf[___hlen] = '\\0';
       if (___hlen == 9 && memcmp(___hbuf, \"127.0.0.1\", 9) == 0) {
         struct sockaddr_in *___s4 = (struct sockaddr_in *)&___ss;
         memset(___s4, 0, sizeof(*___s4));
         ___s4->sin_family = AF_INET;
         ___s4->sin_port = htons((uint16_t)___port);
         ___s4->sin_addr.s_addr = htonl(INADDR_LOOPBACK);
         ___slen = sizeof(*___s4);
         ___ok = 1;
       } else {
         ___ok = fiber_parse_sockaddr(___hbuf, ___port, 0, &___ss, &___slen, &___fam, NULL);
       }
     }
     if (!___ok) {
       ___RESULT = ___FIX(-2 - EINVAL);
     } else {
       ssize_t ___n;
       do {
#ifdef MSG_NOSIGNAL
         ___n = sendto(___fd, ___buf, ___len, MSG_NOSIGNAL,
                       (struct sockaddr *)&___ss, ___slen);
#else
         ___n = sendto(___fd, ___buf, ___len, 0,
                       (struct sockaddr *)&___ss, ___slen);
#endif
       } while (___n < 0 && errno == EINTR);
       if (___n >= 0) {
         ___RESULT = ___FIX((int)___n);
       } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
         ___WORD *___cf = ___BODY_AS(___ARG8, ___tSTRUCTURE);
         if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
           ___GC_WRITE_BARRIER(___ps, ___ARG8, &___cf[16], ___FIX(___seen));
         }
         ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
         ___RESULT = ___FIX(-1);
       } else {
         ___RESULT = ___FIX(-2 - errno);
       }
     }"
    pvec fd u8 start end host port ctx)
   -2))

(define (%io-c-udp-send-to-ip4-gen-nb pvec fd u8 start end ip-s32 port ctx)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG2);
     int ___seen = -1;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___fd, 0);
       if (___st) ___seen = (int)(__atomic_load_n(&___st->w_gen, __ATOMIC_ACQUIRE) & 0x3fffffffu);
     }
     const ___U8 *___buf = ___CAST(const ___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR)) + ___INT(___ARG4);
     size_t ___len = (size_t)(___INT(___ARG5) - ___INT(___ARG4));
     struct sockaddr_in ___s4;
     memset(&___s4, 0, sizeof(___s4));
     ___s4.sin_family = AF_INET;
     ___s4.sin_port = htons((uint16_t)___INT(___ARG7));
     ___s4.sin_addr.s_addr = (uint32_t)(int32_t)___INT(___ARG6);
     ssize_t ___n;
     do {
#ifdef MSG_NOSIGNAL
       ___n = sendto(___fd, ___buf, ___len, MSG_NOSIGNAL,
                     (struct sockaddr *)&___s4, sizeof(___s4));
#else
       ___n = sendto(___fd, ___buf, ___len, 0,
                     (struct sockaddr *)&___s4, sizeof(___s4));
#endif
     } while (___n < 0 && errno == EINTR);
     if (___n >= 0) {
       ___RESULT = ___FIX((int)___n);
     } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
       ___WORD *___cf = ___BODY_AS(___ARG8, ___tSTRUCTURE);
       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG8, &___cf[16], ___FIX(___seen));
       }
       ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    pvec fd u8 start end ip-s32 port ctx)
   -2))

(define (%io-c-udp-send-gen-nb pvec fd u8 start end ctx)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG2);
     int ___seen = -1;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___fd, 0);
       if (___st) ___seen = (int)(__atomic_load_n(&___st->w_gen, __ATOMIC_ACQUIRE) & 0x3fffffffu);
     }
     const ___U8 *___buf = ___CAST(const ___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR)) + ___INT(___ARG4);
     size_t ___len = (size_t)(___INT(___ARG5) - ___INT(___ARG4));
     ssize_t ___n;
     do {
#ifdef MSG_NOSIGNAL
       ___n = send(___fd, ___buf, ___len, MSG_NOSIGNAL);
#else
       ___n = send(___fd, ___buf, ___len, 0);
#endif
     } while (___n < 0 && errno == EINTR);
     if (___n >= 0) {
       ___RESULT = ___FIX((int)___n);
     } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
       ___WORD *___cf = ___BODY_AS(___ARG6, ___tSTRUCTURE);
       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG6, &___cf[16], ___FIX(___seen));
       }
       ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    pvec fd u8 start end ctx)
   -2))

(define (%io-c-udp-recv-gen-nb pvec fd u8 start end ctx)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG2);
     int ___seen = -1;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___fd, 0);
       if (___st) ___seen = (int)(__atomic_load_n(&___st->r_gen, __ATOMIC_ACQUIRE) & 0x3fffffffu);
     }
     ___U8 *___buf = ___CAST(___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR)) + ___INT(___ARG4);
     size_t ___len = (size_t)(___INT(___ARG5) - ___INT(___ARG4));
     ssize_t ___n;
     do {
       ___n = recv(___fd, ___buf, ___len, 0);
     } while (___n < 0 && errno == EINTR);
     if (___n >= 0) {
       ___RESULT = ___FIX((int)___n);
     } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
       ___WORD *___cf = ___BODY_AS(___ARG6, ___tSTRUCTURE);
       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG6, &___cf[16], ___FIX(___seen));
       }
       ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    pvec fd u8 start end ctx)
   -2))

(define (%io-c-udp-recv-from-gen-nb pvec fd u8 start end peer-meta ctx)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG2);
     int ___seen = -1;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___fd, 0);
       if (___st) ___seen = (int)(__atomic_load_n(&___st->r_gen, __ATOMIC_ACQUIRE) & 0x3fffffffu);
     }
     ___U8 *___buf = ___CAST(___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR)) + ___INT(___ARG4);
     size_t ___len = (size_t)(___INT(___ARG5) - ___INT(___ARG4));
     ___S32 *___meta = ___CAST(___S32*, ___BODY_AS(___ARG6, ___tS32VECTOR));
     struct sockaddr_storage ___src;
     socklen_t ___slen = sizeof(___src);
     ssize_t ___n;
     do {
       ___n = recvfrom(___fd, ___buf, ___len, 0,
                       (struct sockaddr *)&___src, &___slen);
     } while (___n < 0 && errno == EINTR);
     if (___n >= 0) {
       if (___src.ss_family == AF_INET6) {
         const struct sockaddr_in6 *___s6 = (const struct sockaddr_in6 *)&___src;
         uint32_t ___w[4];
         memcpy(___w, &___s6->sin6_addr, 16);
         ___meta[0] = 6;
         ___meta[1] = (___S32)ntohs(___s6->sin6_port);
         ___meta[2] = (___S32)___w[0];
         ___meta[3] = (___S32)___w[1];
         ___meta[4] = (___S32)___w[2];
         ___meta[5] = (___S32)___w[3];
       } else {
         const struct sockaddr_in *___s4 = (const struct sockaddr_in *)&___src;
         ___meta[0] = 4;
         ___meta[1] = (___S32)ntohs(___s4->sin_port);
         ___meta[2] = (___S32)___s4->sin_addr.s_addr;
       }
       ___RESULT = ___FIX((int)___n);
     } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
       ___WORD *___cf = ___BODY_AS(___ARG7, ___tSTRUCTURE);
       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG7, &___cf[16], ___FIX(___seen));
       }
       ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    pvec fd u8 start end peer-meta ctx)
   -2))

;; Non-blocking Unix Domain Socket C primitives (AF_UNIX SOCK_STREAM)
(define (%io-c-unix-listen path backlog)
  (macro-if-c-compiled
   (##c-code
    "const char *___path = ___CAST(const char*, ___BODY_AS(___ARG1, ___tU8VECTOR));
     int ___backlog = ___INT(___ARG2);
     struct sockaddr_un ___addr;
     size_t ___plen = strlen(___path);
     if (___plen == 0 || ___plen >= sizeof(___addr.sun_path)) {
       ___RESULT = ___FIX(-1);
     } else {
       int ___fd = socket(AF_UNIX, SOCK_STREAM, 0);
       if (___fd < 0) {
         ___RESULT = ___FIX(-2 - errno);
       } else {
         memset(&___addr, 0, sizeof(___addr));
         ___addr.sun_family = AF_UNIX;
         memcpy(___addr.sun_path, ___path, ___plen + 1);
         if (bind(___fd, (struct sockaddr *)&___addr, sizeof(___addr)) != 0 ||
             listen(___fd, ___backlog) != 0 ||
             fiber_set_nonblock_and_nosigpipe(___fd) != 0) {
           int ___err = errno;
           close(___fd);
           ___RESULT = ___FIX(-2 - ___err);
         } else {
           ___RESULT = ___FIX(___fd);
         }
       }
     }"
    (%io-string->c-u8 path) backlog)
   -2))

(define (%io-c-unix-accept-nb listen-fd)
  (macro-if-c-compiled
   (##c-code
    "int ___cfd;
     do {
       ___cfd = accept(___INT(___ARG1), NULL, NULL);
     } while (___cfd < 0 && errno == EINTR);
     if (___cfd >= 0) {
       (void)fiber_set_nonblock_and_nosigpipe(___cfd);
       ___RESULT = ___FIX(___cfd);
     } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    listen-fd)
   -2))

(define (%io-c-unix-connect-nb path)
  (macro-if-c-compiled
   (let ((res-vec (make-s32vector 2 -1)))
     (##c-code
      "const char *___path = ___CAST(const char*, ___BODY_AS(___ARG1, ___tU8VECTOR));
       ___S32 *___out = ___CAST(___S32*, ___BODY_AS(___ARG2, ___tS32VECTOR));
       ___out[0] = -1; ___out[1] = -1;
       struct sockaddr_un ___addr;
       size_t ___plen = strlen(___path);
       if (___plen > 0 && ___plen < sizeof(___addr.sun_path)) {
         int ___fd = socket(AF_UNIX, SOCK_STREAM, 0);
         if (___fd >= 0) {
           if (fiber_set_nonblock_and_nosigpipe(___fd) != 0) {
             ___out[1] = -errno;
             close(___fd);
           } else {
             memset(&___addr, 0, sizeof(___addr));
             ___addr.sun_family = AF_UNIX;
             memcpy(___addr.sun_path, ___path, ___plen + 1);
             int ___rc = connect(___fd, (struct sockaddr *)&___addr, sizeof(___addr));
             if (___rc == 0) {
               ___out[0] = ___fd; ___out[1] = 0;
             } else if (errno == EINPROGRESS) {
               ___out[0] = ___fd; ___out[1] = 1;
             } else {
               ___out[1] = -errno;
               close(___fd);
             }
           }
         }
       } else {
         ___out[1] = -EINVAL;
       }
       ___RESULT = ___VOID;"
      (%io-string->c-u8 path) res-vec)
     res-vec)
   (make-s32vector 2 -1)))

(define (%io-c-unlink! path)
  (macro-if-c-compiled
   (##c-code
    "(void)unlink(___CAST(const char*, ___BODY_AS(___ARG1, ___tU8VECTOR)));
     ___RESULT = ___VOID;"
    (%io-string->c-u8 path))
   #!void))

;; SIMD libc memchr(3) scan on u8vector[start..end) for target byte (0..255).
;; Returns matching index (start <= idx < end) or -1 if not found.
(define (%io-c-u8-memchr u8 start end byte)
  (macro-if-c-compiled
   (##c-code
    "const ___U8 *___base = ___CAST(const ___U8*, ___BODY_AS(___ARG1, ___tU8VECTOR));
     int ___s = ___INT(___ARG2);
     int ___e = ___INT(___ARG3);
     int ___b = ___INT(___ARG4);
     if (___s >= ___e) {
       ___RESULT = ___FIX(-1);
     } else {
       const void *___p = memchr(___base + ___s, ___b, (size_t)(___e - ___s));
       ___RESULT = ___p ? ___FIX((int)((const ___U8*)___p - ___base)) : ___FIX(-1);
     }"
    u8 start end byte)
   (let lp ((i start))
     (cond
       ((fx>= i end) -1)
       ((fx= (u8vector-ref u8 i) byte) i)
       (else (lp (fx+ i 1)))))))

;; Overlap-safe SIMD memmove(3) on u8vector slices.
(define (%io-c-u8-memmove! dst dst-off src src-off len)
  (macro-if-c-compiled
   (##c-code
    "___U8 *___d = ___CAST(___U8*, ___BODY_AS(___ARG1, ___tU8VECTOR)) + ___INT(___ARG2);
     const ___U8 *___s = ___CAST(const ___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR)) + ___INT(___ARG4);
     int ___n = ___INT(___ARG5);
     if (___n > 0) memmove(___d, ___s, (size_t)___n);
     ___RESULT = ___VOID;"
    dst dst-off src src-off len)
   (if (fx> len 0)
       (if (and (eq? dst src) (fx> dst-off src-off))
           (let lp ((i (fx- len 1)))
             (if (fx>= i 0)
                 (begin
                   (u8vector-set! dst (fx+ dst-off i) (u8vector-ref src (fx+ src-off i)))
                   (lp (fx- i 1)))))
           (let lp ((i 0))
             (if (fx< i len)
                 (begin
                   (u8vector-set! dst (fx+ dst-off i) (u8vector-ref src (fx+ src-off i)))
                   (lp (fx+ i 1)))))))))

;; Fast u8vector[start..end) -> Scheme string conversion.
;; Pure-ASCII fast path fills string directly in C (zero intermediate u8vector);
;; falls back to R7RS `utf8->string` for multi-byte UTF-8 sequences.
(define (%io-c-u8-slice->string u8 start end)
  (macro-if-c-compiled
   (let ((len (fx- end start)))
     (if (fx= len 0)
         ""
         (let* ((s (make-string len))
                (ok (##c-code
                     "const ___U8 *___b = ___CAST(const ___U8*, ___BODY_AS(___ARG1, ___tU8VECTOR)) + ___INT(___ARG2);
                      int ___n = ___INT(___ARG3);
                      int ___ok = 1;
                      for (int ___i = 0; ___i < ___n; ___i++) {
                        ___U8 ___c = ___b[___i];
                        if (___EXPECT_FALSE(___c >= 128)) { ___ok = 0; break; }
                        ___STRINGSET(___ARG4, ___FIX(___i), ___CHR(___c));
                      }
                      ___RESULT = ___ok ? ___TRU : ___FAL;"
                     u8 start len s)))
           (if ok s (utf8->string u8 start end)))))
   (utf8->string u8 start end)))

;; Zero-alloc ASCII string -> u8vector[dst-off..) copy in C.
;; Returns #t if all characters were ASCII (< 128) and copied, #f otherwise.
(define (%io-c-string-ascii-into-u8! dst dst-off str)
  (macro-if-c-compiled
   (##c-code
    "___U8 *___d = ___CAST(___U8*, ___BODY_AS(___ARG1, ___tU8VECTOR)) + ___INT(___ARG2);
     int ___n = ___INT(___STRINGLENGTH(___ARG3));
     int ___ok = 1;
     for (int ___i = 0; ___i < ___n; ___i++) {
       ___UCS_4 ___ch = ___ORD(___STRINGREF(___ARG3, ___FIX(___i)));
       if (___ch >= 128) { ___ok = 0; break; }
       ___d[___i] = (___U8)___ch;
     }
     ___RESULT = ___ok ? ___TRU : ___FAL;"
    dst dst-off str)
   #f))

;; Blocking DNS resolution helper (intended to run inside `fiber-spawn-blocking`).
;; family-code: 0=AF_UNSPEC, 4=AF_INET, 6=AF_INET6.
;; Writes newline-separated entries `4:<ip>` / `6:<ip>` into `out-u8`; returns byte length >= 0 or < 0 on error.
(define (%io-c-resolve-host-blocking host family-code out-u8)
  (macro-if-c-compiled
   (##c-code
    "const char *___host = ___CAST(const char*, ___BODY_AS(___ARG1, ___tU8VECTOR));
     int ___fc = ___INT(___ARG2);
     char *___out = ___CAST(char*, ___BODY_AS(___ARG3, ___tU8VECTOR));
     int ___cap = (int)(___U8VECTORLENGTH(___ARG3) >> ___TB);
     struct addrinfo ___hints;
     memset(&___hints, 0, sizeof(___hints));
     ___hints.ai_family = (___fc == 4) ? AF_INET : ((___fc == 6) ? AF_INET6 : AF_UNSPEC);
     ___hints.ai_socktype = SOCK_STREAM;
     struct addrinfo *___res = NULL;
     int ___rc = getaddrinfo(___host, NULL, &___hints, &___res);
     if (___rc != 0) {
       ___RESULT = ___FIX(-1);
     } else {
       int ___pos = 0;
       for (struct addrinfo *___p = ___res; ___p != NULL; ___p = ___p->ai_next) {
         char ___ip[INET6_ADDRSTRLEN];
         int ___af = 0;
         if (___p->ai_family == AF_INET) {
           const struct sockaddr_in *___s4 = (const struct sockaddr_in *)___p->ai_addr;
           if (inet_ntop(AF_INET, &___s4->sin_addr, ___ip, sizeof(___ip)) != NULL) ___af = 4;
         } else if (___p->ai_family == AF_INET6) {
           const struct sockaddr_in6 *___s6 = (const struct sockaddr_in6 *)___p->ai_addr;
           if (inet_ntop(AF_INET6, &___s6->sin6_addr, ___ip, sizeof(___ip)) != NULL) ___af = 6;
         }
         if (___af != 0) {
           int ___iplen = (int)strlen(___ip);
           int ___need = ___iplen + 3;
           if (___pos + ___need <= ___cap) {
             ___out[___pos++] = (___af == 6) ? '6' : '4';
             ___out[___pos++] = ':';
             memcpy(___out + ___pos, ___ip, (size_t)___iplen);
             ___pos += ___iplen;
             ___out[___pos++] = '\\n';
           }
         }
       }
       freeaddrinfo(___res);
       ___RESULT = ___FIX(___pos);
     }"
    (%io-string->c-u8 host) family-code out-u8)
   -1))

;; Spawn child process with piped stdin/stdout/stderr from NUL-delimited packed argv u8vector.
;; Writes out[0]=pid, out[1]=stdin_w, out[2]=stdout_r, out[3]=stderr_r. Returns 0 or -errno.
(define (%io-c-process-spawn packed-u8 argc out-s32)
  (macro-if-c-compiled
   (##c-code
    "char *___buf = ___CAST(char*, ___BODY_AS(___ARG1, ___tU8VECTOR));
     int ___argc = ___INT(___ARG2);
     ___S32 *___out = ___CAST(___S32*, ___BODY_AS(___ARG3, ___tS32VECTOR));
     char **___argv = (char **)malloc((size_t)(___argc + 1) * sizeof(char *));
     if (!___argv) {
       ___RESULT = ___FIX(-ENOMEM);
     } else {
       char *___p = ___buf;
       for (int ___i = 0; ___i < ___argc; ___i++) {
         ___argv[___i] = ___p;
         ___p += strlen(___p) + 1;
       }
       ___argv[___argc] = NULL;
       int ___fds[4];
       int ___rc = fiber_posix_spawn_piped(___argv, ___fds);
       free(___argv);
       ___out[0] = ___fds[0];
       ___out[1] = ___fds[1];
       ___out[2] = ___fds[2];
       ___out[3] = ___fds[3];
       ___RESULT = ___FIX(___rc);
     }"
    packed-u8 argc out-s32)
   -1))

;; Open a reactor-pollable process exit watcher FD (kqueue EVFILT_PROC / Linux pidfd).
;; Returns fd >= 0, -2 if already exited, or -1 for non-blocking WNOHANG fallback.
(define (%io-c-process-watch-open pid)
  (macro-if-c-compiled
   (##c-code "___RESULT = ___FIX(fiber_proc_watch_open(___INT(___ARG1)));" pid)
   -1))

;; Non-blocking check whether the one-shot kernel exit watcher FD has fired NOTE_EXIT / POLLIN.
;; Crucial on Darwin XNU where NOTE_EXIT fires early in exit1() slightly before SZOMB is visible
;; to waitid(WNOHANG): once fired, the caller must not re-park on the spent EV_ONESHOT edge.
(define (%io-c-process-watch-fired? wfd)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG1);
#ifdef FIBER_IO_KQUEUE
     struct kevent ___ev;
     struct timespec ___ts = {0, 0};
     int ___n = kevent(___fd, NULL, 0, &___ev, 1, &___ts);
     ___RESULT = (___n > 0) ? ___TRU : ___FAL;
#elif defined(FIBER_IO_EPOLL)
     struct pollfd ___pfd;
     ___pfd.fd = ___fd;
     ___pfd.events = POLLIN;
     ___pfd.revents = 0;
     int ___n = poll(&___pfd, 1, 0);
     ___RESULT = (___n > 0 && (___pfd.revents & POLLIN)) ? ___TRU : ___FAL;
#else
     (void)___fd;
     ___RESULT = ___FAL;
#endif"
    wfd)
   #f))

;; Non-blocking exit peek via waitid(P_PID, pid, &si, WEXITED | WNOWAIT | WNOHANG).
;; Returns 1 if pid has exited (still pinned as ZOMBIE, unreaped), 0 if still running, -1 on error.
(define (%io-c-process-peek-exited pid)
  (macro-if-c-compiled
   (##c-code
    "siginfo_t ___si;
     memset(&___si, 0, sizeof(___si));
     int ___rc;
     do {
       ___rc = waitid(P_PID, (id_t)___INT(___ARG1), &___si, WEXITED | WNOWAIT | WNOHANG);
     } while (___rc != 0 && errno == EINTR);
     if (___rc == 0) {
       ___RESULT = (___si.si_pid == (pid_t)___INT(___ARG1)) ? ___FIX(1) : ___FIX(0);
     } else {
       ___RESULT = ___FIX(-1);
     }"
    pid)
   1))

;; Non-blocking final reap under proc-lock: returns >= 0 for normal exit code,
;; negative (-sig) for signal termination, or -999 if not yet exited.
(define (%io-c-process-reap-nohang pid)
  (macro-if-c-compiled
   (##c-code
    "int ___st = 0;
     pid_t ___wp;
     do {
       ___wp = waitpid((pid_t)___INT(___ARG1), &___st, WNOHANG);
     } while (___wp < 0 && errno == EINTR);
     if (___wp > 0) {
       if (WIFEXITED(___st)) ___RESULT = ___FIX(WEXITSTATUS(___st));
       else if (WIFSIGNALED(___st)) ___RESULT = ___FIX(-WTERMSIG(___st));
       else ___RESULT = ___FIX(0);
     } else {
       ___RESULT = ___FIX(-999);
     }"
    pid)
   0))

;; Send signal `sig` to `pid` (MUST be called only while holding proc-lock with state == RUNNING).
(define (%io-c-process-kill! pid sig)
  (macro-if-c-compiled
   (##c-code
    "if (kill((pid_t)___INT(___ARG1), ___INT(___ARG2)) == 0) {
       ___RESULT = ___FIX(0);
     } else {
       ___RESULT = ___FIX(-errno);
     }"
    pid sig)
   -1))

;;;============================================================================
