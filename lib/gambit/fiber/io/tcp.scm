;;;============================================================================

;;; File: "io/tcp.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Non-Blocking Async TCP Listener & Stream (Native fiber-select & Vectored I/O)

(define-type fiber-tcp-listener
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000032
  constructor: %make-fiber-tcp-listener
  predicate: fiber-tcp-listener?
  (fd     %ftcpl-fd)
  (port   %ftcpl-port)
  (sched  %ftcpl-sched)
  (closed %ftcpl-closed))  ;; fxatom: 0=OPEN, 1=CLOSED

(define-type fiber-tcp-stream
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000033
  constructor: %make-fiber-tcp-stream
  predicate: fiber-tcp-stream?
  (fd     %ftcps-fd)
  (sched  %ftcps-sched)
  (closed %ftcps-closed))  ;; fxatom: 0=OPEN, 1=CLOSED

(define (fiber-tcp-listen host port #!optional (backlog 128) (reuseport? #f))
  (if (not (string? host))
      (error "fiber-tcp-listen: expected host string" host))
  (if (or (not (fixnum? port)) (fx< port 0) (fx> port 65535))
      (error "fiber-tcp-listen: expected port 0..65535" port))
  (if (or (not (fixnum? backlog)) (fx< backlog 1))
      (error "fiber-tcp-listen: expected positive backlog" backlog))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (res (%io-c-tcp-listen host port backlog reuseport?))
         (fd (s32vector-ref res 0))
         (bport (s32vector-ref res 1)))
    (if (fx< fd 0)
        (error "fiber-tcp-listen: failed to bind/listen" host port))
    (%io-prearm-fd-mask! sched fd 1)
    (%make-fiber-tcp-listener fd bport sched (%make-fxatom 0))))

(define (fiber-tcp-listener-port listener)
  (if (not (fiber-tcp-listener? listener))
      (error "fiber-tcp-listener-port: expected fiber-tcp-listener" listener))
  (%ftcpl-port listener))

(define (fiber-tcp-listener-closed? listener)
  (if (not (fiber-tcp-listener? listener))
      (error "fiber-tcp-listener-closed?: expected fiber-tcp-listener" listener))
  (not (fx= (%fxatom-load-acq (%ftcpl-closed listener)) 0)))

(define (fiber-tcp-listener-close! listener)
  (if (not (fiber-tcp-listener? listener))
      (error "fiber-tcp-listener-close!: expected fiber-tcp-listener" listener))
  (if (fx= (%fxatom-cas-seq! (%ftcpl-closed listener) 0 1) 0)
      (%io-close-fd! (%ftcpl-sched listener) (%ftcpl-fd listener)))
  #!void)

;; Non-blocking accept helper for fiber-select: returns `fiber-tcp-stream`,
;; `#!eof` iff listener is closed, or `empty` on EAGAIN.
(define (%ftcp-try-accept! listener empty)
  (if (not (fx= (%fxatom-load-acq (%ftcpl-closed listener)) 0))
      #!eof
      (let ((cfd (%io-c-tcp-accept-nb (%ftcpl-fd listener))))
        (cond
          ((fx>= cfd 0)
           (let ((sched (%ftcpl-sched listener)))
             (%io-prearm-tcp-fd! sched cfd)
             (%make-fiber-tcp-stream cfd sched (%make-fxatom 0))))
          ((fx= cfd -1)
           (if (not (fx= (%fxatom-load-acq (%ftcpl-closed listener)) 0))
               #!eof
               empty))
          (else
           (if (not (fx= (%fxatom-load-acq (%ftcpl-closed listener)) 0))
               #!eof
               (error "fiber-tcp-accept!: accept failed" (fx- -2 cfd))))))))

(define (fiber-tcp-accept! listener #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-listener? listener))
      (error "fiber-tcp-accept!: expected fiber-tcp-listener" listener))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-tcp-accept!: expected non-negative real timeout or #f" timeout-secs))
  (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
        (sched (%ftcpl-sched listener))
        (fd (%ftcpl-fd listener))
        (closed (%ftcpl-closed listener))
        (empty-tag (list 'tcp-eagain)))
    (let lp ()
      (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
             (r (%ftcp-try-accept! listener empty-tag)))
        (if (eq? r empty-tag)
            (if (%io-wait-fd-edge! sched fd #f seen-gen deadline closed)
                (lp)
                (if (not (fx= (%fxatom-load-acq closed) 0))
                    #!eof
                    timeout-val))
            r)))))

(define (fiber-tcp-connect! host port #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (string? host))
      (error "fiber-tcp-connect!: expected host string" host))
  (if (or (not (fixnum? port)) (fx< port 1) (fx> port 65535))
      (error "fiber-tcp-connect!: expected port 1..65535" port))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-tcp-connect!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
         (res (%io-c-tcp-connect-nb host port))
         (fd (s32vector-ref res 0))
         (st (s32vector-ref res 1)))
    (cond
      ((fx< fd 0)
       (error "fiber-tcp-connect!: connect failed" host port st))
      ((fx= st 0)
       (%io-prearm-tcp-fd! sched fd)
       (%make-fiber-tcp-stream fd sched (%make-fxatom 0)))
      (else
       ;; EINPROGRESS: await writable readiness, then verify SO_ERROR == 0
       (if (%io-wait-fd! fd #t deadline)
           (let ((err (%io-c-fd-so-error fd)))
             (if (fx= err 0)
                 (begin
                   (%io-prearm-tcp-fd! sched fd)
                   (%make-fiber-tcp-stream fd sched (%make-fxatom 0)))
                 (begin
                   (%io-close-fd! sched fd)
                   (error "fiber-tcp-connect!: async connect failed" host port err))))
           (begin
             (%io-close-fd! sched fd)
             timeout-val))))))

(define (fiber-tcp-stream-closed? stream)
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-stream-closed?: expected fiber-tcp-stream" stream))
  (not (fx= (%fxatom-load-acq (%ftcps-closed stream)) 0)))

(define (fiber-tcp-close! stream)
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-close!: expected fiber-tcp-stream" stream))
  (if (fx= (%fxatom-cas-seq! (%ftcps-closed stream) 0 1) 0)
      (%io-close-fd! (%ftcps-sched stream) (%ftcps-fd stream)))
  #!void)

(define (fiber-tcp-shutdown! stream #!optional (how 'write))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-shutdown!: expected fiber-tcp-stream" stream))
  (let ((mask (cond
                ((eq? how 'read) 1)
                ((eq? how 'write) 2)
                ((eq? how 'both) 3)
                (else (error "fiber-tcp-shutdown!: expected 'read, 'write, or 'both" how)))))
    (%io-shutdown-fd! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream) mask "fiber-tcp-shutdown!")))

(define (fiber-tcp-set-nodelay! stream flag)
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-set-nodelay!: expected fiber-tcp-stream" stream))
  (%io-set-nodelay-fd! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream) flag "fiber-tcp-set-nodelay!"))

(define (fiber-tcp-split stream)
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-split: expected fiber-tcp-stream" stream))
  (%io-split-stream (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream) "fiber-tcp-split" stream))

(define (%ftcp-try-read-chunk! stream empty)
  (%io-stream-try-read-chunk! (%ftcps-fd stream) (%ftcps-closed stream) "fiber-tcp-read!" empty))

(define (fiber-tcp-read! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-read!: expected fiber-tcp-stream" stream))
  (%io-stream-read! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                    u8 start end timeout-secs timeout-val "fiber-tcp-read!"))

(define (fiber-tcp-write! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-write!: expected fiber-tcp-stream" stream))
  (%io-stream-write! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                     u8 start end timeout-secs timeout-val "fiber-tcp-write!" stream))

(define (fiber-tcp-read-exact! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-read-exact!: expected fiber-tcp-stream" stream))
  (%io-stream-read-exact! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                          u8 start end timeout-secs timeout-val "fiber-tcp-read-exact!"))

(define (fiber-tcp-write-all! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-write-all!: expected fiber-tcp-stream" stream))
  (%io-stream-write-all! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                         u8 start end timeout-secs timeout-val "fiber-tcp-write-all!" stream))

(define (fiber-tcp-readv! stream bufs #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-readv!: expected fiber-tcp-stream" stream))
  (%io-stream-readv! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                     bufs timeout-secs timeout-val "fiber-tcp-readv!"))

(define (fiber-tcp-writev! stream bufs #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-writev!: expected fiber-tcp-stream" stream))
  (%io-stream-writev! (%ftcps-sched stream) (%ftcps-fd stream) (%ftcps-closed stream)
                      bufs timeout-secs timeout-val "fiber-tcp-writev!" stream))

(define (with-fiber-tcp-listener host port proc #!optional (backlog 128) (reuseport? #f))
  (if (not (procedure? proc))
      (error "with-fiber-tcp-listener: expected procedure" proc))
  (let ((ln (fiber-tcp-listen host port backlog reuseport?)))
    (with-finally
     (lambda () (proc ln))
     (lambda () (fiber-tcp-listener-close! ln)))))

(define (with-fiber-tcp-stream stream proc)
  (if (not (fiber-tcp-stream? stream))
      (error "with-fiber-tcp-stream: expected fiber-tcp-stream" stream))
  (if (not (procedure? proc))
      (error "with-fiber-tcp-stream: expected procedure" proc))
  (with-finally
   (lambda () (proc stream))
   (lambda () (fiber-tcp-close! stream))))

;;;============================================================================
