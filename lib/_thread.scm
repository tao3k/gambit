;;;============================================================================

;;; File: "_thread.scm"

;;; Copyright (c) 1994-2025 by Marc Feeley, All Rights Reserved.

;;;============================================================================

(cond-expand (enable-smp

(##include "_thread/smp-exceptions.scm")
(##include "_thread/smp-time-and-queues.scm")
(##include "_thread/smp-thread-creation.scm")
(##include "_thread/smp-thread-start-join.scm")
(##include "_thread/smp-scheduler-yield.scm")
(##include "_thread/smp-btq-and-toq.scm")
(##include "_thread/smp-thread-execution.scm")
(##include "_thread/smp-mutex.scm")
(##include "_thread/smp-condvar-and-tgroup.scm")
(##include "_thread/smp-continuations.scm")
(##include "_thread/smp-apply-and-tcp.scm")

;;;============================================================================

) (else

;;;============================================================================

(##include "_thread/nonsmp-exceptions-and-queues.scm")
(##include "_thread/nonsmp-time-and-scheduler.scm")
(##include "_thread/nonsmp-thread-lifecycle.scm")
(##include "_thread/nonsmp-mutex-and-condvar.scm")
(##include "_thread/nonsmp-user-api.scm")
(##include "_thread/nonsmp-exception-handlers.scm")
(##include "_thread/nonsmp-apply-and-tcp.scm")

;;;============================================================================

))

;;(##include "termite/termite.scm")
