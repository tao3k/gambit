;;;============================================================================

;;; File: "channel-ring.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Intrusive FIFO Wait Queue, Vyukov Bounded MPMC Ring & Fast-Slot Claims

;;;----------------------------------------------------------------------------
;;; Intrusive Zero-Cons FIFO Wait Queue & Lock-Free Bounded MPMC Channel
;;; + Linearizable Direct Handoff + Zero-Closure Multi-Arg Park Continuations

(define-type %wait-q
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000004
  constructor: %make-wait-q
  predicate: %wait-q?
  (head %wq-head %wq-head-set!)
  (tail %wq-tail %wq-tail-set!))

(define (%wq-empty? q)
  (not (%wq-head q)))

(define (%wq-head-acq q)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___RESULT = ___gc_atomic_slot_load(&___f[1], 1);"
    q)
   (%wq-head q)))

(define (%wq-push! q fk)
  (%fk-next-set! fk #f)
  (let ((t (%wq-tail q)))
    (if (not t)
        (begin
          (%wq-head-set! q fk)
          (%wq-tail-set! q fk))
        (begin
          (%fk-next-set! t fk)
          (%wq-tail-set! q fk)))))

(define (%wq-pop! q)
  (let* ((h (%wq-head q))
         (nxt (%fk-next h)))
    (%fk-next-set! h #f)
    (%wq-head-set! q nxt)
    (if (not nxt)
        (%wq-tail-set! q #f))
    h))

(define-type fiber-channel
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000005
  constructor: %make-fiber-channel
  predicate: fiber-channel?
  (cap          %ch-cap)
  (mask         %ch-mask)        ;; cap-1 when power-of-2, else -1 (exact fxmodulo)
  (buf          %ch-buf)         ;; ring payload slots (GC write-barrier via ##vector-set!)
  (seq          %ch-seq)         ;; per-slot sequence fixnums
  (tail         %ch-tail)        ;; 128B-padded packed (pos << 2) | (rx_wait << 1) | closed
  (head         %ch-head)        ;; 128B-padded packed (pos << 1) | tx_wait
  (rx-waiters   %ch-rx-waiters)  ;; 128B-padded count of parked receivers
  (tx-waiters   %ch-tx-waiters)  ;; 128B-padded count of parked senders
  (lock         %ch-lock)        ;; slow-path wait-lock (and cap==0 rendezvous lock)
  (recv-waiters %ch-recv-waiters)
  (send-waiters %ch-send-waiters)
  (sel-recv-waiters %ch-sel-recv-waiters %ch-sel-recv-waiters-set!)
  (sel-send-waiters %ch-sel-send-waiters %ch-sel-send-waiters-set!))

(define (make-fiber-channel #!optional (capacity 16))
  (if (or (not (fixnum? capacity)) (fx< capacity 0))
      (error "make-fiber-channel: capacity must be a non-negative fixnum" capacity))
  (let* ((is-pow2 (and (fx> capacity 0)
                       (fx= (fxand capacity (fx- capacity 1)) 0)))
         (mask (if is-pow2 (fx- capacity 1) -1))
         (buf (if (fx> capacity 0) (make-vector capacity #f) '#()))
         (seq (if (fx> capacity 0)
                  (let ((v (make-vector capacity 0)))
                    (let loop ((i 0))
                      (if (fx< i capacity)
                          (begin (##vector-set! v i (fxarithmetic-shift-left i 1))
                                 (loop (fx+ i 1)))))
                    v)
                  '#())))
    (%make-fiber-channel
     capacity
     mask
     buf
     seq
     (%make-padded-fxatom 0)
     (%make-padded-fxatom 0)
     (vector 0 #f #f)
     (vector 0 #f)
     (%make-fxatom 0)
     (%make-wait-q #f #f)
     (%make-wait-q #f #f)
     '()
     '())))

;; Zero-seq[] cached-index Single-Producer / Single-Consumer bounded channel.
;; Polymorphic with every fiber-channel operation (send/recv, batch, select,
;; close); stores producer-private cached_head in word 1 of tail and
;; consumer-private cached_tail in word 1 of head (0 extra allocations).
(define (make-fiber-spsc-channel #!optional (capacity 16))
  (if (or (not (fixnum? capacity)) (fx<= capacity 0))
      (error "make-fiber-spsc-channel: capacity must be a positive fixnum" capacity))
  (let* ((is-pow2 (fx= (fxand capacity (fx- capacity 1)) 0))
         (mask (if is-pow2 (fx- capacity 1) -1))
         (buf (make-vector capacity #f))
         (tail-vec (%make-padded-fxatom 0))
         (head-vec (%make-padded-fxatom 0)))
    (##vector-set! tail-vec 1 0)
    (##vector-set! head-vec 1 0)
    (%make-fiber-channel
     capacity
     mask
     buf
     #f
     tail-vec
     head-vec
     (vector 0 #f #f)
     (vector 0 #f)
     (%make-fxatom 0)
     (%make-wait-q #f #f)
     (%make-wait-q #f #f)
     '()
     '())))

(define (fiber-channel-spsc? x)
  (and (fiber-channel? x) (not (%ch-seq x))))

(define (%ch-closed-rlx? ch)
  (not (fx= (fxand (%fxatom-load-rlx (%ch-tail ch)) 1) 0)))

(define (%ch-closed-seq? ch)
  (not (fx= (fxand (%fxatom-load-seq (%ch-tail ch)) 1) 0)))

;; Atomically seal bit 0 of ch.tail with seq_cst ordering so no subsequent
;; sender can claim a ring slot after close and final_tail = (raw_t >> 2)
;; is permanently frozen.
(define (%ch-seal-tail-seq! ch)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[5], ___tVECTOR));
     for (;;) {
       ___WORD ___raw_t = ___INT(___atomic_word_load(___tail_p, 4));
       if (___raw_t & 1) break;
       if (___atomic_word_cas(___tail_p, ___FIX(___raw_t), ___FIX(___raw_t | 1), 4) == ___FIX(___raw_t))
         break;
     }
     ___RESULT = ___VOID;"
    ch)
   (let ((tail-box (%ch-tail ch)))
     (let loop ()
       (let ((raw-t (%fxatom-load-seq tail-box)))
         (if (fx= (fxand raw-t 1) 0)
             (if (not (fx= (%fxatom-cas-seq! tail-box raw-t (fxior raw-t 1)) raw-t))
                 (loop))))))))

;; Atomically set / clear rx_wait bit (bit 1) in ch.tail with seq_cst ordering.
(define (%ch-set-rx-wait-bit! ch)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[5], ___tVECTOR));
     for (;;) {
       ___WORD ___raw_t = ___INT(___atomic_word_load(___tail_p, 4));
       if (___raw_t & 2) break;
       if (___atomic_word_cas(___tail_p, ___FIX(___raw_t), ___FIX(___raw_t | 2), 4) == ___FIX(___raw_t))
         break;
     }
     ___RESULT = ___VOID;"
    ch)
   (let ((tail-box (%ch-tail ch)))
     (let loop ()
       (let ((raw-t (%fxatom-load-seq tail-box)))
         (if (fx= (fxand raw-t 2) 0)
             (if (not (fx= (%fxatom-cas-seq! tail-box raw-t (fxior raw-t 2)) raw-t))
                 (loop))))))))

(define (%ch-clear-rx-wait-bit! ch)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[5], ___tVECTOR));
     for (;;) {
       ___WORD ___raw_t = ___INT(___atomic_word_load(___tail_p, 4));
       if ((___raw_t & 2) == 0) break;
       if (___atomic_word_cas(___tail_p, ___FIX(___raw_t), ___FIX(___raw_t & ~((___WORD)2)), 4) == ___FIX(___raw_t))
         break;
     }
     ___RESULT = ___VOID;"
    ch)
   (let ((tail-box (%ch-tail ch)))
     (let loop ()
       (let ((raw-t (%fxatom-load-seq tail-box)))
         (if (not (fx= (fxand raw-t 2) 0))
             (if (not (fx= (%fxatom-cas-seq! tail-box raw-t (fxand raw-t (fxnot 2))) raw-t))
                 (loop))))))))

;; Atomically set / clear tx_wait bit (bit 0) in ch.head with seq_cst ordering.
(define (%ch-set-tx-wait-bit! ch)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[6], ___tVECTOR));
     for (;;) {
       ___WORD ___raw_h = ___INT(___atomic_word_load(___head_p, 4));
       if (___raw_h & 1) break;
       if (___atomic_word_cas(___head_p, ___FIX(___raw_h), ___FIX(___raw_h | 1), 4) == ___FIX(___raw_h))
         break;
     }
     ___RESULT = ___VOID;"
    ch)
   (let ((head-box (%ch-head ch)))
     (let loop ()
       (let ((raw-h (%fxatom-load-seq head-box)))
         (if (fx= (fxand raw-h 1) 0)
             (if (not (fx= (%fxatom-cas-seq! head-box raw-h (fxior raw-h 1)) raw-h))
                 (loop))))))))

(define (%ch-clear-tx-wait-bit! ch)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[6], ___tVECTOR));
     for (;;) {
       ___WORD ___raw_h = ___INT(___atomic_word_load(___head_p, 4));
       if ((___raw_h & 1) == 0) break;
       if (___atomic_word_cas(___head_p, ___FIX(___raw_h), ___FIX(___raw_h & ~((___WORD)1)), 4) == ___FIX(___raw_h))
         break;
     }
     ___RESULT = ___VOID;"
    ch)
   (let ((head-box (%ch-head ch)))
     (let loop ()
       (let ((raw-h (%fxatom-load-seq head-box)))
         (if (not (fx= (fxand raw-h 1) 0))
             (if (not (fx= (%fxatom-cas-seq! head-box raw-h (fxand raw-h (fxnot 1))) raw-h))
                 (loop))))))))

;; Check whether any receiver is parked in lock-free rx-fast (word 1),
;; lock-free sel-rx-fast (word 2), or slow rwq/select list (word 0).
(define (%ch-rx-any-waiters-seq? ch)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___rxw_base = ___BODY_AS(___f[7], ___tVECTOR);
     ___VOLATILE ___WORD *___rxw_p = ___CAST(___VOLATILE ___WORD*, ___rxw_base);
     ___RESULT = (___gc_atomic_slot_load(___rxw_base + 1, 4) != ___FAL ||
                  ___gc_atomic_slot_load(___rxw_base + 2, 4) != ___FAL ||
                  ___INT(___atomic_word_load(___rxw_p, 4)) > 0)
                 ? ___TRU : ___FAL;"
    ch)
   (fx> (%fxatom-load-seq (%ch-rx-waiters ch)) 0)))

;; Check whether any sender is parked in either lock-free tx-fast (word 1) or swq (word 0).
(define (%ch-tx-any-waiters-seq? ch)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___txw_base = ___BODY_AS(___f[8], ___tVECTOR);
     ___VOLATILE ___WORD *___txw_p = ___CAST(___VOLATILE ___WORD*, ___txw_base);
     ___RESULT = (___gc_atomic_slot_load(___txw_base + 1, 4) != ___FAL ||
                  ___INT(___atomic_word_load(___txw_p, 4)) > 0)
                 ? ___TRU : ___FAL;"
    ch)
   (fx> (%fxatom-load-seq (%ch-tx-waiters ch)) 0)))

;; Lock-free CAS pop of the single-waiter rx-fast slot (word 1 of rx-waiters).
(define (%ch-try-pop-rxfast-c! ch)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___rxw_vec = ___f[7];
     ___WORD *___rxf_p = ___BODY_AS(___rxw_vec, ___tVECTOR) + 1;
     ___SCMOBJ ___rk = ___gc_atomic_slot_load(___rxf_p, 4);
     if (___rk != ___FAL &&
         ___gc_atomic_slot_cas(___ps, ___rxw_vec, ___rxf_p, ___rk, ___FAL, 4,
                               ___EXT(___gc_write_barrier_slow),
                               ___EXT(___gc_satb_barrier_val)) == ___rk) {
       ___RESULT = ___rk;
     } else {
       ___RESULT = ___FAL;
     }"
    ch)
   #f))

;; Lock-free CAS pop of the single-select-waiter slot (word 2 of rx-waiters).
(define (%ch-try-pop-sel-rxfast-c! ch)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___rxw_vec = ___f[7];
     ___WORD *___self_p = ___BODY_AS(___rxw_vec, ___tVECTOR) + 2;
     ___SCMOBJ ___sel = ___gc_atomic_slot_load(___self_p, 4);
     if (___sel != ___FAL &&
         ___gc_atomic_slot_cas(___ps, ___rxw_vec, ___self_p, ___sel, ___FAL, 4,
                               ___EXT(___gc_write_barrier_slow),
                               ___EXT(___gc_satb_barrier_val)) == ___sel) {
       ___RESULT = ___sel;
     } else {
       ___RESULT = ___FAL;
     }"
    ch)
   #f))

;; Lock-free CAS pop of the single-waiter tx-fast slot (word 1 of tx-waiters).
(define (%ch-try-pop-txfast-c! ch)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___txw_vec = ___f[8];
     ___WORD *___txf_p = ___BODY_AS(___txw_vec, ___tVECTOR) + 1;
     ___SCMOBJ ___sk = ___gc_atomic_slot_load(___txf_p, 4);
     if (___sk != ___FAL &&
         ___gc_atomic_slot_cas(___ps, ___txw_vec, ___txf_p, ___sk, ___FAL, 4,
                               ___EXT(___gc_write_barrier_slow),
                               ___EXT(___gc_satb_barrier_val)) == ___sk) {
       ___RESULT = ___sk;
     } else {
       ___RESULT = ___FAL;
     }"
    ch)
   #f))

;; Single-C-block bounded-retry Vyukov ring push (2*pos / 2*pos+1 supports all cap >= 1).
;; Atomically checks closed (bit 0) and reads rx_wait (bit 1) of packed tail =
;; (pos << 2) | (rx_wait << 1) | closed inside the single CAS — zero seq_cst!
;; Returns: 0=pushed & rx_wait==0, 1=pushed & rx_wait==1, 2=full, 3=retry, 6=closed.
(define (%vyukov-try-push-c! ch val)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___cap  = ___INT(___f[1]);
     ___WORD ___mask = ___INT(___f[2]);
     ___SCMOBJ ___buf = ___f[3];
     ___SCMOBJ ___seq = ___f[4];
     ___WORD *___tail_base = ___BODY_AS(___f[5], ___tVECTOR);
     ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___tail_base);
     ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[6], ___tVECTOR));
     ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
     ___SCMOBJ ___val = ___ARG2;
     ___WORD ___res = 3;
     if (___seq == ___FAL) {
       /* Zero-seq[] cached-index SPSC push */
       int ___tries;
       for (___tries = 0; ___tries < 64; ___tries++) {
         ___WORD ___raw_t = ___INT(___atomic_word_load(___tail_p, 0));
         if (___raw_t & 1) { ___res = 6; break; }
         ___WORD ___pos = ___raw_t >> 2;
         ___WORD ___chd = ___INT(___tail_base[1]);
         if (___pos - ___chd >= ___cap) {
           ___chd = ___INT(___atomic_word_load(___head_p, 1)) >> 1;
           ___tail_base[1] = ___FIX(___chd);
           if (___pos - ___chd >= ___cap) { ___res = 2; break; }
         }
         ___WORD ___idx = (___mask >= 0) ? (___pos & ___mask) : (___pos % ___cap);
         ___WORD *___slot = ___buf_p + ___idx;
         if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___val)) {
           ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___val);
         }
         ___WORD_STORE_RELAXED(___slot, ___val);
         ___WORD ___new_t = ((___pos + 1) << 2) | (___raw_t & 2);
         if (___atomic_word_cas(___tail_p, ___FIX(___raw_t), ___FIX(___new_t), 2) == ___FIX(___raw_t)) {
           ___res = (___raw_t & 2) ? 1 : 0;
           break;
         }
       }
     } else {
       ___VOLATILE ___WORD *___seq_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR));
       int ___tries;
       for (___tries = 0; ___tries < 64; ___tries++) {
         ___WORD ___raw_t = ___INT(___atomic_word_load(___tail_p, 0));
         if (___raw_t & 1) {
           ___res = 6;
           break;
         }
         ___WORD ___pos = ___raw_t >> 2;
         ___WORD ___idx = (___mask >= 0) ? (___pos & ___mask) : (___pos % ___cap);
         ___WORD ___s   = ___INT(___atomic_word_load(___seq_p + ___idx, 0));
         ___WORD ___exp = ___pos << 1;
         ___WORD ___dif = ___s - ___exp;
         if (___dif == 0) {
           ___WORD ___new_t = ((___pos + 1) << 2) | (___raw_t & 2);
           if (___atomic_word_cas(___tail_p, ___FIX(___raw_t), ___FIX(___new_t), 0) == ___FIX(___raw_t)) {
             __atomic_thread_fence(__ATOMIC_ACQUIRE);
             ___WORD *___slot = ___buf_p + ___idx;
             if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___val)) {
               ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___val);
             }
             ___WORD_STORE_RELAXED(___slot, ___val);
             ___atomic_word_store(___seq_p + ___idx, ___FIX(___exp + 1), 2);
             ___res = (___raw_t & 2) ? 1 : 0;
             break;
           }
         } else if (___dif < 0) {
           ___WORD ___hp = ___INT(___atomic_word_load(___head_p, 0)) >> 1;
           if (___pos - ___hp < ___cap) {
#if defined(__aarch64__)
             __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
             __asm__ __volatile__(\"pause\");
#endif
             continue;
           }
           ___res = 2;
           break;
         }
       }
     }
     ___RESULT = ___FIX(___res);"
    ch val)
   (let ((tail-box (%ch-tail ch))
         (head-box (%ch-head ch))
         (seq (%ch-seq ch))
         (buf (%ch-buf ch))
         (cap (%ch-cap ch))
         (mask (%ch-mask ch)))
     (if (not seq)
         (let loop ()
           (let ((raw-t (%fxatom-load-rlx tail-box)))
             (if (not (fx= (fxand raw-t 1) 0))
                 6
                 (let* ((pos (fxarithmetic-shift-right raw-t 2))
                        (h (fxarithmetic-shift-right (%fxatom-load-acq head-box) 1)))
                   (if (fx>= (fx- pos h) cap)
                       2
                       (let ((idx (if (fx>= mask 0) (fxand pos mask) (fxmodulo pos cap)))
                             (new-t (fxior (fxarithmetic-shift-left (fx+ pos 1) 2)
                                           (fxand raw-t 2))))
                         (##vector-set! buf idx val)
                         (if (fx= (%fxatom-cas-seq! tail-box raw-t new-t) raw-t)
                             (if (not (fx= (fxand raw-t 2) 0)) 1 0)
                             (loop))))))))
         (let loop ()
           (let ((raw-t (%fxatom-load-rlx tail-box)))
             (if (not (fx= (fxand raw-t 1) 0))
                 6
                 (let* ((pos (fxarithmetic-shift-right raw-t 2))
                        (idx (if (fx>= mask 0) (fxand pos mask) (fxmodulo pos cap)))
                        (s (%vec-fx-load-acq seq idx))
                        (exp (fxarithmetic-shift-left pos 1))
                        (dif (fx- s exp)))
                   (cond
                     ((fx= dif 0)
                      (let ((new-t (fxior (fxarithmetic-shift-left (fx+ pos 1) 2)
                                          (fxand raw-t 2))))
                        (if (fx= (%fxatom-cas-rlx! tail-box raw-t new-t) raw-t)
                            (begin
                              (##vector-set! buf idx val)
                              (%vec-fx-store-seq! seq idx (fx+ exp 1))
                              (if (not (fx= (fxand raw-t 2) 0)) 1 0))
                            (loop))))
                     ((fx< dif 0) 2)
                     (else (loop)))))))))))

(define (%vyukov-try-push! ch val)
  (let loop ()
    (let ((st (%vyukov-try-push-c! ch val)))
      (cond
        ((fx<= st 1) #t)
        ((or (fx= st 2) (fx= st 6)) #f)
        (else (loop))))))

;; Single-C-block bounded-retry Vyukov/SPSC ring pop.
;; Returns item directly, `default` if empty, or `retry-tag` if retry budget hit safepoint.
(define (%vyukov-try-pop-c! ch default retry-tag)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___cap  = ___INT(___f[1]);
     ___WORD ___mask = ___INT(___f[2]);
     ___SCMOBJ ___buf = ___f[3];
     ___SCMOBJ ___seq = ___f[4];
     ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[5], ___tVECTOR));
     ___WORD *___head_base = ___BODY_AS(___f[6], ___tVECTOR);
     ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___head_base);
     ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
     ___SCMOBJ ___res = ___ARG3;
     if (___seq == ___FAL) {
       /* Wait-free zero-CAS SPSC pop via release fetch_add(head, +2) */
       ___WORD ___raw_h0 = ___INT(___atomic_word_load(___head_p, 0));
       ___WORD ___pos = ___raw_h0 >> 1;
       ___WORD ___ctl = ___INT(___head_base[1]);
       if (___pos >= ___ctl) {
         ___WORD ___nt = ___INT(___atomic_word_load(___tail_p, 0)) >> 2;
         if (___pos >= ___nt) {
           ___res = ___ARG2;
         } else {
           __atomic_thread_fence(__ATOMIC_ACQUIRE);
           ___head_base[1] = ___FIX(___nt);
           ___ctl = ___nt;
         }
       }
       if (___pos < ___ctl) {
         ___WORD ___idx = (___mask >= 0) ? (___pos & ___mask) : (___pos % ___cap);
         ___WORD *___slot = ___buf_p + ___idx;
         ___SCMOBJ ___item = ___WORD_LOAD_RELAXED(___slot);
         if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
           ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___FAL);
         }
         ___WORD_STORE_RELAXED(___slot, ___FAL);
         (void)___atomic_uword_fetch_add(___head_p, ___CAST(___WORD, ___FIX(2)), 2);
         ___res = ___item;
       }
     } else {
       ___VOLATILE ___WORD *___seq_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR));
       int ___tries;
       for (___tries = 0; ___tries < 64; ___tries++) {
         ___WORD ___raw_h = ___INT(___atomic_word_load(___head_p, 0));
         ___WORD ___pos = ___raw_h >> 1;
         ___WORD ___idx = (___mask >= 0) ? (___pos & ___mask) : (___pos % ___cap);
         ___WORD ___s   = ___INT(___atomic_word_load(___seq_p + ___idx, 0));
         ___WORD ___exp = (___pos << 1) + 1;
         ___WORD ___dif = ___s - ___exp;
         if (___dif == 0) {
           ___WORD ___new_h = ((___pos + 1) << 1) | (___raw_h & 1);
           if (___atomic_word_cas(___head_p, ___FIX(___raw_h), ___FIX(___new_h), 0) == ___FIX(___raw_h)) {
             __atomic_thread_fence(__ATOMIC_ACQUIRE);
             ___WORD *___slot = ___buf_p + ___idx;
             ___SCMOBJ ___item = ___WORD_LOAD_RELAXED(___slot);
             if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
               ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___FAL);
             }
             ___WORD_STORE_RELAXED(___slot, ___FAL);
             ___atomic_word_store(___seq_p + ___idx, ___FIX((___pos + ___cap) << 1), 2);
             ___res = ___item;
             break;
           }
         } else if (___dif < 0) {
           ___WORD ___tp = ___INT(___atomic_word_load(___tail_p, 0)) >> 2;
           if (___tp > ___pos) {
#if defined(__aarch64__)
             __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
             __asm__ __volatile__(\"pause\");
#endif
             continue;
           }
           ___res = ___ARG2;
           break;
         }
       }
     }
     ___RESULT = ___res;"
    ch default retry-tag)
   (let ((head-box (%ch-head ch))
         (tail-box (%ch-tail ch))
         (seq (%ch-seq ch))
         (buf (%ch-buf ch))
         (cap (%ch-cap ch))
         (mask (%ch-mask ch)))
     (if (not seq)
         (let loop ()
           (let* ((raw-h (%fxatom-load-rlx head-box))
                  (pos (fxarithmetic-shift-right raw-h 1))
                  (t (fxarithmetic-shift-right (%fxatom-load-acq tail-box) 2)))
             (if (fx>= pos t)
                 default
                 (let* ((idx (if (fx>= mask 0) (fxand pos mask) (fxmodulo pos cap)))
                        (item (##vector-ref buf idx))
                        (new-h (fxior (fxarithmetic-shift-left (fx+ pos 1) 1)
                                      (fxand raw-h 1))))
                   (##vector-set! buf idx #f)
                   (if (fx= (%fxatom-cas-seq! head-box raw-h new-h) raw-h)
                       item
                       (begin
                         (##vector-set! buf idx item)
                         (loop)))))))
         (let loop ()
           (let* ((raw-h (%fxatom-load-rlx head-box))
                  (pos (fxarithmetic-shift-right raw-h 1))
                  (idx (if (fx>= mask 0) (fxand pos mask) (fxmodulo pos cap)))
                  (s (%vec-fx-load-acq seq idx))
                  (exp (fx+ (fxarithmetic-shift-left pos 1) 1))
                  (dif (fx- s exp)))
             (cond
               ((fx= dif 0)
                (let ((new-h (fxior (fxarithmetic-shift-left (fx+ pos 1) 1)
                                    (fxand raw-h 1))))
                  (if (fx= (%fxatom-cas-rlx! head-box raw-h new-h) raw-h)
                      (let ((item (##vector-ref buf idx)))
                        (##vector-set! buf idx #f)
                        (%vec-fx-store-seq! seq idx (fxarithmetic-shift-left (fx+ pos cap) 1))
                        item)
                      (loop))))
               ((fx< dif 0) default)
               (else (loop)))))))))

(define (%vyukov-try-pop-or! ch default)
  (let loop ()
    (let ((res (%vyukov-try-pop-c! ch default %CH-RETRY)))
      (if (eq? res %CH-RETRY)
          (loop)
          res))))

;; Drain any pre-close committed or in-flight buffered items before reporting #!eof.
;; Because ch.tail is sealed atomically to (final_tail << 2) | (rx_wait << 1) | 1,
;; head_pos < final_tail proves a pre-close sender claimed slot `head_pos` and is committing seq[idx].
(define (%ch-drain-closed-or-eof! ch)
  (let ((final-tail (fxarithmetic-shift-right (%fxatom-load-acq (%ch-tail ch)) 2)))
    (let loop ((spins 0))
      (let ((item (%vyukov-try-pop-or! ch %CH-EMPTY)))
        (if (not (eq? item %CH-EMPTY))
            (begin
              (if (not (fx= (fxand (%fxatom-load-rlx (%ch-head ch)) 1) 0))
                  (%ch-wake-one-sender! ch))
              item)
            (if (fx>= (fxarithmetic-shift-right (%fxatom-load-acq (%ch-head ch)) 1) final-tail)
                #!eof
                (if (fx< spins 16)
                    (loop (fx+ spins 1))
                    (begin
                      (thread-yield!)
                      (loop 0)))))))))

;; Attempt atomic one-shot wake/signal on a select waiter entry `(state-atom . fk)`.
;; State machine:
;;   0 = REGISTERING  -> CAS 0 -> 3 (EARLY_SIGNAL; registering fiber aborts cleanly)
;;   1 = PARKED       -> CAS 1 -> 2 (CLAIMED; wakes fk at most once)
;;   2 = CLAIMED / 3 = EARLY_SIGNAL -> already signaled (returns #f so caller wakes next)
(define (%ch-sel-wake-entry! entry)
  (let ((state (car entry)))
    (let loop ()
      (let ((s (%fxatom-load-seq state)))
        (cond
          ((fx= s 1)
           (if (fx= (%fxatom-cas-seq! state 1 2) 1)
               (let ((fk (cdr entry)))
                 (%fk-val-set! fk #t)
                 (%wake-fk! fk)
                 #t)
               (loop)))
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! state 0 3) 0)
               #t
               (loop)))
          (else #f))))))

;; Attempt atomic one-shot wake/signal on a compact vector select waiter
;; `#(state fk fast-mask)` popped from lock-free `sel-rxf` (word 2 of rx-waiters).
;; Same 4-state machine: 0->3 (EARLY_SIGNAL), 1->2 (CLAIMED, wakes fk once).
(define (%ch-sel-wake-vec-entry! entry)
  (let loop ()
    (let ((s (%fxatom-load-seq entry)))
      (cond
        ((fx= s 1)
         (if (fx= (%fxatom-cas-seq! entry 1 2) 1)
             (let ((fk (##vector-ref entry 1)))
               (%fk-val-set! fk #t)
               (%wake-fk! fk)
               #t)
             (loop)))
        ((fx= s 0)
         (if (fx= (%fxatom-cas-seq! entry 0 3) 0)
             #t
             (loop)))
        (else #f)))))

;; Slow-path wakeups (called only when rx-fast/sel-rxf/tx-fast occupied or waiter count > 0).
;; Wakes the popped peer immediately before tail-calling the reciprocal wakeup
;; so deep MPMC wakeup cascades execute in strictly O(1) stack space without
;; pinning continuation frames or delaying peer handoff.
(define (%ch-wake-one-receiver! ch)
  (let ((spsc? (not (%ch-seq ch)))
        (rk (%ch-try-pop-rxfast-c! ch)))
    (if rk
        (if spsc?
            ;; Strict SPSC ownership: never pop head on producer thread; let consumer pop
            (begin
              (%fk-val-set! rk %CH-RETRY)
              (%wake-fk! rk))
            (let ((item (%vyukov-try-pop-or! ch %CH-EMPTY)))
              (if (not (eq? item %CH-EMPTY))
                  (begin
                    (%fk-val-set! rk item)
                    (%wake-fk! rk)
                    (if (%ch-tx-any-waiters-seq? ch)
                        (%ch-wake-one-sender! ch)))
                  (begin
                    (%fk-val-set! rk %CH-RETRY)
                    (%wake-fk! rk)))))
        (let ((sel-fast (%ch-try-pop-sel-rxfast-c! ch)))
          (if sel-fast
              (if (and (not (%ch-sel-wake-vec-entry! sel-fast))
                       (%ch-rx-any-waiters-seq? ch))
                  (%ch-wake-one-receiver! ch))
              (let ((lock (%ch-lock ch))
                    (rwq (%ch-recv-waiters ch))
                    (rxw (%ch-rx-waiters ch))
                    (rk2 #f)
                    (sel #f)
                    (sel-vec #f)
                    (item %CH-EMPTY))
                (%spin-lock! lock)
                (cond
                  ((not (%wq-empty? rwq))
                   (set! rk2 (%wq-pop! rwq))
                   (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))
                   (if (not spsc?)
                       (set! item (%vyukov-try-pop-or! ch %CH-EMPTY))))
                  ((pair? (%ch-sel-recv-waiters ch))
                   (let ((s (%ch-sel-recv-waiters ch)))
                     (set! sel (car s))
                     (%ch-sel-recv-waiters-set! ch (cdr s))
                     (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))))
                  (else
                   ;; No rwq or select list waiters: clear rx_wait bit then Dekker re-check BOTH rxf and sel-rxf
                   (%ch-clear-rx-wait-bit! ch)
                   (let ((rk3 (%ch-try-pop-rxfast-c! ch)))
                     (if rk3
                         (begin
                           (set! rk2 rk3)
                           (if (not spsc?)
                               (set! item (%vyukov-try-pop-or! ch %CH-EMPTY))))
                         (let ((sv (%ch-try-pop-sel-rxfast-c! ch)))
                           (if sv (set! sel-vec sv)))))))
                (%spin-unlock! lock)
                (cond
                  (rk2
                   (if (not (eq? item %CH-EMPTY))
                       (begin
                         (%fk-val-set! rk2 item)
                         (%wake-fk! rk2)
                         (if (%ch-tx-any-waiters-seq? ch)
                             (%ch-wake-one-sender! ch)))
                       (begin
                         (%fk-val-set! rk2 %CH-RETRY)
                         (%wake-fk! rk2))))
                  (sel-vec
                   (if (and (not (%ch-sel-wake-vec-entry! sel-vec))
                            (%ch-rx-any-waiters-seq? ch))
                       (%ch-wake-one-receiver! ch)))
                  (sel
                   (if (and (not (%ch-sel-wake-entry! sel))
                            (%ch-rx-any-waiters-seq? ch))
                       (%ch-wake-one-receiver! ch))))))))))

(define (%ch-wake-one-sender! ch)
  (let ((spsc? (not (%ch-seq ch)))
        (sk (%ch-try-pop-txfast-c! ch)))
    (if sk
        (if (and (not spsc?) (not (%ch-closed-rlx? ch)) (%vyukov-try-push! ch (%fk-val sk)))
            (begin
              (%fk-val-set! sk #t)
              (%wake-fk! sk)
              (if (%ch-rx-any-waiters-seq? ch)
                  (%ch-wake-one-receiver! ch)))
            (begin
              (%fk-val-set! sk %CH-RETRY)
              (%wake-fk! sk)))
        (let ((lock (%ch-lock ch))
              (swq (%ch-send-waiters ch))
              (txw (%ch-tx-waiters ch))
              (sk2 #f)
              (sel #f)
              (pushed? #f))
          (%spin-lock! lock)
          (cond
            ((not (%wq-empty? swq))
             (set! sk2 (%wq-pop! swq))
             (%fxatom-set-seq! txw (fx- (##vector-ref txw 0) 1))
             (if (and (not spsc?) (not (%ch-closed-rlx? ch)))
                 (set! pushed? (%vyukov-try-push! ch (%fk-val sk2)))))
            ((pair? (%ch-sel-send-waiters ch))
             (let ((s (%ch-sel-send-waiters ch)))
               (set! sel (car s))
               (%ch-sel-send-waiters-set! ch (cdr s))
               (%fxatom-set-seq! txw (fx- (##vector-ref txw 0) 1))))
            (else
             ;; No swq or select waiters: clear tx_wait bit then Dekker re-check txf
             (%ch-clear-tx-wait-bit! ch)
             (let ((sk3 (%ch-try-pop-txfast-c! ch)))
               (if sk3
                   (begin
                     (set! sk2 sk3)
                     (if (and (not spsc?) (not (%ch-closed-rlx? ch)))
                         (set! pushed? (%vyukov-try-push! ch (%fk-val sk2)))))))))
          (%spin-unlock! lock)
          (cond
            (sk2
             (if pushed?
                 (begin
                   (%fk-val-set! sk2 #t)
                   (%wake-fk! sk2)
                   (if (%ch-rx-any-waiters-seq? ch)
                       (%ch-wake-one-receiver! ch)))
                 (begin
                   (%fk-val-set! sk2 %CH-RETRY)
                   (%wake-fk! sk2))))
            (sel
             (if (and (not (%ch-sel-wake-entry! sel))
                      (%ch-tx-any-waiters-seq? ch))
                 (%ch-wake-one-sender! ch))))))))
