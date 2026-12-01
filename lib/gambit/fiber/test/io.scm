;;;============================================================================

;;; File: "io.scm"

;;; Native Async I/O Reactor (kqueue/epoll/poll), Non-Blocking TCP Networking,
;;; Pipe/FD Readiness, Select I/O Arms & Dedicated OS Blocking-Offload Pool Tests

;;;============================================================================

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
            (any-s (fiber-resolve-host! "localhost" 'any 5.0 'to)))
        (test-equal #t (and (pair? v4s) (member '("127.0.0.1" . ipv4) v4s) #t))
        (test-equal #t (and (pair? v6s) (member '("::1" . ipv6) v6s) #t))
        (test-equal #t (pair? any-s)))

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

;;;============================================================================
