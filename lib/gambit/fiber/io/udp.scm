;;;============================================================================

;;; File: "io/udp.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Non-Blocking Async UDP Sockets (Edge-Triggered Reactor & Native fiber-select)
;;;
;;; Note on UDP semantics: a 0-byte datagram is a valid packet (n = 0), NEVER
;;; EOF. `#!eof` is returned exclusively when the UDP socket has been closed.

(define-type fiber-udp-socket
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000036
  constructor: %make-fiber-udp-socket
  predicate: fiber-udp-socket?
  (fd     %fudp-fd)
  (port   %fudp-port)
  (sched  %fudp-sched)
  (closed %fudp-closed))  ;; fxatom: 0=OPEN, 1=CLOSED

(define (fiber-udp-bind host port)
  (if (not (string? host))
      (error "fiber-udp-bind: expected host string" host))
  (if (or (not (fixnum? port)) (fx< port 0) (fx> port 65535))
      (error "fiber-udp-bind: expected port 0..65535" port))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (res (%io-c-udp-bind host port))
         (fd (s32vector-ref res 0))
         (bport (s32vector-ref res 1)))
    (if (fx< fd 0)
        (error "fiber-udp-bind: failed to bind UDP socket" host port))
    (%io-prearm-fd-mask! sched fd 3)
    (%make-fiber-udp-socket fd bport sched (%make-fxatom 0))))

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
    (let ((closed (%fudp-closed sock)))
      (if (not (fx= (%fxatom-load-acq closed) 0))
          (error "fiber-udp-send-to!: socket is closed" sock)
          (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
                (sched (%fudp-sched sock))
                (fd (%fudp-fd sock)))
            (let lp ()
              (if (not (fx= (%fxatom-load-acq closed) 0))
                  (error "fiber-udp-send-to!: socket is closed" sock)
                  (let* ((seen-gen (%io-peek-gen-acq sched fd #t))
                         (n (%io-c-udp-send-to-nb fd u8 start e host port)))
                    (cond
                      ((fx>= n 0) n)
                      ((fx= n -1)
                       (if (%io-wait-fd-edge! sched fd #t seen-gen deadline closed)
                           (lp)
                           timeout-val))
                      (else
                       (error "fiber-udp-send-to!: sendto failed" (fx- -2 n))))))))))))

;; Receives one UDP datagram into `u8[start..end)`.
;; Returns `(values n peer-host peer-port)` (note: n=0 is a valid 0-byte datagram),
;; `#!eof` if the socket is closed, or `timeout-val` on timeout.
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
    (let ((closed (%fudp-closed sock)))
      (if (not (fx= (%fxatom-load-acq closed) 0))
          #!eof
          (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
                (sched (%fudp-sched sock))
                (fd (%fudp-fd sock))
                (peer-u8 (make-u8vector 16 0))
                (peer-meta (make-s32vector 2 0)))
            (let lp ()
              (if (not (fx= (%fxatom-load-acq closed) 0))
                  #!eof
                  (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
                         (n (%io-c-udp-recv-from-nb fd u8 start e peer-u8 peer-meta)))
                    (cond
                      ((fx>= n 0)
                       (values n
                               (%io-c-u8->string peer-u8 (s32vector-ref peer-meta 0))
                               (s32vector-ref peer-meta 1)))
                      ((fx= n -1)
                       (if (%io-wait-fd-edge! sched fd #f seen-gen deadline closed)
                           (lp)
                           (if (not (fx= (%fxatom-load-acq closed) 0))
                               #!eof
                               timeout-val)))
                      (else
                       (if (not (fx= (%fxatom-load-acq closed) 0))
                           #!eof
                           (error "fiber-udp-recv-from!: recvfrom failed" (fx- -2 n)))))))))))))

;; Non-blocking UDP packet poll for `fiber-select`: returns `#(u8 host port)`
;; (including 0-byte u8vector for valid 0-byte datagrams), `#!eof` iff closed,
;; or `empty` on EAGAIN (reuses carrier 4KB rx scratch buffer).
(define (%fudp-try-recv-packet! sock empty)
  (let ((closed (%fudp-closed sock)))
    (if (not (fx= (%fxatom-load-acq closed) 0))
        #!eof
        (let* ((ctx (%carrier-wctx))
               (ior (and (%worker-ctx? ctx) (%sched-io (%wctx-sched ctx))))
               (scratch (if ior (##vector-ref (%ior-rx-bufs ior) (%wctx-wid ctx)) (make-u8vector 4096)))
               (peer-u8 (make-u8vector 16 0))
               (peer-meta (make-s32vector 2 0))
               (n (%io-c-udp-recv-from-nb (%fudp-fd sock) scratch 0 4096 peer-u8 peer-meta)))
          (cond
            ((fx>= n 0)
             (vector (subu8vector scratch 0 n)
                     (%io-c-u8->string peer-u8 (s32vector-ref peer-meta 0))
                     (s32vector-ref peer-meta 1)))
            ((fx= n -1)
             (if (not (fx= (%fxatom-load-acq closed) 0))
                 #!eof
                 empty))
            (else
             (if (not (fx= (%fxatom-load-acq closed) 0))
                 #!eof
                 (error "fiber-udp-recv-from!: recvfrom failed" (fx- -2 n)))))))))

(define (with-fiber-udp-socket host port proc)
  (if (not (procedure? proc))
      (error "with-fiber-udp-socket: expected procedure" proc))
  (let ((sock (fiber-udp-bind host port)))
    (with-finally
     (lambda () (proc sock))
     (lambda () (fiber-udp-close! sock)))))

;;;============================================================================
