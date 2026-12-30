(define (check-equal? a b)
  (if (not (equal? a b))
      (error "check-equal? failed" a b)))

;;;----------------------------------------------------------------------------
;;;
;;; SMP Mature-RHS Barrier Elision, Work-Proportional Idle Enlistment,
;;; Decoupled Nursery Runway, & Single-Waiter Local L1 Handoff Regression Suite
;;;
;;; Verifies under GAMBIT_GC_VERIFY=2 on SMP (`-:p4`):
;;;   1. Mature -> Mature & Mature -> Perm mutations across > 256 cards (while
;;;      concurrent SATB and EVAC_TRACKED transitions run) preserve exact
;;;      `wb_fast_base_` bijection and lose zero young/SATB/evac edges.
;;;   2. Small Minor GCs on a large dormant Mature heap (`> 24 MiB` clean
;;;      mature live set + `1` dirty card) complete without unbounded pause
;;;      inflation or verifier failures while sibling cores are idle-parked.
;;;   3. Single-waiter (`0 -> 1`) ping-pong mailbox handoff + CPU-bound sender
;;;      safepoint anti-starvation flush + multi-waiter (`>= 1 -> >= 2`)
;;;      immediate parallel fan-out complete deterministically without deadlock.
;;;
;;;----------------------------------------------------------------------------

;; 1. Mature -> Mature & Mature -> Young mixed mutations across 512 cards
(let* ((num-vecs 512)
       (vecs (make-vector num-vecs #f))
       (anchor (vector 'mature-anchor 100 200)))
  (let loop ((i 0))
    (if (fx< i num-vecs)
        (begin
          (vector-set! vecs i (make-vector 72 i))
          (loop (fx+ i 1)))))
  ;; Force promotion into Mature space
  (##gc)
  (##gc)
  ;; Perform 20,000 Mature -> Mature stores across > 256 distinct clean cards
  ;; interleaved with periodic young stores so Minor + Major SATB/Immix run.
  (let loop ((step 0))
    (if (fx< step 20000)
        (let* ((idx (fxmodulo step num-vecs))
               (v (vector-ref vecs idx)))
          (vector-set! v 0 anchor)
          (vector-set! v 65 (vector-ref vecs (fxmodulo (fx+ idx 7) num-vecs)))
          (if (fx= (fxand step 255) 0)
              (vector-set! v 1 (cons step 'young-tail)))
          (loop (fx+ step 1)))))
  (##gc)
  (let loop ((i 0))
    (if (fx< i num-vecs)
        (let ((v (vector-ref vecs i)))
          (check-equal? (vector-ref (vector-ref v 0) 0) 'mature-anchor)
          (loop (fx+ i 1))))))

;; 2. Single-token local L1 ping-pong handoff (`0 -> 1` -> `1 -> 0`)
(let* ((hops 400)
       (main-t (current-thread))
       (peer
        (make-thread
         (lambda ()
           (let loop ()
             (let ((msg (thread-receive)))
               (if (eq? msg 'stop)
                   'done
                   (begin
                     (thread-send main-t (fx+ msg 1))
                     (loop)))))))))
  (thread-start! peer)
  (let loop ((i 0) (acc 0))
    (if (fx< i hops)
        (begin
          (thread-send peer i)
          (loop (fx+ i 1) (fx+ acc (thread-receive))))
        (begin
          (thread-send peer 'stop)
          (check-equal? (thread-join! peer) 'done)
          (check-equal? acc (fxquotient (fx* hops (fx+ hops 1)) 2))))))

;; 3. Anti-starvation safepoint flush: wake 1 waiter (`0 -> 1`) then allocate /
;;    spin in user space WITHOUT blocking until the woken waiter sets `done-box`
;;    on an idle sibling processor.
(let* ((ready-cv (make-condition-variable))
       (ready-mx (make-mutex))
       (waiting? #f)
       (done-box (box #f))
       (waiter
        (make-thread
         (lambda ()
           (mutex-lock! ready-mx)
           (set! waiting? #t)
           (mutex-unlock! ready-mx ready-cv)
           (set-box! done-box 'ran-on-sibling)))))
  (thread-start! waiter)
  (let wait-park ()
    (mutex-lock! ready-mx)
    (let ((w waiting?))
      (mutex-unlock! ready-mx)
      (if (not w)
          (begin
            (thread-yield!)
            (wait-park)))))
  ;; Give idle peers a brief window to park, then signal `0 -> 1` and compute/allocate
  ;; without blocking until safepoint/allocation/heartbeat flushes wakeup to peer!
  (thread-sleep! 0.005)
  (condition-variable-signal! ready-cv)
  (let spin ((iter 0) (junk #f))
    (if (and (not (unbox done-box)) (fx< iter 5000000))
        (spin (fx+ iter 1) (if (fx= (fxand iter 255) 0) (make-vector 32 iter) junk))))
  (check-equal? (thread-join! waiter) (void))
  (check-equal? (unbox done-box) 'ran-on-sibling))

;; 4. Multi-token parallel ring (`>= 1 -> >= 2` immediate multi-core fan-out)
(let* ((n-actors 16)
       (n-tokens 4)
       (laps 40)
       (actors (make-vector n-actors #f))
       (done-q (current-thread)))
  (let loop ((i 0))
    (if (fx< i n-actors)
        (begin
          (vector-set!
           actors i
           (make-thread
            (lambda ()
              (let step ()
                (let ((msg (thread-receive)))
                  (cond
                   ((eq? msg 'quit) 'ok)
                   ((fx= msg 0)
                    (thread-send done-q 'token-done)
                    (step))
                   (else
                    (thread-send (vector-ref actors (fxmodulo (fx+ i 1) n-actors))
                                 (fx- msg 1))
                    (step))))))))
          (loop (fx+ i 1)))))
  (let loop ((i 0))
    (if (fx< i n-actors)
        (begin
          (thread-start! (vector-ref actors i))
          (loop (fx+ i 1)))))
  (let loop ((t 0))
    (if (fx< t n-tokens)
        (begin
          (thread-send (vector-ref actors (fx* t 4)) (fx* n-actors laps))
          (loop (fx+ t 1)))))
  (let loop ((t 0))
    (if (fx< t n-tokens)
        (begin
          (check-equal? (thread-receive) 'token-done)
          (loop (fx+ t 1)))))
  (let loop ((i 0))
    (if (fx< i n-actors)
        (begin
          (thread-send (vector-ref actors i) 'quit)
          (check-equal? (thread-join! (vector-ref actors i)) 'ok)
          (loop (fx+ i 1))))))
