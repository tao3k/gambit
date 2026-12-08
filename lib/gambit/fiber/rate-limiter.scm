;;;============================================================================

;;; File: "rate-limiter.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Lazy Monotonic Token-Bucket Fiber Rate Limiter (fiber-rate-limiter)

;;;----------------------------------------------------------------------------
;;; Lazy Token-Bucket Rate Limiter (fiber-rate-limiter)
;;;
;;; Zero-background-fiber O(1) lazy monotonic token-bucket limiter pairing an
;;; unboxed 4-double `f64vector` `[rate, burst, tokens, last_mono]` with a
;;; `fiber-mutex` whose 128B-padded waiter-bit word enables a single-C-call
;;; zero-allocation fast path (`clock_gettime` outside the critical section,
;;; bounded try-lock with immediate bail when waiters are queued) and clean
;;; FIFO fiber parking under heavy SMP contention.

(define-type fiber-rate-limiter
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000018
  constructor: %make-fiber-rate-limiter
  predicate: fiber-rate-limiter?
  (mtx   %frl-mtx)    ;; fiber-mutex (128B-padded state + FIFO waiter queue)
  (state %frl-state)) ;; f64vector[4]: 0=rate, 1=burst, 2=tokens, 3=last_mono

(define (%frl-init-time-c! st)
  (macro-if-c-compiled
   (##c-code
    "double *___st = ___CAST(double*, ___BODY_AS(___ARG1, ___tF64VECTOR));
     ___st[3] = fiber_monotonic_secs();
     ___RESULT = ___VOID;"
    st)
   (##f64vector-set! st 3 (real-time))))

(define (make-fiber-rate-limiter rate-per-sec #!optional (burst 1))
  (if (or (not (real? rate-per-sec)) (<= rate-per-sec 0))
      (error "make-fiber-rate-limiter: expected positive real rate" rate-per-sec))
  (if (or (not (real? burst)) (<= burst 0))
      (error "make-fiber-rate-limiter: expected positive real burst" burst))
  (let* ((fl-rate (exact->inexact rate-per-sec))
         (fl-burst (exact->inexact burst))
         (st (##make-f64vector 4 0.0)))
    (##f64vector-set! st 0 fl-rate)
    (##f64vector-set! st 1 fl-burst)
    (##f64vector-set! st 2 fl-burst)
    (%frl-init-time-c! st)
    (%make-fiber-rate-limiter (make-fiber-mutex) st)))

;; Hybrid zero-allocation single-C-call unboxed token-bucket try-acquire:
;; reads monotonic clock OUTSIDE the lock, acquires `mtx.locked` via fast
;; bounded CAS(0 -> 1) (bailing immediately if waiters are queued, state==3),
;; performs unboxed refill + consume, and releases via CAS(1 -> 0).
;; Returns:
;;   1  = acquired cleanly (no waiters)
;;   0  = insufficient tokens (no waiters)
;;   2  = acquired, caller must call `(%fmtx-unlock-checked! mtx)`
;;   3  = insufficient, caller must call `(%fmtx-unlock-checked! mtx)`
;;  -1  = req > burst error
;;  -2  = contended; caller falls back to parking `(fiber-mutex-lock! mtx)`
(define (%frl-try-acquire-c! rl req)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     double *___st = ___CAST(double*, ___BODY_AS(___f[2], ___tF64VECTOR));
     double ___req = ___FIXNUMP(___ARG2) ? (double)___INT(___ARG2) : ___F64UNBOX(___ARG2);
     double ___burst = ___st[1];
     if (___req > ___burst) {
       ___RESULT = ___FIX(-1);
     } else {
       double ___now = fiber_monotonic_secs();
       ___WORD *___mf = ___BODY_AS(___f[1], ___tSTRUCTURE);
       ___VOLATILE ___WORD *___lp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___mf[1], ___tVECTOR));
       int ___got = 0;
       if (___atomic_word_cas(___lp, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) {
         ___got = 1;
       } else {
         int ___sp;
         for (___sp = 0; ___sp < 8; ___sp++) {
           ___WORD ___cur = ___atomic_word_load(___lp, 0);
           if (___cur == ___FIX(3)) break;
           if (___cur == ___FIX(0)) {
             if (___atomic_word_cas(___lp, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) {
               ___got = 1;
               break;
             }
           }
           int ___pmax = 1 << (___sp < 3 ? ___sp : 3);
           int ___p;
           for (___p = 0; ___p < ___pmax; ___p++) {
#if defined(__aarch64__)
             __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
             __asm__ __volatile__(\"pause\");
#endif
           }
         }
       }
       if (!___got) {
         ___RESULT = ___FIX(-2);
       } else {
         double ___elapsed = ___now - ___st[3];
         double ___avail = ___st[2];
         if (___elapsed > 0.0) {
           ___avail += ___elapsed * ___st[0];
           if (___avail > ___burst) ___avail = ___burst;
           ___st[3] = ___now;
         }
         ___WORD ___ok = 0;
         if (___avail >= ___req) {
           ___st[2] = ___avail - ___req;
           ___ok = 1;
         } else {
           ___st[2] = ___avail;
         }
         if (___atomic_word_cas(___lp, ___FIX(1), ___FIX(0), 2) == ___FIX(1)) {
           ___RESULT = ___FIX(___ok);
         } else {
           ___RESULT = ___FIX(___ok ? 2 : 3);
         }
       }
     }"
    rl req)
   (let* ((st (%frl-state rl))
          (burst (##f64vector-ref st 1))
          (r (exact->inexact req)))
     (if (> r burst) -1 -2))))

;; Unboxed refill+consume helper; caller MUST hold `(%frl-mtx rl)`.
(define (%frl-try-acquire-locked-c! rl req)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     double *___st = ___CAST(double*, ___BODY_AS(___f[2], ___tF64VECTOR));
     double ___req = ___FIXNUMP(___ARG2) ? (double)___INT(___ARG2) : ___F64UNBOX(___ARG2);
     double ___burst = ___st[1];
     double ___now = fiber_monotonic_secs();
     double ___elapsed = ___now - ___st[3];
     double ___avail = ___st[2];
     if (___elapsed > 0.0) {
       ___avail += ___elapsed * ___st[0];
       if (___avail > ___burst) ___avail = ___burst;
       ___st[3] = ___now;
     }
     if (___avail >= ___req) {
       ___st[2] = ___avail - ___req;
       ___RESULT = ___TRU;
     } else {
       ___st[2] = ___avail;
       ___RESULT = ___FAL;
     }"
    rl req)
   (let* ((st (%frl-state rl))
          (burst (##f64vector-ref st 1))
          (r (exact->inexact req))
          (now (real-time))
          (elapsed (- now (##f64vector-ref st 3)))
          (avail (if (> elapsed 0.0)
                     (let ((a (+ (##f64vector-ref st 2) (* elapsed (##f64vector-ref st 0)))))
                       (##f64vector-set! st 3 now)
                       (if (> a burst) burst a))
                     (##f64vector-ref st 2))))
     (if (>= avail r)
         (begin (##f64vector-set! st 2 (- avail r)) #t)
         (begin (##f64vector-set! st 2 avail) #f)))))

;; Refills and either consumes `req` (returning #t) or writes needed wait seconds
;; into `out-f64[0]` and returns #f. Caller MUST hold `(%frl-mtx rl)`.
(define (%frl-refill-need-locked-c! rl req out-f64)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     double *___st = ___CAST(double*, ___BODY_AS(___f[2], ___tF64VECTOR));
     double ___req = ___FIXNUMP(___ARG2) ? (double)___INT(___ARG2) : ___F64UNBOX(___ARG2);
     double *___out = ___CAST(double*, ___BODY_AS(___ARG3, ___tF64VECTOR));
     double ___burst = ___st[1];
     double ___now = fiber_monotonic_secs();
     double ___elapsed = ___now - ___st[3];
     double ___avail = ___st[2];
     if (___elapsed > 0.0) {
       ___avail += ___elapsed * ___st[0];
       if (___avail > ___burst) ___avail = ___burst;
       ___st[3] = ___now;
     }
     if (___avail >= ___req) {
       ___st[2] = ___avail - ___req;
       ___RESULT = ___TRU;
     } else {
       ___st[2] = ___avail;
       ___out[0] = (___req - ___avail) / ___st[0];
       ___RESULT = ___FAL;
     }"
    rl req out-f64)
   (let* ((st (%frl-state rl))
          (burst (##f64vector-ref st 1))
          (rate (##f64vector-ref st 0))
          (r (exact->inexact req))
          (now (real-time))
          (elapsed (- now (##f64vector-ref st 3)))
          (avail (if (> elapsed 0.0)
                     (let ((a (+ (##f64vector-ref st 2) (* elapsed rate))))
                       (##f64vector-set! st 3 now)
                       (if (> a burst) burst a))
                     (##f64vector-ref st 2))))
     (if (>= avail r)
         (begin (##f64vector-set! st 2 (- avail r)) #t)
         (begin (##f64vector-set! st 2 avail)
                (##f64vector-set! out-f64 0 (/ (- r avail) rate))
                #f)))))

;; Refills and writes current available tokens into `out-f64[0]`.
;; Caller MUST hold `(%frl-mtx rl)`.
(define (%frl-available-locked-c! rl out-f64)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     double *___st = ___CAST(double*, ___BODY_AS(___f[2], ___tF64VECTOR));
     double *___out = ___CAST(double*, ___BODY_AS(___ARG2, ___tF64VECTOR));
     double ___burst = ___st[1];
     double ___now = fiber_monotonic_secs();
     double ___elapsed = ___now - ___st[3];
     double ___avail = ___st[2];
     if (___elapsed > 0.0) {
       ___avail += ___elapsed * ___st[0];
       if (___avail > ___burst) ___avail = ___burst;
       ___st[2] = ___avail;
       ___st[3] = ___now;
     }
     ___out[0] = ___avail;
     ___RESULT = ___VOID;"
    rl out-f64)
   (let* ((st (%frl-state rl))
          (burst (##f64vector-ref st 1))
          (rate (##f64vector-ref st 0))
          (now (real-time))
          (elapsed (- now (##f64vector-ref st 3)))
          (avail (if (> elapsed 0.0)
                     (let ((a (+ (##f64vector-ref st 2) (* elapsed rate))))
                       (##f64vector-set! st 3 now)
                       (if (> a burst) burst a))
                     (##f64vector-ref st 2))))
     (##f64vector-set! st 2 avail)
     (##f64vector-set! out-f64 0 avail))))

(define (fiber-rate-limiter-available-tokens rl)
  (if (not (fiber-rate-limiter? rl))
      (error "fiber-rate-limiter-available-tokens: expected fiber-rate-limiter" rl))
  (let ((out (##make-f64vector 1 0.0))
        (mtx (%frl-mtx rl)))
    (fiber-mutex-lock! mtx)
    (%frl-available-locked-c! rl out)
    (%fmtx-unlock-checked! mtx)
    (##f64vector-ref out 0)))

(define (fiber-rate-limiter-try-acquire! rl #!optional (tokens 1))
  (if (not (fiber-rate-limiter? rl))
      (error "fiber-rate-limiter-try-acquire!: expected fiber-rate-limiter" rl))
  (if (or (not (real? tokens)) (<= tokens 0))
      (error "fiber-rate-limiter-try-acquire!: expected positive real tokens" tokens))
  (let* ((req (if (or (fixnum? tokens) (flonum? tokens)) tokens (exact->inexact tokens)))
         (rc (%frl-try-acquire-c! rl req)))
    (cond
      ((fx= rc 1) #t)
      ((fx= rc 0) #f)
      ((fx= rc 2) (%fmtx-unlock-checked! (%frl-mtx rl)) #t)
      ((fx= rc 3) (%fmtx-unlock-checked! (%frl-mtx rl)) #f)
      ((fx= rc -2)
       (let ((mtx (%frl-mtx rl)))
         (fiber-mutex-lock! mtx)
         (let ((ok? (%frl-try-acquire-locked-c! rl req)))
           (%fmtx-unlock-checked! mtx)
           ok?)))
      (else
       (error "fiber-rate-limiter-try-acquire!: requested tokens exceed burst" tokens)))))

(define (fiber-rate-limiter-acquire! rl #!optional (tokens 1) (timeout-secs #f))
  (if (not (fiber-rate-limiter? rl))
      (error "fiber-rate-limiter-acquire!: expected fiber-rate-limiter" rl))
  (if (or (not (real? tokens)) (<= tokens 0))
      (error "fiber-rate-limiter-acquire!: expected positive real tokens" tokens))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-rate-limiter-acquire!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((req (if (or (fixnum? tokens) (flonum? tokens)) tokens (exact->inexact tokens)))
         (rc (%frl-try-acquire-c! rl req)))
    (cond
      ((fx= rc 1) #t)
      ((fx= rc 2) (%fmtx-unlock-checked! (%frl-mtx rl)) #t)
      ((fx= rc -1)
       (error "fiber-rate-limiter-acquire!: requested tokens exceed burst" tokens))
      (else
       (if (fx= rc 3) (%fmtx-unlock-checked! (%frl-mtx rl)))
       (if (and (fx= rc -2)
                (let ((mtx (%frl-mtx rl)))
                  (fiber-mutex-lock! mtx)
                  (let ((ok? (%frl-try-acquire-locked-c! rl req)))
                    (%fmtx-unlock-checked! mtx)
                    ok?)))
           #t
           (if (and timeout-secs (= timeout-secs 0))
               #f
               (let ((out (##make-f64vector 1 0.0))
                     (mtx (%frl-mtx rl))
                     (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
                 (let loop ()
                   (fiber-mutex-lock! mtx)
                   (let ((ok? (%frl-refill-need-locked-c! rl req out)))
                     (%fmtx-unlock-checked! mtx)
                     (if ok?
                         #t
                         (let ((need (##f64vector-ref out 0)))
                           (if deadline
                               (let ((rem (- deadline (real-time))))
                                 (if (<= rem 0.0)
                                     #f
                                     (begin
                                       (fiber-sleep! (if (< need rem) need rem))
                                       (loop))))
                               (begin
                                 (fiber-sleep! need)
                                 (loop))))))))))))))

(define (with-fiber-rate-limit rl thunk)
  (if (not (fiber-rate-limiter? rl))
      (error "with-fiber-rate-limit: expected fiber-rate-limiter" rl))
  (if (not (procedure? thunk))
      (error "with-fiber-rate-limit: expected procedure" thunk))
  (fiber-rate-limiter-acquire! rl 1)
  (thunk))

;;;============================================================================
