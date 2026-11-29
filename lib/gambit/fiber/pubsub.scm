;;;============================================================================

;;; File: "pubsub.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Reactive State Watch (fiber-watch) & Bounded Multi-Subscriber Broadcast
;;; Pub/Sub (fiber-broadcast) built atop fiber-mutex and fiber-condvar.

;;;----------------------------------------------------------------------------
;;; Reactive State Watch Channel (Latest-Value Coalescing + Version Tracking)

(define-type fiber-watch
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000011
  constructor: %make-fiber-watch
  predicate: fiber-watch?
  (mtx     %fwatch-mtx)
  (cv      %fwatch-cv)
  (ver     %fwatch-ver)                    ;; 128B-padded monotonic version fxatom
  (val     %fwatch-val     %fwatch-val-set!)
  (closed? %fwatch-closed? %fwatch-closed?-set!))

(define-type fiber-watch-receiver
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000012
  constructor: %make-fiber-watch-receiver
  predicate: fiber-watch-receiver?
  (watch %fwrx-watch)
  (seen  %fwrx-seen %fwrx-seen-set!)
  (val   %fwrx-val  %fwrx-val-set!))

(define (make-fiber-watch initial-value)
  (%make-fiber-watch
   (make-fiber-mutex)
   (make-fiber-condvar)
   (%make-padded-fxatom 0)
   initial-value
   #f))

(define (fiber-watch-version w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-version: expected fiber-watch" w))
  (%fxatom-load-acq (%fwatch-ver w)))

(define (fiber-watch-ref w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-ref: expected fiber-watch" w))
  (with-fiber-mutex (%fwatch-mtx w) (lambda () (%fwatch-val w))))

(define (fiber-watch-closed? w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-closed?: expected fiber-watch" w))
  (with-fiber-mutex (%fwatch-mtx w) (lambda () (%fwatch-closed? w))))

(define (fiber-watch-send! w new-val)
  (if (not (fiber-watch? w))
      (error "fiber-watch-send!: expected fiber-watch" w))
  (with-fiber-mutex
   (%fwatch-mtx w)
   (lambda ()
     (if (%fwatch-closed? w)
         (error "fiber-watch-send!: watch is closed" w))
     (%fwatch-val-set! w new-val)
     (let ((ver (%fwatch-ver w)))
       (%fxatom-set-seq! ver (fx+ (##vector-ref ver 0) 1)))
     (fiber-condvar-broadcast! (%fwatch-cv w))))
  #!void)

(define (fiber-watch-modify! w proc)
  (if (not (fiber-watch? w))
      (error "fiber-watch-modify!: expected fiber-watch" w))
  (if (not (procedure? proc))
      (error "fiber-watch-modify!: expected procedure" proc))
  (with-fiber-mutex
   (%fwatch-mtx w)
   (lambda ()
     (if (%fwatch-closed? w)
         (error "fiber-watch-modify!: watch is closed" w))
     (let ((nv (proc (%fwatch-val w))))
       (%fwatch-val-set! w nv)
       (let ((ver (%fwatch-ver w)))
         (%fxatom-set-seq! ver (fx+ (##vector-ref ver 0) 1)))
       (fiber-condvar-broadcast! (%fwatch-cv w))
       nv))))

(define (fiber-watch-close! w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-close!: expected fiber-watch" w))
  (with-fiber-mutex
   (%fwatch-mtx w)
   (lambda ()
     (if (not (%fwatch-closed? w))
         (begin
           (%fwatch-closed?-set! w #t)
           (fiber-condvar-broadcast! (%fwatch-cv w))))))
  #!void)

(define (fiber-watch-subscribe w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-subscribe: expected fiber-watch" w))
  (with-fiber-mutex
   (%fwatch-mtx w)
   (lambda ()
     (%make-fiber-watch-receiver
      w
      (%fxatom-load-acq (%fwatch-ver w))
      (%fwatch-val w)))))

(define (fiber-watch-borrow rx)
  (if (not (fiber-watch-receiver? rx))
      (error "fiber-watch-borrow: expected fiber-watch-receiver" rx))
  (%fwrx-val rx))

;; Wait until watch publishes a newer version than `rx` last observed (returns #t
;; and refreshes `fiber-watch-borrow`), watch closes with no unseen updates
;; (returns #!eof), or optional relative `timeout-secs` expires (returns #f).
(define (fiber-watch-changed! rx #!optional (timeout-secs #f))
  (if (not (fiber-watch-receiver? rx))
      (error "fiber-watch-changed!: expected fiber-watch-receiver" rx))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-watch-changed!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((w (%fwrx-watch rx))
         (mtx (%fwatch-mtx w))
         (cv (%fwatch-cv w))
         (ver (%fwatch-ver w))
         (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
    (with-fiber-mutex
     mtx
     (lambda ()
       (let loop ()
         (let ((cur (%fxatom-load-acq ver)))
           (cond
             ((fx> cur (%fwrx-seen rx))
              (%fwrx-seen-set! rx cur)
              (%fwrx-val-set! rx (%fwatch-val w))
              #t)
             ((%fwatch-closed? w)
              #!eof)
             (deadline
              (let ((rem (- deadline (real-time))))
                (if (<= rem 0.0)
                    #f
                    (begin
                      (fiber-condvar-wait! cv mtx rem)
                      (loop)))))
             (else
              (fiber-condvar-wait! cv mtx)
              (loop)))))))))

;;;----------------------------------------------------------------------------
;;; Bounded Multi-Subscriber Broadcast Channel (fiber-broadcast)
;;;
;;; Fixed-size ring buffer: producers never block on slow subscribers; lagging
;;; subscribers clamp safely to [tail - cap] with exact cumulative lag tracking,
;;; and every subscriber drains retained pre-close items before #!eof.

(define-type fiber-broadcast
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000013
  constructor: %make-fiber-broadcast
  predicate: fiber-broadcast?
  (mtx     %fbc-mtx)
  (cv      %fbc-cv)
  (cap     %fbc-cap)
  (buf     %fbc-buf)
  (tail    %fbc-tail    %fbc-tail-set!)
  (closed? %fbc-closed? %fbc-closed?-set!))

(define-type fiber-broadcast-receiver
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000014
  constructor: %make-fiber-broadcast-receiver
  predicate: fiber-broadcast-receiver?
  (bc     %fbcrx-bc)
  (next   %fbcrx-next   %fbcrx-next-set!)
  (lagged %fbcrx-lagged %fbcrx-lagged-set!))

(define (make-fiber-broadcast capacity)
  (if (or (not (fixnum? capacity)) (fx< capacity 1))
      (error "make-fiber-broadcast: expected positive fixnum capacity" capacity))
  (%make-fiber-broadcast
   (make-fiber-mutex)
   (make-fiber-condvar)
   capacity
   (make-vector capacity #f)
   0
   #f))

(define (fiber-broadcast-closed? bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-closed?: expected fiber-broadcast" bc))
  (with-fiber-mutex (%fbc-mtx bc) (lambda () (%fbc-closed? bc))))

(define (fiber-broadcast-subscribe bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-subscribe: expected fiber-broadcast" bc))
  (with-fiber-mutex
   (%fbc-mtx bc)
   (lambda ()
     (%make-fiber-broadcast-receiver bc (%fbc-tail bc) 0))))

(define (fiber-broadcast-lagged-count sub)
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-lagged-count: expected fiber-broadcast-receiver" sub))
  (%fbcrx-lagged sub))

(define (fiber-broadcast-send! bc val)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-send!: expected fiber-broadcast" bc))
  (with-fiber-mutex
   (%fbc-mtx bc)
   (lambda ()
     (if (%fbc-closed? bc)
         (error "fiber-broadcast-send!: broadcast is closed" bc))
     (let ((t (%fbc-tail bc))
           (cap (%fbc-cap bc)))
       (vector-set! (%fbc-buf bc) (fxmodulo t cap) val)
       (%fbc-tail-set! bc (fx+ t 1))
       (fiber-condvar-broadcast! (%fbc-cv bc)))))
  #!void)

(define (fiber-broadcast-close! bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-close!: expected fiber-broadcast" bc))
  (with-fiber-mutex
   (%fbc-mtx bc)
   (lambda ()
     (if (not (%fbc-closed? bc))
         (begin
           (%fbc-closed?-set! bc #t)
           (fiber-condvar-broadcast! (%fbc-cv bc))))))
  #!void)

(define (fiber-broadcast-try-recv! sub #!optional (default #f))
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-try-recv!: expected fiber-broadcast-receiver" sub))
  (let* ((bc (%fbcrx-bc sub))
         (cap (%fbc-cap bc))
         (buf (%fbc-buf bc)))
    (with-fiber-mutex
     (%fbc-mtx bc)
     (lambda ()
       (let* ((t (%fbc-tail bc))
              (oldest (if (fx> t cap) (fx- t cap) 0))
              (nxt (%fbcrx-next sub)))
         (if (fx< nxt oldest)
             (begin
               (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
               (set! nxt oldest)
               (%fbcrx-next-set! sub nxt)))
         (cond
           ((fx< nxt t)
            (let ((v (vector-ref buf (fxmodulo nxt cap))))
              (%fbcrx-next-set! sub (fx+ nxt 1))
              v))
           ((%fbc-closed? bc)
            #!eof)
           (else
            default)))))))

(define (fiber-broadcast-recv! sub #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-recv!: expected fiber-broadcast-receiver" sub))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-broadcast-recv!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((bc (%fbcrx-bc sub))
         (mtx (%fbc-mtx bc))
         (cv (%fbc-cv bc))
         (cap (%fbc-cap bc))
         (buf (%fbc-buf bc))
         (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
    (with-fiber-mutex
     mtx
     (lambda ()
       (let loop ()
         (let* ((t (%fbc-tail bc))
                (oldest (if (fx> t cap) (fx- t cap) 0))
                (nxt (%fbcrx-next sub)))
           (if (fx< nxt oldest)
               (begin
                 (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
                 (set! nxt oldest)
                 (%fbcrx-next-set! sub nxt)))
           (cond
             ((fx< nxt t)
              (let ((v (vector-ref buf (fxmodulo nxt cap))))
                (%fbcrx-next-set! sub (fx+ nxt 1))
                v))
             ((%fbc-closed? bc)
              #!eof)
             (deadline
              (let ((rem (- deadline (real-time))))
                (if (<= rem 0.0)
                    timeout-val
                    (begin
                      (fiber-condvar-wait! cv mtx rem)
                      (loop)))))
             (else
              (fiber-condvar-wait! cv mtx)
              (loop)))))))))

;;;----------------------------------------------------------------------------
;;; Hierarchical Cooperative Cancellation Token Tree (fiber-cancel-token)
;;;
;;; Parent cancellation cascades iteratively to every descendant token (and
;;; closes each lazy broadcast cancel channel), while child cancellation is
;;; strictly isolated and never affects the parent or siblings.

(define-type fiber-cancel-token
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000015
  constructor: %make-fiber-cancel-token
  predicate: fiber-cancel-token?
  (cancelled %fctok-cancelled)
  (lock      %fctok-lock)
  (children  %fctok-children %fctok-children-set!)
  (done-ch   %fctok-done-ch  %fctok-done-ch-set!))

(define (make-fiber-cancel-token)
  (%make-fiber-cancel-token (%make-padded-fxatom 0) (%make-fxatom 0) '() #f))

(define (fiber-cancel-token-cancelled? tok)
  (if (not (fiber-cancel-token? tok))
      (error "fiber-cancel-token-cancelled?: expected fiber-cancel-token" tok))
  (not (fx= (%fxatom-load-acq (%fctok-cancelled tok)) 0)))

(define (fiber-cancel-token-child parent)
  (if (not (fiber-cancel-token? parent))
      (error "fiber-cancel-token-child: expected fiber-cancel-token" parent))
  (let ((child (%make-fiber-cancel-token (%make-padded-fxatom 0) (%make-fxatom 0) '() #f))
        (lock (%fctok-lock parent))
        (already? #f))
    (%spin-lock! lock)
    (if (not (fx= (%fxatom-load-seq (%fctok-cancelled parent)) 0))
        (set! already? #t)
        (%fctok-children-set! parent (cons child (%fctok-children parent))))
    (%spin-unlock! lock)
    (if already?
        (%fxatom-set-seq! (%fctok-cancelled child) 1))
    child))

(define (fiber-cancel-token-channel tok)
  (if (not (fiber-cancel-token? tok))
      (error "fiber-cancel-token-channel: expected fiber-cancel-token" tok))
  (let ((lock (%fctok-lock tok))
        (ch #f)
        (canc? #f))
    (%spin-lock! lock)
    (set! ch (%fctok-done-ch tok))
    (if (not ch)
        (begin
          (set! ch (make-fiber-channel 0))
          (%fctok-done-ch-set! tok ch)))
    (set! canc? (not (fx= (%fxatom-load-seq (%fctok-cancelled tok)) 0)))
    (%spin-unlock! lock)
    (if (or canc? (not (fx= (%fxatom-load-seq (%fctok-cancelled tok)) 0)))
        (fiber-channel-close! ch))
    ch))

(define (fiber-cancel-token-cancel! tok)
  (if (not (fiber-cancel-token? tok))
      (error "fiber-cancel-token-cancel!: expected fiber-cancel-token" tok))
  (let loop ((stack (list tok)))
    (if (pair? stack)
        (let* ((cur (car stack))
               (rest (cdr stack))
               (lock (%fctok-lock cur))
               (kids '())
               (ch #f))
          (%spin-lock! lock)
          (if (fx= (%fxatom-load-seq (%fctok-cancelled cur)) 0)
              (begin
                (%fxatom-set-seq! (%fctok-cancelled cur) 1)
                (set! kids (%fctok-children cur))
                (%fctok-children-set! cur '())
                (set! ch (%fctok-done-ch cur))))
          (%spin-unlock! lock)
          (if ch (fiber-channel-close! ch))
          (loop (if (pair? kids) (append kids rest) rest)))))
  #!void)

(define (fiber-cancel-token-wait! tok #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-cancel-token? tok))
      (error "fiber-cancel-token-wait!: expected fiber-cancel-token" tok))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-cancel-token-wait!: expected non-negative real timeout or #f" timeout-secs))
  (if (not (fx= (%fxatom-load-acq (%fctok-cancelled tok)) 0))
      #t
      (let ((ch (fiber-cancel-token-channel tok)))
        (if timeout-secs
            (fiber-select
              (recv: ch (_) #t)
              (timeout: timeout-secs timeout-val))
            (begin
              (fiber-recv! ch)
              #t)))))
