;;;============================================================================

;;; File: "io-tcp.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Non-Blocking Async TCP Listener & Stream (Native fiber-select & Vectored I/O)

;; ============================================================================
;; Non-Blocking Async TCP Listener & Stream (Native fiber-select Endpoints)
;; ============================================================================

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

(define (fiber-tcp-listen host port #!optional (backlog 128))
  (if (not (string? host))
      (error "fiber-tcp-listen: expected host string" host))
  (if (or (not (fixnum? port)) (fx< port 0) (fx> port 65535))
      (error "fiber-tcp-listen: expected port 0..65535" port))
  (if (or (not (fixnum? backlog)) (fx< backlog 1))
      (error "fiber-tcp-listen: expected positive backlog" backlog))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (res (%io-c-tcp-listen host port backlog))
         (fd (s32vector-ref res 0))
         (bport (s32vector-ref res 1)))
    (if (fx< fd 0)
        (error "fiber-tcp-listen: failed to bind/listen" host port))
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

;; Non-blocking chunk read helper for `fiber-select` on `fiber-tcp-stream`:
;; reads into the carrier's reusable 4096B scratch buffer first so empty EAGAIN
;; polls allocate ZERO bytes; only allocates exact n-byte u8vector when n > 0.
(define (%ftcp-try-read-chunk! stream empty)
  (let ((closed (%ftcps-closed stream)))
    (if (not (fx= (%fxatom-load-acq closed) 0))
        #!eof
        (let* ((ctx (%carrier-wctx))
               (ior (and (%worker-ctx? ctx) (%sched-io (%ftcps-sched stream))))
               (scratch (if ior (##vector-ref (%ior-rx-bufs ior) (%wctx-wid ctx)) (make-u8vector 4096)))
               (n (%io-c-fd-read-nb (%ftcps-fd stream) scratch 0 4096)))
          (cond
            ((fx> n 0)
             (if (and (not ior) (fx= n 4096))
                 scratch
                 (subu8vector scratch 0 n)))
            ((fx= n 0) #!eof)
            ((fx= n -1)
             (if (not (fx= (%fxatom-load-acq closed) 0))
                 #!eof
                 empty))
            (else
             (if (not (fx= (%fxatom-load-acq closed) 0))
                 #!eof
                 (error "fiber-tcp-read!: read failed" (fx- -2 n)))))))))

(define (fiber-tcp-read! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-read!: expected fiber-tcp-stream" stream))
  (if (not (u8vector? u8))
      (error "fiber-tcp-read!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-tcp-read!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-tcp-read!: expected non-negative real timeout or #f" timeout-secs))
    (cond
      ((fx= start e) 0)
      ((not (fx= (%fxatom-load-acq (%ftcps-closed stream)) 0)) 0)
      (else
       (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
             (sched (%ftcps-sched stream))
             (fd (%ftcps-fd stream))
             (closed (%ftcps-closed stream)))
         (let lp ()
           (if (not (fx= (%fxatom-load-acq closed) 0))
               0
               (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
                      (n (%io-c-fd-read-nb fd u8 start e)))
                 (cond
                   ((fx>= n 0) n)
                   ((fx= n -1)
                    (if (%io-wait-fd-edge! sched fd #f seen-gen deadline closed)
                        (lp)
                        (if (not (fx= (%fxatom-load-acq closed) 0))
                            0
                            timeout-val)))
                   (else
                    (if (not (fx= (%fxatom-load-acq closed) 0))
                        0
                        (error "fiber-tcp-read!: read failed" (fx- -2 n)))))))))))))

(define (fiber-tcp-write! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-write!: expected fiber-tcp-stream" stream))
  (if (not (u8vector? u8))
      (error "fiber-tcp-write!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-tcp-write!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-tcp-write!: expected non-negative real timeout or #f" timeout-secs))
    (cond
      ((fx= start e) 0)
      ((not (fx= (%fxatom-load-acq (%ftcps-closed stream)) 0))
       (error "fiber-tcp-write!: stream is closed" stream))
      (else
       (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
             (sched (%ftcps-sched stream))
             (fd (%ftcps-fd stream))
             (closed (%ftcps-closed stream)))
         (let lp ()
           (if (not (fx= (%fxatom-load-acq closed) 0))
               (error "fiber-tcp-write!: stream is closed" stream)
               (let* ((seen-gen (%io-peek-gen-acq sched fd #t))
                      (n (%io-c-fd-write-nb fd u8 start e)))
                 (cond
                   ((fx>= n 0) n)
                   ((fx= n -1)
                    (if (%io-wait-fd-edge! sched fd #t seen-gen deadline closed)
                        (lp)
                        timeout-val))
                   (else
                    (error "fiber-tcp-write!: write failed" (fx- -2 n))))))))))))

(define (fiber-tcp-read-exact! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-read-exact!: expected fiber-tcp-stream" stream))
  (if (not (u8vector? u8))
      (error "fiber-tcp-read-exact!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-tcp-read-exact!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-tcp-read-exact!: expected non-negative real timeout or #f" timeout-secs))
    (cond
      ((fx= start e) 0)
      ((not (fx= (%fxatom-load-acq (%ftcps-closed stream)) 0)) 0)
      (else
       (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
             (sched (%ftcps-sched stream))
             (fd (%ftcps-fd stream))
             (closed (%ftcps-closed stream)))
         (let lp ((pos start))
           (if (fx>= pos e)
               (fx- pos start)
               (if (not (fx= (%fxatom-load-acq closed) 0))
                   (fx- pos start)
                   (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
                          (n (%io-c-fd-read-exact-nb fd u8 pos e)))
                     (cond
                       ((fx> n 0) (lp (fx+ pos n)))
                       ((fx= n 0) (fx- pos start))
                       ((fx= n -1)
                        (if (%io-wait-fd-edge! sched fd #f seen-gen deadline closed)
                            (lp pos)
                            (if (not (fx= (%fxatom-load-acq closed) 0))
                                (fx- pos start)
                                timeout-val)))
                       (else
                        (if (not (fx= (%fxatom-load-acq closed) 0))
                            (fx- pos start)
                            (error "fiber-tcp-read-exact!: read failed" (fx- -2 n))))))))))))))

(define (fiber-tcp-write-all! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-write-all!: expected fiber-tcp-stream" stream))
  (if (not (u8vector? u8))
      (error "fiber-tcp-write-all!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-tcp-write-all!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-tcp-write-all!: expected non-negative real timeout or #f" timeout-secs))
    (cond
      ((fx= start e) 0)
      ((not (fx= (%fxatom-load-acq (%ftcps-closed stream)) 0))
       (error "fiber-tcp-write-all!: stream is closed" stream))
      (else
       (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
             (sched (%ftcps-sched stream))
             (fd (%ftcps-fd stream))
             (closed (%ftcps-closed stream)))
         (let lp ((pos start))
           (if (fx>= pos e)
               (fx- e start)
               (if (not (fx= (%fxatom-load-acq closed) 0))
                   (error "fiber-tcp-write-all!: stream is closed" stream)
                   (let* ((seen-gen (%io-peek-gen-acq sched fd #t))
                          (n (%io-c-fd-write-all-nb fd u8 pos e)))
                     (cond
                       ((fx> n 0) (lp (fx+ pos n)))
                       ((fx= n -1)
                        (if (%io-wait-fd-edge! sched fd #t seen-gen deadline closed)
                            (lp pos)
                            timeout-val))
                       ((fx= n 0)
                        (error "fiber-tcp-write-all!: short zero write" stream))
                       (else
                        (error "fiber-tcp-write-all!: write failed" (fx- -2 n)))))))))))))

;; Helper normalizing a list or vector of u8vectors for POSIX readv/writev.
(define (%io-normalize-u8vecs who bufs)
  (let ((vec (cond
               ((vector? bufs) bufs)
               ((list? bufs) (list->vector bufs))
               (else (error (string-append who ": expected vector or list of u8vectors") bufs)))))
    (let ((n (vector-length vec)))
      (let lp ((i 0))
        (if (fx< i n)
            (if (u8vector? (vector-ref vec i))
                (lp (fx+ i 1))
                (error (string-append who ": expected u8vector element") (vector-ref vec i))))))
    vec))

;; Advance (idx, off) cursor across `vec` of u8vectors by `n` bytes.
(define (%io-iov-advance vec nvec idx off delta)
  (let lp ((i idx) (o off) (rem delta))
    (if (or (fx<= rem 0) (fx>= i nvec))
        (values i o)
        (let ((avail (fx- (u8vector-length (vector-ref vec i)) o)))
          (if (fx< rem avail)
              (values i (fx+ o rem))
              (lp (fx+ i 1) 0 (fx- rem avail)))))))

;; POSIX scatter async read across an arbitrary-length vector/list of u8vectors.
;; Reads until all buffers are filled, EOF is reached, or timeout expires.
;; Returns total bytes read, or `timeout-val` if timed out before reading any bytes.
(define (fiber-tcp-readv! stream bufs #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-readv!: expected fiber-tcp-stream" stream))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-tcp-readv!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((vec (%io-normalize-u8vecs "fiber-tcp-readv!" bufs))
         (nvec (vector-length vec)))
    (cond
      ((fx= nvec 0) 0)
      ((not (fx= (%fxatom-load-acq (%ftcps-closed stream)) 0)) 0)
      (else
       (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
             (sched (%ftcps-sched stream))
             (fd (%ftcps-fd stream))
             (closed (%ftcps-closed stream)))
         (let lp ((idx 0) (off 0) (tot 0))
           (if (fx>= idx nvec)
               tot
               (let ((u (vector-ref vec idx)))
                 (if (fx>= off (u8vector-length u))
                     (lp (fx+ idx 1) 0 tot)
                     (if (not (fx= (%fxatom-load-acq closed) 0))
                         tot
                         (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
                                (cnt (min 64 (fx- nvec idx)))
                                (n (%io-c-fd-readv-nb fd vec idx cnt off)))
                           (cond
                             ((fx> n 0)
                              (call-with-values
                               (lambda () (%io-iov-advance vec nvec idx off n))
                               (lambda (ni no) (lp ni no (fx+ tot n)))))
                             ((fx= n 0) tot)
                             ((fx= n -1)
                              (if (%io-wait-fd-edge! sched fd #f seen-gen deadline closed)
                                  (lp idx off tot)
                                  (if (or (fx> tot 0) (not (fx= (%fxatom-load-acq closed) 0)))
                                      tot
                                      timeout-val)))
                             (else
                              (if (not (fx= (%fxatom-load-acq closed) 0))
                                  tot
                                  (error "fiber-tcp-readv!: readv failed" (fx- -2 n))))))))))))))))

;; POSIX gather async write across an arbitrary-length vector/list of u8vectors.
;; Writes all buffers completely (chunked by 64 iovecs per syscall, zero buffer count limit).
(define (fiber-tcp-writev! stream bufs #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-writev!: expected fiber-tcp-stream" stream))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-tcp-writev!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((vec (%io-normalize-u8vecs "fiber-tcp-writev!" bufs))
         (nvec (vector-length vec)))
    (cond
      ((fx= nvec 0) 0)
      ((not (fx= (%fxatom-load-acq (%ftcps-closed stream)) 0))
       (error "fiber-tcp-writev!: stream is closed" stream))
      (else
       (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
             (sched (%ftcps-sched stream))
             (fd (%ftcps-fd stream))
             (closed (%ftcps-closed stream)))
         (let lp ((idx 0) (off 0) (tot 0))
           (if (fx>= idx nvec)
               tot
               (let ((u (vector-ref vec idx)))
                 (if (fx>= off (u8vector-length u))
                     (lp (fx+ idx 1) 0 tot)
                     (if (not (fx= (%fxatom-load-acq closed) 0))
                         (error "fiber-tcp-writev!: stream is closed" stream)
                         (let* ((seen-gen (%io-peek-gen-acq sched fd #t))
                                (cnt (min 64 (fx- nvec idx)))
                                (n (%io-c-fd-writev-nb fd vec idx cnt off)))
                           (cond
                             ((fx> n 0)
                              (call-with-values
                               (lambda () (%io-iov-advance vec nvec idx off n))
                               (lambda (ni no) (lp ni no (fx+ tot n)))))
                             ((fx= n -1)
                              (if (%io-wait-fd-edge! sched fd #t seen-gen deadline closed)
                                  (lp idx off tot)
                                  timeout-val))
                             ((fx= n 0)
                              (error "fiber-tcp-writev!: short zero writev" stream))
                             (else
                              (error "fiber-tcp-writev!: writev failed" (fx- -2 n)))))))))))))))

(define (with-fiber-tcp-listener host port proc #!optional (backlog 128))
  (if (not (procedure? proc))
      (error "with-fiber-tcp-listener: expected procedure" proc))
  (let ((ln (fiber-tcp-listen host port backlog)))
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
