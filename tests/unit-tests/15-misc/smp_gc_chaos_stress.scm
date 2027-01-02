(include "#.scm")

;;; High-pressure multi-domain GC + SMP chaos stress suite.
;;; Simultaneously exercises 6 adversarial worker roles across Minor GC,
;;; Concurrent Yuasa SATB Major GC, Immix hole recycling, selective evacuation,
;;; mature shrink, weak-table resurrection, still-hint overflow, continuations,
;;; thread interrupts/termination, and live online VM processor resizing (##cvmr).

(define (make-lcg seed)
  (let ((state (box (fxand seed #x3fffffff))))
    (lambda (bound)
      (let ((next (fxand (fxwrap+ (fxwrap* (unbox state) 1103515245) 12345) #x3fffffff)))
        (set-box! state next)
        (fxmodulo next bound)))))

(define (churn-alloc! rounds)
  (let loop ((i 0) (acc 0))
    (if (fx< i rounds)
        (let ((v (make-vector 64 i)))
          (loop (fx+ i 1) (fx+ acc (vector-ref v 0))))
        acc)))

(define-type chaos-rec id: 9f4d7b21-8c3e-4e1a-b2d6-7c8a9b0e1f23
  tag payload aux)

(let* ((orig-procs (##current-vm-processor-count))
       (max-procs (min 6 (max 1 (##cpu-count))))
       (stop-flag (box #f))
       (err-box (box #f))
       ;; Shared mature permutation ring (600 unique payloads conserved under chaos).
       (n-ring 600)
       (ring-a (make-vector n-ring #f))
       (ring-b (make-vector n-ring #f))
       (ring-boxes (make-vector n-ring #f))
       (ring-recs (make-vector n-ring #f))
       ;; Weak-value resurrection harness (physically interleaved with live pins).
       (wv-tbl (make-table test: eq? weak-values: #t))
       (wk-tbl (make-table test: eq? weak-keys: #t))
       (wb-tbl (make-table test: eq? weak-keys: #t weak-values: #t))
       (interleaved (make-vector 300 #f))
       (resurrected-vec (make-vector 150 #f))
       (resurrected-seen (make-vector 150 #f))
       (dead-v-box (box (vector 'chaos-dead-val 999)))
       (dead-k-box (box (vector 'chaos-dead-key 888)))
       (will-fired (box 0))
       (mature-will-box (box (vector 'chaos-mature-will 777)))
       ;; Mature shrink targets.
       (n-shrink 180)
       (shrink-vecs (make-vector n-shrink #f))
       (shrink-u8s (make-vector n-shrink #f))
       (shrink-saved (make-vector n-shrink #f))
       ;; Large >64 KiB pointer-bearing & leaf still objects (>64 to overflow hints).
       (n-stills 76)
       (ptr-stills (make-vector n-stills #f))
       (leaf-stills (make-vector n-stills #f)))

  ;; --- Initialize baseline mature state ---
  (let init-ring ((i 0))
    (when (fx< i n-ring)
      (let ((p (vector 'chaos-item i (cons i (fx* i 13)))))
        (vector-set! ring-a i p)
        (vector-set! ring-boxes i (box (cons 'bx i)))
        (vector-set! ring-recs i (make-chaos-rec i (list 'rec i) #f)))
      (init-ring (fx+ i 1))))

  (table-set! wv-tbl 'dead-v (unbox dead-v-box))
  (table-set! wk-tbl (unbox dead-k-box) 'dead-k-val)
  (table-set! wb-tbl (unbox dead-k-box) (unbox dead-v-box))
  (let init-weak ((k 0))
    (when (fx< k 150)
      (let ((pin (vector 'chaos-pin k))
            (obj (vector 'chaos-res k)))
        (vector-set! interleaved (fx* k 2) pin)
        (vector-set! interleaved (fx+ (fx* k 2) 1) obj)
        (table-set! wv-tbl k obj))
      (init-weak (fx+ k 1))))

  (make-will (unbox mature-will-box)
             (lambda (obj)
               (set-box! will-fired (fx+ (unbox will-fired) 1))))

  (let init-shrink ((i 0))
    (when (fx< i n-shrink)
      (let ((v (make-vector 200 i))
            (u (make-u8vector 512 (fxmodulo i 251))))
        (vector-set! v 180 (vector 'shrink-tail i (fx+ i 17)))
        (vector-set! shrink-vecs i v)
        (vector-set! shrink-u8s i u))
      (init-shrink (fx+ i 1))))

  ;; Allocate 76 pointer-bearing still vectors (9000 words ~ 72 KiB each) +
  ;; 76 leaf u8vector stills (72 KiB each) to overflow the 64-entry still hint log.
  (let init-stills ((i 0))
    (when (fx< i n-stills)
      (vector-set! ptr-stills i (make-vector 9000 i))
      (vector-set! leaf-stills i (make-u8vector 73728 (fxmodulo i 251)))
      (init-stills (fx+ i 1))))

  ;; Baseline Full GC promotes all structures into mature space cleanly.
  (##gc)

  ;; Drop strong references to dead weak entries, interleaved odd slots, and will.
  (set-box! dead-v-box #f)
  (set-box! dead-k-box #f)
  (set-box! mature-will-box #f)
  (let drop-odd ((k 0))
    (when (fx< k 150)
      (vector-set! interleaved (fx+ (fx* k 2) 1) #f)
      (drop-odd (fx+ k 1))))

  ;; --- Launch 6 simultaneous chaos roles ---
  (let* ((run-role
          (lambda (thunk)
            (thread-start!
             (make-thread
              (lambda ()
                (with-exception-catcher
                 (lambda (e)
                   (set-box! err-box e)
                   (set-box! stop-flag #t))
                 thunk))))))
         ;; Role 2 (on single-core UP mode, yield once immediately after starting
         ;; weak-worker so Gambit's LIFO ready queue does not run storm/shuffler
         ;; threads into a synchronous Full GC before weak-worker's first turn;
         ;; on SMP all 6 roles execute concurrently from t=0 across 150 rounds).
         (weak-worker
          (let ((t
                 (run-role
                  (lambda ()
                    (let loop ((i 0))
                      (when (and (fx< i 150) (not (unbox stop-flag)))
                        ;; Resurrect interleaved weak value directly into already-black array.
                        (let ((r (table-ref wv-tbl i #f)))
                          (when r
                            (vector-set! resurrected-vec i r)
                            (vector-set! resurrected-seen i #t)))
                        ;; Add/drop transient weak entries and young wills to stress rehash + sweeps.
                        (table-set! wk-tbl (list 'young-wk i) (vector 'yv i))
                        (make-will (list 'young-will i) (lambda (x) #f))
                        (churn-alloc! 120)
                        (thread-yield!)
                        (loop (fx+ i 1))))))))
            (when (fx<= orig-procs 1)
              (thread-yield!))
            t))

         ;; Role 1 (3 threads): Concurrent SATB pointer-transfer + CAS + range-move chaos.
         (shufflers
          (let loop ((w 0) (acc '()))
            (if (fx= w 3)
                acc
                (let ((lo (fx* w 200))
                      (hi (fx* (fx+ w 1) 200))
                      (rng (make-lcg (fx+ 101 (fx* w 997)))))
                  (loop (fx+ w 1)
                        (cons
                         (run-role
                          (lambda ()
                            (let round ((r 0))
                              (when (and (fx< r 8) (not (unbox stop-flag)))
                                (let iloop ((i lo))
                                  (when (fx< i hi)
                                    (if (fx= (fxmodulo r 2) 0)
                                        (let ((obj (vector-ref ring-a i)))
                                          (##vector-cas! ring-b i obj #f)
                                          (vector-set! ring-a i #f))
                                        (let ((obj (vector-ref ring-b i)))
                                          (##vector-cas! ring-a i obj #f)
                                          (vector-set! ring-b i #f)))
                                    ;; Mutate mature boxes and records with young allocations.
                                    (set-box! (vector-ref ring-boxes i)
                                              (cons (fx+ r i) (make-vector 4 i)))
                                    (chaos-rec-aux-set! (vector-ref ring-recs i)
                                                        (list 'aux r i (rng 1000)))
                                    (when (fx= (fxmodulo i 25) 0)
                                      (churn-alloc! 80))
                                    (iloop (fx+ i 1))))
                                (thread-yield!)
                                (round (fx+ r 1))))))
                         acc))))))

         ;; Role 3: Mature in-place shrink + 76-still hint-log overflow chaos.
         (shrink-still-worker
          (run-role
           (lambda ()
             (let loop ((i 0))
               (when (and (fx< i n-shrink) (not (unbox stop-flag)))
                 (let* ((v (vector-ref shrink-vecs i))
                        (u (vector-ref shrink-u8s i))
                        (tail (vector-ref v 180)))
                   (vector-set! shrink-saved i tail)
                   (##vector-shrink! v (fx+ 8 (fxmodulo i 40)))
                   (##u8vector-shrink! u (fx+ 16 (fxmodulo (fx* i 13) 128))))
                 ;; Dirty all 76 mature pointer-bearing stills (>64 hint cap) with young objects!
                 (when (fx< i n-stills)
                   (let ((sv (vector-ref ptr-stills i)))
                     (vector-set! sv 0 (list 'still-young-0 i))
                     (vector-set! sv 4500 (vector 'still-young-mid i))
                     (vector-set! sv 8999 (cons 'still-young-end i))))
                 (when (fx= (fxmodulo i 15) 0)
                   (churn-alloc! 150))
                 (loop (fx+ i 1))))
             ;; Repeatedly dirty mature stills across active Concurrent SATB rounds
             ;; so gc_still_mark_dirty overlaps ___STILL_MAJOR_MARK_BIT!
             (let sround ((r 0))
               (when (and (fx< r 6) (not (unbox stop-flag)))
                 (let si ((i 0))
                   (when (fx< i n-stills)
                     (let ((sv (vector-ref ptr-stills i)))
                       (vector-set! sv 0 (list 'still-young-0 i))
                       (vector-set! sv 4500 (vector 'still-young-mid i))
                       (vector-set! sv 8999 (cons 'still-young-end i)))
                     (si (fx+ i 1))))
                 (churn-alloc! 200)
                 (thread-yield!)
                 (sround (fx+ r 1)))))))

         ;; Role 4: Continuation capture/throw + exceptions + thread-interrupt/terminate chaos.
         (cont-worker
          (run-role
           (lambda ()
             (let loop ((i 0))
               (when (and (fx< i 120) (not (unbox stop-flag)))
                 ;; Nested call/cc + dynamic-wind + exception catch across allocations.
                 (let ((val
                        (call/cc
                         (lambda (k)
                           (with-exception-catcher
                            (lambda (ex) (k (fx+ i 1000)))
                            (lambda ()
                              (let ((tmp (make-vector 32 i)))
                                (if (fx= (fxmodulo i 3) 0)
                                    (raise (list 'chaos-ex i tmp))
                                    (k (fx+ (vector-ref tmp 0) 1000))))))))))
                   (when (not (fx= val (fx+ i 1000)))
                     (error "continuation value mismatch" val i)))
                 ;; Spawn and interrupt/terminate a short-lived worker thread.
                 (when (fx= (fxmodulo i 10) 0)
                   (let ((child (thread-start!
                                 (make-thread
                                  (lambda ()
                                    (let spin ((n 0))
                                      (when (fx< n 200)
                                        (make-vector 16 n)
                                        (thread-yield!)
                                        (spin (fx+ n 1)))))))))
                     (thread-yield!)
                     (thread-terminate! child)))
                 (loop (fx+ i 1)))))))

         ;; Role 5: Immix fragmentation & concurrent SATB cycle storm.
         (storm-worker
          (run-role
           (lambda ()
             (let ((blocks (make-vector 1800 #f)))
               (let loop ((i 0))
                 (when (and (fx< i 1800) (not (unbox stop-flag)))
                   (vector-set! blocks i (make-vector 200 i))
                   (when (fx= (fxmodulo i 15) 0)
                     (churn-alloc! 260))
                   ;; Drop 75% of earlier blocks to force Immix holes + selective evacuation.
                   (when (and (fx>= i 400) (fx= (fxmodulo i 200) 0))
                     (let drop ((j (fx- i 400)))
                       (when (fx< j i)
                         (when (not (fx= (fxmodulo j 4) 0))
                           (vector-set! blocks j #f))
                         (drop (fx+ j 1)))))
                   (loop (fx+ i 1))))
               (test-eqv 1800 (vector-length blocks))))))

         ;; Role 6: Online live VM processor resizing (##cvmr) RIGHT DURING active SATB/GC chaos!
         (resize-worker
          (run-role
           (lambda ()
             (when (fx> max-procs 1)
               (let loop ((r 0))
                 (when (and (fx< r 3) (not (unbox stop-flag)))
                   (##cvmr max-procs)
                   (churn-alloc! 400)
                   (thread-yield!)
                   (##cvmr 2)
                   (churn-alloc! 400)
                   (thread-yield!)
                   (##cvmr max-procs)
                   (churn-alloc! 400)
                   (loop (fx+ r 1)))))))))

    ;; Join all 6 chaos roles.
    (for-each thread-join! shufflers)
    (thread-join! weak-worker)
    (thread-join! shrink-still-worker)
    (thread-join! cont-worker)
    (thread-join! storm-worker)
    (thread-join! resize-worker))

  ;; Now that all worker threads have finished, online shrink back to orig-procs.
  (when (fx> max-procs 1)
    (##cvmr orig-procs))

  ;; Fail immediately if any worker caught an exception.
  (test-eqv #f (unbox err-box))

  ;; Drive final concurrent Remark + Sweep to completion without calling (##gc)!
  ;; Avoid calling (table-ref wv-tbl 'dead-v #f) during drain because reading a
  ;; weak entry during an active SATB MARKING phase intentionally shades it live.
  ;; Use table-length (no SATB read of dead-v) and allocate enough multi-kilobyte
  ;; temporary vectors to guarantee crossing global Major GC trigger thresholds
  ;; even when small pairs are absorbed by per-core local-nursery.
  (let drain ((k 0))
    (when (and (fx< k 32)
               (or (fx< k 4)
                   (fx> (table-length wk-tbl) 0)
                   (fx> (table-length wb-tbl) 0)))
      (let ((tmp (make-vector 256 #f)))
        (let fill ((j 0))
          (when (fx< j 256)
            (vector-set! tmp j (make-u8vector 2048 (fxmodulo j 251)))
            (fill (fx+ j 1)))))
      (churn-alloc! 5000)
      (drain (fx+ k 1))))

  ;; --- Strict post-chaos invariants (BEFORE any explicit (##gc)) ---
  ;; 1. All 600 shuffled payloads conserved intact in ring-a (8 is even!).
  (let check-ring ((i 0))
    (when (fx< i n-ring)
      (let ((p (vector-ref ring-a i)))
        (test-assert (vector? p))
        (test-eqv 'chaos-item (vector-ref p 0))
        (test-eqv i (vector-ref p 1))
        (test-equal (cons i (fx* i 13)) (vector-ref p 2))
        (test-eqv #f (vector-ref ring-b i)))
      (check-ring (fx+ i 1))))

  ;; 2. Every resurrected weak value stayed intact AND retained in wv-tbl!
  (let ((any-res 0))
    (let check-res ((k 0))
      (when (fx< k 150)
        (when (vector-ref resurrected-seen k)
          (set! any-res (fx+ any-res 1))
          (let ((v (vector-ref resurrected-vec k)))
            (test-assert (vector? v))
            (test-eqv 'chaos-res (vector-ref v 0))
            (test-eqv k (vector-ref v 1))
            (test-assert (eq? v (table-ref wv-tbl k #f)))))
        (check-res (fx+ k 1))))
    (test-assert (fx>= any-res 1)))

  ;; 3. Dead weak entries cleared by Concurrent SATB Remark & mature will fired.
  (test-eqv #f (table-ref wv-tbl 'dead-v #f))
  (test-eqv 0 (table-length wb-tbl))

  ;; 4. All 180 shrunk mature vectors & relocated tail payloads intact.
  (let check-shrink ((i 0))
    (when (fx< i n-shrink)
      (test-eqv (fx+ 8 (fxmodulo i 40)) (vector-length (vector-ref shrink-vecs i)))
      (test-eqv (fx+ 16 (fxmodulo (fx* i 13) 128)) (u8vector-length (vector-ref shrink-u8s i)))
      (test-equal (vector 'shrink-tail i (fx+ i 17)) (vector-ref shrink-saved i))
      (check-shrink (fx+ i 1))))

  ;; 5. All 76 large pointer-bearing & leaf stills (overflowing 64-hint cap) intact!
  (let check-stills ((i 0))
    (when (fx< i n-stills)
      (let ((sv (vector-ref ptr-stills i))
            (lv (vector-ref leaf-stills i)))
        (test-equal (list 'still-young-0 i) (vector-ref sv 0))
        (test-equal (vector 'still-young-mid i) (vector-ref sv 4500))
        (test-equal (cons 'still-young-end i) (vector-ref sv 8999))
        (test-eqv (fxmodulo i 251) (u8vector-ref lv 0))
        (test-eqv (fxmodulo i 251) (u8vector-ref lv 73727)))
      (check-stills (fx+ i 1))))

  ;; 6. Final explicit Full GC confirms zero heap/forwarding/still corruption.
  (##gc)
  (thread-yield!)
  (test-assert (fx>= (unbox will-fired) 1))
  (test-eqv 300 (vector-length interleaved))
  (test-eqv orig-procs (##current-vm-processor-count)))
