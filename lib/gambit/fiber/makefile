# Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

herefromlib = gambit/fiber
libfromhere = ../..
SUBDIRS =
HEADERS_SCM = fiber\#.scm _internal\#.scm _internal-core\#.scm \
  _internal-sync\#.scm _internal-io\#.scm
MODULES_SCM = fiber.scm fiber.sld atomics.scm deque.scm context.scm waiter.scm \
  nursery.scm spawn.scm channel-ring.scm channel-send.scm channel-recv.scm \
  channel-fast.scm channel.scm channel-batch.scm unbounded.scm timer.scm \
  select-ch4.scm select-arms.scm select.scm semaphore.scm mutex.scm rwlock.scm \
  rate-limiter.scm barrier.scm condvar.scm once.scm latch.scm oneshot.scm \
  watch.scm broadcast-ring.scm broadcast.scm cancel.scm local.scm task.scm \
  combinators.scm pool.scm joinset.scm blocking.scm io/c-driver.scm \
  io/ffi-driver.scm io/ffi-fd.scm io/ffi-net.scm io/ffi-proc.scm \
  io/reactor.scm io/park.scm io/fd.scm io/stream.scm io/tcp.scm io/udp.scm \
  io/unix.scm io/buf.scm io/copy.scm io/net.scm io/process.scm scheduler.scm test/test.scm \
  test/core.scm test/channels.scm test/channels-batch.scm \
  test/select-basic.scm test/timers-and-select-sync.scm \
  test/select-advanced.scm test/locks.scm test/locks-oneshot-sem.scm \
  test/locks-timeout-stress.scm test/sync.scm test/sync-pool-joinset.scm \
  test/pubsub.scm test/io-core-tcp.scm test/io-udp-unix.scm \
  test/io-buf-ipv6.scm test/cancel-and-locals.scm test/stress-primitives.scm \
  test/oneshot-stack.scm test/wakeup-and-bridge.scm \
  test/cleanup.scm test/nursery-lifecycle.scm
MAIN_MODULES = fiber
OTHER_RCFILES = makefile

include $(libfromhere)/module-common.mk
