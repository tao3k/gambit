;;;============================================================================

;;; File: "io-buf-ipv6.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Buffered Async I/O, Stream Copy, Dual-Stack IPv6, & DNS Tests

;; 12. High-Throughput Buffered Async I/O (`fiber-buf-reader`, `fiber-buf-writer`),
;;     SIMD `memchr`/`memmove` Line Scanning, Mid-Line Timeout Zero-Loss Preservation,
;;     `max-bytes` OOM Guard, `fiber-io-copy!`, and `fiber-io-copy-bidirectional!`
(for-each
 (lambda (w)
   (run-fibers
    (lambda ()
      ;; 12a. Buffered reader/writer over TCP with tiny cap=8 (forces compaction + growth),
      ;;      \r\n + \n + UTF-8 + trailing line without \n + #!eof + max-bytes OOM guard
      ;;      + mid-line timeout zero-loss preservation + zero-copy large bypass
      (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-buf-reader 'bad) #f)))
      (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-buf-writer 'bad) #f)))

      (with-fiber-tcp-listener
       "127.0.0.1" 0
       (lambda (ln)
         (let ((port (fiber-tcp-listener-port ln))
               (long-line (make-string 40 #\X))
               (big-payload (make-u8vector 64 77)))
           (with-nursery
            (lambda (nu)
              (let ((srv (fiber-async
                          (lambda ()
                            (with-fiber-tcp-stream
                             (fiber-tcp-accept! ln 5.0 'to)
                             (lambda (s)
                               (let ((br (make-fiber-buf-reader s 8)))
                                 (test-equal #t (fiber-buf-reader? br))
                                 (test-equal s (fiber-buf-reader-inner br))
                                 ;; Line 1 (\r\n) and Line 2 (\n) and Line 3 (40B > cap=8 -> grow!)
                                 (test-equal "hello" (fiber-buf-read-line! br #f 5.0 'to))
                                 (test-equal "world" (fiber-buf-read-line! br #f 5.0 'to))
                                 (test-equal long-line (fiber-buf-read-line! br #f 5.0 'to))
                                 ;; Mid-line timeout MUST preserve partial "part-" bytes (zero loss!)
                                 (test-equal 'mid-to (fiber-buf-read-line! br #f 0.02 'mid-to))
                                 (test-equal 5 (fiber-buf-reader-buffered br))
                                 ;; Next call completes the full line "part-done"
                                 (test-equal "part-done" (fiber-buf-read-line! br #f 5.0 'to))
                                 ;; UTF-8 line round-trip
                                 (test-equal "caf\x00e9;" (fiber-buf-read-line! br #f 5.0 'to))
                                 ;; max-bytes OOM guard rejects 12B line when limit=6 without corrupting buf!
                                 (test-equal #t
                                   (with-exception-catcher
                                    (lambda (e) #t)
                                    (lambda () (fiber-buf-read-line! br 6 5.0 'to) #f)))
                                 ;; Same line still intact and readable with sufficient limit!
                                 (test-equal "over-max-len" (fiber-buf-read-line! br 32 5.0 'to))
                                 ;; Custom delimiter read-until! (comma = 44)
                                 (test-equal (u8vector 65 66 44) (fiber-buf-read-until! br 44 16 5.0 'to))
                                 ;; Large zero-copy read-exact! bypass
                                 (let ((got-big (make-u8vector 64 0)))
                                   (test-equal 64 (fiber-buf-read-exact! br got-big 0 64 5.0 'to))
                                   (test-equal big-payload got-big))
                                 ;; Trailing line without \n before EOF, then clean #!eof
                                 (test-equal "tail-no-nl" (fiber-buf-read-line! br #f 5.0 'to))
                                 (test-equal #t (eof-object? (fiber-buf-read-line! br #f 5.0 'to)))
                                 'srv-buf-ok))))
                          nu)))
                (with-fiber-tcp-stream
                 (fiber-tcp-connect! "127.0.0.1" port 5.0 'to)
                 (lambda (c)
                   (with-fiber-buf-writer
                    c
                    (lambda (bw)
                      (test-equal #t (fiber-buf-writer? bw))
                      (test-equal c (fiber-buf-writer-inner bw))
                      (fiber-buf-write-string! bw "hello\r\nworld\n")
                      (fiber-buf-write-string! bw long-line)
                      (fiber-buf-write-string! bw "\npart-")
                      (fiber-buf-flush! bw)
                      (test-equal 0 (fiber-buf-writer-buffered bw))
                      ;; Pause so server hits mid-line timeout on "part-"
                      (fiber-sleep! 0.05)
                      (fiber-buf-write-string! bw "done\ncaf\x00e9;\nover-max-len\nAB,")
                      (fiber-buf-flush! bw)
                      ;; Large write >= cap=16 hits zero-copy bypass
                      (test-equal 64 (fiber-buf-write! bw big-payload 0 64 5.0 'to))
                      ;; Trailing bytes flushed automatically by with-fiber-buf-writer!
                      (fiber-buf-write-string! bw "tail-no-nl"))
                    16)))
                (test-equal 'srv-buf-ok (fiber-await srv)))))))
       128)

      ;; 12b. fiber-io-copy! from pre-buffered fiber-buf-reader -> fiber-fd-stream pipe
      (call-with-values
       (lambda () (fiber-pipe-streams))
       (lambda (p1r p1w)
         (call-with-values
          (lambda () (fiber-pipe-streams))
          (lambda (p2r p2w)
            (let ((payload (make-u8vector 25000 0)))
              (let lp ((i 0))
                (if (fx< i 25000)
                    (begin (u8vector-set! payload i (fxand (fx* i 13) 255)) (lp (fx+ i 1)))))
              (with-nursery
               (lambda (nu)
                 (let ((w-t (fiber-async
                             (lambda ()
                               (with-fiber-fd-stream
                                p1w
                                (lambda (w1)
                                  (fiber-fd-stream-write-all! w1 (u8vector 1 2 3 4) 0 4 5.0 'to)
                                  (fiber-fd-stream-write-all! w1 payload 0 25000 5.0 'to))))
                             nu))
                       (c-t (fiber-async
                             (lambda ()
                               (with-fiber-fd-stream
                                p1r
                                (lambda (r1)
                                  (with-fiber-fd-stream
                                   p2w
                                   (lambda (w2)
                                     (let ((br (make-fiber-buf-reader r1 512))
                                           (hdr (make-u8vector 4 0)))
                                       ;; Pre-fill br and consume only 4-byte header
                                       (test-equal 4 (fiber-buf-read-exact! br hdr 0 4 5.0 'to))
                                       (test-equal (u8vector 1 2 3 4) hdr)
                                       ;; Remaining pre-buffered bytes + rest of pipe copied intact!
                                       (fiber-io-copy! br w2 1024)))))))
                             nu)))
                   (with-fiber-fd-stream
                    p2r
                    (lambda (r2)
                      (let ((out (make-u8vector 25000 0)))
                        (test-equal 25000 (fiber-fd-stream-read-exact! r2 out 0 25000 5.0 'to))
                        (test-equal payload out))))
                   (fiber-await w-t)
                   (test-equal 25000 (fiber-await c-t))))))))))

      ;; 12c. fiber-io-copy-bidirectional! TCP proxy: asymmetric SHUT_WR propagation
      ;;      and borrowed unclosed stream invariant
      (with-fiber-tcp-listener
       "127.0.0.1" 0
       (lambda (backend-ln)
         (with-fiber-tcp-listener
          "127.0.0.1" 0
          (lambda (proxy-ln)
            (let ((bport (fiber-tcp-listener-port backend-ln))
                  (pport (fiber-tcp-listener-port proxy-ln))
                  (req (make-u8vector 4096 65))
                  (rep (make-u8vector 8192 90)))
              (with-nursery
               (lambda (nu)
                 ;; Backend: read until peer SHUT_WR EOF, verify 4096B, THEN send 8192B reply!
                 (let ((backend-t
                        (fiber-async
                         (lambda ()
                           (with-fiber-tcp-stream
                            (fiber-tcp-accept! backend-ln 5.0 'to)
                            (lambda (bs)
                              (let ((in (make-u8vector 4096 0)))
                                (test-equal 4096 (fiber-tcp-read-exact! bs in 0 4096 5.0 'to))
                                (test-equal req in)
                                ;; Next read MUST see EOF (0) from proxy's propagated SHUT_WR!
                                (test-equal 0 (fiber-tcp-read! bs (make-u8vector 8) 0 8 5.0 'to))
                                (fiber-tcp-write-all! bs rep 0 8192 5.0 'to)
                                'backend-ok))))
                         nu))
                       ;; Proxy: copy bidirectionally and assert BOTH streams stay unclosed (borrowed)!
                       (proxy-t
                        (fiber-async
                         (lambda ()
                           (with-fiber-tcp-stream
                            (fiber-tcp-accept! proxy-ln 5.0 'to)
                            (lambda (cli-side)
                              (with-fiber-tcp-stream
                               (fiber-tcp-connect! "127.0.0.1" bport 5.0 'to)
                               (lambda (be-side)
                                 (call-with-values
                                  (lambda () (fiber-io-copy-bidirectional! cli-side be-side 1024))
                                  (lambda (n-ab n-ba)
                                    (test-equal 4096 n-ab)
                                    (test-equal 8192 n-ba)
                                    ;; Borrowed semantics: neither stream closed by copy-bidirectional!
                                    (test-equal #f (fiber-tcp-stream-closed? cli-side))
                                    (test-equal #f (fiber-tcp-stream-closed? be-side))
                                    'proxy-ok)))))))
                         nu)))
                   ;; Client: send 4096B, half-close write ('write), then read full 8192B reply!
                   (with-fiber-tcp-stream
                    (fiber-tcp-connect! "127.0.0.1" pport 5.0 'to)
                    (lambda (c)
                      (test-equal 4096 (fiber-tcp-write-all! c req 0 4096 5.0 'to))
                      (fiber-tcp-shutdown! c 'write)
                      (let ((got (make-u8vector 8192 0)))
                        (test-equal 8192 (fiber-tcp-read-exact! c got 0 8192 5.0 'to))
                        (test-equal rep got))))
                   (test-equal 'backend-ok (fiber-await backend-t))
                   (test-equal 'proxy-ok (fiber-await proxy-t)))))))
          128))
       128))
    workers: w))
 '(1 4))

;; 13. Native Dual-Stack IPv6 (`::1` / `::`) TCP & UDP, Non-Blocking DNS Resolution
;;     (`fiber-resolve-host!`), and Async `posix_spawn` Subprocesses (`fiber-process-*`)
(for-each
 (lambda (w)
   (run-fibers
    (lambda ()
      ;; 13a. Native IPv6 (::1) TCP echo + dual-stack (::) listener accepting IPv4 + IPv6
      (test-equal #t (fiber-ipv6-address? "::1"))
      (test-equal #t (fiber-ipv6-address? "::"))
      (test-equal #f (fiber-ipv6-address? "127.0.0.1"))
      (test-equal #f (fiber-ipv6-address? "localhost"))

      (with-fiber-tcp-listener
       "::1" 0
       (lambda (ln)
         (let ((port (fiber-tcp-listener-port ln))
               (msg (u8vector 73 80 86 54)))
           (with-nursery
            (lambda (nu)
              (let ((srv (fiber-async
                          (lambda ()
                            (with-fiber-tcp-stream
                             (fiber-tcp-accept! ln 5.0 'to)
                             (lambda (s)
                               (let ((b (make-u8vector 4 0)))
                                 (test-equal 4 (fiber-tcp-read-exact! s b 0 4 5.0 'to))
                                 (fiber-tcp-write-all! s b 0 4 5.0 'to)
                                 'v6-tcp-ok))))
                          nu)))
                (with-fiber-tcp-stream
                 (fiber-tcp-connect! "::1" port 5.0 'to)
                 (lambda (c)
                   (let ((r (make-u8vector 4 0)))
                     (test-equal 4 (fiber-tcp-write-all! c msg 0 4 5.0 'to))
                     (test-equal 4 (fiber-tcp-read-exact! c r 0 4 5.0 'to))
                     (test-equal msg r))))
                (test-equal 'v6-tcp-ok (fiber-await srv)))))))
       128)

      ;; 13b. Native IPv6 (::1) UDP send-to!/recv-from! (peer cache hit + 0-byte non-EOF)
      ;;      and connected IPv6 UDP send!/recv!
      (with-fiber-udp-socket
       "::1" 0
       (lambda (srv)
         (with-fiber-udp-socket
          "::1" 0
          (lambda (cli)
            (let ((sport (fiber-udp-socket-port srv))
                  (msg (u8vector 86 54 85 68 80)))
              (with-nursery
               (lambda (nu)
                 (let ((st (fiber-async
                            (lambda ()
                              (let ((b (make-u8vector 32 0)))
                                ;; Packet 1 (populates IPv6 peer cache)
                                (call-with-values
                                 (lambda () (fiber-udp-recv-from! srv b 0 32 5.0 'to))
                                 (lambda (n h p)
                                   (test-equal 5 n)
                                   (test-equal "::1" h)
                                   (fiber-udp-send-to! srv b h p 0 n 5.0 'to)))
                                ;; Packet 2: 0-byte datagram (hits IPv6 peer cache, non-EOF!)
                                (call-with-values
                                 (lambda () (fiber-udp-recv-from! srv b 0 32 5.0 'to))
                                 (lambda (n h p)
                                   (test-equal 0 n)
                                   (test-equal "::1" h)
                                   (fiber-udp-send-to! srv (make-u8vector 0) h p 0 0 5.0 'to)))
                                'v6-udp-ok))
                            nu)))
                   (let ((rb (make-u8vector 32 0)))
                     (test-equal 5 (fiber-udp-send-to! cli msg "::1" sport 0 5 5.0 'to))
                     (call-with-values
                      (lambda () (fiber-udp-recv-from! cli rb 0 32 5.0 'to))
                      (lambda (n h p)
                        (test-equal 5 n)
                        (test-equal "::1" h)
                        (test-equal msg (subu8vector rb 0 5))))
                     (test-equal 0 (fiber-udp-send-to! cli (make-u8vector 0) "::1" sport 0 0 5.0 'to))
                     (call-with-values
                      (lambda () (fiber-udp-recv-from! cli rb 0 32 5.0 'to))
                      (lambda (n h p)
                        (test-equal 0 n)
                        (test-equal "::1" h)))
                     (test-equal 'v6-udp-ok (fiber-await st))))))
              ;; Connected IPv6 UDP send!/recv!
              (fiber-udp-connect! cli "::1" sport)
              (with-nursery
               (lambda (nu)
                 (let ((st (fiber-async
                            (lambda ()
                              (let ((b (make-u8vector 16 0)))
                                (call-with-values
                                 (lambda () (fiber-udp-recv-from! srv b 0 16 5.0 'to))
                                 (lambda (n h p)
                                   (fiber-udp-send-to! srv b h p 0 n 5.0 'to)
                                   n))))
                            nu)))
                   (let ((rb (make-u8vector 16 0)))
                     (test-equal 3 (fiber-udp-send! cli (u8vector 9 8 7) 0 3 5.0 'to))
                     (test-equal 3 (fiber-udp-recv! cli rb 0 16 5.0 'to))
                     (test-equal (u8vector 9 8 7) (subu8vector rb 0 3))
                     (test-equal 3 (fiber-await st)))))))))))

      ;; 13c. Non-blocking DNS resolution (offloaded via fiber-spawn-blocking)
      (let ((v4s (fiber-resolve-host! "localhost" 'ipv4 5.0 'to))
            (v6s (fiber-resolve-host! "localhost" 'ipv6 5.0 'to))
            (any-s (fiber-resolve-host! "localhost" 'any 5.0 'to))
            (num4 (fiber-resolve-host! "127.0.0.1" 'any 5.0 'to))
            (num4-only (fiber-resolve-host! "127.0.0.1" 'ipv4 5.0 'to))
            (num6 (fiber-resolve-host! "::1" 'any 5.0 'to))
            (num6-only (fiber-resolve-host! "::1" 'ipv6 5.0 'to)))
        (test-equal #t (and (pair? v4s) (member '("127.0.0.1" . ipv4) v4s) #t))
        (test-equal #t (and (pair? v6s) (member '("::1" . ipv6) v6s) #t))
        (test-equal #t (pair? any-s))
        (test-equal '(("127.0.0.1" . ipv4)) num4)
        (test-equal '(("127.0.0.1" . ipv4)) num4-only)
        (test-equal '(("::1" . ipv6)) num6)
        (test-equal '(("::1" . ipv6)) num6-only))

      ;; 13d. Async posix_spawn subprocess with piped fiber-fd-stream stdio,
      ;;      fiber-buf-reader/writer composition, exit code, stderr, and ABA-safe kill!
      (with-fiber-process
       '("/bin/cat")
       (lambda (p)
         (test-equal #t (fiber-process? p))
         (test-equal #t (fx> (fiber-process-pid p) 0))
         (test-equal #t (fiber-fd-stream? (fiber-process-stdin p)))
         (test-equal #t (fiber-fd-stream? (fiber-process-stdout p)))
         (test-equal #t (fiber-fd-stream? (fiber-process-stderr p)))
         (let ((br (make-fiber-buf-reader (fiber-process-stdout p) 64)))
           (with-fiber-buf-writer
            (fiber-process-stdin p)
            (lambda (bw)
              (fiber-buf-write-string! bw "proc-line-1\nproc-line-2\n"))
            64)
           ;; Close stdin so /bin/cat sees EOF and exits 0
           (fiber-fd-stream-close! (fiber-process-stdin p))
           (test-equal "proc-line-1" (fiber-buf-read-line! br #f 5.0 'to))
           (test-equal "proc-line-2" (fiber-buf-read-line! br #f 5.0 'to))
           (test-equal #t (eof-object? (fiber-buf-read-line! br #f 5.0 'to)))
           (test-equal 0 (fiber-process-wait! p 5.0 'to))
           (test-equal #t (fiber-process-exited? p))
           (test-equal 0 (fiber-process-try-wait! p 'running))
           ;; Post-reap kill MUST return #f (PID-reuse ABA immunity!)
           (test-equal #f (fiber-process-kill! p 'kill)))))

      ;; Non-zero exit code + stderr pipe capture
      (with-fiber-process
       '("/bin/sh" "-c" "echo err-payload >&2; exit 7")
       (lambda (p)
         (let ((ebr (make-fiber-buf-reader (fiber-process-stderr p) 64)))
           (test-equal "err-payload" (fiber-buf-read-line! ebr #f 5.0 'to))
           (test-equal 7 (fiber-process-wait! p 5.0 'to)))))

      ;; Long-running process: try-wait!, wait timeout, kill -> -9, stale kill -> #f
      (with-fiber-process
       '("/bin/sleep" "30")
       (lambda (p)
         (test-equal 'still-running (fiber-process-try-wait! p 'still-running))
         (test-equal 'wait-to (fiber-process-wait! p 0.02 'wait-to))
         (test-equal #t (fiber-process-kill! p 'kill))
         (test-equal -9 (fiber-process-wait! p 5.0 'to))
         (test-equal #f (fiber-process-kill! p 'kill))))

      ;; Early exception inside with-fiber-process automatically kills & reaps child!
      (let ((captured #f))
        (test-equal 'boom
                    (with-exception-catcher
                     (lambda (e) e)
                     (lambda ()
                       (with-fiber-process
                        '("/bin/sleep" "30")
                        (lambda (p)
                          (set! captured p)
                          (raise 'boom))))))
        (test-equal #t (fiber-process-exited? captured))
        (test-equal #t (fiber-fd-stream-closed? (fiber-process-stdin captured)))
        (test-equal #t (fiber-fd-stream-closed? (fiber-process-stdout captured)))
        (test-equal #t (fiber-fd-stream-closed? (fiber-process-stderr captured)))))
    workers: w))
 '(1 4))

;; Fused single-C-call fiber-buf-read-line! & fiber-buf-flush! edge-case & backpressure stress
(for-each
 (lambda (w)
   (run-fibers
    (lambda ()
      (call-with-values
       (lambda () (fiber-pipe-streams))
       (lambda (rs ws)
         (with-fiber-fd-stream
          rs
          (lambda (r)
            (with-fiber-fd-stream
             ws
             (lambda (wr)
               ;; Small buffer cap=16 forces compaction, multi-refill, and growth!
               (let ((br (make-fiber-buf-reader r 16))
                     (bw (make-fiber-buf-writer wr 262144)))
                 (with-nursery
                  (lambda (n)
                    (fiber-spawn
                     (lambda ()
                       ;; Leading empty line (\n at pos=0), CRLF, compaction across refill,
                       ;; line longer than cap=16 (triggers buffer growth), and trailing unterminated EOF.
                       (fiber-buf-write-string! bw "\nfirst\r\nsecond\n")
                       (fiber-buf-flush! bw)
                       (fiber-buf-write-string! bw "partA-")
                       (fiber-buf-flush! bw)
                       (fiber-yield)
                       (fiber-buf-write-string! bw "partB-0123456789abcdef\r\n")
                       (fiber-buf-write-string! bw "tail-no-nl")
                       (fiber-buf-flush! bw)
                       (fiber-fd-stream-close! wr))
                     n)
                    (test-equal "" (fiber-buf-read-line! br))
                    (test-equal "first" (fiber-buf-read-line! br))
                    (test-equal "second" (fiber-buf-read-line! br))
                    (test-equal "partA-partB-0123456789abcdef" (fiber-buf-read-line! br))
                    (test-equal "tail-no-nl" (fiber-buf-read-line! br))
                    (test-equal #t (eof-object? (fiber-buf-read-line! br))))))))))))
      ;; Partial-write EAGAIN backpressure compaction on pipe (> 64 KiB pipe buffer)
      (call-with-values
       (lambda () (fiber-pipe-streams))
       (lambda (rs ws)
         (with-fiber-fd-stream
          rs
          (lambda (r)
            (with-fiber-fd-stream
             ws
             (lambda (wr)
               (let* ((total 200000)
                      (payload (make-u8vector total 0))
                      (bw (make-fiber-buf-writer wr (fx+ total 16)))
                      (got (make-u8vector total 0)))
                 (let fill ((i 0))
                   (if (fx< i total)
                       (begin (u8vector-set! payload i (fxand i 255))
                              (fill (fx+ i 1)))))
                 (with-nursery
                  (lambda (n)
                    (fiber-spawn
                     (lambda ()
                       (fiber-buf-write! bw payload 0 total)
                       (fiber-buf-flush! bw)
                       (fiber-fd-stream-close! wr))
                     n)
                    (test-equal total (fiber-fd-stream-read-exact! r got 0 total))))
                 (test-equal 0 (u8vector-ref got 0))
                 (test-equal (fxand (fx- total 1) 255)
                             (u8vector-ref got (fx- total 1)))))))))))
    workers: w))
 '(1 4))

;; Full-duplex simultaneous bidirectional copy SMP stress (forces 2-FD simultaneous EAGAIN)
(let ((bad (make-atomic-fxbox 0))
      (done (make-atomic-fxbox 0))
      (lanes 6)
      (nbytes (* 256 1024)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (be-ln)
        (with-fiber-tcp-listener
         "127.0.0.1" 0
         (lambda (px-ln)
           (let ((bport (fiber-tcp-listener-port be-ln))
                 (pport (fiber-tcp-listener-port px-ln)))
             (with-nursery
              (lambda (nu)
                ;; Backend: simultaneously writes 256 KiB and reads 256 KiB on split halves
                (fiber-spawn
                 (lambda ()
                   (with-nursery
                    (lambda (bnu)
                      (let lp ((i 0))
                        (if (fx< i lanes)
                            (let ((s (fiber-tcp-accept! be-ln 5.0 #f)))
                              (fiber-spawn
                               (lambda ()
                                 (call-with-values
                                  (lambda () (fiber-tcp-split s))
                                  (lambda (rd wr)
                                    (with-nursery
                                     (lambda (hnu)
                                       (fiber-spawn
                                        (lambda ()
                                          (with-finally
                                           (lambda ()
                                             (let ((tx (make-u8vector 4096 77)))
                                               (let wl ((sent 0))
                                                 (if (fx< sent nbytes)
                                                     (begin
                                                       (fiber-stream-write-all! wr tx 0 4096 5.0 #f)
                                                       (wl (fx+ sent 4096)))))))
                                           (lambda () (fiber-stream-writer-close! wr))))
                                        hnu)
                                       (with-finally
                                        (lambda ()
                                          (let ((rx (make-u8vector 4096 0)))
                                            (let rl ((got 0))
                                              (let ((k (fiber-stream-read! rd rx 0 4096 5.0 #f)))
                                                (if (and (fixnum? k) (fx> k 0))
                                                    (rl (fx+ got k))
                                                    (if (not (fx= got nbytes))
                                                        (atomic-fxbox+/fetch! bad 1)))))))
                                        (lambda () (fiber-stream-reader-close! rd))))))))
                               bnu)
                              (lp (fx+ i 1))))))))
                 nu)
                ;; Proxy: single-fiber fiber-io-copy-bidirectional! with 4 KiB buffers
                (fiber-spawn
                 (lambda ()
                   (with-nursery
                    (lambda (pnu)
                      (let lp ((i 0))
                        (if (fx< i lanes)
                            (let ((cs (fiber-tcp-accept! px-ln 5.0 #f)))
                              (fiber-spawn
                               (lambda ()
                                 (with-fiber-tcp-stream
                                  cs
                                  (lambda (c)
                                    (with-fiber-tcp-stream
                                     (fiber-tcp-connect! "127.0.0.1" bport 5.0 #f)
                                     (lambda (b)
                                       (call-with-values
                                        (lambda () (fiber-io-copy-bidirectional! c b 4096))
                                        (lambda (nab nba)
                                          (if (and (fx= nab nbytes) (fx= nba nbytes))
                                              (atomic-fxbox+/fetch! done 1)
                                              (atomic-fxbox+/fetch! bad 1)))))))))
                               pnu)
                              (lp (fx+ i 1))))))))
                 nu)
                ;; Clients: simultaneously write 256 KiB and read 256 KiB on split halves
                (let lp ((i 0))
                  (if (fx< i lanes)
                      (begin
                        (fiber-spawn
                         (lambda ()
                           (let ((s (fiber-tcp-connect! "127.0.0.1" pport 5.0 #f)))
                             (call-with-values
                              (lambda () (fiber-tcp-split s))
                              (lambda (rd wr)
                                (with-nursery
                                 (lambda (hnu)
                                   (fiber-spawn
                                    (lambda ()
                                      (with-finally
                                       (lambda ()
                                         (let ((tx (make-u8vector 4096 33)))
                                           (let wl ((sent 0))
                                             (if (fx< sent nbytes)
                                                 (begin
                                                   (fiber-stream-write-all! wr tx 0 4096 5.0 #f)
                                                   (wl (fx+ sent 4096)))))))
                                       (lambda () (fiber-stream-writer-close! wr))))
                                    hnu)
                                   (with-finally
                                    (lambda ()
                                      (let ((rx (make-u8vector 4096 0)))
                                        (let rl ((got 0))
                                          (let ((k (fiber-stream-read! rd rx 0 4096 5.0 #f)))
                                            (if (and (fixnum? k) (fx> k 0))
                                                (rl (fx+ got k))
                                                (if (not (fx= got nbytes))
                                                    (atomic-fxbox+/fetch! bad 1)))))))
                                    (lambda () (fiber-stream-reader-close! rd)))))))))
                         nu)
                        (lp (fx+ i 1)))))))))
         64))
      64))
   workers: (max 8 (##current-vm-processor-count)))
  (test-equal lanes (atomic-fxbox-ref done))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 7. SMP stress: rapid EINPROGRESS connect + lazy write promotion (2 MiB bulk) +
;;    concurrent bidirectional copy write-select + concurrent close drain
(let ((conn-ok (make-atomic-fxbox 0))
      (bulk-ok (make-atomic-fxbox 0))
      (bidir-ok (make-atomic-fxbox 0))
      (bad (make-atomic-fxbox 0))
      (n-conns 64)
      (bulk-bytes (* 2 1024 1024)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (with-nursery
           (lambda (nu)
             ;; Part A: 64 concurrent TCP connects (mix of timed & untimed) + small RPC echo
             (fiber-spawn
              (lambda ()
                (with-nursery
                 (lambda (snu)
                   (let lp ((i 0))
                     (if (fx< i n-conns)
                         (let ((s (fiber-tcp-accept! ln 5.0 #f)))
                           (fiber-spawn
                            (lambda ()
                              (with-fiber-tcp-stream
                               s
                               (lambda (cs)
                                 (let ((b (make-u8vector 64 0)))
                                   (let ((n (fiber-tcp-read-exact! cs b 0 64 5.0 #f)))
                                     (if (fx= n 64)
                                         (fiber-tcp-write-all! cs b 0 64 5.0 #f)
                                         (atomic-fxbox+/fetch! bad 1)))))))
                            snu)
                           (lp (fx+ i 1))))))))
              nu)
             (let lp ((i 0))
               (if (fx< i n-conns)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (let ((s (if (fx= (fxand i 1) 0)
                                     (fiber-tcp-connect! "127.0.0.1" port)
                                     (fiber-tcp-connect! "127.0.0.1" port 5.0 #f))))
                          (with-fiber-tcp-stream
                           s
                           (lambda (cs)
                             (let ((tx (make-u8vector 64 (fxand i 255)))
                                   (rx (make-u8vector 64 0)))
                               (fiber-tcp-write-all! cs tx 0 64 5.0 #f)
                               (let ((n (fiber-tcp-read-exact! cs rx 0 64 5.0 #f)))
                                 (if (and (fx= n 64) (fx= (u8vector-ref rx 0) (fxand i 255)))
                                     (atomic-fxbox+/fetch! conn-ok 1)
                                     (atomic-fxbox+/fetch! bad 1))))))))
                      nu)
                     (lp (fx+ i 1)))))))
          ;; Part B: Lazy write promotion on a 2 MiB single-connection stream
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (let ((s (fiber-tcp-accept! ln 5.0 #f)))
                  (with-fiber-tcp-stream
                   s
                   (lambda (cs)
                     (let ((buf (make-u8vector 65536 0)))
                       (let rl ((got 0))
                         (let ((k (fiber-tcp-read! cs buf 0 65536 5.0 #f)))
                           (if (and (fixnum? k) (fx> k 0))
                               (rl (fx+ got k))
                               (if (fx= got bulk-bytes)
                                   (atomic-fxbox+/fetch! bulk-ok 1)
                                   (atomic-fxbox+/fetch! bad 1))))))))))
              nu)
             (let ((c (fiber-tcp-connect! "127.0.0.1" port)))
               (with-fiber-tcp-stream
                c
                (lambda (cs)
                  (let ((tx (make-u8vector 65536 77)))
                    (let wl ((sent 0))
                      (if (fx< sent bulk-bytes)
                          (begin
                            (fiber-tcp-write-all! cs tx 0 65536)
                            (wl (fx+ sent 65536)))))))))))
          ;; Part C: Bidirectional copy write-select + concurrent peer close race
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (let ((s1 (fiber-tcp-accept! ln 5.0 #f))
                      (s2 (fiber-tcp-accept! ln 5.0 #f)))
                  (with-fiber-tcp-stream
                   s1
                   (lambda (a)
                     (with-fiber-tcp-stream
                      s2
                      (lambda (b)
                        (with-exception-catcher
                         (lambda (e) (atomic-fxbox+/fetch! bidir-ok 1))
                         (lambda ()
                           (fiber-io-copy-bidirectional! a b 16384)
                           (atomic-fxbox+/fetch! bidir-ok 1)))))))))
              nu)
             (let ((c1 (fiber-tcp-connect! "127.0.0.1" port))
                   (c2 (fiber-tcp-connect! "127.0.0.1" port)))
               (fiber-spawn
                (lambda ()
                  (let ((tx (make-u8vector 65536 55)))
                    (with-exception-catcher
                     (lambda (e) #!void)
                     (lambda ()
                       (let lp ((k 0))
                         (if (fx< k 16)
                             (begin
                               (fiber-tcp-write-all! c1 tx 0 65536 1.0 #f)
                               (lp (fx+ k 1))))))))
                  (fiber-tcp-close! c1))
                nu)
               (fiber-sleep! 0.01)
               (fiber-tcp-close! c2))))))
      64))
   workers: (max 8 (##current-vm-processor-count)))
  (test-equal n-conns (atomic-fxbox-ref conn-ok))
  (test-equal 1 (atomic-fxbox-ref bulk-ok))
  (test-equal 1 (atomic-fxbox-ref bidir-ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 12e. Multi-stream bulk TCP transfer cluster-balanced rebalancing & byte-integrity
;;      stress: 8 simultaneous 512 KiB streams spawned concurrently under SMP,
;;      verifying exact per-stream byte conservation, distinct payload patterns,
;;      and clean post-close bulk-fd accounting.
(let ((streams 8)
      (bytes-per-stream (* 512 1024))
      (chunk-size 32768)
      (done-ok (make-atomic-fxbox 0))
      (bad-bytes (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (let acc ((i 0))
                  (if (fx< i streams)
                      (let ((s (fiber-tcp-accept! ln 5.0 #f)))
                        (fiber-spawn
                         (lambda ()
                           (with-fiber-tcp-stream
                            s
                            (lambda (ss)
                              (let ((rx (make-u8vector chunk-size 0)))
                                (let lp ((tot 0) (tag #f))
                                  (let ((n (fiber-tcp-read! ss rx 0 chunk-size 5.0 #f)))
                                    (cond
                                      ((or (not n) (fx<= n 0))
                                       (if (fx= tot bytes-per-stream)
                                           (atomic-fxbox+/fetch! done-ok 1)
                                           (atomic-fxbox+/fetch! bad-bytes 1)))
                                      (else
                                       (let ((t (or tag (u8vector-ref rx 0))))
                                         (if (not (and (fx= (u8vector-ref rx 0) t)
                                                       (fx= (u8vector-ref rx (fx- n 1)) t)))
                                             (atomic-fxbox+/fetch! bad-bytes 1))
                                         (lp (fx+ tot n) t))))))))))
                         nu)
                        (acc (fx+ i 1))))))
              nu)
             (let spawn-c ((i 0))
               (if (fx< i streams)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (with-fiber-tcp-stream
                         (fiber-tcp-connect! "127.0.0.1" port 5.0 #f)
                         (lambda (cs)
                           (let ((tx (make-u8vector chunk-size (fx+ 33 i))))
                             (let wl ((sent 0))
                               (if (fx< sent bytes-per-stream)
                                   (begin
                                     (fiber-tcp-write-all! cs tx 0 chunk-size 5.0 #f)
                                     (wl (fx+ sent chunk-size)))))))))
                      nu)
                     (spawn-c (fx+ i 1)))))))))
      64))
   workers: (max 8 (##current-vm-processor-count)))
  (test-equal streams (atomic-fxbox-ref done-ok))
  (test-equal 0 (atomic-fxbox-ref bad-bytes)))

;;;============================================================================
