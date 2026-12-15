;;;============================================================================

;;; File: "io/unix.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Non-Blocking Async Unix Domain Sockets (AF_UNIX SOCK_STREAM)
;;;
;;; Reuses the shared `io/stream.scm` byte-stream engine, 64-stripe edge-triggered
;;; reactor, and single-winner CAS path unlink on close (ABA-safe against rapid
;;; listener rebind at the same filesystem path).

(define-type fiber-unix-listener
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000037
  constructor: %make-fiber-unix-listener
  predicate: fiber-unix-listener?
  (fd     %funixl-fd)
  (path   %funixl-path)
  (sched  %funixl-sched)
  (closed %funixl-closed))  ;; fxatom: 0=OPEN, 1=CLOSED

(define-type fiber-unix-stream
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000038
  constructor: %make-fiber-unix-stream
  predicate: fiber-unix-stream?
  (fd     %funixs-fd)
  (sched  %funixs-sched)
  (closed %funixs-closed))  ;; fxatom: 0=OPEN, 1=CLOSED

(define (fiber-unix-listen path #!optional (backlog 128))
  (if (not (string? path))
      (error "fiber-unix-listen: expected path string" path))
  (if (or (not (fixnum? backlog)) (fx< backlog 1))
      (error "fiber-unix-listen: expected positive backlog" backlog))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (fd (%io-c-unix-listen path backlog)))
    (cond
      ((fx= fd -1)
       (error "fiber-unix-listen: invalid or oversized Unix socket path" path))
      ((fx< fd 0)
       (error "fiber-unix-listen: failed to bind/listen" path (fx- -2 fd)))
      (else
       (%io-prearm-fd-mask! sched fd 1)
       (%make-fiber-unix-listener fd path sched (%make-fxatom 0))))))

(define (fiber-unix-listener-path listener)
  (if (not (fiber-unix-listener? listener))
      (error "fiber-unix-listener-path: expected fiber-unix-listener" listener))
  (%funixl-path listener))

(define (fiber-unix-listener-closed? listener)
  (if (not (fiber-unix-listener? listener))
      (error "fiber-unix-listener-closed?: expected fiber-unix-listener" listener))
  (not (fx= (%fxatom-load-acq (%funixl-closed listener)) 0)))

;; Single-winner CAS close: drains all waiters, closes OS fd, and unlinks the
;; bound socket path ONCE so a losing closer never unlinks a rebound listener.
(define (fiber-unix-listener-close! listener)
  (if (not (fiber-unix-listener? listener))
      (error "fiber-unix-listener-close!: expected fiber-unix-listener" listener))
  (if (fx= (%fxatom-cas-seq! (%funixl-closed listener) 0 1) 0)
      (begin
        (%io-close-fd! (%funixl-sched listener) (%funixl-fd listener))
        (%io-c-unlink! (%funixl-path listener))))
  #!void)

(define (%funix-try-accept! listener empty)
  (if (not (fx= (%fxatom-load-acq (%funixl-closed listener)) 0))
      #!eof
      (let ((cfd (%io-c-unix-accept-nb (%funixl-fd listener))))
        (cond
          ((fx>= cfd 0)
           (let ((sched (%funixl-sched listener)))
             (%io-prearm-tcp-fd! sched cfd)
             (%make-fiber-unix-stream cfd sched (%make-fxatom 0))))
          ((fx= cfd -1)
           (if (not (fx= (%fxatom-load-acq (%funixl-closed listener)) 0))
               #!eof
               empty))
          (else
           (if (not (fx= (%fxatom-load-acq (%funixl-closed listener)) 0))
               #!eof
               (error "fiber-unix-accept!: accept failed" (fx- -2 cfd))))))))

(define %UNIX-EAGAIN-TAG (list 'unix-eagain))

(define (fiber-unix-accept! listener #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-unix-listener? listener))
      (error "fiber-unix-accept!: expected fiber-unix-listener" listener))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-unix-accept!: expected non-negative real timeout or #f" timeout-secs))
  (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
        (sched (%funixl-sched listener))
        (fd (%funixl-fd listener))
        (closed (%funixl-closed listener))
        (empty-tag %UNIX-EAGAIN-TAG))
    (let lp ()
      (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
             (r (%funix-try-accept! listener empty-tag)))
        (if (eq? r empty-tag)
            (if (%io-wait-fd-edge! sched fd #f seen-gen deadline closed)
                (lp)
                (if (not (fx= (%fxatom-load-acq closed) 0))
                    #!eof
                    timeout-val))
            r)))))

(define (fiber-unix-connect! path #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (string? path))
      (error "fiber-unix-connect!: expected path string" path))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-unix-connect!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
         (res (%io-c-unix-connect-nb path))
         (fd (s32vector-ref res 0))
         (st (s32vector-ref res 1)))
    (cond
      ((fx< fd 0)
       (error "fiber-unix-connect!: connect failed" path st))
      ((fx= st 0)
       (%io-prearm-tcp-fd! sched fd)
       (%make-fiber-unix-stream fd sched (%make-fxatom 0)))
      (else
       (let clp ((seen-w (%io-prearm-tcp-fd-gen! sched fd)))
         (if (%io-wait-connect-write! sched fd seen-w deadline)
             (let ((cst (%io-c-fd-connect-status fd)))
               (cond
                 ((fx= cst 0)
                  (%make-fiber-unix-stream fd sched (%make-fxatom 0)))
                 ((fx= cst -1)
                  (clp (%io-prearm-tcp-fd-gen! sched fd)))
                 (else
                  (%io-close-fd! sched fd)
                  (error "fiber-unix-connect!: async connect failed" path cst))))
             (begin
               (%io-close-fd! sched fd)
               timeout-val)))))))

(define (fiber-unix-stream-closed? stream)
  (if (not (fiber-unix-stream? stream))
      (error "fiber-unix-stream-closed?: expected fiber-unix-stream" stream))
  (not (fx= (%fxatom-load-acq (%funixs-closed stream)) 0)))

(define (fiber-unix-close! stream)
  (if (not (fiber-unix-stream? stream))
      (error "fiber-unix-close!: expected fiber-unix-stream" stream))
  (if (fx= (%fxatom-cas-seq! (%funixs-closed stream) 0 1) 0)
      (%io-close-fd! (%funixs-sched stream) (%funixs-fd stream)))
  #!void)

(define (fiber-unix-shutdown! stream #!optional (how 'write))
  (if (not (fiber-unix-stream? stream))
      (error "fiber-unix-shutdown!: expected fiber-unix-stream" stream))
  (let ((mask (cond
                ((eq? how 'read) 1)
                ((eq? how 'write) 2)
                ((eq? how 'both) 3)
                (else (error "fiber-unix-shutdown!: expected 'read, 'write, or 'both" how)))))
    (%io-shutdown-fd! (%funixs-sched stream) (%funixs-fd stream) (%funixs-closed stream) mask "fiber-unix-shutdown!")))

(define (fiber-unix-split stream)
  (if (not (fiber-unix-stream? stream))
      (error "fiber-unix-split: expected fiber-unix-stream" stream))
  (%io-split-stream (%funixs-sched stream) (%funixs-fd stream) (%funixs-closed stream) "fiber-unix-split" stream))

(define (%funix-try-read-chunk! stream empty)
  (%io-stream-try-read-chunk! (%funixs-fd stream) (%funixs-closed stream) "fiber-unix-read!" empty))

;; Frame-minimal 3/4-live-variable zero-start no-timeout Unix-stream leaf loops.
(define (%funix-read-0-notimeout! stream u8 e)
  (let lp ()
    (let ((rc (macro-if-c-compiled
               (##c-code "___RESULT = fiber_stream_read_nb_c(___ARG1, ___INT(___ARG2), ___ARG3, 0, ___INT(___ARG4), ___ARG5);"
                         (%sched-io (%funixs-sched stream)) (%funixs-fd stream) u8 e (%funixs-closed stream))
               -1)))
      (cond
        ((fx>= rc 200000000) (fiber-yield) (fx- rc 200000000))
        ((fx>= rc 0) rc)
        ((fx<= rc -1000000)
         (if (%io-wait-fd-edge-fast! (fxarithmetic-shift-left (%funixs-fd stream) 1) (fx- (fx- -1000000 rc) 1) (%funixs-closed stream))
             (lp)
             0))
        ((fx= rc -1)
         (%io-stream-read-notimeout! (%funixs-sched stream) (%funixs-fd stream) (%funixs-closed stream) u8 0 e "fiber-unix-read!"))
        (else
         (if (not (fx= (%fxatom-load-acq (%funixs-closed stream)) 0)) 0 (error "fiber-unix-read!: read failed" (fx- -2 rc))))))))

(define (%funix-read-exact-0-notimeout! stream u8 e)
  (let lp ((pos 0))
    (if (fx>= pos e)
        pos
        (let ((rc (if (fx< (fx- e pos) 100000000)
                      (macro-if-c-compiled
                       (##c-code "___RESULT = fiber_stream_read_exact_nb_c(___ARG1, ___INT(___ARG2), ___ARG3, ___INT(___ARG4), ___INT(___ARG5), ___ARG6);"
                                 (%sched-io (%funixs-sched stream)) (%funixs-fd stream) u8 pos e (%funixs-closed stream))
                       -1)
                      -1)))
          (cond
            ((fx>= rc 200000000) (fiber-yield) (fx+ pos (fx- rc 200000000)))
            ((and (fx>= rc 0) (fx< rc 100000000)) (fx+ pos rc))
            ((fx>= rc 100000000) (lp (fx+ pos (fx- rc 100000000))))
            ((fx<= rc -1000000)
             (if (%io-wait-fd-edge-fast! (fxarithmetic-shift-left (%funixs-fd stream) 1) (fx- (fx- -1000000 rc) 1) (%funixs-closed stream))
                 (lp pos)
                 pos))
            ((fx= rc -1)
             (fx+ pos (%io-stream-read-exact-notimeout! (%funixs-sched stream) (%funixs-fd stream) (%funixs-closed stream) u8 pos e "fiber-unix-read-exact!")))
            (else
             (if (not (fx= (%fxatom-load-acq (%funixs-closed stream)) 0)) pos (error "fiber-unix-read-exact!: read failed" (fx- -2 rc)))))))))

(define (%funix-write-all-0-notimeout! stream u8 e)
  (let lp ((pos 0))
    (if (fx>= pos e)
        e
        (let ((rc (if (fx< (fx- e pos) 100000000)
                      (macro-if-c-compiled
                       (##c-code "___RESULT = fiber_stream_write_all_nb_c(___ARG1, ___INT(___ARG2), ___ARG3, ___INT(___ARG4), ___INT(___ARG5), ___ARG6);"
                                 (%sched-io (%funixs-sched stream)) (%funixs-fd stream) u8 pos e (%funixs-closed stream))
                       -1)
                      -1)))
          (cond
            ((fx>= rc 200000000) (fiber-yield) e)
            ((and (fx> rc 0) (fx< rc 100000000)) e)
            ((fx>= rc 100000000) (lp (fx+ pos (fx- rc 100000000))))
            ((fx= rc -999999) (error "fiber-unix-write-all!: stream is closed" stream))
            ((fx= rc 0) (error "fiber-unix-write-all!: short zero write" stream))
            ((fx<= rc -1000000)
             (if (%io-wait-fd-edge-fast! (fxior (fxarithmetic-shift-left (%funixs-fd stream) 1) 1) (fx- (fx- -1000000 rc) 1) (%funixs-closed stream))
                 (lp pos)
                 (error "fiber-unix-write-all!: stream is closed" stream)))
            ((fx= rc -1)
             (%io-stream-write-all-notimeout! (%funixs-sched stream) (%funixs-fd stream) (%funixs-closed stream) u8 pos e "fiber-unix-write-all!" stream)
             e)
            (else (error "fiber-unix-write-all!: write failed" (fx- -2 rc))))))))

(define (fiber-unix-read! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-unix-stream? stream))
      (error "fiber-unix-read!: expected fiber-unix-stream" stream))
  (if (and (not timeout-secs) (fx= start 0) (u8vector? u8))
      (let* ((ulen (u8vector-length u8))
             (e (if end end ulen)))
        (if (and (fixnum? e) (fx> e 0) (fx<= e ulen))
            (%funix-read-0-notimeout! stream u8 e)
            (%io-stream-read! (%funixs-sched stream) (%funixs-fd stream) (%funixs-closed stream)
                              u8 start end timeout-secs timeout-val "fiber-unix-read!")))
      (%io-stream-read! (%funixs-sched stream) (%funixs-fd stream) (%funixs-closed stream)
                        u8 start end timeout-secs timeout-val "fiber-unix-read!")))

(define (fiber-unix-write! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-unix-stream? stream))
      (error "fiber-unix-write!: expected fiber-unix-stream" stream))
  (%io-stream-write! (%funixs-sched stream) (%funixs-fd stream) (%funixs-closed stream)
                     u8 start end timeout-secs timeout-val "fiber-unix-write!" stream))

(define (fiber-unix-read-exact! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-unix-stream? stream))
      (error "fiber-unix-read-exact!: expected fiber-unix-stream" stream))
  (if (and (not timeout-secs) (fx= start 0) (u8vector? u8))
      (let* ((ulen (u8vector-length u8))
             (e (if end end ulen)))
        (if (and (fixnum? e) (fx> e 0) (fx<= e ulen))
            (%funix-read-exact-0-notimeout! stream u8 e)
            (%io-stream-read-exact! (%funixs-sched stream) (%funixs-fd stream) (%funixs-closed stream)
                                    u8 start end timeout-secs timeout-val "fiber-unix-read-exact!")))
      (%io-stream-read-exact! (%funixs-sched stream) (%funixs-fd stream) (%funixs-closed stream)
                              u8 start end timeout-secs timeout-val "fiber-unix-read-exact!")))

(define (fiber-unix-write-all! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-unix-stream? stream))
      (error "fiber-unix-write-all!: expected fiber-unix-stream" stream))
  (if (and (not timeout-secs) (fx= start 0) (u8vector? u8))
      (let* ((ulen (u8vector-length u8))
             (e (if end end ulen)))
        (if (and (fixnum? e) (fx> e 0) (fx<= e ulen))
            (%funix-write-all-0-notimeout! stream u8 e)
            (%io-stream-write-all! (%funixs-sched stream) (%funixs-fd stream) (%funixs-closed stream)
                                   u8 start end timeout-secs timeout-val "fiber-unix-write-all!" stream)))
      (%io-stream-write-all! (%funixs-sched stream) (%funixs-fd stream) (%funixs-closed stream)
                             u8 start end timeout-secs timeout-val "fiber-unix-write-all!" stream)))

(define (fiber-unix-readv! stream bufs #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-unix-stream? stream))
      (error "fiber-unix-readv!: expected fiber-unix-stream" stream))
  (%io-stream-readv! (%funixs-sched stream) (%funixs-fd stream) (%funixs-closed stream)
                     bufs timeout-secs timeout-val "fiber-unix-readv!"))

(define (fiber-unix-writev! stream bufs #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-unix-stream? stream))
      (error "fiber-unix-writev!: expected fiber-unix-stream" stream))
  (%io-stream-writev! (%funixs-sched stream) (%funixs-fd stream) (%funixs-closed stream)
                      bufs timeout-secs timeout-val "fiber-unix-writev!" stream))

(define (with-fiber-unix-listener path proc #!optional (backlog 128))
  (if (not (procedure? proc))
      (error "with-fiber-unix-listener: expected procedure" proc))
  (let ((ln (fiber-unix-listen path backlog)))
    (with-finally
     (lambda () (proc ln))
     (lambda () (fiber-unix-listener-close! ln)))))

(define (with-fiber-unix-stream stream proc)
  (if (not (fiber-unix-stream? stream))
      (error "with-fiber-unix-stream: expected fiber-unix-stream" stream))
  (if (not (procedure? proc))
      (error "with-fiber-unix-stream: expected procedure" proc))
  (with-finally
   (lambda () (proc stream))
   (lambda () (fiber-unix-close! stream))))

;;;============================================================================
