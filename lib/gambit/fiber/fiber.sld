;;;============================================================================

;;; File: "fiber.sld"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; (gambit fiber) — Direct-Style Work-Stealing Structured Concurrency Runtime

(define-library (gambit fiber)

  (import (gambit)
          (gambit effect)
          (gambit concurrent)
          (srfi 226)
          (srfi 230))

  (export
    run-fibers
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
    fiber-send-recv!
    fiber-try-send!
    fiber-try-recv!
    fiber-try-send-batch!
    fiber-try-recv-batch!
    fiber-send-batch!
    fiber-recv-batch!
    fiber-channel-drain!
    fiber-select-ops
    fiber-select
    fiber-channel-close!
    fiber-channel-closed?

    fiber-async
    fiber-task?
    fiber-task-done?
    fiber-task-channel
    fiber-await
    fiber-try-await
    fiber-await-timeout

    make-fiber-promise
    fiber-promise?
    fiber-promise-fulfilled?
    fiber-promise-channel
    fiber-promise-deliver!
    fiber-promise-fail!
    fiber-promise-await

    make-fiber-semaphore
    fiber-semaphore?
    fiber-semaphore-try-acquire!
    fiber-semaphore-acquire!
    fiber-semaphore-release!
    with-fiber-semaphore

    make-fiber-mutex
    fiber-mutex?
    fiber-mutex-try-lock!
    fiber-mutex-lock!
    fiber-mutex-unlock!
    with-fiber-mutex

    make-fiber-barrier
    fiber-barrier?
    fiber-barrier-wait!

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

    make-fiber-latch
    fiber-latch?
    fiber-latch-count
    fiber-latch-channel
    fiber-latch-count-down!
    fiber-latch-wait!

    make-fiber-rwlock
    fiber-rwlock?
    fiber-rwlock-try-read-lock!
    fiber-rwlock-read-lock!
    fiber-rwlock-read-unlock!
    with-fiber-read-lock
    fiber-rwlock-try-write-lock!
    fiber-rwlock-write-lock!
    fiber-rwlock-write-unlock!
    with-fiber-write-lock

    fiber-join-all
    fiber-race
    fiber-map
    fiber-for-each

    make-fiber-watch
    fiber-watch?
    fiber-watch-version
    fiber-watch-ref
    fiber-watch-closed?
    fiber-watch-send!
    fiber-watch-modify!
    fiber-watch-close!
    fiber-watch-subscribe
    fiber-watch-receiver?
    fiber-watch-borrow
    fiber-watch-has-changed?
    fiber-watch-changed!

    make-fiber-broadcast
    fiber-broadcast?
    fiber-broadcast-closed?
    fiber-broadcast-subscribe
    fiber-broadcast-receiver?
    fiber-broadcast-lagged-count
    fiber-broadcast-len
    fiber-broadcast-send!
    fiber-broadcast-close!
    fiber-broadcast-try-recv!
    fiber-broadcast-recv!

    make-fiber-cancel-token
    fiber-cancel-token?
    fiber-cancel-token-child
    fiber-cancel-token-cancelled?
    fiber-cancel-token-channel
    fiber-cancel-token-cancel!
    fiber-cancel-token-wait!

    make-fiber-notify
    fiber-notify?
    fiber-notify-one!
    fiber-notify-waiters!
    fiber-notify-wait!

    make-fiber-ticker
    fiber-ticker?
    fiber-ticker-channel
    fiber-ticker-stop!

    make-fiber-rate-limiter
    fiber-rate-limiter?
    fiber-rate-limiter-try-acquire!
    fiber-rate-limiter-acquire!
    with-fiber-rate-limit

    make-fiber-pool
    fiber-pool?
    fiber-pool-submit!
    fiber-pool-close!
    with-fiber-pool

    make-fiber-join-set
    fiber-join-set?
    fiber-join-set-cancel-token
    fiber-join-set-len
    fiber-join-set-empty?
    fiber-join-set-spawn!
    fiber-join-set-try-join-next!
    fiber-join-set-join-next!
    fiber-join-set-abort-all!
    with-fiber-join-set

    make-fiber-oneshot
    fiber-oneshot?
    fiber-oneshot-send!
    fiber-oneshot-try-recv!
    fiber-oneshot-recv!
    fiber-oneshot-close!
    fiber-oneshot-closed?
    fiber-oneshot-ready?)

  (begin
    (##define-syntax fiber-select
      (lambda (src)
        (let ((forms (##source-code src)))
          (if (##not (##pair? (##cdr forms)))
              (##raise-expression-parsing-exception 'ill-formed-special-form src)
              (let loop ((cs (##cdr forms)) (idx 0) (ops '()) (cases '())
                         (def-thunk #f) (to-secs #f) (to-thunk #f))
                (if (##null? cs)
                    (let ((ops-expr (##cons 'list (##reverse ops)))
                          (idx-sym (##gensym 'sel-idx))
                          (val-sym (##gensym 'sel-val)))
                      (##list 'call-with-values
                              (##list 'lambda '()
                                      (##list 'gambit/fiber#fiber-select-ops
                                              ops-expr
                                              def-thunk
                                              to-secs
                                              to-thunk))
                              (##list 'lambda (##list idx-sym val-sym)
                                      (if (##null? cases)
                                          val-sym
                                          (let build ((rev-cs (##reverse cases)))
                                            (if (##null? rev-cs)
                                                val-sym
                                                (let ((entry (##car rev-cs)))
                                                  (##list 'if
                                                          (##list '##fx= idx-sym (##car entry))
                                                          (##list (##cdr entry) val-sym)
                                                          (build (##cdr rev-cs))))))))))
                    (let ((c (##source-code (##car cs))))
                      (cond
                        ((and (##pair? c)
                              (##eq? (##desourcify (##car c)) 'default:)
                              (##pair? (##cdr c)))
                         (if (or def-thunk to-secs)
                             (##raise-expression-parsing-exception 'ill-formed-special-form src)
                             (loop (##cdr cs) idx ops cases
                                   (##list 'lambda '()
                                           (##list 'values -1
                                                   (##cons 'begin (##cdr c))))
                                   to-secs
                                   to-thunk)))
                        ((and (##pair? c)
                              (##eq? (##desourcify (##car c)) 'timeout:)
                              (##pair? (##cdr c))
                              (##pair? (##cddr c)))
                         (if (or def-thunk to-secs)
                             (##raise-expression-parsing-exception 'ill-formed-special-form src)
                             (loop (##cdr cs) idx ops cases
                                   def-thunk
                                   (##cadr c)
                                   (##list 'lambda '()
                                           (##list 'values -2
                                                   (##cons 'begin (##cddr c)))))))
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
                                     (##cons (##list 'cons ''recv ch-expr) ops)
                                     (##cons (##cons idx (##cons 'lambda (##cons bind body))) cases)
                                     def-thunk to-secs to-thunk)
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
                                (body (##cddddr c))
                                (ign (##gensym 'sel-sent)))
                           (if (##null? bind)
                               (loop (##cdr cs)
                                     (##fx+ idx 1)
                                     (##cons (##list 'list ''send ch-expr val-expr) ops)
                                     (##cons (##cons idx (##cons 'lambda (##cons (##list ign) body))) cases)
                                     def-thunk to-secs to-thunk)
                               (##raise-expression-parsing-exception 'ill-formed-special-form src))))
                        (else
                         (##raise-expression-parsing-exception 'ill-formed-special-form src)))))))))))

  (include "fiber.scm"))

;;;============================================================================
