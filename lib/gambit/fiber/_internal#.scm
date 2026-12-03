;;;============================================================================

;;; File: "_internal#.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Internal subsystem namespace map for the modular (gambit fiber) runtime.
;;; Included once by "fiber.scm" so every subsystem owns a dedicated Gambit
;;; namespace while compiling inside a single `(block)` unit with zero
;;; cross-module dispatch overhead.

(##namespace ("gambit/fiber/atomics#"
  %parker-finish-wait-ffi!
  %make-parker
  %destroy-parker!
  %parker-wake-one!
  %parker-wake-n!
  %parker-wake-all!
  %parker-evict-for-blocking!
  %parker-begin-wait!
  %parker-abort-wait!
  %parker-finish-wait!
  %set-carrier-qos!
  %os-sched-yield!
  %make-fxatom
  %make-padded-fxatom
  %fxatom-load-rlx
  %fxatom-load-acq
  %fxatom-load-seq
  %fxatom-set-rlx!
  %fxatom-set-rel!
  %fxatom-set-seq!
  %fxatom-cas-rlx!
  %fxatom-cas-acq!
  %fxatom-cas-seq!
  %fxatom-add-acqrel!
  %fxatom-sub-acqrel!
  %fxatom-sub-seq!
  %fxatom-inc-owner-rel!
  %vec-fx-load-acq
  %vec-fx-store-seq!
  %dq-slot-load-acq
  %dq-slot-store-rlx!
  %objbox-load-acq
  %objbox-store-rel!
  %seq-cst-fence!
  %idle-pause-c!
  %spin-trylock-bounded!
  %spin-lock!
  %spin-unlock!
))

(##namespace ("gambit/fiber/deque#"
  %DQ-CAP
  %DQ-MASK
  %MAX-STEAL-BATCH
  %make-local-dq
  %dq-push-pair!
  %dq-pop!
  %dq-empty-rlx?
  %dq-nonempty-seq?
  %dq-steal-batch!
  %make-local-dq-raw
  %local-dq?
  %dq-buf
  %dq-top
  %dq-bot
  %local-dq
))

(##namespace ("gambit/fiber/context#"
  %get-tc
  %set-tc!
  %release-tc!
  %mc-pop-guard!
  %MAX-LIFO-STREAK
  %MAX-FK-POOL
  %MAX-NURSERY-BATCH
  %CH-EMPTY
  %CH-RETRY
  %CH-WAKE-TX
  %CH-WAKE-RX
  %outside-run-fibers-error!
  %current-wctx
  %carrier-wctx
  %alloc-fk!
  %free-fk!
  %sched-enqueue-global!
  %sched-try-dequeue-global!
  %sched-push-dq-pair!
  %sched-push-dq-pair-quiet!
  %sched-push-dq!
  %sched-push-lifo!
  %sched-push-lifo-quiet!
  %sched-wake!
  %wake-fk!
  %wake-fk-quiet!
  %sched-quiescent?
  %sched-try-acquire-search!
  %sched-release-search!
  %make-fiber-k
  %fiber-k?
  %fk-raw-k
  %fk-raw-k-set!
  %fk-tc
  %fk-tc-set!
  %fk-val
  %fk-val-set!
  %fk-sched
  %fiber-k
  %make-scheduler
  %scheduler?
  %sched-num-workers
  %sched-deques
  %sched-global-q
  %sched-global-pending
  %sched-spawned-vec
  %sched-completed-vec
  %sched-root-done
  %sched-root-box
  %sched-searching
  %sched-max-searching
  %sched-parker
  %sched-pcores
  %sched-timer-lock
  %sched-timer
  %sched-timer-set!
  %sched-blocking-lock
  %sched-blocking
  %sched-blocking-set!
  %sched-io-lock
  %sched-io
  %sched-io-set!
  %sched-ext-spawned
  %sched-persistent?
  %sched-shutdown
  %sched-rt-admit
  %sched-epoch-parker
  %sched-draining
  %sched-drain-done
  %sched-ep-ref
  %scheduler
  %make-worker-ctx
  %worker-ctx?
  %wctx-sched
  %wctx-wid
  %wctx-dq
  %wctx-spawned
  %wctx-completed
  %wctx-lifo
  %wctx-lifo-set!
  %wctx-lifo-streak
  %wctx-lifo-streak-set!
  %wctx-ticks
  %wctx-ticks-set!
  %wctx-sched-k
  %wctx-sched-k-set!
  %wctx-fk-pool
  %wctx-fk-pool-set!
  %wctx-fk-pool-len
  %wctx-fk-pool-len-set!
  %wctx-steal-cursor
  %wctx-steal-cursor-set!
  %wctx-nursery-cur
  %wctx-nursery-cur-set!
  %wctx-nursery-batch
  %wctx-nursery-batch-set!
  %wctx-lifo-n
  %wctx-lifo-n-set!
  %wctx-picked-n
  %wctx-picked-n-set!
  %wctx-carrier-tls
  %wctx-carrier-tls-set!
  %wctx-tc-cache
  %wctx-tc-cache-set!
  %worker-ctx
))

(##namespace ("gambit/fiber/nursery#"
  %nursery-record-error!
  %nursery-sub-active!
  %nursery-flush!
  %nursery-child-done-batched!
  %nursery-child-abort!
  %nursery-teardown!
  %park-nursery-cont!
  %make-nursery
  %nursery-sched
  %nursery-active
  %nursery-lock
  %nursery-waiter-k
  %nursery-waiter-k-set!
  %nursery-first-err
  %nursery-first-err-set!
  %nursery-has-err?
  %nursery-has-err?-set!
  %nursery-err-handler
  %nursery-err-handler-set!
  %nursery-cancelled
  %nursery-cancel-ch
  %nursery-cancel-ch-set!
  %nursery-cancel-ch-seq
  %nursery-cancel-ch-set-seq!
  %nursery-close-cancel-ch!
  %nursery-close-cancel-ch-fast!
  %make-nursery-child-eh
  %nursery-child-eh-code
  %nursery-cleanup-eh-invoke!
  %make-nursery-cleanup-eh
  %nursery-cleanup-eh-code
  nursery
))

(##namespace ("gambit/fiber/spawn#"
  %fiber-finally-eh-invoke!
  %make-fiber-finally-eh0
  %make-fiber-finally-eh1
  %make-fiber-finally-eh0-gf
  %make-fiber-finally-eh1-gf
  %fiber-finally-eh0-code
  %fiber-finally-eh1-code
  %fiber-finally-eh0-gf-code
  %fiber-finally-eh1-gf-code
  %with-finally-1
  %yield-push-and-pop-c!
  %yield-slow!
  %return-oneshot!
  %yield-cont!
  %fiber-spawn-push-c!
  %fiber-spawn-slow!
))

(##namespace ("gambit/fiber/channel/ring#"
  %wq-empty?
  %wq-push!
  %wq-pop!
  %ch-rx-any-waiters-seq?
  %ch-tx-any-waiters-seq?
  %ch-closed-rlx?
  %ch-closed-seq?
  %ch-seal-tail-seq!
  %ch-set-rx-wait-bit!
  %ch-clear-rx-wait-bit!
  %ch-set-tx-wait-bit!
  %ch-clear-tx-wait-bit!
  %ch-drain-closed-or-eof!
  %ch-try-pop-rxfast-c!
  %ch-try-pop-sel-rxfast-c!
  %ch-try-pop-txfast-c!
  %ch-sel-wake-vec-entry!
  %vyukov-try-push-c!
  %vyukov-try-push!
  %vyukov-try-pop-c!
  %vyukov-try-pop-or!
  %ch-wake-one-receiver!
  %ch-wake-one-sender!
  %make-wait-q
  %wait-q?
  %wq-head
  %wq-head-acq
  %wq-head-set!
  %wait-q
  %make-fiber-channel
  %ch-cap
  %ch-mask
  %ch-buf
  %ch-seq
  %ch-tail
  %ch-head
  %ch-rx-waiters
  %ch-tx-waiters
  %ch-lock
  %ch-recv-waiters
  %ch-send-waiters
  %ch-sel-recv-waiters
  %ch-sel-recv-waiters-set!
  %ch-sel-send-waiters
  %ch-sel-send-waiters-set!
  %ch-sel-wake-entry!
  fiber-channel
))

(##namespace ("gambit/fiber/channel/send#"
  %ch-park-send-c!
  %ch-park-send-and-pop-c!
  %park-send-buf-slow!
  %park-send-buf-cont!
))

(##namespace ("gambit/fiber/channel/recv#"
  %ch-park-recv-c!
  %ch-park-recv-and-pop-c!
  %park-recv-buf-slow!
  %park-recv-buf-cont!
  %park-send-unbuf-cont!
  %park-recv-unbuf-cont!
))

(##namespace ("gambit/fiber/channel#"
  %CH-CLOSED-EMPTY
  %ch-send-fast-c!
  %ch-recv-fast-c!
  %ch-try-send-batch-c!
  %ch-try-recv-batch-c!
  %ch-flush-lifo-to-dq!
  %ch-wake-n-receivers!
  %ch-wake-n-senders!
  %fiber-send-evict-and-true!
  %fiber-send-slow!
  %fiber-recv-wake-and-ret!
  %fiber-recv-park!
  %fiber-recv-slow!
  %CH-EXCHANGE-FALLBACK
  %ch-can-direct-exchange-c?
  %ch-send-recv-direct-c!
  %send-recv-direct-cont!
  %CH-BATCH-TO
))

(##namespace ("gambit/fiber/unbounded#"
  %UCH-EMPTY
  %UCH-RETRY
  %UCH-TIMEOUT
  %make-fiber-unbounded-channel
  %uch-q
  %uch-state
  %uch-rx-lock
  %uch-rx-head
  %uch-rx-head-set!
  %uch-rx-tail
  %uch-rx-tail-set!
  %uch-sel-rx
  %uch-sel-rx-set!
  %uch-set-rx-wait-bit!
  %uch-clear-rx-wait-bit!
  %uch-set-closed-bit!
  %uch-admit-send!
  %uch-admit-send-n!
  %uch-admit-send-fast-c!
  %uch-admit-send-n-fast-c!
  %uch-spin-wait-c!
  %uch-wake-one-receiver!
  %uch-wake-n-receivers!
  %uch-wake-all-receivers!
  %uch-unlink-entry!
  %uch-dec-len-and-check-close!
  %uch-dec-len-n-and-check-close!
  %uch-try-pop-or!
  %uch-park-recv-cont!
  %uch-park-recv-timeout-cont!
  %uch-park-recv-batch-cont!
  %uch-park-recv-batch-timeout-cont!
  fiber-unbounded-channel
))

(##namespace ("gambit/fiber/timer#"
  %make-timer-wheel
  %timer-wheel?
  %tw-heap
  %tw-heap-set!
  %tw-len
  %tw-len-set!
  %tw-stop?
  %tw-stop?-set!
  %tw-thread
  %tw-thread-set!
  %tw-dead
  %tw-in-lock
  %tw-inbox
  %tw-inbox-set!
  %tw-wake-dl
  %tw-wake-dl-set!
  %tw-heap-lock
  %tw-next-dl-us
  %timer-wheel
  %timer-now-us
  %timer-rel-us-c
  %timer-deadline-us
  %timer-node-state-rlx
  %timer-node-claim-c!
  %tw-update-next-dl!
  %tw-drain-locked!
  %timer-poll-shard!
  %timer-poll-local!
  %timer-poll-all-due!
  %timer-earliest-wait-us
  %th-compact!
  %th-push!
  %th-pop!
  %timer-fire-node!
  %timer-loop
  %sched-init-timer-shard!
  %sched-ensure-timer-shard!
  %timer-schedule-us!
  %timer-schedule-dl-us!
  %timer-schedule-rel!
  %timer-schedule!
  %timer-cancel!
  %timer-shutdown!
  %sleep-park-cont!
))

(##namespace ("gambit/fiber/waiter#"
  %waiter-est-claim!
  %waiter-est-timeout!
  %waiter-est-park!
  %timed-entry-claim!
  %timed-entry-timeout!
  %timed-entry-park!
  %wake-select-list!
  %wake-waiter-list!
  %drain-mixed-waiters!
))

(##namespace ("gambit/fiber/select#"
  %SEL-EMPTY
  %SEL-CH-TYPE-PROTO
  %select-poll-ch4-c!
  %select-poll-ch4!
  %select-take-val!
  %ch-reg-recv!
  %ch-recv-ready-or-closed?
  %select-ch4-park-and-pop-c!
  %select-ch4-unreg-c!
  %select-ch4-fast-park-cont!
  %select-ch4-park-cont!
  %select-wait-ch4!
  %select-rr-cursor
  %select-fast-start
  %select-try-recv!
  %select-reg-ready?
  %select-register-all!
  %select-unregister-all!
  %ch-single-unregister!
  %ch-unbuf-pop-timed-locked!
  %ch-unbuf-park-send-timeout-cont!
  %ch-unbuf-park-recv-timeout-cont!
  %ch-single-park-timeout-cont!
  %select-park-cont!
  %select-try-poll!
  %select-build-regs
))

(##namespace ("gambit/fiber/locks#"
  %FSEM-CLOSED
  %make-fiber-semaphore
  %fsem-permits
  %fsem-lock
  %fsem-head
  %fsem-head-set!
  %fsem-tail
  %fsem-tail-set!
  %fsem-banked
  %fsem-banked-set!
  %fsem-try-acquire-status-c!
  %fsem-try-acquire-c!
  %fsem-release-fast-c!
  %fsem-release-1-checked!
  %fsem-steal-to-waitbit!
  %fsem-claim-entry!
  %fsem-timeout-entry!
  %fsem-drain-locked!
  %fsem-unlink-and-cascade!
  %sem-park-cont!
  %sem-park-timeout-cont!
  %make-fiber-mutex
  %fmtx-locked
  %fmtx-lock
  %fmtx-head
  %fmtx-head-set!
  %fmtx-tail
  %fmtx-tail-set!
  %fmtx-try-lock-c!
  %fmtx-spin-lock-c!
  %fmtx-unlock-fast-c!
  %fmtx-unlock-checked!
  %mtx-unlink-entry!
  %mtx-park-cont!
  %mtx-park-timeout-cont!
  %make-fiber-rwlock
  %frw-state
  %frw-lock
  %frw-rhead
  %frw-rhead-set!
  %frw-rtail
  %frw-rtail-set!
  %frw-whead
  %frw-whead-set!
  %frw-wtail
  %frw-wtail-set!
  %frw-try-read-c!
  %frw-try-write-c!
  %frw-read-unlock-fast-c!
  %frw-write-unlock-fast-c!
  %frw-read-unlock-checked!
  %frw-write-unlock-checked!
  %rw-wake-list!
  %rw-handoff-locked!
  %rw-unlink-entry!
  %rw-read-park-cont!
  %rw-read-park-timeout-cont!
  %rw-write-park-cont!
  %rw-write-park-timeout-cont!
  %make-fiber-barrier
  %fbar-parties
  %fbar-remaining
  %fbar-gen
  %fbar-lock
  %fbar-wait-q
  %fbar-timed-q
  %fbar-timed-q-set!
  %bar-complete-locked!
  %bar-timeout-entry!
  %bar-arrive-spin-c!
  %bar-park-gen-on-sched!
  %bar-park-gen-cont!
  %bar-park-cont!
  %bar-park-timeout-cont!
  %make-fiber-condvar
  %fcv-lock
  %fcv-head
  %fcv-head-set!
  %fcv-tail
  %fcv-tail-set!
  %cv-enqueue!
  %cv-unlink!
  %cv-signal-entry!
  %cv-timeout-entry!
  %cv-wait-park-cont!
  %make-fiber-once
  %fonce-state
  %fonce-val
  %fonce-val-set!
  %fonce-lock
  %fonce-wait-q
  %fonce-timed-q
  %fonce-timed-q-set!
  %fonce-commit-fast-c!
  %fonce-rollback-fast-c!
  %once-finish-contended!
  %once-unlink-timed!
  %once-park-cont!
  %once-park-timeout-cont!
  %make-fiber-latch
  %flatch-count
  %flatch-lock
  %flatch-waiter-fk
  %flatch-waiter-fk-set!
  %flatch-done-ch
  %flatch-done-ch-set!
  %flatch-sel-rx
  %flatch-sel-rx-set!
  %flatch-countdown-c!
  %flatch-mark-waiters!
  %flatch-park-cont!
  %flatch-park-timeout-cont!
  %make-fiber-notify
  %fnot-state
  %fnot-lock
  %fnot-head
  %fnot-head-set!
  %fnot-tail
  %fnot-tail-set!
  %fnot-sel-rx
  %fnot-sel-rx-set!
  %fnot-try-consume-c!
  %fnot-spin-consume-c!
  %fnot-notify-one-fast-c!
  %fnot-claim-entry!
  %fnot-unlink!
  %fnot-park-cont!
  %make-fiber-rate-limiter
  %frl-mtx
  %frl-state
  %frl-init-time-c!
  %frl-try-acquire-c!
  %frl-try-acquire-locked-c!
  %frl-refill-need-locked-c!
  %frl-available-locked-c!
  %OS-TIMEOUT
  %make-fiber-oneshot
  %fos-slot
  %fos-val
  %fos-val-set!
  %oneshot-send-c!
  %oneshot-close-c!
  %oneshot-recv-fast-c!
  %oneshot-park-c!
  %oneshot-sel-register-c!
  %oneshot-sel-unregister-c!
  %oneshot-park-cont!
  %oneshot-unpark-timeout-c!
  %oneshot-timeout-wake!
  %oneshot-park-timeout-cont!
))

(##namespace ("gambit/fiber/pubsub#"
  %make-fiber-watch
  %fwatch-mtx
  %fwatch-cv
  %fwatch-state
  %fwatch-snap
  %fwatch-waiters
  %fwatch-waiters-set!
  %fwatch-sel-lock
  %fwatch-sel-cnt
  %fwatch-sel-rx
  %fwatch-sel-rx-set!
  %fwatch-wait-q
  %fwatch-wait-q-set!
  %FWATCH-SLOW
  %fwatch-wake-selects!
  %fwatch-send-fast-c!
  %fwatch-send-replace-fast-c!
  %fwatch-spin-wait-c!
  %fwatch-unlink-waiter!
  %fwatch-park-on-sched!
  %fwatch-park-cont!
  %fwatch-park-timeout-on-sched!
  %fwatch-park-timeout-cont!
  %fwatch-try-recv!
  %fwatch-wait-next-deadline!
  %make-fiber-watch-receiver
  %fwrx-watch
  %fwrx-seen
  %fwrx-seen-set!
  %fwrx-val
  %fwrx-val-set!
  %make-fiber-broadcast
  %fbc-mtx
  %fbc-cv
  %fbc-cap
  %fbc-mask
  %fbc-buf
  %fbc-state
  %fbc-waiters
  %fbc-waiters-set!
  %fbc-sel-lock
  %fbc-sel-cnt
  %fbc-sel-rx
  %fbc-sel-rx-set!
  %fbc-seq
  %fbc-wait-q
  %fbc-wait-q-set!
  %FBC-EMPTY
  %FBC-RETRY
  %fbc-write-slot-c!
  %fbc-send-fast-c!
  %fbc-try-read-lf-c!
  %fbc-spin-read-lf-c!
  %fbc-try-read-batch-lf-c!
  %fbc-spin-read-batch-lf-c!
  %fbc-unlink-waiter!
  %fbc-park-on-sched!
  %fbc-park-cont!
  %fbc-park-timeout-on-sched!
  %fbc-park-timeout-cont!
  %fbc-wake-selects!
  %fbc-drain-batch-locked!
  %make-fiber-broadcast-receiver
  %fbcrx-bc
  %fbcrx-next
  %fbcrx-next-set!
  %fbcrx-lagged
  %fbcrx-lagged-set!
  %make-fiber-cancel-token
  %fctok-cancelled
  %fctok-lock
  %fctok-children
  %fctok-children-set!
  %fctok-waiter-fk
  %fctok-waiter-fk-set!
  %fctok-done-ch
  %fctok-done-ch-set!
  %fctok-sel-rx
  %fctok-sel-rx-set!
  %fctok-mark-watched!
  %fctok-cancel-fast-c!
  %fctok-park-cont!
  %fctok-park-timeout-cont!
  %fctok-detach-child!
))

(##namespace ("gambit/fiber/local#"
  %make-fiber-cancelled-exception
  %make-fiber-local
  %flocal-default
  %FLOCAL-MARK-KEY
  %FLOCAL-UNBOUND
  %FCANCEL-LOCAL-KEY
  %flocal-scan-marks
  %flocal-current-env
  %flocal-current-cancel-token-fast
))

(##namespace ("gambit/fiber/sync#"
  %make-fiber-task
  %new-fiber-task
  %ftask-state
  %ftask-val
  %ftask-val-set!
  %ftask-lock
  %ftask-waiter-fk
  %ftask-waiter-fk-set!
  %ftask-done-ch
  %ftask-done-ch-set!
  %ftask-sel-rx
  %ftask-sel-rx-set!
  %ftask-cancel-tok
  %ftask-cancel-tok-set!
  %FTASK-ERR-WRAP
  %ftask-complete-fast-c!
  %ftask-mark-waiters!
  %ftask-spin-wait-c!
  %ftask-complete!
  %ftask-park-cont!
  %ftask-park-timeout-cont!
  %make-fiber-promise
  %fprom-state
  %fprom-val
  %fprom-val-set!
  %fprom-lock
  %fprom-waiter-fk
  %fprom-waiter-fk-set!
  %fprom-done-ch
  %fprom-done-ch-set!
  %fprom-sel-rx
  %fprom-sel-rx-set!
  %fprom-complete-fast-c!
  %fprom-mark-waiters!
  %fprom-complete!
  %fprom-park-cont!
  %fprom-park-timeout-cont!
  %make-fiber-ticker
  %ftick-ch
  %ftick-stop-ch
  %ftick-stopped
  %make-fiber-pool
  %fpool-workers
  %fpool-qch
  %fpool-state
  %fpool-done-latch
  %fpool-admit-c!
  %fpool-release-pending!
  %fpool-close-cas-c!
  %FPOOL-ERR-TAG
  %fpool-err-wrap
  %FPOOL-TIMEOUT
  %make-fiber-join-set
  %fjs-lock
  %fjs-pending
  %fjs-done-head
  %fjs-done-head-set!
  %fjs-done-tail
  %fjs-done-tail-set!
  %fjs-whead
  %fjs-whead-set!
  %fjs-wtail
  %fjs-wtail-set!
  %fjs-cancel-tok
  %fjs-sel-rx
  %fjs-sel-rx-set!
  %fjs-push-result!
  %fjs-wake-all!
  %fjs-unlink-entry!
  %fjs-pop-locked!
  %fjs-try-select-recv!
  %fjs-select-ready?
  %fjs-park-cont!
  %fjs-park-timeout-cont!
))

(##namespace ("gambit/fiber/blocking#"
  %make-blocking-pool
  %blocking-pool?
  %bp-q
  %bp-mtx
  %bp-cv
  %bp-closed
  %bp-pending
  %bp-workers
  %bp-busy
  %bp-idle
  %bp-max-workers
  %bp-threads
  %bp-threads-set!
  %bp-car-mtx
  %bp-car-cv
  %bp-car-waiters
  %bp-car-woken
  %bp-woken
  %bp-busy-since
  %bp-wake-one-carrier!
  %bp-wake-all-carriers!
  %bp-carrier-park!
  %bp-run-job!
  %bp-worker-loop
  %sched-ensure-blocking-pool!
  %blocking-shutdown!
))

(##namespace ("gambit/fiber/io#"
  %io-c-create
  %io-c-destroy!
  %io-c-wake!
  %io-c-arm!
  %io-c-arm-edge!
  %io-c-disarm!
  %io-c-wait-driver-ffi!
  %io-c-driver-free?
  %io-c-try-acquire-driver!
  %io-c-abort-driver!
  %io-c-finish-driver!
  %io-c-poll-nowait!
  %io-c-ensure-fd-state!
  %io-c-set-armed!
  %io-c-set-waiter-bit!
  %io-c-clear-waiter-bit!
  %io-c-peek-gen-acq
  %io-c-get-gen-seq
  %io-string->c-u8
  %io-c-u8->string
  %io-c-tcp-listen
  %io-c-tcp-accept-nb
  %io-c-tcp-connect-nb
  %io-c-fd-so-error
  %io-c-fd-read-nb
  %io-c-fd-write-nb
  %io-c-fd-read-exact-nb
  %io-c-fd-write-all-nb
  %io-c-fd-read-gen-nb
  %io-c-fd-write-gen-nb
  %io-c-fd-read-exact-gen-nb
  %io-c-fd-write-all-gen-nb
  %io-c-fd-copy-nb!
  %io-c-fd-readv-nb
  %io-c-fd-writev-nb
  %io-c-fd-close!
  %io-c-fd-shutdown!
  %io-c-tcp-set-nodelay!
  %io-c-pipe
  %io-c-udp-bind
  %io-c-udp-send-to-nb
  %io-c-udp-send-to-gen-nb
  %io-c-udp-send-to-ip4-gen-nb
  %io-c-udp-recv-from-nb
  %io-c-udp-recv-from-gen-nb
  %io-c-ip-meta->string
  %io-c-udp-connect!
  %io-c-udp-send-nb
  %io-c-udp-send-gen-nb
  %io-c-udp-recv-nb
  %io-c-udp-recv-gen-nb
  %io-c-unix-listen
  %io-c-unix-accept-nb
  %io-c-unix-connect-nb
  %io-c-unlink!
  %io-c-u8-memchr
  %io-c-u8-memmove!
  %io-c-u8-slice->string
  %io-c-string-ascii-into-u8!
  %io-c-resolve-host-blocking
  %io-c-process-spawn
  %io-c-process-watch-open
  %io-c-process-watch-fired?
  %io-c-process-peek-exited
  %io-c-process-reap-nohang
  %io-c-process-kill!
  %IO-EVENT-BATCH
  %make-io-reactor
  %io-reactor?
  %ior-ptr-vec
  %ior-lock
  %ior-stripes
  %ior-fd-chunks
  %ior-poll-bufs
  %ior-rx-bufs
  %ior-peer-bufs
  %io-stripe-lock
  %io-find-slot-locked
  %io-get-slot-locked!
  %io-clear-slot-locked!
  %io-slot-has-waiters?
  %io-peek-gen-acq
  %io-prearm-fd-mask!
  %io-prearm-tcp-fd!
  %io-dispatch-fast-c!
  %io-dispatch-fd-event!
  %io-poll-ready!
  %io-park-and-poll-driver!
  %sched-ensure-io-reactor!
  %io-shutdown!
  %io-close-fd!
  %io-shutdown-fd!
  %io-set-nodelay-fd!
  %io-sel-register!
  %io-sel-unregister!
  %io-unlink-waiter!
  %io-park-cont!
  %io-park-timeout-cont!
  %io-park-edge-and-pop-c!
  %io-park-edge-cont!
  %io-park-edge-timeout-cont!
  %io-wait-fd-edge!
  %io-wait-fd!
  %io-stream-try-read-chunk!
  %io-stream-read!
  %io-stream-write!
  %io-stream-read-exact!
  %io-stream-write-all!
  %io-normalize-u8vecs
  %io-iov-advance
  %io-stream-readv!
  %io-stream-writev!
  %make-fiber-stream-reader
  %fstrr-fd
  %fstrr-sched
  %fstrr-fd-closed
  %fstrr-half-closed
  %fstrr-refs
  fiber-stream-reader
  %fstrr-try-read-chunk!
  %make-fiber-stream-writer
  %fstrw-fd
  %fstrw-sched
  %fstrw-fd-closed
  %fstrw-half-closed
  %fstrw-refs
  fiber-stream-writer
  %io-split-stream
  %make-fiber-fd-stream
  %ffds-fd
  %ffds-sched
  %ffds-closed
  fiber-fd-stream
  %ffds-try-read-chunk!
  %make-fiber-tcp-listener
  %ftcpl-fd
  %ftcpl-port
  %ftcpl-sched
  %ftcpl-closed
  fiber-tcp-listener
  %make-fiber-tcp-stream
  %ftcps-fd
  %ftcps-sched
  %ftcps-closed
  fiber-tcp-stream
  %ftcp-try-accept!
  %ftcp-try-read-chunk!
  %make-fiber-udp-socket
  %fudp-fd
  %fudp-port
  %fudp-sched
  %fudp-closed
  %fudp-peer-cache
  %fudp-resolve-peer-host!
  fiber-udp-socket
  %fudp-try-recv-packet!
  %make-fiber-unix-listener
  %funixl-fd
  %funixl-path
  %funixl-sched
  %funixl-closed
  fiber-unix-listener
  %funix-try-accept!
  %make-fiber-unix-stream
  %funixs-fd
  %funixs-sched
  %funixs-closed
  fiber-unix-stream
  %funix-try-read-chunk!
  %make-fiber-buf-reader
  %fbr-inner
  %fbr-buf
  %fbr-buf-set!
  %fbr-pos
  %fbr-pos-set!
  %fbr-end
  %fbr-end-set!
  %fbr-cap
  %fbr-cap-set!
  fiber-buf-reader
  %make-fiber-buf-writer
  %fbw-inner
  %fbw-buf
  %fbw-len
  %fbw-len-set!
  %fbw-cap
  fiber-buf-writer
  %io-any-read!
  %io-any-write!
  %io-any-write-all!
  %io-any-shutdown-write!
  %io-rem-timeout
  %BUF-TO-TAG
  %io-raw-fd-info
  %io-raw-closed?
  %io-raw-src-read!
  %io-raw-dst-write-all!
  %io-fd-copy-fused!
  %fbr-read-delim!
  %io-parse-dns-records
  %make-fiber-process
  %fproc-pid
  %fproc-stdin
  %fproc-stdout
  %fproc-stderr
  %fproc-lock
  %fproc-state
  %fproc-wait-task
  fiber-process
  %io-pack-argv
  %io-resolve-signal
))

(##namespace ("gambit/fiber/scheduler#"
  %detached-fiber-abort!
  %detached-err-handler
  %worker-try-steal
  %worker-poll-task
  %sched-switch-next!
  %worker-finish-nursery-and-next-c!
  %FK-TYPE-PROTO
  %worker-run-nursery-loop
  %worker-run-task
  %sched-any-work-visible?
  %ep-wake-all!
  %ep-wait!
  %sched-check-quiescent-or-exit!
  %worker-dispatch
  %worker-loop
  %create-scheduler
  %start-scheduler-threads
  %make-fiber-runtime
  %frt-sched
  %frt-threads
  %frt-threads-set!
  %frt-gate
  %make-fiber-runtime-join-handle
  %frh-sched
  %frh-state
  %frh-val
  %frh-val-set!
  %frt-spawn!
  fiber-runtime
  fiber-runtime-join-handle
))

;;;----------------------------------------------------------------------------
;;; Inline Control-State, Guard-Frame & Escaping-EH Fast-Path Macros
;;; (Slot indices match `(srfi 226)` `%tc-state`: 1=mc, 2=marks, 3=barriers,
;;;  4=handlers, 5=rewind-escape, 10=eh-tramp-proc.)

(##define-macro (%tc-mc-fast st)
  `(##unchecked-structure-ref ,st 1 #f #f))

(##define-macro (%tc-mc-set-fast! st val)
  `(##unchecked-structure-set! ,st ,val 1 #f #f))

(##define-macro (%tc-marks-fast st)
  `(##unchecked-structure-ref ,st 2 #f #f))

(##define-macro (%tc-marks-set-fast! st val)
  `(##unchecked-structure-set! ,st ,val 2 #f #f))

(##define-macro (%tc-barriers-fast st)
  `(##unchecked-structure-ref ,st 3 #f #f))

(##define-macro (%tc-handlers-fast st)
  `(##unchecked-structure-ref ,st 4 #f #f))

(##define-macro (%tc-handlers-set-fast! st val)
  `(##unchecked-structure-set! ,st ,val 4 #f #f))

(##define-macro (%tc-rewind-escape-set-fast! st val)
  `(##unchecked-structure-set! ,st ,val 5 #f #f))

(##define-macro (%tc-rewind-frame-set-fast! st val)
  `(##unchecked-structure-set! ,st ,val 6 #f #f))

(##define-macro (%tc-eh-outer-denv-set-fast! st val)
  `(##unchecked-structure-set! ,st ,val 7 #f #f))

(##define-macro (%tc-eh-outer-proc-set-fast! st val)
  `(##unchecked-structure-set! ,st ,val 8 #f #f))

(##define-macro (%tc-eh-tramp-denv-set-fast! st val)
  `(##unchecked-structure-set! ,st ,val 9 #f #f))

(##define-macro (%tc-eh-tramp-proc-fast st)
  `(##unchecked-structure-ref ,st 10 #f #f))

(##define-macro (%tc-eh-tramp-proc-set-fast! st val)
  `(##unchecked-structure-set! ,st ,val 10 #f #f))

(##define-macro (%tc-pctx-eh-set-fast! st val)
  `(##unchecked-structure-set! ,st ,val 11 #f #f))

(##define-macro (%tc-pctx-dw-set-fast! st val)
  `(##unchecked-structure-set! ,st ,val 12 #f #f))

(##define-macro (%pf-kind-fast f)
  `(##unchecked-structure-ref ,f 1 #f #f))

(##define-macro (%fmtx-lock-fast! mtx-expr)
  `(let ((__m ,mtx-expr))
     (if (not (macro-if-c-compiled
               (##c-code
                "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
                 ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
                 ___RESULT = (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(1), 1) == ___FIX(0))
                             ? ___TRU : ___FAL;"
                __m)
               (%fmtx-try-lock-c! __m)))
         (fiber-mutex-lock! __m))))

(##define-macro (%fmtx-unlock-fast! mtx-expr)
  `(let ((__m ,mtx-expr))
     (if (not (macro-if-c-compiled
               (##c-code
                "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
                 ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
                 ___RESULT = (___atomic_word_cas(___st_p, ___FIX(1), ___FIX(0), 2) == ___FIX(1))
                             ? ___TRU : ___FAL;"
                __m)
               (fx= (%fmtx-unlock-fast-c! __m) 0)))
         (%fmtx-unlock-checked! __m))))

(##define-macro (%make-unwind-guard-frame-fast tc hook)
  `(##structure %mc-frame-type
                'unwind-guard
                #f
                #t
                #f
                (%tc-marks-fast ,tc)
                (%tc-barriers-fast ,tc)
                (%tc-handlers-fast ,tc)
                #f
                ,hook))

(##define-macro (%mc-pop-guard-fast! gf-expr)
  `(let ((__gf ,gf-expr)
         (__tc (%get-tc)))
     (if __tc
         (let ((__mc (%tc-mc-fast __tc)))
           (if (and (##pair? __mc) (##eq? (##car __mc) __gf))
               (%tc-mc-set-fast! __tc (##cdr __mc))
               (%mc-pop-guard! __gf))))))

(##define-macro (%fiber-eh-trampoline-fast? tc-expr proc-expr)
  `(let ((__tc ,tc-expr)
         (__p ,proc-expr))
     (or (and __tc (##eq? __p (%tc-eh-tramp-proc-fast __tc)))
         (and (##closure? __p)
              (##eq? (##closure-code __p) %mc-eh-trampoline-code)))))

(##define-macro (%fiber-eh-trampoline-prev-fast proc-expr)
  `(##car (##closure-ref ,proc-expr 1)))

(##define-macro (%fiber-escaping-eh-fast? proc-expr)
  `(let ((__p ,proc-expr))
     (or (and (##closure? __p)
              (let ((__c (##closure-code __p)))
                (or (and %gambit-catcher-eh-code (##eq? __c %gambit-catcher-eh-code))
                    (##eq? __c %fiber-finally-eh0-code)
                    (##eq? __c %fiber-finally-eh1-code)
                    (##eq? __c %mc-escaping-cleanup-eh-code)
                    (##eq? __c %fiber-finally-eh0-gf-code)
                    (##eq? __c %fiber-finally-eh1-gf-code)
                    (##eq? __c %nursery-cleanup-eh-code)
                    (##eq? __c %nursery-child-eh-code))))
         (##eq? __p %detached-err-handler))))

;;;============================================================================
