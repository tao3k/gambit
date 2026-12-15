(##define-macro (macro-add-thread-to-run-queue-of-current-processor-preferably! thread)
  `(##add-thread-to-run-queue-of-current-processor-preferably-out-of-line! ,thread))

(define-prim (##add-thread-to-run-queue-of-some-processor-out-of-line! thread)

  (##declare (not interrupts-enabled))

  (define (add-to-current-processor!)
    (macro-add-thread-to-run-queue-of-current-processor! thread)
    (macro-notify-idle-after-local-enqueue! (macro-current-processor)))

  (define (add-balanced-p2c!)
    (let ((np (##current-vm-processor-count)))
      (if (##fx<= np 1)
          (add-to-current-processor!)
          (let* ((self-id (##current-processor-id))
                 (pick
                  (##c-code
                   "___WORD np = ___INT(___ARG1);
                    ___WORD sid = ___INT(___ARG2);
                    ___WORD span = np - 1;
                    unsigned int cur = ___ps->mem.spawn_cursor_++;
                    ___WORD rot = (sid + 1 + ___CAST(___WORD, cur % ___CAST(unsigned int, span))) % np;
                    if (np <= ___WORD_WIDTH) {
                      ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
                      ___UWORD valid = (np == ___WORD_WIDTH)
                        ? ~___CAST(___UWORD, 0)
                        : ((___CAST(___UWORD, 1) << np) - ___CAST(___UWORD, 1));
                      ___UWORD mask = ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&vm->mem.runq_nonempty_mask_));
                      ___UWORD empty = valid & ~mask & ~(___CAST(___UWORD, 1) << sid);
                      if (empty != 0) {
                        ___UWORD hi = empty >> rot;
                        ___UWORD bits = (hi != 0) ? hi : empty;
                        ___WORD off = (hi != 0) ? rot : 0;
                        int bit;
                        #if defined(__GNUC__) || defined(__clang__)
                        #if ___WORD_WIDTH == 64
                        bit = __builtin_ctzll(___CAST(unsigned long long, bits));
                        #else
                        bit = __builtin_ctz(___CAST(unsigned int, bits));
                        #endif
                        #else
                        bit = 0;
                        while ((bits & 1u) == 0u) { bits >>= 1; bit++; }
                        #endif
                        ___RESULT = ___FIX(off + bit);
                      } else {
                        ___RESULT = ___FIX(-1 - rot);
                      }
                    } else {
                      ___RESULT = ___FIX(-1 - rot);
                    }"
                   np self-id)))
            (if (##fx>= pick 0)
                (let* ((p1 (##processor pick))
                       (id2 (let ((nxt (##fx+ pick 1)))
                              (let ((c (if (##fx>= nxt np) 0 nxt)))
                                (if (##fx= c self-id)
                                    (let ((c2 (##fx+ c 1)))
                                      (if (##fx>= c2 np) 0 c2))
                                    c))))
                       (p2 (##processor id2)))
                  (cond ((macro-trylock-processor! p1)
                         (macro-processor-runq-insert! p1 thread)
                         (macro-unlock-processor! p1)
                         (macro-notify-idle-after-local-enqueue! (macro-current-processor)))
                        ((and (##not (##eq? p2 p1))
                              (macro-trylock-processor! p2))
                         (macro-processor-runq-insert! p2 thread)
                         (macro-unlock-processor! p2)
                         (macro-notify-idle-after-local-enqueue! (macro-current-processor)))
                        (else
                         (add-to-current-processor!))))
                (let* ((id1 (##fx- -1 pick))
                       (id2 (let ((nxt (##fx+ id1 1)))
                              (let ((c (if (##fx>= nxt np) 0 nxt)))
                                (if (##fx= c self-id)
                                    (let ((c2 (##fx+ c 1)))
                                      (if (##fx>= c2 np) 0 c2))
                                    c))))
                       (p1 (##processor id1))
                       (p2 (##processor id2))
                       (first (if (##not (macro-processor-runq-nonempty? p1))
                                  p1
                                  (if (##not (macro-processor-runq-nonempty? p2))
                                      p2
                                      p1)))
                       (second (if (##eq? first p1) p2 p1)))
                  (cond ((macro-trylock-processor! first)
                         (macro-processor-runq-insert! first thread)
                         (macro-unlock-processor! first)
                         (macro-notify-idle-after-local-enqueue! (macro-current-processor)))
                        ((and (##not (##eq? second first))
                              (macro-trylock-processor! second))
                         (macro-processor-runq-insert! second thread)
                         (macro-unlock-processor! second)
                         (macro-notify-idle-after-local-enqueue! (macro-current-processor)))
                        (else
                         (add-to-current-processor!)))))))))

  (let ((pinned (macro-thread-pinned thread)))
    (if pinned
        (begin
          ;; the thread is pinned to a processor, so add it to that run queue
          (let ((processor pinned))
            (macro-lock-processor! processor)
            (macro-processor-runq-insert! processor thread)
            (macro-unlock-processor! processor)
            (##wait-abort! processor)))
        (let ((vm (macro-current-vm)))
          (if (or (##fx<= (macro-vm-idle-processor-count-acquire vm) 0)
                  (##not (macro-trylock-current-vm!)))
              (add-balanced-p2c!)
              (let ((processor (macro-processor-deq-head vm)))
                (if (##eq? processor vm)
                    (begin
                      ;; no processor is currently idle
                      (macro-unlock-current-vm!)
                      (add-balanced-p2c!))
                    (begin
                      ;; a processor that is currently idle was found
                      (macro-processor-deq-remove! processor)
                      (macro-processor-deq-init! processor)
                      (macro-vm-idle-processor-count-release-set!
                       vm
                       (##fx- (macro-vm-idle-processor-count vm) 1))
                      (macro-unlock-current-vm!)
                      (macro-lock-processor! processor)
                      (macro-processor-runq-insert! processor thread)
                      (macro-unlock-processor! processor)
                      (##wait-abort-no-remove! processor)))))))))

(##define-macro (macro-add-thread-to-run-queue-of-some-processor! thread)
  `(##add-thread-to-run-queue-of-some-processor-out-of-line! ,thread))

;;;----------------------------------------------------------------------------

;; The procedure ##thread-lock-remove-btq-toq! acquires the low-level
;; lock of a thread and also removes the thread from any blocked
;; thread queue (processor run queue, mutex or condition variable) and
;; timeout queue containing the thread.

(define-prim (##thread-lock-remove-btq-toq! thread proc arg1)

  (##declare (not interrupts-enabled))

  (let try-again ()

    (define (continue)

      ;; Remove thread from any timeout queue.

      (let ((toq (macro-thread-toq-container thread)))
        (if toq
            (begin
              (macro-lock-toq! toq)
              (##toq-remove! thread) ;; remove thread from toq
              (macro-unlock-toq! toq))))

      ;; The helper owns the lock until the decision callback returns.  The
      ;; callback updates locked thread/queue state and returns an action;
      ;; it must not dispatch user code or release the lock itself.
      (let ((result (proc arg1)))
        (macro-unlock-thread! thread)
        result))

    ;; acquire low-level lock of thread
    (macro-lock-thread! thread)

    ;; Remove thread from any blocked thread queue (run queue, mutex or
    ;; condition variable).

    (let ((btq (macro-thread-btq-container thread)))
      (if (##not btq)

          (continue)

          (if (macro-processor? btq)

              (begin

                ;; The blocked thread queue is the run queue of a processor.

                (macro-lock-processor! btq)
                (macro-processor-runq-remove! btq thread) ;; remove thread from btq
                (macro-unlock-processor! btq)

                (continue))

              (begin

                ;; The blocked thread queue is a mutex or condition variable.

                ;; To prevent cross-locking, the mutex or condition
                ;; variable must be acquired using a trylock.

                (if (##not (macro-trylock-btq! btq))

                    (begin

                      ;; release low-level lock of thread
                      (macro-unlock-thread! thread)

                      (try-again))

                    (begin

                      (##btq-remove! thread) ;; remove thread from btq

                      ;; release low-level lock of mutex or condition variable
                      (macro-unlock-btq! btq)

                      (continue)))))))))

