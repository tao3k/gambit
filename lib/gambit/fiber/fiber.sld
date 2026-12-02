;;;============================================================================

;;; File: "fiber.sld"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; (gambit fiber) — Direct-Style Work-Stealing Structured Concurrency Runtime

(define-library (gambit fiber)

  (import (except (gambit) continuation?)
          (gambit effect)
          (gambit concurrent)
          (srfi 226)
          (srfi 230))

  (export
    run-fibers
    make-fiber-runtime
    fiber-runtime?
    fiber-runtime-workers
    fiber-runtime-closed?
    fiber-runtime-block-on
    fiber-runtime-spawn
    fiber-runtime-join!
    fiber-runtime-join-handle?
    fiber-runtime-shutdown!
    with-fiber-runtime
    with-nursery
    with-nursery-timeout
    with-finally
    nursery?
    nursery-cancel!
    nursery-cancelled?
    nursery-cancel-channel
    fiber-spawn
    fiber-yield
    fiber-sleep!
    fiber-worker-count
    fiber-performance-core-count
    fiber-carrier-wid
    fiber-carrier-tls
    fiber-carrier-tls-set!

    make-fiber-channel
    make-fiber-spsc-channel
    fiber-channel?
    fiber-channel-spsc?
    fiber-send!
    fiber-recv!
    fiber-send-timeout!
    fiber-recv-timeout!
    fiber-send-recv!
    fiber-try-send!
    fiber-try-recv!
    fiber-try-send-batch!
    fiber-try-recv-batch!
    fiber-send-batch!
    fiber-recv-batch!
    fiber-send-batch-timeout!
    fiber-recv-batch-timeout!
    fiber-channel-drain!
    fiber-select-ops
    fiber-select
    fiber-channel-close!
    fiber-channel-closed?
    fiber-channel-capacity
    fiber-channel-len
    fiber-channel-empty?

    make-fiber-unbounded-channel
    fiber-unbounded-channel?
    fiber-unbounded-send!
    fiber-unbounded-send-batch!
    fiber-unbounded-try-recv!
    fiber-unbounded-try-recv-batch!
    fiber-unbounded-drain!
    fiber-unbounded-recv!
    fiber-unbounded-recv-timeout!
    fiber-unbounded-recv-batch!
    fiber-unbounded-recv-batch-timeout!
    fiber-unbounded-close!
    fiber-unbounded-closed?
    fiber-unbounded-len
    fiber-unbounded-empty?

    fiber-async
    fiber-async-cancelable
    fiber-task?
    fiber-task-done?
    fiber-task-aborted?
    fiber-task-cancel-token
    fiber-task-abort!
    fiber-task-channel
    fiber-await
    fiber-try-await
    fiber-await-timeout
    fiber-await-cancelable
    fiber-timeout

    make-fiber-promise
    fiber-promise?
    fiber-promise-fulfilled?
    fiber-promise-channel
    fiber-promise-deliver!
    fiber-promise-fail!
    fiber-promise-await
    fiber-promise-try-await
    fiber-promise-await-timeout

    make-fiber-semaphore
    fiber-semaphore?
    fiber-semaphore-available-permits
    fiber-semaphore-closed?
    fiber-semaphore-try-acquire!
    fiber-semaphore-acquire!
    fiber-semaphore-acquire-timeout!
    fiber-semaphore-release!
    fiber-semaphore-add-permits!
    fiber-semaphore-close!
    with-fiber-semaphore

    make-fiber-mutex
    fiber-mutex?
    fiber-mutex-locked?
    fiber-mutex-try-lock!
    fiber-mutex-lock!
    fiber-mutex-lock-timeout!
    fiber-mutex-unlock!
    with-fiber-mutex

    make-fiber-barrier
    fiber-barrier?
    fiber-barrier-parties
    fiber-barrier-generation
    fiber-barrier-wait!
    fiber-barrier-wait-timeout!

    make-fiber-condvar
    fiber-condvar?
    fiber-condvar-wait!
    fiber-condvar-signal!
    fiber-condvar-broadcast!

    make-fiber-once
    fiber-once?
    fiber-once-done?
    fiber-once-try-get
    fiber-once-call!
    fiber-once-call-timeout!

    make-fiber-latch
    fiber-latch?
    fiber-latch-count
    fiber-latch-channel
    fiber-latch-count-down!
    fiber-latch-wait!
    fiber-latch-wait-timeout!

    make-fiber-rwlock
    fiber-rwlock?
    fiber-rwlock-reader-count
    fiber-rwlock-write-locked?
    fiber-rwlock-try-read-lock!
    fiber-rwlock-read-lock!
    fiber-rwlock-read-lock-timeout!
    fiber-rwlock-read-unlock!
    with-fiber-read-lock
    fiber-rwlock-try-write-lock!
    fiber-rwlock-write-lock!
    fiber-rwlock-write-lock-timeout!
    fiber-rwlock-write-unlock!
    with-fiber-write-lock

    fiber-join-all
    fiber-join-all-timeout
    fiber-race
    fiber-race-timeout
    fiber-map
    fiber-for-each

    make-fiber-watch
    fiber-watch?
    fiber-watch-version
    fiber-watch-ref
    fiber-watch-closed?
    fiber-watch-send!
    fiber-watch-send-if-modified!
    fiber-watch-send-replace!
    fiber-watch-modify!
    fiber-watch-close!
    fiber-watch-subscribe
    fiber-watch-receiver?
    fiber-watch-borrow
    fiber-watch-borrow-and-update
    fiber-watch-has-changed?
    fiber-watch-changed!
    fiber-watch-wait-for!

    make-fiber-broadcast
    fiber-broadcast?
    fiber-broadcast-capacity
    fiber-broadcast-closed?
    fiber-broadcast-subscribe
    fiber-broadcast-receiver?
    fiber-broadcast-lagged-count
    fiber-broadcast-len
    fiber-broadcast-send!
    fiber-broadcast-send-batch!
    fiber-broadcast-close!
    fiber-broadcast-try-recv!
    fiber-broadcast-try-recv-batch!
    fiber-broadcast-recv!
    fiber-broadcast-recv-batch!

    make-fiber-cancel-token
    fiber-cancel-token?
    fiber-cancel-token-child
    fiber-cancel-token-cancelled?
    fiber-cancel-token-channel
    fiber-cancel-token-cancel!
    fiber-cancel-token-wait!
    with-fiber-cancel-timeout
    make-fiber-cancelled-exception
    fiber-cancelled-exception?
    fiber-cancelled-exception-reason
    make-fiber-local
    fiber-local?
    fiber-local-ref
    with-fiber-local
    fiber-current-cancel-token
    fiber-cancelled?
    fiber-check-cancelled!
    with-fiber-cancel-scope
    fiber-sleep-cancelable!

    make-fiber-notify
    fiber-notify?
    fiber-notify-one!
    fiber-notify-waiters!
    fiber-notify-try-wait!
    fiber-notify-wait!

    make-fiber-ticker
    fiber-ticker?
    fiber-ticker-channel
    fiber-ticker-stopped?
    fiber-ticker-tick!
    fiber-ticker-stop!
    with-fiber-ticker

    make-fiber-rate-limiter
    fiber-rate-limiter?
    fiber-rate-limiter-available-tokens
    fiber-rate-limiter-try-acquire!
    fiber-rate-limiter-acquire!
    with-fiber-rate-limit

    make-fiber-pool
    fiber-pool?
    fiber-pool-closed?
    fiber-pool-submit!
    fiber-pool-try-submit!
    fiber-pool-submit-timeout!
    fiber-pool-submit-batch!
    fiber-pool-close!
    with-fiber-pool

    make-fiber-join-set
    fiber-join-set?
    fiber-join-set-cancel-token
    fiber-join-set-len
    fiber-join-set-empty?
    fiber-join-set-spawn!
    fiber-join-set-spawn-batch!
    fiber-join-set-try-join-next!
    fiber-join-set-drain-ready!
    fiber-join-set-join-next!
    fiber-join-set-join-next-timeout!
    fiber-join-set-join-all!
    fiber-join-set-abort-all!
    with-fiber-join-set

    fiber-spawn-blocking
    fiber-blocking-call
    fiber-blocking-call-timeout

    fiber-io-fd-wait-readable!
    fiber-io-fd-wait-writable!
    fiber-pipe
    fiber-fd-read!
    fiber-fd-read-exact!
    fiber-fd-write!
    fiber-fd-write-all!
    fiber-fd-close!
    fiber-fd-stream?
    make-fiber-fd-stream
    fiber-pipe-streams
    fiber-fd-stream-fd
    fiber-fd-stream-closed?
    fiber-fd-stream-close!
    fiber-fd-stream-read!
    fiber-fd-stream-read-exact!
    fiber-fd-stream-readv!
    fiber-fd-stream-write!
    fiber-fd-stream-write-all!
    fiber-fd-stream-writev!
    with-fiber-fd-stream
    fiber-stream-reader?
    fiber-stream-writer?
    fiber-stream-reader-closed?
    fiber-stream-reader-close!
    fiber-stream-read!
    fiber-stream-read-exact!
    fiber-stream-readv!
    with-fiber-stream-reader
    fiber-stream-writer-closed?
    fiber-stream-writer-shutdown!
    fiber-stream-writer-close!
    fiber-stream-write!
    fiber-stream-write-all!
    fiber-stream-writev!
    with-fiber-stream-writer
    fiber-tcp-listener?
    fiber-tcp-stream?
    fiber-tcp-listen
    fiber-tcp-listener-port
    fiber-tcp-listener-closed?
    fiber-tcp-listener-close!
    fiber-tcp-accept!
    fiber-tcp-connect!
    fiber-tcp-stream-closed?
    fiber-tcp-read!
    fiber-tcp-read-exact!
    fiber-tcp-readv!
    fiber-tcp-write!
    fiber-tcp-write-all!
    fiber-tcp-writev!
    fiber-tcp-close!
    fiber-tcp-shutdown!
    fiber-tcp-set-nodelay!
    fiber-tcp-split
    with-fiber-tcp-listener
    with-fiber-tcp-stream
    fiber-udp-socket?
    fiber-udp-bind
    fiber-udp-socket-port
    fiber-udp-socket-closed?
    fiber-udp-connect!
    fiber-udp-send-to!
    fiber-udp-send!
    fiber-udp-recv-from!
    fiber-udp-recv!
    fiber-udp-close!
    with-fiber-udp-socket
    fiber-unix-listener?
    fiber-unix-stream?
    fiber-unix-listen
    fiber-unix-listener-path
    fiber-unix-listener-closed?
    fiber-unix-listener-close!
    fiber-unix-accept!
    fiber-unix-connect!
    fiber-unix-stream-closed?
    fiber-unix-read!
    fiber-unix-read-exact!
    fiber-unix-readv!
    fiber-unix-write!
    fiber-unix-write-all!
    fiber-unix-writev!
    fiber-unix-close!
    fiber-unix-shutdown!
    fiber-unix-split
    with-fiber-unix-listener
    with-fiber-unix-stream
    make-fiber-buf-reader
    fiber-buf-reader?
    fiber-buf-reader-inner
    fiber-buf-reader-buffered
    fiber-buf-read!
    fiber-buf-read-exact!
    fiber-buf-read-until!
    fiber-buf-read-line!
    make-fiber-buf-writer
    fiber-buf-writer?
    fiber-buf-writer-inner
    fiber-buf-writer-buffered
    fiber-buf-write!
    fiber-buf-write-string!
    fiber-buf-flush!
    with-fiber-buf-writer
    fiber-io-copy!
    fiber-io-copy-bidirectional!
    fiber-ipv6-address?
    fiber-resolve-host!
    fiber-process?
    fiber-process-spawn
    fiber-process-pid
    fiber-process-stdin
    fiber-process-stdout
    fiber-process-stderr
    fiber-process-exited?
    fiber-process-try-wait!
    fiber-process-wait!
    fiber-process-kill!
    with-fiber-process

    make-fiber-oneshot
    fiber-oneshot?
    fiber-oneshot-send!
    fiber-oneshot-try-recv!
    fiber-oneshot-recv!
    fiber-oneshot-recv-timeout!
    fiber-oneshot-close!
    fiber-oneshot-closed?
    fiber-oneshot-ready?)

  (begin
    (##define-syntax fiber-select
      (lambda (src)
        (let ((forms (##source-code src)))
          (if (##not (##pair? (##cdr forms)))
              (##raise-expression-parsing-exception 'ill-formed-special-form src)
              (let loop ((cs (##cdr forms)) (idx 0) (clauses '())
                         (def-body #f) (to-secs #f) (to-body #f) (biased? #f))
                (if (##null? cs)
                    (let ((rev-clauses (##reverse clauses))
                          (k idx))
                      (if (##fx= k 0)
                          (cond
                            (def-body (##cons 'begin def-body))
                            (to-secs
                             (let ((idx-sym (##gensym 'sel-idx))
                                   (val-sym (##gensym 'sel-val)))
                               (##list 'call-with-values
                                       (##list 'lambda '()
                                               (##list 'gambit/fiber#fiber-select-ops
                                                       ''() #f to-secs
                                                       (##list 'lambda '()
                                                               (##list 'values -2
                                                                       (##cons 'begin to-body)))
                                                       (if biased? #t #f)))
                                       (##list 'lambda (##list idx-sym val-sym) val-sym))))
                            (else
                             (##raise-expression-parsing-exception 'ill-formed-special-form src)))
                          (let* ((to-sym (if to-secs (##gensym 'sel-to) #f))
                                 (bindings
                                  (let blp ((xs rev-clauses) (acc '()))
                                    (if (##null? xs)
                                        (##reverse (if to-sym (##cons (##list to-sym to-secs) acc) acc))
                                        (let ((cl (##car xs)))
                                          (if (##eq? (##cadr cl) 'recv)
                                              (blp (##cdr xs)
                                                   (##cons (##list (##caddr cl) (##cadddr cl)) acc))
                                              (let* ((ch-s (##caddr cl))
                                                     (ch-e (##cadddr cl))
                                                     (rest (##cddddr cl))
                                                     (v-s (##car rest))
                                                     (v-e (##cadr rest)))
                                                (blp (##cdr xs)
                                                     (##cons (##list v-s v-e)
                                                             (##cons (##list ch-s ch-e) acc)))))))))
                                 (ops-expr
                                  (##cons 'list
                                          (let olp ((xs rev-clauses) (acc '()))
                                            (if (##null? xs)
                                                (##reverse acc)
                                                (let ((cl (##car xs)))
                                                  (if (##eq? (##cadr cl) 'recv)
                                                      (olp (##cdr xs)
                                                           (##cons (##list 'cons ''recv (##caddr cl)) acc))
                                                      (olp (##cdr xs)
                                                           (##cons (##list 'list ''send (##caddr cl) (##car (##cddddr cl))) acc))))))))
                                 (idx-sym (##gensym 'sel-idx))
                                 (val-sym (##gensym 'sel-val))
                                 (slow-dispatch
                                  (let build ((xs rev-clauses))
                                    (if (##null? xs)
                                        val-sym
                                        (let* ((cl (##car xs))
                                               (ci (##car cl)))
                                          (##list 'if
                                                  (##list '##fx= idx-sym ci)
                                                  (if (##eq? (##cadr cl) 'recv)
                                                      (let* ((rest (##cddddr cl))
                                                             (bind (##car rest))
                                                             (body (##cdr rest)))
                                                        (##cons 'let (##cons (##list (##list (##car bind) val-sym)) body)))
                                                      (let ((body (##cddr (##cddddr cl))))
                                                        (##cons 'begin body)))
                                                  (build (##cdr xs)))))))
                                 (fallback-expr
                                  (cond
                                    (def-body
                                     (##cons 'begin def-body))
                                    (to-sym
                                     (##list 'if
                                             (##list '<= to-sym 0)
                                             (##cons 'begin to-body)
                                             (##list 'call-with-values
                                                     (##list 'lambda '()
                                                             (##list 'gambit/fiber#fiber-select-ops
                                                                     ops-expr #f to-sym
                                                                     (##list 'lambda '()
                                                                             (##list 'values -2
                                                                                     (##cons 'begin to-body)))
                                                                     (if biased? #t #f)))
                                                     (##list 'lambda (##list idx-sym val-sym) slow-dispatch))))
                                    (else
                                     (##list 'call-with-values
                                             (##list 'lambda '()
                                                     (##list 'gambit/fiber#fiber-select-ops ops-expr #f #f #f (if biased? #t #f)))
                                             (##list 'lambda (##list idx-sym val-sym) slow-dispatch)))))
                                 (lp-sym (##gensym 'sel-lp))
                                 (step-sym (##gensym 'sel-step))
                                 (cur-sym (##gensym 'sel-cur))
                                 (v-sym (##gensym 'sel-v))
                                 (start-expr (if (or biased? (##fx= k 1)) 0 (##list 'gambit/fiber/select#%select-fast-start k)))
                                 (poll-cases
                                  (let plp ((xs rev-clauses))
                                    (let* ((cl (##car xs))
                                           (ci (##car cl))
                                           (next-i (if (##fx= (##fx+ ci 1) k) 0 (##fx+ ci 1)))
                                           (try-branch
                                            (if (##eq? (##cadr cl) 'recv)
                                                (let* ((ch-s (##caddr cl))
                                                       (rest (##cddddr cl))
                                                       (bind (##car rest))
                                                       (body (##cdr rest)))
                                                  (##list 'let
                                                          (##list (##list v-sym
                                                                          (##list 'gambit/fiber/select#%select-try-recv!
                                                                                  ch-s
                                                                                  'gambit/fiber/select#%SEL-EMPTY)))
                                                          (##list 'if
                                                                  (##list '##not
                                                                          (##list '##eq? v-sym 'gambit/fiber/select#%SEL-EMPTY))
                                                                  (##cons 'let (##cons (##list (##list (##car bind) v-sym)) body))
                                                                  (##list lp-sym (##list '##fx+ step-sym 1) next-i))))
                                                (let* ((ch-s (##caddr cl))
                                                       (rest (##cddddr cl))
                                                       (v-s (##car rest))
                                                       (body (##cddr rest)))
                                                  (##list 'if
                                                          (##list 'gambit/fiber#fiber-try-send! ch-s v-s)
                                                          (##cons 'begin body)
                                                          (##list lp-sym (##list '##fx+ step-sym 1) next-i))))))
                                      (if (##null? (##cdr xs))
                                          try-branch
                                          (##list 'if
                                                  (##list '##fx= cur-sym ci)
                                                  try-branch
                                                  (plp (##cdr xs)))))))
                                 (poll-loop
                                  (##list 'let lp-sym
                                          (##list (##list step-sym 0)
                                                  (##list cur-sym start-expr))
                                          (##list 'if
                                                  (##list '##fx= step-sym k)
                                                  fallback-expr
                                                  poll-cases)))
                                 (all-recv?
                                  (let arlp ((xs rev-clauses))
                                    (if (##null? xs)
                                        #t
                                        (if (##eq? (##cadr (##car xs)) 'recv)
                                            (arlp (##cdr xs))
                                            #f))))
                                 (fast-poll-expr
                                  (if (and all-recv? (##fx>= k 2) (##fx<= k 4))
                                      (let* ((r-sym (##gensym 'sel-fr))
                                             (ch-syms (let clp ((xs rev-clauses) (acc '()))
                                                        (if (##null? xs)
                                                            (##reverse acc)
                                                            (clp (##cdr xs) (##cons (##caddr (##car xs)) acc)))))
                                             (c0 (##car ch-syms))
                                             (c1 (##cadr ch-syms))
                                             (c2 (if (##fx>= k 3) (##caddr ch-syms) #f))
                                             (c3 (if (##fx= k 4) (##cadddr ch-syms) #f))
                                             (spins-expr (cond
                                                           (def-body 0)
                                                           (to-sym (##list 'if (##list '<= to-sym 0) 0 4))
                                                           (else 4)))
                                             (fast-dispatch
                                              (let fbuild ((xs rev-clauses))
                                                (let* ((cl (##car xs))
                                                       (ci (##car cl))
                                                       (rest (##cddddr cl))
                                                       (bind (##car rest))
                                                       (body (##cdr rest))
                                                       (arm-body (##cons 'let (##cons (##list (##list (##car bind) val-sym)) body))))
                                                  (if (##null? (##cdr xs))
                                                      arm-body
                                                      (##list 'if
                                                              (##list '##fx= r-sym ci)
                                                              arm-body
                                                              (fbuild (##cdr xs))))))))
                                        (##list 'let
                                                (##list (##list r-sym
                                                                (##list 'gambit/fiber/select#%select-poll-ch4!
                                                                        k c0 c1 c2 c3 (if biased? #t #f) spins-expr)))
                                                (##list 'if
                                                        (##list '##fx>= r-sym 0)
                                                        (##list 'let
                                                                (##list (##list val-sym
                                                                                (##list 'gambit/fiber/select#%select-take-val!)))
                                                                fast-dispatch)
                                                        (##list 'if
                                                                (##list '##fx= r-sym -2)
                                                                (if (and (not def-body) (not to-sym))
                                                                    (##list 'let
                                                                            (##list (##list r-sym
                                                                                            (##list 'gambit/fiber/select#%select-wait-ch4!
                                                                                                    k c0 c1 c2 c3 (if biased? #t #f))))
                                                                            (##list 'if
                                                                                    (##list '##fx>= r-sym 0)
                                                                                    (##list 'let
                                                                                            (##list (##list val-sym
                                                                                                            (##list 'gambit/fiber/select#%select-take-val!)))
                                                                                            fast-dispatch)
                                                                                    fallback-expr))
                                                                    fallback-expr)
                                                                poll-loop))))
                                      poll-loop))
                                 (body-expr
                                  (if to-sym
                                      (##list 'begin
                                              (##list 'if
                                                      (##list 'or
                                                              (##list 'not (##list 'real? to-sym))
                                                              (##list '< to-sym 0))
                                                      (##list 'gambit/fiber#fiber-select-ops ''() #f to-sym #f))
                                              fast-poll-expr)
                                      fast-poll-expr)))
                            (##list 'let bindings body-expr))))
                    (let ((c (##source-code (##car cs))))
                      (cond
                        ((and (##pair? c)
                              (##eq? (##desourcify (##car c)) 'biased:)
                              (##null? (##cdr c)))
                         (if biased?
                             (##raise-expression-parsing-exception 'ill-formed-special-form src)
                             (loop (##cdr cs) idx clauses def-body to-secs to-body #t)))
                        ((and (##pair? c)
                              (##eq? (##desourcify (##car c)) 'default:)
                              (##pair? (##cdr c)))
                         (if (or def-body to-secs)
                             (##raise-expression-parsing-exception 'ill-formed-special-form src)
                             (loop (##cdr cs) idx clauses (##cdr c) to-secs to-body biased?)))
                        ((and (##pair? c)
                              (##eq? (##desourcify (##car c)) 'timeout:)
                              (##pair? (##cdr c))
                              (##pair? (##cddr c)))
                         (if (or def-body to-secs)
                             (##raise-expression-parsing-exception 'ill-formed-special-form src)
                             (loop (##cdr cs) idx clauses def-body (##cadr c) (##cddr c) biased?)))
                        ((and (##pair? c)
                              (##eq? (##desourcify (##car c)) 'recv:)
                              (##pair? (##cdr c))
                              (##pair? (##cddr c))
                              (##pair? (##cdddr c)))
                         (let* ((ch-expr (##cadr c))
                                (bind (##source-code (##caddr c)))
                                (body (##cdddr c)))
                           (if (and (##pair? bind) (##null? (##cdr bind)))
                               (loop (##cdr cs)
                                     (##fx+ idx 1)
                                     (##cons (##cons idx (##cons 'recv (##cons (##gensym 'sel-ch) (##cons ch-expr (##cons bind body)))))
                                             clauses)
                                     def-body to-secs to-body biased?)
                               (##raise-expression-parsing-exception 'ill-formed-special-form src))))
                        ((and (##pair? c)
                              (##eq? (##desourcify (##car c)) 'send:)
                              (##pair? (##cdr c))
                              (##pair? (##cddr c))
                              (##pair? (##cdddr c))
                              (##pair? (##cddddr c)))
                         (let* ((ch-expr (##cadr c))
                                (val-expr (##caddr c))
                                (bind (##source-code (##cadddr c)))
                                (body (##cddddr c)))
                           (if (##null? bind)
                               (loop (##cdr cs)
                                     (##fx+ idx 1)
                                     (##cons (##cons idx (##cons 'send (##cons (##gensym 'sel-ch) (##cons ch-expr (##cons (##gensym 'sel-sv) (##cons val-expr body))))))
                                             clauses)
                                     def-body to-secs to-body biased?)
                               (##raise-expression-parsing-exception 'ill-formed-special-form src))))
                        (else
                         (##raise-expression-parsing-exception 'ill-formed-special-form src)))))))))))

  (include "fiber.scm"))

;;;============================================================================
