;;;============================================================================

;;; File: "io-core-tcp.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Blocking Offload Pool, Pipes, Async TCP, & Persistent Runtime Tests

;; 1. Dedicated OS Blocking-Offload Pool (`fiber-spawn-blocking`, `fiber-blocking-call`,
;;    `fiber-blocking-call-timeout`): validation, concurrency, non-starvation on
;;    workers=1, exception propagation, nursery integration, timeout & fiber-select.
(for-each
 (lambda (w)
   (run-fibers
    (lambda ()
      ;; Validation
      (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-spawn-blocking 'bad) #f)))
      (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-blocking-call 'bad) #f)))
      (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-blocking-call-timeout (lambda () 1) -1) #f)))

      ;; Direct blocking call & exception propagation
      (test-equal 42 (fiber-blocking-call (lambda () (+ 20 22))))
      (test-equal 'bp-err
        (with-exception-catcher
         (lambda (e) e)
         (lambda () (fiber-blocking-call (lambda () (raise 'bp-err))))))

      ;; Timed blocking call (immediate hit & timeout expiry)
      (test-equal 'fast-ok
        (fiber-blocking-call-timeout (lambda () 'fast-ok) 2.0 'bp-to))
      (let ((gate (make-mutex)))
        (mutex-lock! gate)
        (test-equal 'bp-to
          (fiber-blocking-call-timeout
           (lambda ()
             (mutex-lock! gate)
             (mutex-unlock! gate)
             'late)
           0.005 'bp-to))
        (mutex-unlock! gate))

      ;; Non-starvation proof on workers=1: 6 blocking tasks wait on an OS mutex
      ;; while normal fibers keep running and finally unlock the mutex.
      (let ((gate (make-mutex))
            (done-cnt (make-atomic-fxbox 0))
            (tasks '()))
        (mutex-lock! gate)
        (let sp ((i 0))
          (if (fx< i 6)
              (begin
                (set! tasks
                      (cons (fiber-spawn-blocking
                             (lambda ()
                               (mutex-lock! gate)
                               (mutex-unlock! gate)
                               (atomic-fxbox+/fetch! done-cnt 1)
                               i))
                            tasks))
                (sp (fx+ i 1)))))
        ;; Normal fibers must NOT be starved even with workers=1
        (let ((ch (make-fiber-channel 4)))
          (with-nursery
           (lambda (nu)
             (fiber-spawn (lambda () (fiber-send! ch 'carrier-alive)) nu)
             (test-equal 'carrier-alive (fiber-recv! ch)))))
        (mutex-unlock! gate)
        (let ((sum 0))
          (for-each (lambda (t) (set! sum (fx+ sum (fiber-await t)))) tasks)
          (test-equal 15 sum)
          (test-equal 6 (atomic-fxbox-ref done-cnt))))

      ;; fiber-select on blocking fiber-task + nursery tracking
      (let ((gate (make-mutex)))
        (mutex-lock! gate)
        (with-nursery
         (lambda (nu)
           (let ((bt (fiber-spawn-blocking
                      (lambda ()
                        (mutex-lock! gate)
                        (mutex-unlock! gate)
                        'selected-blocking)
                      nu)))
             (fiber-spawn (lambda () (fiber-yield) (mutex-unlock! gate)) nu)
             (test-equal 'selected-blocking
               (fiber-select
                 (recv: bt (v) v)
                 (timeout: 5.0 'sel-to)))))))

      ;; Blocking call outside run-fibers fallback verified below
      )
    workers: w))
 '(1 4))

;; Outside run-fibers fallback
(test-equal 99 (fiber-blocking-call (lambda () 99)))
(test-equal 100 (fiber-blocking-call-timeout (lambda () 100) 1.0 'to))

;; 2. Non-Blocking Pipe & Raw FD Readiness (`fiber-pipe`, `fiber-fd-read!`,
;;    `fiber-fd-write!`, `fiber-fd-close!`, `fiber-io-fd-wait-readable!/writable!`)
(for-each
 (lambda (w)
   (run-fibers
    (lambda ()
      (let* ((ppair (fiber-pipe))
             (rfd (car ppair))
             (wfd (cdr ppair))
             (out (u8vector 10 20 30 40 50))
             (in  (make-u8vector 5 0)))
        (with-finally
         (lambda ()
           ;; Empty pipe read timeout returns timeout-val cleanly
           (test-equal 'pipe-to (fiber-fd-read! rfd in 0 5 0.005 'pipe-to))
           (test-equal #f (fiber-io-fd-wait-readable! rfd 0.005))
           (test-equal #t (fiber-io-fd-wait-writable! wfd 2.0))
           ;; Concurrent async writer wakes parked reader fiber via kqueue/epoll
           (with-nursery
            (lambda (nu)
              (let ((rt (fiber-async (lambda () (fiber-fd-read! rfd in 0 5 5.0 'to)) nu)))
                (fiber-spawn
                 (lambda ()
                   (fiber-sleep! 0.005)
                   (test-equal 5 (fiber-fd-write! wfd out 0 5 5.0 'to)))
                 nu)
                (test-equal 5 (fiber-await rt))
                (test-equal out in)))))
         (lambda ()
           (fiber-fd-close! rfd)
           (fiber-fd-close! wfd)))))
    workers: w))
 '(1 4))

;; 3. Native Async TCP Networking: Echo, Multi-KB write-all!, 24 Concurrent Clients
;;    on workers=1 & workers=4 (Zero Carrier Blocking), Timeouts & Close-Drain
(for-each
 (lambda (w)
   (run-fibers
    (lambda ()
      ;; Validation
      (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-tcp-listen 123 0) #f)))
      (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-tcp-accept! 'bad) #f)))
      (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-tcp-read! 'bad (make-u8vector 4)) #f)))

      ;; Basic echo + ephemeral port + accept/read timeout + close-while-blocked drain
      (with-fiber-tcp-listener
       "127.0.0.1" 0
       (lambda (ln)
         (let ((port (fiber-tcp-listener-port ln)))
           (test-equal #t (fiber-tcp-listener? ln))
           (test-equal #t (fx> port 0))
           (test-equal #f (fiber-tcp-listener-closed? ln))
           ;; Accept timeout when no client connects
           (test-equal 'acc-to (fiber-tcp-accept! ln 0.005 'acc-to))

           ;; 24 concurrent echo clients even on workers=1 (proves non-blocking reactor!)
           (let ((n-clients 24)
                 (payload-size 16384))
             (let ((payload (make-u8vector payload-size 0)))
               (let fill ((i 0))
                 (if (fx< i payload-size)
                     (begin
                       (u8vector-set! payload i (fxand i 255))
                       (fill (fx+ i 1)))))
               (with-nursery
                (lambda (nu)
                  ;; Server accept loop handles exactly n-clients concurrently
                  (fiber-spawn
                   (lambda ()
                     (let accept-lp ((k 0))
                       (if (fx< k n-clients)
                           (let ((conn (fiber-tcp-accept! ln 5.0 'to)))
                             (test-equal #t (fiber-tcp-stream? conn))
                             (fiber-spawn
                              (lambda ()
                                (with-fiber-tcp-stream
                                 conn
                                 (lambda (s)
                                   (let ((buf (make-u8vector 4096)))
                                     (let echo-lp ()
                                       (let ((n (fiber-tcp-read! s buf 0 4096 5.0 'to)))
                                         (if (and (fixnum? n) (fx> n 0))
                                             (begin
                                               (fiber-tcp-write-all! s buf 0 n 5.0 'to)
                                               (echo-lp)))))))))
                              nu)
                             (accept-lp (fx+ k 1))))))
                   nu)
                  ;; Launch n-clients concurrent TCP clients
                  (let ((client-tasks '()))
                    (let clp ((c 0))
                      (if (fx< c n-clients)
                          (begin
                            (set! client-tasks
                                  (cons
                                   (fiber-async
                                    (lambda ()
                                      (let ((s (fiber-tcp-connect! "127.0.0.1" port 5.0 'to)))
                                        (test-equal #t (fiber-tcp-stream? s))
                                        (with-fiber-tcp-stream
                                         s
                                         (lambda (st)
                                           (test-equal payload-size
                                             (fiber-tcp-write-all! st payload 0 payload-size 5.0 'to))
                                           (let ((got (make-u8vector payload-size 0)))
                                             (let rlp ((pos 0))
                                               (if (fx< pos payload-size)
                                                   (let ((n (fiber-tcp-read! st got pos payload-size 5.0 'to)))
                                                     (if (and (fixnum? n) (fx> n 0))
                                                         (rlp (fx+ pos n))
                                                         pos))
                                                   pos))
                                             (equal? got payload))))))
                                    nu)
                                   client-tasks))
                            (clp (fx+ c 1)))))
                    (for-each (lambda (t) (test-equal #t (fiber-await t))) client-tasks))))))

           ;; Read timeout & close-while-reading zero-orphan wakeup
           (with-nursery
            (lambda (nu)
              (let ((srv-task (fiber-async (lambda () (fiber-tcp-accept! ln 5.0 'to)) nu))
                    (cli (fiber-tcp-connect! "127.0.0.1" port 5.0 'to)))
                (let ((srv (fiber-await srv-task)))
                  (with-fiber-tcp-stream
                   cli
                   (lambda (c)
                     (with-fiber-tcp-stream
                      srv
                      (lambda (s)
                        (let ((b (make-u8vector 16)))
                          (test-equal 'rd-to (fiber-tcp-read! s b 0 16 0.005 'rd-to))
                          ;; Close local stream while another fiber is blocked in read!
                          (let ((blocked-r (fiber-async (lambda () (fiber-tcp-read! s b 0 16)) nu)))
                            (fiber-sleep! 0.005)
                            (fiber-tcp-close! s)
                            (test-equal #t (fiber-tcp-stream-closed? s))
                            (test-equal 0 (fiber-await blocked-r))))))))))))))
       128)

      ;; Close listener while a fiber is blocked in `fiber-tcp-accept!` -> wakes with #!eof
      (let ((ln (fiber-tcp-listen "127.0.0.1" 0)))
        (with-nursery
         (lambda (nu)
           (let ((acc-t (fiber-async (lambda () (fiber-tcp-accept! ln)) nu)))
             (fiber-sleep! 0.005)
             (fiber-tcp-listener-close! ln)
             (test-equal #t (fiber-tcp-listener-closed? ln))
             (test-equal #!eof (fiber-await acc-t))))))

      ;; 4. Native `fiber-select` on `fiber-tcp-listener` and `fiber-tcp-stream` (14/14 endpoints)
      (with-fiber-tcp-listener
       "127.0.0.1" 0
       (lambda (ln)
         (let ((port (fiber-tcp-listener-port ln))
               (cancel (make-fiber-cancel-token))
               (msg (u8vector 72 101 108 108 111))) ; "Hello"
           (with-nursery
            (lambda (nu)
              ;; Multiplex accept vs cancel-token via fiber-select
              (let ((srv-res
                     (fiber-async
                      (lambda ()
                        (let ((conn (fiber-select
                                      (recv: ln (c) c)
                                      (recv: cancel (_) 'cancelled)
                                      (timeout: 5.0 'to))))
                          (with-fiber-tcp-stream
                           conn
                           (lambda (s)
                             ;; Multiplex TCP stream chunk read vs cancel-token via fiber-select
                             (let ((chunk (fiber-select
                                            (recv: s (bs) bs)
                                            (recv: cancel (_) 'cancelled)
                                            (timeout: 5.0 'to))))
                               chunk)))))
                      nu)))
                (fiber-sleep! 0.005)
                (let ((cli (fiber-tcp-connect! "127.0.0.1" port 5.0 'to)))
                  (with-fiber-tcp-stream
                   cli
                   (lambda (c)
                     (fiber-sleep! 0.005)
                     (fiber-tcp-write-all! c msg 0 5 5.0 'to))))
                (test-equal msg (fiber-await srv-res)))))))
       128)

      ;; fiber-select wakes cleanly on listener close & stream peer EOF
      (let ((ln (fiber-tcp-listen "127.0.0.1" 0)))
        (with-nursery
         (lambda (nu)
           (let ((st (fiber-async
                      (lambda ()
                        (fiber-select
                          (recv: ln (c) (if (eof-object? c) 'ln-eof 'got-conn))
                          (timeout: 5.0 'to)))
                      nu)))
             (fiber-sleep! 0.005)
             (fiber-tcp-listener-close! ln)
             (test-equal 'ln-eof (fiber-await st))))))

      ;; 5. Fused exact/all pipe & TCP I/O + >64-buffer scatter/gather readv/writev
      (let* ((pp (fiber-pipe))
             (rfd (car pp))
             (wfd (cdr pp))
             (payload (make-u8vector 256 0))
             (got (make-u8vector 256 0)))
        (let lp ((i 0))
          (if (fx< i 256)
              (begin (u8vector-set! payload i (fxand (fx* i 7) 255)) (lp (fx+ i 1)))))
        (with-finally
         (lambda ()
           (with-nursery
            (lambda (nu)
              (let ((rt (fiber-async
                         (lambda () (fiber-fd-read-exact! rfd got 0 256 5.0 'to))
                         nu)))
                (test-equal 100 (fiber-fd-write-all! wfd payload 0 100 5.0 'to))
                (fiber-sleep! 0.002)
                (test-equal 156 (fiber-fd-write-all! wfd payload 100 256 5.0 'to))
                (test-equal 256 (fiber-await rt))
                (test-equal payload got)))))
         (lambda ()
           (fiber-fd-close! rfd)
           (fiber-fd-close! wfd))))

      ;; TCP read-exact! + 72-buffer scatter/gather readv!/writev! (>64 iovec chunking!)
      (with-fiber-tcp-listener
       "127.0.0.1" 0
       (lambda (ln)
         (let* ((port (fiber-tcp-listener-port ln))
                (nbufs 72)
                (blen 32)
                (total-bytes (fx* nbufs blen))
                (tx-vecs (let ((v (make-vector nbufs #f)))
                           (let lp ((i 0))
                             (if (fx< i nbufs)
                                 (begin
                                   (vector-set! v i (make-u8vector blen (fxand (fx+ i 13) 255)))
                                   (lp (fx+ i 1)))))
                           v))
                (rx-vecs (let ((v (make-vector nbufs #f)))
                           (let lp ((i 0))
                             (if (fx< i nbufs)
                                 (begin
                                   (vector-set! v i (make-u8vector blen 0))
                                   (lp (fx+ i 1)))))
                           v)))
           (with-nursery
            (lambda (nu)
              (let ((srv (fiber-async
                          (lambda ()
                            (with-fiber-tcp-stream
                             (fiber-tcp-accept! ln 5.0 'to)
                             (lambda (s)
                               (let ((hdr (make-u8vector 16 0)))
                                 (test-equal 16 (fiber-tcp-read-exact! s hdr 0 16 5.0 'to))
                                 (test-equal total-bytes (fiber-tcp-readv! s rx-vecs 5.0 'to))
                                 (fiber-tcp-write-all! s hdr 0 16 5.0 'to)))))
                          nu)))
                (with-fiber-tcp-stream
                 (fiber-tcp-connect! "127.0.0.1" port 5.0 'to)
                 (lambda (c)
                   (let ((hdr (make-u8vector 16 42))
                         (ack (make-u8vector 16 0)))
                     (test-equal 16 (fiber-tcp-write-all! c hdr 0 16 5.0 'to))
                     (test-equal total-bytes (fiber-tcp-writev! c tx-vecs 5.0 'to))
                     (test-equal 16 (fiber-tcp-read-exact! c ack 0 16 5.0 'to))
                     (test-equal hdr ack))))
                (fiber-await srv)
                (let chk ((i 0))
                  (if (fx< i nbufs)
                      (begin
                        (test-equal (vector-ref tx-vecs i) (vector-ref rx-vecs i))
                        (chk (fx+ i 1))))))))))
       128))
    workers: w))
 '(1 4))

;; 6. Persistent Multi-Epoch fiber-runtime (ABA-immune epoch reuse, error propagation,
;;    concurrent external OS-thread block-on, nested-call rejection, and shutdown!)
(for-each
 (lambda (w)
   (with-fiber-runtime
    (lambda (rt)
      (test-equal #t (fiber-runtime? rt))
      (test-equal w (fiber-runtime-workers rt))
      (test-equal #f (fiber-runtime-closed? rt))
      ;; 20 sequential epochs including nurseries & async pipes (stress monotonic epoch-seq)
      (let ep ((i 0))
        (if (fx< i 20)
            (begin
              (let ((res (fiber-runtime-block-on
                          rt
                          (lambda ()
                            (with-nursery
                             (lambda (n)
                               (let ((t1 (fiber-async (lambda () (fx+ i 10)) n))
                                     (t2 (fiber-async
                                          (lambda ()
                                            (let* ((pp (fiber-pipe))
                                                   (r (car pp)) (wr (cdr pp))
                                                   (b (u8vector (fxand i 255)))
                                                   (o (u8vector 0)))
                                              (with-finally
                                               (lambda ()
                                                 (fiber-fd-write-all! wr b 0 1)
                                                 (fiber-fd-read-exact! r o 0 1)
                                                 (u8vector-ref o 0))
                                               (lambda ()
                                                 (fiber-fd-close! r)
                                                 (fiber-fd-close! wr)))))
                                          n)))
                                 (fx+ (fiber-await t1) (fiber-await t2)))))))))
                (test-equal (fx+ (fx+ i 10) (fxand i 255)) res))
              (ep (fx+ i 1)))))
      ;; Exception propagation across block-on leaves runtime healthy for next epoch
      (test-equal 'caught-rt-err
                  (with-exception-catcher
                   (lambda (e) e)
                   (lambda ()
                     (fiber-runtime-block-on rt (lambda () (raise 'caught-rt-err))))))
      (test-equal 'healthy-after-err
                  (fiber-runtime-block-on rt (lambda () 'healthy-after-err)))
      ;; Nested block-on inside an active fiber carrier is rejected
      (test-equal 'nested-rejected
                  (fiber-runtime-block-on
                   rt
                   (lambda ()
                     (with-exception-catcher
                      (lambda (_) 'nested-rejected)
                      (lambda () (fiber-runtime-block-on rt (lambda () 1)))))))
      ;; Concurrent external OS threads calling fiber-runtime-block-on serialize cleanly
      (let* ((th1 (thread-start!
                   (make-thread
                    (lambda ()
                      (fiber-runtime-block-on rt (lambda () (fiber-yield) 101))))))
             (th2 (thread-start!
                   (make-thread
                    (lambda ()
                      (fiber-runtime-block-on rt (lambda () (fiber-yield) 202)))))))
        (test-equal 303 (fx+ (thread-join! th1) (thread-join! th2)))))
    workers: w)
   ;; Explicit shutdown is idempotent and rejects subsequent block-on
   (let ((rt (make-fiber-runtime workers: w)))
     (test-equal 42 (fiber-runtime-block-on rt (lambda () 42)))
     (fiber-runtime-shutdown! rt)
     (fiber-runtime-shutdown! rt)
     (test-equal #t (fiber-runtime-closed? rt))
     (test-equal 'closed-err
                 (with-exception-catcher
                  (lambda (_) 'closed-err)
                  (lambda () (fiber-runtime-block-on rt (lambda () 1)))))
     (test-equal 'closed-spawn-err
                 (with-exception-catcher
                  (lambda (_) 'closed-spawn-err)
                  (lambda () (fiber-runtime-spawn rt (lambda () 1)))))))
 '(1 4))

;; 7. Lock-Free Concurrent fiber-runtime-spawn / fiber-runtime-join! & Shutdown Drain
(for-each
 (lambda (w)
   (with-fiber-runtime
    (lambda (rt)
      ;; 16 concurrent external OS threads spawning & joining simultaneously
      (let* ((threads
              (let lp ((i 0) (acc '()))
                (if (fx= i 16)
                    acc
                    (lp (fx+ i 1)
                        (cons (thread-start!
                               (make-thread
                                (lambda ()
                                  (let ((h (fiber-runtime-spawn
                                            rt
                                            (lambda ()
                                              (fiber-yield)
                                              (fx* (fx+ i 1) 10)))))
                                    (if (not (fiber-runtime-join-handle? h))
                                        (error "expected fiber-runtime-join-handle"))
                                    (fiber-runtime-join! h)))))
                              acc)))))
             (sum (let lp ((ts threads) (s 0))
                    (if (null? ts) s (lp (cdr ts) (fx+ s (thread-join! (car ts))))))))
        (test-equal 1360 sum))
      ;; Exception propagation through fiber-runtime-join!
      (let ((eh (fiber-runtime-spawn rt (lambda () (raise 'spawn-boom)))))
        (test-equal #t (fiber-runtime-join-handle? eh))
        (test-equal 'spawn-boom
                    (with-exception-catcher
                     (lambda (e) e)
                     (lambda () (fiber-runtime-join! eh)))))
      ;; block-on completes independently while background spawn sleeps 25ms
      (let* ((bg-done (make-vector 1 #f))
             (bh (fiber-runtime-spawn
                  rt
                  (lambda ()
                    (fiber-sleep! 0.025)
                    (vector-set! bg-done 0 #t)
                    'bg-ok)))
             (fast-val (fiber-runtime-block-on rt (lambda () 'fast-ok))))
        (test-equal 'fast-ok fast-val)
        (test-equal 'bg-ok (fiber-runtime-join! bh))
        (test-equal #t (vector-ref bg-done 0)))
      ;; Calling fiber-runtime-join! or fiber-runtime-shutdown! inside carrier is rejected
      (let ((h0 (fiber-runtime-spawn rt (lambda () 77))))
        (test-equal 'join-rejected
                    (fiber-runtime-block-on
                     rt
                     (lambda ()
                       (with-exception-catcher
                        (lambda (_) 'join-rejected)
                        (lambda () (fiber-runtime-join! h0))))))
        (test-equal 'shutdown-rejected
                    (fiber-runtime-block-on
                     rt
                     (lambda ()
                       (with-exception-catcher
                        (lambda (_) 'shutdown-rejected)
                        (lambda () (fiber-runtime-shutdown! rt))))))
        (test-equal 77 (fiber-runtime-join! h0))))
    workers: w)
   ;; Graceful shutdown drains ALL background spawned tasks with zero orphans,
   ;; handles concurrent shutdown! from 2 OS threads, and allows post-shutdown join!
   (let* ((rt (make-fiber-runtime workers: w))
          (done-vec (make-vector 8 #f))
          (handles
           (let lp ((i 0) (acc '()))
             (if (fx= i 8)
                 acc
                 (lp (fx+ i 1)
                     (cons (fiber-runtime-spawn
                            rt
                            (lambda ()
                              (fiber-sleep! 0.015)
                              (vector-set! done-vec i #t)
                              (fx+ i 100)))
                           acc)))))
          (s1 (thread-start! (make-thread (lambda () (fiber-runtime-shutdown! rt)))))
          (s2 (thread-start! (make-thread (lambda () (fiber-runtime-shutdown! rt))))))
     (thread-join! s1)
     (thread-join! s2)
     (test-equal #t (fiber-runtime-closed? rt))
     (let chk ((i 0))
       (if (fx< i 8)
           (begin
             (test-equal #t (vector-ref done-vec i))
             (chk (fx+ i 1)))))
     ;; Joining handles whose tasks finished during shutdown drain works cleanly
     (let ((hsum (let lp ((hs handles) (s 0))
                   (if (null? hs) s (lp (cdr hs) (fx+ s (fiber-runtime-join! (car hs))))))))
       (test-equal 828 hsum))))
 '(1 4))

;; 8. Zero-Syscall Edge-Epoch Dekker fiber-select on Multi-TCP + Channel + Close
(for-each
 (lambda (w)
   (run-fibers
    (lambda ()
      (with-fiber-tcp-listener
       "127.0.0.1" 0
       (lambda (ln)
         (let ((port (fiber-tcp-listener-port ln))
               (ctrl-ch (make-fiber-channel 4)))
           (with-nursery
            (lambda (nu)
              ;; 4 concurrent TCP writers each sending 25 x 32-byte messages
              (let slp ((i 0))
                (if (fx< i 4)
                    (begin
                      (fiber-spawn
                       (lambda ()
                         (with-fiber-tcp-stream
                          (fiber-tcp-connect! "127.0.0.1" port 5.0 'to)
                          (lambda (c)
                            (let ((buf (make-u8vector 32 (fx+ i 1))))
                              (let mlp ((m 0))
                                (if (fx< m 25)
                                    (begin
                                      (fiber-tcp-write-all! c buf 0 32 5.0 'to)
                                      (fiber-yield)
                                      (mlp (fx+ m 1)))))))))
                       nu)
                      (slp (fx+ i 1)))))
              (fiber-spawn
               (lambda ()
                 (fiber-sleep! 0.005)
                 (fiber-send! ctrl-ch 'ctrl-ping))
               nu)
              (let* ((s0 (fiber-tcp-accept! ln 5.0 'to))
                     (s1 (fiber-tcp-accept! ln 5.0 'to))
                     (s2 (fiber-tcp-accept! ln 5.0 'to))
                     (s3 (fiber-tcp-accept! ln 5.0 'to)))
                (with-finally
                 (lambda ()
                   (let ((ctrl-got #f)
                         (target (fx* 4 (fx* 25 32))))
                     (let rlp ((got 0)
                               (ops (list (cons 'recv s0)
                                          (cons 'recv s1)
                                          (cons 'recv s2)
                                          (cons 'recv s3)
                                          (cons 'recv ctrl-ch))))
                       (if (or (fx< got target) (not ctrl-got))
                           (call-with-values
                            (lambda () (fiber-select-ops ops #f 5.0 (lambda () (values -2 'to))))
                            (lambda (idx v)
                              (cond
                                ((fx= idx -2)
                                 (error "edge-epoch select timed out" got ctrl-got))
                                ((eq? v 'ctrl-ping)
                                 (set! ctrl-got #t)
                                 (rlp got ops))
                                ((eof-object? v)
                                 (let rm ((xs ops) (k 0) (acc '()))
                                   (if (null? xs)
                                       (rlp got (reverse acc))
                                       (if (fx= k idx)
                                           (rm (cdr xs) (fx+ k 1) acc)
                                           (rm (cdr xs) (fx+ k 1) (cons (car xs) acc))))))
                                (else
                                 (rlp (fx+ got (u8vector-length v)) ops)))))
                           (begin
                             (test-equal target got)
                             (test-equal #t ctrl-got))))))
                 (lambda ()
                   (fiber-tcp-close! s0)
                   (fiber-tcp-close! s1)
                   (fiber-tcp-close! s2)
                   (fiber-tcp-close! s3))))))))
       128)
      ;; Concurrent listener close wakes fiber-select cleanly with #!eof
      (let ((ln2 (fiber-tcp-listen "127.0.0.1" 0)))
        (with-nursery
         (lambda (nu)
           (fiber-spawn
            (lambda ()
              (fiber-sleep! 0.01)
              (fiber-tcp-listener-close! ln2))
            nu)
           (let ((res (fiber-select
                       (recv: ln2 (v) v)
                       (timeout: 2.0 'to))))
             (test-equal #t (eof-object? res))))))
      ;; Co-resident r-fast (fiber-tcp-read!) + r-sel-fast (fiber-select timeout) on same stream:
      ;; when select times out & unregisters r-sel-fast, r-fast's has_waiter MUST stay armed!
      (with-fiber-tcp-listener
       "127.0.0.1" 0
       (lambda (ln3)
         (let ((port (fiber-tcp-listener-port ln3)))
           (with-nursery
            (lambda (nu)
              (let ((got-byte (make-vector 1 0))
                    (rd-started (make-fiber-oneshot)))
                (fiber-spawn
                 (lambda ()
                   (with-fiber-tcp-stream
                    (fiber-tcp-connect! "127.0.0.1" port 5.0 'to)
                    (lambda (c)
                      (fiber-oneshot-recv! rd-started)
                      (fiber-sleep! 0.025)
                      (fiber-tcp-write-all! c (u8vector 99) 0 1 5.0 'to))))
                 nu)
                (with-fiber-tcp-stream
                 (fiber-tcp-accept! ln3 5.0 'to)
                 (lambda (s)
                   (with-nursery
                    (lambda (sn)
                      ;; Direct reader parks in r-fast
                      (fiber-spawn
                       (lambda ()
                         (let ((b (make-u8vector 1 0)))
                           (fiber-oneshot-send! rd-started #t)
                           (test-equal 1 (fiber-tcp-read-exact! s b 0 1 2.0 'to))
                           (vector-set! got-byte 0 (u8vector-ref b 0))))
                       sn)
                      ;; Select parks in r-sel-fast and times out at 5ms -> unregisters r-sel-fast
                      (fiber-spawn
                       (lambda ()
                         (let ((r (fiber-select
                                   (recv: s (v) v)
                                   (timeout: 0.005 'sel-to))))
                           (test-equal 'sel-to r)))
                       sn)))
                   (test-equal 99 (vector-ref got-byte 0)))))))))
       128))
    workers: w))
 '(1 4))

;; 8b. Pre-park non-blocking poll, 128B FD slab isolation, direct empty-queue
;;     edge park, mixed fast+select batch compaction, & monotonic I/O timeout
(let ((bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     ;; (a) 8 concurrent pipe ping-pong lanes x 60 rounds (exercises pre-park hit & batch dispatch)
     (with-nursery
      (lambda (nu)
        (let lp ((lane 0))
          (when (fx< lane 8)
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
                            (let rlp ((i 0))
                              (when (fx< i 60)
                                (if (not (fx= 16 (fiber-fd-read-exact! r1 b 0 16 2.0 'to)))
                                    (atomic-fxbox+/fetch! bad 1))
                                (u8vector-set! b 0 (fxand (fx+ (u8vector-ref b 0) 1) 255))
                                (fiber-fd-write-all! w2 b 0 16 2.0 'to)
                                (rlp (fx+ i 1))))))
                        pn)
                       (let ((tx (make-u8vector 16 lane))
                             (rx (make-u8vector 16 0)))
                         (let ilp ((i 0))
                           (when (fx< i 60)
                             (u8vector-set! tx 0 (fxand i 255))
                             (fiber-fd-write-all! w1 tx 0 16 2.0 'to)
                             (let ((k (fiber-fd-read-exact! r2 rx 0 16 2.0 'to)))
                               (if (or (not (fx= k 16))
                                       (not (fx= (u8vector-ref rx 0) (fxand (fx+ i 1) 255))))
                                   (atomic-fxbox+/fetch! bad 1)))
                             (ilp (fx+ i 1))))))))
                  (lambda ()
                    (fiber-fd-close! r1) (fiber-fd-close! w1)
                    (fiber-fd-close! r2) (fiber-fd-close! w2)))))
             nu)
            (lp (fx+ lane 1))))))
     ;; (b) Mixed direct r-fast + fiber-select r-sel-fast simultaneous batch compaction
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let* ((port (fiber-tcp-listener-port ln))
               (got-direct (make-atomic-fxbox 0))
               (got-sel (make-atomic-fxbox 0))
               (gate (make-fiber-latch 1)))
          (with-nursery
           (lambda (nu)
             ;; 4 direct-read pairs + 4 select-read pairs woken together
             (let sp ((i 0))
               (when (fx< i 8)
                 (let ((is-sel? (fx= (fxand i 1) 1)))
                   (fiber-spawn
                    (lambda ()
                      (with-fiber-tcp-stream
                       (fiber-tcp-connect! "127.0.0.1" port 2.0 'to)
                       (lambda (c)
                         (fiber-latch-wait! gate)
                         (let ((msg (make-u8vector 8 (fx+ i 10))))
                           (fiber-tcp-write-all! c msg 0 8 2.0 'to)))))
                    nu)
                   (let ((srv (fiber-tcp-accept! ln 2.0 'to)))
                     (fiber-spawn
                      (lambda ()
                        (with-fiber-tcp-stream
                         srv
                         (lambda (s)
                           (if is-sel?
                               (let ((r (fiber-select (recv: s (v) v) (timeout: 2.0 'to))))
                                 (if (and (u8vector? r) (fx> (u8vector-length r) 0)
                                          (fx= (u8vector-ref r 0) (fx+ i 10)))
                                     (atomic-fxbox+/fetch! got-sel 1)
                                     (atomic-fxbox+/fetch! bad 1)))
                               (let ((b (make-u8vector 8 0)))
                                 (if (and (fx= 8 (fiber-tcp-read-exact! s b 0 8 2.0 'to))
                                          (fx= (u8vector-ref b 0) (fx+ i 10)))
                                     (atomic-fxbox+/fetch! got-direct 1)
                                     (atomic-fxbox+/fetch! bad 1)))))))
                      nu)))
                 (sp (fx+ i 1))))
             (fiber-sleep! 0.003)
             (fiber-latch-count-down! gate 1)))
          (test-equal 4 (atomic-fxbox-ref got-direct))
          (test-equal 4 (atomic-fxbox-ref got-sel))))
      64))
   workers: (max 2 (min 8 (##current-vm-processor-count))))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 8c. Fused r-sel-fast batch dispatch, 1..4 all-TCP fiber-select-ops fused C
;;     poll/reg/unreg fast path (hit/EOF/closed/blocking), & UDP monotonic timeout
(let ((bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     ;; (a) 4 parallel 4-stream TCP mux lanes (exercises fused r-sel-fast + tcp4 poll/reg/unreg)
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln))
              (done (make-atomic-fxbox 0)))
          (with-nursery
           (lambda (nu)
             (let lane-lp ((lane 0))
               (when (fx< lane 4)
                 (fiber-spawn
                  (lambda ()
                    (with-nursery
                     (lambda (wn)
                       (let wlp ((j 0))
                         (when (fx< j 4)
                           (fiber-spawn
                            (lambda ()
                              (with-fiber-tcp-stream
                               (fiber-tcp-connect! "127.0.0.1" port 5.0 'to)
                               (lambda (c)
                                 (let ((msg (make-u8vector 24 (fx+ (fx* lane 4) j))))
                                   (let mlp ((m 0))
                                     (when (fx< m 20)
                                       (fiber-tcp-write-all! c msg 0 24 5.0 'to)
                                       (if (fx= (fxand m 3) 0) (fiber-yield))
                                       (mlp (fx+ m 1))))))))
                            wn)
                           (wlp (fx+ j 1)))))
                     ))
                  nu)
                 (lane-lp (fx+ lane 1))))
             ;; Accept all 16 server sockets and multiplex in 4 groups of 4 via no-timeout fiber-select-ops
             (let acc-lp ((grp 0))
               (when (fx< grp 4)
                 (let* ((s0 (fiber-tcp-accept! ln 5.0 'to))
                        (s1 (fiber-tcp-accept! ln 5.0 'to))
                        (s2 (fiber-tcp-accept! ln 5.0 'to))
                        (s3 (fiber-tcp-accept! ln 5.0 'to)))
                   (fiber-spawn
                    (lambda ()
                      (with-finally
                       (lambda ()
                         (let rlp ((got 0)
                                   (ops (list (cons 'recv s0) (cons 'recv s1)
                                              (cons 'recv s2) (cons 'recv s3))))
                           (if (pair? ops)
                               (call-with-values
                                (lambda () (fiber-select-ops ops))
                                (lambda (idx v)
                                  (if (eof-object? v)
                                      (let rm ((xs ops) (k 0) (acc '()))
                                        (if (null? xs)
                                            (rlp got (reverse acc))
                                            (if (fx= k idx)
                                                (rm (cdr xs) (fx+ k 1) acc)
                                                (rm (cdr xs) (fx+ k 1) (cons (car xs) acc)))))
                                      (rlp (fx+ got (u8vector-length v)) ops))))
                               (if (fx= got (fx* 4 (fx* 20 24)))
                                   (atomic-fxbox+/fetch! done 1)
                                   (atomic-fxbox+/fetch! bad 1)))))
                       (lambda ()
                         (fiber-tcp-close! s0) (fiber-tcp-close! s1)
                         (fiber-tcp-close! s2) (fiber-tcp-close! s3))))
                    nu))
                 (acc-lp (fx+ grp 1))))))
          (test-equal 4 (atomic-fxbox-ref done))))
      128)
     ;; (b) Already-closed TCP stream in 1-arm and 2-arm tcp4 fast path returns #!eof immediately
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let* ((port (fiber-tcp-listener-port ln))
               (c (fiber-tcp-connect! "127.0.0.1" port 2.0 'to))
               (s (fiber-tcp-accept! ln 2.0 'to)))
          (fiber-tcp-close! c)
          (call-with-values
           (lambda () (fiber-select-ops (list (cons 'recv c))))
           (lambda (idx v)
             (if (not (and (fx= idx 0) (eof-object? v)))
                 (atomic-fxbox+/fetch! bad 1))))
          (call-with-values
           (lambda () (fiber-select-ops (list (cons 'recv s) (cons 'recv c))))
           (lambda (idx v)
             (if (not (and (or (fx= idx 0) (fx= idx 1)) (eof-object? v)))
                 (atomic-fxbox+/fetch! bad 1))))
          (fiber-tcp-close! s)))
      16)
     ;; (c) UDP monotonic timeout on recv-from! & connected recv!
     (with-fiber-udp-socket
      "127.0.0.1" 0
      (lambda (u)
        (let ((b (make-u8vector 16 0)))
          (if (not (eq? 'udp-to (fiber-udp-recv-from! u b 0 16 0.005 'udp-to)))
              (atomic-fxbox+/fetch! bad 1))
          (fiber-udp-connect! u "127.0.0.1" (fiber-udp-socket-port u))
          (if (not (eq? 'udp-to2 (fiber-udp-recv! u b 0 16 0.005 'udp-to2)))
              (atomic-fxbox+/fetch! bad 1))))))
   workers: (max 8 (##current-vm-processor-count)))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; High-fanout (>64 colliding mod-64 FDs) TCP connect/echo/close + optimistic UDP echo SMP stress
(let ((bad (make-atomic-fxbox 0))
      (done (make-atomic-fxbox 0))
      (nconns 72))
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
                                     (let ((b (make-u8vector 32 0)))
                                       (if (fx= (fiber-tcp-read-exact! st b 0 32 5.0 #f) 32)
                                           (fiber-tcp-write-all! st b 0 32 5.0 #f)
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
                                 (fiber-tcp-set-nodelay! st #t)
                                 (let ((tx (make-u8vector 32 (fxand i 255)))
                                       (rx (make-u8vector 32 0)))
                                   (fiber-tcp-write-all! st tx 0 32 5.0 #f)
                                   (if (and (fx= (fiber-tcp-read-exact! st rx 0 32 5.0 #f) 32)
                                            (fx= (u8vector-ref rx 0) (fxand i 255))
                                            (fx= (u8vector-ref rx 31) (fxand i 255)))
                                       (atomic-fxbox+/fetch! done 1)
                                       (atomic-fxbox+/fetch! bad 1)))))
                              (atomic-fxbox+/fetch! bad 1))))
                      nu)
                     (lp (fx+ i 1)))))))))
      256)
     ;; Optimistic zero-touch UDP send-to! & connected send! echo
     (with-fiber-udp-socket
      "127.0.0.1" 0
      (lambda (srv)
        (with-fiber-udp-socket
         "127.0.0.1" 0
         (lambda (cli)
           (let ((sport (fiber-udp-socket-port srv))
                 (tx (make-u8vector 48 65))
                 (rx (make-u8vector 48 0)))
             (fiber-udp-send-to! cli tx "127.0.0.1" sport)
             (call-with-values
              (lambda () (fiber-udp-recv-from! srv rx 0 48 2.0 #f))
              (lambda (n h p)
                (if (not (and (fixnum? n) (fx= n 48) (fx= (u8vector-ref rx 0) 65)))
                    (atomic-fxbox+/fetch! bad 1)
                    (fiber-udp-send-to! srv rx h p))))
             (call-with-values
              (lambda () (fiber-udp-recv-from! cli rx 0 48 2.0 #f))
              (lambda (n h p)
                (if (not (and (fixnum? n) (fx= n 48)))
                    (atomic-fxbox+/fetch! bad 1))))
             (fiber-udp-connect! cli "127.0.0.1" sport)
             (fiber-udp-send! cli tx)
             (call-with-values
              (lambda () (fiber-udp-recv-from! srv rx 0 48 2.0 #f))
              (lambda (n h p)
                (if (not (and (fixnum? n) (fx= n 48)))
                    (atomic-fxbox+/fetch! bad 1))))))))))
   workers: (max 8 (##current-vm-processor-count)))
  (test-equal nconns (atomic-fxbox-ref done))
  (test-equal 0 (atomic-fxbox-ref bad)))

;;;============================================================================
