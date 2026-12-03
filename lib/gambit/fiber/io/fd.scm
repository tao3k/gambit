;;;============================================================================

;;; File: "io/fd.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Public Non-Blocking Pipe & Raw File-Descriptor Async I/O Primitives

(define (fiber-io-fd-wait-readable! fd #!optional (timeout-secs #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-io-fd-wait-readable!: expected non-negative fixnum fd" fd))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-io-fd-wait-readable!: expected non-negative real timeout or #f" timeout-secs))
  (%io-wait-fd! fd #f (if timeout-secs (%timer-deadline-us timeout-secs) #f)))

(define (fiber-io-fd-wait-writable! fd #!optional (timeout-secs #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-io-fd-wait-writable!: expected non-negative fixnum fd" fd))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-io-fd-wait-writable!: expected non-negative real timeout or #f" timeout-secs))
  (%io-wait-fd! fd #t (if timeout-secs (%timer-deadline-us timeout-secs) #f)))

;; Non-blocking OS pipe pair `(cons read-fd write-fd)` + direct fd read/write/close
(define (fiber-pipe)
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (v (%io-c-pipe))
         (rfd (s32vector-ref v 0))
         (wfd (s32vector-ref v 1)))
    (if (fx< rfd 0)
        (error "fiber-pipe: failed to create pipe"))
    (%io-prearm-fd-mask! sched rfd 1)
    (cons rfd wfd)))

(define (fiber-fd-read! fd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-read!: expected non-negative fixnum fd" fd))
  (if (not (u8vector? u8))
      (error "fiber-fd-read!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-fd-read!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-fd-read!: expected non-negative real timeout or #f" timeout-secs))
    (if (fx= start e)
        0
        (let* ((deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f))
               (ctx0 (%current-wctx))
               (sched (%wctx-sched ctx0))
               (ior0 (%sched-io sched)))
          (let lp ((cur-ctx ctx0) (pvec (if ior0 (%ior-ptr-vec ior0) #f)))
            (let ((n (%io-c-fd-read-gen-nb pvec fd u8 start e cur-ctx)))
              (cond
                ((fx>= n 0) n)
                ((fx= n -1)
                 (let ((seen-gen (%wctx-picked-n cur-ctx)))
                   (%wctx-picked-n-set! cur-ctx #f)
                   (if (%io-wait-fd-edge! sched fd #f seen-gen deadline)
                       (let* ((nctx (%current-wctx))
                              (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                         (lp nctx npvec))
                       timeout-val)))
                (else
                 (error "fiber-fd-read!: I/O error" (fx- -2 n))))))))))

(define (fiber-fd-write! fd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-write!: expected non-negative fixnum fd" fd))
  (if (not (u8vector? u8))
      (error "fiber-fd-write!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-fd-write!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-fd-write!: expected non-negative real timeout or #f" timeout-secs))
    (if (fx= start e)
        0
        (let ((first (%io-c-fd-write-nb fd u8 start e)))
          (cond
            ((fx>= first 0) first)
            ((fx< first -1)
             (error "fiber-fd-write!: I/O error" (fx- -2 first)))
            (else
             (let* ((deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f))
                    (ctx0 (%current-wctx))
                    (sched (%wctx-sched ctx0))
                    (ior0 (%sched-io sched)))
               (let lp ((cur-ctx ctx0) (pvec (if ior0 (%ior-ptr-vec ior0) #f)))
                 (let ((n (%io-c-fd-write-gen-nb pvec fd u8 start e cur-ctx)))
                   (cond
                     ((fx>= n 0) n)
                     ((fx= n -1)
                      (let ((seen-gen (%wctx-picked-n cur-ctx)))
                        (%wctx-picked-n-set! cur-ctx #f)
                        (if (%io-wait-fd-edge! sched fd #t seen-gen deadline)
                            (let* ((nctx (%current-wctx))
                                   (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                              (lp nctx npvec))
                            timeout-val)))
                     (else
                      (error "fiber-fd-write!: I/O error" (fx- -2 n)))))))))))))

(define (fiber-fd-read-exact! fd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-read-exact!: expected non-negative fixnum fd" fd))
  (if (not (u8vector? u8))
      (error "fiber-fd-read-exact!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-fd-read-exact!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-fd-read-exact!: expected non-negative real timeout or #f" timeout-secs))
    (if (fx= start e)
        0
        (let* ((deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f))
               (ctx0 (%current-wctx))
               (sched (%wctx-sched ctx0))
               (ior0 (%sched-io sched)))
          (let lp ((pos start) (cur-ctx ctx0) (pvec (if ior0 (%ior-ptr-vec ior0) #f)))
            (if (fx>= pos e)
                (fx- pos start)
                (let ((n (%io-c-fd-read-exact-gen-nb pvec fd u8 pos e cur-ctx)))
                  (cond
                    ((fx> n 0) (lp (fx+ pos n) cur-ctx pvec))
                    ((fx= n 0) (fx- pos start))
                    ((fx= n -1)
                     (let ((seen-gen (%wctx-picked-n cur-ctx)))
                       (%wctx-picked-n-set! cur-ctx #f)
                       (if (%io-wait-fd-edge! sched fd #f seen-gen deadline)
                           (let* ((nctx (%current-wctx))
                                  (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                             (lp pos nctx npvec))
                           timeout-val)))
                    (else
                     (error "fiber-fd-read-exact!: I/O error" (fx- -2 n)))))))))))

(define (fiber-fd-write-all! fd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-write-all!: expected non-negative fixnum fd" fd))
  (if (not (u8vector? u8))
      (error "fiber-fd-write-all!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-fd-write-all!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-fd-write-all!: expected non-negative real timeout or #f" timeout-secs))
    (if (fx= start e)
        0
        (let ((first (%io-c-fd-write-nb fd u8 start e)))
          (cond
            ((fx= first (fx- e start)) first)
            ((fx= first 0)
             (error "fiber-fd-write-all!: short zero write" fd))
            ((fx< first -1)
             (error "fiber-fd-write-all!: I/O error" (fx- -2 first)))
            (else
             (let* ((start2 (if (fx> first 0) (fx+ start first) start))
                    (deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f))
                    (ctx0 (%current-wctx))
                    (sched (%wctx-sched ctx0))
                    (ior0 (%sched-io sched)))
               (let lp ((pos start2) (cur-ctx ctx0) (pvec (if ior0 (%ior-ptr-vec ior0) #f)))
                 (if (fx>= pos e)
                     (fx- e start)
                     (let ((n (%io-c-fd-write-all-gen-nb pvec fd u8 pos e cur-ctx)))
                       (cond
                         ((fx> n 0) (lp (fx+ pos n) cur-ctx pvec))
                         ((fx= n -1)
                          (let ((seen-gen (%wctx-picked-n cur-ctx)))
                            (%wctx-picked-n-set! cur-ctx #f)
                            (if (%io-wait-fd-edge! sched fd #t seen-gen deadline)
                                (let* ((nctx (%current-wctx))
                                       (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                                  (lp pos nctx npvec))
                                timeout-val)))
                         ((fx= n 0)
                          (error "fiber-fd-write-all!: short zero write" fd))
                         (else
                          (error "fiber-fd-write-all!: I/O error" (fx- -2 n))))))))))))))

(define (fiber-fd-close! fd)
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-close!: expected non-negative fixnum fd" fd))
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (%io-close-fd! (%wctx-sched ctx) fd)
        (%io-c-fd-close! fd)))
  #!void)

;; Managed, lifecycle-safe async FD/Pipe stream endpoint (zero-duplication
;; delegation to `io/stream.scm` + native zero-syscall `fiber-select` endpoint).
(define-type fiber-fd-stream
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000003B
  constructor: %make-fiber-fd-stream
  predicate: fiber-fd-stream?
  (fd     %ffds-fd)
  (sched  %ffds-sched)
  (closed %ffds-closed)) ;; fxatom: 0=OPEN, 1=CLOSED

(define (make-fiber-fd-stream fd #!optional (mode 'both))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "make-fiber-fd-stream: expected non-negative fixnum fd" fd))
  (let* ((mask (cond
                 ((eq? mode 'read) 1)
                 ((eq? mode 'write) 2)
                 ((eq? mode 'both) 3)
                 (else (error "make-fiber-fd-stream: expected 'read, 'write, or 'both" mode))))
         (sched (%wctx-sched (%current-wctx))))
    (%io-prearm-fd-mask! sched fd mask)
    (%make-fiber-fd-stream fd sched (%make-fxatom 0))))

(define (fiber-pipe-streams)
  (let* ((sched (%wctx-sched (%current-wctx)))
         (v (%io-c-pipe))
         (rfd (s32vector-ref v 0))
         (wfd (s32vector-ref v 1)))
    (if (fx< rfd 0)
        (error "fiber-pipe-streams: failed to create pipe"))
    (%io-prearm-fd-mask! sched rfd 1)
    (%io-prearm-fd-mask! sched wfd 2)
    (values (%make-fiber-fd-stream rfd sched (%make-fxatom 0))
            (%make-fiber-fd-stream wfd sched (%make-fxatom 0)))))

(define (fiber-fd-stream-fd s)
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-fd: expected fiber-fd-stream" s))
  (%ffds-fd s))

(define (fiber-fd-stream-closed? s)
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-closed?: expected fiber-fd-stream" s))
  (not (fx= (%fxatom-load-acq (%ffds-closed s)) 0)))

(define (fiber-fd-stream-close! s)
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-close!: expected fiber-fd-stream" s))
  (if (fx= (%fxatom-cas-seq! (%ffds-closed s) 0 1) 0)
      (%io-close-fd! (%ffds-sched s) (%ffds-fd s)))
  #!void)

(define (%ffds-try-read-chunk! s empty)
  (%io-stream-try-read-chunk! (%ffds-fd s) (%ffds-closed s) "fiber-fd-stream-read!" empty))

(define (fiber-fd-stream-read! s u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-read!: expected fiber-fd-stream" s))
  (%io-stream-read! (%ffds-sched s) (%ffds-fd s) (%ffds-closed s)
                    u8 start end timeout-secs timeout-val "fiber-fd-stream-read!"))

(define (fiber-fd-stream-read-exact! s u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-read-exact!: expected fiber-fd-stream" s))
  (%io-stream-read-exact! (%ffds-sched s) (%ffds-fd s) (%ffds-closed s)
                          u8 start end timeout-secs timeout-val "fiber-fd-stream-read-exact!"))

(define (fiber-fd-stream-readv! s bufs #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-readv!: expected fiber-fd-stream" s))
  (%io-stream-readv! (%ffds-sched s) (%ffds-fd s) (%ffds-closed s)
                     bufs timeout-secs timeout-val "fiber-fd-stream-readv!"))

(define (fiber-fd-stream-write! s u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-write!: expected fiber-fd-stream" s))
  (%io-stream-write! (%ffds-sched s) (%ffds-fd s) (%ffds-closed s)
                     u8 start end timeout-secs timeout-val "fiber-fd-stream-write!" s))

(define (fiber-fd-stream-write-all! s u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-write-all!: expected fiber-fd-stream" s))
  (%io-stream-write-all! (%ffds-sched s) (%ffds-fd s) (%ffds-closed s)
                         u8 start end timeout-secs timeout-val "fiber-fd-stream-write-all!" s))

(define (fiber-fd-stream-writev! s bufs #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-fd-stream? s))
      (error "fiber-fd-stream-writev!: expected fiber-fd-stream" s))
  (%io-stream-writev! (%ffds-sched s) (%ffds-fd s) (%ffds-closed s)
                      bufs timeout-secs timeout-val "fiber-fd-stream-writev!" s))

(define (with-fiber-fd-stream s proc)
  (if (not (fiber-fd-stream? s))
      (error "with-fiber-fd-stream: expected fiber-fd-stream" s))
  (if (not (procedure? proc))
      (error "with-fiber-fd-stream: expected procedure" proc))
  (with-finally
   (lambda () (proc s))
   (lambda () (fiber-fd-stream-close! s))))

;;;============================================================================
