;;;============================================================================

;;; File: "pubsub.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Reactive State Watch (fiber-watch) & Bounded Multi-Subscriber Broadcast
;;; Pub/Sub (fiber-broadcast):
;;;   - Wait-free atomic snapshot reads for fiber-watch (zero locks, zero torn reads)
;;;   - Power-of-2 bitmask ring & wait-free state/len for fiber-broadcast
;;;   - Waiter-count gated condvar broadcast eliminating condvar lock when idle

;;;----------------------------------------------------------------------------
;;; Reactive State Watch Channel (Wait-Free Atomic Snapshot + Version Tracking)
;;;
;;; `snap` holds an immutable pair `(version . value)` published via GC-safe
;;; release store (`%objbox-store-rel!`) and read wait-free via acquire load
;;; (`%objbox-load-acq`). `state` encodes `(version << 1) | closed_bit` in a
;;; 128B-padded atomic fixnum.

(define-type fiber-watch
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000011
  constructor: %make-fiber-watch
  predicate: fiber-watch?
  (mtx      %fwatch-mtx)
  (cv       %fwatch-cv)
  (state    %fwatch-state)                          ;; 128B-padded fxatom: (ver << 1) | closed
  (snap     %fwatch-snap)                           ;; 1-elem vector: (ver . val) atomic box
  (waiters  %fwatch-waiters  %fwatch-waiters-set!)  ;; fixnum waiters parked under mtx
  (sel-lock %fwatch-sel-lock)                       ;; fxatom spinlock for select registrations
  (sel-cnt  %fwatch-sel-cnt)                        ;; fxatom count of parked fiber-select entries
  (sel-rx   %fwatch-sel-rx   %fwatch-sel-rx-set!))  ;; list of 4-state fiber-select entries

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
   (vector (cons 0 initial-value))
   0
   (%make-fxatom 0)
   (%make-fxatom 0)
   '()))

(define (%fwatch-wake-selects! w)
  (let ((slock (%fwatch-sel-lock w))
        (sels '()))
    (%spin-lock! slock)
    (set! sels (%fwatch-sel-rx w))
    (%fwatch-sel-rx-set! w '())
    (%fxatom-set-seq! (%fwatch-sel-cnt w) 0)
    (%spin-unlock! slock)
    (%wake-select-list! sels)))

;; Wait-free non-blocking receive helper for fiber-select: returns the new
;; snapshot value (refreshing `fiber-watch-borrow`), #!eof iff closed with no
;; unseen update, or `empty` when caught up and open.
(define (%fwatch-try-recv! rx empty)
  (let* ((w (%fwrx-watch rx))
         (snap-box (%fwatch-snap w))
         (st (%fwatch-state w))
         (snap (%objbox-load-acq snap-box)))
    (cond
      ((fx> (car snap) (%fwrx-seen rx))
       (%fwrx-seen-set! rx (car snap))
       (%fwrx-val-set! rx (cdr snap))
       (cdr snap))
      ((fx= (fxand (%fxatom-load-acq st) 1) 1)
       (let ((snap2 (%objbox-load-acq snap-box)))
         (if (fx> (car snap2) (%fwrx-seen rx))
             (begin
               (%fwrx-seen-set! rx (car snap2))
               (%fwrx-val-set! rx (cdr snap2))
               (cdr snap2))
             #!eof)))
      (else empty))))

(define (fiber-watch-version w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-version: expected fiber-watch" w))
  (fxarithmetic-shift-right (%fxatom-load-acq (%fwatch-state w)) 1))

(define (fiber-watch-ref w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-ref: expected fiber-watch" w))
  (cdr (%objbox-load-acq (%fwatch-snap w))))

(define (fiber-watch-closed? w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-closed?: expected fiber-watch" w))
  (fx= (fxand (%fxatom-load-acq (%fwatch-state w)) 1) 1))

(define (fiber-watch-send! w new-val)
  (if (not (fiber-watch? w))
      (error "fiber-watch-send!: expected fiber-watch" w))
  (let ((mtx (%fwatch-mtx w))
        (closed? #f))
    (fiber-mutex-lock! mtx)
    (let* ((st (%fwatch-state w))
           (s (%fxatom-load-rlx st)))
      (if (fx= (fxand s 1) 1)
          (set! closed? #t)
          (let ((next-ver (fx+ (fxarithmetic-shift-right s 1) 1)))
            (%objbox-store-rel! (%fwatch-snap w) (cons next-ver new-val))
            (%fxatom-set-seq! st (fxarithmetic-shift-left next-ver 1))
            (if (fx> (%fwatch-waiters w) 0)
                (fiber-condvar-broadcast! (%fwatch-cv w))))))
    (fiber-mutex-unlock! mtx)
    (if closed?
        (error "fiber-watch-send!: watch is closed" w))
    (%seq-cst-fence!)
    (if (fx> (%fxatom-load-rlx (%fwatch-sel-cnt w)) 0)
        (%fwatch-wake-selects! w)))
  #!void)

(define (fiber-watch-modify! w proc)
  (if (not (fiber-watch? w))
      (error "fiber-watch-modify!: expected fiber-watch" w))
  (if (not (procedure? proc))
      (error "fiber-watch-modify!: expected procedure" proc))
  (let ((nv
         (with-fiber-mutex
          (%fwatch-mtx w)
          (lambda ()
            (let* ((st (%fwatch-state w))
                   (s (%fxatom-load-rlx st)))
              (if (fx= (fxand s 1) 1)
                  (error "fiber-watch-modify!: watch is closed" w))
              (let* ((cur-snap (%objbox-load-acq (%fwatch-snap w)))
                     (res (proc (cdr cur-snap)))
                     (next-ver (fx+ (fxarithmetic-shift-right s 1) 1)))
                (%objbox-store-rel! (%fwatch-snap w) (cons next-ver res))
                (%fxatom-set-seq! st (fxarithmetic-shift-left next-ver 1))
                (if (fx> (%fwatch-waiters w) 0)
                    (fiber-condvar-broadcast! (%fwatch-cv w)))
                res))))))
    (%seq-cst-fence!)
    (if (fx> (%fxatom-load-rlx (%fwatch-sel-cnt w)) 0)
        (%fwatch-wake-selects! w))
    nv))

;; Zero-spurious-wake conditional watch update: compares `new-val` against the
;; current snapshot using `eq-proc` (default `#f` -> built-in `equal?`). If
;; equal, skips version increment and wakes zero subscribers (returning #f);
;; if modified, publishes the new snapshot, wakes waiters/selects, and returns #t.
(define (fiber-watch-send-if-modified! w new-val #!optional (eq-proc #f))
  (if (not (fiber-watch? w))
      (error "fiber-watch-send-if-modified!: expected fiber-watch" w))
  (if (and eq-proc (not (procedure? eq-proc)))
      (error "fiber-watch-send-if-modified!: expected procedure or #f" eq-proc))
  (let ((changed?
         (if (not eq-proc)
             ;; Zero-closure, zero-with-finally fast path for default `equal?`
             (let ((mtx (%fwatch-mtx w))
                   (closed? #f)
                   (mod? #f))
               (fiber-mutex-lock! mtx)
               (let* ((st (%fwatch-state w))
                      (s (%fxatom-load-rlx st)))
                 (if (fx= (fxand s 1) 1)
                     (set! closed? #t)
                     (let ((cur-val (cdr (%objbox-load-acq (%fwatch-snap w)))))
                       (if (not (equal? cur-val new-val))
                           (let ((next-ver (fx+ (fxarithmetic-shift-right s 1) 1)))
                             (%objbox-store-rel! (%fwatch-snap w) (cons next-ver new-val))
                             (%fxatom-set-seq! st (fxarithmetic-shift-left next-ver 1))
                             (if (fx> (%fwatch-waiters w) 0)
                                 (fiber-condvar-broadcast! (%fwatch-cv w)))
                             (set! mod? #t))))))
               (fiber-mutex-unlock! mtx)
               (if closed?
                   (error "fiber-watch-send-if-modified!: watch is closed" w))
               mod?)
             (with-fiber-mutex
              (%fwatch-mtx w)
              (lambda ()
                (let* ((st (%fwatch-state w))
                       (s (%fxatom-load-rlx st)))
                  (if (fx= (fxand s 1) 1)
                      (error "fiber-watch-send-if-modified!: watch is closed" w))
                  (let ((cur-snap (%objbox-load-acq (%fwatch-snap w))))
                    (if (eq-proc (cdr cur-snap) new-val)
                        #f
                        (let ((next-ver (fx+ (fxarithmetic-shift-right s 1) 1)))
                          (%objbox-store-rel! (%fwatch-snap w) (cons next-ver new-val))
                          (%fxatom-set-seq! st (fxarithmetic-shift-left next-ver 1))
                          (if (fx> (%fwatch-waiters w) 0)
                              (fiber-condvar-broadcast! (%fwatch-cv w)))
                          #t)))))))))
    (if changed?
        (begin
          (%seq-cst-fence!)
          (if (fx> (%fxatom-load-rlx (%fwatch-sel-cnt w)) 0)
              (%fwatch-wake-selects! w))))
    changed?))

;; Atomically replaces the watch value, bumps version, wakes waiters/selects,
;; and returns the previous value.
(define (fiber-watch-send-replace! w new-val)
  (if (not (fiber-watch? w))
      (error "fiber-watch-send-replace!: expected fiber-watch" w))
  (let ((mtx (%fwatch-mtx w))
        (closed? #f)
        (old-val #f))
    (fiber-mutex-lock! mtx)
    (let* ((st (%fwatch-state w))
           (s (%fxatom-load-rlx st)))
      (if (fx= (fxand s 1) 1)
          (set! closed? #t)
          (let ((cur-snap (%objbox-load-acq (%fwatch-snap w)))
                (next-ver (fx+ (fxarithmetic-shift-right s 1) 1)))
            (set! old-val (cdr cur-snap))
            (%objbox-store-rel! (%fwatch-snap w) (cons next-ver new-val))
            (%fxatom-set-seq! st (fxarithmetic-shift-left next-ver 1))
            (if (fx> (%fwatch-waiters w) 0)
                (fiber-condvar-broadcast! (%fwatch-cv w))))))
    (fiber-mutex-unlock! mtx)
    (if closed?
        (error "fiber-watch-send-replace!: watch is closed" w))
    (%seq-cst-fence!)
    (if (fx> (%fxatom-load-rlx (%fwatch-sel-cnt w)) 0)
        (%fwatch-wake-selects! w))
    old-val))

(define (fiber-watch-close! w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-close!: expected fiber-watch" w))
  (let ((mtx (%fwatch-mtx w))
        (did-close? #f))
    (fiber-mutex-lock! mtx)
    (let* ((st (%fwatch-state w))
           (s (%fxatom-load-rlx st)))
      (if (fx= (fxand s 1) 0)
          (begin
            (%fxatom-set-seq! st (fxior s 1))
            (set! did-close? #t)
            (if (fx> (%fwatch-waiters w) 0)
                (fiber-condvar-broadcast! (%fwatch-cv w))))))
    (fiber-mutex-unlock! mtx)
    (if did-close?
        (begin
          (%seq-cst-fence!)
          (if (fx> (%fxatom-load-rlx (%fwatch-sel-cnt w)) 0)
              (%fwatch-wake-selects! w)))))
  #!void)

(define (fiber-watch-subscribe w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-subscribe: expected fiber-watch" w))
  (let ((snap (%objbox-load-acq (%fwatch-snap w))))
    (%make-fiber-watch-receiver w (car snap) (cdr snap))))

(define (fiber-watch-borrow rx)
  (if (not (fiber-watch-receiver? rx))
      (error "fiber-watch-borrow: expected fiber-watch-receiver" rx))
  (%fwrx-val rx))

;; Wait-free snapshot refresh returning the latest value and advancing `rx` seen.
(define (fiber-watch-borrow-and-update rx)
  (if (not (fiber-watch-receiver? rx))
      (error "fiber-watch-borrow-and-update: expected fiber-watch-receiver" rx))
  (let* ((w (%fwrx-watch rx))
         (snap (%objbox-load-acq (%fwatch-snap w))))
    (if (fx> (car snap) (%fwrx-seen rx))
        (begin
          (%fwrx-seen-set! rx (car snap))
          (%fwrx-val-set! rx (cdr snap))))
    (%fwrx-val rx)))

(define (fiber-watch-has-changed? rx)
  (if (not (fiber-watch-receiver? rx))
      (error "fiber-watch-has-changed?: expected fiber-watch-receiver" rx))
  (fx> (car (%objbox-load-acq (%fwatch-snap (%fwrx-watch rx))))
       (%fwrx-seen rx)))

;; Wait until watch publishes a newer version than `rx` last observed (returns #t
;; and refreshes `fiber-watch-borrow`), watch closes with no unseen updates
;; (returns #!eof), or optional relative `timeout-secs` expires (returns #f).
(define (fiber-watch-changed! rx #!optional (timeout-secs #f))
  (if (not (fiber-watch-receiver? rx))
      (error "fiber-watch-changed!: expected fiber-watch-receiver" rx))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-watch-changed!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((w (%fwrx-watch rx))
         (snap-box (%fwatch-snap w))
         (st (%fwatch-state w))
         (snap (%objbox-load-acq snap-box)))
    (cond
      ;; Wait-free fast path: newer snapshot already published
      ((fx> (car snap) (%fwrx-seen rx))
       (%fwrx-seen-set! rx (car snap))
       (%fwrx-val-set! rx (cdr snap))
       #t)
      ;; Wait-free closed check (re-read snap after observing closed to never miss final send)
      ((fx= (fxand (%fxatom-load-acq st) 1) 1)
       (let ((snap2 (%objbox-load-acq snap-box)))
         (if (fx> (car snap2) (%fwrx-seen rx))
             (begin
               (%fwrx-seen-set! rx (car snap2))
               (%fwrx-val-set! rx (cdr snap2))
               #t)
             #!eof)))
      ((and timeout-secs (= timeout-secs 0))
       #f)
      (else
       (let ((mtx (%fwatch-mtx w))
             (cv (%fwatch-cv w))
             (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
         (with-fiber-mutex
          mtx
          (lambda ()
            (%fwatch-waiters-set! w (fx+ (%fwatch-waiters w) 1))
            (with-finally
             (lambda ()
               (let loop ()
                 (let ((cur (%objbox-load-acq snap-box)))
                   (cond
                     ((fx> (car cur) (%fwrx-seen rx))
                      (%fwrx-seen-set! rx (car cur))
                      (%fwrx-val-set! rx (cdr cur))
                      #t)
                     ((fx= (fxand (%fxatom-load-acq st) 1) 1)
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
                      (loop))))))
             (lambda ()
               (%fwatch-waiters-set! w (fx- (%fwatch-waiters w) 1)))))))))))

;; Internal helper: blocks under watch mutex until a newer snapshot arrives
;; (refreshing `rx` and returning 'changed), watch closes with no unseen
;; update (returning #!eof), or absolute `deadline` expires (returning 'timeout).
(define (%fwatch-wait-next-deadline! w rx deadline)
  (let ((mtx (%fwatch-mtx w))
        (cv (%fwatch-cv w))
        (snap-box (%fwatch-snap w))
        (st (%fwatch-state w)))
    (with-fiber-mutex
     mtx
     (lambda ()
       (%fwatch-waiters-set! w (fx+ (%fwatch-waiters w) 1))
       (with-finally
        (lambda ()
          (let loop ()
            (let ((cur (%objbox-load-acq snap-box)))
              (cond
                ((fx> (car cur) (%fwrx-seen rx))
                 (%fwrx-seen-set! rx (car cur))
                 (%fwrx-val-set! rx (cdr cur))
                 'changed)
                ((fx= (fxand (%fxatom-load-acq st) 1) 1)
                 #!eof)
                (deadline
                 (let ((rem (- deadline (real-time))))
                   (if (<= rem 0.0)
                       'timeout
                       (begin
                         (fiber-condvar-wait! cv mtx rem)
                         (loop)))))
                (else
                 (fiber-condvar-wait! cv mtx)
                 (loop))))))
        (lambda ()
          (%fwatch-waiters-set! w (fx- (%fwatch-waiters w) 1))))))))

;; Reactive predicate wait: checks the latest snapshot immediately (zero lock)
;; and loops across version transitions until `(pred val)` returns truthy
;; (returning `val`), the watch closes without a matching value (returning
;; `#!eof`), or optional relative `timeout-secs` expires (returning `timeout-val`).
;; `pred` is strictly invoked outside the watch mutex so re-entrant watch reads,
;; yields, or exceptions never deadlock or poison the watch.
(define (fiber-watch-wait-for! rx pred #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-watch-receiver? rx))
      (error "fiber-watch-wait-for!: expected fiber-watch-receiver" rx))
  (if (not (procedure? pred))
      (error "fiber-watch-wait-for!: expected procedure" pred))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-watch-wait-for!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((w (%fwrx-watch rx))
         (snap-box (%fwatch-snap w))
         (st (%fwatch-state w))
         (snap (%objbox-load-acq snap-box)))
    (if (fx> (car snap) (%fwrx-seen rx))
        (begin
          (%fwrx-seen-set! rx (car snap))
          (%fwrx-val-set! rx (cdr snap))))
    (let ((v0 (%fwrx-val rx)))
      (if (pred v0)
          v0
          (cond
            ((fx= (fxand (%fxatom-load-acq st) 1) 1)
             (let ((snap2 (%objbox-load-acq snap-box)))
               (if (fx> (car snap2) (%fwrx-seen rx))
                   (begin
                     (%fwrx-seen-set! rx (car snap2))
                     (%fwrx-val-set! rx (cdr snap2))
                     (let ((v2 (cdr snap2)))
                       (if (pred v2) v2 #!eof)))
                   #!eof)))
            ((and timeout-secs (= timeout-secs 0))
             timeout-val)
            (else
             (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
               (let loop ()
                 (let ((res (%fwatch-wait-next-deadline! w rx deadline)))
                   (cond
                     ((eq? res 'changed)
                      (let ((v (%fwrx-val rx)))
                        (if (pred v) v (loop))))
                     ((eq? res 'timeout)
                      timeout-val)
                     (else #!eof)))))))))))

;;;----------------------------------------------------------------------------
;;; Bounded Multi-Subscriber Broadcast Channel (fiber-broadcast)
;;;
;;; Power-of-2 bitmask ring buffer (`ring-cap >= cap`, `mask = ring-cap - 1`):
;;; producers never block on slow subscribers; lagging subscribers clamp safely
;;; to `[tail - cap]` with exact cumulative lag tracking, wait-free `closed?`
;;; and `len`, and zero condvar lock when no receivers are parked.

(define-type fiber-broadcast
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000013
  constructor: %make-fiber-broadcast
  predicate: fiber-broadcast?
  (mtx      %fbc-mtx)
  (cv       %fbc-cv)
  (cap      %fbc-cap)                           ;; exact logical retention window >= 1
  (mask     %fbc-mask)                          ;; ring-cap - 1 (power-of-2 bitmask)
  (buf      %fbc-buf)                           ;; vector of size ring-cap
  (state    %fbc-state)                         ;; 128B-padded fxatom: (tail << 1) | closed
  (waiters  %fbc-waiters  %fbc-waiters-set!)    ;; fixnum waiters parked under mtx
  (sel-lock %fbc-sel-lock)                      ;; fxatom spinlock for select registrations
  (sel-cnt  %fbc-sel-cnt)                       ;; fxatom count of parked fiber-select entries
  (sel-rx   %fbc-sel-rx   %fbc-sel-rx-set!))    ;; list of 4-state fiber-select entries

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
  (let ((ring-cap
         (let lp ((n 1))
           (if (fx< n capacity)
               (lp (fxarithmetic-shift-left n 1))
               n))))
    (%make-fiber-broadcast
     (make-fiber-mutex)
     (make-fiber-condvar)
     capacity
     (fx- ring-cap 1)
     (make-vector ring-cap #f)
     (%make-padded-fxatom 0)
     0
     (%make-fxatom 0)
     (%make-fxatom 0)
     '())))

(define (%fbc-wake-selects! bc)
  (let ((slock (%fbc-sel-lock bc))
        (sels '()))
    (%spin-lock! slock)
    (set! sels (%fbc-sel-rx bc))
    (%fbc-sel-rx-set! bc '())
    (%fxatom-set-seq! (%fbc-sel-cnt bc) 0)
    (%spin-unlock! slock)
    (%wake-select-list! sels)))

(define (fiber-broadcast-closed? bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-closed?: expected fiber-broadcast" bc))
  (fx= (fxand (%fxatom-load-acq (%fbc-state bc)) 1) 1))

(define (fiber-broadcast-capacity bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-capacity: expected fiber-broadcast" bc))
  (%fbc-cap bc))

(define (fiber-broadcast-subscribe bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-subscribe: expected fiber-broadcast" bc))
  (let ((t (fxarithmetic-shift-right (%fxatom-load-acq (%fbc-state bc)) 1)))
    (%make-fiber-broadcast-receiver bc t 0)))

(define (fiber-broadcast-lagged-count sub)
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-lagged-count: expected fiber-broadcast-receiver" sub))
  (%fbcrx-lagged sub))

(define (fiber-broadcast-len sub)
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-len: expected fiber-broadcast-receiver" sub))
  (let* ((bc (%fbcrx-bc sub))
         (cap (%fbc-cap bc))
         (t (fxarithmetic-shift-right (%fxatom-load-acq (%fbc-state bc)) 1))
         (oldest (if (fx> t cap) (fx- t cap) 0))
         (nxt (%fbcrx-next sub))
         (clamped (if (fx< nxt oldest) oldest nxt)))
    (if (fx< clamped t) (fx- t clamped) 0)))

(define (fiber-broadcast-send! bc val)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-send!: expected fiber-broadcast" bc))
  (let ((mtx (%fbc-mtx bc))
        (closed? #f))
    (fiber-mutex-lock! mtx)
    (let* ((st (%fbc-state bc))
           (s (%fxatom-load-rlx st)))
      (if (fx= (fxand s 1) 1)
          (set! closed? #t)
          (let ((t (fxarithmetic-shift-right s 1)))
            (vector-set! (%fbc-buf bc) (fxand t (%fbc-mask bc)) val)
            (%fxatom-set-seq! st (fxarithmetic-shift-left (fx+ t 1) 1))
            (if (fx> (%fbc-waiters bc) 0)
                (fiber-condvar-broadcast! (%fbc-cv bc))))))
    (fiber-mutex-unlock! mtx)
    (if closed?
        (error "fiber-broadcast-send!: broadcast is closed" bc))
    (%seq-cst-fence!)
    (if (fx> (%fxatom-load-rlx (%fbc-sel-cnt bc)) 0)
        (%fbc-wake-selects! bc)))
  #!void)

(define (fiber-broadcast-close! bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-close!: expected fiber-broadcast" bc))
  (let ((mtx (%fbc-mtx bc))
        (did-close? #f))
    (fiber-mutex-lock! mtx)
    (let* ((st (%fbc-state bc))
           (s (%fxatom-load-rlx st)))
      (if (fx= (fxand s 1) 0)
          (begin
            (%fxatom-set-seq! st (fxior s 1))
            (set! did-close? #t)
            (if (fx> (%fbc-waiters bc) 0)
                (fiber-condvar-broadcast! (%fbc-cv bc))))))
    (fiber-mutex-unlock! mtx)
    (if did-close?
        (begin
          (%seq-cst-fence!)
          (if (fx> (%fxatom-load-rlx (%fbc-sel-cnt bc)) 0)
              (%fbc-wake-selects! bc)))))
  #!void)

(define (fiber-broadcast-try-recv! sub #!optional (default #f))
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-try-recv!: expected fiber-broadcast-receiver" sub))
  (let* ((bc (%fbcrx-bc sub))
         (st (%fbc-state bc))
         (s0 (%fxatom-load-acq st))
         (t0 (fxarithmetic-shift-right s0 1)))
    ;; Wait-free fast empty check when caught up and open
    (if (and (fx>= (%fbcrx-next sub) t0) (fx= (fxand s0 1) 0))
        default
        (let ((mtx (%fbc-mtx bc))
              (cap (%fbc-cap bc))
              (mask (%fbc-mask bc))
              (buf (%fbc-buf bc))
              (out default))
          (fiber-mutex-lock! mtx)
          (let* ((s (%fxatom-load-rlx st))
                 (t (fxarithmetic-shift-right s 1))
                 (oldest (if (fx> t cap) (fx- t cap) 0))
                 (nxt (%fbcrx-next sub)))
            (if (fx< nxt oldest)
                (begin
                  (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
                  (set! nxt oldest)
                  (%fbcrx-next-set! sub nxt)))
            (cond
              ((fx< nxt t)
               (set! out (vector-ref buf (fxand nxt mask)))
               (%fbcrx-next-set! sub (fx+ nxt 1)))
              ((fx= (fxand s 1) 1)
               (set! out #!eof))))
          (fiber-mutex-unlock! mtx)
          out))))

(define (fiber-broadcast-recv! sub #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-recv!: expected fiber-broadcast-receiver" sub))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-broadcast-recv!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((bc (%fbcrx-bc sub))
         (mtx (%fbc-mtx bc))
         (cv (%fbc-cv bc))
         (cap (%fbc-cap bc))
         (mask (%fbc-mask bc))
         (buf (%fbc-buf bc))
         (st (%fbc-state bc))
         (got? #f)
         (fast-val #f))
    ;; Fast non-blocking try without closure or with-finally
    (fiber-mutex-lock! mtx)
    (let* ((s (%fxatom-load-rlx st))
           (t (fxarithmetic-shift-right s 1))
           (oldest (if (fx> t cap) (fx- t cap) 0))
           (nxt (%fbcrx-next sub)))
      (if (fx< nxt oldest)
          (begin
            (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
            (set! nxt oldest)
            (%fbcrx-next-set! sub nxt)))
      (cond
        ((fx< nxt t)
         (set! fast-val (vector-ref buf (fxand nxt mask)))
         (%fbcrx-next-set! sub (fx+ nxt 1))
         (set! got? #t))
        ((fx= (fxand s 1) 1)
         (set! fast-val #!eof)
         (set! got? #t))))
    (fiber-mutex-unlock! mtx)
    (cond
      (got? fast-val)
      ((and timeout-secs (= timeout-secs 0)) timeout-val)
      (else
       (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
         (with-fiber-mutex
          mtx
          (lambda ()
            (%fbc-waiters-set! bc (fx+ (%fbc-waiters bc) 1))
            (with-finally
             (lambda ()
               (let loop ()
                 (let* ((s (%fxatom-load-rlx st))
                        (t (fxarithmetic-shift-right s 1))
                        (oldest (if (fx> t cap) (fx- t cap) 0))
                        (nxt (%fbcrx-next sub)))
                   (if (fx< nxt oldest)
                       (begin
                         (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
                         (set! nxt oldest)
                         (%fbcrx-next-set! sub nxt)))
                   (cond
                     ((fx< nxt t)
                      (let ((v (vector-ref buf (fxand nxt mask))))
                        (%fbcrx-next-set! sub (fx+ nxt 1))
                        v))
                     ((fx= (fxand s 1) 1)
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
                      (loop))))))
             (lambda ()
               (%fbc-waiters-set! bc (fx- (%fbc-waiters bc) 1)))))))))))

;; Publish `len` items from `vec[start..start+len)` under a single lock
;; acquisition and single broadcast wakeup. Returns `len`.
(define (fiber-broadcast-send-batch! bc vec #!optional (start 0) (len #f))
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-send-batch!: expected fiber-broadcast" bc))
  (if (not (vector? vec))
      (error "fiber-broadcast-send-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (n (if len len (fx- vlen start))))
    (if (or (not (fixnum? start)) (fx< start 0)
            (not (fixnum? n)) (fx< n 0)
            (fx> (fx+ start n) vlen))
        (error "fiber-broadcast-send-batch!: invalid range" start n vlen))
    (let ((mtx (%fbc-mtx bc))
          (closed? #f))
      (fiber-mutex-lock! mtx)
      (let* ((st (%fbc-state bc))
             (s (%fxatom-load-rlx st)))
        (if (fx= (fxand s 1) 1)
            (set! closed? #t)
            (if (fx> n 0)
                (let* ((t (fxarithmetic-shift-right s 1))
                       (cap (%fbc-cap bc))
                       (mask (%fbc-mask bc))
                       (buf (%fbc-buf bc))
                       (i0 (if (fx> n cap) (fx- n cap) 0)))
                  (let copy ((i i0))
                    (if (fx< i n)
                        (begin
                          (vector-set! buf (fxand (fx+ t i) mask) (vector-ref vec (fx+ start i)))
                          (copy (fx+ i 1)))))
                  (%fxatom-set-seq! st (fxarithmetic-shift-left (fx+ t n) 1))
                  (if (fx> (%fbc-waiters bc) 0)
                      (fiber-condvar-broadcast! (%fbc-cv bc)))))))
      (fiber-mutex-unlock! mtx)
      (if closed?
          (error "fiber-broadcast-send-batch!: broadcast is closed" bc))
      (if (fx> n 0)
          (begin
            (%seq-cst-fence!)
            (if (fx> (%fxatom-load-rlx (%fbc-sel-cnt bc)) 0)
                (%fbc-wake-selects! bc))))
      n)))

;; Internal helper: drains up to `len` items into `vec[start..]` while holding
;; `(%fbc-mtx bc)`. Returns count `1..len`, `#!eof` iff closed and empty, or `0`.
(define (%fbc-drain-batch-locked! sub bc vec start len)
  (let* ((st (%fbc-state bc))
         (s (%fxatom-load-rlx st))
         (t (fxarithmetic-shift-right s 1))
         (cap (%fbc-cap bc))
         (oldest (if (fx> t cap) (fx- t cap) 0))
         (nxt (%fbcrx-next sub)))
    (if (fx< nxt oldest)
        (begin
          (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
          (set! nxt oldest)
          (%fbcrx-next-set! sub nxt)))
    (let ((avail (fx- t nxt)))
      (cond
        ((fx> avail 0)
         (let ((take (if (fx< avail len) avail len))
               (buf (%fbc-buf bc))
               (mask (%fbc-mask bc)))
           (let copy ((i 0))
             (if (fx< i take)
                 (begin
                   (vector-set! vec (fx+ start i) (vector-ref buf (fxand (fx+ nxt i) mask)))
                   (copy (fx+ i 1)))))
           (%fbcrx-next-set! sub (fx+ nxt take))
           take))
        ((fx= (fxand s 1) 1)
         #!eof)
        (else 0)))))

;; Non-blocking batched receive into `vec[start..start+len)`. Wait-free when
;; caught up and open; drains up to `len` items under a single lock acquisition.
(define (fiber-broadcast-try-recv-batch! sub vec #!optional (start 0) (len #f))
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-try-recv-batch!: expected fiber-broadcast-receiver" sub))
  (if (not (vector? vec))
      (error "fiber-broadcast-try-recv-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (n (if len len (fx- vlen start))))
    (if (or (not (fixnum? start)) (fx< start 0)
            (not (fixnum? n)) (fx< n 0)
            (fx> (fx+ start n) vlen))
        (error "fiber-broadcast-try-recv-batch!: invalid range" start n vlen))
    (if (fx= n 0)
        0
        (let* ((bc (%fbcrx-bc sub))
               (st (%fbc-state bc))
               (s0 (%fxatom-load-acq st))
               (t0 (fxarithmetic-shift-right s0 1)))
          (if (and (fx>= (%fbcrx-next sub) t0) (fx= (fxand s0 1) 0))
              0
              (let ((mtx (%fbc-mtx bc))
                    (res 0))
                (fiber-mutex-lock! mtx)
                (set! res (%fbc-drain-batch-locked! sub bc vec start n))
                (fiber-mutex-unlock! mtx)
                res))))))

;; Blocking / timed batched receive into `vec[start..start+len)`: drains up to
;; `len` items in one lock hold, returning count `1..len`, `#!eof` on closed
;; and empty, or `0` on `len == 0` / optional `timeout-secs` expiry.
(define (fiber-broadcast-recv-batch! sub vec #!optional (start 0) (len #f) (timeout-secs #f))
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-recv-batch!: expected fiber-broadcast-receiver" sub))
  (if (not (vector? vec))
      (error "fiber-broadcast-recv-batch!: expected vector" vec))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-broadcast-recv-batch!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((vlen (vector-length vec))
         (n (if len len (fx- vlen start))))
    (if (or (not (fixnum? start)) (fx< start 0)
            (not (fixnum? n)) (fx< n 0)
            (fx> (fx+ start n) vlen))
        (error "fiber-broadcast-recv-batch!: invalid range" start n vlen))
    (if (fx= n 0)
        0
        (let* ((bc (%fbcrx-bc sub))
               (mtx (%fbc-mtx bc))
               (cv (%fbc-cv bc))
               (fast-res 0))
          (fiber-mutex-lock! mtx)
          (set! fast-res (%fbc-drain-batch-locked! sub bc vec start n))
          (fiber-mutex-unlock! mtx)
          (cond
            ((not (eq? fast-res 0)) fast-res)
            ((and timeout-secs (= timeout-secs 0)) 0)
            (else
             (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
               (with-fiber-mutex
                mtx
                (lambda ()
                  (%fbc-waiters-set! bc (fx+ (%fbc-waiters bc) 1))
                  (with-finally
                   (lambda ()
                     (let loop ()
                       (let ((res (%fbc-drain-batch-locked! sub bc vec start n)))
                         (cond
                           ((not (eq? res 0)) res)
                           (deadline
                            (let ((rem (- deadline (real-time))))
                              (if (<= rem 0.0)
                                  0
                                  (begin
                                    (fiber-condvar-wait! cv mtx rem)
                                    (loop)))))
                           (else
                            (fiber-condvar-wait! cv mtx)
                            (loop))))))
                   (lambda ()
                     (%fbc-waiters-set! bc (fx- (%fbc-waiters bc) 1)))))))))))))

;;;----------------------------------------------------------------------------
;;; Hierarchical Cooperative Cancellation Token Tree (fiber-cancel-token)
;;;
;;; Parent cancellation cascades iteratively to every descendant token, waking
;;; any direct single-waiter `waiter-fk` (zero channel allocation) and closing
;;; any lazily materialized broadcast `done-ch`. Child cancellation is strictly
;;; isolated and never affects the parent or siblings.

(define-type fiber-cancel-token
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000015
  constructor: %make-fiber-cancel-token
  predicate: fiber-cancel-token?
  (cancelled %fctok-cancelled)
  (lock      %fctok-lock)
  (children  %fctok-children  %fctok-children-set!)
  (waiter-fk %fctok-waiter-fk %fctok-waiter-fk-set!)
  (done-ch   %fctok-done-ch   %fctok-done-ch-set!)
  (sel-rx    %fctok-sel-rx    %fctok-sel-rx-set!))

(define (make-fiber-cancel-token)
  (%make-fiber-cancel-token (%make-padded-fxatom 0) (%make-fxatom 0) '() #f #f '()))

(define (fiber-cancel-token-cancelled? tok)
  (if (not (fiber-cancel-token? tok))
      (error "fiber-cancel-token-cancelled?: expected fiber-cancel-token" tok))
  (not (fx= (%fxatom-load-acq (%fctok-cancelled tok)) 0)))

(define (fiber-cancel-token-child parent)
  (if (not (fiber-cancel-token? parent))
      (error "fiber-cancel-token-child: expected fiber-cancel-token" parent))
  (let ((child (%make-fiber-cancel-token (%make-padded-fxatom 0) (%make-fxatom 0) '() #f #f '()))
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
        (ch #f))
    (%spin-lock! lock)
    (set! ch (%fctok-done-ch tok))
    (%spin-unlock! lock)
    (if ch
        ch
        (let ((fresh (make-fiber-channel 0))
              (canc? #f))
          (if (not (fx= (%fxatom-load-acq (%fctok-cancelled tok)) 0))
              (fiber-channel-close! fresh))
          (%spin-lock! lock)
          (let ((cur (%fctok-done-ch tok)))
            (if cur
                (set! ch cur)
                (begin
                  (set! ch fresh)
                  (%fctok-done-ch-set! tok fresh))))
          (set! canc? (not (fx= (%fxatom-load-acq (%fctok-cancelled tok)) 0)))
          (%spin-unlock! lock)
          (if canc?
              (fiber-channel-close! ch))
          ch))))

(define (fiber-cancel-token-cancel! tok)
  (if (not (fiber-cancel-token? tok))
      (error "fiber-cancel-token-cancel!: expected fiber-cancel-token" tok))
  ;; Wait-free fast path on idempotent re-cancel
  (if (fx= (%fxatom-load-acq (%fctok-cancelled tok)) 0)
      (let loop ((stack (list tok)))
        (if (pair? stack)
            (let* ((cur (car stack))
                   (rest (cdr stack))
                   (lock (%fctok-lock cur))
                   (kids '())
                   (wfk #f)
                   (ch #f)
                   (sels '()))
              (%spin-lock! lock)
              (if (fx= (%fxatom-load-seq (%fctok-cancelled cur)) 0)
                  (begin
                    (%fxatom-set-seq! (%fctok-cancelled cur) 1)
                    (set! kids (%fctok-children cur))
                    (%fctok-children-set! cur '())
                    (set! wfk (%fctok-waiter-fk cur))
                    (if wfk (%fctok-waiter-fk-set! cur #f))
                    (set! ch (%fctok-done-ch cur))
                    (set! sels (%fctok-sel-rx cur))
                    (if (pair? sels) (%fctok-sel-rx-set! cur '()))))
              (%spin-unlock! lock)
              (if wfk
                  (if (%fiber-k? wfk)
                      (begin
                        (%fk-val-set! wfk #t)
                        (%wake-fk! wfk))
                      (let ((c (%timed-entry-claim! wfk)))
                        (if (%fiber-k? c)
                            (begin
                              (%fk-val-set! c #t)
                              (%wake-fk! c))))))
              (if ch (fiber-channel-close! ch))
              (let swake ((ss sels))
                (if (pair? ss)
                    (begin
                      (%ch-sel-wake-entry! (car ss))
                      (swake (cdr ss)))))
              (loop (if (pair? kids) (append kids rest) rest))))))
  #!void)

(define (%fctok-park-on-sched! ctx raw-k tok)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%fctok-lock tok))
         (canc (%fctok-cancelled tok))
         (parked? #f)
         (done? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (cond
      ((not (fx= (%fxatom-load-acq canc) 0))
       (set! done? #t))
      ((and (not (%fctok-waiter-fk tok))
            (not (%fctok-done-ch tok)))
       (%fctok-waiter-fk-set! tok fk)
       (set! parked? #t))
      (else #!void))
    (%spin-unlock! lock)
    (if parked?
        (%sched-switch-next! ctx)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k done?)))))

(define (%fctok-park-cont! raw-k tok)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fctok-park-on-sched! ctx raw-k tok)))

(define (%fctok-park-timeout-on-sched! ctx raw-k args)
  (let* ((tok (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (lock (%fctok-lock tok))
         (canc (%fctok-cancelled tok))
         (parked? #f)
         (status 'fallback))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (cond
      ((not (fx= (%fxatom-load-acq canc) 0))
       (set! status #t))
      ((and (not (%fctok-waiter-fk tok))
            (not (%fctok-done-ch tok)))
       (%fctok-waiter-fk-set! tok entry)
       (set! parked? #t))
      (else #!void))
    (%spin-unlock! lock)
    (if (not parked?)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k status))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (not (fx= prev 3))
                      (begin
                        (%spin-lock! lock)
                        (if (eq? (%fctok-waiter-fk tok) entry)
                            (%fctok-waiter-fk-set! tok #f))
                        (%spin-unlock! lock)))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (fx= prev 3)))))))))

(define (%fctok-park-timeout-cont! raw-k tok info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fctok-park-timeout-on-sched! ctx raw-k (cons tok info))))

(define (fiber-cancel-token-wait! tok #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-cancel-token? tok))
      (error "fiber-cancel-token-wait!: expected fiber-cancel-token" tok))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-cancel-token-wait!: expected non-negative real timeout or #f" timeout-secs))
  (cond
    ((not (fx= (%fxatom-load-acq (%fctok-cancelled tok)) 0)) #t)
    ((and timeout-secs (= timeout-secs 0)) timeout-val)
    (timeout-secs
     (if (%worker-ctx? (%carrier-wctx))
         (let* ((deadline (+ (real-time) timeout-secs))
                (entry (vector (%make-fxatom 0) #f #f))
                (tbox (cons #f #f))
                (info (vector entry deadline tbox))
                (res (##continuation-capture %fctok-park-timeout-cont! tok info)))
           (if (car tbox)
               (begin
                 (%timer-cancel! (car tbox))
                 (set-car! tbox #f)))
           (cond
             ((eq? res #t) #t)
             ((eq? res #f)
              (let ((lock (%fctok-lock tok)))
                (%spin-lock! lock)
                (if (eq? (%fctok-waiter-fk tok) entry)
                    (%fctok-waiter-fk-set! tok #f))
                (%spin-unlock! lock))
              timeout-val)
             (else
              (if (not (fx= (%fxatom-load-acq (%fctok-cancelled tok)) 0))
                  #t
                  (let ((rem (- deadline (real-time))))
                    (if (<= rem 0.0)
                        timeout-val
                        (let ((ch (fiber-cancel-token-channel tok)))
                          (fiber-select
                            (recv: ch (_) #t)
                            (timeout: rem timeout-val)))))))))
         (let ((ch (fiber-cancel-token-channel tok)))
           (fiber-select
             (recv: ch (_) #t)
             (timeout: timeout-secs timeout-val)))))
    ((%worker-ctx? (%carrier-wctx))
     (let ((already? (##continuation-capture %fctok-park-cont! tok)))
       (if (not already?)
           (fiber-recv! (fiber-cancel-token-channel tok)))
       #t))
    (else
     (fiber-recv! (fiber-cancel-token-channel tok))
     #t)))

(define (%fctok-detach-child! parent child)
  (let ((lock (%fctok-lock parent)))
    (%spin-lock! lock)
    (let lp ((cur (%fctok-children parent)) (prev #f))
      (cond
        ((null? cur) #!void)
        ((eq? (car cur) child)
         (if prev
             (set-cdr! prev (cdr cur))
             (%fctok-children-set! parent (cdr cur))))
        (else (lp (cdr cur) cur))))
    (%spin-unlock! lock)))

;; Scoped cooperative cancellation deadline (zero nursery allocation):
;; creates a fresh `fiber-cancel-token` (or child of optional `parent`), arms a
;; sharded min-heap timer that cancels only the scoped token after `seconds`,
;; invokes `(proc tok)`, and disarms the timer + detaches from `parent` via
;; `with-finally` on normal or exceptional exit.
(define (with-fiber-cancel-timeout seconds proc #!optional (parent #f))
  (if (or (not (real? seconds)) (< seconds 0))
      (error "with-fiber-cancel-timeout: expected non-negative real seconds" seconds))
  (if (not (procedure? proc))
      (error "with-fiber-cancel-timeout: expected procedure" proc))
  (if (and parent (not (fiber-cancel-token? parent)))
      (error "with-fiber-cancel-timeout: expected fiber-cancel-token or #f" parent))
  (if (or (= seconds 0)
          (and parent (fiber-cancel-token-cancelled? parent)))
      (let ((tok (make-fiber-cancel-token)))
        (%fxatom-set-seq! (%fctok-cancelled tok) 1)
        (proc tok))
      (let* ((ctx (%current-wctx))
             (tok (if parent (fiber-cancel-token-child parent) (make-fiber-cancel-token))))
        (if (fiber-cancel-token-cancelled? tok)
            (proc tok)
            (let ((tnode (%timer-schedule! (%wctx-sched ctx)
                                           (+ (real-time) seconds)
                                           'cancel-token
                                           tok)))
              (with-finally
               (lambda () (proc tok))
               (lambda ()
                 (%timer-cancel! tnode)
                 (if parent (%fctok-detach-child! parent tok)))))))))
