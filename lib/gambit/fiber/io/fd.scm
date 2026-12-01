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
  (%io-wait-fd! fd #f (if timeout-secs (+ (real-time) timeout-secs) #f)))

(define (fiber-io-fd-wait-writable! fd #!optional (timeout-secs #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-io-fd-wait-writable!: expected non-negative fixnum fd" fd))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-io-fd-wait-writable!: expected non-negative real timeout or #f" timeout-secs))
  (%io-wait-fd! fd #t (if timeout-secs (+ (real-time) timeout-secs) #f)))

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
        (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
              (sched (%wctx-sched (%current-wctx))))
          (let lp ()
            (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
                   (n (%io-c-fd-read-nb fd u8 start e)))
              (cond
                ((fx>= n 0) n)
                ((fx= n -1)
                 (if (%io-wait-fd-edge! sched fd #f seen-gen deadline)
                     (lp)
                     timeout-val))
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
        (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
              (sched (%wctx-sched (%current-wctx))))
          (let lp ()
            (let* ((seen-gen (%io-peek-gen-acq sched fd #t))
                   (n (%io-c-fd-write-nb fd u8 start e)))
              (cond
                ((fx>= n 0) n)
                ((fx= n -1)
                 (if (%io-wait-fd-edge! sched fd #t seen-gen deadline)
                     (lp)
                     timeout-val))
                (else
                 (error "fiber-fd-write!: I/O error" (fx- -2 n))))))))))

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
        (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
              (sched (%wctx-sched (%current-wctx))))
          (let lp ((pos start))
            (if (fx>= pos e)
                (fx- pos start)
                (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
                       (n (%io-c-fd-read-exact-nb fd u8 pos e)))
                  (cond
                    ((fx> n 0) (lp (fx+ pos n)))
                    ((fx= n 0) (fx- pos start))
                    ((fx= n -1)
                     (if (%io-wait-fd-edge! sched fd #f seen-gen deadline)
                         (lp pos)
                         timeout-val))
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
        (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
              (sched (%wctx-sched (%current-wctx))))
          (let lp ((pos start))
            (if (fx>= pos e)
                (fx- e start)
                (let* ((seen-gen (%io-peek-gen-acq sched fd #t))
                       (n (%io-c-fd-write-all-nb fd u8 pos e)))
                  (cond
                    ((fx> n 0) (lp (fx+ pos n)))
                    ((fx= n -1)
                     (if (%io-wait-fd-edge! sched fd #t seen-gen deadline)
                         (lp pos)
                         timeout-val))
                    ((fx= n 0)
                     (error "fiber-fd-write-all!: short zero write" fd))
                    (else
                     (error "fiber-fd-write-all!: I/O error" (fx- -2 n)))))))))))

(define (fiber-fd-close! fd)
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-close!: expected non-negative fixnum fd" fd))
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (%io-close-fd! (%wctx-sched ctx) fd)
        (%io-c-fd-close! fd)))
  #!void)

;;;============================================================================
