;;;============================================================================

;;; File: "channel.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Fiber Channel Public API, Direct Exchange, Close, & Timed Operations

(define (%fiber-send-evict-and-true! ctx prev prev-n)
  (%sched-push-dq-pair! ctx prev prev-n)
  #t)

(define (%fiber-send-slow! ch val st)
  (cond
    ((fx= st 6)
     (error "fiber-send!: channel closed" ch))
    ((fx= st 1)
     (%ch-wake-one-receiver! ch)
     #t)
    ((fx= st 2)
     (if (%worker-ctx? (%carrier-wctx))
         (let ((res (##continuation-capture %park-send-buf-cont! ch val)))
           (if (eq? res %CH-RETRY)
               (fiber-send! ch val)
               #t))
         (begin
           (thread-yield!)
           (fiber-send! ch val))))
    ((fx= st 3)
     (fiber-send! ch val))
    ((fx= st 5)
     (thread-yield!)
     (fiber-send! ch val))
    (else
     ;; Unbuffered rendezvous (cap == 0) with acquire hint
     (let ((rwq (%ch-recv-waiters ch))
           (in-fiber? (%worker-ctx? (%carrier-wctx))))
       (if (%ch-closed-seq? ch)
           (error "fiber-send!: channel closed" ch)
           (if (not (%wq-head-acq rwq))
               (if in-fiber?
                   (let ((res (##continuation-capture %park-send-unbuf-cont! ch val)))
                     (if (eq? res %CH-RETRY) (fiber-send! ch val) #t))
                   (begin
                     (thread-yield!)
                     (fiber-send! ch val)))
               (let ((lock (%ch-lock ch)))
                 (%spin-lock! lock)
                 (cond
                   ((%ch-closed-seq? ch)
                    (%spin-unlock! lock)
                    (error "fiber-send!: channel closed" ch))
                   ((not (%wq-empty? rwq))
                    (let ((rk (%wq-pop! rwq)))
                      (%spin-unlock! lock)
                      (%fk-val-set! rk val)
                      (%wake-fk! rk)
                      #t))
                   (else
                    (%spin-unlock! lock)
                    (if in-fiber?
                        (let ((res (##continuation-capture %park-send-unbuf-cont! ch val)))
                          (if (eq? res %CH-RETRY) (fiber-send! ch val) #t))
                        (begin
                          (thread-yield!)
                          (fiber-send! ch val))))))))))))

(define (fiber-send! ch val)
  (if (not (fiber-channel? ch))
      (error "fiber-send!: expected fiber-channel" ch)
      (let* ((ctx (%carrier-wctx))
             (st (%ch-send-fast-c! ch val (if (%worker-ctx? ctx) ctx #f))))
        (cond
          ((eq? st #t) #t)
          ((fixnum? st) (%fiber-send-slow! ch val st))
          (else
           (if (and (%worker-ctx? ctx) (eq? (%wctx-sched ctx) (%fk-sched st)))
               (let ((prev (%wctx-lifo ctx))
                     (prev-n (%wctx-lifo-n ctx)))
                 (%wctx-lifo-set! ctx st)
                 (%wctx-lifo-n-set! ctx #f)
                 (if prev
                     (%fiber-send-evict-and-true! ctx prev prev-n)
                     #t))
               (begin
                 (%sched-enqueue-global! (%fk-sched st) st)
                 #t)))))))

(define (fiber-try-send! ch val)
  (if (not (fiber-channel? ch))
      (error "fiber-try-send!: expected fiber-channel" ch)
      (let loop ()
        (let* ((ctx (%carrier-wctx))
               (st (%ch-send-fast-c! ch val (if (%worker-ctx? ctx) ctx #f))))
          (cond
            ((eq? st #t) #t)
            ((fixnum? st)
             (cond
               ((fx= st 6) (error "fiber-try-send!: channel closed" ch))
               ((fx= st 1) (%ch-wake-one-receiver! ch) #t)
               ((fx= st 2) #f)
               ((fx= st 3) (loop))
               ((fx= st 5) (thread-yield!) (loop))
               (else
                ;; Unbuffered channel: succeed only if a receiver is already parked
                (let ((rwq (%ch-recv-waiters ch))
                      (lock (%ch-lock ch)))
                  (%spin-lock! lock)
                  (cond
                    ((%ch-closed-seq? ch)
                     (%spin-unlock! lock)
                     (error "fiber-try-send!: channel closed" ch))
                    ((not (%wq-empty? rwq))
                     (let ((rk (%wq-pop! rwq)))
                       (%spin-unlock! lock)
                       (%fk-val-set! rk val)
                       (%wake-fk! rk)
                       #t))
                    (else
                     (let ((hit (%ch-unbuf-pop-timed-locked! ch #f)))
                       (if hit
                           (let ((c (car hit))
                                 (e2 (cdr hit)))
                             (if (eq? c 'early)
                                 (begin
                                   (vector-set! e2 3 val)
                                   (%spin-unlock! lock)
                                   #t)
                                 (begin
                                   (%spin-unlock! lock)
                                   (%fk-val-set! c val)
                                   (%wake-fk! c)
                                   #t)))
                           (begin
                             (%spin-unlock! lock)
                             #f)))))))))
            (else
             (%wake-fk! st)
             #t))))))

(define (%fiber-recv-wake-and-ret! ch item)
  (%ch-wake-one-sender! ch)
  item)

(define (%fiber-recv-park! ch ctx)
  (if ctx
      (let ((res (##continuation-capture %park-recv-buf-cont! ch ctx)))
        (if (eq? res %CH-RETRY)
            (fiber-recv! ch)
            res))
      (begin
        (thread-yield!)
        (fiber-recv! ch))))

(define (%fiber-recv-slow! ch)
  (if (fx> (%ch-cap ch) 0)
      (fiber-recv! ch)
      ;; Unbuffered rendezvous (cap == 0) with acquire hint
      (let ((swq (%ch-send-waiters ch))
            (in-fiber? (%worker-ctx? (%carrier-wctx))))
        (if (and (not (%wq-head-acq swq)) (not (%ch-closed-seq? ch)))
            (if in-fiber?
                (let ((res (##continuation-capture %park-recv-unbuf-cont! ch)))
                  (if (eq? res %CH-RETRY) (fiber-recv! ch) res))
                (begin
                  (thread-yield!)
                  (fiber-recv! ch)))
            (let ((lock (%ch-lock ch)))
              (%spin-lock! lock)
              (cond
                ((not (%wq-empty? swq))
                 (let* ((sk (%wq-pop! swq))
                        (sval (%fk-val sk)))
                   (%spin-unlock! lock)
                   (%fk-val-set! sk #t)
                   (%wake-fk! sk)
                   sval))
                ((%ch-closed-seq? ch)
                 (%spin-unlock! lock)
                 #!eof)
                (else
                 (%spin-unlock! lock)
                 (if in-fiber?
                     (let ((res (##continuation-capture %park-recv-unbuf-cont! ch)))
                       (if (eq? res %CH-RETRY) (fiber-recv! ch) res))
                     (begin
                       (thread-yield!)
                       (fiber-recv! ch))))))))))

(define (fiber-recv! ch)
  (if (not (fiber-channel? ch))
      (error "fiber-recv!: expected fiber-channel" ch)
      (let* ((raw-ctx (%carrier-wctx))
             (ctx (if (%worker-ctx? raw-ctx) raw-ctx #f))
             (item (%ch-recv-fast-c! ch %CH-EMPTY %CH-RETRY %CH-WAKE-TX %CH-WAKE-RX ctx %CH-CLOSED-EMPTY)))
        (cond
          ((eq? item %CH-EMPTY) (%fiber-recv-park! ch ctx))
          ((not (pair? item))
           (if (and (not ctx) (%ch-tx-any-waiters-seq? ch))
               (%fiber-recv-wake-and-ret! ch item)
               item))
          ((eq? item %CH-CLOSED-EMPTY) (%ch-drain-closed-or-eof! ch))
          ((eq? item %CH-RETRY) (%fiber-recv-slow! ch))
          ((eq? item %CH-WAKE-TX)
           (let ((val (%wctx-picked-n ctx)))
             (%wctx-picked-n-set! ctx #f)
             (%fiber-recv-wake-and-ret! ch val)))
          ((eq? item %CH-WAKE-RX)
           (let ((val (%wctx-picked-n ctx)))
             (%wctx-picked-n-set! ctx #f)
             (%ch-wake-one-receiver! ch)
             val))
          ((and (not ctx) (%ch-tx-any-waiters-seq? ch))
           (%fiber-recv-wake-and-ret! ch item))
          (else item)))))

(define (fiber-try-recv! ch #!optional (default #f))
  (if (not (fiber-channel? ch))
      (error "fiber-try-recv!: expected fiber-channel" ch)
      (let* ((raw-ctx (%carrier-wctx))
             (ctx (if (%worker-ctx? raw-ctx) raw-ctx #f)))
        (let loop ()
          (let ((item (%ch-recv-fast-c! ch %CH-EMPTY %CH-RETRY %CH-WAKE-TX %CH-WAKE-RX ctx %CH-CLOSED-EMPTY)))
            (cond
              ((eq? item %CH-EMPTY) default)
              ((eq? item %CH-CLOSED-EMPTY) (%ch-drain-closed-or-eof! ch))
              ((eq? item %CH-RETRY)
               (if (fx> (%ch-cap ch) 0)
                   (loop)
                   ;; Unbuffered channel: succeed only if a sender is already parked
                   (let ((swq (%ch-send-waiters ch))
                         (lock (%ch-lock ch)))
                     (%spin-lock! lock)
                     (cond
                       ((not (%wq-empty? swq))
                        (let* ((sk (%wq-pop! swq))
                               (sval (%fk-val sk)))
                          (%spin-unlock! lock)
                          (%fk-val-set! sk #t)
                          (%wake-fk! sk)
                          sval))
                       (else
                        (let ((hit (%ch-unbuf-pop-timed-locked! ch #t)))
                          (if hit
                              (let* ((c (car hit))
                                     (e2 (cdr hit))
                                     (sval (vector-ref e2 3)))
                                (if (eq? c 'early)
                                    (begin
                                      (vector-set! e2 3 #t)
                                      (%spin-unlock! lock)
                                      sval)
                                    (begin
                                      (%spin-unlock! lock)
                                      (%fk-val-set! c #t)
                                      (%wake-fk! c)
                                      sval)))
                              (if (%ch-closed-seq? ch)
                                  (begin (%spin-unlock! lock) #!eof)
                                  (begin (%spin-unlock! lock) default)))))))))
              ((eq? item %CH-WAKE-TX)
               (let ((val (%wctx-picked-n ctx)))
                 (%wctx-picked-n-set! ctx #f)
                 (%fiber-recv-wake-and-ret! ch val)))
              ((eq? item %CH-WAKE-RX)
               (let ((val (%wctx-picked-n ctx)))
                 (%wctx-picked-n-set! ctx #f)
                 (%ch-wake-one-receiver! ch)
                 val))
              ((and (not ctx) (%ch-tx-any-waiters-seq? ch))
               (%fiber-recv-wake-and-ret! ch item))
              (else item)))))))

;;;----------------------------------------------------------------------------
;;; Fused Direct Send-Recv Request-Reply Exchange (fiber-send-recv!)
;;;
;;; Semantically equivalent to `(begin (fiber-send! send-ch val) (fiber-recv! recv-ch))`.
;;; When the peer is already parked in `send-ch.rxf` on the same scheduler and
;;; `recv-ch` is empty and open, atomically claims `send-ch.rxf`, reuses its
;;; `%fiber-k` container directly as the parked `recv-ch.rxf` waiter (zero
;;; freelist traffic, zero `ctx.lifo` traffic, zero spinlocks), and jumps
;;; straight into the peer's oneshot continuation with `R1 = val`.

(define %CH-EXCHANGE-FALLBACK (list 'ch-exchange-fallback))

(define (%ch-can-direct-exchange-c? send-ch recv-ch)
  (macro-if-c-compiled
   (##c-code
    "if (___ARG1 == ___ARG2) {
       ___RESULT = ___FAL;
     } else {
       ___WORD *___sf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
       ___WORD *___rf = ___BODY_AS(___ARG2, ___tSTRUCTURE);
       if (___INT(___sf[1]) <= 0 || ___INT(___rf[1]) <= 0) {
         ___RESULT = ___FAL;
       } else {
         ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sf[5], ___tVECTOR));
         ___VOLATILE ___WORD *___sh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sf[6], ___tVECTOR));
         ___VOLATILE ___WORD *___rt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___rf[5], ___tVECTOR));
         ___VOLATILE ___WORD *___rh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___rf[6], ___tVECTOR));
         ___WORD ___st = ___INT(___atomic_word_load(___st_p, 0));
         ___WORD ___sh = ___INT(___atomic_word_load(___sh_p, 0));
         ___WORD ___rt = ___INT(___atomic_word_load(___rt_p, 0));
         ___WORD ___rh = ___INT(___atomic_word_load(___rh_p, 0));
         ___WORD *___srxf_p = ___BODY_AS(___sf[7], ___tVECTOR) + 1;
         ___WORD *___rrxf_p = ___BODY_AS(___rf[7], ___tVECTOR) + 1;
         if ((___st & 3) == 2 && (___st >> 2) == (___sh >> 1) &&
             (___rt & 1) == 0 && (___rt >> 2) == (___rh >> 1) &&
             ___gc_atomic_slot_load(___srxf_p, 0) != ___FAL &&
             ___gc_atomic_slot_load(___rrxf_p, 0) == ___FAL) {
           ___RESULT = ___TRU;
         } else {
           ___RESULT = ___FAL;
         }
       }
     }"
    send-ch recv-ch)
   #f))

;; Returns:
;;   (never returns on normal fast path: jumps directly into peer oneshot cont with R1 = val)
;;   0     : preconditions failed before claiming send-ch.rxf; nothing modified
;;   1     : claimed send-ch.rxf (send committed) but recv-ch.rxf busy; peer fk in ctx.picked-n
;;   cont  : claimed send-ch.rxf and handled recv-ch; caller wakes ctx.picked-n (if non-#f)
;;           with %CH-RETRY and resumes returned cont with val
(define (%ch-send-recv-direct-c! ctx send-ch val recv-ch raw-k)
  (##declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     if (___INT(___ctx_f[14]) > 0 || ___ctx_f[6] != ___FAL || ___ARG2 == ___ARG4) {
       ___RESULT = ___FIX(0);
     } else {
       ___WORD *___sf = ___BODY_AS(___ARG2, ___tSTRUCTURE);
       ___WORD *___rf = ___BODY_AS(___ARG4, ___tSTRUCTURE);
       if (___INT(___sf[1]) <= 0 || ___INT(___rf[1]) <= 0) {
         ___RESULT = ___FIX(0);
       } else {
         ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sf[5], ___tVECTOR));
         ___VOLATILE ___WORD *___sh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sf[6], ___tVECTOR));
         ___VOLATILE ___WORD *___rt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___rf[5], ___tVECTOR));
         ___VOLATILE ___WORD *___rh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___rf[6], ___tVECTOR));
         ___WORD ___st0 = ___INT(___atomic_word_load(___st_p, 0));
         ___WORD ___sh0 = ___INT(___atomic_word_load(___sh_p, 0));
         ___WORD ___rt0 = ___INT(___atomic_word_load(___rt_p, 0));
         ___WORD ___rh0 = ___INT(___atomic_word_load(___rh_p, 0));
         ___SCMOBJ ___srxw_vec = ___sf[7];
         ___WORD *___srxf_p = ___BODY_AS(___srxw_vec, ___tVECTOR) + 1;
         ___SCMOBJ ___rrxw_vec = ___rf[7];
         ___WORD *___rrxf_p = ___BODY_AS(___rrxw_vec, ___tVECTOR) + 1;
         ___SCMOBJ ___rk = ___gc_atomic_slot_load(___srxf_p, 0);
         if ((___st0 & 3) == 2 && (___st0 >> 2) == (___sh0 >> 1) &&
             (___rt0 & 1) == 0 && (___rt0 >> 2) == (___rh0 >> 1) &&
             ___rk != ___FAL &&
             ___gc_atomic_slot_load(___rrxf_p, 0) == ___FAL) {
           ___WORD *___rk_f = ___BODY_AS(___rk, ___tSTRUCTURE);
           if (___rk_f[5] == ___ctx_f[1] && ___rk_f[2] == ___FAL &&
               FIBER_FK_PTR_IN_NURSERY(___ps, ___rk_f) &&
               ___gc_atomic_slot_cas(___ps, ___srxw_vec, ___srxf_p, ___rk, ___FAL, 4,
                                     ___EXT(___gc_write_barrier_slow),
                                     ___EXT(___gc_satb_barrier_val)) == ___rk) {
             /* Send is committed: we own rk exclusively; extract peer continuation nk */
             ___SCMOBJ ___nk = ___rk_f[1];
             int ___satb = (___ps->mem.satb_active_ != 0);
             /* Reuse rk directly as our parked waiter on recv-ch (0 freelist / 0 lifo!) */
             ___GC_WRITE_BARRIER(___ps, ___rk, &___rk_f[1], ___ARG5);
             ___WORD_STORE_RELAXED(&___rk_f[1], ___ARG5);
             if (___EXPECT_FALSE(___satb)) {
               ___GC_WRITE_BARRIER(___ps, ___rk, &___rk_f[3], ___FAL);
               ___GC_WRITE_BARRIER(___ps, ___rk, &___rk_f[4], ___FAL);
             }
             ___WORD_STORE_RELAXED(&___rk_f[3], ___FAL);
             ___WORD_STORE_RELAXED(&___rk_f[4], ___FAL);
             if (___gc_atomic_slot_cas(___ps, ___rrxw_vec, ___rrxf_p, ___FAL, ___rk, 4,
                                       ___EXT(___gc_write_barrier_slow),
                                       ___EXT(___gc_satb_barrier_val)) == ___FAL) {
               ___WORD *___rtxw_base = ___BODY_AS(___rf[8], ___tVECTOR);
               ___VOLATILE ___WORD *___rtxw_p = ___CAST(___VOLATILE ___WORD*, ___rtxw_base);
               ___WORD *___rtxf_p = ___rtxw_base + 1;
               int ___ok_park = 0;
               for (;;) {
                 ___WORD ___rt = ___INT(___atomic_word_load(___rt_p, 4));
                 ___WORD ___rh = ___INT(___atomic_word_load(___rh_p, 4));
                 if ((___rt & 1) != 0 || (___rt >> 2) != (___rh >> 1)) {
                   break;
                 }
                 if (!(___rt & 2)) {
                   if (___atomic_word_cas(___rt_p, ___FIX(___rt), ___FIX(___rt | 2), 4) != ___FIX(___rt)) {
                     continue;
                   }
                   ___rh = ___INT(___atomic_word_load(___rh_p, 4));
                   ___rt = ___INT(___atomic_word_load(___rt_p, 4));
                   if ((___rt & 1) != 0 || (___rt >> 2) != (___rh >> 1)) {
                     break;
                   }
                 }
                 if ((___rh & 1) != 0 &&
                     (___gc_atomic_slot_load(___rtxf_p, 4) != ___FAL ||
                      ___INT(___atomic_word_load(___rtxw_p, 4)) > 0)) {
                   break;
                 }
                 ___ok_park = 1;
                 break;
               }
               if (___ok_park) {
                 ___SCMOBJ ___val = ___ARG3;
                 ___WORD ___ra;
                 ___WORD *___new_fp;
                 if (___EXT(___try_return_oneshot_fiber_cont)(___ps, ___nk, &___ra, &___new_fp)) {
                   ___SET_FP(___new_fp)
                   ___SET_R1(___val)
#if ___NB_GVM_REGS > 2
                   ___SET_R2(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 3
                   ___SET_R3(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 4
                   ___SET_R4(___FIX(0L))
#endif
                   ___JUMPEXTPRM(___NOTHING, ___ra)
                 }
                 if (___EXPECT_FALSE(___satb)) {
                   ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___FAL);
                 }
                 ___WORD_STORE_RELAXED(&___ctx_f[16], ___FAL);
                 ___RESULT = ___nk;
               } else {
                 /* Race on recv-ch: ABA-free exchange cancel */
                 ___SCMOBJ ___prev = ___gc_atomic_slot_exchange(
                   ___ps, ___rrxw_vec, ___rrxf_p, ___FAL, 4,
                   ___EXT(___gc_write_barrier_slow),
                   ___EXT(___gc_satb_barrier_val));
                 if (___prev != ___FAL) {
                   ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___prev);
                   ___WORD_STORE_RELAXED(&___ctx_f[16], ___prev);
                 } else {
                   if (___EXPECT_FALSE(___satb)) {
                     ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___FAL);
                   }
                   ___WORD_STORE_RELAXED(&___ctx_f[16], ___FAL);
                 }
                 ___RESULT = ___nk;
               }
             } else {
               /* recv-ch.rxf occupied: restore rk for peer wakeup, return 1 */
               ___GC_WRITE_BARRIER(___ps, ___rk, &___rk_f[1], ___nk);
               ___WORD_STORE_RELAXED(&___rk_f[1], ___nk);
               if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___ARG3)) {
                 ___GC_WRITE_BARRIER(___ps, ___rk, &___rk_f[3], ___ARG3);
               }
               ___WORD_STORE_RELAXED(&___rk_f[3], ___ARG3);
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___rk);
               ___WORD_STORE_RELAXED(&___ctx_f[16], ___rk);
               ___RESULT = ___FIX(1);
             }
           } else {
             ___RESULT = ___FIX(0);
           }
         } else {
           ___RESULT = ___FIX(0);
         }
       }
     }"
    ctx send-ch val recv-ch raw-k)
   0))

(define (%send-recv-direct-retry! ctx raw-k)
  (let ((rk (%wctx-picked-n ctx)))
    (%wctx-picked-n-set! ctx #f)
    (%wake-fk! rk)
    (%return-oneshot! raw-k %CH-RETRY)))

(define (%send-recv-direct-finish-on-sched! ctx res val)
  (let ((w (%wctx-picked-n ctx)))
    (if w
        (begin
          (%wctx-picked-n-set! ctx #f)
          (%fk-val-set! w %CH-RETRY)
          (%wake-fk! w)))
    (%return-oneshot! res val)))

(define (%send-recv-direct-cont! raw-k send-ch val recv-ch)
  (##declare (not interrupts-enabled))
  (let* ((ctx (%carrier-wctx))
         (res (%ch-send-recv-direct-c! ctx send-ch val recv-ch raw-k)))
    (cond
      ((eq? res 0)
       (%return-oneshot! raw-k %CH-EXCHANGE-FALLBACK))
      ((eq? res 1)
       (%send-recv-direct-retry! ctx raw-k))
      (else
       (##continuation-graft-no-winding
        (%wctx-sched-k ctx) %send-recv-direct-finish-on-sched! ctx res val)))))

(define (fiber-send-recv! send-ch val recv-ch)
  (if (not (fiber-channel? send-ch))
      (error "fiber-send-recv!: expected fiber-channel" send-ch))
  (if (not (fiber-channel? recv-ch))
      (error "fiber-send-recv!: expected fiber-channel" recv-ch))
  (let ((raw-ctx (%carrier-wctx)))
    (if (and (%worker-ctx? raw-ctx)
             (not (%get-tc))
             (%ch-can-direct-exchange-c? send-ch recv-ch))
        (let ((res (##continuation-capture %send-recv-direct-cont! send-ch val recv-ch)))
          (cond
            ((eq? res %CH-EXCHANGE-FALLBACK)
             (fiber-send! send-ch val)
             (fiber-recv! recv-ch))
            ((eq? res %CH-RETRY)
             (fiber-recv! recv-ch))
            (else res)))
        (begin
          (fiber-send! send-ch val)
          (fiber-recv! recv-ch)))))

(define (fiber-channel-closed? ch)
  (if (not (fiber-channel? ch))
      (error "fiber-channel-closed?: expected fiber-channel" ch)
      (%ch-closed-seq? ch)))

(define (fiber-channel-capacity ch)
  (if (not (fiber-channel? ch))
      (error "fiber-channel-capacity: expected fiber-channel" ch))
  (%ch-cap ch))

;; Linearizable idempotent channel close:
;;   1. Atomically seal bit 0 of ch.tail = (final_tail << 1) | 1 with seq_cst
;;   2. Drain lock-free rx-fast & tx-fast slots + all rwq & swq waiters under ch.lock
;;   3. Re-drain rx-fast & tx-fast once more after lock release
;;   4. Wake every drained waiter via %wake-fk! with %CH-RETRY (receivers drain
;;      all pre-close buffered items up to final_tail then return #!eof; senders
;;      observe closed & raise).
(define (fiber-channel-close! ch)
  (if (not (fiber-channel? ch))
      (error "fiber-channel-close!: expected fiber-channel" ch))
  (%ch-seal-tail-seq! ch)
  (let ((woken '())
        (sel-woken '())
        (lock (%ch-lock ch))
        (rwq (%ch-recv-waiters ch))
        (swq (%ch-send-waiters ch))
        (rxw (%ch-rx-waiters ch))
        (txw (%ch-tx-waiters ch)))
    (let ((rk (%ch-try-pop-rxfast-c! ch)))
      (if rk (set! woken (cons rk woken))))
    (let ((sv (%ch-try-pop-sel-rxfast-c! ch)))
      (if sv (%ch-sel-wake-vec-entry! sv)))
    (let ((sk (%ch-try-pop-txfast-c! ch)))
      (if sk (set! woken (cons sk woken))))
    (%spin-lock! lock)
    (let rloop ()
      (if (not (%wq-empty? rwq))
          (begin
            (set! woken (cons (%wq-pop! rwq) woken))
            (rloop))))
    (let ((sr (%ch-sel-recv-waiters ch)))
      (if (pair? sr)
          (begin
            (set! sel-woken (append sr sel-woken))
            (%ch-sel-recv-waiters-set! ch '()))))
    (%fxatom-set-seq! rxw 0)
    (let sloop ()
      (if (not (%wq-empty? swq))
          (begin
            (set! woken (cons (%wq-pop! swq) woken))
            (sloop))))
    (let ((ss (%ch-sel-send-waiters ch)))
      (if (pair? ss)
          (begin
            (set! sel-woken (append ss sel-woken))
            (%ch-sel-send-waiters-set! ch '()))))
    (%fxatom-set-seq! txw 0)
    (%spin-unlock! lock)
    (let ((rk2 (%ch-try-pop-rxfast-c! ch)))
      (if rk2 (set! woken (cons rk2 woken))))
    (let ((sv2 (%ch-try-pop-sel-rxfast-c! ch)))
      (if sv2 (%ch-sel-wake-vec-entry! sv2)))
    (let ((sk2 (%ch-try-pop-txfast-c! ch)))
      (if sk2 (set! woken (cons sk2 woken))))
    (let wloop ((ws woken))
      (if (pair? ws)
          (let ((fk (car ws)))
            (%fk-val-set! fk %CH-RETRY)
            (%wake-fk! fk)
            (wloop (cdr ws)))))
    (let sloop2 ((ss sel-woken))
      (if (pair? ss)
          (let ((e (car ss)))
            (if (pair? e)
                (%ch-sel-wake-entry! e)
                (let ((c (%timed-entry-claim! e)))
                  (cond
                    ((eq? c 'early) (vector-set! e 3 %CH-RETRY))
                    ((%fiber-k? c)
                     (%fk-val-set! c %CH-RETRY)
                     (%wake-fk! c)))))
            (sloop2 (cdr ss)))))
    #!void))

;; Wait-free clamped buffered item count in [0, cap] (always 0 for unbuffered).
(define (fiber-channel-len ch)
  (if (not (fiber-channel? ch))
      (error "fiber-channel-len: expected fiber-channel" ch))
  (let ((cap (%ch-cap ch)))
    (if (fx<= cap 0)
        0
        (let* ((t (fxarithmetic-shift-right (%fxatom-load-acq (%ch-tail ch)) 2))
               (h (fxarithmetic-shift-right (%fxatom-load-acq (%ch-head ch)) 1))
               (d (fx- t h)))
          (cond
            ((fx<= d 0) 0)
            ((fx> d cap) cap)
            (else d))))))

(define (fiber-channel-empty? ch)
  (if (not (fiber-channel? ch))
      (error "fiber-channel-empty?: expected fiber-channel" ch))
  (fx= (fiber-channel-len ch) 0))

;; Zero-allocation fast-path timed send on bounded/unbuffered fiber-channel.
;; Returns #t if sent before `timeout-secs`, `timeout-val` on expiration, or
;; raises immediately if the channel is (or becomes) closed.
(define (fiber-send-timeout! ch val timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-channel? ch))
      (error "fiber-send-timeout!: expected fiber-channel" ch))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-send-timeout!: expected non-negative real timeout" timeout-secs))
  (cond
    ((%ch-closed-seq? ch)
     (error "fiber-send-timeout!: cannot send to closed channel" ch))
    ((fiber-try-send! ch val) #t)
    ((%ch-closed-seq? ch)
     (error "fiber-send-timeout!: cannot send to closed channel" ch))
    ((= timeout-secs 0) timeout-val)
    ((and (fx= (%ch-cap ch) 0) (%worker-ctx? (%carrier-wctx)))
     (let* ((entry (vector (%make-fxatom 0) #f #f val))
            (tbox (cons #f #f))
            (info (vector val entry (%timer-deadline-us timeout-secs) tbox))
            (res (##continuation-capture %ch-unbuf-park-send-timeout-cont! ch info)))
       (if (car tbox)
           (begin
             (%timer-cancel! (car tbox))
             (set-car! tbox #f)))
       (cond
         ((eq? res #t) #t)
         ((eq? res %CH-RETRY)
          (error "fiber-send-timeout!: cannot send to closed channel" ch))
         (else
          (%ch-single-unregister! ch #t entry)
          timeout-val))))
    (else
     (let ((dl-us (%timer-deadline-us timeout-secs)))
       (let loop ((first? #t))
         (cond
           ((%ch-closed-seq? ch)
            (error "fiber-send-timeout!: cannot send to closed channel" ch))
           ((and (not first?) (fiber-try-send! ch val)) #t)
           ((%ch-closed-seq? ch)
            (error "fiber-send-timeout!: cannot send to closed channel" ch))
           ((and (not first?) (fx>= (%timer-now-us) dl-us)) timeout-val)
           ((%worker-ctx? (%carrier-wctx))
            (let* ((entry (cons (%make-fxatom 0) #f))
                   (tbox (cons #f #f))
                   (info (vector #t entry dl-us tbox)))
              (##continuation-capture %ch-single-park-timeout-cont! ch info)
              (if (car tbox)
                  (begin
                    (%timer-cancel! (car tbox))
                    (set-car! tbox #f)))
              (if (pair? (%ch-sel-send-waiters ch))
                  (%ch-single-unregister! ch #t entry))
              (loop #f)))
           (else
            (thread-yield!)
            (loop #f))))))))

;; Zero-allocation fast-path timed receive on bounded/unbuffered fiber-channel.
;; Returns payload (including #f) or #!eof if closed & drained, or `timeout-val`.
(define (fiber-recv-timeout! ch timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-channel? ch))
      (error "fiber-recv-timeout!: expected fiber-channel" ch))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-recv-timeout!: expected non-negative real timeout" timeout-secs))
  (let ((v (fiber-try-recv! ch %CH-EMPTY)))
    (if (not (eq? v %CH-EMPTY))
        v
        (cond
          ((= timeout-secs 0) timeout-val)
          ((and (fx= (%ch-cap ch) 0) (%worker-ctx? (%carrier-wctx)))
           (let* ((entry (vector (%make-fxatom 0) #f %CH-EMPTY #f))
                  (tbox (cons #f #f))
                  (info (vector entry (%timer-deadline-us timeout-secs) tbox))
                  (res (##continuation-capture %ch-unbuf-park-recv-timeout-cont! ch info)))
             (if (car tbox)
                 (begin
                   (%timer-cancel! (car tbox))
                   (set-car! tbox #f)))
             (cond
               ((eq? res %CH-EMPTY)
                (%ch-single-unregister! ch #f entry)
                timeout-val)
               ((eq? res %CH-RETRY) #!eof)
               (else res))))
          (else
           (let ((dl-us (%timer-deadline-us timeout-secs)))
             (let loop ((first? #t))
               (let ((v2 (if first? %CH-EMPTY (fiber-try-recv! ch %CH-EMPTY))))
                 (cond
                   ((not (eq? v2 %CH-EMPTY)) v2)
                   ((and (not first?) (fx>= (%timer-now-us) dl-us)) timeout-val)
                   ((%worker-ctx? (%carrier-wctx))
                    (let* ((entry (cons (%make-fxatom 0) #f))
                           (tbox (cons #f #f))
                           (info (vector #f entry dl-us tbox)))
                      (##continuation-capture %ch-single-park-timeout-cont! ch info)
                      (if (car tbox)
                          (begin
                            (%timer-cancel! (car tbox))
                            (set-car! tbox #f)))
                      (if (pair? (%ch-sel-recv-waiters ch))
                          (%ch-single-unregister! ch #f entry))
                      (loop #f)))
                   (else
                    (thread-yield!)
                    (loop #f)))))))))))

;;;============================================================================
