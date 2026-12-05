;;;============================================================================

;;; File: "ffi-proc.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; SIMD Byte-Buffer, DNS Resolution, & Subprocess C FFI Primitives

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
                      int ___i = 0;
#if ___CS == 4
                      ___UCS_4 *___dst = ___CAST(___UCS_4*, ___BODY_AS(___ARG4, ___tSTRING));
                      for (; ___i + 8 <= ___n; ___i += 8) {
                        uint64_t ___w;
                        memcpy(&___w, ___b + ___i, 8);
                        if (___EXPECT_FALSE((___w & 0x8080808080808080ULL) != 0ULL)) { ___ok = 0; break; }
                        for (int ___k = 0; ___k < 8; ___k++) ___dst[___i + ___k] = (___UCS_4)___b[___i + ___k];
                      }
                      if (___ok) {
                        for (; ___i < ___n; ___i++) {
                          ___U8 ___c = ___b[___i];
                          if (___EXPECT_FALSE(___c >= 128)) { ___ok = 0; break; }
                          ___dst[___i] = (___UCS_4)___c;
                        }
                      }
#else
                      for (; ___i + 8 <= ___n; ___i += 8) {
                        uint64_t ___w;
                        memcpy(&___w, ___b + ___i, 8);
                        if (___EXPECT_FALSE((___w & 0x8080808080808080ULL) != 0ULL)) { ___ok = 0; break; }
                        for (int ___k = 0; ___k < 8; ___k++) ___STRINGSET(___ARG4, ___FIX(___i + ___k), ___CHR(___b[___i + ___k]));
                      }
                      if (___ok) {
                        for (; ___i < ___n; ___i++) {
                          ___U8 ___c = ___b[___i];
                          if (___EXPECT_FALSE(___c >= 128)) { ___ok = 0; break; }
                          ___STRINGSET(___ARG4, ___FIX(___i), ___CHR(___c));
                        }
                      }
#endif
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
     int ___i = 0;
#if ___CS == 4
     const ___UCS_4 *___src = ___CAST(const ___UCS_4*, ___BODY_AS(___ARG3, ___tSTRING));
     for (; ___i + 4 <= ___n; ___i += 4) {
       ___UCS_4 ___c0 = ___src[___i];
       ___UCS_4 ___c1 = ___src[___i + 1];
       ___UCS_4 ___c2 = ___src[___i + 2];
       ___UCS_4 ___c3 = ___src[___i + 3];
       if (___EXPECT_FALSE(((___c0 | ___c1 | ___c2 | ___c3) >= 128))) { ___ok = 0; break; }
       ___d[___i]     = (___U8)___c0;
       ___d[___i + 1] = (___U8)___c1;
       ___d[___i + 2] = (___U8)___c2;
       ___d[___i + 3] = (___U8)___c3;
     }
     if (___ok) {
       for (; ___i < ___n; ___i++) {
         ___UCS_4 ___ch = ___src[___i];
         if (___EXPECT_FALSE(___ch >= 128)) { ___ok = 0; break; }
         ___d[___i] = (___U8)___ch;
       }
     }
#else
     for (; ___i + 4 <= ___n; ___i += 4) {
       ___UCS_4 ___c0 = ___ORD(___STRINGREF(___ARG3, ___FIX(___i)));
       ___UCS_4 ___c1 = ___ORD(___STRINGREF(___ARG3, ___FIX(___i + 1)));
       ___UCS_4 ___c2 = ___ORD(___STRINGREF(___ARG3, ___FIX(___i + 2)));
       ___UCS_4 ___c3 = ___ORD(___STRINGREF(___ARG3, ___FIX(___i + 3)));
       if (___EXPECT_FALSE(((___c0 | ___c1 | ___c2 | ___c3) >= 128))) { ___ok = 0; break; }
       ___d[___i]     = (___U8)___c0;
       ___d[___i + 1] = (___U8)___c1;
       ___d[___i + 2] = (___U8)___c2;
       ___d[___i + 3] = (___U8)___c3;
     }
     if (___ok) {
       for (; ___i < ___n; ___i++) {
         ___UCS_4 ___ch = ___ORD(___STRINGREF(___ARG3, ___FIX(___i)));
         if (___EXPECT_FALSE(___ch >= 128)) { ___ok = 0; break; }
         ___d[___i] = (___U8)___ch;
       }
     }
#endif
     ___RESULT = ___ok ? ___TRU : ___FAL;"
    dst dst-off str)
   #f))

;; Out-of-line blocking DNS resolution helper (kept noinline to avoid bloating
;; the monolithic fiber module's hot instruction cache). Handles numeric IPv4
;; and IPv6 literals directly via POSIX inet_pton(3) before calling getaddrinfo(3).
(macro-if-c-compiled
 (c-declare "
#if defined(__GNUC__) || defined(__clang__)
static __attribute__((noinline))
#else
static
#endif
int fiber_resolve_host_raw(const char *host, int fc, char *out, int cap) {
  if (!host || host[0] == '\\0' || !out || cap < 4) return -1;
  {
    struct in_addr a4;
    if (inet_pton(AF_INET, host, &a4) == 1) {
      if (fc == 0 || fc == 4) {
        char ip[INET_ADDRSTRLEN];
        if (inet_ntop(AF_INET, &a4, ip, sizeof(ip)) != NULL) {
          int iplen = (int)strlen(ip);
          int need = iplen + 3;
          if (need <= cap) {
            out[0] = '4';
            out[1] = ':';
            memcpy(out + 2, ip, (size_t)iplen);
            out[2 + iplen] = '\\n';
            return need;
          }
          return 0;
        }
      }
    }
    struct in6_addr a6;
    if (inet_pton(AF_INET6, host, &a6) == 1) {
      if (fc == 0 || fc == 6) {
        char ip[INET6_ADDRSTRLEN];
        if (inet_ntop(AF_INET6, &a6, ip, sizeof(ip)) != NULL) {
          int iplen = (int)strlen(ip);
          int need = iplen + 3;
          if (need <= cap) {
            out[0] = '6';
            out[1] = ':';
            memcpy(out + 2, ip, (size_t)iplen);
            out[2 + iplen] = '\\n';
            return need;
          }
          return 0;
        }
      }
    }
  }
  struct addrinfo hints;
  memset(&hints, 0, sizeof(hints));
  hints.ai_family = (fc == 4) ? AF_INET : ((fc == 6) ? AF_INET6 : AF_UNSPEC);
  hints.ai_socktype = SOCK_STREAM;
  struct addrinfo *res = NULL;
  int rc = getaddrinfo(host, NULL, &hints, &res);
  if (rc != 0) return -1;
  int pos = 0;
  for (struct addrinfo *p = res; p != NULL; p = p->ai_next) {
    char ip[INET6_ADDRSTRLEN];
    int af = 0;
    if (p->ai_family == AF_INET) {
      const struct sockaddr_in *s4 = (const struct sockaddr_in *)p->ai_addr;
      if (inet_ntop(AF_INET, &s4->sin_addr, ip, sizeof(ip)) != NULL) af = 4;
    } else if (p->ai_family == AF_INET6) {
      const struct sockaddr_in6 *s6 = (const struct sockaddr_in6 *)p->ai_addr;
      if (inet_ntop(AF_INET6, &s6->sin6_addr, ip, sizeof(ip)) != NULL) af = 6;
    }
    if (af != 0) {
      int iplen = (int)strlen(ip);
      int need = iplen + 3;
      if (pos + need <= cap) {
        out[pos++] = (af == 6) ? '6' : '4';
        out[pos++] = ':';
        memcpy(out + pos, ip, (size_t)iplen);
        pos += iplen;
        out[pos++] = '\\n';
      }
    }
  }
  freeaddrinfo(res);
  return pos;
}
")
 (begin))

;; Blocking DNS resolution helper (intended to run inside `fiber-spawn-blocking`).
;; family-code: 0=AF_UNSPEC, 4=AF_INET, 6=AF_INET6.
;; Writes newline-separated entries `4:<ip>` / `6:<ip>` into `out-u8`; returns byte length >= 0 or < 0 on error.
(define (%io-c-resolve-host-blocking host family-code out-u8)
  (macro-if-c-compiled
   (let ((hlen (string-length host)))
     (if (fx< hlen 256)
         (let ((rc (##c-code
                    "___WORD ___hlen = ___INT(___STRINGLENGTH(___ARG1));
                     char ___hbuf[256];
                     int ___ascii = 1;
                     for (___WORD ___i = 0; ___i < ___hlen; ___i++) {
                       ___WORD ___ch = ___ORD(___STRINGREF(___ARG1, ___FIX(___i)));
                       if (___ch == 0 || ___ch >= 128) { ___ascii = 0; break; }
                       ___hbuf[___i] = (char)___ch;
                     }
                     ___hbuf[___hlen] = '\\0';
                     if (!___ascii) {
                       ___RESULT = ___FIX(-2);
                     } else {
                       char *___out = ___CAST(char*, ___BODY_AS(___ARG3, ___tU8VECTOR));
                       int ___cap = (int)(___U8VECTORLENGTH(___ARG3) >> ___TB);
                       ___RESULT = ___FIX(fiber_resolve_host_raw(___hbuf, ___INT(___ARG2), ___out, ___cap));
                     }"
                    host family-code out-u8)))
           (if (fx= rc -2)
               (##c-code
                "const char *___host = ___CAST(const char*, ___BODY_AS(___ARG1, ___tU8VECTOR));
                 char *___out = ___CAST(char*, ___BODY_AS(___ARG3, ___tU8VECTOR));
                 int ___cap = (int)(___U8VECTORLENGTH(___ARG3) >> ___TB);
                 ___RESULT = ___FIX(fiber_resolve_host_raw(___host, ___INT(___ARG2), ___out, ___cap));"
                (%io-string->c-u8 host) family-code out-u8)
               rc))
         (##c-code
          "const char *___host = ___CAST(const char*, ___BODY_AS(___ARG1, ___tU8VECTOR));
           char *___out = ___CAST(char*, ___BODY_AS(___ARG3, ___tU8VECTOR));
           int ___cap = (int)(___U8VECTORLENGTH(___ARG3) >> ___TB);
           ___RESULT = ___FIX(fiber_resolve_host_raw(___host, ___INT(___ARG2), ___out, ___cap));"
          (%io-string->c-u8 host) family-code out-u8)))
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
