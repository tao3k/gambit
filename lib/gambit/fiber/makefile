# Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

herefromlib = gambit/fiber
libfromhere = ../..
SUBDIRS =
HEADERS_SCM = fiber\#.scm _internal\#.scm
MODULES_SCM = fiber.scm fiber.sld atomics.scm deque.scm context.scm waiter.scm \
  nursery.scm spawn.scm channel-ring.scm channel-send.scm channel-recv.scm \
  channel.scm channel-batch.scm unbounded.scm timer.scm select.scm locks.scm \
  barriers.scm oneshot.scm pubsub.scm local.scm task.scm combinators.scm pool.scm \
  joinset.scm blocking.scm io/c-driver.scm io/c-ffi.scm io/reactor.scm \
  io/park.scm io/fd.scm io/stream.scm io/tcp.scm io/udp.scm io/unix.scm \
  io/buf.scm io/net.scm io/process.scm scheduler.scm test/test.scm \
  test/core.scm test/channels.scm test/select-and-timers.scm test/locks.scm \
  test/sync.scm test/pubsub.scm test/io.scm test/cancel-and-locals.scm \
  test/oneshot-stack.scm test/wakeup-and-bridge.scm \
  test/cleanup.scm test/nursery-lifecycle.scm
MAIN_MODULES = fiber
OTHER_RCFILES = makefile

include $(libfromhere)/module-common.mk
