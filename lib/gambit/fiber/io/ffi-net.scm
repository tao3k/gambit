;;;============================================================================

;;; File: "ffi-net.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Non-Blocking UDP & Unix Domain Socket C FFI Primitives

(macro-if-c-compiled
 (c-declare "
static __attribute__((noinline)) int fiber_udp_send_to_ip4_raw(
    int fd, const uint8_t *buf, size_t len, uint32_t ip_addr, int port) {
  struct sockaddr_in s4;
  memset(&s4, 0, sizeof(s4));
  s4.sin_family = AF_INET;
  s4.sin_port = htons((uint16_t)port);
  s4.sin_addr.s_addr = ip_addr;
  ssize_t n;
  do {
#ifdef MSG_NOSIGNAL
    n = sendto(fd, buf, len, MSG_NOSIGNAL, (struct sockaddr *)&s4, sizeof(s4));
#else
    n = sendto(fd, buf, len, 0, (struct sockaddr *)&s4, sizeof(s4));
#endif
  } while (n < 0 && errno == EINTR);
  if (n >= 0) return (int)n;
  if (errno == EAGAIN || errno == EWOULDBLOCK) return -1;
  return -2 - errno;
}

static __attribute__((noinline)) int fiber_udp_recv_from_raw(
    fiber_io_reactor_t *r, int fd, uint8_t *buf, size_t len,
    int32_t *meta, int *seen_out) {
  int seen = -1;
  fiber_io_fd_state_t *st = r ? fiber_io_fd_state_get(r, fd, 0) : NULL;
  if (st && !fiber_io_st_peek_ready_acq(st, 0, &seen)) {
    if (seen_out) *seen_out = seen;
    return -1;
  }
  struct sockaddr_storage src;
  socklen_t slen = sizeof(src);
  ssize_t n;
  do {
    n = recvfrom(fd, buf, len, 0, (struct sockaddr *)&src, &slen);
  } while (n < 0 && errno == EINTR);
  if (n >= 0) {
    if (src.ss_family == AF_INET6) {
      const struct sockaddr_in6 *s6 = (const struct sockaddr_in6 *)&src;
      uint32_t w[4];
      memcpy(w, &s6->sin6_addr, 16);
      meta[0] = 6;
      meta[1] = (int32_t)ntohs(s6->sin6_port);
      meta[2] = (int32_t)w[0]; meta[3] = (int32_t)w[1];
      meta[4] = (int32_t)w[2]; meta[5] = (int32_t)w[3];
    } else {
      const struct sockaddr_in *s4 = (const struct sockaddr_in *)&src;
      meta[0] = 4;
      meta[1] = (int32_t)ntohs(s4->sin_port);
      meta[2] = (int32_t)s4->sin_addr.s_addr;
    }
    return (int)n;
  }
  if (errno == EAGAIN || errno == EWOULDBLOCK) {
    if (st && seen >= 0) fiber_io_st_clear_ready_at(st, 0, seen);
    if (seen_out) *seen_out = seen;
    return -1;
  }
  return -2 - errno;
}
")
 (begin))

;; Non-blocking UDP socket C primitives (IPv4 & dual-stack IPv6)
(define (%io-c-udp-bind host port reuseport?)
  (macro-if-c-compiled
   (let ((res-vec (make-s32vector 2 -1)))
     (##c-code
      "___WORD ___hlen = ___INT(___STRINGLENGTH(___ARG1));
       int ___port = ___INT(___ARG2);
       int ___reusep = (___ARG3 != ___FAL);
       ___S32 *___out = ___CAST(___S32*, ___BODY_AS(___ARG4, ___tS32VECTOR));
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
      host port reuseport? res-vec)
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
       if (___st) ___seen = fiber_io_st_gen_acq(___st, 1);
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

(define (%io-c-udp-send-to-ip4-nb fd u8 start end ip-s32 port)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG1);
     const ___U8 *___buf = ___CAST(const ___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR)) + ___INT(___ARG3);
     size_t ___len = (size_t)(___INT(___ARG4) - ___INT(___ARG3));
     struct sockaddr_in ___s4;
     memset(&___s4, 0, sizeof(___s4));
     ___s4.sin_family = AF_INET;
     ___s4.sin_port = htons((uint16_t)___INT(___ARG6));
     ___s4.sin_addr.s_addr = (uint32_t)(int32_t)___INT(___ARG5);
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
     if (___n >= 0) ___RESULT = ___FIX((int)___n);
     else if (errno == EAGAIN || errno == EWOULDBLOCK) ___RESULT = ___FIX(-1);
     else ___RESULT = ___FIX(-2 - errno);"
    fd u8 start end ip-s32 port)
   -2))

(define (%io-c-udp-send-to-ip4-gen-nb pvec fd u8 start end ip-s32 port ctx)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG2);
     int ___seen = -1;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___fd, 0);
       if (___st) ___seen = fiber_io_st_gen_acq(___st, 1);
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
       if (___st) ___seen = fiber_io_st_gen_acq(___st, 1);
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
     fiber_io_fd_state_t *___st = NULL;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       ___st = fiber_io_fd_state_get(___r, ___fd, 0);
     }
     if (___st && !fiber_io_st_peek_ready_acq(___st, 0, &___seen)) {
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
         ___n = recv(___fd, ___buf, ___len, 0);
       } while (___n < 0 && errno == EINTR);
       if (___n >= 0) {
         ___RESULT = ___FIX((int)___n);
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

(define (%io-c-udp-recv-from-gen-nb pvec fd u8 start end peer-meta ctx)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG2);
     int ___seen = -1;
     fiber_io_fd_state_t *___st = NULL;
     if (___ARG1 != ___FAL) {
       fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
       ___st = fiber_io_fd_state_get(___r, ___fd, 0);
     }
     if (___st && !fiber_io_st_peek_ready_acq(___st, 0, &___seen)) {
       ___WORD *___cf = ___BODY_AS(___ARG7, ___tSTRUCTURE);
       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG7, &___cf[16], ___FIX(___seen));
       }
       ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
       ___RESULT = ___FIX(-1);
     } else {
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
         if (___st && ___seen >= 0) fiber_io_st_clear_ready_at(___st, 0, ___seen);
         ___WORD *___cf = ___BODY_AS(___ARG7, ___tSTRUCTURE);
         if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
           ___GC_WRITE_BARRIER(___ps, ___ARG7, &___cf[16], ___FIX(___seen));
         }
         ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
         ___RESULT = ___FIX(-1);
       } else {
         ___RESULT = ___FIX(-2 - errno);
       }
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

;;;============================================================================
