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
    (macro-mutex-unlock! mutex)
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
    (macro-mutex-unlock! mutex)
    (##void)))

(define-prim (thread-mailbox-extract-and-rewind)
  (##thread-mailbox-extract-and-rewind))

(define-prim (##thread-mailbox-next-or-receive
              extract-and-rewind?
              prim
              absrel-timeout
              timeout-val)
  (##declare (not interrupts-enabled))
  (let* ((mb (##thread-mailbox-get! (macro-current-thread)))
         (mutex (macro-mailbox-mutex mb)))
    ;; Every FIFO/cursor access shares one mutation permit. Timeout conversion
    ;; remains lazy, outside the permit and performed only once per call;
    ;; absent/#f timeouts pre-resolve to #t (wait indefinitely) to skip the
    ;; redundant unlock/relock round-trip.
    (let ((no-timeout?
           (or (##eq? absrel-timeout (macro-absent-obj))
               (##not absrel-timeout))))
      (let loop ((timeout-ready? no-timeout?)
                 (timeout no-timeout?))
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
              (macro-mutex-unlock! mutex)
              (let ()
                (declare (interrupts-enabled))
                result))
            (if (##not timeout-ready?)
                (begin
                  (macro-mutex-unlock! mutex)
                  (loop #t
                        (##absrel-timeout->timeout
                         (if (##eq? absrel-timeout (macro-absent-obj))
                             #f
                             absrel-timeout))))
                (begin
                  ;; Record active mailbox waiter under mailbox mutex (strict DRF)
                  ;; so ##thread-send-with-mb can skip condvar spinlock when idle.
                  (macro-condvar-name-set! (macro-mailbox-condvar mb) #t)
                  (if (##mutex-signal-and-condvar-wait!
                       mutex (macro-mailbox-condvar mb) timeout)
                      (loop #t timeout)
                      (if (##eq? timeout-val (macro-absent-obj))
                          (##raise-mailbox-receive-timeout-exception
                           prim absrel-timeout timeout-val)
                          timeout-val))))))))))

(define-prim (thread-mailbox-next
              #!optional
              (absrel-timeout (macro-absent-obj))
              (timeout-val (macro-absent-obj)))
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

(define-prim (thread-receive
              #!optional
              (absrel-timeout (macro-absent-obj))
              (timeout-val (macro-absent-obj)))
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

(define-prim (##thread-send-with-mb thread mb obj)
  (##declare (not interrupts-enabled))
  (let* ((mb
          (or mb (##thread-mailbox-get! thread)))
         (mutex
          (macro-mailbox-mutex mb))
         (cv
          (macro-mailbox-condvar mb))
         (cell
          (##cons obj '())))
    ;; Keep the detached cell rooted across heap checks and the mutex wait.
    ;; Commit only links an initialized cell, without allocating under permit.
    ;; Strict DRF waiter check under `mutex` skips condvar spinlock when no
    ;; receiver is waiting (verified in adaptive_heap_scaling_pso.c).
    (##check-heap-limit)
    (macro-mutex-lock-anonymously! mutex #f)
    (macro-fifo-link-tail-cell! (macro-mailbox-fifo mb) cell)
    (let ((need-signal? (macro-condvar-name cv)))
      (if need-signal?
          (macro-condvar-name-set! cv #f))
      (macro-mutex-unlock! mutex)
      (if need-signal?
          (##condvar-signal-no-reschedule! cv #f)))
    (##void)))

(define-prim (##thread-send thread obj)
  (##declare (not interrupts-enabled))
  (##thread-send-with-mb thread #f obj))

(define-prim (thread-send thread obj)
  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-send thread obj)
      (let ((mb (macro-thread-mailbox-atomic-ref thread)))
        (if mb
            (##thread-send-with-mb thread mb obj)
            (begin
              (macro-lock-thread! thread)
              (macro-check-initialized-thread thread (thread-send thread obj)
                (let ((mb (macro-thread-mailbox-atomic-ref thread)))
                  (macro-unlock-thread! thread)
                  (##thread-send-with-mb thread mb obj)))))))))

