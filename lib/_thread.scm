;;;============================================================================

;;; File: "_thread.scm"

;;; Copyright (c) 1994-2025 by Marc Feeley, All Rights Reserved.

;;;============================================================================

(cond-expand (enable-smp


(##include "_thread/smp-exceptions.scm")
(##include "_thread/smp-time-and-queues.scm")
(##include "_thread/smp-thread-lifecycle.scm")
(##include "_thread/smp-thread-ops.scm")
(##include "_thread/smp-scheduler.scm")
(##include "_thread/smp-mailbox.scm")
(##include "_thread/smp-mutex.scm")
(##include "_thread/smp-condvar-tgroup.scm")
(##include "_thread/smp-exception-handlers.scm")
(##include "_thread/smp-tcp-service.scm")

) (else

(##include "_thread/nonsmp-core.scm")
(##include "_thread/nonsmp-threads.scm")
(##include "_thread/nonsmp-sync.scm")
(##include "_thread/nonsmp-user-api.scm")
(##include "_thread/nonsmp-exceptions-tcp.scm")

))

;;(##include "termite/termite.scm")
