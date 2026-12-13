;;; Coordinator for _thread/smp-mutex.scm (lossless modular split).

(##include "smp-mutex/mutex-api-and-public-ops.scm")
(##include "smp-mutex/mutex-lock-and-wait.scm")
(##include "smp-mutex/mutex-unlock-and-signal.scm")
(##include "smp-mutex/condvar-and-io-wait.scm")
