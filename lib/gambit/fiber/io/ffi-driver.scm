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

;; Sharded blocking wait FFI (releases Gambit VM processor during kevent/epoll_wait
;; and releases driver_locked BEFORE ___END_BLOCKING_FFI using private worker_evs).
(define %io-c-wait-driver-ffi!
  (macro-if-c-compiled
   (c-lambda (unsigned-int64 int int unsigned-int32) int
     "fiber_io_reactor_t *r = (fiber_io_reactor_t *)(uintptr_t)___arg1;
      int shard_idx = ___arg2;
      int wid = ___arg3;
      uint32_t timeout_us = ___arg4;
      int nev = 0;
      if (r) {
        ___BEGIN_BLOCKING_FFI;
        nev = fiber_io_reactor_wait_owned(r, shard_idx, wid, timeout_us);
        ___END_BLOCKING_FFI;
      }
      ___return(nev);")
   (lambda (addr shard-idx wid timeout-us) (thread-yield!) 0)))

(define (%io-c-driver-free? ptr-vec wid ticks)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___half = ((___INT(___ARG3) & 31) != 31);
     int ___has_free = 0, ___armed_tot = 0;
     if (___r) {
       int ___ns = ___r->num_shards;
       for (int ___si = 0; ___si < ___ns; ___si++) {
         ___armed_tot += __atomic_load_n(&___r->shards[___si].armed_count, __ATOMIC_RELAXED);
         if (!___has_free &&
             __atomic_load_n(&___r->shards[___si].waiters_count, __ATOMIC_RELAXED) > 0 &&
             __atomic_load_n(&___r->shards[___si].driver_locked, __ATOMIC_RELAXED) == 0u &&
             __atomic_load_n(&___r->shards[___si].nowait_locked, __ATOMIC_RELAXED) == 0u) {
           ___has_free = 1;
           if (!___half) break;
         }
       }
     }
     ___RESULT = (___has_free && (!___half || ___armed_tot >= FIBER_IO_HIGH_FANOUT_FDS)) ? ___TRU : ___FAL;"
    ptr-vec wid ticks)
   #f))

(define (%io-c-ensure-covered! ptr-vec)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_ensure_all_shards_covered(___r);
     ___RESULT = ___VOID;"
    ptr-vec)
   #!void))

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

(define (%io-c-acquire-or-poll-driver! ptr-vec wid buf target-shard gp-atom cd-atom)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     ___S32 *___b = ___CAST(___S32*, ___BODY_AS(___ARG3, ___tS32VECTOR));
     ___VOLATILE ___WORD *___gp = (___ARG5 != ___FAL) ? ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG5, ___tVECTOR)) : NULL;
     ___VOLATILE ___WORD *___cd = (___ARG6 != ___FAL) ? ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG6, ___tVECTOR)) : NULL;
     ___RESULT = ___FIX(fiber_io_reactor_acquire_or_poll(
       ___r, ___INT(___ARG2), ___b, ___b + FIBER_IO_EVENT_BATCH, FIBER_IO_EVENT_BATCH,
       ___FIXNUMP(___ARG4) ? (int)___INT(___ARG4) : -1, ___gp, ___cd));"
    ptr-vec wid buf target-shard gp-atom cd-atom)
   0))

(define (%io-c-abort-driver! ptr-vec shard-idx)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___si = ___INT(___ARG2);
     if (___r && ___si >= 0 && ___si < ___r->num_shards) {
       fiber_io_driver_clear_sleeping(___r, &___r->shards[___si]);
       __atomic_store_n(&___r->shards[___si].driver_locked, 0u, __ATOMIC_SEQ_CST);
       if (__atomic_load_n(&___r->stop, __ATOMIC_ACQUIRE) == 0) {
         fiber_io_ensure_shard_covered(___r, &___r->shards[___si]);
       }
     }
     ___RESULT = ___VOID;"
    ptr-vec shard-idx)
   #!void))

(define (%io-c-finish-driver! ptr-vec wid buf nev)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___wid = ___INT(___ARG2);
     ___S32 *___b = ___CAST(___S32*, ___BODY_AS(___ARG3, ___tS32VECTOR));
     int ___n = ___INT(___ARG4);
     if (___r && ___r->worker_evs && ___wid >= 0 && ___wid < ___r->num_workers && ___n > 0) {
       int32_t *___wbuf = ___r->worker_evs + ((size_t)___wid * (2u * FIBER_IO_EVENT_BATCH));
       memcpy(___b, ___wbuf, (size_t)___n * sizeof(int32_t));
       memcpy(___b + FIBER_IO_EVENT_BATCH, ___wbuf + FIBER_IO_EVENT_BATCH, (size_t)___n * sizeof(int32_t));
     }
     ___RESULT = ___VOID;"
    ptr-vec wid buf nev)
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

;; Lock-free 2-FD select registration/unregistration into slot[8]/slot[9] with rollback.
(macro-if-c-compiled
 (c-declare "
static int fiber_io_sel_reg_2fd(___processor_state ___ps, ___SCMOBJ ___ior, ___SCMOBJ ___entry,
                                ___WORD ___fd1, int ___w1, ___WORD ___s1, ___SCMOBJ ___cl1,
                                ___WORD ___fd2, int ___w2, ___WORD ___s2, ___SCMOBJ ___cl2) {
  ___WORD *___ior_f = ___BODY_AS(___ior, ___tSTRUCTURE);
  ___WORD *___chunks = ___BODY_AS(___ior_f[4], ___tVECTOR);
  fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ior_f[1], ___tU64VECTOR)))[0];
  ___WORD ___fds[2] = {___fd1, ___fd2}, ___seens[2] = {___s1, ___s2};
  int ___ws[2] = {___w1, ___w2};
  ___SCMOBJ ___cls[2] = {___cl1, ___cl2}, ___rslots[2] = {___FAL, ___FAL};
  int ___ridxs[2] = {0, 0}, ___reg_cnt = 0, ___rc = 1;
  uint32_t ___smask = 0u;
  for (int ___i = 0; ___i < 2; ___i++) {
    ___WORD ___fd = ___fds[___i], ___seen = ___seens[___i];
    int ___wr = ___ws[___i];
    uint8_t ___mask = ___wr ? 2u : 1u;
    ___SCMOBJ ___cl = ___cls[___i];
    if (___fd < 0 || (___fd >> 10) >= 1024 || ___seen < 0) { ___rc = -1; break; }
    if (___cl != ___FAL && ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___cl, ___tVECTOR)), 1)) != 0) { ___rc = 0; break; }
    fiber_io_fd_state_t *___st = ___r ? fiber_io_fd_state_get(___r, (int)___fd, 0) : NULL;
    if (!___st || ((__atomic_load_n(&___st->armed, __ATOMIC_ACQUIRE) & ___mask) == 0u)) { ___rc = -1; break; }
    if ((___WORD)fiber_io_st_gen_acq(___st, ___wr) != ___seen) { ___rc = 0; break; }
    ___SCMOBJ ___chunk = ___gc_atomic_slot_load(___chunks + (___fd >> 10), 1);
    ___SCMOBJ ___slot = (___chunk != ___FAL) ? ___gc_atomic_slot_load(___BODY_AS(___chunk, ___tVECTOR) + (___fd & 1023), 1) : ___FAL;
    if (___slot == ___FAL) { ___rc = -1; break; }
    ___WORD *___sl = ___BODY_AS(___slot, ___tVECTOR);
    int ___idx = ___wr ? 9 : 8;
    if (___gc_atomic_slot_load(&___sl[___idx], 0) != ___FAL ||
        ___gc_atomic_slot_cas(___ps, ___slot, &___sl[___idx], ___FAL, ___entry, 4,
                              ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val)) != ___FAL) { ___rc = -1; break; }
    int ___g = fiber_io_st_publish_waiter_and_gen(___st, ___wr);
    int ___cl2 = (___cl != ___FAL && ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___cl, ___tVECTOR)), 4)) != 0);
    uint8_t ___arm = __atomic_load_n(&___st->armed, __ATOMIC_SEQ_CST);
    if ((___WORD)___g != ___seen || ___cl2 || (___arm & ___mask) == 0u) {
      if (___gc_atomic_slot_cas(___ps, ___slot, &___sl[___idx], ___entry, ___FAL, 4,
                                ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val)) == ___entry &&
          ___gc_atomic_slot_load(&___sl[___wr ? 7 : 6], 1) == ___FAL) {
        fiber_io_st_clear_waiter(___st, ___mask);
      }
      ___rc = (___cl2 || (___WORD)___g != ___seen) ? 0 : -1;
      break;
    }
    ___rslots[___reg_cnt] = ___slot;
    ___ridxs[___reg_cnt] = ___idx;
    ___reg_cnt++;
    if (___r) ___smask |= (1u << (unsigned int)fiber_io_fd_shard(___r, (int)___fd));
  }
  if (___rc == 1) {
    ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___CAR(___entry), ___tVECTOR));
    if (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(1), 4) != ___FIX(0)) {
      ___rc = 0;
    } else if (___r) {
      for (int ___s = 0; ___s < ___r->num_shards; ___s++) {
        if ((___smask & (1u << (unsigned int)___s)) != 0u &&
            ___EXPECT_FALSE(__atomic_load_n(&___r->shards[___s].driver_locked, __ATOMIC_SEQ_CST) == 0u)) {
          fiber_io_ensure_shard_covered(___r, &___r->shards[___s]);
        }
      }
    }
  }
  if (___rc != 1) {
    if (___reg_cnt > 0) {
      ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___CAR(___entry), ___tVECTOR));
      ___atomic_word_store(___st_p, ___FIX(3), 4);
      for (int ___j = 0; ___j < ___reg_cnt; ___j++) {
        ___SCMOBJ ___slot = ___rslots[___j];
        ___WORD *___sl = ___BODY_AS(___slot, ___tVECTOR);
        if (___gc_atomic_slot_cas(___ps, ___slot, &___sl[___ridxs[___j]], ___entry, ___FAL, 4,
                                  ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val)) != ___entry) {
          ___rc = 0;
        }
      }
      if (___rc == -1) ___atomic_word_store(___st_p, ___FIX(0), 4);
    }
  }
  return ___rc;
}

static void fiber_io_sel_unreg_2fd(___processor_state ___ps, ___SCMOBJ ___ior, ___SCMOBJ ___entry,
                                   ___WORD ___fd1, int ___w1, ___WORD ___fd2, int ___w2) {
  ___WORD *___ior_f = ___BODY_AS(___ior, ___tSTRUCTURE);
  ___WORD *___chunks = ___BODY_AS(___ior_f[4], ___tVECTOR);
  ___WORD ___fds[2] = {___fd1, ___fd2};
  int ___ws[2] = {___w1, ___w2};
  for (int ___i = 0; ___i < 2; ___i++) {
    ___WORD ___fd = ___fds[___i];
    if (___fd < 0 || (___fd >> 10) >= 1024) continue;
    ___SCMOBJ ___chunk = ___gc_atomic_slot_load(___chunks + (___fd >> 10), 1);
    ___SCMOBJ ___slot = (___chunk != ___FAL) ? ___gc_atomic_slot_load(___BODY_AS(___chunk, ___tVECTOR) + (___fd & 1023), 1) : ___FAL;
    if (___slot == ___FAL) continue;
    ___WORD *___sl = ___BODY_AS(___slot, ___tVECTOR);
    int ___idx = ___ws[___i] ? 9 : 8;
    if (___gc_atomic_slot_load(&___sl[___idx], 1) == ___entry) {
      (void)___gc_atomic_slot_cas(___ps, ___slot, &___sl[___idx], ___entry, ___FAL, 4,
                                  ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
    }
  }
}
")
 (begin))

(define (%io-sel-precheck-2fd-c ior fd1 w1 s1 cl1 fd2 w2 s2 cl2)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ior_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ior_f[1], ___tU64VECTOR)))[0];
     ___WORD ___fds[2] = {___INT(___ARG2), ___INT(___ARG6)};
     int ___ws[2] = {(___ARG3 != ___FAL), (___ARG7 != ___FAL)};
     ___WORD ___seens[2] = {___INT(___ARG4), ___INT(___ARG8)};
     ___SCMOBJ ___cls[2] = {___ARG5, ___ARG9};
     ___SCMOBJ ___ready = ___FAL;
     for (int ___i = 0; ___i < 2; ___i++) {
       if (___cls[___i] != ___FAL &&
           ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___cls[___i], ___tVECTOR)), 1)) != 0) {
         ___ready = ___TRU; break;
       }
       if (___seens[___i] >= 0 && ___r) {
         fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, (int)___fds[___i], 0);
         if (___st && (___WORD)fiber_io_st_gen_acq(___st, ___ws[___i]) != ___seens[___i]) {
           ___ready = ___TRU; break;
         }
       }
     }
     ___RESULT = ___ready;"
    ior fd1 w1 s1 cl1 fd2 w2 s2 cl2)
   #f))

(define (%io-sel-reg-2fd-c! ior entry fd1 w1 s1 cl1 fd2 w2 s2 cl2)
  (macro-if-c-compiled
   (##c-code
    "___RESULT = ___FIX(fiber_io_sel_reg_2fd(___ps, ___ARG1, ___ARG2,
       ___INT(___ARG3), (___ARG4 != ___FAL), ___INT(___ARG5), ___ARG6,
       ___INT(___ARG7), (___ARG8 != ___FAL), ___INT(___ARG9), ___ARG10));"
    ior entry fd1 w1 s1 cl1 fd2 w2 s2 cl2)
   -1))

(define (%io-sel-unreg-2fd-c! ior entry fd1 w1 fd2 w2)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_sel_unreg_2fd(___ps, ___ARG1, ___ARG2,
       ___INT(___ARG3), (___ARG4 != ___FAL), ___INT(___ARG5), (___ARG6 != ___FAL));
     ___RESULT = ___VOID;"
    ior entry fd1 w1 fd2 w2)
   #!void))

;; Packed 11-slot reusable info-vector variants (slots 0..7 = fd1 w1 s1 cl1 fd2 w2 s2 cl2).
(define (%io-sel-precheck-2fd-info-c ior info)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ior_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___inf = ___BODY_AS(___ARG2, ___tVECTOR);
     fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ior_f[1], ___tU64VECTOR)))[0];
     ___WORD ___fds[2] = {___INT(___inf[0]), ___INT(___inf[4])};
     int ___ws[2] = {(___inf[1] != ___FAL), (___inf[5] != ___FAL)};
     ___WORD ___seens[2] = {___INT(___inf[2]), ___INT(___inf[6])};
     ___SCMOBJ ___cls[2] = {___inf[3], ___inf[7]};
     ___SCMOBJ ___ready = ___FAL;
     for (int ___i = 0; ___i < 2; ___i++) {
       if (___cls[___i] != ___FAL &&
           ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___cls[___i], ___tVECTOR)), 1)) != 0) {
         ___ready = ___TRU; break;
       }
       if (___seens[___i] >= 0 && ___r) {
         fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, (int)___fds[___i], 0);
         if (___st && (___WORD)fiber_io_st_gen_acq(___st, ___ws[___i]) != ___seens[___i]) {
           ___ready = ___TRU; break;
         }
       }
     }
     ___RESULT = ___ready;"
    ior info)
   #f))

(define (%io-sel-reg-2fd-info-c! ior entry info)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___inf = ___BODY_AS(___ARG3, ___tVECTOR);
     ___RESULT = ___FIX(fiber_io_sel_reg_2fd(___ps, ___ARG1, ___ARG2,
       ___INT(___inf[0]), (___inf[1] != ___FAL), ___INT(___inf[2]), ___inf[3],
       ___INT(___inf[4]), (___inf[5] != ___FAL), ___INT(___inf[6]), ___inf[7]));"
    ior entry info)
   -1))

(define (%io-sel-unreg-2fd-info-c! ior entry info)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___inf = ___BODY_AS(___ARG3, ___tVECTOR);
     fiber_io_sel_unreg_2fd(___ps, ___ARG1, ___ARG2,
       ___INT(___inf[0]), (___inf[1] != ___FAL), ___INT(___inf[4]), (___inf[5] != ___FAL));
     ___RESULT = ___VOID;"
    ior entry info)
   #!void))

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

(macro-if-c-compiled
 (c-declare "
/* Out-of-line fused single-call helpers for fiber-buf-reader / fiber-buf-writer
 * with readiness-gated zero-EAGAIN byte-credit consumption. */
static ___WORD fiber_fbr_read_line_fast(fiber_io_reactor_t *r, int fd,
                                        uint8_t *buf, int *pos_io, int *end_io, int cap,
                                        int maxb, int *seen_out,
                                        ___VOLATILE ___WORD *fdc_p,
                                        ___VOLATILE ___WORD *hc_p) {
  int pos = *pos_io;
  int end = *end_io;
  if (pos < end) {
    void *p = memchr(buf + pos, 10, (size_t)(end - pos));
    if (p != NULL) {
      int hit = (int)((uint8_t *)p - buf);
      int olen = (hit + 1) - pos;
      if (maxb > 0 && olen > maxb) return -4;
      int se = (hit > pos && buf[hit - 1] == 13) ? (hit - 1) : hit;
      int npos = hit + 1;
      if (npos == end) { *pos_io = 0; *end_io = 0; }
      else { *pos_io = npos; }
      return (((___WORD)pos) << 24) | (___WORD)se;
    }
  }
  int avail = end - pos;
  if (maxb > 0 && avail >= maxb) return -4;
  if (pos > 0) {
    if (avail > 0) memmove(buf, buf + pos, (size_t)avail);
    pos = 0; end = avail;
    *pos_io = 0; *end_io = avail;
  }
  if (end >= cap) return -3;
  fiber_io_fd_state_t *st = r ? fiber_io_fd_state_get(r, fd, 0) : NULL;
  for (int rd = 0; rd < 4 && end < cap; rd++) {
    if (___INT(___atomic_word_load(fdc_p, 1)) != 0 ||
        (hc_p != NULL && ___INT(___atomic_word_load(hc_p, 1)) != 0)) {
      return -2;
    }
    int seen = -1;
    if (st && !fiber_io_st_peek_ready_acq(st, 0, &seen)) {
      *seen_out = seen;
      return -1;
    }
    ssize_t n;
    do {
      n = read(fd, buf + end, (size_t)(cap - end));
    } while (n < 0 && errno == EINTR);
    if (n > 0) {
      if (st && seen >= 0) fiber_io_st_consume_read(st, seen, n, (size_t)(cap - end));
      int sfrom = end;
      end += (int)n;
      *end_io = end;
      void *p = memchr(buf + sfrom, 10, (size_t)n);
      if (p != NULL) {
        int hit = (int)((uint8_t *)p - buf);
        int olen = hit + 1;
        if (maxb > 0 && olen > maxb) return -4;
        int se = (hit > 0 && buf[hit - 1] == 13) ? (hit - 1) : hit;
        int npos = hit + 1;
        if (npos == end) { *pos_io = 0; *end_io = 0; }
        else { *pos_io = npos; }
        return (___WORD)se;
      }
      if (maxb > 0 && end >= maxb) return -4;
      if (end >= cap) return -3;
    } else if (n == 0) {
      return -2;
    } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
      if (st && seen >= 0) fiber_io_st_clear_ready_at(st, 0, seen);
      *seen_out = seen;
      return -1;
    } else {
      if (___INT(___atomic_word_load(fdc_p, 1)) != 0 ||
          (hc_p != NULL && ___INT(___atomic_word_load(hc_p, 1)) != 0)) {
        return -2;
      }
      return -10 - errno;
    }
  }
  return -5;
}

static ___WORD fiber_fbw_flush_fast(fiber_io_reactor_t *r, int fd,
                                    uint8_t *buf, int *len_io, int *seen_out,
                                    ___VOLATILE ___WORD *fdc_p,
                                    ___VOLATILE ___WORD *hc_p) {
  int len = *len_io;
  if (len <= 0) return 0;
  if (___INT(___atomic_word_load(fdc_p, 1)) != 0 ||
      (hc_p != NULL && ___INT(___atomic_word_load(hc_p, 1)) != 0)) {
    return -2;
  }
  fiber_io_fd_state_t *st = r ? fiber_io_fd_state_get(r, fd, 0) : NULL;
  int pos = 0;
  int seen = -1;
  int rc = 0;
  while (pos < len) {
    if (st && !fiber_io_st_peek_ready_acq(st, 1, &seen)) {
      rc = -1; break;
    }
    ssize_t n;
    do {
#if defined(MSG_NOSIGNAL) && !defined(SO_NOSIGPIPE)
      n = send(fd, buf + pos, (size_t)(len - pos), MSG_NOSIGNAL);
      if (n < 0 && errno == ENOTSOCK) {
        n = write(fd, buf + pos, (size_t)(len - pos));
      }
#else
      n = write(fd, buf + pos, (size_t)(len - pos));
#endif
    } while (n < 0 && errno == EINTR);
    if (n > 0) {
      pos += (int)n;
    } else if (n == 0) {
      rc = -3; break;
    } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
      if (st && seen >= 0) fiber_io_st_clear_ready_at(st, 1, seen);
      rc = -1; break;
    } else {
      rc = -10 - errno; break;
    }
  }
  if (pos >= len) {
    *len_io = 0;
    return (___WORD)len;
  }
  int rem = len - pos;
  if (pos > 0) memmove(buf, buf + pos, (size_t)rem);
  *len_io = rem;
  if (rc == -1) *seen_out = seen;
  return (___WORD)rc;
}
")
 (begin))

;;;============================================================================
