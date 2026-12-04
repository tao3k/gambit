;;;============================================================================

;;; File: "ffi-driver.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; C FFI Bindings for kqueue/epoll/poll Reactor Driver & FD Slab

;;; Low-Level C FFI Wrappers for Cooperative I/O Driver, FD Slab & POSIX Syscalls

(define (%io-c-create parker-vec num-workers)
  (macro-if-c-compiled
   (let ((v (make-u64vector 1 0)))
     (##c-code
      "fiber_os_parker_t *___p = (___ARG2 == ___FAL) ? NULL :
         (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG2, ___tU64VECTOR)))[0];
       fiber_io_reactor_t *___r = fiber_io_reactor_create(___p, ___INT(___ARG3));
       (___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0] = (___U64)(uintptr_t)___r;
       ___RESULT = ___r ? ___TRU : ___FAL;"
      v parker-vec num-workers)
     (if (= (u64vector-ref v 0) 0)
         (error "fiber async I/O: failed to initialize OS reactor")
         v))
   #f))

(define (%io-c-destroy! ptr-vec)
  (macro-if-c-compiled
   (if ptr-vec
       (##c-code
        "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
         (___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0] = 0;
         fiber_io_reactor_destroy(___r);
         ___RESULT = ___VOID;"
        ptr-vec))
   #!void))

(define (%io-c-wake! ptr-vec)
  (macro-if-c-compiled
   (if ptr-vec
       (##c-code
        "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
         fiber_io_reactor_wake(___r);
         ___RESULT = ___VOID;"
        ptr-vec))
   #!void))

(define (%io-c-arm! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___rc = fiber_io_reactor_arm(___r, ___INT(___ARG2), ___INT(___ARG3));
     ___RESULT = ___FIX(___rc);"
    ptr-vec fd mask)
   0))

(define (%io-c-arm-edge! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___rc = fiber_io_reactor_arm_edge(___r, ___INT(___ARG2), ___INT(___ARG3));
     ___RESULT = ___FIX(___rc);"
    ptr-vec fd mask)
   0))

(define (%io-c-arm-connect-einprogress! ptr-vec fd)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___rc = fiber_io_reactor_arm_connect_einprogress(___r, ___INT(___ARG2));
     ___RESULT = ___FIX(___rc);"
    ptr-vec fd)
   3))

(define (%io-c-disarm! ptr-vec fd)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_reactor_disarm(___r, ___INT(___ARG2));
     ___RESULT = ___VOID;"
    ptr-vec fd)
   #!void))

;; Sharded blocking wait FFI (releases Gambit VM processor during kevent/epoll_wait)
(define %io-c-wait-driver-ffi!
  (macro-if-c-compiled
   (c-lambda (unsigned-int64 int unsigned-int32) int
     "fiber_io_reactor_t *r = (fiber_io_reactor_t *)(uintptr_t)___arg1;
      int shard_idx = ___arg2;
      uint32_t timeout_us = ___arg3;
      int nev = 0;
      if (r) {
        ___BEGIN_BLOCKING_FFI;
        nev = fiber_io_reactor_wait_owned(r, shard_idx, timeout_us);
        ___END_BLOCKING_FFI;
      }
      ___return(nev);")
   (lambda (addr shard-idx timeout-us) (thread-yield!) 0)))

(define (%io-c-driver-free? ptr-vec wid)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     if (!___r) {
       ___RESULT = ___FAL;
     } else {
       int ___ns = ___r->num_shards;
       int ___si = (___ns <= 1) ? 0 : (int)((unsigned int)___INT(___ARG2) % (unsigned int)___ns);
       ___RESULT = (__atomic_load_n(&___r->shards[___si].armed_count, __ATOMIC_RELAXED) > 0 &&
                    __atomic_load_n(&___r->shards[___si].driver_sleeping, __ATOMIC_RELAXED) == 0u &&
                    __atomic_load_n(&___r->shards[___si].nowait_locked, __ATOMIC_RELAXED) == 0u) ? ___TRU : ___FAL;
     }"
    ptr-vec wid)
   #f))

;; Returns 0 if no shard has armed FDs, 1 if every armed shard already has an
;; active driver, or 2 if at least one armed shard has no active driver.
(define (%io-c-io-status ptr-vec)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     if (!___r) {
       ___RESULT = ___FIX(0);
     } else {
       int ___any_armed = 0;
       int ___any_uncovered = 0;
       for (int ___i = 0; ___i < ___r->num_shards; ___i++) {
         if (__atomic_load_n(&___r->shards[___i].armed_count, __ATOMIC_SEQ_CST) > 0) {
           ___any_armed = 1;
           if (__atomic_load_n(&___r->shards[___i].driver_locked, __ATOMIC_SEQ_CST) == 0u) {
             ___any_uncovered = 1;
           }
         }
       }
       ___RESULT = ___FIX(___any_armed ? (___any_uncovered ? 2 : 1) : 0);
     }"
    ptr-vec)
   0))

(define (%io-c-uncovered-count ptr-vec)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     ___RESULT = ___FIX(fiber_io_reactor_uncovered_count(___r));"
    ptr-vec)
   0))

(define (%io-c-try-acquire-driver! ptr-vec wid)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     ___RESULT = ___FIX(fiber_io_reactor_try_acquire_shard(___r, ___INT(___ARG2)));"
    ptr-vec wid)
   -1))

(define (%io-c-acquire-or-poll-driver! ptr-vec wid buf allow-spin? gp-atom cd-atom)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     ___S32 *___b = ___CAST(___S32*, ___BODY_AS(___ARG3, ___tS32VECTOR));
     ___VOLATILE ___WORD *___gp = (___ARG5 != ___FAL) ? ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG5, ___tVECTOR)) : NULL;
     ___VOLATILE ___WORD *___cd = (___ARG6 != ___FAL) ? ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG6, ___tVECTOR)) : NULL;
     ___RESULT = ___FIX(fiber_io_reactor_acquire_or_poll(
       ___r, ___INT(___ARG2), ___b, ___b + FIBER_IO_EVENT_BATCH, FIBER_IO_EVENT_BATCH,
       (___ARG4 != ___FAL) ? 1 : 0, ___gp, ___cd));"
    ptr-vec wid buf allow-spin? gp-atom cd-atom)
   0))

(define (%io-c-abort-driver! ptr-vec shard-idx)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___si = ___INT(___ARG2);
     if (___r && ___si >= 0 && ___si < ___r->num_shards) {
       __atomic_store_n(&___r->shards[___si].driver_sleeping, 0u, __ATOMIC_RELAXED);
       __atomic_store_n(&___r->shards[___si].driver_locked, 0u, __ATOMIC_SEQ_CST);
     }
     ___RESULT = ___VOID;"
    ptr-vec shard-idx)
   #!void))

(define (%io-c-finish-driver! ptr-vec shard-idx buf nev)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___si = ___INT(___ARG2);
     ___S32 *___b = ___CAST(___S32*, ___BODY_AS(___ARG3, ___tS32VECTOR));
     int ___n = ___INT(___ARG4);
     if (___r && ___si >= 0 && ___si < ___r->num_shards) {
       fiber_io_shard_t *___sh = &___r->shards[___si];
       for (int ___i = 0; ___i < ___n; ___i++) {
         ___b[___i] = ___sh->wait_fds[___i];
         ___b[___i + FIBER_IO_EVENT_BATCH] = ___sh->wait_masks[___i];
       }
       __atomic_store_n(&___sh->driver_sleeping, 0u, __ATOMIC_RELAXED);
       __atomic_store_n(&___sh->driver_locked, 0u, __ATOMIC_SEQ_CST);
     }
     ___RESULT = ___VOID;"
    ptr-vec shard-idx buf nev)
   #!void))

;; Sharded cooperative in-band non-blocking kevent(0)/epoll_wait(0) into caller-private
;; s32vector(2*BATCH): [0..B-1]=fds, [B..2B-1]=masks.
(define (%io-c-poll-nowait! ptr-vec wid scan-all? buf)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     ___S32 *___b = ___CAST(___S32*, ___BODY_AS(___ARG4, ___tS32VECTOR));
     ___RESULT = ___FIX(fiber_io_reactor_poll_nowait(___r, ___INT(___ARG2), (___ARG3 != ___FAL) ? 1 : 0, ___b, ___b + FIBER_IO_EVENT_BATCH, FIBER_IO_EVENT_BATCH));"
    ptr-vec wid scan-all? buf)
   0))

;; Dynamic C-side per-fd slab helpers (single source of truth for r_gen/w_gen/has_waiter/armed
;; across arbitrary OS FDs via lazy 1024-entry chunks).
(define (%io-c-ensure-fd-state! ptr-vec fd)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     (void)fiber_io_fd_state_get(___r, ___INT(___ARG2), 1);
     ___RESULT = ___VOID;"
    ptr-vec fd)
   #!void))

(define (%io-c-fd-trylock! ptr-vec fd)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 1);
     ___RESULT = fiber_io_fd_trylock(___st) ? ___TRU : ___FAL;"
    ptr-vec fd)
   #f))

(define (%io-c-fd-unlock! ptr-vec fd)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 0);
     fiber_io_fd_unlock(___st);
     ___RESULT = ___VOID;"
    ptr-vec fd)
   #!void))

(define (%io-c-set-armed! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 1);
     if (___st) __atomic_store_n(&___st->armed, (uint8_t)___INT(___ARG3), __ATOMIC_SEQ_CST);
     ___RESULT = ___VOID;"
    ptr-vec fd mask)
   #!void))

(define (%io-c-set-waiter-bit! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 1);
     if (___st) fiber_io_st_set_waiter(___st, ___INT(___ARG3));
     ___RESULT = ___VOID;"
    ptr-vec fd mask)
   #!void))

(define (%io-c-clear-waiter-bit! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 0);
     if (___st) fiber_io_st_clear_waiter(___st, ___INT(___ARG3));
     ___RESULT = ___VOID;"
    ptr-vec fd mask)
   #!void))

(define (%io-c-publish-waiter-and-gen! ptr-vec fd write?)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 1);
     ___RESULT = ___FIX(___st ? fiber_io_st_publish_waiter_and_gen(___st, ___ARG3 != ___FAL) : 0);"
    ptr-vec fd write?)
   0))

(define (%io-c-peek-gen-acq ptr-vec fd write?)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 0);
     int ___w = (___ARG3 != ___FAL);
     if (!___st || ((__atomic_load_n(&___st->armed, __ATOMIC_ACQUIRE) & (___w ? 2 : 1)) == 0)) {
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(fiber_io_st_gen_acq(___st, ___w));
     }"
    ptr-vec fd write?)
   -1))

(define (%io-c-get-gen-seq ptr-vec fd write?)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 0);
     int ___w = (___ARG3 != ___FAL);
     if (!___st) {
       ___RESULT = ___FIX(0);
     } else {
       ___RESULT = ___FIX(fiber_io_st_gen_seq(___st, ___w));
     }"
    ptr-vec fd write?)
   0))

(define (%io-string->c-u8 str)
  (let* ((len (string-length str))
         (u8 (make-u8vector (fx+ len 1) 0)))
    (let lp ((i 0))
      (if (fx< i len)
          (begin
            (u8vector-set! u8 i (char->integer (string-ref str i)))
            (lp (fx+ i 1)))))
    u8))

(define (%io-c-u8->string u8 len)
  (let ((s (make-string len)))
    (let lp ((i 0))
      (if (fx< i len)
          (begin
            (string-set! s i (integer->char (u8vector-ref u8 i)))
            (lp (fx+ i 1)))))
    s))

;;;============================================================================
