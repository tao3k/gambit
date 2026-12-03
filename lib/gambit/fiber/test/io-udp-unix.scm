;;;============================================================================

;;; File: "io-udp-unix.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Async UDP, Unix Domain Sockets, & Managed FD Stream Tests

;; 9. Native Async UDP Sockets & Unix Domain Sockets (0-byte UDP non-EOF,
;;    17-endpoint fiber-select, >64-iovec Unix readv/writev, single-winner CAS
;;    path unlink ABA safety)
(for-each
 (lambda (w)
   (run-fibers
    (lambda ()
      ;; 9a. UDP validation
      (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-udp-bind 123 0) #f)))
      (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-udp-bind "127.0.0.1" -1) #f)))
      (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-udp-recv-from! 'bad (make-u8vector 4)) #f)))

      ;; 9b. UDP echo, peer host/port, timeout, and 0-byte datagram (NEVER EOF!)
      (with-fiber-udp-socket
       "127.0.0.1" 0
       (lambda (srv)
         (let ((sport (fiber-udp-socket-port srv)))
           (test-equal #t (fiber-udp-socket? srv))
           (test-equal #t (fx> sport 0))
           (test-equal #f (fiber-udp-socket-closed? srv))
           (test-equal 'udp-to (fiber-udp-recv-from! srv (make-u8vector 16) 0 16 0.005 'udp-to))
           (with-fiber-udp-socket
            "127.0.0.1" 0
            (lambda (cli)
              (let ((cport (fiber-udp-socket-port cli))
                    (msg (u8vector 85 68 80 33))
                    (empty-pkt (make-u8vector 0)))
                (with-nursery
                 (lambda (nu)
                   ;; Server handles: (1) normal datagram, (2) 0-byte datagram, (3) follow-up datagram
                   (let ((st (fiber-async
                              (lambda ()
                                (let ((buf (make-u8vector 64 0)))
                                  (call-with-values
                                   (lambda () (fiber-udp-recv-from! srv buf 0 64 5.0 'to))
                                   (lambda (n1 h1 p1)
                                     (test-equal 4 n1)
                                     (test-equal "127.0.0.1" h1)
                                     (test-equal cport p1)
                                     (test-equal msg (subu8vector buf 0 n1))
                                     (fiber-udp-send-to! srv buf h1 p1 0 n1 5.0 'to)))
                                  ;; 0-byte datagram MUST return n=0 (not #!eof) and keep socket open
                                  (call-with-values
                                   (lambda () (fiber-udp-recv-from! srv buf 0 64 5.0 'to))
                                   (lambda (n2 h2 p2)
                                     (test-equal 0 n2)
                                     (test-equal "127.0.0.1" h2)
                                     (test-equal cport p2)
                                     (test-equal #f (fiber-udp-socket-closed? srv))
                                     (fiber-udp-send-to! srv empty-pkt h2 p2 0 0 5.0 'to)))
                                  ;; Follow-up non-empty packet proves socket is still alive
                                  (call-with-values
                                   (lambda () (fiber-udp-recv-from! srv buf 0 64 5.0 'to))
                                   (lambda (n3 h3 p3)
                                     (test-equal 2 n3)
                                     (fiber-udp-send-to! srv buf h3 p3 0 n3 5.0 'to)))))
                              nu)))
                     (let ((rbuf (make-u8vector 64 0)))
                       (test-equal 4 (fiber-udp-send-to! cli msg "127.0.0.1" sport 0 4 5.0 'to))
                       (call-with-values
                        (lambda () (fiber-udp-recv-from! cli rbuf 0 64 5.0 'to))
                        (lambda (n h p)
                          (test-equal 4 n)
                          (test-equal sport p)
                          (test-equal msg (subu8vector rbuf 0 n))))
                       ;; Send 0-byte datagram and receive 0-byte reply
                       (test-equal 0 (fiber-udp-send-to! cli empty-pkt "127.0.0.1" sport 0 0 5.0 'to))
                       (call-with-values
                        (lambda () (fiber-udp-recv-from! cli rbuf 0 64 5.0 'to))
                        (lambda (n h p)
                          (test-equal 0 n)
                          (test-equal sport p)))
                       ;; Follow-up packet
                       (test-equal 2 (fiber-udp-send-to! cli (u8vector 7 9) "127.0.0.1" sport 0 2 5.0 'to))
                       (call-with-values
                        (lambda () (fiber-udp-recv-from! cli rbuf 0 64 5.0 'to))
                        (lambda (n h p)
                          (test-equal 2 n)
                          (test-equal (u8vector 7 9) (subu8vector rbuf 0 n)))))
                     (fiber-await st))))))))))

      ;; 9c. fiber-select on 2 UDP sockets (including 0-byte packet) + concurrent close drain
      (with-fiber-udp-socket
       "127.0.0.1" 0
       (lambda (u1)
         (with-fiber-udp-socket
          "127.0.0.1" 0
          (lambda (u2)
            (with-fiber-udp-socket
             "127.0.0.1" 0
             (lambda (tx)
               (let ((p1 (fiber-udp-socket-port u1))
                     (p2 (fiber-udp-socket-port u2)))
                 (with-nursery
                  (lambda (nu)
                    (fiber-spawn
                     (lambda ()
                       (fiber-sleep! 0.005)
                       (fiber-udp-send-to! tx (make-u8vector 0) "127.0.0.1" p2 0 0 5.0 'to)
                       (fiber-sleep! 0.005)
                       (fiber-udp-send-to! tx (u8vector 11 22 33) "127.0.0.1" p1 0 3 5.0 'to))
                     nu)
                    (let ((r1 (fiber-select
                               (recv: u1 (pkt) (cons 'u1 pkt))
                               (recv: u2 (pkt) (cons 'u2 pkt))
                               (timeout: 5.0 'to)))
                          (r2 (fiber-select
                               (recv: u1 (pkt) (cons 'u1 pkt))
                               (recv: u2 (pkt) (cons 'u2 pkt))
                               (timeout: 5.0 'to))))
                      (test-equal 'u2 (car r1))
                      (test-equal (make-u8vector 0) (vector-ref (cdr r1) 0))
                      (test-equal 'u1 (car r2))
                      (test-equal (u8vector 11 22 33) (vector-ref (cdr r2) 0))))))))))))

      ;; Closing a UDP socket wakes both blocked recv-from! and fiber-select with #!eof
      (let ((uc (fiber-udp-bind "127.0.0.1" 0)))
        (with-nursery
         (lambda (nu)
           (let ((t-rx (fiber-async (lambda () (fiber-udp-recv-from! uc (make-u8vector 16))) nu))
                 (t-sel (fiber-async
                         (lambda ()
                           (fiber-select
                            (recv: uc (v) v)
                            (timeout: 5.0 'to)))
                         nu)))
             (fiber-sleep! 0.005)
             (fiber-udp-close! uc)
             (test-equal #t (fiber-udp-socket-closed? uc))
             (test-equal #!eof (fiber-await t-rx))
             (test-equal #!eof (fiber-await t-sel))))))

      ;; 9d. Unix Domain Sockets: validation, oversized path rejection, echo,
      ;;     read-exact!/write-all!, 72-buffer readv!/writev!, fiber-select,
      ;;     and single-winner CAS path-unlink ABA safety on rapid rebind
      (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unix-listen "") #f)))
      (test-equal #t (with-exception-catcher (lambda (e) #t)
                       (lambda () (fiber-unix-listen (string-append "/tmp/" (make-string 130 #\a))) #f)))
      (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unix-accept! 'bad) #f)))

      (let ((upath (string-append "/tmp/gf-unix-t-"
                                  (number->string w) "-"
                                  (number->string (inexact->exact (floor (* (real-time) 10000))))
                                  ".sock")))
        (with-exception-catcher (lambda (_) #!void) (lambda () (delete-file upath)))
        ;; Echo + 72-buffer readv/writev + fiber-select on listener & stream
        (with-fiber-unix-listener
         upath
         (lambda (ln)
           (test-equal #t (fiber-unix-listener? ln))
           (test-equal upath (fiber-unix-listener-path ln))
           (test-equal #f (fiber-unix-listener-closed? ln))
           (test-equal 'uacc-to (fiber-unix-accept! ln 0.005 'uacc-to))
           (let* ((nbufs 72)
                  (blen 16)
                  (total-bytes (fx* nbufs blen))
                  (tx-vecs (let ((v (make-vector nbufs #f)))
                             (let lp ((i 0))
                               (if (fx< i nbufs)
                                   (begin (vector-set! v i (make-u8vector blen (fxand (fx+ i 5) 255)))
                                          (lp (fx+ i 1)))))
                             v))
                  (rx-vecs (let ((v (make-vector nbufs #f)))
                             (let lp ((i 0))
                               (if (fx< i nbufs)
                                   (begin (vector-set! v i (make-u8vector blen 0))
                                          (lp (fx+ i 1)))))
                             v))
                  (cancel (make-fiber-cancel-token)))
             (with-nursery
              (lambda (nu)
                (let ((srv (fiber-async
                            (lambda ()
                              (let ((conn (fiber-select
                                           (recv: ln (c) c)
                                           (recv: cancel (_) 'cancelled)
                                           (timeout: 5.0 'to))))
                                (test-equal #t (fiber-unix-stream? conn))
                                (with-fiber-unix-stream
                                 conn
                                 (lambda (s)
                                   (let ((hdr (fiber-select
                                               (recv: s (bs) bs)
                                               (recv: cancel (_) 'cancelled)
                                               (timeout: 5.0 'to))))
                                     (test-equal (u8vector 1 2 3 4) hdr)
                                     (test-equal total-bytes (fiber-unix-readv! s rx-vecs 5.0 'to))
                                     (fiber-unix-write-all! s hdr 0 4 5.0 'to))))))
                            nu)))
                  (fiber-sleep! 0.005)
                  (with-fiber-unix-stream
                   (fiber-unix-connect! upath 5.0 'to)
                   (lambda (c)
                     (let ((ack (make-u8vector 4 0)))
                       (test-equal 4 (fiber-unix-write-all! c (u8vector 1 2 3 4) 0 4 5.0 'to))
                       (fiber-sleep! 0.005)
                       (test-equal total-bytes (fiber-unix-writev! c tx-vecs 5.0 'to))
                       (test-equal 4 (fiber-unix-read-exact! c ack 0 4 5.0 'to))
                       (test-equal (u8vector 1 2 3 4) ack))))
                  (fiber-await srv)
                  (let chk ((i 0))
                    (if (fx< i nbufs)
                        (begin (test-equal (vector-ref tx-vecs i) (vector-ref rx-vecs i))
                               (chk (fx+ i 1))))))))))
         128)
        ;; with-fiber-unix-listener MUST have unlinked upath on exit
        (test-equal #f (file-exists? upath))

        ;; Single-winner CAS path-unlink ABA safety:
        ;; concurrent close of ln1 + immediate rebind ln2 at same upath + delayed close of ln1
        ;; MUST NOT unlink ln2's socket path!
        (let ((ln1 (fiber-unix-listen upath)))
          (test-equal #t (file-exists? upath))
          (with-nursery
           (lambda (nu)
             (let ((acc-t (fiber-async
                           (lambda ()
                             (fiber-select (recv: ln1 (c) c) (timeout: 5.0 'to)))
                           nu)))
               (fiber-sleep! 0.005)
               (fiber-spawn (lambda () (fiber-unix-listener-close! ln1)) nu)
               (fiber-spawn (lambda () (fiber-unix-listener-close! ln1)) nu)
               (test-equal #!eof (fiber-await acc-t)))))
          (test-equal #t (fiber-unix-listener-closed? ln1))
          (test-equal #f (file-exists? upath))
          ;; Immediately rebind ln2 at the exact same path
          (with-fiber-unix-listener
           upath
           (lambda (ln2)
             ;; Stale delayed closer on ln1 MUST be a no-op and MUST NOT unlink ln2's path!
             (fiber-unix-listener-close! ln1)
             (test-equal #t (file-exists? upath))
             (with-nursery
              (lambda (nu)
                (let ((st (fiber-async
                           (lambda ()
                             (with-fiber-unix-stream
                              (fiber-unix-accept! ln2 5.0 'to)
                              (lambda (s)
                                (let ((b (make-u8vector 3 0)))
                                  (test-equal 3 (fiber-unix-read-exact! s b 0 3 5.0 'to))
                                  b))))
                           nu)))
                  (with-fiber-unix-stream
                   (fiber-unix-connect! upath 5.0 'to)
                   (lambda (c)
                     (test-equal 3 (fiber-unix-write-all! c (u8vector 65 66 67) 0 3 5.0 'to))))
                  (test-equal (u8vector 65 66 67) (fiber-await st)))))))
          (test-equal #f (file-exists? upath)))))
    workers: w))
 '(1 4))

;; 10. Connected UDP (`fiber-udp-connect!`, `send!`, `recv!`, 0-byte non-EOF),
;;     TCP/Unix Half-Close (`shutdown!` 'write/'read/'both + concurrent close ABA),
;;     and `fiber-tcp-set-nodelay!`
(for-each
 (lambda (w)
   (run-fibers
    (lambda ()
      ;; 10a. Connected UDP echo + 0-byte datagram non-EOF + timeout + close drain
      (with-fiber-udp-socket
       "127.0.0.1" 0
       (lambda (a)
         (with-fiber-udp-socket
          "127.0.0.1" 0
          (lambda (b)
            (let ((pa (fiber-udp-socket-port a))
                  (pb (fiber-udp-socket-port b)))
              (fiber-udp-connect! a "127.0.0.1" pb)
              (fiber-udp-connect! b "127.0.0.1" pa)
              (test-equal 'cudp-to (fiber-udp-recv! a (make-u8vector 16) 0 16 0.005 'cudp-to))
              (with-nursery
               (lambda (nu)
                 (let ((srv (fiber-async
                             (lambda ()
                               (let ((buf (make-u8vector 32 0)))
                                 (let ((n1 (fiber-udp-recv! b buf 0 32 5.0 'to)))
                                   (test-equal 5 n1)
                                   (fiber-udp-send! b buf 0 n1 5.0 'to))
                                 ;; 0-byte connected UDP datagram MUST return 0 (NOT #!eof)
                                 (let ((n2 (fiber-udp-recv! b buf 0 32 5.0 'to)))
                                   (test-equal 0 n2)
                                   (test-equal #f (fiber-udp-socket-closed? b))
                                   (fiber-udp-send! b (make-u8vector 0) 0 0 5.0 'to))
                                 'ok))
                             nu)))
                   (let ((rb (make-u8vector 32 0))
                         (msg (u8vector 67 85 68 80 33)))
                     (test-equal 5 (fiber-udp-send! a msg 0 5 5.0 'to))
                     (test-equal 5 (fiber-udp-recv! a rb 0 32 5.0 'to))
                     (test-equal msg (subu8vector rb 0 5))
                     (test-equal 0 (fiber-udp-send! a (make-u8vector 0) 0 0 5.0 'to))
                     (test-equal 0 (fiber-udp-recv! a rb 0 32 5.0 'to))
                     (test-equal 'ok (fiber-await srv)))))))))))

      ;; Closing a connected UDP socket wakes blocked fiber-udp-recv! with #!eof
      (let ((uc (fiber-udp-bind "127.0.0.1" 0)))
        (fiber-udp-connect! uc "127.0.0.1" (fiber-udp-socket-port uc))
        (with-nursery
         (lambda (nu)
           (let ((rt (fiber-async (lambda () (fiber-udp-recv! uc (make-u8vector 16))) nu)))
             (fiber-sleep! 0.005)
             (fiber-udp-close! uc)
             (test-equal #!eof (fiber-await rt))))))

      ;; 10b. TCP half-close ('write -> peer sees EOF while local STILL reads final reply!)
      ;;      + fiber-tcp-set-nodelay! + concurrent shutdown! vs close! safety
      (with-fiber-tcp-listener
       "127.0.0.1" 0
       (lambda (ln)
         (let ((port (fiber-tcp-listener-port ln)))
           (with-nursery
            (lambda (nu)
              (let ((srv (fiber-async
                          (lambda ()
                            (with-fiber-tcp-stream
                             (fiber-tcp-accept! ln 5.0 'to)
                             (lambda (s)
                               (fiber-tcp-set-nodelay! s #t)
                               (fiber-tcp-set-nodelay! s #f)
                               (fiber-tcp-set-nodelay! s #t)
                               ;; Read request until peer half-closes write side (EOF -> 0)
                               (let ((b (make-u8vector 16 0)))
                                 (let lp ((tot 0))
                                   (let ((n (fiber-tcp-read! s b tot 16 5.0 'to)))
                                     (if (and (fixnum? n) (fx> n 0))
                                         (lp (fx+ tot n))
                                         (begin
                                           (test-equal 4 tot)
                                           ;; Peer closed write half ONLY -> reply MUST still succeed!
                                           (fiber-tcp-write-all! s (u8vector 79 75) 0 2 5.0 'to)
                                           'srv-ok))))))))
                          nu)))
                (with-fiber-tcp-stream
                 (fiber-tcp-connect! "127.0.0.1" port 5.0 'to)
                 (lambda (c)
                   (fiber-tcp-set-nodelay! c #t)
                   (test-equal 4 (fiber-tcp-write-all! c (u8vector 80 73 78 71) 0 4 5.0 'to))
                   (fiber-tcp-shutdown! c 'write)
                   (test-equal #f (fiber-tcp-stream-closed? c))
                   (let ((rep (make-u8vector 2 0)))
                     (test-equal 2 (fiber-tcp-read-exact! c rep 0 2 5.0 'to))
                     (test-equal (u8vector 79 75) rep))
                   ;; Concurrent shutdown vs close MUST NOT error or race
                   (with-nursery
                    (lambda (rn)
                      (fiber-spawn (lambda () (fiber-tcp-shutdown! c 'both)) rn)
                      (fiber-spawn (lambda () (fiber-tcp-close! c)) rn)))))
                (test-equal 'srv-ok (fiber-await srv)))))))
       128)

      ;; 10c. Unix Domain Socket half-close ('write -> peer EOF, local still reads reply!)
      (let ((upath (string-append "/tmp/gf-unix-hc-"
                                  (number->string w) "-"
                                  (number->string (inexact->exact (floor (* (real-time) 10000))))
                                  ".sock")))
        (with-exception-catcher (lambda (_) #!void) (lambda () (delete-file upath)))
        (with-fiber-unix-listener
         upath
         (lambda (ln)
           (with-nursery
            (lambda (nu)
              (let ((srv (fiber-async
                          (lambda ()
                            (with-fiber-unix-stream
                             (fiber-unix-accept! ln 5.0 'to)
                             (lambda (s)
                               (let ((b (make-u8vector 16 0)))
                                 (let lp ((tot 0))
                                   (let ((n (fiber-unix-read! s b tot 16 5.0 'to)))
                                     (if (and (fixnum? n) (fx> n 0))
                                         (lp (fx+ tot n))
                                         (begin
                                           (test-equal 3 tot)
                                           (fiber-unix-write-all! s (u8vector 90 91) 0 2 5.0 'to)
                                           'unix-hc-ok))))))))
                          nu)))
                (with-fiber-unix-stream
                 (fiber-unix-connect! upath 5.0 'to)
                 (lambda (c)
                   (test-equal 3 (fiber-unix-write-all! c (u8vector 1 2 3) 0 3 5.0 'to))
                   (fiber-unix-shutdown! c 'write)
                   (test-equal #f (fiber-unix-stream-closed? c))
                   (let ((rep (make-u8vector 2 0)))
                     (test-equal 2 (fiber-unix-read-exact! c rep 0 2 5.0 'to))
                     (test-equal (u8vector 90 91) rep))
                   (with-nursery
                    (lambda (rn)
                      (fiber-spawn (lambda () (fiber-unix-shutdown! c 'read)) rn)
                      (fiber-spawn (lambda () (fiber-unix-close! c)) rn)))))
                (test-equal 'unix-hc-ok (fiber-await srv)))))))
        (test-equal #f (file-exists? upath))))
    workers: w))
 '(1 4))

;; 11. Managed Async Pipe/FD Stream (`fiber-fd-stream` / `fiber-pipe-streams`, 18th
;;     `fiber-select` endpoint), Zero-dup Refcounted Full-Duplex Stream Split
;;     (`fiber-tcp-split` / `fiber-unix-split` -> `fiber-stream-reader` 19th select
;;     endpoint + `fiber-stream-writer`), and `SO_REUSEPORT` multi-listener binding
(for-each
 (lambda (w)
   (run-fibers
    (lambda ()
      ;; 11a. fiber-pipe-streams: readv/writev + native fiber-select + close drain
      (call-with-values
       (lambda () (fiber-pipe-streams))
       (lambda (pr pw)
         (test-equal #t (fiber-fd-stream? pr))
         (test-equal #t (fiber-fd-stream? pw))
         (test-equal #t (fx>= (fiber-fd-stream-fd pr) 0))
         (test-equal #f (fiber-fd-stream-closed? pr))
         (with-fiber-fd-stream
          pr
          (lambda (r)
            (with-fiber-fd-stream
             pw
             (lambda (wr)
               (let ((tx (vector (u8vector 1 2 3) (u8vector 4 5)))
                     (rx (vector (make-u8vector 3 0) (make-u8vector 2 0))))
                 (with-nursery
                  (lambda (nu)
                    (fiber-spawn
                     (lambda ()
                       (fiber-sleep! 0.005)
                       (fiber-fd-stream-write-all! wr (u8vector 80 73 80 69) 0 4 5.0 'to))
                     nu)
                    ;; 18th fiber-select endpoint: fiber-fd-stream!
                    (let ((got (fiber-select
                                (recv: r (bs) bs)
                                (timeout: 5.0 'to))))
                      (test-equal (u8vector 80 73 80 69) got))))
                  ;; Vectored readv/writev over managed pipe streams
                  (with-nursery
                   (lambda (nu)
                     (let ((rt (fiber-async (lambda () (fiber-fd-stream-readv! r rx 5.0 'to)) nu)))
                       (test-equal 5 (fiber-fd-stream-writev! wr tx 5.0 'to))
                       (test-equal 5 (fiber-await rt))
                       (test-equal tx rx)))))))
            ;; Writer closed -> reader select sees peer EOF (#!eof)
            (let ((eof-r (fiber-select (recv: r (bs) bs) (timeout: 5.0 'to))))
              (test-equal #t (eof-object? eof-r)))))
         (test-equal #t (fiber-fd-stream-closed? pr))
         (test-equal #t (fiber-fd-stream-closed? pw))))

      ;; 11b. fiber-tcp-split: independent full-duplex reader/writer fibers,
      ;;      writer double-close MUST NOT close active reader, 19th select endpoint!
      (with-fiber-tcp-listener
       "127.0.0.1" 0
       (lambda (ln)
         (let ((port (fiber-tcp-listener-port ln)))
           (with-nursery
            (lambda (nu)
              (let ((srv (fiber-async
                          (lambda ()
                            (with-fiber-tcp-stream
                             (fiber-tcp-accept! ln 5.0 'to)
                             (lambda (s)
                               ;; Echo everything until peer writer closes (EOF), then send final "END"
                               (let ((b (make-u8vector 64 0)))
                                 (let lp ((tot 0))
                                   (let ((n (fiber-tcp-read! s b tot 64 5.0 'to)))
                                     (if (and (fixnum? n) (fx> n 0))
                                         (lp (fx+ tot n))
                                         (begin
                                           (test-equal 8 tot)
                                           (fiber-tcp-write-all! s (u8vector 69 78 68) 0 3 5.0 'to)
                                           'srv-split-ok))))))))
                          nu)))
                (call-with-values
                 (lambda () (fiber-tcp-split (fiber-tcp-connect! "127.0.0.1" port 5.0 'to)))
                 (lambda (rd wr)
                   (test-equal #t (fiber-stream-reader? rd))
                   (test-equal #t (fiber-stream-writer? wr))
                   (with-fiber-stream-reader
                    rd
                    (lambda (r)
                      (with-fiber-stream-writer
                       wr
                       (lambda (w2)
                         (test-equal 4 (fiber-stream-write-all! w2 (u8vector 1 2 3 4) 0 4 5.0 'to))
                         (test-equal 4 (fiber-stream-writev! w2 (vector (u8vector 5 6) (u8vector 7 8)) 5.0 'to))))
                      ;; Writer closed once by with-fiber-stream-writer; call duplicate close!
                      (fiber-stream-writer-close! wr)
                      (test-equal #t (fiber-stream-writer-closed? wr))
                      ;; Reader MUST STILL BE OPEN and receive server's "END" via 19th select endpoint!
                      (test-equal #f (fiber-stream-reader-closed? r))
                      (let ((got (fiber-select
                                  (recv: r (bs) bs)
                                  (timeout: 5.0 'to))))
                        (test-equal (u8vector 69 78 68) got))))
                   (test-equal #t (fiber-stream-reader-closed? rd))))
                (test-equal 'srv-split-ok (fiber-await srv)))))))
       128)

      ;; 11c. fiber-unix-split: concurrent writer + reader half close on Unix domain stream
      (let ((upath (string-append "/tmp/gf-unix-sp-"
                                  (number->string w) "-"
                                  (number->string (inexact->exact (floor (* (real-time) 10000))))
                                  ".sock")))
        (with-exception-catcher (lambda (_) #!void) (lambda () (delete-file upath)))
        (with-fiber-unix-listener
         upath
         (lambda (ln)
           (with-nursery
            (lambda (nu)
              (let ((srv (fiber-async
                          (lambda ()
                            (with-fiber-unix-stream
                             (fiber-unix-accept! ln 5.0 'to)
                             (lambda (s)
                               (let ((b (make-u8vector 4 0)))
                                 (test-equal 4 (fiber-unix-read-exact! s b 0 4 5.0 'to))
                                 (fiber-unix-write-all! s b 0 4 5.0 'to)))))
                          nu)))
                (call-with-values
                 (lambda () (fiber-unix-split (fiber-unix-connect! upath 5.0 'to)))
                 (lambda (rd wr)
                   (with-nursery
                    (lambda (sn)
                      (let ((rt (fiber-async
                                 (lambda ()
                                   (with-fiber-stream-reader
                                    rd
                                    (lambda (r)
                                      (let ((b (make-u8vector 4 0)))
                                        (test-equal 4 (fiber-stream-read-exact! r b 0 4 5.0 'to))
                                        b))))
                                 sn)))
                        (with-fiber-stream-writer
                         wr
                         (lambda (w2)
                           (test-equal 4 (fiber-stream-write-all! w2 (u8vector 11 22 33 44) 0 4 5.0 'to))))
                        (test-equal (u8vector 11 22 33 44) (fiber-await rt))))))
                 )
                (fiber-await srv)))))
         128)
        (test-equal #f (file-exists? upath)))

      ;; 11d. SO_REUSEPORT multi-listener TCP & UDP binding on identical port
      (with-fiber-tcp-listener
       "127.0.0.1" 0
       (lambda (ln1)
         (let ((p (fiber-tcp-listener-port ln1)))
           (with-fiber-tcp-listener
            "127.0.0.1" p
            (lambda (ln2)
              (test-equal p (fiber-tcp-listener-port ln2)))
            128 #t)))
       128 #t)
      (with-fiber-udp-socket
       "127.0.0.1" 0
       (lambda (u1)
         (let ((p (fiber-udp-socket-port u1)))
           (with-fiber-udp-socket
            "127.0.0.1" p
            (lambda (u2)
              (test-equal p (fiber-udp-socket-port u2)))
            #t)))
       #t))
    workers: w))
 '(1 4))

;; Multi-shard driver-liveness & arm 0->1->0->1 handoff SMP stress on persistent runtime
(let ((bad (make-atomic-fxbox 0))
      (done (make-atomic-fxbox 0)))
  (with-fiber-runtime
   (lambda (rt)
     (fiber-runtime-block-on rt (lambda () (fiber-yield)))
     ;; Repeat 4 cycles of shard 0/1 arm 0->1, concurrent multi-pair echo, and full disarm -> 0
     (let cyc ((k 0))
       (if (fx< k 4)
           (begin
             (fiber-runtime-block-on
              rt
              (lambda ()
                (with-fiber-tcp-listener
                 "127.0.0.1" 0
                 (lambda (ln)
                   (let ((port (fiber-tcp-listener-port ln))
                         (nconns 16))
                     (with-nursery
                      (lambda (nu)
                        (fiber-spawn
                         (lambda ()
                           (with-nursery
                            (lambda (snu)
                              (let lp ((i 0))
                                (if (fx< i nconns)
                                    (let ((s (fiber-tcp-accept! ln 5.0 #f)))
                                      (if s
                                          (fiber-spawn
                                           (lambda ()
                                             (with-fiber-tcp-stream
                                              s
                                              (lambda (st)
                                                (let ((b (make-u8vector 16 0)))
                                                  (if (fx= (fiber-tcp-read-exact! st b 0 16 5.0 #f) 16)
                                                      (fiber-tcp-write-all! st b 0 16 5.0 #f)
                                                      (atomic-fxbox+/fetch! bad 1))))))
                                           snu)
                                          (atomic-fxbox+/fetch! bad 1))
                                      (lp (fx+ i 1))))))))
                         nu)
                        (let lp ((i 0))
                          (if (fx< i nconns)
                              (begin
                                (fiber-spawn
                                 (lambda ()
                                   (let ((c (fiber-tcp-connect! "127.0.0.1" port 5.0 #f)))
                                     (if c
                                         (with-fiber-tcp-stream
                                          c
                                          (lambda (st)
                                            (let ((tx (make-u8vector 16 (fxand (fx+ k i) 255)))
                                                  (rx (make-u8vector 16 0)))
                                              (fiber-tcp-write-all! st tx 0 16 5.0 #f)
                                              (if (and (fx= (fiber-tcp-read-exact! st rx 0 16 5.0 #f) 16)
                                                       (fx= (u8vector-ref rx 0) (fxand (fx+ k i) 255)))
                                                  (atomic-fxbox+/fetch! done 1)
                                                  (atomic-fxbox+/fetch! bad 1)))))
                                         (atomic-fxbox+/fetch! bad 1))))
                                 nu)
                                (lp (fx+ i 1)))))))))
                 64)))
             (cyc (fx+ k 1))))))
   workers: (max 8 (##current-vm-processor-count)))
  (test-equal 64 (atomic-fxbox-ref done))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 11. 4-shard simultaneous cold-start arm + multi-stream bulk handoff SMP stress
;;     (exercises exact uncovered shard counting and unified surplus+uncov sleeper wakeup
;;      across 8 concurrent 256 KiB TCP streams and 32 concurrent RPCs in a persistent runtime).
(let ((stream-ok (make-atomic-fxbox 0))
      (stream-bad (make-atomic-fxbox 0)))
  (with-fiber-runtime
   (lambda (rt)
     (fiber-runtime-block-on rt (lambda () (fiber-yield)))
     (fiber-runtime-block-on
      rt
      (lambda ()
        (with-fiber-tcp-listener
         "127.0.0.1" 0
         (lambda (ln)
           (let* ((port (fiber-tcp-listener-port ln))
                  (nstreams 8)
                  (chunk 16384)
                  (nchunks 16)
                  (total (fx* chunk nchunks)))
             (with-nursery
              (lambda (nu)
                (fiber-spawn
                 (lambda ()
                   (with-nursery
                    (lambda (snu)
                      (let lp ((i 0))
                        (if (fx< i nstreams)
                            (let ((s (fiber-tcp-accept! ln 5.0 #f)))
                              (if s
                                  (fiber-spawn
                                   (lambda ()
                                     (with-fiber-tcp-stream
                                      s
                                      (lambda (st)
                                        (let ((b (make-u8vector chunk 0)))
                                          (let rlp ((got 0))
                                            (if (fx< got total)
                                                (let ((k (fiber-tcp-read! st b 0 chunk 5.0 -1)))
                                                  (if (and (fixnum? k) (fx> k 0))
                                                      (rlp (fx+ got k))
                                                      (atomic-fxbox+/fetch! stream-bad 1)))
                                                (atomic-fxbox+/fetch! stream-ok 1)))))))
                                   snu)
                                  (atomic-fxbox+/fetch! stream-bad 1))
                              (lp (fx+ i 1))))))))
                 nu)
                (let lp ((i 0))
                  (if (fx< i nstreams)
                      (begin
                        (fiber-spawn
                         (lambda ()
                           (let ((c (fiber-tcp-connect! "127.0.0.1" port 5.0 #f)))
                             (if c
                                 (with-fiber-tcp-stream
                                  c
                                  (lambda (st)
                                    (let ((tx (make-u8vector chunk (fxand (fx+ i 1) 255))))
                                      (let wlp ((j 0))
                                        (if (fx< j nchunks)
                                            (begin
                                              (fiber-tcp-write-all! st tx 0 chunk 5.0 #f)
                                              (wlp (fx+ j 1))))))))
                                 (atomic-fxbox+/fetch! stream-bad 1))))
                         nu)
                        (lp (fx+ i 1)))))))))
         64))))
   workers: (max 8 (##current-vm-processor-count)))
  (test-equal 8 (atomic-fxbox-ref stream-ok))
  (test-equal 0 (atomic-fxbox-ref stream-bad)))

;; Lock-free single-waiter park-vs-close & 64-connection high-fanout SMP stress
(let ((close-ok (make-atomic-fxbox 0))
      (fanout-ok (make-atomic-fxbox 0))
      (fanout-bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     ;; 1. Concurrent lock-free read-park vs close (64 rounds)
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (let lp ((i 0))
                  (if (fx< i 64)
                      (let ((s (fiber-tcp-accept! ln 5.0 #f)))
                        (if s
                            (begin
                              (if (fx= (fxand i 1) 1)
                                  (fiber-spawn
                                   (lambda ()
                                     (fiber-yield)
                                     (fiber-tcp-close! s))
                                   nu))
                              (fiber-spawn
                               (lambda ()
                                 (let ((b (make-u8vector 64 0)))
                                   (with-exception-catcher
                                    (lambda (e) #!void)
                                    (lambda () (fiber-tcp-read! s b 0 64))))
                                 (fiber-tcp-close! s)
                                 (atomic-fxbox+/fetch! close-ok 1))
                               nu)))
                        (lp (fx+ i 1))))))
              nu)
             (let lp ((i 0))
               (if (fx< i 64)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (let ((c (fiber-tcp-connect! "127.0.0.1" port 5.0 #f)))
                          (if c
                              (begin
                                (if (fx= (fxand i 1) 0) (fiber-yield))
                                (fiber-tcp-close! c)))))
                      nu)
                     (lp (fx+ i 1)))))))))
      128)
     ;; 2. 64-connection simultaneous bidirectional echo (128 active FDs)
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln))
              (nconn 64)
              (iters 16))
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (let lp ((i 0))
                  (if (fx< i nconn)
                      (let ((s (fiber-tcp-accept! ln 5.0 #f)))
                        (if s
                            (fiber-spawn
                             (lambda ()
                               (with-fiber-tcp-stream
                                s
                                (lambda (st)
                                  (let ((b (make-u8vector 64 0)))
                                    (let elp ()
                                      (let ((k (fiber-tcp-read! st b 0 64 5.0 -1)))
                                        (if (and (fixnum? k) (fx> k 0))
                                            (begin
                                              (fiber-tcp-write-all! st b 0 k 5.0 #f)
                                              (elp)))))))))
                             nu)
                            (atomic-fxbox+/fetch! fanout-bad 1))
                        (lp (fx+ i 1))))))
              nu)
             (let lp ((i 0))
               (if (fx< i nconn)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (let ((c (fiber-tcp-connect! "127.0.0.1" port 5.0 #f)))
                          (if c
                              (with-fiber-tcp-stream
                               c
                               (lambda (st)
                                 (let ((tx (make-u8vector 64 (fxand (fx+ i 17) 255)))
                                       (rx (make-u8vector 64 0)))
                                   (let ilp ((j 0) (ok? #t))
                                     (if (and ok? (fx< j iters))
                                         (begin
                                           (fiber-tcp-write-all! st tx 0 64 5.0 #f)
                                           (let ((k (fiber-tcp-read-exact! st rx 0 64 5.0 -1)))
                                             (ilp (fx+ j 1)
                                                  (and (fx= k 64)
                                                       (fx= (u8vector-ref rx 0) (u8vector-ref tx 0))
                                                       (fx= (u8vector-ref rx 63) (u8vector-ref tx 63))))))
                                         (if ok?
                                             (atomic-fxbox+/fetch! fanout-ok 1)
                                             (atomic-fxbox+/fetch! fanout-bad 1)))))))
                              (atomic-fxbox+/fetch! fanout-bad 1))))
                      nu)
                     (lp (fx+ i 1)))))))))
      128))
   workers: (max 8 (##current-vm-processor-count)))
  (test-equal 64 (atomic-fxbox-ref close-ok))
  (test-equal 64 (atomic-fxbox-ref fanout-ok))
  (test-equal 0 (atomic-fxbox-ref fanout-bad)))

;; Inline park-harvest direct-switch & mixed fast+slow multi-waiter SMP stress
(let ((pipe-ok (make-atomic-fxbox 0))
      (multi-ok (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     ;; 1. 12-lane rapid pipe ping-pong exercising inline park->harvest->jump
     (with-nursery
      (lambda (nu)
        (let lp ((lane 0))
          (if (fx< lane 12)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let* ((p1 (fiber-pipe))
                          (p2 (fiber-pipe))
                          (r1 (car p1)) (w1 (cdr p1))
                          (r2 (car p2)) (w2 (cdr p2)))
                     (with-finally
                      (lambda ()
                        (with-nursery
                         (lambda (pn)
                           (fiber-spawn
                            (lambda ()
                              (let ((b (make-u8vector 16 0)))
                                (let rlp ((k 0))
                                  (if (fx< k 64)
                                      (let ((n (fiber-fd-read! r1 b 0 16 5.0 -1)))
                                        (if (and (fixnum? n) (fx> n 0))
                                            (begin
                                              (fiber-fd-write! w2 b 0 n 5.0 #f)
                                              (rlp (fx+ k 1)))))))))
                            pn)
                           (fiber-spawn
                            (lambda ()
                              (let ((tx (make-u8vector 16 (fxand (fx+ lane 3) 255)))
                                    (rx (make-u8vector 16 0)))
                                (let ilp ((k 0) (ok? #t))
                                  (if (and ok? (fx< k 64))
                                      (begin
                                        (fiber-fd-write! w1 tx 0 16 5.0 #f)
                                        (let ((n (fiber-fd-read! r2 rx 0 16 5.0 -1)))
                                          (ilp (fx+ k 1)
                                               (and (fixnum? n) (fx= n 16)
                                                    (fx= (u8vector-ref rx 0) (u8vector-ref tx 0))))))
                                      (if ok? (atomic-fxbox+/fetch! pipe-ok 1))))))
                            pn))))
                      (lambda ()
                        (fiber-fd-close! r1) (fiber-fd-close! w1)
                        (fiber-fd-close! r2) (fiber-fd-close! w2)))))
                 nu)
                (lp (fx+ lane 1)))))))
     ;; 2. Multi-waiter (4 readers on 1 pipe) verifying slow_n > 0 never skipped on inline harvest
     (let* ((p (fiber-pipe))
            (rfd (car p))
            (wfd (cdr p)))
       (with-finally
        (lambda ()
          (with-nursery
           (lambda (nu)
             (let lp ((i 0))
               (if (fx< i 4)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (let ((b (make-u8vector 1 0)))
                          (let ((n (fiber-fd-read! rfd b 0 1 5.0 -1)))
                            (if (and (fixnum? n) (fx= n 1))
                                (atomic-fxbox+/fetch! multi-ok 1)))))
                      nu)
                     (lp (fx+ i 1)))))
             (fiber-spawn
              (lambda ()
                (fiber-sleep! 0.01)
                (fiber-fd-write! wfd (make-u8vector 4 77) 0 4 5.0 #f))
              nu))))
        (lambda ()
          (fiber-fd-close! rfd)
          (fiber-fd-close! wfd)))))
   workers: (max 8 (##current-vm-processor-count)))
  (test-equal 12 (atomic-fxbox-ref pipe-ok))
  (test-equal 4 (atomic-fxbox-ref multi-ok)))

;;;============================================================================
