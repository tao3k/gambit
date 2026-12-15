;;;============================================================================

;;; File: "_internal-io#.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Internal Namespaces: Async I/O, Scheduler, & C23 Atomics Prelude

(##namespace ("gambit/fiber/io#"
  %io-c-create
  %io-c-destroy!
  %io-c-wake!
  %io-c-arm!
  %io-c-arm-edge!
  %io-c-arm-connect-einprogress!
  %io-c-disarm!
  %io-c-wait-driver-ffi!
  %io-c-driver-free?
  %io-c-io-status
  %io-c-uncovered-count
  %io-c-ensure-covered!
  %io-c-try-acquire-driver!
  %io-c-acquire-or-poll-driver!
  %io-c-abort-driver!
  %io-c-finish-driver!
  %io-c-poll-nowait!
  %io-c-ensure-fd-state!
  %io-c-fd-trylock!
  %io-c-fd-unlock!
  %io-c-set-armed!
  %io-c-set-waiter-bit!
  %io-c-clear-waiter-bit!
  %io-c-publish-waiter-and-gen!
  %io-c-peek-gen-acq
  %io-c-get-gen-seq
  %io-string->c-u8
  %io-c-u8->string
  %io-c-tcp-listen
  %io-c-tcp-accept-nb
  %io-c-tcp-connect-nb
  %io-c-fd-so-error
  %io-c-fd-connect-status
  %io-c-fd-read-nb
  %io-c-fd-write-nb
  %io-c-fd-read-exact-nb
  %io-c-fd-write-all-nb
  %io-c-fd-read-gen-nb
  %io-c-fd-write-gen-nb
  %io-c-fd-read-exact-gen-nb
  %io-c-fd-write-all-gen-nb
  %io-c-fd-copy-nb!
  %io-c-fd-bidir-step-ctx!
  %io-c-fd-readv-nb
  %io-c-fd-writev-nb
  %io-c-fd-close!
  %io-c-fd-shutdown!
  %io-c-tcp-set-nodelay!
  %io-c-pipe
  %io-c-udp-bind
  %io-c-udp-send-to-nb
  %io-c-udp-send-to-ip4-nb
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
  %fbr-line-slice->string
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
  %io-fd-lock!
  %io-fd-unlock!
  %io-find-slot-locked
  %io-get-slot-locked!
  %io-clear-slot-locked!
  %io-slot-has-waiters?
  %io-peek-gen-acq
  %io-prearm-fd-mask!
  %io-prearm-tcp-fd!
  %io-prearm-tcp-fd-gen!
  %io-driver-dispatch-fast-c!
  %io-driver-finish-batch!
  %io-dispatch-batch-fast-c!
  %io-dispatch-batch!
  %io-dispatch-fd-event!
  %io-sched-empty-harvest-c!
  %io-sched-finish-harvest!
  %io-sel-precheck-2fd-c
  %io-sel-precheck-2fd-info-c
  %io-sel-reg-2fd-c!
  %io-sel-reg-2fd-info-c!
  %io-sel-unreg-2fd-c!
  %io-sel-unreg-2fd-info-c!
  %io-poll-ready!
  %io-park-and-poll-driver!
  %sched-ensure-io-reactor!
  %io-shutdown!
  %io-close-fd!
  %io-shutdown-fd!
  %io-set-nodelay-fd!
  %io-sel-register!
  %io-sel-unregister!
  %io-list-remove!
  %io-unlink-waiter!
  %io-park-cont!
  %io-park-timeout-cont!
  %io-park-edge-and-pop-c!
  %io-park-edge-cont!
  %io-park-edge-timeout-cont!
  %io-park-connect-on-sched!
  %io-park-connect-cont!
  %io-wait-connect-write!
  %io-wait-fd-edge!
  %io-wait-2fd-fallback-on-sched!
  %io-wait-2fd-edge-info!
  %io-wait-2fd-edge!
  %io-wait-fd!
  %io-stream-try-read-chunk!
  %io-select-tcp4-poll-c!
  %io-select-tcp4-poll-ctx-c!
  %io-sel-reg-tcp4-ctx-c!
  %io-sel-unreg-tcp4-ctx-c!
  %ftcp-read-exact-0-slow!
  %ftcp-write-all-0-slow!
  %io-stream-read-notimeout-slow!
  %io-stream-read-timed!
  %io-stream-read!
  %io-stream-write-notimeout-slow!
  %io-stream-write-timed!
  %io-stream-write!
  %io-stream-read-exact-notimeout-slow!
  %io-stream-read-exact-timed!
  %io-stream-read-exact!
  %io-stream-write-all-notimeout-slow!
  %io-stream-write-all-timed!
  %io-stream-write-all!
  %io-normalize-u8vecs
  %io-iov-advance
  %io-stream-readv-notimeout!
  %io-stream-readv-timed!
  %io-stream-readv!
  %io-stream-writev-notimeout!
  %io-stream-writev-timed!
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
  %fudp-send-to-0-notimeout!
  %fudp-send-to-slow!
  %fudp-send-0-notimeout!
  %fudp-send-slow!
  %fudp-recv-0-notimeout!
  %fudp-recv-slow!
  %fudp-recv-from-0-notimeout!
  %fudp-recv-from-slow!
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
  %fbr-fd
  %fbr-sched
  %fbr-fdc
  %fbr-hc
  fiber-buf-reader
  %make-fiber-buf-writer
  %fbw-inner
  %fbw-buf
  %fbw-len
  %fbw-len-set!
  %fbw-cap
  %fbw-fd
  %fbw-sched
  %fbw-fdc
  %fbw-hc
  fiber-buf-writer
  %fbr-read-line-fast-c!
  %fbw-flush-fast-c!
  %fbw-flush-notimeout!
  %fbw-flush-slow!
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
  %io-fd-copy-loop!
  %io-fd-copy-fused!
  %io-fd-bidir-wait1!
  %io-fd-bidir-err!
  %io-fd-bidir-loop!
  %io-fd-bidir-fused!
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
  %sched-caller0-done?
  %sched-check-quiescent-or-exit!
  %worker-dispatch
  %worker-loop
  %create-scheduler
  %start-scheduler-threads
  %start-persistent-threads
  %frt-block-on-borrowed!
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

(##define-macro (%tc-mc-tail-fast st)
  `(##unchecked-structure-ref ,st 1 #f #f))

(##define-macro (%tc-win-sp-fast st)
  `(##unchecked-structure-ref ,st 14 #f #f))

(##define-macro (%tc-mc-fast st)
  (let ((s (##gensym)))
    `(let ((,s ,st))
       (if (##fx> (%tc-win-sp-fast ,s) 0)
           (srfi/226#%tc-freeze-window! ,s)
           (%tc-mc-tail-fast ,s)))))

(##define-macro (%tc-mc-set-fast! st val)
  (let ((s (##gensym)) (v (##gensym)))
    `(let ((,s ,st) (,v ,val))
       (if (##fx> (%tc-win-sp-fast ,s) 0)
           (srfi/226#%tc-clear-window! ,s))
       (##unchecked-structure-set! ,s ,v 1 #f #f))))

(##define-macro (%tc-mark-sp-fast st)
  `(##unchecked-structure-ref ,st 17 #f #f))

(##define-macro (%tc-marks-fast st)
  (let ((s (##gensym)))
    `(let ((,s ,st))
       (if (##fx> (%tc-mark-sp-fast ,s) 0)
           (srfi/226#%tc-freeze-marks! ,s)
           (##unchecked-structure-ref ,s 2 #f #f)))))

(##define-macro (%tc-marks-set-fast! st val)
  (let ((s (##gensym)) (v (##gensym)))
    `(let ((,s ,st) (,v ,val))
       (if (##fx> (%tc-mark-sp-fast ,s) 0)
           (srfi/226#%tc-clear-marks! ,s))
       (##unchecked-structure-set! ,s ,v 2 #f #f))))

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
