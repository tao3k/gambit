;;;============================================================================

;;; File: "fiber.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; (gambit fiber) — Direct-Style Work-Stealing Structured Concurrency Runtime
;;;
;;; Modularized by subsystem namespace while compiled as a single `(block)`
;;; unit so cross-subsystem fast paths inline with zero dynamic-dispatch tax:
;;;   - atomics.scm      (gambit/fiber/atomics#)      C23 atomics, parker, spinlock
;;;   - deque.scm        (gambit/fiber/deque#)        128B-padded Chase-Lev deque
;;;   - context.scm      (gambit/fiber/context#)      scheduler, worker-ctx, carrier TLS
;;;   - waiter.scm       (gambit/fiber/waiter#)       unified 5-state waiter, timed-handoff & wake kernel
;;;   - nursery.scm      (gambit/fiber/nursery#)      structured concurrency nursery
;;;   - spawn.scm        (gambit/fiber/spawn#)        with-finally, spawn, fused yield
;;;   - channel-ring.scm (gambit/fiber/channel/ring#) waitq, Vyukov ring, fast slots
;;;   - channel-send.scm (gambit/fiber/channel/send#) fused & slow-path send parkers
;;;   - channel-recv.scm (gambit/fiber/channel/recv#) fused & slow-path recv parkers
;;;   - channel-fast.scm (gambit/fiber/channel#)      fused C fast-path send/recv
;;;   - channel.scm      (gambit/fiber/channel#)      channel API, exchange, close, & timeouts
;;;   - channel-batch.scm (gambit/fiber/channel#)     batched channel I/O & bulk drain
;;;   - unbounded.scm    (gambit/fiber/unbounded#)    lock-free unbounded MPSC/MPMC channel
;;;   - timer.scm        (gambit/fiber/timer#)        lazy min-heap timers & fiber-sleep!
;;;   - select-ch4.scm   (gambit/fiber/select#)       fused 1..4 channel select fast path
;;;   - select-arms.scm  (gambit/fiber/select#)       polymorphic select readiness & registration
;;;   - select.scm       (gambit/fiber/select#)       multi-channel fair select & timed parking
;;;   - semaphore.scm    (gambit/fiber/locks#)        lock-free multi-permit semaphore
;;;   - mutex.scm        (gambit/fiber/locks#)        waiter-bit TTAS mutex & timed lock
;;;   - rwlock.scm       (gambit/fiber/locks#)        writer-fair read-write lock
;;;   - rate-limiter.scm (gambit/fiber/locks#)        lazy monotonic token-bucket rate limiter
;;;   - barrier.scm      (gambit/fiber/locks#)        reusable cyclic barrier
;;;   - condvar.scm      (gambit/fiber/locks#)        5-state condition variable
;;;   - once.scm         (gambit/fiber/locks#)        poison-free single-init cell
;;;   - latch.scm        (gambit/fiber/locks#)        waiter-bit countdown latch
;;;   - oneshot.scm      (gambit/fiber/locks#)        lock-free notify & oneshot channel
;;;   - watch.scm        (gambit/fiber/pubsub#)       reactive single-value watch channel
;;;   - broadcast-ring.scm (gambit/fiber/pubsub#)     lock-free seqlock broadcast ring & C fast paths
;;;   - broadcast.scm    (gambit/fiber/pubsub#)       bounded multi-subscriber broadcast API
;;;   - cancel.scm       (gambit/fiber/pubsub#)       3-state hierarchical cancel token tree
;;;   - local.scm        (gambit/fiber/local#)        inherited fiber-local context & implicit cancel scopes
;;;   - task.scm         (gambit/fiber/sync#)         structured async tasks, abort & one-shot promises
;;;   - combinators.scm  (gambit/fiber/sync#)         timeout scopes, join-all/race/map/for-each & ticker
;;;   - pool.scm         (gambit/fiber/sync#)         bounded worker pool
;;;   - joinset.scm      (gambit/fiber/sync#)         structured dynamic task set
;;;   - blocking.scm     (gambit/fiber/blocking#)     lazy bounded OS blocking-offload pool
;;;   - io/c-driver.scm  (gambit/fiber/io#)           pure-C single-lease kqueue/epoll/poll driver & FD slab
;;;   - io/ffi-driver.scm (gambit/fiber/io#)          reactor driver & FD-slab C FFI bindings
;;;   - io/ffi-fd.scm    (gambit/fiber/io#)           non-blocking TCP, pipe, & FD C FFI bindings
;;;   - io/ffi-net.scm   (gambit/fiber/io#)           non-blocking UDP & Unix socket C FFI bindings
;;;   - io/ffi-proc.scm  (gambit/fiber/io#)           SIMD u8, DNS, & subprocess C FFI bindings
;;;   - io/reactor.scm   (gambit/fiber/io#)           64-stripe reactor & 2-level lazy chunked FD directory
;;;   - io/park.scm      (gambit/fiber/io#)           Dekker edge/timeout parkers, select hooks & close drain
;;;   - io/fd.scm        (gambit/fiber/io#)           public pipe & direct FD async read/write primitives
;;;   - io/stream.scm    (gambit/fiber/io#)           shared byte-stream engine (read/write/exact/all/readv/writev)
;;;   - io/tcp.scm       (gambit/fiber/io#)           async TCP listener/stream & select endpoints
;;;   - io/udp.scm       (gambit/fiber/io#)           async UDP datagram socket & select endpoint
;;;   - io/unix.scm      (gambit/fiber/io#)           async Unix domain socket listener/stream & select endpoints
;;;   - io/buf.scm       (gambit/fiber/io#)           buffered async reader/writer & read-line
;;;   - io/copy.scm      (gambit/fiber/io#)           fused unidirectional & bidirectional stream copy
;;;   - io/net.scm       (gambit/fiber/io#)           non-blocking DNS resolution & IPv6 dual-stack helpers
;;;   - io/process.scm   (gambit/fiber/io#)           async posix_spawn subprocesses with piped fiber-fd-streams
;;;   - scheduler.scm    (gambit/fiber/scheduler#)    work-stealing trampoline, run-fibers & persistent fiber-runtime

(##supply-module gambit/fiber)

(##namespace ("gambit/fiber#"))
(##include "~~lib/gambit/prim/prim#.scm")
(##include "~~lib/_gambit#.scm")
(##include "~~lib/_thread#.scm")
(##namespace (""
  make-thread
  thread-start!
  thread-join!
  thread-yield!
  thread-sleep!
  thread-send
  thread-receive
  make-mutex
  mutex-lock!
  mutex-unlock!
  make-condition-variable
  condition-variable-signal!
  condition-variable-broadcast!
  subu8vector
  make-s32vector
  s32vector-ref
  make-u8vector
  u8vector?
  u8vector-length
  u8vector-ref
  u8vector-set!
  real-time
  dynamic-wind
  with-exception-catcher
  raise
  error))
(##include "~~lib/gambit/concurrent/concurrent#.scm")
(##include "~~lib/srfi/226/226#.scm")
(##include "~~lib/srfi/230/230#.scm")
(##include "fiber#.scm")
(##include "_internal#.scm")

(declare
  (standard-bindings)
  (extended-bindings)
  (not safe)
  (inlining-limit 400)
  (block))

(##define-macro (macro-if-c-compiled then-expr else-expr)
  (let ((co (##global-var-ref (##make-global-var '##compilation-options))))
    (if (and (##not (##unbound? co))
             (let ((t (##assq 'target co)))
               (or (##not t) (##eq? (##cadr t) 'C))))
        then-expr
        else-expr)))

(##include "atomics.scm")
(##include "deque.scm")
(##include "context.scm")
(##include "waiter.scm")
(##include "nursery.scm")
(##include "spawn.scm")
(##include "channel-ring.scm")
(##include "channel-send.scm")
(##include "channel-recv.scm")
(##include "channel-fast.scm")
(##include "channel.scm")
(##include "channel-batch.scm")
(##include "unbounded.scm")
(##include "timer.scm")
(##include "select-ch4.scm")
(##include "select-arms.scm")
(##include "select.scm")
(##include "semaphore.scm")
(##include "mutex.scm")
(##include "rwlock.scm")
(##include "rate-limiter.scm")
(##include "barrier.scm")
(##include "condvar.scm")
(##include "once.scm")
(##include "latch.scm")
(##include "oneshot.scm")
(##include "watch.scm")
(##include "broadcast-ring.scm")
(##include "broadcast.scm")
(##include "cancel.scm")
(##include "local.scm")
(##include "task.scm")
(##include "combinators.scm")
(##include "pool.scm")
(##include "joinset.scm")
(##include "blocking.scm")
(##include "io/c-driver.scm")
(##include "io/ffi-driver.scm")
(##include "io/ffi-fd.scm")
(##include "io/ffi-net.scm")
(##include "io/ffi-proc.scm")
(##include "io/reactor.scm")
(##include "io/park.scm")
(##include "io/stream.scm")
(##include "io/fd.scm")
(##include "io/tcp.scm")
(##include "io/udp.scm")
(##include "io/unix.scm")
(##include "io/buf.scm")
(##include "io/copy.scm")
(##include "io/net.scm")
(##include "io/process.scm")
(##include "scheduler.scm")

;;;============================================================================
