;;;============================================================================

;;; File: "io/udp.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Non-Blocking Async UDP Sockets (Edge-Triggered Reactor, Zero-Alloc Peer
;;; Cache, Connected UDP Send/Recv & Native fiber-select)
;;;
;;; Note on UDP semantics: a 0-byte datagram is a valid packet (n = 0), NEVER
;;; EOF. `#!eof` is returned exclusively when the UDP socket has been closed.

(define-type fiber-udp-socket
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000036
  constructor: %make-fiber-udp-socket
  predicate: fiber-udp-socket?
  (fd         %fudp-fd)
  (port       %fudp-port)
  (sched      %fudp-sched)
  (closed     %fudp-closed)      ;; fxatom: 0=OPEN, 1=CLOSED
  (peer-cache %fudp-peer-cache)) ;; 1-slot objbox: #f or immutable #(4 ip s) / #(6 w0 w1 w2 w3 s)

;; Lock-free single-pointer immutable IPv4/IPv6 peer host cache (zero-tear under ARM64/PSO).
(define (%fudp-resolve-peer-host! sock peer-meta)
  (let* ((box (%fudp-peer-cache sock))
         (cached (%objbox-load-acq box))
         (af (s32vector-ref peer-meta 0)))
    (if (fx= af 4)
        (let ((ip-s32 (s32vector-ref peer-meta 2)))
          (if (and cached
                   (fx= (vector-ref cached 0) 4)
                   (= (vector-ref cached 1) ip-s32))
              (vector-ref cached 2)
              (let ((s (%io-c-ip-meta->string peer-meta)))
                (%objbox-store-rel! box (vector 4 ip-s32 s))
                s)))
        (let ((w0 (s32vector-ref peer-meta 2))
              (w1 (s32vector-ref peer-meta 3))
              (w2 (s32vector-ref peer-meta 4))
              (w3 (s32vector-ref peer-meta 5)))
          (if (and cached
                   (fx= (vector-ref cached 0) 6)
                   (= (vector-ref cached 1) w0)
                   (= (vector-ref cached 2) w1)
                   (= (vector-ref cached 3) w2)
                   (= (vector-ref cached 4) w3))
              (vector-ref cached 5)
              (let ((s (%io-c-ip-meta->string peer-meta)))
                (%objbox-store-rel! box (vector 6 w0 w1 w2 w3 s))
                s))))))

(define (fiber-udp-bind host port #!optional (reuseport? #f))
  (if (not (string? host))
      (error "fiber-udp-bind: expected host string" host))
  (if (or (not (fixnum? port)) (fx< port 0) (fx> port 65535))
      (error "fiber-udp-bind: expected port 0..65535" port))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (res (%io-c-udp-bind host port reuseport?))
         (fd (s32vector-ref res 0))
         (bport (s32vector-ref res 1)))
    (if (fx< fd 0)
        (error "fiber-udp-bind: failed to bind UDP socket" host port))
    (%io-prearm-fd-mask! sched fd 1)
    (%make-fiber-udp-socket fd bport sched (%make-fxatom 0) (vector #f))))

(define (fiber-udp-socket-port sock)
  (if (not (fiber-udp-socket? sock))
      (error "fiber-udp-socket-port: expected fiber-udp-socket" sock))
  (%fudp-port sock))

(define (fiber-udp-socket-closed? sock)
  (if (not (fiber-udp-socket? sock))
      (error "fiber-udp-socket-closed?: expected fiber-udp-socket" sock))
  (not (fx= (%fxatom-load-acq (%fudp-closed sock)) 0)))

(define (fiber-udp-close! sock)
  (if (not (fiber-udp-socket? sock))
      (error "fiber-udp-close!: expected fiber-udp-socket" sock))
  (if (fx= (%fxatom-cas-seq! (%fudp-closed sock) 0 1) 0)
      (%io-close-fd! (%fudp-sched sock) (%fudp-fd sock)))
  #!void)

;; Associate a default remote peer with `sock` (enables zero-sockaddr
;; `fiber-udp-send!` / `fiber-udp-recv!`). ABA-safe via stripe lock.
(define (fiber-udp-connect! sock host port)
  (if (not (fiber-udp-socket? sock))
      (error "fiber-udp-connect!: expected fiber-udp-socket" sock))
  (if (not (string? host))
      (error "fiber-udp-connect!: expected host string" host))
  (if (or (not (fixnum? port)) (fx< port 1) (fx> port 65535))
      (error "fiber-udp-connect!: expected port 1..65535" port))
  (let* ((sched (%fudp-sched sock))
         (fd (%fudp-fd sock))
         (closed (%fudp-closed sock))
         (ior (%sched-ensure-io-reactor! sched))
         (rc 0)
         (was-closed? #f))
    (%io-fd-lock! ior fd)
    (if (not (fx= (%fxatom-load-acq closed) 0))
        (set! was-closed? #t)
        (set! rc (%io-c-udp-connect! fd host port)))
    (%io-fd-unlock! ior fd)
    (if was-closed?
        (error "fiber-udp-connect!: socket is closed" sock))
    (if (fx< rc 0)
        (error "fiber-udp-connect!: connect failed" host port (fx- -2 rc)))
    #!void))

;; Frame-minimal zero-start no-timeout UDP send-to retry loop: only
;; `(sock u8 e host port)` stay live across `%io-wait-fd-edge-fast!`.
(define (%fudp-send-to-0-notimeout! sock u8 e host port)
  (let lp ()
    (let ((closed (%fudp-closed sock)))
      (if (not (fx= (%fxatom-load-acq closed) 0))
          (error "fiber-udp-send-to!: socket is closed" sock)
          (let* ((sched (%fudp-sched sock))
                 (fd (%fudp-fd sock))
                 (pbox (%fudp-peer-cache sock))
                 (cur-ctx (%current-wctx))
                 (ior (%sched-io sched))
                 (pvec (if ior (%ior-ptr-vec ior) #f))
                 (cached (%objbox-load-acq pbox))
                 (n (if (and cached
                             (fx= (vector-ref cached 0) 4)
                             (let ((ch (vector-ref cached 2)))
                               (or (eq? host ch) (string=? host ch)))
                             (fixnum? (vector-ref cached 1)))
                        (%io-c-udp-send-to-ip4-gen-nb pvec fd u8 0 e (vector-ref cached 1) port cur-ctx)
                        (%io-c-udp-send-to-gen-nb pvec fd u8 0 e host port cur-ctx))))
            (cond
              ((fx>= n 0) n)
              ((fx= n -1)
               (let ((seen-gen (%wctx-picked-n cur-ctx)))
                 (%wctx-picked-n-set! cur-ctx #f)
                 (if (%io-wait-fd-edge-fast! (fxior (fxarithmetic-shift-left (%fudp-fd sock) 1) 1)
                                             seen-gen
                                             (%fudp-closed sock))
                     (lp)
                     (if (not (fx= (%fxatom-load-acq (%fudp-closed sock)) 0))
                         (error "fiber-udp-send-to!: socket is closed" sock)
                         #f))))
              (else
               (error "fiber-udp-send-to!: sendto failed" (fx- -2 n)))))))))

;; Timed / non-zero-start / fallback UDP send-to retry loop (strictly acyclic).
(define (%fudp-send-to-slow! sock u8 start e host port timeout-secs timeout-val)
  (let* ((closed (%fudp-closed sock))
         (fd (%fudp-fd sock))
         (pbox (%fudp-peer-cache sock))
         (deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f))
         (sched (%fudp-sched sock))
         (ctx0 (%current-wctx))
         (ior0 (%sched-io sched)))
    (let lp ((cur-ctx ctx0) (pvec (if ior0 (%ior-ptr-vec ior0) #f)))
      (if (not (fx= (%fxatom-load-acq closed) 0))
          (error "fiber-udp-send-to!: socket is closed" sock)
          (let* ((cached (%objbox-load-acq pbox))
                 (n (if (and cached
                             (fx= (vector-ref cached 0) 4)
                             (let ((ch (vector-ref cached 2)))
                               (or (eq? host ch) (string=? host ch)))
                             (fixnum? (vector-ref cached 1)))
                        (%io-c-udp-send-to-ip4-gen-nb pvec fd u8 start e (vector-ref cached 1) port cur-ctx)
                        (%io-c-udp-send-to-gen-nb pvec fd u8 start e host port cur-ctx))))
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
               (error "fiber-udp-send-to!: sendto failed" (fx- -2 n)))))))))

(define (fiber-udp-send-to! sock u8 host port #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-udp-socket? sock))
      (error "fiber-udp-send-to!: expected fiber-udp-socket" sock))
  (if (not (u8vector? u8))
      (error "fiber-udp-send-to!: expected u8vector" u8))
  (if (not (string? host))
      (error "fiber-udp-send-to!: expected host string" host))
  (if (or (not (fixnum? port)) (fx< port 1) (fx> port 65535))
      (error "fiber-udp-send-to!: expected port 1..65535" port))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-udp-send-to!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-udp-send-to!: expected non-negative real timeout or #f" timeout-secs))
    (let* ((closed (%fudp-closed sock))
           (fd (%fudp-fd sock))
           (pbox (%fudp-peer-cache sock))
           (first0 (macro-if-c-compiled
                    (##c-code
                     "if (___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG7, ___tVECTOR)), 1)) != 0) {
                        ___RESULT = ___FIX(-999999);
                      } else {
                        ___SCMOBJ ___c = ___gc_atomic_slot_load(___BODY_AS(___ARG8, ___tVECTOR), 1);
                        int ___hit = 0;
                        uint32_t ___ip4 = 0u;
                        if (___c != ___FAL) {
                          ___WORD *___cv = ___BODY_AS(___c, ___tVECTOR);
                          if (___cv[0] == ___FIX(4) && ___FIXNUMP(___cv[1])) {
                            ___SCMOBJ ___ch = ___cv[2];
                            if (___ch == ___ARG5) {
                              ___hit = 1; ___ip4 = (uint32_t)(int32_t)___INT(___cv[1]);
                            } else if (___STRINGP(___ch) && ___STRINGLENGTH(___ch) == ___STRINGLENGTH(___ARG5)) {
                              ___WORD ___sl = ___INT(___STRINGLENGTH(___ch));
                              int ___eq = 1;
                              for (___WORD ___i = 0; ___i < ___sl; ___i++) {
                                if (___STRINGREF(___ch, ___FIX(___i)) != ___STRINGREF(___ARG5, ___FIX(___i))) { ___eq = 0; break; }
                              }
                              if (___eq) { ___hit = 1; ___ip4 = (uint32_t)(int32_t)___INT(___cv[1]); }
                            }
                          }
                        }
                        if (___hit) {
                          const uint8_t *___buf = ___CAST(const uint8_t*, ___BODY_AS(___ARG2, ___tU8VECTOR)) + ___INT(___ARG3);
                          size_t ___len = (size_t)(___INT(___ARG4) - ___INT(___ARG3));
                          ___RESULT = ___FIX(fiber_udp_send_to_ip4_raw(___INT(___ARG1), ___buf, ___len, ___ip4, ___INT(___ARG6)));
                        } else {
                          ___RESULT = ___FIX(-999998);
                        }
                      }"
                     fd u8 start e host port closed pbox)
                    (if (not (fx= (%fxatom-load-acq closed) 0)) -999999 -999998)))
           (first (if (fx= first0 -999998)
                      (%io-c-udp-send-to-nb fd u8 start e host port)
                      first0)))
      (cond
        ((fx>= first 0) first)
        ((fx= first -999999)
         (error "fiber-udp-send-to!: socket is closed" sock))
        ((fx< first -1)
         (error "fiber-udp-send-to!: sendto failed" (fx- -2 first)))
        ((and (not timeout-secs) (fx= start 0) (macro-if-c-compiled #t #f))
         (%fudp-send-to-0-notimeout! sock u8 e host port))
        (else
         (%fudp-send-to-slow! sock u8 start e host port timeout-secs timeout-val))))))

;; Frame-minimal zero-start no-timeout connected UDP send retry loop:
;; only `(sock u8 e)` stay live across `%io-wait-fd-edge-fast!`.
(define (%fudp-send-0-notimeout! sock u8 e)
  (let lp ()
    (let ((closed (%fudp-closed sock)))
      (if (not (fx= (%fxatom-load-acq closed) 0))
          (error "fiber-udp-send!: socket is closed" sock)
          (let* ((sched (%fudp-sched sock))
                 (fd (%fudp-fd sock))
                 (cur-ctx (%current-wctx))
                 (ior (%sched-io sched))
                 (pvec (if ior (%ior-ptr-vec ior) #f))
                 (n (%io-c-udp-send-gen-nb pvec fd u8 0 e cur-ctx)))
            (cond
              ((fx>= n 0) n)
              ((fx= n -1)
               (let ((seen-gen (%wctx-picked-n cur-ctx)))
                 (%wctx-picked-n-set! cur-ctx #f)
                 (if (%io-wait-fd-edge-fast! (fxior (fxarithmetic-shift-left (%fudp-fd sock) 1) 1)
                                             seen-gen
                                             (%fudp-closed sock))
                     (lp)
                     (if (not (fx= (%fxatom-load-acq (%fudp-closed sock)) 0))
                         (error "fiber-udp-send!: socket is closed" sock)
                         #f))))
              (else
               (error "fiber-udp-send!: send failed" (fx- -2 n)))))))))

;; Timed / non-zero-start / fallback connected UDP send retry loop.
(define (%fudp-send-slow! sock u8 start e timeout-secs timeout-val)
  (let* ((closed (%fudp-closed sock))
         (fd (%fudp-fd sock))
         (deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f))
         (sched (%fudp-sched sock))
         (ctx0 (%current-wctx))
         (ior0 (%sched-io sched)))
    (let lp ((cur-ctx ctx0) (pvec (if ior0 (%ior-ptr-vec ior0) #f)))
      (if (not (fx= (%fxatom-load-acq closed) 0))
          (error "fiber-udp-send!: socket is closed" sock)
          (let ((n (%io-c-udp-send-gen-nb pvec fd u8 start e cur-ctx)))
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
               (error "fiber-udp-send!: send failed" (fx- -2 n)))))))))

;; Send datagram on a connected UDP socket (zero sockaddr / host parsing).
(define (fiber-udp-send! sock u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-udp-socket? sock))
      (error "fiber-udp-send!: expected fiber-udp-socket" sock))
  (if (not (u8vector? u8))
      (error "fiber-udp-send!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-udp-send!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-udp-send!: expected non-negative real timeout or #f" timeout-secs))
    (let ((closed (%fudp-closed sock)))
      (if (not (fx= (%fxatom-load-acq closed) 0))
          (error "fiber-udp-send!: socket is closed" sock)
          (let* ((fd (%fudp-fd sock))
                 (first (%io-c-udp-send-nb fd u8 start e)))
            (cond
              ((fx>= first 0) first)
              ((fx< first -1)
               (error "fiber-udp-send!: send failed" (fx- -2 first)))
              ((and (not timeout-secs) (fx= start 0) (macro-if-c-compiled #t #f))
               (%fudp-send-0-notimeout! sock u8 e))
              (else
               (%fudp-send-slow! sock u8 start e timeout-secs timeout-val))))))))

;; Frame-minimal zero-start no-timeout connected UDP recv loop:
;; only `(sock u8 e)` stay live across `%io-wait-fd-edge-fast!`.
(define (%fudp-recv-0-notimeout! sock u8 e)
  (let lp ()
    (let ((closed (%fudp-closed sock)))
      (if (not (fx= (%fxatom-load-acq closed) 0))
          #!eof
          (let* ((sched (%fudp-sched sock))
                 (fd (%fudp-fd sock))
                 (cur-ctx (%current-wctx))
                 (ior (%sched-io sched))
                 (pvec (if ior (%ior-ptr-vec ior) #f))
                 (n (%io-c-udp-recv-gen-nb pvec fd u8 0 e cur-ctx)))
            (cond
              ((fx>= n 0) n)
              ((fx= n -1)
               (let ((seen-gen (%wctx-picked-n cur-ctx)))
                 (%wctx-picked-n-set! cur-ctx #f)
                 (if (%io-wait-fd-edge-fast! (fxarithmetic-shift-left (%fudp-fd sock) 1)
                                             seen-gen
                                             (%fudp-closed sock))
                     (lp)
                     (if (not (fx= (%fxatom-load-acq (%fudp-closed sock)) 0))
                         #!eof
                         #f))))
              (else
               (if (not (fx= (%fxatom-load-acq (%fudp-closed sock)) 0))
                   #!eof
                   (error "fiber-udp-recv!: recv failed" (fx- -2 n))))))))))

;; Timed / non-zero-start / fallback connected UDP recv loop.
(define (%fudp-recv-slow! sock u8 start e timeout-secs timeout-val)
  (let ((closed (%fudp-closed sock)))
    (if (not (fx= (%fxatom-load-acq closed) 0))
        #!eof
        (let* ((deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f))
               (sched (%fudp-sched sock))
               (fd (%fudp-fd sock))
               (ctx0 (%current-wctx))
               (ior0 (%sched-io sched)))
          (let lp ((cur-ctx ctx0) (pvec (if ior0 (%ior-ptr-vec ior0) #f)))
            (if (not (fx= (%fxatom-load-acq closed) 0))
                #!eof
                (let ((n (%io-c-udp-recv-gen-nb pvec fd u8 start e cur-ctx)))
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
                               #!eof
                               timeout-val))))
                    (else
                     (if (not (fx= (%fxatom-load-acq closed) 0))
                         #!eof
                         (error "fiber-udp-recv!: recv failed" (fx- -2 n))))))))))))

;; Receive datagram on a connected UDP socket (zero sockaddr / peer lookup).
;; Returns n >= 0 (n = 0 is a valid 0-byte datagram), `#!eof` iff closed, or `timeout-val`.
(define (fiber-udp-recv! sock u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-udp-socket? sock))
      (error "fiber-udp-recv!: expected fiber-udp-socket" sock))
  (if (not (u8vector? u8))
      (error "fiber-udp-recv!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-udp-recv!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-udp-recv!: expected non-negative real timeout or #f" timeout-secs))
    (if (and (not timeout-secs) (fx= start 0) (macro-if-c-compiled #t #f))
        (%fudp-recv-0-notimeout! sock u8 e)
        (%fudp-recv-slow! sock u8 start e timeout-secs timeout-val))))

;; Frame-minimal zero-start no-timeout UDP recv-from loop:
;; only `(sock u8 e)` stay live across `%io-wait-fd-edge-fast!`.
(define (%fudp-recv-from-0-notimeout! sock u8 e)
  (let lp ()
    (let* ((sched (%fudp-sched sock))
           (fd (%fudp-fd sock))
           (closed (%fudp-closed sock))
           (pbox (%fudp-peer-cache sock))
           (cur-ctx (%current-wctx))
           (ior (%sched-io sched))
           (pvec (if ior (%ior-ptr-vec ior) #f))
           (peer-meta (if (and ior (eq? (%wctx-sched cur-ctx) sched))
                          (##vector-ref (%ior-peer-bufs ior) (%wctx-wid cur-ctx))
                          (make-s32vector 6 0)))
           (n (macro-if-c-compiled
               (##c-code
                "if (___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG8, ___tVECTOR)), 1)) != 0) {
                   ___RESULT = ___FIX(-999999);
                 } else {
                   fiber_io_reactor_t *___r = (___ARG1 != ___FAL)
                     ? (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0]
                     : NULL;
                   uint8_t *___buf = ___CAST(uint8_t*, ___BODY_AS(___ARG3, ___tU8VECTOR));
                   size_t ___len = (size_t)___INT(___ARG4);
                   int32_t *___meta = ___CAST(int32_t*, ___BODY_AS(___ARG5, ___tS32VECTOR));
                   int ___seen = -1;
                   int ___rc = fiber_udp_recv_from_raw(___r, ___INT(___ARG2), ___buf, ___len, ___meta, &___seen);
                   if (___rc >= 0) {
                     ___WORD *___cf = ___BODY_AS(___ARG6, ___tSTRUCTURE);
                     ___SCMOBJ ___hit = ___FAL;
                     if (___meta[0] == 4) {
                       ___SCMOBJ ___c = ___gc_atomic_slot_load(___BODY_AS(___ARG7, ___tVECTOR), 1);
                       if (___c != ___FAL) {
                         ___WORD *___cv = ___BODY_AS(___c, ___tVECTOR);
                         if (___cv[0] == ___FIX(4) && ___FIXNUMP(___cv[1]) && (int32_t)___INT(___cv[1]) == ___meta[2]) {
                           ___hit = ___cv[2];
                         }
                       }
                     }
                     if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___hit)) {
                       ___GC_WRITE_BARRIER(___ps, ___ARG6, &___cf[16], ___hit);
                     }
                     ___WORD_STORE_RELAXED(&___cf[16], ___hit);
                     ___RESULT = ___FIX(___rc);
                   } else if (___rc == -1) {
                     ___RESULT = (___seen >= -1 && ___seen < 100000000) ? ___FIX(-1000000 - (___seen + 1)) : ___FIX(-1);
                   } else {
                     ___RESULT = ___FIX(___rc);
                   }
                 }"
                pvec fd u8 e peer-meta cur-ctx pbox closed)
               -999999)))
      (cond
        ((fx>= n 0)
         (let ((pport (s32vector-ref peer-meta 1))
               (chost (let ((h (%wctx-picked-n cur-ctx)))
                        (%wctx-picked-n-set! cur-ctx #f)
                        h)))
           (values n (if chost chost (%fudp-resolve-peer-host! sock peer-meta)) pport)))
        ((fx= n -999999) #!eof)
        ((or (fx<= n -1000000) (fx= n -1))
         (let ((seen-gen (if (fx<= n -1000000)
                             (fx- (fx- -1000000 n) 1)
                             (let ((g (%wctx-picked-n cur-ctx)))
                               (%wctx-picked-n-set! cur-ctx #f)
                               g))))
           (if (%io-wait-fd-edge-fast! (fxarithmetic-shift-left (%fudp-fd sock) 1)
                                       seen-gen
                                       (%fudp-closed sock))
               (lp)
               (if (not (fx= (%fxatom-load-acq (%fudp-closed sock)) 0))
                   #!eof
                   #f))))
        (else
         (if (not (fx= (%fxatom-load-acq (%fudp-closed sock)) 0))
             #!eof
             (error "fiber-udp-recv-from!: recvfrom failed" (fx- -2 n))))))))

;; Timed / non-zero-start / fallback UDP recv-from loop.
(define (%fudp-recv-from-slow! sock u8 start e timeout-secs timeout-val)
  (let* ((closed (%fudp-closed sock))
         (deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f))
         (sched (%fudp-sched sock))
         (fd (%fudp-fd sock))
         (ctx0 (%current-wctx))
         (ior0 (%sched-io sched))
         (pbox (%fudp-peer-cache sock)))
    (let lp ((cur-ctx ctx0) (ior ior0))
      (let* ((pvec (if ior (%ior-ptr-vec ior) #f))
             (peer-meta (if (and ior (eq? (%wctx-sched cur-ctx) sched))
                            (##vector-ref (%ior-peer-bufs ior) (%wctx-wid cur-ctx))
                            (make-s32vector 6 0)))
             (n (macro-if-c-compiled
                 (##c-code
                  "if (___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG9, ___tVECTOR)), 1)) != 0) {
                     ___RESULT = ___FIX(-999999);
                   } else {
                     fiber_io_reactor_t *___r = (___ARG1 != ___FAL)
                       ? (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0]
                       : NULL;
                     uint8_t *___buf = ___CAST(uint8_t*, ___BODY_AS(___ARG3, ___tU8VECTOR)) + ___INT(___ARG4);
                     size_t ___len = (size_t)(___INT(___ARG5) - ___INT(___ARG4));
                     int32_t *___meta = ___CAST(int32_t*, ___BODY_AS(___ARG6, ___tS32VECTOR));
                     int ___seen = -1;
                     int ___rc = fiber_udp_recv_from_raw(___r, ___INT(___ARG2), ___buf, ___len, ___meta, &___seen);
                     if (___rc >= 0) {
                       ___WORD *___cf = ___BODY_AS(___ARG7, ___tSTRUCTURE);
                       ___SCMOBJ ___hit = ___FAL;
                       if (___meta[0] == 4) {
                         ___SCMOBJ ___c = ___gc_atomic_slot_load(___BODY_AS(___ARG8, ___tVECTOR), 1);
                         if (___c != ___FAL) {
                           ___WORD *___cv = ___BODY_AS(___c, ___tVECTOR);
                           if (___cv[0] == ___FIX(4) && ___FIXNUMP(___cv[1]) && (int32_t)___INT(___cv[1]) == ___meta[2]) {
                             ___hit = ___cv[2];
                           }
                         }
                       }
                       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___hit)) {
                         ___GC_WRITE_BARRIER(___ps, ___ARG7, &___cf[16], ___hit);
                       }
                       ___WORD_STORE_RELAXED(&___cf[16], ___hit);
                       ___RESULT = ___FIX(___rc);
                     } else if (___rc == -1) {
                       ___RESULT = (___seen >= -1 && ___seen < 100000000) ? ___FIX(-1000000 - (___seen + 1)) : ___FIX(-1);
                     } else {
                       ___RESULT = ___FIX(___rc);
                     }
                   }"
                  pvec fd u8 start e peer-meta cur-ctx pbox closed)
                 (if (not (fx= (%fxatom-load-acq closed) 0))
                     -999999
                     (%io-c-udp-recv-from-gen-nb pvec fd u8 start e peer-meta cur-ctx)))))
        (cond
          ((fx>= n 0)
           (let ((pport (s32vector-ref peer-meta 1))
                 (chost (macro-if-c-compiled
                         (let ((h (%wctx-picked-n cur-ctx)))
                           (%wctx-picked-n-set! cur-ctx #f)
                           h)
                         #f)))
             (values n (if chost chost (%fudp-resolve-peer-host! sock peer-meta)) pport)))
          ((fx= n -999999) #!eof)
          ((or (fx<= n -1000000) (fx= n -1))
           (let ((seen-gen (if (fx<= n -1000000)
                               (fx- (fx- -1000000 n) 1)
                               (let ((g (%wctx-picked-n cur-ctx)))
                                 (%wctx-picked-n-set! cur-ctx #f)
                                 g))))
             (if (%io-wait-fd-edge! sched fd #f seen-gen deadline closed)
                 (lp (%current-wctx) (if ior ior (%sched-io sched)))
                 (if (not (fx= (%fxatom-load-acq closed) 0))
                     #!eof
                     timeout-val))))
          (else
           (if (not (fx= (%fxatom-load-acq closed) 0))
               #!eof
               (error "fiber-udp-recv-from!: recvfrom failed" (fx- -2 n)))))))))

;; Receives one UDP datagram into `u8[start..end)` with zero per-call heap
;; allocation on peer-cache hit. Returns `(values n peer-host peer-port)`
;; (note: n=0 is a valid 0-byte datagram), `#!eof` iff closed, or `timeout-val`.
(define (fiber-udp-recv-from! sock u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-udp-socket? sock))
      (error "fiber-udp-recv-from!: expected fiber-udp-socket" sock))
  (if (not (u8vector? u8))
      (error "fiber-udp-recv-from!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-udp-recv-from!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-udp-recv-from!: expected non-negative real timeout or #f" timeout-secs))
    (if (and (not timeout-secs) (fx= start 0) (macro-if-c-compiled #t #f))
        (%fudp-recv-from-0-notimeout! sock u8 e)
        (%fudp-recv-from-slow! sock u8 start e timeout-secs timeout-val))))

;; Non-blocking UDP packet poll for `fiber-select`: returns `#(u8 host port)`
;; (including 0-byte u8vector for valid 0-byte datagrams), `#!eof` iff closed,
;; or `empty` on EAGAIN (zero heap allocation on EAGAIN using carrier scratch).
(define (%fudp-try-recv-packet! sock empty)
  (let ((closed (%fudp-closed sock)))
    (if (not (fx= (%fxatom-load-acq closed) 0))
        #!eof
        (let* ((ctx (%carrier-wctx))
               (ior (and (%worker-ctx? ctx) (%sched-io (%wctx-sched ctx))))
               (wid (if ior (%wctx-wid ctx) 0))
               (scratch (if ior (##vector-ref (%ior-rx-bufs ior) wid) (make-u8vector 4096)))
               (peer-meta (if ior (##vector-ref (%ior-peer-bufs ior) wid) (make-s32vector 6 0)))
               (n (%io-c-udp-recv-from-nb (%fudp-fd sock) scratch 0 4096 peer-meta)))
          (cond
            ((fx>= n 0)
             (let ((pport (s32vector-ref peer-meta 1)))
               (vector (subu8vector scratch 0 n)
                       (%fudp-resolve-peer-host! sock peer-meta)
                       pport)))
            ((fx= n -1)
             (if (not (fx= (%fxatom-load-acq closed) 0))
                 #!eof
                 empty))
            (else
             (if (not (fx= (%fxatom-load-acq closed) 0))
                 #!eof
                 (error "fiber-udp-recv-from!: recvfrom failed" (fx- -2 n)))))))))

(define (with-fiber-udp-socket host port proc #!optional (reuseport? #f))
  (if (not (procedure? proc))
      (error "with-fiber-udp-socket: expected procedure" proc))
  (let ((sock (fiber-udp-bind host port reuseport?)))
    (with-finally
     (lambda () (proc sock))
     (lambda () (fiber-udp-close! sock)))))

;;;============================================================================
