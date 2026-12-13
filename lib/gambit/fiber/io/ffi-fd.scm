;;;============================================================================

;;; File: "ffi-fd.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Non-Blocking TCP, Pipe, & File Descriptor C FFI Primitives

;; Non-blocking socket & pipe C primitives (IPv4 & dual-stack IPv6 via fiber_parse_sockaddr)
(define (%io-c-tcp-listen host port backlog reuseport?)
  (macro-if-c-compiled
   (let ((res-vec (make-s32vector 2 -1)))
     (##c-code
      "___WORD ___hlen = ___INT(___STRINGLENGTH(___ARG1));
       int ___port = ___INT(___ARG2);
       int ___backlog = ___INT(___ARG3);
       int ___reusep = (___ARG4 != ___FAL);
       ___S32 *___out = ___CAST(___S32*, ___BODY_AS(___ARG5, ___tS32VECTOR));
       ___out[0] = -1; ___out[1] = 0;
       struct sockaddr_storage ___ss;
       socklen_t ___slen = 0;
       int ___fam = AF_INET, ___v6any = 0, ___ok = 0;
       if (___hlen >= 0 && ___hlen < 64) {
         char ___hbuf[64];
         int ___ascii = 1;
         for (___WORD ___i = 0; ___i < ___hlen; ___i++) {
           ___WORD ___ch = ___ORD(___STRINGREF(___ARG1, ___FIX(___i)));
           if (___ch == 0 || ___ch >= 128) { ___ascii = 0; break; }
           ___hbuf[___i] = (char)___ch;
         }
         ___hbuf[___hlen] = '\\0';
         if (___ascii) ___ok = fiber_parse_sockaddr(___hbuf, ___port, 1, &___ss, &___slen, &___fam, &___v6any);
       }
       if (___ok) {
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
      host port backlog reuseport? res-vec)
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
      "___WORD ___hlen = ___INT(___STRINGLENGTH(___ARG1));
       int ___port = ___INT(___ARG2);
       ___S32 *___out = ___CAST(___S32*, ___BODY_AS(___ARG3, ___tS32VECTOR));
       ___out[0] = -1; ___out[1] = -EINVAL;
       struct sockaddr_storage ___ss;
       socklen_t ___slen = 0;
       int ___fam = AF_INET, ___ok = 0;
       if (___hlen > 0 && ___hlen < 64) {
         char ___hbuf[64];
         int ___ascii = 1;
         for (___WORD ___i = 0; ___i < ___hlen; ___i++) {
           ___WORD ___ch = ___ORD(___STRINGREF(___ARG1, ___FIX(___i)));
           if (___ch == 0 || ___ch >= 128) { ___ascii = 0; break; }
           ___hbuf[___i] = (char)___ch;
         }
         ___hbuf[___hlen] = '\\0';
         if (___ascii) ___ok = fiber_parse_sockaddr(___hbuf, ___port, 0, &___ss, &___slen, &___fam, NULL);
       }
       if (___ok) {
         int ___fd = socket(___fam, SOCK_STREAM, 0);
         if (___fd >= 0) {
           if (fiber_set_nonblock_and_nosigpipe(___fd) != 0) {
             ___out[1] = -errno;
             close(___fd);
           } else {
             int ___rc = connect(___fd, (struct sockaddr *)&___ss, ___slen);
             if (___rc == 0) {
               int ___one = 1;
               (void)setsockopt(___fd, IPPROTO_TCP, TCP_NODELAY, &___one, sizeof(___one));
               ___out[0] = ___fd; ___out[1] = 0;
             } else if (errno == EINPROGRESS) {
               int ___one = 1;
               (void)setsockopt(___fd, IPPROTO_TCP, TCP_NODELAY, &___one, sizeof(___one));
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
      host port res-vec)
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

;; Verifies non-blocking TCP connect completion:
;;   0  : truly connected (SO_ERROR == 0 and getpeername succeeded)
;;  -1  : still connecting (SO_ERROR == 0 but getpeername returned ENOTCONN/EINPROGRESS)
;;  >0  : connect failed with errno
(define (%io-c-fd-connect-status fd)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG1);
     int ___err = 0;
     socklen_t ___len = sizeof(___err);
     if (getsockopt(___fd, SOL_SOCKET, SO_ERROR, &___err, &___len) != 0) {
       ___RESULT = ___FIX(errno);
     } else if (___err != 0) {
       ___RESULT = ___FIX(___err);
     } else {
       struct sockaddr_storage ___peer;
       socklen_t ___plen = sizeof(___peer);
       if (getpeername(___fd, (struct sockaddr *)&___peer, &___plen) == 0) {
         ___RESULT = ___FIX(0);
       } else if (errno == ENOTCONN || errno == EINPROGRESS) {
         ___RESULT = ___FIX(-1);
       } else {
         ___RESULT = ___FIX(errno);
       }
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
       do {
         ___n = read(___fd, ___buf, ___len);
       } while (___n < 0 && errno == EINTR);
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
    pvec fd u8 start end ctx)
   -2))

(define (%io-c-fd-write-gen-nb pvec fd u8 start end ctx)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG2);
     int ___seen = -1, ___ready = 1;
     fiber_io_fd_state_t *___st = NULL;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       ___st = fiber_io_fd_state_get(___r, ___fd, 0);
       if (___st) ___ready = fiber_io_st_peek_ready_acq(___st, 1, &___seen);
     }
     if (!___ready) {
       ___WORD *___cf = ___BODY_AS(___ARG6, ___tSTRUCTURE);
       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG6, &___cf[16], ___FIX(___seen));
       }
       ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
       ___RESULT = ___FIX(-1);
     } else {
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
         if (___st && ___seen >= 0) fiber_io_st_clear_ready_at(___st, 1, ___seen);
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
    pvec fd u8 start end ctx)
   -2))

(define (%io-c-fd-read-exact-gen-nb pvec fd u8 start end ctx)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG2);
     int ___seen = -1, ___ready = 1;
     fiber_io_fd_state_t *___st = NULL;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       ___st = fiber_io_fd_state_get(___r, ___fd, 0);
       if (___st) ___ready = fiber_io_st_peek_ready_acq(___st, 0, &___seen);
     }
     int ___tot = 0;
     int ___rc = 0;
     if (!___ready) {
       ___rc = -1;
     } else {
       ___U8 *___base = ___CAST(___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR));
       int ___pos = ___INT(___ARG4);
       int ___end = ___INT(___ARG5);
       while (___pos < ___end) {
         if (___tot > 0 && ___st && !fiber_io_st_peek_ready_acq(___st, 0, &___seen)) break;
         ssize_t ___n;
         do {
           ___n = read(___fd, ___base + ___pos, (size_t)(___end - ___pos));
         } while (___n < 0 && errno == EINTR);
         if (___n > 0) {
           if (___st && ___seen >= 0) fiber_io_st_consume_read(___st, ___seen, ___n, (size_t)(___end - ___pos));
           ___pos += (int)___n;
           ___tot += (int)___n;
         } else if (___n == 0) {
           break;
         } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
           if (___st && ___seen >= 0) fiber_io_st_clear_ready_at(___st, 0, ___seen);
           if (___tot == 0) ___rc = -1;
           break;
         } else {
           if (___tot == 0) ___rc = -2 - errno;
           break;
         }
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
     int ___seen = -1, ___ready = 1;
     fiber_io_fd_state_t *___st = NULL;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       ___st = fiber_io_fd_state_get(___r, ___fd, 0);
       if (___st) ___ready = fiber_io_st_peek_ready_acq(___st, 1, &___seen);
     }
     int ___tot = 0;
     int ___rc = 0;
     if (!___ready) {
       ___rc = -1;
     } else {
       const ___U8 *___base = ___CAST(const ___U8*, ___BODY_AS(___ARG3, ___tU8VECTOR));
       int ___pos = ___INT(___ARG4);
       int ___end = ___INT(___ARG5);
       while (___pos < ___end) {
         if (___tot > 0 && ___st && !fiber_io_st_peek_ready_acq(___st, 1, &___seen)) break;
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
           if (___st && ___seen >= 0) fiber_io_st_clear_ready_at(___st, 1, ___seen);
           if (___tot == 0) ___rc = -1;
           break;
         } else {
           if (___tot == 0) ___rc = -2 - errno;
           break;
         }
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
            if (___dst && !fiber_io_st_peek_ready_acq(___dst, 1, &___seen)) {
              ___rc = -2; ___done = 1; break;
            }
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
              if (___dst && ___seen >= 0) fiber_io_st_clear_ready_at(___dst, 1, ___seen);
              ___rc = -2; ___done = 1; break;
            } else {
              ___rc = -10000 - errno; ___done = 1; break;
            }
          }
          if (___done) break;
          ___rpos = 0;
        }
        if (___sst && !fiber_io_st_peek_ready_acq(___sst, 0, &___seen)) {
          ___rc = -1; ___done = 1; break;
        }
        ssize_t ___rn;
        do {
          ___rn = read(___sfd, ___buf, (size_t)___cap);
        } while (___rn < 0 && errno == EINTR);
        if (___rn > 0) {
          if (___sst && ___seen >= 0) fiber_io_st_consume_read(___sst, ___seen, ___rn, (size_t)___cap);
          ___rpos = 0;
          ___rlen = (int)___rn;
        } else if (___rn == 0) {
          ___rc = 0; ___done = 1; break;
        } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
          if (___sst && ___seen >= 0) fiber_io_st_clear_ready_at(___sst, 0, ___seen);
          ___rc = -1; ___done = 1; break;
        } else {
          ___rc = -10 - errno; ___done = 1; break;
        }
      }
     if (!___done) {
       while (___rlen > 0) {
         if (___dst && !fiber_io_st_peek_ready_acq(___dst, 1, &___seen)) {
           ___rc = -2; break;
         }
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
           if (___dst && ___seen >= 0) fiber_io_st_clear_ready_at(___dst, 1, ___seen);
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
         (void)fiber_set_nonblock_cloexec(___p[0]);
         (void)fiber_set_nonblock_cloexec(___p[1]);
         ___out[0] = ___p[0]; ___out[1] = ___p[1];
       } else {
         ___out[0] = -1; ___out[1] = -1;
       }
       ___RESULT = ___VOID;"
      v)
     v)
   (make-s32vector 2 -1)))

;; Out-of-line single-fiber dual-direction non-blocking copy engine.
;; State s32vector(12):
;;   [0]=ab_rpos [1]=ab_rlen [2]=ba_rpos [3]=ba_rlen
;;   [4]=ab_done(0=act,1=need_shut,2=done) [5]=ba_done(0=act,1=need_shut,2=done)
;;   [6]=ab_delta [7]=ba_delta
;;   [8]=w1_fd_dir [9]=w1_seen [10]=w2_fd_dir [11]=w2_seen
;; Returns: 0=both done, 1=budget hit, 2=ab EOF(shutdown b), 3=ba EOF(shutdown a),
;;          4=wait 1 FD ([8..9]), 5=wait 2 FDs ([8..11]), <=-1000 read/write error.
(macro-if-c-compiled
 (c-declare "
static inline ssize_t fiber_io_write_raw_nb(int fd, const uint8_t *buf, size_t len) {
  ssize_t n;
  do {
#if defined(MSG_NOSIGNAL) && !defined(SO_NOSIGPIPE)
    n = send(fd, buf, len, MSG_NOSIGNAL);
    if (n < 0 && errno == ENOTSOCK) n = write(fd, buf, len);
#else
    n = write(fd, buf, len);
#endif
  } while (n < 0 && errno == EINTR);
  return n;
}

static int fiber_io_bidir_step_c(fiber_io_reactor_t *r, int fda, int fdb,
                                 uint8_t *buf_ab, uint8_t *buf_ba, int cap,
                                 int32_t *st) {
  int ab_rpos = (int)st[0], ab_rlen = (int)st[1];
  int ba_rpos = (int)st[2], ba_rlen = (int)st[3];
  int ab_done = (int)st[4], ba_done = (int)st[5];
  int ab_tot = 0, ba_tot = 0;
  fiber_io_fd_state_t *sta = r ? fiber_io_fd_state_get(r, fda, 0) : NULL;
  fiber_io_fd_state_t *stb = r ? fiber_io_fd_state_get(r, fdb, 0) : NULL;
  int rc = 1;
  int w1_fd = -1, w1_wr = 0, w1_seen = -1;
  int w2_fd = -1, w2_wr = 0, w2_seen = -1;
  int ab_skip = 0, ba_skip = 0;
  int ab_wfd = -1, ab_wwr = 0, ab_wseen = -1;
  int ba_wfd = -1, ba_wwr = 0, ba_wseen = -1;
  for (int iter = 0; iter < 16 && (ab_tot + ba_tot) < 1048576; iter++) {
    int progress = 0;
    if (ab_done == 0 && !ab_skip) {
      if (ab_rlen == 0) {
        int s = -1;
        if (sta && !fiber_io_st_peek_ready_acq(sta, 0, &s)) {
          ab_skip = 1; ab_wfd = fda; ab_wwr = 0; ab_wseen = s;
        } else {
          ssize_t rn;
          do { rn = read(fda, buf_ab, (size_t)cap); } while (rn < 0 && errno == EINTR);
          if (rn > 0) {
            if (sta && s >= 0) fiber_io_st_consume_read(sta, s, rn, (size_t)cap);
            ab_rpos = 0; ab_rlen = (int)rn; progress = 1;
          } else if (rn == 0) {
            ab_done = 1; rc = 2; goto out;
          } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
            if (sta) fiber_io_st_clear_ready_at(sta, 0, s);
            ab_skip = 1; ab_wfd = fda; ab_wwr = 0; ab_wseen = s;
          } else {
            rc = -1000 - errno; goto out;
          }
        }
      }
      while (ab_rlen > 0) {
        int s = -1;
        if (stb && !fiber_io_st_peek_ready_acq(stb, 1, &s)) {
          ab_skip = 1; ab_wfd = fdb; ab_wwr = 1; ab_wseen = s; break;
        }
        ssize_t wn = fiber_io_write_raw_nb(fdb, buf_ab + ab_rpos, (size_t)ab_rlen);
        if (wn > 0) {
          ab_rpos += (int)wn; ab_rlen -= (int)wn; ab_tot += (int)wn; progress = 1;
        } else if (wn == 0) {
          rc = -10000; goto out;
        } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
          if (stb) fiber_io_st_clear_ready_at(stb, 1, s);
          ab_skip = 1; ab_wfd = fdb; ab_wwr = 1; ab_wseen = s; break;
        } else {
          rc = -10000 - errno; goto out;
        }
      }
      if (ab_rlen == 0) ab_rpos = 0;
    }
    if (ba_done == 0 && !ba_skip) {
      if (ba_rlen == 0) {
        int s = -1;
        if (stb && !fiber_io_st_peek_ready_acq(stb, 0, &s)) {
          ba_skip = 1; ba_wfd = fdb; ba_wwr = 0; ba_wseen = s;
        } else {
          ssize_t rn;
          do { rn = read(fdb, buf_ba, (size_t)cap); } while (rn < 0 && errno == EINTR);
          if (rn > 0) {
            if (stb && s >= 0) fiber_io_st_consume_read(stb, s, rn, (size_t)cap);
            ba_rpos = 0; ba_rlen = (int)rn; progress = 1;
          } else if (rn == 0) {
            ba_done = 1; rc = 3; goto out;
          } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
            if (stb) fiber_io_st_clear_ready_at(stb, 0, s);
            ba_skip = 1; ba_wfd = fdb; ba_wwr = 0; ba_wseen = s;
          } else {
            rc = -2000 - errno; goto out;
          }
        }
      }
      while (ba_rlen > 0) {
        int s = -1;
        if (sta && !fiber_io_st_peek_ready_acq(sta, 1, &s)) {
          ba_skip = 1; ba_wfd = fda; ba_wwr = 1; ba_wseen = s; break;
        }
        ssize_t wn = fiber_io_write_raw_nb(fda, buf_ba + ba_rpos, (size_t)ba_rlen);
        if (wn > 0) {
          ba_rpos += (int)wn; ba_rlen -= (int)wn; ba_tot += (int)wn; progress = 1;
        } else if (wn == 0) {
          rc = -20000; goto out;
        } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
          if (sta) fiber_io_st_clear_ready_at(sta, 1, s);
          ba_skip = 1; ba_wfd = fda; ba_wwr = 1; ba_wseen = s; break;
        } else {
          rc = -20000 - errno; goto out;
        }
      }
      if (ba_rlen == 0) ba_rpos = 0;
    }
    if (ab_done == 2 && ba_done == 2) { rc = 0; goto out; }
    if (progress) {
      /* If the opposite direction made progress, opportunistically re-check a
       * stalled direction's readiness bit (1 atomic load, 0 syscalls) so full-duplex
       * pipelining resumes immediately without leaving C or parking. */
      if (ab_skip && ab_done == 0) {
        fiber_io_fd_state_t *wst = ab_wwr ? stb : sta;
        int ns = -1;
        if (wst && ((__atomic_load_n(&wst->armed, __ATOMIC_ACQUIRE) & (ab_wwr ? 2u : 1u)) != 0u) &&
            fiber_io_st_peek_ready_acq(wst, ab_wwr, &ns)) { ab_skip = 0; ab_wfd = -1; }
      }
      if (ba_skip && ba_done == 0) {
        fiber_io_fd_state_t *wst = ba_wwr ? sta : stb;
        int ns = -1;
        if (wst && ((__atomic_load_n(&wst->armed, __ATOMIC_ACQUIRE) & (ba_wwr ? 2u : 1u)) != 0u) &&
            fiber_io_st_peek_ready_acq(wst, ba_wwr, &ns)) { ba_skip = 0; ba_wfd = -1; }
      }
      continue;
    }
    {
      /* Every stalled direction already snapshotted gen_acq strictly before its
       * EAGAIN syscall: return immediately with zero redundant EAGAIN syscalls. */
      int ab_blk = (ab_done == 0 && ab_skip && ab_wfd >= 0);
      int ba_blk = (ba_done == 0 && ba_skip && ba_wfd >= 0);
      if (ab_blk && ba_blk) {
        w1_fd = ab_wfd; w1_wr = ab_wwr; w1_seen = ab_wseen;
        w2_fd = ba_wfd; w2_wr = ba_wwr; w2_seen = ba_wseen;
        rc = 5;
      } else if (ab_blk) {
        w1_fd = ab_wfd; w1_wr = ab_wwr; w1_seen = ab_wseen;
        rc = 4;
      } else if (ba_blk) {
        w1_fd = ba_wfd; w1_wr = ba_wwr; w1_seen = ba_wseen;
        rc = 4;
      } else {
        rc = 0;
      }
      goto out;
    }
  }
out:
  st[0] = (int32_t)ab_rpos; st[1] = (int32_t)ab_rlen;
  st[2] = (int32_t)ba_rpos; st[3] = (int32_t)ba_rlen;
  st[4] = (int32_t)ab_done; st[5] = (int32_t)ba_done;
  st[6] = (int32_t)ab_tot;  st[7] = (int32_t)ba_tot;
  st[8]  = (w1_fd >= 0) ? (int32_t)((w1_fd << 1) | w1_wr) : -1;
  st[9]  = (int32_t)w1_seen;
  st[10] = (w2_fd >= 0) ? (int32_t)((w2_fd << 1) | w2_wr) : -1;
  st[11] = (int32_t)w2_seen;
  return rc;
}
static inline int fiber_io_raw_closed_c(___SCMOBJ fdc, ___SCMOBJ hc) {
  if (fdc != ___FAL &&
      ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(fdc, ___tVECTOR)), 1)) != 0)
    return 1;
  if (hc != ___FAL &&
      ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(hc, ___tVECTOR)), 1)) != 0)
    return 1;
  return 0;
}
") #!void)

;; Fused state-packed bidirectional step: performs atomic closed precheck, runs
;; `fiber_io_bidir_step_c`, and on rc==5 populates reusable `w2info[0..7]` in C
;; with change-guarded GC barriers (zero Scheme vector-set! overhead on steady-state).
(define (%io-c-fd-bidir-step-ctx! pvec bctx)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (___ARG1 != ___FAL)
       ? (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0]
       : NULL;
     ___WORD *___bc = ___BODY_AS(___ARG2, ___tVECTOR);
     int32_t *___st = ___CAST(int32_t*, ___BODY_AS(___bc[14], ___tS32VECTOR));
     ___st[6] = 0; ___st[7] = 0;
     int ___ac = fiber_io_raw_closed_c(___bc[5], ___bc[6]);
     int ___bcl = fiber_io_raw_closed_c(___bc[8], ___bc[9]);
     int ___rc;
     if (___st[4] == 0 && ___st[1] == 0 && ___ac) {
       ___rc = 2;
     } else if (___st[5] == 0 && ___st[3] == 0 && ___bcl) {
       ___rc = 3;
     } else if (___st[4] == 2 && ___st[5] == 2) {
       ___rc = 0;
     } else if (___st[1] > 0 && ___bcl) {
       ___rc = -30001;
     } else if (___st[3] > 0 && ___ac) {
       ___rc = -30002;
     } else {
       ___WORD ___fda = ___INT(___bc[2]);
       ___rc = fiber_io_bidir_step_c(
         ___r, (int)___fda, (int)___INT(___bc[3]),
         ___CAST(uint8_t*, ___BODY_AS(___bc[11], ___tU8VECTOR)),
         ___CAST(uint8_t*, ___BODY_AS(___bc[12], ___tU8VECTOR)),
         (int)___INT(___bc[13]), ___st);
       if (___rc == 5) {
         ___SCMOBJ ___w2o = ___bc[16];
         ___WORD *___w2 = ___BODY_AS(___w2o, ___tVECTOR);
         ___WORD ___d1 = (___WORD)___st[8], ___fd1 = ___d1 >> 1;
         ___WORD ___d2 = (___WORD)___st[10], ___fd2 = ___d2 >> 1;
         ___SCMOBJ ___cl1 = (___fd1 == ___fda) ? ___bc[7] : ___bc[10];
         ___SCMOBJ ___cl2 = (___fd2 == ___fda) ? ___bc[7] : ___bc[10];
         ___w2[0] = ___FIX(___fd1);
         ___w2[1] = (___d1 & 1) ? ___TRU : ___FAL;
         ___w2[2] = ___FIX(___st[9]);
         if (___w2[3] != ___cl1) { ___GC_WRITE_BARRIER(___ps, ___w2o, &___w2[3], ___cl1); ___w2[3] = ___cl1; }
         ___w2[4] = ___FIX(___fd2);
         ___w2[5] = (___d2 & 1) ? ___TRU : ___FAL;
         ___w2[6] = ___FIX(___st[11]);
         if (___w2[7] != ___cl2) { ___GC_WRITE_BARRIER(___ps, ___w2o, &___w2[7], ___cl2); ___w2[7] = ___cl2; }
       }
     }
     ___RESULT = ___FIX(___rc);"
    pvec bctx)
   -1))

;;;============================================================================
