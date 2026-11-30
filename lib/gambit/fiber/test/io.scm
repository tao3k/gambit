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
             (test-equal 'ln-eof (fiber-await st)))))))
    workers: w))
 '(1 4))

;;;============================================================================
