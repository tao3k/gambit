;;;----------------------------------------------------------------------------

;;; Mailbox operations.

(define-prim (##thread-mailbox-get! thread)
  (##declare (not interrupts-enabled))
  ;; Publish-once lock-free Acquire fast path: once created under thread lock,
  ;; a thread's mailbox identity is immutable for the lifetime of the thread.
  (or (macro-thread-mailbox-atomic-ref thread)
      (let ((candidate (macro-make-mailbox)))
        (##check-heap-limit)
        (macro-lock-thread! thread)
        (let ((mb (macro-thread-mailbox-atomic-ref thread)))
          (if (##not mb)
              (macro-thread-mailbox-atomic-set! thread candidate))
          (macro-unlock-thread! thread)
          (or mb candidate)))))

(define-prim (##thread-mailbox-rewind)
  (##declare (not interrupts-enabled))
  (let* ((mb (##thread-mailbox-get! (macro-current-thread)))
         (mutex (macro-mailbox-mutex mb)))
    (##check-heap-limit)
    (macro-mutex-lock-anonymously! mutex #f)
    (macro-mailbox-cursor-set! mb #f)
    (macro-mutex-unlock-anonymous! mutex)
    (##void)))

(define-prim (thread-mailbox-rewind)
  (##thread-mailbox-rewind))

(define-prim (##thread-mailbox-extract-and-rewind)
  (##declare (not interrupts-enabled))
  (let* ((mb (##thread-mailbox-get! (macro-current-thread)))
         (mutex (macro-mailbox-mutex mb)))
    (##check-heap-limit)
    (macro-mutex-lock-anonymously! mutex #f)
    (let ((cursor (macro-mailbox-cursor mb)))
      (if cursor
          (let* ((next (macro-fifo-next cursor))
                 (next2 (macro-fifo-next next)))
            (macro-fifo-next-set! cursor next2)
            (if (##not (##pair? next2))
                (macro-fifo-tail-set! (macro-mailbox-fifo mb) cursor))
            (macro-mailbox-cursor-set! mb #f))))
    (macro-mutex-unlock-anonymous! mutex)
    (##void)))

(define-prim (thread-mailbox-extract-and-rewind)
  (##thread-mailbox-extract-and-rewind))

;; Outlined cold blocking/timeout wait loop for empty mailboxes.
;; Entered with the mailbox mutex already locked anonymously by
;; ##thread-mailbox-next-or-receive after observing an empty FIFO.
(define-prim (##thread-mailbox-wait-or-timeout!
              mb
              mutex
              extract-and-rewind?
              prim
              absrel-timeout
              timeout-val)
  (##declare (not interrupts-enabled))
  (let ((no-timeout?
         (or (##eq? absrel-timeout (macro-absent-obj))
             (##not absrel-timeout))))
    (let loop ((locked? #t)
               (timeout-ready? no-timeout?)
               (timeout no-timeout?))
      (if (##not locked?)
          (begin
            (##check-heap-limit)
            (macro-mutex-lock-anonymously! mutex #f)))
      (let* ((cursor (macro-mailbox-cursor mb))
             (next (if cursor (macro-fifo-next cursor) (macro-mailbox-fifo mb)))
             (next2 (macro-fifo-next next)))
        (if (##pair? next2)
            (let ((result (macro-fifo-elem next2)))
              (if extract-and-rewind?
                  (let ((next3 (macro-fifo-next next2)))
                    (macro-fifo-next-set! next next3)
                    (if (##not (##pair? next3))
                        (macro-fifo-tail-set! (macro-mailbox-fifo mb) next))
                    (macro-mailbox-cursor-set! mb #f))
                  (macro-mailbox-cursor-set! mb next))
              (macro-mutex-unlock-anonymous! mutex)
              (let ()
                (declare (interrupts-enabled))
                result))
            (if (##not timeout-ready?)
                (begin
                  (macro-mutex-unlock-anonymous! mutex)
                  (loop #f
                        #t
                        (##absrel-timeout->timeout absrel-timeout)))
                (begin
                  ;; Record active mailbox waiter under mailbox mutex (strict DRF)
                  ;; so ##thread-send-with-mb can skip condvar spinlock when idle.
                  (macro-condvar-name-set! (macro-mailbox-condvar mb) #t)
                  (if (##mutex-signal-and-condvar-wait!
                       mutex (macro-mailbox-condvar mb) timeout)
                      (loop #f #t timeout)
                      (if (##eq? timeout-val (macro-absent-obj))
                          (##raise-mailbox-receive-timeout-exception
                           prim absrel-timeout timeout-val)
                          timeout-val)))))))))

(define-prim (##thread-mailbox-next-or-receive-slow!
              extract-and-rewind?
              prim
              absrel-timeout
              timeout-val)
  (##declare (not interrupts-enabled) (not inline))
  (let* ((mb (##thread-mailbox-get! (macro-current-thread)))
         (mutex (macro-mailbox-mutex mb)))
    (##check-heap-limit)
    (macro-mutex-lock-anonymously! mutex #f)
    (let* ((cursor (macro-mailbox-cursor mb))
           (next (if cursor (macro-fifo-next cursor) (macro-mailbox-fifo mb)))
           (next2 (macro-fifo-next next)))
      (if (##pair? next2)
          (let ((result (macro-fifo-elem next2)))
            (if extract-and-rewind?
                (let ((next3 (macro-fifo-next next2)))
                  (macro-fifo-next-set! next next3)
                  (if (##not (##pair? next3))
                      (macro-fifo-tail-set! (macro-mailbox-fifo mb) next))
                  (macro-mailbox-cursor-set! mb #f))
                (macro-mailbox-cursor-set! mb next))
            (macro-mutex-unlock-anonymous! mutex)
            (let ()
              (declare (interrupts-enabled))
              result))
          (##thread-mailbox-wait-or-timeout!
           mb mutex extract-and-rewind? prim absrel-timeout timeout-val)))))

(define-prim (##thread-mailbox-next-or-receive
              extract-and-rewind?
              prim
              absrel-timeout
              timeout-val)
  (##declare (not interrupts-enabled))
  ;; Single-spinlock linearizable fast path (zero non-tail calls):
  ;; when the mailbox is already published and the anonymous mutex is
  ;; uncontended with no blocked waiters, dequeue directly under one spinlock
  ;; acquisition, or claim logical ownership and tail-call the wait loop.
  (let ((mb (macro-thread-mailbox-atomic-ref (macro-current-thread))))
    (if mb
        (let ((mutex (macro-mailbox-mutex mb)))
          (##check-heap-limit)
          (if (macro-trylock-mutex! mutex)
              (if (and (##eq? (macro-btq-owner mutex)
                              (macro-mutex-state-not-abandoned))
                       (##eq? (macro-btq-leftmost mutex) mutex))
                  (let* ((cursor (macro-mailbox-cursor mb))
                         (next (if cursor (macro-fifo-next cursor) (macro-mailbox-fifo mb)))
                         (next2 (macro-fifo-next next)))
                    (if (##pair? next2)
                        (let ((result (macro-fifo-elem next2)))
                          (if extract-and-rewind?
                              (let ((next3 (macro-fifo-next next2)))
                                (macro-fifo-next-set! next next3)
                                (if (##not (##pair? next3))
                                    (macro-fifo-tail-set! (macro-mailbox-fifo mb) next))
                                (macro-mailbox-cursor-set! mb #f))
                              (macro-mailbox-cursor-set! mb next))
                          (macro-unlock-mutex! mutex)
                          (let ()
                            (declare (interrupts-enabled))
                            result))
                        (begin
                          (macro-btq-owner-set! mutex (macro-mutex-state-not-owned))
                          (macro-unlock-mutex! mutex)
                          (##thread-mailbox-wait-or-timeout!
                           mb mutex extract-and-rewind? prim absrel-timeout timeout-val))))
                  (begin
                    (macro-unlock-mutex! mutex)
                    (##thread-mailbox-next-or-receive-slow!
                     extract-and-rewind? prim absrel-timeout timeout-val)))
              (##thread-mailbox-next-or-receive-slow!
               extract-and-rewind? prim absrel-timeout timeout-val)))
        (##thread-mailbox-next-or-receive-slow!
         extract-and-rewind? prim absrel-timeout timeout-val))))

(define-prim (##thread-mailbox-next-public-slow absrel-timeout timeout-val)
  (macro-force-vars (absrel-timeout)
    (if (or (##eq? absrel-timeout (macro-absent-obj))
            (macro-absrel-time-or-false? absrel-timeout))
      (##thread-mailbox-next-or-receive
       #f
       thread-mailbox-next
       absrel-timeout
       timeout-val)
      (##fail-check-absrel-time-or-false
       1
       thread-mailbox-next
       absrel-timeout
       timeout-val))))

(define-prim (thread-mailbox-next
              #!optional
              (absrel-timeout (macro-absent-obj))
              (timeout-val (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (if (or (##eq? absrel-timeout (macro-absent-obj))
          (##not absrel-timeout))
      (##thread-mailbox-next-or-receive
       #f
       thread-mailbox-next
       absrel-timeout
       timeout-val)
      (##thread-mailbox-next-public-slow absrel-timeout timeout-val)))

(define-prim (##thread-receive-public-slow absrel-timeout timeout-val)
  (macro-force-vars (absrel-timeout)
    (if (or (##eq? absrel-timeout (macro-absent-obj))
            (macro-absrel-time-or-false? absrel-timeout))
      (##thread-mailbox-next-or-receive
       #t
       thread-receive
       absrel-timeout
       timeout-val)
      (##fail-check-absrel-time-or-false
       1
       thread-receive
       absrel-timeout
       timeout-val))))

(define-prim (thread-receive
              #!optional
              (absrel-timeout (macro-absent-obj))
              (timeout-val (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (if (or (##eq? absrel-timeout (macro-absent-obj))
          (##not absrel-timeout))
      (##thread-mailbox-next-or-receive
       #t
       thread-receive
       absrel-timeout
       timeout-val)
      (##thread-receive-public-slow absrel-timeout timeout-val)))

(define-prim (##thread-send-with-mb-cell-slow! mb cell)
  (##declare (not interrupts-enabled) (not inline))
  (let ((mutex (macro-mailbox-mutex mb))
        (cv (macro-mailbox-condvar mb)))
    (##check-heap-limit)
    (macro-mutex-lock-anonymously! mutex #f)
    (macro-fifo-link-tail-cell! (macro-mailbox-fifo mb) cell)
    (let ((need-signal? (macro-condvar-name cv)))
      (if need-signal?
          (macro-condvar-name-set! cv #f))
      (macro-mutex-unlock-anonymous! mutex)
      (if need-signal?
          (##condvar-signal-no-reschedule! cv #f)
          (##void)))))

(define-prim (##thread-send-with-mb-slow! thread obj)
  (##declare (not interrupts-enabled) (not inline))
  (let ((mb (##thread-mailbox-get! thread))
        (cell (##cons obj '())))
    (##thread-send-with-mb-cell-slow! mb cell)))

(define-prim (##thread-send-with-mb thread obj mb)
  (##declare (not interrupts-enabled))
  ;; Single-spinlock linearizable fast path (zero non-tail calls):
  ;; allocate and root the detached cell before acquiring the low-level mutex
  ;; spinlock; when uncontended and waiter-free, link directly, check/clear
  ;; the strict-DRF waiter flag, unlock once, and tail-call condvar signal.
  (if mb
      (let ((mutex (macro-mailbox-mutex mb))
            (cv (macro-mailbox-condvar mb))
            (cell (##cons obj '())))
        (##check-heap-limit)
        (if (macro-trylock-mutex! mutex)
            (if (and (##eq? (macro-btq-owner mutex)
                            (macro-mutex-state-not-abandoned))
                     (##eq? (macro-btq-leftmost mutex) mutex))
                (begin
                  (macro-fifo-link-tail-cell! (macro-mailbox-fifo mb) cell)
                  (let ((need-signal? (macro-condvar-name cv)))
                    (if need-signal?
                        (macro-condvar-name-set! cv #f))
                    (macro-unlock-mutex! mutex)
                    (if need-signal?
                        (##condvar-signal-no-reschedule! cv #f)
                        (##void))))
                (begin
                  (macro-unlock-mutex! mutex)
                  (##thread-send-with-mb-cell-slow! mb cell)))
            (##thread-send-with-mb-cell-slow! mb cell)))
      (##thread-send-with-mb-slow! thread obj)))

(define-prim (##thread-send thread obj)
  (##declare (not interrupts-enabled))
  (##thread-send-with-mb thread obj #f))

(define-prim (##thread-send-public-slow thread obj)
  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-send thread obj)
      (let ((mb (macro-thread-mailbox-atomic-ref thread)))
        (if mb
            (##thread-send-with-mb thread obj mb)
            (begin
              (macro-lock-thread! thread)
              (macro-check-initialized-thread thread (thread-send thread obj)
                (let ((mb (macro-thread-mailbox-atomic-ref thread)))
                  (macro-unlock-thread! thread)
                  (##thread-send-with-mb thread obj mb)))))))))

(define-prim (thread-send thread obj)
  (##declare (not interrupts-enabled))
  (if (macro-thread-direct? thread)
      (let ((mb (macro-thread-mailbox-atomic-ref thread)))
        (if mb
            (##thread-send-with-mb thread obj mb)
            (##thread-send-public-slow thread obj)))
      (##thread-send-public-slow thread obj)))

