;;;============================================================================
;;; 14. Adversarial SMP One-Shot Stack Rewind, Parked-Section Recycling,
;;;     Mixed Multi-Shot call/cc, Deep > 4 KiB Stacks & COW-Fork Replay DAG

;; 14a. High-volume ping-pong + concurrent GC hammering across all carriers:
;;      verifies one-shot stack rewind & parked-section recycling remain 100%
;;      memory-safe under concurrent minor/major GC and cross-core stealing.
(##gc)
(let* ((num-pairs (max 2 (min 8 (##current-vm-processor-count))))
       (ok-pairs (make-atomic-fxbox 0))
       (rw-before (##gc-oneshot-continuation-rewinds)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        (let ploop ((p 0))
          (if (fx< p num-pairs)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let ((c1 (make-fiber-channel 16))
                         (c2 (make-fiber-channel 16)))
                     (with-nursery
                      (lambda (pn)
                        (fiber-spawn
                         (lambda ()
                           (let rloop ((i 0))
                             (if (fx< i 1500)
                                 (let ((v (fiber-recv! c1)))
                                   (fiber-send! c2 (fx+ v 1))
                                   (rloop (fx+ i 1))))))
                         pn)
                        (fiber-spawn
                         (lambda ()
                           (let iloop ((i 0) (acc 0))
                             (if (fx< i 1500)
                                 (begin
                                   (if (and (fx= p 0) (fx= (fxand i 511) 511))
                                       (##gc))
                                   (fiber-send! c1 i)
                                   (iloop (fx+ i 1) (fx+ acc (fiber-recv! c2))))
                                 (if (fx= acc 1125750)
                                     (atomic-fxbox+/fetch! ok-pairs 1)))))
                         pn)))))
                 n)
                (ploop (fx+ p 1)))))))))
  (test-equal num-pairs (atomic-fxbox-ref ok-pairs))
  (test-assert (fx> (fx- (##gc-oneshot-continuation-rewinds) rw-before) 0)))

;; 14b. Mixed multi-shot call/cc inside fibers + one-shot fiber park/yield:
;;      proves non-aliasing guard never reclaims or corrupts a live multi-shot
;;      call/cc span when a fiber yields/parks and migrates across carriers.
(let ((ok-count (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        (let loop ((i 0))
          (if (fx< i 16)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let ((saved-k #f)
                         (visits 0)
                         (sum 0))
                     (let ((v (call-with-current-continuation
                               (lambda (k)
                                 (set! saved-k k)
                                 (fiber-yield)
                                 10))))
                       (set! visits (fx+ visits 1))
                       (set! sum (fx+ sum v))
                       (fiber-yield)
                       (if (fx< visits 3)
                           (saved-k (fx+ v 10))))
                     (if (and (fx= visits 3) (fx= sum 60))
                         (atomic-fxbox+/fetch! ok-count 1))))
                 n)
                (loop (fx+ i 1)))))))))
  (test-equal 16 (atomic-fxbox-ref ok-count)))

;; 14c. Deep (> 4 KiB / > 64 frames) recursive fiber stacks across channel
;;      park/resume & work-stealing: verifies partial-chunk restores never
;;      prematurely clear their underlying stack span.
(let ((deep-ok (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        (let loop ((i 0))
          (if (fx< i 8)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let ((ch (make-fiber-channel 1)))
                     (let ((res
                            (let recur ((d 140))
                              (if (fx= d 0)
                                  (begin
                                    (fiber-yield)
                                    (fiber-spawn (lambda () (fiber-send! ch 42)))
                                    (fiber-recv! ch))
                                  (let ((x (fx+ d 1)))
                                    (fx+ 1 (recur (fx- d 1)) (fx- x d)))))))
                       (if (fx= res (fx+ 42 (fx* 140 2)))
                           (atomic-fxbox+/fetch! deep-ok 1)))))
                 n)
                (loop (fx+ i 1)))))))))
  (test-equal 8 (atomic-fxbox-ref deep-ok)))

;; 14d. Multi-shot replay + concurrent downstream snapshot reader fiber DAG:
;;      producer publishes immutable snapshots and replays via fresh COW vectors
;;      while concurrent downstream consumer fibers verify snapshot immutability
;;      and linear side-effecting tasks execute strictly once.
(let ((linear-runs (make-atomic-fxbox 0))
      (reader-ok (make-atomic-fxbox 0))
      (replay-ok (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (let ((snap-ch (make-fiber-channel 32))
           (done-ch (make-fiber-channel 16)))
       (with-nursery
        (lambda (n)
          ;; Linear side-effecting upstream task (executes strictly once)
          (fiber-spawn
           (lambda ()
             (atomic-fxbox+/fetch! linear-runs 1)
             (fiber-send! done-ch 'linear-done))
           n)
          ;; Pure multi-shot producer publishing immutable COW snapshots
          (fiber-spawn
           (lambda ()
             (let loop ((shot 0))
               (if (fx< shot 64)
                   (let ((cow-buf (make-vector 16 (fx+ 1000 shot))))
                     (fiber-send! snap-ch (cons shot cow-buf))
                     (fiber-yield)
                     (atomic-fxbox+/fetch! replay-ok 1)
                     (loop (fx+ shot 1))))))
           n)
          ;; 4 concurrent downstream consumer fibers verifying every snapshot
          (let cloop ((c 0))
            (if (fx< c 4)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let rloop ((k 0))
                       (if (fx< k 16)
                           (let* ((msg (fiber-recv! snap-ch))
                                  (shot (car msg))
                                  (buf (cdr msg))
                                  (exp (fx+ 1000 shot)))
                             (fiber-yield)
                             (let chk ((j 0) (good #t))
                               (if (fx< j 16)
                                   (chk (fx+ j 1) (and good (fx= (vector-ref buf j) exp)))
                                   (if good (atomic-fxbox+/fetch! reader-ok 1))))
                             (rloop (fx+ k 1))))))
                   n)
                  (cloop (fx+ c 1)))))
          (fiber-recv! done-ch))))))
  (test-equal 1 (atomic-fxbox-ref linear-runs))
  (test-equal 64 (atomic-fxbox-ref replay-ok))
  (test-equal 64 (atomic-fxbox-ref reader-ok)))

;; 14e. Property-based randomized MPMC linearizability & exact per-producer FIFO
;;      model check on fiber-channel (adaptive to VM processor count) across
;;      cap in {0, 1, 2, 4, 8, 16} with interleaved fiber-yield and concurrent
;;      GC: verifies zero drops, zero duplicates, exact item set conservation,
;;      and strict per-producer FIFO order across all cores.
(let* ((p (max 2 (min 8 (##current-vm-processor-count))))
       (rounds 12)
       (items-per-prod 50)
       (all-ok #t))
  (let rloop ((r 0))
    (if (fx< r rounds)
        (let* ((cap (vector-ref '#(0 1 2 4 8 16) (fxmodulo r 6)))
               (ch (make-fiber-channel cap))
               (total (fx* p items-per-prod))
               (seen (let ((v (make-vector total #f)))
                       (let sloop ((i 0))
                         (if (fx< i total)
                             (begin (vector-set! v i (make-atomic-fxbox 0))
                                    (sloop (fx+ i 1)))))
                       v))
               (order-bad (make-atomic-fxbox 0))
               (dup-bad (make-atomic-fxbox 0))
               (cons-done (make-atomic-fxbox 0)))
          (run-fibers
           (lambda ()
             (with-nursery
              (lambda (n)
                ;; P concurrent producers encoding (prod-id * items-per-prod + seq)
                (let ploop ((pid 0))
                  (if (fx< pid p)
                      (begin
                        (fiber-spawn
                         (lambda ()
                           (let iloop ((seq 0))
                             (if (fx< seq items-per-prod)
                                 (let ((tok (fx+ (fx* pid items-per-prod) seq)))
                                   (fiber-send! ch tok)
                                   (if (fx= (fxand (fx+ pid seq r) 7) 7) (fiber-yield))
                                   (iloop (fx+ seq 1))))))
                         n)
                        (ploop (fx+ pid 1)))))
                ;; P concurrent consumers verifying lock-free uniqueness & exact conservation
                (let cloop ((cid 0))
                  (if (fx< cid p)
                      (begin
                        (fiber-spawn
                         (lambda ()
                           (let iloop ((k 0))
                             (if (fx< k items-per-prod)
                                 (let* ((v (fiber-recv! ch))
                                        (prev (atomic-fxbox+/fetch! (vector-ref seen v) 1)))
                                   (if (not (fx= prev 0))
                                       (atomic-fxbox+/fetch! dup-bad 1))
                                   (atomic-fxbox+/fetch! cons-done 1)
                                   (if (and (fx= cid 0) (fx= (fxand k 31) 31))
                                       (##gc))
                                   (iloop (fx+ k 1))))))
                         n)
                        (cloop (fx+ cid 1))))))))
           workers: p)
          ;; Single-consumer exact per-producer FIFO check on the same channel
          (let ((ch-fifo (make-fiber-channel cap))
                (fifo-last (make-vector p -1)))
            (run-fibers
             (lambda ()
               (with-nursery
                (lambda (n)
                  (let ploop ((pid 0))
                    (if (fx< pid p)
                        (begin
                          (fiber-spawn
                           (lambda ()
                             (let iloop ((seq 0))
                               (if (fx< seq 25)
                                   (begin
                                     (fiber-send! ch-fifo (fx+ (fx* pid 25) seq))
                                     (if (fx= (fxand seq 7) 7) (fiber-yield))
                                     (iloop (fx+ seq 1))))))
                           n)
                          (ploop (fx+ pid 1)))))
                  (fiber-spawn
                   (lambda ()
                     (let cloop ((k 0))
                       (if (fx< k (fx* p 25))
                           (let* ((v (fiber-recv! ch-fifo))
                                  (pid (fxquotient v 25))
                                  (seq (fxmodulo v 25)))
                             (if (not (fx= seq (fx+ (vector-ref fifo-last pid) 1)))
                                 (atomic-fxbox+/fetch! order-bad 1))
                             (vector-set! fifo-last pid seq)
                             (cloop (fx+ k 1))))))
                   n))))
             workers: p))
          ;; Verify every single item [0 .. total) was delivered strictly once
          (let vloop ((i 0))
            (if (fx< i total)
                (begin
                  (if (not (fx= (atomic-fxbox-ref (vector-ref seen i)) 1))
                      (set! all-ok #f))
                  (vloop (fx+ i 1)))))
          (if (or (not (fx= (atomic-fxbox-ref cons-done) total))
                  (not (fx= (atomic-fxbox-ref dup-bad) 0))
                  (not (fx= (atomic-fxbox-ref order-bad) 0)))
              (set! all-ok #f))
          (rloop (fx+ r 1)))))
  (test-assert all-ok))

;; 14f. Adversarial cap=1/cap=2 tx-fast/rx-fast cancel pointer-ABA & slow-path
;;      non-empty-ring FIFO torture across adaptive P cores: hammers rapid
;;      full-ring + parked-sender / empty-ring + parked-receiver transitions
;;      while recycling %fiber-k heavily.
(let* ((p (max 2 (min 12 (##current-vm-processor-count))))
       (items-per-prod 80)
       (ok-all #t))
  (let cloop ((caps '(1 2)))
    (if (pair? caps)
        (let* ((cap (car caps))
               (ch (make-fiber-channel cap))
               (last-seq (make-vector p -1))
               (order-bad (make-atomic-fxbox 0))
               (total (fx* p items-per-prod)))
          (run-fibers
           (lambda ()
             (with-nursery
              (lambda (n)
                (let ploop ((pid 0))
                  (if (fx< pid p)
                      (begin
                        (fiber-spawn
                         (lambda ()
                           (let sloop ((seq 0))
                             (if (fx< seq items-per-prod)
                                 (begin
                                   (fiber-send! ch (fx+ (fx* pid items-per-prod) seq))
                                   (sloop (fx+ seq 1))))))
                         n)
                        (ploop (fx+ pid 1)))))
                (fiber-spawn
                 (lambda ()
                   (let rloop ((k 0))
                     (if (fx< k total)
                         (let* ((v (fiber-recv! ch))
                                (pid (fxquotient v items-per-prod))
                                (seq (fxmodulo v items-per-prod)))
                           (if (not (fx= seq (fx+ (vector-ref last-seq pid) 1)))
                               (atomic-fxbox+/fetch! order-bad 1))
                           (vector-set! last-seq pid seq)
                           (if (fx= (fxand k 15) 15) (fiber-yield))
                           (rloop (fx+ k 1))))))
                 n))))
           workers: p)
          (if (not (fx= (atomic-fxbox-ref order-bad) 0))
              (set! ok-all #f))
          (cloop (cdr caps)))))
  (test-assert ok-all))

;; 14g. Rapid nested nursery flush vs stolen-LIFO regression (catches stale
;;      ctx.lifo cached across %nursery-flush! in %sched-switch-next!):
;;      forces (ticks & 15) == 15 batched nursery completion wakes while
;;      ctx.lifo holds a woken %fiber-k and peer workers steal from ctx.dq.
(let* ((p (max 2 (min 12 (##current-vm-processor-count))))
       (rounds 40)
       (done-count (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (let rloop ((r 0))
       (if (fx< r rounds)
           (let ((ch (make-fiber-channel 1))
                 (children (fx+ 20 (fxmodulo r 24))))
             (with-nursery
              (lambda (outer)
                (fiber-spawn
                 (lambda ()
                   (with-nursery
                    (lambda (inner)
                      (let cloop ((i 0))
                        (if (fx< i children)
                            (begin
                              (fiber-spawn
                               (lambda ()
                                 (fiber-yield)
                                 (atomic-fxbox+/fetch! done-count 1))
                               inner)
                              (cloop (fx+ i 1)))))))
                   (fiber-send! ch r))
                 outer)
                (fiber-spawn
                 (lambda ()
                   (fiber-recv! ch)
                   (fiber-yield))
                 outer)))
             (rloop (fx+ r 1))))))
   workers: p)
  (let ((expected (let loop ((r 0) (s 0))
                    (if (fx< r rounds)
                        (loop (fx+ r 1) (fx+ s (fx+ 20 (fxmodulo r 24))))
                        s))))
    (test-equal expected (atomic-fxbox-ref done-count))))

;; 14h. Oversubscribed W = 3 * P deadlock-freedom regression: verifies
;;      cooperative pre-park (thread-yield!) prevents carrier starvation on
;;      small/CI machines when workers exceed VM processor count.
(let* ((p (max 1 (min 4 (##current-vm-processor-count))))
       (w (fx* 3 p))
       (done (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (let rloop ((r 0))
       (if (fx< r 12)
           (let ((ch (make-fiber-channel 4)))
             (with-nursery
              (lambda (n)
                (let iloop ((i 0))
                  (if (fx< i 80)
                      (begin
                        (fiber-spawn
                         (lambda ()
                           (fiber-yield)
                           (fiber-send! ch i)
                           (atomic-fxbox+/fetch! done 1))
                         n)
                        (fiber-spawn
                         (lambda ()
                           (fiber-recv! ch))
                         n)
                        (iloop (fx+ i 1)))))))
             (rloop (fx+ r 1))))))
   workers: w)
  (test-equal (fx* 12 80) (atomic-fxbox-ref done)))

;; 14i. Parallel STW Remark Phase R-A Chez remote-inbox quiescence regression:
;;      spawns (3000 * P) simultaneously live suspended fibers referencing a
;;      cross-core mature-anchor graph and triggers explicit STW Major GC
;;      Remark ((##gc)) to guard against split-counter Remark livelock.
(let* ((p (max 2 (min 12 (##current-vm-processor-count))))
       (n-fibers (fx* 3000 p))
       (started (make-atomic-fxbox 0))
       (done (make-atomic-fxbox 0))
       (anchors (make-vector 512 #f)))
  (let aloop ((i 0))
    (if (fx< i 512)
        (begin (vector-set! anchors i (make-vector 64 i))
               (aloop (fx+ i 1)))))
  (##gc)
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        (let loop ((i 0))
          (if (fx< i n-fibers)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let ((local-obj (cons (vector-ref anchors (fxand i 511))
                                          (make-vector 4 i))))
                     (atomic-fxbox+/fetch! started 1)
                     (fiber-yield)
                     (fiber-yield)
                     (if (fx= (vector-ref (cdr local-obj) 0) i)
                         (atomic-fxbox+/fetch! done 1))))
                 n)
                (loop (fx+ i 1)))))
        (##gc)
        (##gc))))
   workers: p)
  (test-equal n-fibers (atomic-fxbox-ref started))
  (test-equal n-fibers (atomic-fxbox-ref done)))

;; 14j. Cross-module (gambit effect) + (gambit fiber) work-stealing carrier
;;      migration: fibers run suspending with-handler, direct-style generators,
;;      and multi-shot effects while parking on channels and migrating across
;;      all P carrier threads.
(let* ((p (max 2 (min 12 (##current-vm-processor-count))))
       (n-fibers (fx* 8 p))
       (eff-step (make-effect 'fiber-mig-step))
       (eff-choose (make-effect 'fiber-mig-choose))
       (ok (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (let ((ch (make-fiber-channel 4)))
       (with-nursery
        (lambda (n)
          (let loop ((i 0))
            (if (fx< i n-fibers)
                (begin
                  (fiber-spawn
                   (lambda ()
                     ;; Suspending handler + generator + channel park across carriers
                     (let ((s1
                            (with-handler
                              ((eff-step (k v) (resume k (fx+ v 1))))
                              (let iloop ((j 0) (a 0))
                                (if (fx< j 16)
                                    (begin
                                      (if (fx= (fxand j 3) 3)
                                          (begin (fiber-send! ch j)
                                                 (fiber-recv! ch)))
                                      (iloop (fx+ j 1) (perform eff-step a)))
                                    a))))
                           (g (make-generator
                               (lambda ()
                                 (let gloop ((j 0))
                                   (if (fx< j 16)
                                       (begin
                                         (if (fx= (fxand j 3) 3) (fiber-yield))
                                         (perform yield j)
                                         (gloop (fx+ j 1))))))))
                           (ms (with-handler
                                 ((eff-choose (k)
                                    (append (resume-multishot k 1)
                                            (resume-multishot k 2)))
                                  (return: (x) (list x)))
                                 (let ((a (perform eff-choose)))
                                   (fiber-yield)
                                   (fx+ a (perform eff-choose))))))
                       (let sumloop ((s2 0))
                         (let ((v (g)))
                           (if (eof-object? v)
                               (if (and (fx= s1 16)
                                        (fx= s2 120)
                                        (equal? ms '(2 3 3 4)))
                                   (atomic-fxbox+/fetch! ok 1))
                               (sumloop (fx+ s2 v)))))))
                   n)
                  (loop (fx+ i 1)))))))))
   workers: p)
  (test-equal n-fibers (atomic-fxbox-ref ok)))

;; 14k. Cross-carrier SMP fiber migration with live mature `%tc-state` shadow
;;      windows (crossing CAP=16 half-window hysteresis spill), young handler
;;      closures, Suspend-Dirtying, Mount-Boundary Eager Blackening, and
;;      `%wctx-tc-cache` zero-zombie recycling under concurrent GC pressure.
(let* ((p (max 2 (min 12 (##current-vm-processor-count))))
       (n-fibers (fx* 6 p))
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (let ((ch (make-fiber-channel 8)))
       (with-nursery
        (lambda (nu)
          ;; Background GC/allocation pressure fiber
          (fiber-spawn
           (lambda ()
             (let lp ((k 0))
               (if (fx< k 12)
                   (begin
                     (let churn ((j 0) (acc '()))
                       (if (fx< j 6000) (churn (fx+ j 1) (vector k j (fx+ k j)))))
                     (##gc)
                     (fiber-yield)
                     (lp (fx+ k 1))))))
           nu)
          (let spawn-lp ((fid 0))
            (if (fx< fid n-fibers)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ((t-base (make-continuation-prompt-tag fid)))
                       ;; Warm & promote fiber %tc-state across yield/GC
                       (call-with-continuation-prompt (lambda () (fiber-yield)) t-base)
                       (let round ((r 0))
                         (if (fx< r 12)
                             (let* ((expect (fx+ (fx* fid 97) r))
                                    (young-box (vector 'mig expect (list fid r)))
                                    (t-mid (make-continuation-prompt-tag r))
                                    (got
                                     (call-with-continuation-prompt
                                      (lambda ()
                                        (let dive ((d 0))
                                          (if (fx= d 19)
                                              (begin
                                                ;; Park & migrate across carriers mid-shadow-window!
                                                (fiber-send! ch expect)
                                                (let ((v (fiber-recv! ch)))
                                                  (if (fx= (fxand r 1) 0)
                                                      (abort-current-continuation t-mid (vector-ref young-box 1))
                                                      (begin
                                                        (fiber-yield)
                                                        (vector-ref young-box 1)))))
                                              (let ((yh (lambda (x) (fx+ x 0))))
                                                (call-with-continuation-prompt
                                                 (lambda () (dive (fx+ d 1)))
                                                 (if (fx= d 7) t-mid (make-continuation-prompt-tag d))
                                                 yh)))))
                                      t-base)))
                               (if (not (fx= got expect))
                                   (atomic-fxbox+/fetch! bad 1))
                               (round (fx+ r 1)))))
                       ;; Verify clean zero-zombie window before %release-tc! recycling
                       (let ((st (srfi/226#%tc-current)))
                         (if (fx= (srfi/226#%tc-win-sp st) 0)
                             (atomic-fxbox+/fetch! ok 1)
                             (atomic-fxbox+/fetch! bad 1)))))
                   nu)
                  (spawn-lp (fx+ fid 1)))))))))
   workers: p)
  (test-equal n-fibers (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14l. 12-core SMP cross-carrier migration of mature SRFI-226 shadow mark-slot
;;      stacks (`mark-slots`, depth 19 > CAP=16, `win_sp == 0` and `win_sp > 0`)
;;      with young mark values, channel parks, concurrent GC, and zero-zombie
;;      `%wctx-tc-cache` recycling.
(let* ((p (##current-vm-processor-count))
       (n-fibers (fx* p 4))
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (ch (make-fiber-channel 16)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (nu)
        (let ((gc-stop (make-atomic-fxbox 0)))
          (fiber-spawn
           (lambda ()
             (let lp ((k 0))
               (if (and (fx< k 24) (fx= (atomic-fxbox-ref gc-stop) 0))
                   (begin
                     (##gc)
                     (fiber-yield)
                     (lp (fx+ k 1))))))
           nu)
          (let spawn-lp ((fid 0))
            (if (fx< fid n-fibers)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ((k-base (make-continuation-mark-key 'k-base))
                           (k-mid  (make-continuation-mark-key 'k-mid)))
                       ;; Warm & promote fiber %tc-state + mark-slots across yield/GC
                       (with-continuation-mark k-base 0 (fiber-yield))
                       (let round ((r 0))
                         (if (fx< r 12)
                             (let* ((expect (fx+ (fx* fid 131) r))
                                    (young-v (vector 'mark-mig expect (list fid r)))
                                    (got
                                     (let dive ((d 0))
                                       (if (fx= d 19)
                                           (begin
                                             ;; Park & migrate across carriers mid-mark-window!
                                             (fiber-send! ch expect)
                                             (let ((_ (fiber-recv! ch)))
                                               (fiber-yield)
                                               (let ((v0 (continuation-mark-set-first #f k-base #f))
                                                     (v7 (continuation-mark-set-first #f k-mid #f)))
                                                 (if (and (vector? v0) (vector? v7)
                                                          (fx= (vector-ref v0 1) expect)
                                                          (fx= (vector-ref v7 1) (fx+ expect 7)))
                                                     (vector-ref v0 1)
                                                     -1))))
                                           (with-continuation-mark
                                               (cond ((fx= d 0) k-base)
                                                     ((fx= d 7) k-mid)
                                                     (else (make-continuation-mark-key d)))
                                               (if (fx= d 0) young-v (vector 'm (fx+ expect d)))
                                             (dive (fx+ d 1)))))))
                               (if (not (fx= got expect))
                                   (atomic-fxbox+/fetch! bad 1))
                               (round (fx+ r 1)))))
                       ;; Verify zero-zombie mark-slots before %release-tc! recycling
                       (let ((st (srfi/226#%tc-current)))
                         (if (and (fx= (srfi/226#%tc-mark-sp st) 0)
                                  (fx= (srfi/226#%tc-win-sp st) 0))
                             (atomic-fxbox+/fetch! ok 1)
                             (atomic-fxbox+/fetch! bad 1)))))
                   nu)
                  (spawn-lp (fx+ fid 1)))))))))
   workers: p)
  (test-equal n-fibers (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14m. Deep nested with-finally (2x nested = 7+ frames, > 5-frame old cap)
;;      circular stack wrap-around & zero-GC steady-state verification:
;;      4 fibers wrapped in 2x with-finally yielding 40,000 times must complete
;;      with exact cleanup counts, zero corrupted frames, and 0 Minor GCs.
(##gc)
(let* ((cleanups (make-atomic-fxbox 0))
       (done (make-atomic-fxbox 0))
       (s0 (##process-statistics)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (nu)
        (let lp ((c 0))
          (if (fx< c 4)
              (begin
                (fiber-spawn
                 (lambda ()
                   (with-finally
                    (lambda ()
                      (with-finally
                       (lambda ()
                         (let ylp ((i 0) (acc 0))
                           (if (fx< i 10000)
                               (begin
                                 (fiber-yield)
                                 (ylp (fx+ i 1) (fx+ acc 1)))
                               (if (fx= acc 10000)
                                   (atomic-fxbox+/fetch! done 1)))))
                       (lambda () (atomic-fxbox+/fetch! cleanups 1))))
                    (lambda () (atomic-fxbox+/fetch! cleanups 1))))
                 nu)
                (lp (fx+ c 1))))))))
   workers: 1)
  (let* ((s1 (##process-statistics))
         (gcs (inexact->exact (round (- (f64vector-ref s1 6) (f64vector-ref s0 6))))))
    (test-equal 4 (atomic-fxbox-ref done))
    (test-equal 8 (atomic-fxbox-ref cleanups))
    (test-equal 0 gcs)))

;; 14n. Cross-carrier active stack floor reclaim & expanded circular wrap stress:
;;      24 fibers wrapped in with-finally + 10-frame non-tail helper recursion
;;      performing channel ping-pong and short sleeps across all carriers, forcing
;;      repeated circular wraps, remote work-stealing span reclaims, and
;;      cross-carrier alloc_stack_limit floor lowering back to sec_base.
(let* ((p (max 4 (##current-vm-processor-count)))
       (n-pairs 12)
       (ok (make-atomic-fxbox 0))
       (cleanups (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0)))
  (define (deep-hop depth ch-out ch-in val)
    (if (fx= depth 0)
        (begin
          (fiber-send! ch-out val)
          (let ((got (fiber-recv! ch-in)))
            (if (fx= (fxand val 15) 0) (fiber-sleep! 0.0001))
            got))
        (fx+ 1 (deep-hop (fx- depth 1) ch-out ch-in val))))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (nu)
        (let lp ((k 0))
          (if (fx< k n-pairs)
              (let ((c1 (make-fiber-channel 4))
                    (c2 (make-fiber-channel 4)))
                (fiber-spawn
                 (lambda ()
                   (with-finally
                    (lambda ()
                      (let rlp ((i 0))
                        (if (fx< i 300)
                            (let ((v (fiber-recv! c1)))
                              (fiber-send! c2 (fx+ v 7))
                              (rlp (fx+ i 1))))))
                    (lambda () (atomic-fxbox+/fetch! cleanups 1))))
                 nu)
                (fiber-spawn
                 (lambda ()
                   (with-finally
                    (lambda ()
                      (let clp ((i 0) (good #t))
                        (if (fx< i 300)
                            (let ((res (deep-hop 10 c1 c2 i)))
                              (clp (fx+ i 1) (and good (fx= res (fx+ i 17)))))
                            (if good
                                (atomic-fxbox+/fetch! ok 1)
                                (atomic-fxbox+/fetch! bad 1)))))
                    (lambda () (atomic-fxbox+/fetch! cleanups 1))))
                 nu)
                (lp (fx+ k 1))))))))
   workers: p)
  (test-equal n-pairs (atomic-fxbox-ref ok))
  (test-equal (fx* 2 n-pairs) (atomic-fxbox-ref cleanups))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14o. Deep stack overflow (> 32 frames / > 384 words) fallback preservation:
;;      fibers recursing 60 non-tail frames deep inside with-finally while
;;      yielding, parking on channels, and triggering GC verify transferred_all=0
;;      fallback and stack-overflow undo preserve exact return sums and cleanup.
(let* ((p (max 2 (min 8 (##current-vm-processor-count))))
       (n-fibers 8)
       (ok (make-atomic-fxbox 0))
       (cleanups (make-atomic-fxbox 0)))
  (define (deep-sum depth ch)
    (if (fx= depth 0)
        (begin
          (fiber-yield)
          (fiber-send! ch 1)
          (fiber-recv! ch))
        (let ((a (fx+ depth 3))
              (b (fx* depth 2)))
          (let ((sub (deep-sum (fx- depth 1) ch)))
            (fx+ sub (fx- b a))))))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (nu)
        (let lp ((k 0))
          (if (fx< k n-fibers)
              (let ((ch (make-fiber-channel 2)))
                (fiber-spawn
                 (lambda ()
                   (with-finally
                    (lambda ()
                      (let rlp ((r 0) (good #t))
                        (if (fx< r 40)
                            (begin
                              (if (and (fx= k 0) (fx= (fxand r 7) 7)) (##gc))
                              ;; sum_{d=1..60} (2d - (d+3)) = sum_{d=1..60}(d - 3) = 1830 - 180 = 1650; + 1 = 1651
                              (let ((got (deep-sum 60 ch)))
                                (rlp (fx+ r 1) (and good (fx= got 1651)))))
                            (if good (atomic-fxbox+/fetch! ok 1)))))
                    (lambda () (atomic-fxbox+/fetch! cleanups 1))))
                 nu)
                (lp (fx+ k 1))))))))
   workers: p)
  (test-equal n-fibers (atomic-fxbox-ref ok))
  (test-equal n-fibers (atomic-fxbox-ref cleanups)))

;; 14p. Cross-carrier young %fiber-k & sleep-node pool recycling across Minor &
;;      Major GC promotion boundaries: 16 TCP RPC fibers + short sleeps across
;;      all carriers while periodic (##gc) promotes live pool nodes into mature
;;      sections, verifying exact RPC/sleep integrity and zero stale mature reuse.
(let* ((p (max 4 (##current-vm-processor-count)))
       (conns 8)
       (rounds 120)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (with-nursery
                 (lambda (sn)
                   (let alp ((i 0))
                     (if (fx< i conns)
                         (let ((s (fiber-tcp-accept! ln)))
                           (fiber-spawn
                            (lambda ()
                              (with-fiber-tcp-stream
                               s
                               (lambda (st)
                                 (let ((buf (make-u8vector 64 0)))
                                   (let elp ()
                                     (if (fx= (fiber-tcp-read-exact! st buf 0 64) 64)
                                         (begin
                                           (fiber-tcp-write-all! st buf 0 64)
                                           (elp))))))))
                            sn)
                           (alp (fx+ i 1))))))))
              nu)
             (let clp ((cid 0))
               (if (fx< cid conns)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (with-fiber-tcp-stream
                         (fiber-tcp-connect! "127.0.0.1" port)
                         (lambda (s)
                           (let ((tx (make-u8vector 64 (fxand (fx+ cid 11) 255)))
                                 (rx (make-u8vector 64 0)))
                             (let rlp ((r 0) (good #t))
                               (if (fx< r rounds)
                                   (begin
                                     (if (fx= (fxand r 15) 0) (fiber-sleep! 0.0001))
                                     (if (and (fx= cid 0) (fx= (fxand r 31) 31)) (##gc))
                                     (u8vector-set! tx 0 (fxand r 255))
                                     (fiber-tcp-write-all! s tx 0 64)
                                     (let ((n (fiber-tcp-read-exact! s rx 0 64)))
                                       (rlp (fx+ r 1)
                                            (and good
                                                 (fx= n 64)
                                                 (fx= (u8vector-ref rx 0) (fxand r 255))))))
                                   (if good
                                       (atomic-fxbox+/fetch! ok 1)
                                       (atomic-fxbox+/fetch! bad 1))))))))
                      nu)
                     (clp (fx+ cid 1)))))))))
      64))
   workers: p)
  (test-equal conns (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14q. Unified tc-aware zero-hop fiber-yield & fiber-sleep! across carriers:
;;      fibers holding active with-finally + SRFI-226 continuation marks and
;;      prompts exercise inline yield, sub-ms sleep, and concurrent (##gc),
;;      verifying exclusive tc ownership, exact mark visibility, and cleanup.
(let* ((p (max 2 (min 12 (##current-vm-processor-count))))
       (n-fibers (fx* p 4))
       (mk (make-continuation-mark-key 'tc-fast-mk))
       (pt (make-continuation-prompt-tag 'tc-fast-pt))
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (cleanups (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (nu)
        (let lp ((fid 0))
          (if (fx< fid n-fibers)
              (begin
                (fiber-spawn
                 (lambda ()
                   (with-finally
                    (lambda ()
                      (let ((tag-val (fx+ (fx* fid 1009) 7)))
                        (call-with-continuation-prompt
                         (lambda ()
                           (with-continuation-mark mk tag-val
                             (let rlp ((r 0) (good #t))
                               (if (fx< r 80)
                                   (begin
                                     (fiber-yield)
                                     (if (fx= (fxand r 15) 7) (fiber-sleep! 0.00005))
                                     (if (and (fx= fid 0) (fx= (fxand r 31) 31)) (##gc))
                                     (let ((cur (current-continuation-marks pt)))
                                       (let ((vals (continuation-mark-set->list cur mk)))
                                         (rlp (fx+ r 1)
                                              (and good
                                                   (pair? vals)
                                                   (fx= (car vals) tag-val))))))
                                   (if good
                                       (atomic-fxbox+/fetch! ok 1)
                                       (atomic-fxbox+/fetch! bad 1))))))
                         pt)))
                    (lambda () (atomic-fxbox+/fetch! cleanups 1))))
                 nu)
                (lp (fx+ fid 1))))))))
   workers: p)
  (test-equal n-fibers (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad))
  (test-equal n-fibers (atomic-fxbox-ref cleanups)))

;; 14r. Unified tc-aware zero-hop async TCP EAGAIN park + concurrent close &
;;      Dekker reclaim under with-fiber-tcp-stream + live continuation marks +
;;      concurrent GC: verifies zero dual-mount, zero lost wakeups, and exact
;;      mark/cleanup integrity across normal echo and abrupt peer close.
(let* ((p (max 2 (min 12 (##current-vm-processor-count))))
       (conns 16)
       (mk (make-continuation-mark-key 'tc-io-mk))
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (cleanups (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (with-nursery
                 (lambda (sn)
                   (let alp ((i 0))
                     (if (fx< i conns)
                         (let ((s (fiber-tcp-accept! ln)))
                           (fiber-spawn
                            (lambda ()
                              (with-finally
                               (lambda ()
                                 (with-continuation-mark mk (fx+ 5000 i)
                                   (let ((buf (make-u8vector 64 0)))
                                     (let elp ((k 0))
                                       (let ((n (fiber-tcp-read-exact! s buf 0 64)))
                                         (if (fx= n 64)
                                             (begin
                                               (if (not (fx= (car (continuation-mark-set->list (current-continuation-marks) mk))
                                                             (fx+ 5000 i)))
                                                   (atomic-fxbox+/fetch! bad 1))
                                               (if (and (fx= (fxand i 1) 1) (fx= k 15))
                                                   (fiber-tcp-close! s)
                                                   (begin
                                                     (fiber-tcp-write-all! s buf 0 64)
                                                     (elp (fx+ k 1)))))))))))
                               (lambda ()
                                 (fiber-tcp-close! s)
                                 (atomic-fxbox+/fetch! cleanups 1))))
                            sn)
                           (alp (fx+ i 1))))))))
              nu)
             (let clp ((cid 0))
               (if (fx< cid conns)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (with-finally
                         (lambda ()
                           (with-continuation-mark mk (fx+ 9000 cid)
                             (begin
                               (with-fiber-tcp-stream
                                (fiber-tcp-connect! "127.0.0.1" port)
                                (lambda (s)
                                  (let ((tx (make-u8vector 64 (fxand cid 255)))
                                        (rx (make-u8vector 64 0)))
                                    (let rlp ((r 0))
                                      (if (fx< r 40)
                                          (begin
                                            (if (and (fx= cid 0) (fx= (fxand r 15) 15)) (##gc))
                                            (let ((n (with-exception-catcher (lambda (e) 0)
                                                       (lambda ()
                                                         (fiber-tcp-write-all! s tx 0 64)
                                                         (fiber-tcp-read-exact! s rx 0 64)))))
                                              (if (fx= n 64)
                                                  (if (fx= (car (continuation-mark-set->list (current-continuation-marks) mk))
                                                           (fx+ 9000 cid))
                                                      (rlp (fx+ r 1))
                                                      (atomic-fxbox+/fetch! bad 1))))))))))
                               (atomic-fxbox+/fetch! ok 1))))
                         (lambda () (atomic-fxbox+/fetch! cleanups 1))))
                      nu)
                     (clp (fx+ cid 1)))))))))
      64))
   workers: p)
  (test-equal conns (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad))
  (test-equal (fx* 2 conns) (atomic-fxbox-ref cleanups)))

;; 14s. Saturation-aware Cluster-1 widening stress: 32 concurrent with-finally
;;      TCP RPC connections interleaving fiber-yield and short sleeps across
;;      all carriers without stalling or losing frames.
(let* ((p (max 4 (min 12 (##current-vm-processor-count))))
       (conns 32)
       (rounds 40)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (with-nursery
                 (lambda (sn)
                   (let alp ((i 0))
                     (if (fx< i conns)
                         (let ((s (fiber-tcp-accept! ln)))
                           (fiber-spawn
                            (lambda ()
                              (with-finally
                               (lambda ()
                                 (let ((buf (make-u8vector 64 0)))
                                   (let elp ()
                                     (if (fx= (fiber-tcp-read-exact! s buf 0 64) 64)
                                         (begin (fiber-tcp-write-all! s buf 0 64) (elp))))))
                               (lambda () (fiber-tcp-close! s))))
                            sn)
                           (alp (fx+ i 1))))))))
              nu)
             (let clp ((cid 0))
               (if (fx< cid conns)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (with-finally
                         (lambda ()
                           (with-fiber-tcp-stream
                            (fiber-tcp-connect! "127.0.0.1" port)
                            (lambda (s)
                              (let ((tx (make-u8vector 64 (fxand cid 255)))
                                    (rx (make-u8vector 64 0)))
                                (let rlp ((r 0) (good #t))
                                  (if (fx< r rounds)
                                      (begin
                                        (fiber-yield)
                                        (if (fx= (fxand r 7) 0) (fiber-sleep! 0.00005))
                                        (u8vector-set! tx 0 (fxand (fx+ cid r) 255))
                                        (fiber-tcp-write-all! s tx 0 64)
                                        (let ((n (fiber-tcp-read-exact! s rx 0 64)))
                                          (rlp (fx+ r 1)
                                               (and good
                                                    (fx= n 64)
                                                    (fx= (u8vector-ref rx 0) (fxand (fx+ cid r) 255))))))
                                      (if good
                                          (atomic-fxbox+/fetch! ok 1)
                                          (atomic-fxbox+/fetch! bad 1))))))))
                         (lambda () #!void)))
                      nu)
                     (clp (fx+ cid 1)))))))))
      64))
   workers: p)
  (test-equal conns (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14t. Yield-spin cooperative I/O & timer liveness under empty-poll throttling:
;;      spinners saturating all carriers via tight fiber-yield loops run alongside
;;      concurrent TCP echo RPCs and sub-ms timers, proving zero starvation and
;;      zero lost I/O or timer wakeups while mid-slice empty polls are throttled.
(let* ((p (max 2 (min 12 (##current-vm-processor-count))))
       (conns 8)
       (rounds 30)
       (stop-flag (make-atomic-fxbox 0))
       (io-ok (make-atomic-fxbox 0))
       (tm-ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (with-nursery
           (lambda (nu)
             ;; Tight yield spinners across all carriers
             (let sp ((i 0))
               (if (fx< i p)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (let lp ()
                          (if (fx= (atomic-fxbox-ref stop-flag) 0)
                              (begin (fiber-yield) (lp)))))
                      nu)
                     (sp (fx+ i 1)))))
             ;; Sub-ms timer fibers contending with yield spinners
             (let tp ((i 0))
               (if (fx< i 4)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (let lp ((k 0))
                          (if (fx< k 15)
                              (begin (fiber-sleep! 0.0001) (lp (fx+ k 1)))
                              (atomic-fxbox+/fetch! tm-ok 1))))
                      nu)
                     (tp (fx+ i 1)))))
             ;; TCP echo clients + servers
             (fiber-spawn
              (lambda ()
                (with-nursery
                 (lambda (sn)
                   (let alp ((i 0))
                     (if (fx< i conns)
                         (let ((s (fiber-tcp-accept! ln)))
                           (fiber-spawn
                            (lambda ()
                              (with-fiber-tcp-stream
                               s
                               (lambda (st)
                                 (let ((buf (make-u8vector 64 0)))
                                   (let elp ()
                                     (if (fx= (fiber-tcp-read-exact! st buf 0 64) 64)
                                         (begin (fiber-tcp-write-all! st buf 0 64) (elp))))))))
                            sn)
                           (alp (fx+ i 1))))))))
              nu)
             (fiber-spawn
              (lambda ()
                (with-nursery
                 (lambda (cn)
                   (let clp ((cid 0))
                     (if (fx< cid conns)
                         (begin
                           (fiber-spawn
                            (lambda ()
                              (with-fiber-tcp-stream
                               (fiber-tcp-connect! "127.0.0.1" port)
                               (lambda (s)
                                 (let ((tx (make-u8vector 64 (fxand cid 255)))
                                       (rx (make-u8vector 64 0)))
                                   (let rlp ((r 0) (good #t))
                                     (if (fx< r rounds)
                                         (begin
                                           (u8vector-set! tx 0 (fxand (fx+ cid r) 255))
                                           (fiber-tcp-write-all! s tx 0 64)
                                           (let ((n (fiber-tcp-read-exact! s rx 0 64)))
                                             (rlp (fx+ r 1)
                                                  (and good
                                                       (fx= n 64)
                                                       (fx= (u8vector-ref rx 0) (fxand (fx+ cid r) 255))))))
                                         (if good
                                             (atomic-fxbox+/fetch! io-ok 1)
                                             (atomic-fxbox+/fetch! bad 1))))))))
                            cn)
                           (clp (fx+ cid 1)))))))
                (atomic-fxbox-set! stop-flag 1))
              nu)))))
      64))
   workers: p)
  (test-equal conns (atomic-fxbox-ref io-ok))
  (test-equal 4 (atomic-fxbox-ref tm-ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14u. Cooperative bulk-stream I/O budget (>= 4 KiB read/read-exact/write/write-all)
;; under active SRFI-226 prompt + continuation marks and concurrent GC.
(let* ((p (max 2 (##current-vm-processor-count)))
       (streams 8)
       (chunk-len 8192)
       (chunks 32)
       (total-bytes (fx* chunk-len chunks))
       (rx-ok (make-atomic-fxbox 0))
       (tx-ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (tag (make-continuation-prompt-tag 'bulk-coop)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (with-nursery
                 (lambda (sn)
                   (let alp ((i 0))
                     (if (fx< i streams)
                         (let ((s (fiber-tcp-accept! ln))
                               (use-exact? (fx= (fxand i 1) 1)))
                           (fiber-spawn
                            (lambda ()
                              (call-with-continuation-prompt
                               (lambda ()
                                 (with-continuation-mark 'stream-role 'rx
                                   (with-fiber-tcp-stream
                                    s
                                    (lambda (st)
                                      (let ((buf (make-u8vector chunk-len 0)))
                                        (let rlp ((got 0) (ok? #t))
                                          (if (fx< got total-bytes)
                                              (let ((k (if use-exact?
                                                           (fiber-tcp-read-exact! st buf 0 chunk-len)
                                                           (fiber-tcp-read! st buf 0 chunk-len))))
                                                (if (fx> k 0)
                                                    (let ((m (continuation-mark-set-first #f 'stream-role)))
                                                      (rlp (fx+ got k) (and ok? (eq? m 'rx))))
                                                    (atomic-fxbox+/fetch! bad 1)))
                                              (if (and ok? (fx= got total-bytes))
                                                  (atomic-fxbox+/fetch! rx-ok 1)
                                                  (atomic-fxbox+/fetch! bad 1)))))))))
                               tag))
                            sn)
                           (alp (fx+ i 1))))))))
              nu)
             (let clp ((sid 0))
               (if (fx< sid streams)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (call-with-continuation-prompt
                         (lambda ()
                           (with-continuation-mark 'stream-role sid
                             (with-fiber-tcp-stream
                              (fiber-tcp-connect! "127.0.0.1" port)
                              (lambda (s)
                                (let ((chunk (make-u8vector chunk-len (fxand (fx+ sid 17) 255)))
                                      (use-single? (fx= (fxand sid 1) 1)))
                                  (let wlp ((c 0) (ok? #t))
                                    (if (fx< c chunks)
                                        (begin
                                          (if (and (fx= sid 0) (fx= (fxand c 15) 7)) (##gc))
                                          (if use-single?
                                              (let wr ((off 0))
                                                (if (fx< off chunk-len)
                                                    (let ((n (fiber-tcp-write! s chunk off chunk-len)))
                                                      (if (fx> n 0) (wr (fx+ off n))))))
                                              (fiber-tcp-write-all! s chunk 0 chunk-len))
                                          (let ((m (continuation-mark-set-first #f 'stream-role)))
                                            (wlp (fx+ c 1) (and ok? (fx= m sid)))))
                                        (if ok?
                                            (atomic-fxbox+/fetch! tx-ok 1)
                                            (atomic-fxbox+/fetch! bad 1)))))))))
                         tag))
                      nu)
                     (clp (fx+ sid 1)))))))))
      64))
   workers: p)
  (test-equal streams (atomic-fxbox-ref rx-ok))
  (test-equal streams (atomic-fxbox-ref tx-ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14v. High-fanout (>= 48 armed FDs) overflow-only widening with mixed sub-ms
;; sleep/yield pacing and 64 B RPCs across 32 concurrent TCP connections.
(let* ((p (max 2 (##current-vm-processor-count)))
       (conns 32)
       (rounds 30)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (with-nursery
                 (lambda (sn)
                   (let alp ((i 0))
                     (if (fx< i conns)
                         (let ((s (fiber-tcp-accept! ln)))
                           (fiber-spawn
                            (lambda ()
                              (with-fiber-tcp-stream
                               s
                               (lambda (st)
                                 (let ((buf (make-u8vector 64 0)))
                                   (let elp ()
                                     (if (fx= (fiber-tcp-read-exact! st buf 0 64) 64)
                                         (begin (fiber-tcp-write-all! st buf 0 64) (elp))))))))
                            sn)
                           (alp (fx+ i 1))))))))
              nu)
             (let clp ((cid 0))
               (if (fx< cid conns)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (with-fiber-tcp-stream
                         (fiber-tcp-connect! "127.0.0.1" port)
                         (lambda (s)
                           (let ((tx (make-u8vector 64 (fxand cid 255)))
                                 (rx (make-u8vector 64 0)))
                             (let rlp ((r 0) (good #t))
                               (if (fx< r rounds)
                                   (begin
                                     (if (fx= (fxand r 7) 0)
                                         (fiber-sleep! 0.0001)
                                         (fiber-yield))
                                     (u8vector-set! tx 0 (fxand (fx+ cid r) 255))
                                     (fiber-tcp-write-all! s tx 0 64)
                                     (let ((n (fiber-tcp-read-exact! s rx 0 64)))
                                       (rlp (fx+ r 1)
                                            (and good
                                                 (fx= n 64)
                                                 (fx= (u8vector-ref rx 0) (fxand (fx+ cid r) 255))))))
                                   (if good
                                       (atomic-fxbox+/fetch! ok 1)
                                       (atomic-fxbox+/fetch! bad 1))))))))
                      nu)
                     (clp (fx+ cid 1)))))))))
      64))
   workers: p)
  (test-equal conns (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14w. Rapid bulk-stream open/stream/close FD-recycle safety (coop counter reset).
(let* ((p (max 2 (##current-vm-processor-count)))
       (cycles 6)
       (done (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (let lp ((cy 0))
            (if (fx< cy cycles)
                (begin
                  (with-nursery
                   (lambda (nu)
                     (fiber-spawn
                      (lambda ()
                        (with-fiber-tcp-stream
                         (fiber-tcp-accept! ln)
                         (lambda (s)
                           (let ((buf (make-u8vector 8192 0)))
                             (let rlp ((got 0))
                               (if (fx< got 131072)
                                   (let ((k (fiber-tcp-read! s buf 0 8192)))
                                     (if (fx> k 0)
                                         (rlp (fx+ got k))
                                         (atomic-fxbox+/fetch! bad 1)))
                                   (atomic-fxbox+/fetch! done 1)))))))
                      nu)
                     (fiber-spawn
                      (lambda ()
                        (with-fiber-tcp-stream
                         (fiber-tcp-connect! "127.0.0.1" port)
                         (lambda (s)
                           (let ((buf (make-u8vector 8192 (fxand (fx+ cy 3) 255))))
                             (let wlp ((k 0))
                               (if (fx< k 16)
                                   (begin
                                     (fiber-tcp-write-all! s buf 0 8192)
                                     (wlp (fx+ k 1)))))))))
                      nu)))
                  (lp (fx+ cy 1)))))))
      32))
   workers: p)
  (test-equal cycles (atomic-fxbox-ref done))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14x. Inbox-aware LIFO-streak fairness under sustained ping-pong yield + I/O + GC.
(let* ((p (max 2 (##current-vm-processor-count)))
       (io-conns 8)
       (io-rounds 32)
       (io-ok (make-atomic-fxbox 0))
       (io-bad (make-atomic-fxbox 0))
       (stop (make-atomic-fxbox 0))
       (k-tag (make-continuation-prompt-tag 'inbox-fair)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (with-nursery
           (lambda (nu)
             ;; Background LIFO-refill ping-pong pairs saturating LIFO slots
             (let ((chs '()))
               (let lp ((i 0))
                 (if (fx< i p)
                     (let ((ch1 (make-fiber-channel 1))
                           (ch2 (make-fiber-channel 1)))
                       (set! chs (cons ch1 (cons ch2 chs)))
                       (fiber-spawn
                        (lambda ()
                          (let spin ((k 0))
                            (if (fx= (atomic-fxbox-ref stop) 0)
                                (begin
                                  (if (not (fiber-channel-closed? ch1))
                                      (with-exception-catcher (lambda (_) #f)
                                        (lambda () (fiber-send! ch1 k))))
                                  (if (not (eof-object? (fiber-recv! ch2)))
                                      (spin (fx+ k 1)))))))
                        nu)
                       (fiber-spawn
                        (lambda ()
                          (let spin ()
                            (if (fx= (atomic-fxbox-ref stop) 0)
                                (let ((v (fiber-recv! ch1)))
                                  (if (not (eof-object? v))
                                      (begin
                                        (with-exception-catcher (lambda (_) #f)
                                          (lambda () (fiber-send! ch2 v)))
                                        (spin)))))))
                        nu)
                       (lp (fx+ i 1)))))
               ;; Concurrent I/O echo fibers verifying bounded inbox wakeup + SRFI-226 marks
               (fiber-spawn
                (lambda ()
                  (with-nursery
                   (lambda (sn)
                     (let alp ((i 0))
                       (if (fx< i io-conns)
                           (let ((s (fiber-tcp-accept! ln)))
                             (fiber-spawn
                              (lambda ()
                                (with-fiber-tcp-stream
                                 s
                                 (lambda (st)
                                   (let ((buf (make-u8vector 64 0)))
                                     (let elp ()
                                       (if (fx= (fiber-tcp-read-exact! st buf 0 64) 64)
                                           (begin (fiber-tcp-write-all! st buf 0 64) (elp))))))))
                              sn)
                             (alp (fx+ i 1))))))))
                nu)
               (fiber-spawn
                (lambda ()
                  (with-nursery
                   (lambda (cn)
                     (let clp ((cid 0))
                       (if (fx< cid io-conns)
                           (begin
                             (fiber-spawn
                              (lambda ()
                                (call-with-continuation-prompt
                                 (lambda ()
                                   (with-continuation-mark 'fair-cid cid
                                     (with-fiber-tcp-stream
                                      (fiber-tcp-connect! "127.0.0.1" port)
                                      (lambda (s)
                                        (let ((tx (make-u8vector 64 (fxand cid 255)))
                                              (rx (make-u8vector 64 0)))
                                          (let rlp ((r 0) (good #t))
                                            (if (fx< r io-rounds)
                                                (begin
                                                  (if (and (fx= cid 0) (fx= (fxand r 7) 0)) (##gc))
                                                  (u8vector-set! tx 0 (fxand (fx+ cid r) 255))
                                                  (fiber-tcp-write-all! s tx 0 64)
                                                  (let ((n (fiber-tcp-read-exact! s rx 0 64))
                                                        (mk (continuation-mark-set-first
                                                             (current-continuation-marks k-tag)
                                                             'fair-cid)))
                                                    (rlp (fx+ r 1)
                                                         (and good
                                                              (fx= n 64)
                                                              (eqv? mk cid)
                                                              (fx= (u8vector-ref rx 0) (fxand (fx+ cid r) 255))))))
                                                (if good
                                                    (atomic-fxbox+/fetch! io-ok 1)
                                                    (atomic-fxbox+/fetch! io-bad 1)))))))))
                                 k-tag))
                              cn)
                             (clp (fx+ cid 1)))))))
                  (atomic-fxbox-set! stop 1)
                  (for-each fiber-channel-close! chs))
                nu))))))
      32))
   workers: p)
  (test-equal io-conns (atomic-fxbox-ref io-ok))
  (test-equal 0 (atomic-fxbox-ref io-bad)))

;; 14y. Waiter-first single-visit harvest across mixed idle-armed + active shards.
(let* ((p (max 2 (##current-vm-processor-count)))
       (active-lanes 6)
       (rounds 40)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     ;; Keep 8 idle armed sockets open across all reactor shards while running active pipes+UDP
     (let* ((idle-socks (let mk ((i 0) (acc '()))
                          (if (fx< i 8)
                              (mk (fx+ i 1) (cons (fiber-udp-bind "127.0.0.1" 0) acc))
                              acc))))
       (with-finally
        (lambda ()
          (with-nursery
           (lambda (nu)
             (let lp ((lane 0))
               (if (fx< lane active-lanes)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (let* ((p1 (fiber-pipe))
                               (p2 (fiber-pipe))
                               (r1 (car p1)) (w1 (cdr p1))
                               (r2 (car p2)) (w2 (cdr p2)))
                          (with-finally
                           (lambda ()
                             (with-nursery
                              (lambda (pn)
                                (fiber-spawn
                                 (lambda ()
                                   (let ((buf (make-u8vector 64 0)))
                                     (let elp ((i 0))
                                       (if (fx< i rounds)
                                           (begin
                                             (fiber-fd-read-exact! r1 buf 0 64)
                                             (u8vector-set! buf 0 (fxand (fx+ (u8vector-ref buf 0) 1) 255))
                                             (fiber-fd-write-all! w2 buf 0 64)
                                             (elp (fx+ i 1)))))))
                                 pn)
                                (fiber-spawn
                                 (lambda ()
                                   (let ((tx (make-u8vector 64 0))
                                         (rx (make-u8vector 64 0)))
                                     (let rlp ((r 0) (good #t))
                                       (if (fx< r rounds)
                                           (begin
                                             (u8vector-set! tx 0 (fxand (fx+ lane r) 255))
                                             (fiber-fd-write-all! w1 tx 0 64)
                                             (let ((n (fiber-fd-read-exact! r2 rx 0 64)))
                                               (rlp (fx+ r 1)
                                                    (and good
                                                         (fx= n 64)
                                                         (fx= (u8vector-ref rx 0)
                                                              (fxand (fx+ lane r 1) 255))))))
                                           (if good
                                               (atomic-fxbox+/fetch! ok 1)
                                               (atomic-fxbox+/fetch! bad 1))))))
                                 pn))))
                           (lambda ()
                             (fiber-fd-close! r1) (fiber-fd-close! w1)
                             (fiber-fd-close! r2) (fiber-fd-close! w2)))))
                      nu)
                     (lp (fx+ lane 1))))))))
        (lambda ()
          (for-each fiber-udp-close! idle-socks)))))
   workers: p)
  (test-equal active-lanes (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14z. High-fanout (>= 48 armed FDs) single-accept-loop spawn widening & churn safety.
(let* ((p (max 2 (##current-vm-processor-count)))
       (conns 32)
       (rounds 24)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (with-nursery
                 (lambda (sn)
                   (let alp ((i 0))
                     (if (fx< i conns)
                         (let ((s (fiber-tcp-accept! ln)))
                           (fiber-spawn
                            (lambda ()
                              (with-fiber-tcp-stream
                               s
                               (lambda (st)
                                 (let ((buf (make-u8vector 64 0)))
                                   (let elp ()
                                     (if (fx= (fiber-tcp-read-exact! st buf 0 64) 64)
                                         (begin (fiber-tcp-write-all! st buf 0 64) (elp))))))))
                            sn)
                           (alp (fx+ i 1))))))))
              nu)
             (let clp ((cid 0))
               (if (fx< cid conns)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (with-fiber-tcp-stream
                         (fiber-tcp-connect! "127.0.0.1" port)
                         (lambda (s)
                           (let ((tx (make-u8vector 64 (fxand cid 255)))
                                 (rx (make-u8vector 64 0)))
                             (let rlp ((r 0) (good #t))
                               (if (fx< r rounds)
                                   (begin
                                     (u8vector-set! tx 0 (fxand (fx+ cid r) 255))
                                     (fiber-tcp-write-all! s tx 0 64)
                                     (let ((n (fiber-tcp-read-exact! s rx 0 64)))
                                       (rlp (fx+ r 1)
                                            (and good
                                                 (fx= n 64)
                                                 (fx= (u8vector-ref rx 0) (fxand (fx+ cid r) 255))))))
                                   (if good
                                       (atomic-fxbox+/fetch! ok 1)
                                       (atomic-fxbox+/fetch! bad 1))))))))
                      nu)
                     (clp (fx+ cid 1)))))))))
      128))
   workers: p)
  (test-equal conns (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14aa. Direct-in-struct shiftless atomic semaphore SMP contention, GC & close safety.
(let* ((p (max 2 (##current-vm-processor-count)))
       (lanes (fx* p 2))
       (iters 400)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (closed-woken (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (let ((sem (make-fiber-semaphore 3)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i lanes)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ilp ((k 0))
                       (if (fx< k iters)
                           (let ((need (if (fx= (fxand k 7) 0) 2 1)))
                             (if (fx= (fxand k 3) 0)
                                 (if (fiber-semaphore-try-acquire! sem need)
                                     (begin
                                       (if (fx= (fxand k 127) 0) (##gc))
                                       (fiber-semaphore-release! sem need))
                                     (begin
                                       (fiber-semaphore-acquire! sem need)
                                       (fiber-semaphore-release! sem need)))
                                 (begin
                                   (fiber-semaphore-acquire! sem need)
                                   (fiber-semaphore-release! sem need)))
                             (ilp (fx+ k 1)))
                           (atomic-fxbox+/fetch! ok 1))))
                   nu)
                  (lp (fx+ i 1)))))))
       (if (not (fx= (fiber-semaphore-available-permits sem) 3))
           (atomic-fxbox+/fetch! bad 1))
       ;; Drain all permits, park waiters, and verify close! wakes every waiter cleanly
       (fiber-semaphore-acquire! sem 3)
       (with-nursery
        (lambda (nu2)
          (let wp ((j 0))
            (if (fx< j 4)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ((caught
                            (with-exception-catcher
                             (lambda (e) #t)
                             (lambda () (fiber-semaphore-acquire! sem 1) #f))))
                       (if caught (atomic-fxbox+/fetch! closed-woken 1))))
                   nu2)
                  (wp (fx+ j 1)))))
          (fiber-sleep! 0.01)
          (fiber-semaphore-close! sem)))
       (if (not (fiber-semaphore-closed? sem))
           (atomic-fxbox+/fetch! bad 1))
       ;; Zero-count acquire on closed semaphore must still report closed
       (let ((c0 (with-exception-catcher
                  (lambda (e) #t)
                  (lambda () (fiber-semaphore-acquire! sem 0) #f))))
         (if (not c0) (atomic-fxbox+/fetch! bad 1)))))
   workers: p)
  (test-equal lanes (atomic-fxbox-ref ok))
  (test-equal 4 (atomic-fxbox-ref closed-woken))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14ab. High-fanout (>= 48 armed FDs) Unix echo with 16-tick harvest, C1 parity, marks & GC.
(let* ((p (max 2 (##current-vm-processor-count)))
       (conns 28)
       (rounds 24)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (upath (string-append "/tmp/gf-test-14ab-"
                             (number->string (inexact->exact (floor (* (real-time) 100000))))
                             ".sock"))
       (mk (make-continuation-mark-key 'u14ab)))
  (with-exception-catcher (lambda (_) #!void) (lambda () (delete-file upath)))
  (run-fibers
   (lambda ()
     (with-fiber-unix-listener
      upath
      (lambda (ln)
        (with-nursery
         (lambda (nu)
           (fiber-spawn
            (lambda ()
              (with-nursery
               (lambda (sn)
                 (let alp ((i 0))
                   (if (fx< i conns)
                       (let ((s (fiber-unix-accept! ln)))
                         (fiber-spawn
                          (lambda ()
                            (with-fiber-unix-stream
                             s
                             (lambda (st)
                               (let ((buf (make-u8vector 64 0)))
                                 (let elp ()
                                   (if (fx= (fiber-unix-read-exact! st buf 0 64) 64)
                                       (begin (fiber-unix-write-all! st buf 0 64) (elp))))))))
                          sn)
                         (alp (fx+ i 1))))))))
            nu)
           (let clp ((cid 0))
             (if (fx< cid conns)
                 (begin
                   (fiber-spawn
                    (lambda ()
                      (with-continuation-mark mk cid
                        (with-fiber-unix-stream
                         (fiber-unix-connect! upath)
                         (lambda (s)
                           (let ((tx (make-u8vector 64 (fxand cid 255)))
                                 (rx (make-u8vector 64 0)))
                             (let rlp ((r 0) (good #t))
                               (if (fx< r rounds)
                                   (begin
                                     (if (and (fx= cid 0) (fx= r 12)) (##gc))
                                     (u8vector-set! tx 0 (fxand (fx+ cid r) 255))
                                     (fiber-unix-write-all! s tx 0 64)
                                     (let ((n (fiber-unix-read-exact! s rx 0 64))
                                           (mv (continuation-mark-set-first #f mk)))
                                       (rlp (fx+ r 1)
                                            (and good
                                                 (fx= n 64)
                                                 (fx= (u8vector-ref rx 0) (fxand (fx+ cid r) 255))
                                                 (eq? mv cid)))))
                                   (if good
                                       (atomic-fxbox+/fetch! ok 1)
                                       (atomic-fxbox+/fetch! bad 1)))))))))
                    nu)
                   (clp (fx+ cid 1))))))))))
   workers: p)
  (with-exception-catcher (lambda (_) #!void) (lambda () (delete-file upath)))
  (test-equal conns (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14ac. Low-fanout (< 48 armed FDs) UDP edge pre-harvest & C0 containment safety.
(let* ((p (max 2 (##current-vm-processor-count)))
       (pairs 6)
       (rounds 32)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (nu)
        (let lp ((i 0))
          (if (fx< i pairs)
              (let* ((srv (fiber-udp-bind "127.0.0.1" 0))
                     (sport (fiber-udp-socket-port srv))
                     (cli (fiber-udp-bind "127.0.0.1" 0))
                     (cport (fiber-udp-socket-port cli)))
                (fiber-udp-connect! srv "127.0.0.1" cport)
                (fiber-udp-connect! cli "127.0.0.1" sport)
                (fiber-spawn
                 (lambda ()
                   (with-finally
                    (lambda ()
                      (let ((buf (make-u8vector 64 0)))
                        (let slp ((r 0))
                          (if (fx< r rounds)
                              (let ((n (fiber-udp-recv! srv buf 0 64)))
                                (if (fx= n 64)
                                    (begin (fiber-udp-send! srv buf 0 64) (slp (fx+ r 1)))))))))
                    (lambda () (fiber-udp-close! srv))))
                 nu)
                (fiber-spawn
                 (lambda ()
                   (with-finally
                    (lambda ()
                      (let ((tx (make-u8vector 64 (fxand i 255)))
                            (rx (make-u8vector 64 0)))
                        (let clp ((r 0) (good #t))
                          (if (fx< r rounds)
                              (begin
                                (u8vector-set! tx 0 (fxand (fx+ i r) 255))
                                (fiber-udp-send! cli tx 0 64)
                                (let ((n (fiber-udp-recv! cli rx 0 64)))
                                  (clp (fx+ r 1)
                                       (and good (fx= n 64)
                                            (fx= (u8vector-ref rx 0) (fxand (fx+ i r) 255))))))
                              (if good
                                  (atomic-fxbox+/fetch! ok 1)
                                  (atomic-fxbox+/fetch! bad 1))))))
                    (lambda () (fiber-udp-close! cli))))
                 nu)
                (lp (fx+ i 1))))))))
   workers: p)
  (test-equal pairs (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14ad. High-fanout (>= 48 armed FDs) TCP accept + empty-inbox overflow fan-out
;; with SRFI-226 continuation marks and concurrent GC across all P-cores.
(let* ((p (max 2 (##current-vm-processor-count)))
       (conns 32)
       (rounds 16)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (tag (make-continuation-mark-key 'tcp-fanout-tag)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (test-equal 'to (fiber-tcp-accept! ln 0.001 'to))
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (with-nursery
                 (lambda (sn)
                   (let alp ((i 0))
                     (if (fx< i conns)
                         (let ((s (fiber-tcp-accept! ln)))
                           (fiber-spawn
                            (lambda ()
                              (with-continuation-mark tag i
                                (with-fiber-tcp-stream
                                 s
                                 (lambda (st)
                                   (let ((buf (make-u8vector 64 0)))
                                     (let elp ((r 0))
                                       (if (fx< r rounds)
                                           (let ((n (fiber-tcp-read-exact! st buf 0 64)))
                                             (if (and (fixnum? n) (fx= n 64))
                                                 (begin
                                                   (if (and (fx= i 7) (fx= r 8)) (##gc))
                                                   (if (not (fx= (continuation-mark-set-first
                                                                  (current-continuation-marks) tag) i))
                                                       (atomic-fxbox+/fetch! bad 1))
                                                   (fiber-tcp-write-all! st buf 0 64)
                                                   (elp (fx+ r 1))))))))))))
                            sn)
                           (alp (fx+ i 1))))))))
              nu)
             (let clp ((c 0))
               (if (fx< c conns)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (with-fiber-tcp-stream
                         (fiber-tcp-connect! "127.0.0.1" port)
                         (lambda (st)
                           (let ((tx (make-u8vector 64 (fxand c 255)))
                                 (rx (make-u8vector 64 0)))
                             (let rlp ((r 0) (good #t))
                               (if (fx< r rounds)
                                   (begin
                                     (u8vector-set! tx 0 (fxand (fx+ c r) 255))
                                     (fiber-tcp-write-all! st tx 0 64)
                                     (let ((n (fiber-tcp-read-exact! st rx 0 64)))
                                       (rlp (fx+ r 1)
                                            (and good (fixnum? n) (fx= n 64)
                                                 (fx= (u8vector-ref rx 0) (fxand (fx+ c r) 255))))))
                                   (if good
                                       (atomic-fxbox+/fetch! ok 1)
                                       (atomic-fxbox+/fetch! bad 1))))))))
                      nu)
                     (clp (fx+ c 1)))))))))
      128))
   workers: p)
  (test-equal conns (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14ae. Unix stream accept timeout sentinel reuse + burst echo under high fanout.
(let* ((p (max 2 (##current-vm-processor-count)))
       (upath (string-append "/tmp/gambit-fiber-14ae-" (number->string (##os-getpid)) ".sock"))
       (conns 24)
       (rounds 10)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0)))
  (with-exception-catcher (lambda (_) #!void) (lambda () (delete-file upath)))
  (run-fibers
   (lambda ()
     (with-fiber-unix-listener
      upath
      (lambda (ln)
        (test-equal 'uto (fiber-unix-accept! ln 0.001 'uto))
        (with-nursery
         (lambda (nu)
           (fiber-spawn
            (lambda ()
              (with-nursery
               (lambda (sn)
                 (let alp ((i 0))
                   (if (fx< i conns)
                       (let ((s (fiber-unix-accept! ln)))
                         (fiber-spawn
                          (lambda ()
                            (with-fiber-unix-stream
                             s
                             (lambda (st)
                               (let ((buf (make-u8vector 32 0)))
                                 (let elp ((r 0))
                                   (if (fx< r rounds)
                                       (let ((n (fiber-unix-read-exact! st buf 0 32)))
                                         (if (and (fixnum? n) (fx= n 32))
                                             (begin
                                               (fiber-unix-write-all! st buf 0 32)
                                               (elp (fx+ r 1)))))))))))
                          sn)
                         (alp (fx+ i 1))))))))
            nu)
           (let clp ((c 0))
             (if (fx< c conns)
                 (begin
                   (fiber-spawn
                    (lambda ()
                      (with-fiber-unix-stream
                       (fiber-unix-connect! upath)
                       (lambda (st)
                         (let ((tx (make-u8vector 32 (fxand c 255)))
                               (rx (make-u8vector 32 0)))
                           (let rlp ((r 0) (good #t))
                             (if (fx< r rounds)
                                 (begin
                                   (u8vector-set! tx 0 (fxand (fx+ c r) 255))
                                   (fiber-unix-write-all! st tx 0 32)
                                   (let ((n (fiber-unix-read-exact! st rx 0 32)))
                                     (rlp (fx+ r 1)
                                          (and good (fixnum? n) (fx= n 32)
                                               (fx= (u8vector-ref rx 0) (fxand (fx+ c r) 255))))))
                                 (if good
                                     (atomic-fxbox+/fetch! ok 1)
                                     (atomic-fxbox+/fetch! bad 1))))))))
                    nu)
                   (clp (fx+ c 1))))))))
      128))
   workers: p)
  (with-exception-catcher (lambda (_) #!void) (lambda () (delete-file upath)))
  (test-equal conns (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14af. Multi-lane TCP fiber-select + in-band poll P-core surplus wakeup stress.
(let* ((p (max 2 (##current-vm-processor-count)))
       (lanes 4)
       (msgs 20)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (nu)
        (let lp ((l 0))
          (if (fx< l lanes)
              (begin
                (fiber-spawn
                 (lambda ()
                   (with-fiber-tcp-listener
                    "127.0.0.1" 0
                    (lambda (ln)
                      (let ((port (fiber-tcp-listener-port ln))
                            (ss (make-vector 4 #f)))
                        (with-nursery
                         (lambda (lnu)
                           (fiber-spawn
                            (lambda ()
                              (let alp ((k 0))
                                (if (fx< k 4)
                                    (let ((s (fiber-tcp-accept! ln)))
                                      (fiber-spawn
                                       (lambda ()
                                         (with-fiber-tcp-stream
                                          s
                                          (lambda (st)
                                            (let ((tx (make-u8vector 32 (fxand (fx+ l k) 255))))
                                              (let slp ((m 0))
                                                (if (fx< m msgs)
                                                    (begin
                                                      (fiber-tcp-write-all! st tx 0 32)
                                                      (slp (fx+ m 1)))))))))
                                       lnu)
                                      (alp (fx+ k 1))))))
                            lnu)
                           (let clp ((k 0))
                             (if (fx< k 4)
                                 (begin
                                   (vector-set! ss k (fiber-tcp-connect! "127.0.0.1" port))
                                   (clp (fx+ k 1)))))
                           (let ((s0 (vector-ref ss 0))
                                 (s1 (vector-ref ss 1))
                                 (s2 (vector-ref ss 2))
                                 (s3 (vector-ref ss 3)))
                             (let ((ops0 (list (cons 'recv s0) (cons 'recv s1)
                                               (cons 'recv s2) (cons 'recv s3)))
                                   (target (fx* 4 (fx* msgs 32))))
                               (let rlp ((tot 0) (ops ops0))
                                 (if (and (fx< tot target) (pair? ops))
                                     (call-with-values
                                      (lambda () (fiber-select-ops ops))
                                      (lambda (idx chunk)
                                        (cond
                                          ((eof-object? chunk)
                                           (let rm ((xs ops) (i 0) (acc '()))
                                             (if (null? xs)
                                                 (rlp tot (reverse acc))
                                                 (if (fx= i idx)
                                                     (rm (cdr xs) (fx+ i 1) acc)
                                                     (rm (cdr xs) (fx+ i 1) (cons (car xs) acc))))))
                                          ((u8vector? chunk)
                                           (rlp (fx+ tot (u8vector-length chunk)) ops))
                                          (else
                                           (atomic-fxbox+/fetch! bad 1)))))
                                     (if (fx= tot target)
                                         (atomic-fxbox+/fetch! ok 1)
                                         (atomic-fxbox+/fetch! bad 1)))))
                             (fiber-tcp-close! s0)
                             (fiber-tcp-close! s1)
                             (fiber-tcp-close! s2)
                             (fiber-tcp-close! s3))))))
                    32))
                 nu)
                (lp (fx+ l 1))))))))
   workers: p)
  (test-equal lanes (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14ag. Register-only no-timeout zero-start TCP read/read-exact/write-all leaf
;; loops + non-zero slice & timed fallbacks + mid-flight GC + SRFI-226 marks.
(let* ((p (max 4 (min 12 (##current-vm-processor-count))))
       (conns 16)
       (rounds 40)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (mk (make-continuation-mark-key 'tcp-fast-leaf)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (with-nursery
                 (lambda (snu)
                   (let alp ((i 0))
                     (if (fx< i conns)
                         (let ((s (fiber-tcp-accept! ln)))
                           (fiber-spawn
                            (lambda ()
                              (with-fiber-tcp-stream
                               s
                               (lambda (st)
                                 (let ((buf (make-u8vector 64 0)))
                                   (let lp ((r 0))
                                     (if (fx< r rounds)
                                         (let ((got (if (fx= (fxand r 1) 0)
                                                        (fiber-tcp-read-exact! st buf 0 64)
                                                        (let ((n1 (fiber-tcp-read! st buf 0 64)))
                                                          (if (fx< n1 64)
                                                              (fx+ n1 (fiber-tcp-read-exact! st buf n1 64))
                                                              n1)))))
                                           (if (fx= got 64)
                                               (begin
                                                 (fiber-tcp-write-all! st buf 0 64)
                                                 (lp (fx+ r 1)))
                                               (atomic-fxbox+/fetch! bad 1)))))))))
                            snu)
                           (alp (fx+ i 1))))))))
              nu)
             (let clp ((c 0))
               (if (fx< c conns)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (with-continuation-mark mk c
                          (with-fiber-tcp-stream
                           (fiber-tcp-connect! "127.0.0.1" port)
                           (lambda (st)
                             (let ((tx (make-u8vector 68 0))
                                   (rx (make-u8vector 68 0)))
                               (let lp ((r 0))
                                 (if (fx< r rounds)
                                     (begin
                                       (u8vector-set! tx 0 (fxand (fx+ c r) 255))
                                       (u8vector-set! tx 63 (fxand (fx+ c (fx* r 3)) 255))
                                       (if (fx= r 15) (##gc))
                                       (if (fx= (fxand r 7) 7)
                                           (begin
                                             (u8vector-set! tx 4 (fxand r 255))
                                             (fiber-tcp-write-all! st tx 4 68)
                                             (let ((n (fiber-tcp-read-exact! st rx 4 68 2.0 'to)))
                                               (if (and (fx= n 64) (fx= (u8vector-ref rx 4) (fxand r 255)))
                                                   (lp (fx+ r 1))
                                                   (atomic-fxbox+/fetch! bad 1))))
                                           (begin
                                             (fiber-tcp-write-all! st tx 0 64)
                                             (let ((n (fiber-tcp-read-exact! st rx 0 64)))
                                               (if (and (fx= n 64)
                                                        (fx= (u8vector-ref rx 0) (u8vector-ref tx 0))
                                                        (fx= (u8vector-ref rx 63) (u8vector-ref tx 63)))
                                                   (lp (fx+ r 1))
                                                   (atomic-fxbox+/fetch! bad 1))))))))
                               (if (eqv? (continuation-mark-set-first (current-continuation-marks) mk) c)
                                   (atomic-fxbox+/fetch! ok 1)
                                   (atomic-fxbox+/fetch! bad 1)))))))
                      nu)
                     (clp (fx+ c 1)))))))))
      64))
   workers: p)
  (test-equal conns (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14ah. Frame-minimal Unix stream & raw-FD pipe read-exact/write-all leaf loops
;; including partial writes, non-zero slices, and clean EOF handling under SMP.
(let* ((p (max 4 (min 12 (##current-vm-processor-count))))
       (lanes 8)
       (rounds 40)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (sock-path (string-append "/tmp/gambit-fiber-leaf-unix-"
                                 (number->string (##os-getpid)) ".sock")))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (nu)
        ;; Part A: raw-FD pipe zero-start & non-zero-slice read-exact + EOF
        (let plp ((l 0))
          (if (fx< l lanes)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let* ((pp (fiber-pipe)) (rfd (car pp)) (wfd (cdr pp)))
                     (with-finally
                      (lambda ()
                        (with-nursery
                         (lambda (pnu)
                           (fiber-spawn
                            (lambda ()
                              (let ((tx (make-u8vector 64 0)))
                                (let lp ((r 0))
                                  (if (fx< r rounds)
                                      (begin
                                        (u8vector-set! tx 0 (fxand (fx+ l r) 255))
                                        (fiber-fd-write-all! wfd tx 0 32)
                                        (fiber-fd-write-all! wfd tx 32 64)
                                        (lp (fx+ r 1)))))
                                (fiber-fd-close! wfd)))
                            pnu)
                           (let ((rx (make-u8vector 68 0)))
                             (let lp ((r 0))
                               (if (fx< r rounds)
                                   (let ((n (if (fx= (fxand r 3) 3)
                                                (fiber-fd-read-exact! rfd rx 4 68)
                                                (fiber-fd-read-exact! rfd rx 0 64))))
                                     (if (and (fx= n 64)
                                              (fx= (u8vector-ref rx (if (fx= (fxand r 3) 3) 4 0))
                                                   (fxand (fx+ l r) 255)))
                                         (lp (fx+ r 1))
                                         (atomic-fxbox+/fetch! bad 1)))))
                             (let ((eof-n (fiber-fd-read-exact! rfd rx 0 16)))
                               (if (fx= eof-n 0)
                                   (atomic-fxbox+/fetch! ok 1)
                                   (atomic-fxbox+/fetch! bad 1)))))))
                      (lambda () (fiber-fd-close! rfd)))))
                 nu)
                (plp (fx+ l 1)))))
        ;; Part B: Unix stream zero-start leaf loops
        (fiber-spawn
         (lambda ()
           (with-fiber-unix-listener
            sock-path
            (lambda (ln)
              (with-nursery
               (lambda (unu)
                 (fiber-spawn
                  (lambda ()
                    (with-nursery
                     (lambda (snu)
                       (let alp ((i 0))
                         (if (fx< i 4)
                             (let ((s (fiber-unix-accept! ln)))
                               (fiber-spawn
                                (lambda ()
                                  (with-fiber-unix-stream
                                   s
                                   (lambda (st)
                                     (let ((buf (make-u8vector 48 0)))
                                       (let lp ((r 0))
                                         (if (fx< r 30)
                                             (if (fx= (fiber-unix-read-exact! st buf 0 48) 48)
                                                 (begin (fiber-unix-write-all! st buf 0 48) (lp (fx+ r 1)))
                                                 (atomic-fxbox+/fetch! bad 1))))))))
                                snu)
                               (alp (fx+ i 1))))))))
                  unu)
                 (let clp ((c 0))
                   (if (fx< c 4)
                       (begin
                         (fiber-spawn
                          (lambda ()
                            (with-fiber-unix-stream
                             (fiber-unix-connect! sock-path)
                             (lambda (st)
                               (let ((tx (make-u8vector 48 (fxand (fx+ c 11) 255)))
                                     (rx (make-u8vector 48 0)))
                                 (let lp ((r 0))
                                   (if (fx< r 30)
                                       (begin
                                         (fiber-unix-write-all! st tx 0 48)
                                         (let ((n (if (fx= (fxand r 1) 0)
                                                      (fiber-unix-read-exact! st rx 0 48)
                                                      (let ((k (fiber-unix-read! st rx 0 48)))
                                                        (if (fx< k 48)
                                                            (fx+ k (fiber-unix-read-exact! st rx k 48))
                                                            k)))))
                                           (if (and (fx= n 48) (fx= (u8vector-ref rx 0) (u8vector-ref tx 0)))
                                               (lp (fx+ r 1))
                                               (atomic-fxbox+/fetch! bad 1))))))
                                 (atomic-fxbox+/fetch! ok 1)))))
                          unu)
                         (clp (fx+ c 1)))))))))))
         nu)))
   workers: p)
  (test-equal (fx+ lanes 4) (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14ai. 1-live-variable no-timeout fiber-buf-read-line! leaf loop + CRLF +
;; EOF trailing fragment + max-bytes error + timeout fallback + GC under SMP.
(let* ((p (max 4 (min 12 (##current-vm-processor-count))))
       (conns 12)
       (lines 40)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (with-nursery
                 (lambda (snu)
                   (let alp ((i 0))
                     (if (fx< i conns)
                         (let ((s (fiber-tcp-accept! ln)))
                           (fiber-spawn
                            (lambda ()
                              (call-with-values
                               (lambda () (fiber-tcp-split s))
                               (lambda (rd wr)
                                 (with-fiber-stream-reader
                                  rd
                                  (lambda (r)
                                    (with-fiber-stream-writer
                                     wr
                                     (lambda (w)
                                       (let ((br (make-fiber-buf-reader r 256))
                                             (bw (make-fiber-buf-writer w 256)))
                                         (let lp ((k 0))
                                           (let ((ln-str (fiber-buf-read-line! br)))
                                             (if (not (eof-object? ln-str))
                                                 (begin
                                                   (if (fx= k 15) (##gc))
                                                   (fiber-buf-write-string! bw ln-str)
                                                   (fiber-buf-write-string! bw "\r\n")
                                                   (fiber-buf-flush! bw)
                                                   (lp (fx+ k 1))))))))))))))
                            snu)
                           (alp (fx+ i 1))))))))
              nu)
             (let clp ((c 0))
               (if (fx< c conns)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (call-with-values
                         (lambda () (fiber-tcp-split (fiber-tcp-connect! "127.0.0.1" port)))
                         (lambda (rd wr)
                           (with-fiber-stream-reader
                            rd
                            (lambda (r)
                              (with-fiber-stream-writer
                               wr
                               (lambda (w)
                                 (let ((br (make-fiber-buf-reader r 256))
                                       (bw (make-fiber-buf-writer w 256)))
                                   (let lp ((k 0))
                                     (if (fx< k lines)
                                         (let ((msg (string-append "line-" (number->string c) "-" (number->string k))))
                                           (fiber-buf-write-string! bw msg)
                                           (fiber-buf-write-string! bw "\n")
                                           (fiber-buf-flush! bw)
                                           (let ((got (fiber-buf-read-line! br)))
                                             (if (equal? got msg)
                                                 (lp (fx+ k 1))
                                                 (atomic-fxbox+/fetch! bad 1))))))
                                   ;; Verify timed fallback & max-bytes guard on same reader
                                   (let ((to-res (fiber-buf-read-line! br #f 0.005 'timed-out)))
                                     (if (not (eq? to-res 'timed-out))
                                         (atomic-fxbox+/fetch! bad 1)))
                                   ;; Send trailing non-newline fragment, shutdown write, read echoed line + EOF
                                   (fiber-buf-write-string! bw "tail-eof")
                                   (fiber-buf-flush! bw)
                                   (fiber-stream-writer-shutdown! w)
                                   (let ((tail-got (fiber-buf-read-line! br))
                                         (eof-got (fiber-buf-read-line! br)))
                                     (if (and (equal? tail-got "tail-eof") (eof-object? eof-got))
                                         (atomic-fxbox+/fetch! ok 1)
                                         (atomic-fxbox+/fetch! bad 1)))))))))))
                      nu)
                     (clp (fx+ c 1)))))))))
      64))
   workers: p)
  (test-equal conns (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))


;; 14aj. Zero-start no-timeout UDP leaf park (recv-from!/send-to!/recv!/send!)
;; with 0-byte datagram preservation (n=0 != EOF), non-zero slice fallback,
;; timeout fallback, mid-flight GC, and SRFI-226 continuation marks across P-cores.
(let* ((p (max 2 (##current-vm-processor-count)))
       (pairs 4)
       (rounds 32)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (mk (make-continuation-mark-key 'udp-leaf-park-mk)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (nu)
        (let lp ((i 0))
          (if (fx< i pairs)
              (let* ((srv (fiber-udp-bind "127.0.0.1" 0))
                     (sport (fiber-udp-socket-port srv))
                     (cli (fiber-udp-bind "127.0.0.1" 0)))
                ;; Verify timed recv-from! fallback before traffic
                (if (not (eq? (fiber-udp-recv-from! srv (make-u8vector 16) 0 16 0.002 'udp-to) 'udp-to))
                    (atomic-fxbox+/fetch! bad 1))
                (fiber-spawn
                 (lambda ()
                   (with-continuation-mark mk (fx+ 100 i)
                     (with-finally
                      (lambda ()
                        (let ((buf (make-u8vector 64 0)))
                          (let slp ((r 0))
                            (if (fx< r rounds)
                                (call-with-values
                                 (lambda () (fiber-udp-recv-from! srv buf))
                                 (lambda (n h pt)
                                   (if (and (fixnum? n) (fx>= n 0) (string=? h "127.0.0.1"))
                                       (begin
                                         (if (and (fx= i 1) (fx= r 16)) (##gc))
                                         (if (not (fx= (continuation-mark-set-first
                                                        (current-continuation-marks) mk)
                                                       (fx+ 100 i)))
                                             (atomic-fxbox+/fetch! bad 1))
                                         ;; Echo back including 0-byte datagram
                                         (fiber-udp-send-to! srv buf h pt 0 n)
                                         (slp (fx+ r 1)))
                                       (atomic-fxbox+/fetch! bad 1))))))))
                      (lambda () (fiber-udp-close! srv)))))
                 nu)
                (fiber-spawn
                 (lambda ()
                   (with-continuation-mark mk (fx+ 200 i)
                     (with-finally
                      (lambda ()
                        (let ((tx (make-u8vector 48 0))
                              (rx (make-u8vector 64 0))
                              (empty (make-u8vector 0)))
                          (let clp ((r 0) (good #t))
                            (if (fx< r rounds)
                                (let* ((is-zero? (fx= (fxmodulo r 8) 3))
                                       (is-slice? (fx= (fxmodulo r 8) 5)))
                                  (cond
                                    (is-zero?
                                     ;; Valid 0-byte datagram must return n=0, NEVER #!eof
                                     (fiber-udp-send-to! cli empty "127.0.0.1" sport)
                                     (call-with-values
                                      (lambda () (fiber-udp-recv-from! cli rx))
                                      (lambda (n h pt)
                                        (clp (fx+ r 1)
                                             (and good (fixnum? n) (fx= n 0)
                                                  (not (eof-object? n))
                                                  (fx= pt sport))))))
                                    (is-slice?
                                     ;; Non-zero slice forces slow fallback path
                                     (u8vector-set! tx 4 (fxand (fx+ i r) 255))
                                     (fiber-udp-send-to! cli tx "127.0.0.1" sport 4 20)
                                     (call-with-values
                                      (lambda () (fiber-udp-recv-from! cli rx 4 60))
                                      (lambda (n h pt)
                                        (clp (fx+ r 1)
                                             (and good (fixnum? n) (fx= n 16)
                                                  (fx= (u8vector-ref rx 4) (fxand (fx+ i r) 255)))))))
                                    (else
                                     (u8vector-set! tx 0 (fxand (fx+ i r) 255))
                                     (fiber-udp-send-to! cli tx "127.0.0.1" sport)
                                     (call-with-values
                                      (lambda () (fiber-udp-recv-from! cli rx))
                                      (lambda (n h pt)
                                        (if (not (fx= (continuation-mark-set-first
                                                       (current-continuation-marks) mk)
                                                      (fx+ 200 i)))
                                            (atomic-fxbox+/fetch! bad 1))
                                        (clp (fx+ r 1)
                                             (and good (fixnum? n) (fx= n 48)
                                                  (fx= (u8vector-ref rx 0) (fxand (fx+ i r) 255)))))))))
                                (if good
                                    (atomic-fxbox+/fetch! ok 1)
                                    (atomic-fxbox+/fetch! bad 1))))))
                      (lambda () (fiber-udp-close! cli)))))
                 nu)
                (lp (fx+ i 1))))))))
   workers: p)
  (test-equal pairs (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14ak. Buffered writer flush backpressure leaf park + partial-write conservation
;; + mid-flight GC + SRFI-226 continuation marks across P-cores.
(let* ((p (max 2 (##current-vm-processor-count)))
       (chunks 256)
       (chunk-sz 4096)
       (total-bytes (fx* chunks chunk-sz))
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (mk (make-continuation-mark-key 'buf-flush-leaf-mk)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln)))
          (with-nursery
           (lambda (nu)
             ;; Slow-ish reader to force writer socket buffer backpressure + EAGAIN parks
             (fiber-spawn
              (lambda ()
                (with-fiber-tcp-stream
                 (fiber-tcp-accept! ln)
                 (lambda (s)
                   (let ((buf (make-u8vector 2048 0)))
                     (let rlp ((got 0) (good #t))
                       (let ((n (fiber-tcp-read! s buf 0 2048)))
                         (if (fx<= n 0)
                             (if (and good (fx= got total-bytes))
                                 (atomic-fxbox+/fetch! ok 1)
                                 (atomic-fxbox+/fetch! bad 1))
                             (let check ((k 0) (g good))
                               (if (fx< k n)
                                   (let* ((idx (fx+ got k))
                                          (exp (fxand (fxarithmetic-shift-right idx 12) 255)))
                                     (check (fx+ k 1) (and g (fx= (u8vector-ref buf k) exp))))
                                   (begin
                                     (if (fx= (fxand got 65535) 0) (fiber-yield))
                                     (rlp (fx+ got n) g)))))))))))
              nu)
             ;; Writer using small buffered writer flushed every chunk to hit %fbw-flush-notimeout!
             (fiber-spawn
              (lambda ()
                (with-continuation-mark mk 777
                  (with-fiber-tcp-stream
                   (fiber-tcp-connect! "127.0.0.1" port)
                   (lambda (s)
                     (let ((bw (make-fiber-buf-writer s 8192)))
                       (let wlp ((c 0))
                         (if (fx< c chunks)
                             (let ((blk (make-u8vector chunk-sz (fxand c 255))))
                               (if (fx= c 128) (##gc))
                               (fiber-buf-write! bw blk 0 chunk-sz)
                               (let ((fl (fiber-buf-flush! bw)))
                                 (if (not (and (fixnum? fl) (fx= fl chunk-sz)))
                                     (atomic-fxbox+/fetch! bad 1)))
                               (if (not (fx= (continuation-mark-set-first
                                              (current-continuation-marks) mk)
                                             777))
                                   (atomic-fxbox+/fetch! bad 1))
                               (wlp (fx+ c 1)))))
                       ;; Empty flush returns 0
                       (if (not (fx= (fiber-buf-flush! bw) 0))
                           (atomic-fxbox+/fetch! bad 1))
                       (atomic-fxbox+/fetch! ok 1))))))
              nu)))))))
   workers: p)
  (test-equal 2 (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14al. Fused unidirectional and bidirectional copy leaf-park stress with
;; full-duplex backpressure, asymmetric EOF shutdown, and mid-flight GC.
(let* ((p (max 2 (##current-vm-processor-count)))
       (payload-sz 262144)
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     ;; Part 1: Unidirectional fiber-io-copy! over two fiber pipes (hits %io-fd-copy-fused!)
     (call-with-values
      (lambda () (fiber-pipe-streams))
      (lambda (r1 w1)
        (call-with-values
         (lambda () (fiber-pipe-streams))
         (lambda (r2 w2)
           (with-nursery
            (lambda (pnu)
              (fiber-spawn
               (lambda ()
                 (with-finally
                  (lambda ()
                    (let ((tx (make-u8vector 4096 42)))
                      (let lp ((off 0))
                        (if (fx< off 65536)
                            (begin
                              (fiber-fd-stream-write-all! w1 tx 0 4096)
                              (lp (fx+ off 4096)))))))
                  (lambda () (fiber-fd-stream-close! w1))))
               pnu)
              (fiber-spawn
               (lambda ()
                 (with-finally
                  (lambda ()
                    (let ((copied (fiber-io-copy! r1 w2 2048)))
                      (if (fx= copied 65536)
                          (atomic-fxbox+/fetch! ok 1)
                          (atomic-fxbox+/fetch! bad 1))))
                  (lambda ()
                    (fiber-fd-stream-close! r1)
                    (fiber-fd-stream-close! w2))))
               pnu)
              (fiber-spawn
               (lambda ()
                 (with-finally
                  (lambda ()
                    (let ((rx (make-u8vector 2048 0)))
                      (let lp ((got 0) (good #t))
                        (let ((n (fiber-fd-stream-read! r2 rx 0 2048)))
                          (if (fx<= n 0)
                              (if (and good (fx= got 65536))
                                  (atomic-fxbox+/fetch! ok 1)
                                  (atomic-fxbox+/fetch! bad 1))
                              (lp (fx+ got n) (and good (fx= (u8vector-ref rx 0) 42))))))))
                  (lambda () (fiber-fd-stream-close! r2))))
               pnu)))))))
     ;; Part 2: Full-duplex fiber-io-copy-bidirectional! proxy under backpressure + GC
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln-front)
        (with-fiber-tcp-listener
         "127.0.0.1" 0
         (lambda (ln-back)
           (let ((p-front (fiber-tcp-listener-port ln-front))
                 (p-back (fiber-tcp-listener-port ln-back)))
             (with-nursery
              (lambda (nu)
                (fiber-spawn
                 (lambda ()
                   (with-fiber-tcp-stream
                    (fiber-tcp-accept! ln-back)
                    (lambda (bs)
                      (let ((buf (make-u8vector 4096 0)))
                        (let lp ((tot 0))
                          (let ((n (fiber-tcp-read! bs buf 0 4096)))
                            (if (fx<= n 0)
                                (begin
                                  (fiber-tcp-shutdown! bs 'write)
                                  (if (fx= tot payload-sz)
                                      (atomic-fxbox+/fetch! ok 1)
                                      (atomic-fxbox+/fetch! bad 1)))
                                (begin
                                  (if (fx= tot 131072) (##gc))
                                  (fiber-tcp-write-all! bs buf 0 n)
                                  (lp (fx+ tot n))))))))))
                 nu)
                (fiber-spawn
                 (lambda ()
                   (with-fiber-tcp-stream
                    (fiber-tcp-accept! ln-front)
                    (lambda (fs)
                      (with-fiber-tcp-stream
                       (fiber-tcp-connect! "127.0.0.1" p-back)
                       (lambda (bs)
                         (call-with-values
                          (lambda () (fiber-io-copy-bidirectional! fs bs 4096))
                          (lambda (ab ba)
                            (if (and (fx= ab payload-sz) (fx= ba payload-sz))
                                (atomic-fxbox+/fetch! ok 1)
                                (atomic-fxbox+/fetch! bad 1)))))))))
                 nu)
                (fiber-spawn
                 (lambda ()
                   (with-fiber-tcp-stream
                    (fiber-tcp-connect! "127.0.0.1" p-front)
                    (lambda (cs)
                      (call-with-values
                       (lambda () (fiber-tcp-split cs))
                       (lambda (rd wr)
                         (with-nursery
                          (lambda (cnu)
                            (fiber-spawn
                             (lambda ()
                               (let ((tx (make-u8vector 4096 0)))
                                 (let slp ((off 0))
                                   (if (fx< off payload-sz)
                                       (begin
                                         (u8vector-set! tx 0 (fxand (fxarithmetic-shift-right off 12) 255))
                                         (fiber-stream-write-all! wr tx 0 4096)
                                         (slp (fx+ off 4096)))
                                       (fiber-stream-writer-shutdown! wr)))))
                             cnu)
                            (let ((rx (make-u8vector 4096 0)))
                              (let rlp ((off 0) (good #t))
                                (if (fx< off payload-sz)
                                    (let ((n (fiber-stream-read-exact! rd rx 0 4096)))
                                      (rlp (fx+ off 4096)
                                           (and good (fixnum? n) (fx= n 4096)
                                                (fx= (u8vector-ref rx 0)
                                                     (fxand (fxarithmetic-shift-right off 12) 255)))))
                                    (if good
                                        (atomic-fxbox+/fetch! ok 1)
                                        (atomic-fxbox+/fetch! bad 1))))))))))))
                 nu)))))))))
   workers: p)
  (test-equal 5 (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))


;; 14am: Asymmetric full-duplex state-packed bidirectional copy + reusable 2-FD
;; park descriptor stress: 4 concurrent TCP proxy lanes with small buffers,
;; asymmetric A->B vs B->A sizes, staggered bursts forcing repeated 2-FD parks
;; and descriptor reuse, mid-flight (##gc), and SRFI-226 mark preservation.
(let ((p (##current-vm-processor-count))
      (lanes 4)
      (ab-sz (* 192 1024))
      (ba-sz (* 64 1024))
      (ok (make-atomic-fxbox 0))
      (bad (make-atomic-fxbox 0))
      (mk (list 'bidir-reuse-mark)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln-front)
        (with-fiber-tcp-listener
         "127.0.0.1" 0
         (lambda (ln-back)
           (let ((p-front (fiber-tcp-listener-port ln-front))
                 (p-back (fiber-tcp-listener-port ln-back)))
             (with-nursery
              (lambda (nu)
                ;; Backend lanes: drain ab-sz with tiny pauses to induce 2-FD parks,
                ;; then send ba-sz back and shutdown write.
                (fiber-spawn
                 (lambda ()
                   (with-nursery
                    (lambda (bnu)
                      (let lp ((i 0))
                        (if (fx< i lanes)
                            (let ((bs (fiber-tcp-accept! ln-back)))
                              (fiber-spawn
                               (lambda ()
                                 (with-fiber-tcp-stream
                                  bs
                                  (lambda (s)
                                    (let ((rx (make-u8vector 2048 0))
                                          (tx (make-u8vector 2048 91)))
                                      (let rlp ((got 0) (step 0))
                                        (let ((n (fiber-tcp-read! s rx 0 2048)))
                                          (if (fx<= n 0)
                                              (if (fx= got ab-sz)
                                                  (atomic-fxbox+/fetch! ok 1)
                                                  (atomic-fxbox+/fetch! bad 1))
                                              (begin
                                                (if (fx= (fxand step 15) 7) (fiber-sleep! 0.0005))
                                                (if (fx= step 32) (##gc))
                                                (rlp (fx+ got n) (fx+ step 1))))))
                                      (let wlp ((sent 0) (step 0))
                                        (if (fx< sent ba-sz)
                                            (let ((k (min 2048 (fx- ba-sz sent))))
                                              (u8vector-set! tx 0 (fxand step 255))
                                              (fiber-tcp-write-all! s tx 0 k)
                                              (if (fx= (fxand step 7) 3) (fiber-sleep! 0.0005))
                                              (wlp (fx+ sent k) (fx+ step 1)))))
                                      (fiber-tcp-shutdown! s 'write)))))
                               bnu)
                              (lp (fx+ i 1))))))))
                 nu)
                ;; Proxy lanes: run fiber-io-copy-bidirectional! with small 1024B buffer
                ;; under SRFI-226 continuation marks to verify mark survival across 2-FD parks.
                (fiber-spawn
                 (lambda ()
                   (with-nursery
                    (lambda (pnu)
                      (let lp ((i 0))
                        (if (fx< i lanes)
                            (let ((fs (fiber-tcp-accept! ln-front))
                                  (lane-id i))
                              (fiber-spawn
                               (lambda ()
                                 (with-continuation-mark mk lane-id
                                   (with-fiber-tcp-stream
                                    fs
                                    (lambda (a)
                                      (with-fiber-tcp-stream
                                       (fiber-tcp-connect! "127.0.0.1" p-back)
                                       (lambda (b)
                                         (call-with-values
                                          (lambda () (fiber-io-copy-bidirectional! a b 1024))
                                          (lambda (ab ba)
                                            (let ((mv (continuation-mark-set-first #f mk)))
                                              (if (and (fx= ab ab-sz) (fx= ba ba-sz) (eq? mv lane-id))
                                                  (atomic-fxbox+/fetch! ok 1)
                                                  (atomic-fxbox+/fetch! bad 1)))))))))))
                               pnu)
                              (lp (fx+ i 1))))))))
                 nu)
                ;; Client lanes: send ab-sz with staggered pauses, shutdown write, then verify ba-sz.
                (let clp ((i 0))
                  (if (fx< i lanes)
                      (begin
                        (fiber-spawn
                         (lambda ()
                           (with-fiber-tcp-stream
                            (fiber-tcp-connect! "127.0.0.1" p-front)
                            (lambda (cs)
                              (let ((tx (make-u8vector 2048 77))
                                    (rx (make-u8vector 2048 0)))
                                (let slp ((sent 0) (step 0))
                                  (if (fx< sent ab-sz)
                                      (let ((k (min 2048 (fx- ab-sz sent))))
                                        (fiber-tcp-write-all! cs tx 0 k)
                                        (if (fx= (fxand step 15) 5) (fiber-sleep! 0.0005))
                                        (slp (fx+ sent k) (fx+ step 1)))))
                                (fiber-tcp-shutdown! cs 'write)
                                (let rlp ((got 0) (step 0) (good #t))
                                  (if (fx< got ba-sz)
                                      (let ((n (fiber-tcp-read-exact! cs rx 0 2048)))
                                        (rlp (fx+ got 2048) (fx+ step 1)
                                             (and good (fixnum? n) (fx= n 2048)
                                                  (fx= (u8vector-ref rx 0) (fxand step 255)))))
                                      (if (and good (fx= got ba-sz) (fx= (fiber-tcp-read! cs rx 0 16) 0))
                                          (atomic-fxbox+/fetch! ok 1)
                                          (atomic-fxbox+/fetch! bad 1))))))))
                         nu)
                        (clp (fx+ i 1)))))))))))))
   workers: p)
  (test-equal (* 3 lanes) (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14an: Unidirectional state-packed fiber-io-copy! under heavy read/write
;; backpressure, tiny 512B copy buffer, mid-flight (##gc), and SRFI-226 marks.
(let ((p (##current-vm-processor-count))
      (lanes 4)
      (payload-sz (* 128 1024))
      (ok (make-atomic-fxbox 0))
      (bad (make-atomic-fxbox 0))
      (mk (list 'copy-packed-mark)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (nu)
        (let lp ((i 0))
          (if (fx< i lanes)
              (let ((lane-id i))
                (fiber-spawn
                 (lambda ()
                   (call-with-values
                    fiber-pipe-streams
                    (lambda (r1 w1)
                      (call-with-values
                       fiber-pipe-streams
                       (lambda (r2 w2)
                         (with-nursery
                          (lambda (pnu)
                            (fiber-spawn
                             (lambda ()
                               (dynamic-wind
                                 (lambda () #f)
                                 (lambda ()
                                   (let ((tx (make-u8vector 1024 0)))
                                     (let slp ((off 0) (blk 0))
                                       (if (fx< off payload-sz)
                                           (begin
                                             (u8vector-set! tx 0 (fxand blk 255))
                                             (u8vector-set! tx 1023 (fxand (fx+ blk lane-id) 255))
                                             (fiber-fd-stream-write-all! w1 tx 0 1024)
                                             (if (fx= (fxand blk 31) 11) (fiber-sleep! 0.0003))
                                             (slp (fx+ off 1024) (fx+ blk 1)))))))
                                 (lambda () (fiber-fd-stream-close! w1))))
                             pnu)
                            (fiber-spawn
                             (lambda ()
                               (with-continuation-mark mk lane-id
                                 (dynamic-wind
                                   (lambda () #f)
                                   (lambda ()
                                     (let ((n (fiber-io-copy! r1 w2 512)))
                                       (if (and (fx= n payload-sz)
                                                (eq? (continuation-mark-set-first #f mk) lane-id))
                                           (atomic-fxbox+/fetch! ok 1)
                                           (atomic-fxbox+/fetch! bad 1))))
                                   (lambda ()
                                     (fiber-fd-stream-close! r1)
                                     (fiber-fd-stream-close! w2)))))
                             pnu)
                            (dynamic-wind
                              (lambda () #f)
                              (lambda ()
                                (let ((rx (make-u8vector 1024 0)))
                                  (let rlp ((off 0) (blk 0) (good #t))
                                    (if (fx< off payload-sz)
                                        (let ((n (fiber-fd-stream-read-exact! r2 rx 0 1024)))
                                          (if (fx= blk 64) (##gc))
                                          (if (fx= (fxand blk 31) 19) (fiber-sleep! 0.0003))
                                          (rlp (fx+ off 1024) (fx+ blk 1)
                                               (and good (fixnum? n) (fx= n 1024)
                                                    (fx= (u8vector-ref rx 0) (fxand blk 255))
                                                    (fx= (u8vector-ref rx 1023)
                                                         (fxand (fx+ blk lane-id) 255)))))
                                        (if (and good (fx= (fiber-fd-stream-read! r2 rx 0 16) 0))
                                            (atomic-fxbox+/fetch! ok 1)
                                            (atomic-fxbox+/fetch! bad 1))))))
                              (lambda () (fiber-fd-stream-close! r2))))))))))
                 nu)
                (lp (fx+ i 1))))))))
   workers: p)
  (test-equal (* 2 lanes) (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14ao: State-packed TCP4 fiber-select-ops (distinct 4-stream mux + duplicate
;; arm fallback + mid-flight (##gc) + EOF close + SRFI-226 continuation marks).
(let ((p (##current-vm-processor-count))
      (lanes 4)
      (msgs-per-sock 30)
      (msg-len 64)
      (ok (make-atomic-fxbox 0))
      (bad (make-atomic-fxbox 0))
      (mk (list 'tcp4-select-mark)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (nu)
        (let lp ((lane 0))
          (if (fx< lane lanes)
              (let ((lane-id lane))
                (fiber-spawn
                 (lambda ()
                   (with-fiber-tcp-listener
                    "127.0.0.1" 0
                    (lambda (ln)
                      (let ((port (fiber-tcp-listener-port ln))
                            (target (fx* 4 (fx* msgs-per-sock msg-len))))
                        (with-nursery
                         (lambda (lnu)
                           (let slp ((si 0))
                             (if (fx< si 4)
                                 (let ((sidx si))
                                   (fiber-spawn
                                    (lambda ()
                                      (with-fiber-tcp-stream
                                       (fiber-tcp-connect! "127.0.0.1" port)
                                       (lambda (cs)
                                         (let ((tx (make-u8vector msg-len (fxand (fx+ (fx* lane-id 7) sidx) 255))))
                                           (let wlp ((m 0))
                                             (if (fx< m msgs-per-sock)
                                                 (begin
                                                   (if (fx= (fxand (fx+ m sidx) 7) 3)
                                                       (fiber-sleep! 0.0002))
                                                   (fiber-tcp-write-all! cs tx 0 msg-len)
                                                   (wlp (fx+ m 1)))))))))
                                    lnu)
                                   (slp (fx+ si 1)))))
                           (let* ((a0 (fiber-tcp-accept! ln))
                                  (a1 (fiber-tcp-accept! ln))
                                  (a2 (fiber-tcp-accept! ln))
                                  (a3 (fiber-tcp-accept! ln)))
                             (dynamic-wind
                               (lambda () #f)
                               (lambda ()
                                 (with-continuation-mark mk lane-id
                                   (let* ((ops (list (cons 'recv a0) (cons 'recv a1) (cons 'recv a2) (cons 'recv a3)))
                                          (eof-mask 0)
                                          (total 0)
                                          (rounds 0))
                                     (let rlp ()
                                       (if (fx< eof-mask 15)
                                           (begin
                                             (if (fx= (fxand rounds 31) 17) (##gc))
                                             ;; Exercise both distinct 4-arm fast path and occasional dup-arm slow path
                                             (let ((cur-ops (if (and (fx= eof-mask 0) (fx= (fxand rounds 15) 7))
                                                                (list (cons 'recv a0) (cons 'recv a0) (cons 'recv a1))
                                                                (let build ((i 0) (xs ops) (acc '()))
                                                                  (if (null? xs)
                                                                      (reverse acc)
                                                                      (build (fx+ i 1) (cdr xs)
                                                                             (if (fx= (fxand eof-mask (fxarithmetic-shift-left 1 i)) 0)
                                                                                 (cons (car xs) acc)
                                                                                 acc)))))))
                                               (call-with-values
                                                (lambda () (fiber-select-ops cur-ops))
                                                (lambda (idx val)
                                                  (set! rounds (fx+ rounds 1))
                                                  (cond
                                                    ((eof-object? val)
                                                     ;; Map back to original arm bit
                                                     (let ((s (cdr (list-ref cur-ops idx))))
                                                       (cond
                                                         ((eq? s a0) (set! eof-mask (fxior eof-mask 1)))
                                                         ((eq? s a1) (set! eof-mask (fxior eof-mask 2)))
                                                         ((eq? s a2) (set! eof-mask (fxior eof-mask 4)))
                                                         ((eq? s a3) (set! eof-mask (fxior eof-mask 8)))))
                                                     (rlp))
                                                    ((u8vector? val)
                                                     (set! total (fx+ total (u8vector-length val)))
                                                     (rlp))
                                                    (else
                                                     (atomic-fxbox+/fetch! bad 1)))))))
                                           (if (and (fx= total target)
                                                    (eq? (continuation-mark-set-first #f mk) lane-id))
                                               (atomic-fxbox+/fetch! ok 1)
                                               (atomic-fxbox+/fetch! bad 1)))))))
                               (lambda ()
                                 (fiber-tcp-close! a0)
                                 (fiber-tcp-close! a1)
                                 (fiber-tcp-close! a2)
                                 (fiber-tcp-close! a3))))))))))
                 nu)
                (lp (fx+ lane 1))))))))
   workers: p)
  (test-equal lanes (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14ap: Zero-closure no-timeout and timed TCP scatter/gather readv/writev
;; across heterogeneous buffer vectors under backpressure, (##gc), and marks.
(let ((p (##current-vm-processor-count))
      (lanes 4)
      (rounds 40)
      (ok (make-atomic-fxbox 0))
      (bad (make-atomic-fxbox 0))
      (mk (list 'tcp-iov-mark)))
  (run-fibers
   (lambda ()
     (with-fiber-tcp-listener
      "127.0.0.1" 0
      (lambda (ln)
        (let ((port (fiber-tcp-listener-port ln))
              (frame-len (+ 13 257 0 1029 4096)))
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (with-nursery
                 (lambda (snu)
                   (let alp ((i 0))
                     (if (fx< i lanes)
                         (let ((s (fiber-tcp-accept! ln))
                               (lane-id i))
                           (fiber-spawn
                            (lambda ()
                              (with-fiber-tcp-stream
                               s
                               (lambda (st)
                                 (with-continuation-mark mk lane-id
                                   (let ((b0 (make-u8vector 13 0))
                                         (b1 (make-u8vector 257 0))
                                         (b2 (make-u8vector 0 0))
                                         (b3 (make-u8vector 1029 0))
                                         (b4 (make-u8vector 4096 0)))
                                     (let ((vecs (vector b0 b1 b2 b3 b4)))
                                       (let rlp ((r 0) (good #t))
                                         (if (fx< r rounds)
                                             (let ((n (if (fx= (fxand r 7) 5)
                                                          (fiber-tcp-readv! st vecs 2.0 'to)
                                                          (fiber-tcp-readv! st vecs))))
                                               (if (fx= r 20) (##gc))
                                               (if (fx= (fxand r 7) 2) (fiber-sleep! 0.0002))
                                               (rlp (fx+ r 1)
                                                    (and good
                                                         (fixnum? n)
                                                         (fx= n frame-len)
                                                         (fx= (u8vector-ref b0 0) (fxand r 255))
                                                         (fx= (u8vector-ref b1 256) (fxand (fx+ r 1) 255))
                                                         (fx= (u8vector-ref b3 1028) (fxand (fx+ r 3) 255))
                                                         (fx= (u8vector-ref b4 4095) (fxand (fx+ r 4) 255)))))
                                             (if (and good
                                                      (fx= (fiber-tcp-readv! st (vector (make-u8vector 16 0))) 0)
                                                      (eq? (continuation-mark-set-first #f mk) lane-id))
                                                 (atomic-fxbox+/fetch! ok 1)
                                                 (atomic-fxbox+/fetch! bad 1))))))))))
                            snu)
                           (alp (fx+ i 1))))))))
              nu)
             (let clp ((i 0))
               (if (fx< i lanes)
                   (let ((lane-id i))
                     (fiber-spawn
                      (lambda ()
                        (with-fiber-tcp-stream
                         (fiber-tcp-connect! "127.0.0.1" port)
                         (lambda (st)
                           (with-continuation-mark mk lane-id
                             (let ((b0 (make-u8vector 13 0))
                                   (b1 (make-u8vector 257 0))
                                   (b2 (make-u8vector 0 0))
                                   (b3 (make-u8vector 1029 0))
                                   (b4 (make-u8vector 4096 0)))
                               (let ((vecs (vector b0 b1 b2 b3 b4)))
                                 (let wlp ((r 0) (good #t))
                                   (if (fx< r rounds)
                                       (begin
                                         (u8vector-set! b0 0 (fxand r 255))
                                         (u8vector-set! b1 256 (fxand (fx+ r 1) 255))
                                         (u8vector-set! b3 1028 (fxand (fx+ r 3) 255))
                                         (u8vector-set! b4 4095 (fxand (fx+ r 4) 255))
                                         (let ((n (if (fx= (fxand r 7) 3)
                                                      (fiber-tcp-writev! st vecs 2.0 'to)
                                                      (fiber-tcp-writev! st vecs))))
                                           (if (fx= (fxand r 7) 4) (fiber-sleep! 0.0002))
                                           (wlp (fx+ r 1) (and good (fixnum? n) (fx= n frame-len)))))
                                       (if (and good (eq? (continuation-mark-set-first #f mk) lane-id))
                                           (atomic-fxbox+/fetch! ok 1)
                                           (atomic-fxbox+/fetch! bad 1))))))))))
                      nu)
                     (clp (fx+ i 1)))))))))))
   workers: p)
  (test-equal (* 2 lanes) (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14aq: 4-channel state-packed select SMP stress (fast sel-rxf, concurrent-select
;; contention fallback, tc != #f marked fallback, duplicate-arm dedup, close, GC)
(let* ((p (max 2 (##current-vm-processor-count)))
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (mk (list 'ch4-packed-mk)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (nu)
        ;; Part A: fast sel-rxf + concurrent-select contention on 4 shared channels
        (let* ((c0 (make-fiber-channel 4))
               (c1 (make-fiber-channel 4))
               (c2 (make-fiber-channel 4))
               (c3 (make-fiber-channel 4))
               (per-ch 80)
               (total (* 4 per-ch))
               (got (make-atomic-fxbox 0))
               (sum (make-atomic-fxbox 0))
               (expected (* 4 (quotient (* per-ch (+ per-ch 1)) 2))))
          ;; Two competing consumers force both fast sel-rxf and locked fallback paths
          (let clp ((cid 0))
            (if (fx< cid 2)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let loop ()
                       (let ((v (fiber-select
                                  (recv: c0 (x) x)
                                  (recv: c1 (x) x)
                                  (recv: c2 (x) x)
                                  (recv: c3 (x) x))))
                         (if (eof-object? v)
                             (atomic-fxbox+/fetch! ok 1)
                             (begin
                               (let ((n (atomic-fxbox+/fetch! got 1)))
                                 (if (fx= (fxand n 63) 31) (##gc)))
                               (atomic-fxbox+/fetch! sum v)
                               (loop))))))
                   nu)
                  (clp (fx+ cid 1)))))
          (fiber-spawn
           (lambda ()
             (let slp ((i 1))
               (if (fx<= i per-ch)
                   (begin
                     (fiber-send! c0 i)
                     (if (fx= (fxand i 7) 0) (fiber-sleep! 0.0002))
                     (fiber-send! c1 i)
                     (fiber-send! c2 i)
                     (fiber-send! c3 i)
                     (slp (fx+ i 1)))
                   (begin
                     (let wait-drain ((k 0))
                       (if (and (fx< (atomic-fxbox-ref got) total) (fx< k 5000))
                           (begin (fiber-sleep! 0.0002) (wait-drain (fx+ k 1)))))
                     (fiber-channel-close! c0)
                     (fiber-channel-close! c1)
                     (fiber-channel-close! c2)
                     (fiber-channel-close! c3)))))
           nu)
          (let wait-end ((k 0))
            (if (and (fx< (atomic-fxbox-ref ok) 2) (fx< k 5000))
                (begin (fiber-sleep! 0.0005) (wait-end (fx+ k 1)))))
          (if (and (fx= (atomic-fxbox-ref got) total)
                   (fx= (atomic-fxbox-ref sum) expected))
              (atomic-fxbox+/fetch! ok 1)
              (atomic-fxbox+/fetch! bad 1)))
        ;; Part B: tc != #f (continuation-marked) + duplicate-arm dedup (c0 c0 c1 c2)
        (let* ((d0 (make-fiber-channel 2))
               (d1 (make-fiber-channel 2))
               (d2 (make-fiber-channel 2))
               (rounds 40))
          (fiber-spawn
           (lambda ()
             (with-continuation-mark mk 'ch4-dup-tag
               (let loop ((n 0) (acc 0))
                 (if (fx< n (* 3 rounds))
                     (let ((v (fiber-select
                                (recv: d0 (x) x)
                                (recv: d0 (x) x)
                                (recv: d1 (x) x)
                                (recv: d2 (x) x))))
                       (if (fx= n 20) (##gc))
                       (if (fixnum? v)
                           (loop (fx+ n 1) (fx+ acc v))
                           (atomic-fxbox+/fetch! bad 1)))
                     (let ((eof-v (fiber-select
                                    (recv: d0 (x) x)
                                    (recv: d0 (x) x)
                                    (recv: d1 (x) x)
                                    (recv: d2 (x) x))))
                       (if (and (eof-object? eof-v)
                                (fx= acc (* 3 (quotient (* rounds (+ rounds 1)) 2)))
                                (eq? (continuation-mark-set-first #f mk) 'ch4-dup-tag))
                           (atomic-fxbox+/fetch! ok 1)
                           (atomic-fxbox+/fetch! bad 1)))))))
           nu)
          (fiber-spawn
           (lambda ()
             (let slp ((i 1))
               (if (fx<= i rounds)
                   (begin
                     (fiber-sleep! 0.0001)
                     (fiber-send! d0 i)
                     (fiber-send! d1 i)
                     (fiber-send! d2 i)
                     (slp (fx+ i 1)))
                   (begin
                     (fiber-sleep! 0.001)
                     (fiber-channel-close! d0)
                     (fiber-channel-close! d1)
                     (fiber-channel-close! d2)))))
           nu)))))
   workers: p)
  (test-equal 4 (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14ar: Broadcast single & batch recv SMP stress (no-timeout, 4-slot timed
;; wakeup & expiry, zero-timeout, lag clamping, close #!eof, GC, SRFI-226 marks,
;; and OS-thread fallback)
(let* ((p (max 2 (##current-vm-processor-count)))
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (mk (list 'fbc-packed-mk)))
  (run-fibers
   (lambda ()
     (let* ((bc (make-fiber-broadcast 16))
            (s-single (fiber-broadcast-subscribe bc))
            (s-timed  (fiber-broadcast-subscribe bc))
            (s-batch  (fiber-broadcast-subscribe bc))
            (s-tbatch (fiber-broadcast-subscribe bc))
            (s-lag    (fiber-broadcast-subscribe bc))
            (n-msgs 60))
       ;; Zero-timeout immediate misses
       (if (and (eq? (fiber-broadcast-recv! s-timed 0 'zmiss) 'zmiss)
                (fx= (fiber-broadcast-recv-batch! s-tbatch (make-vector 4 #f) 0 4 0) 0))
           (atomic-fxbox+/fetch! ok 1)
           (atomic-fxbox+/fetch! bad 1))
       ;; Real short timeout expiry (exercises 4-slot timed entry & unlink)
       (if (and (eq? (fiber-broadcast-recv! s-timed 0.002 'tmiss) 'tmiss)
                (fx= (fiber-broadcast-recv-batch! s-tbatch (make-vector 4 #f) 0 4 0.002) 0))
           (atomic-fxbox+/fetch! ok 1)
           (atomic-fxbox+/fetch! bad 1))
       (with-nursery
        (lambda (nu)
          ;; Subscriber 1: no-timeout single recv with marks & GC
          (fiber-spawn
           (lambda ()
             (with-continuation-mark mk 'fbc-single
               (let loop ((cnt 0) (last 0) (good #t))
                 (let ((v (fiber-broadcast-recv! s-single)))
                   (cond
                     ((eof-object? v)
                      (if (and good (fx> cnt 0)
                               (eq? (continuation-mark-set-first #f mk) 'fbc-single))
                          (atomic-fxbox+/fetch! ok 1)
                          (atomic-fxbox+/fetch! bad 1)))
                     (else
                      (if (fx= cnt 20) (##gc))
                      (loop (fx+ cnt 1) v (and good (fixnum? v) (fx> v last)))))))))
           nu)
          ;; Subscriber 2: timed single recv (wakes before deadline, then #!eof)
          (fiber-spawn
           (lambda ()
             (with-continuation-mark mk 'fbc-timed
               (let loop ((cnt 0) (last 0) (good #t))
                 (let ((v (fiber-broadcast-recv! s-timed 2.0 'bad-to)))
                   (cond
                     ((eof-object? v)
                      (if (and good (fx> cnt 0)
                               (eq? (continuation-mark-set-first #f mk) 'fbc-timed))
                          (atomic-fxbox+/fetch! ok 1)
                          (atomic-fxbox+/fetch! bad 1)))
                     ((eq? v 'bad-to)
                      (atomic-fxbox+/fetch! bad 1))
                     (else
                      (if (fx= cnt 15) (##gc))
                      (loop (fx+ cnt 1) v (and good (fixnum? v) (fx> v last)))))))))
           nu)
          ;; Subscriber 3: no-timeout batch recv
          (fiber-spawn
           (lambda ()
             (with-continuation-mark mk 'fbc-batch
               (let ((buf (make-vector 6 #f)))
                 (let loop ((cnt 0) (last 0) (good #t))
                   (let ((k (fiber-broadcast-recv-batch! s-batch buf 0 6)))
                     (cond
                       ((eof-object? k)
                        (if (and good (fx> cnt 0)
                                 (eq? (continuation-mark-set-first #f mk) 'fbc-batch))
                            (atomic-fxbox+/fetch! ok 1)
                            (atomic-fxbox+/fetch! bad 1)))
                       (else
                        (if (fx= (fxand cnt 15) 7) (##gc))
                        (let chk ((i 0) (cur last) (g good))
                          (if (fx< i k)
                              (let ((v (vector-ref buf i)))
                                (chk (fx+ i 1) v (and g (fixnum? v) (fx> v cur))))
                              (loop (fx+ cnt k) cur g))))))))))
           nu)
          ;; Subscriber 4: timed batch recv
          (fiber-spawn
           (lambda ()
             (with-continuation-mark mk 'fbc-tbatch
               (let ((buf (make-vector 5 #f)))
                 (let loop ((cnt 0) (last 0) (good #t))
                   (let ((k (fiber-broadcast-recv-batch! s-tbatch buf 0 5 2.0)))
                     (cond
                       ((eof-object? k)
                        (if (and good (fx> cnt 0)
                                 (eq? (continuation-mark-set-first #f mk) 'fbc-tbatch))
                            (atomic-fxbox+/fetch! ok 1)
                            (atomic-fxbox+/fetch! bad 1)))
                       ((fx= k 0)
                        (atomic-fxbox+/fetch! bad 1))
                       (else
                        (let chk ((i 0) (cur last) (g good))
                          (if (fx< i k)
                              (let ((v (vector-ref buf i)))
                                (chk (fx+ i 1) v (and g (fixnum? v) (fx> v cur))))
                              (loop (fx+ cnt k) cur g))))))))))
           nu)
          ;; Producer: interleaved single & batch sends then close
          (fiber-spawn
           (lambda ()
             (let slp ((i 1))
               (if (fx<= i n-msgs)
                   (begin
                     (if (fx= (fxand i 7) 0)
                         (fiber-sleep! 0.0005))
                     (if (and (fx= (fxand i 3) 1) (fx<= (fx+ i 2) n-msgs))
                         (begin
                           (fiber-broadcast-send-batch! bc (vector i (fx+ i 1) (fx+ i 2)))
                           (slp (fx+ i 3)))
                         (begin
                           (fiber-broadcast-send! bc i)
                           (slp (fx+ i 1)))))
                   (begin
                     (fiber-sleep! 0.002)
                     (fiber-broadcast-close! bc)))))
           nu)))
       ;; Lagging subscriber checks lag clamping & clean #!eof after close
       (let ((first-v (fiber-broadcast-recv! s-lag)))
         (if (and (fixnum? first-v)
                  (fx> (fiber-broadcast-lagged-count s-lag) 0))
             (let drain ((last first-v))
               (let ((v (fiber-broadcast-recv! s-lag)))
                 (if (eof-object? v)
                     (if (fx= last n-msgs)
                         (atomic-fxbox+/fetch! ok 1)
                         (atomic-fxbox+/fetch! bad 1))
                     (drain v))))
             (atomic-fxbox+/fetch! bad 1)))))
   workers: p)
  ;; Non-fiber OS-thread fallback check
  (let* ((bc2 (make-fiber-broadcast 8))
         (sub2 (fiber-broadcast-subscribe bc2))
         (bvec (make-vector 4 #f)))
    (test-equal 'os-to (fiber-broadcast-recv! sub2 0.002 'os-to))
    (test-equal 0 (fiber-broadcast-recv-batch! sub2 bvec 0 4 0.002))
    (fiber-broadcast-send! bc2 42)
    (test-equal 42 (fiber-broadcast-recv! sub2 0.1 'os-to))
    (fiber-broadcast-send-batch! bc2 '#(100 101))
    (test-equal 2 (fiber-broadcast-recv-batch! sub2 bvec 0 4 0.1))
    (test-equal 100 (vector-ref bvec 0))
    (test-equal 101 (vector-ref bvec 1))
    (fiber-broadcast-close! bc2)
    (test-equal #!eof (fiber-broadcast-recv! sub2 0.1 'os-to)))
  (test-equal 7 (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14as: Polymorphic multi-endpoint generic fiber-select-ops SMP stress
;; (channel recv/send, unbounded, broadcast, watch, notify, oneshot, timeout
;; expiry & pre-deadline wake, mid-flight GC, SRFI-226 continuation marks).
(let* ((p (max 2 (##current-vm-processor-count)))
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (mk (list 'gen-sel-mk)))
  (run-fibers
   (lambda ()
     (let* ((ch-rx (make-fiber-channel 2))
            (ch-tx (make-fiber-channel 1))
            (uch (make-fiber-unbounded-channel))
            (bc (make-fiber-broadcast 8))
            (bsub (fiber-broadcast-subscribe bc))
            (w (make-fiber-watch 0))
            (wsub (fiber-watch-subscribe w))
            (ntf (make-fiber-notify))
            (os (make-fiber-oneshot)))
       ;; Fill ch-tx so send arm must block until drained
       (fiber-send! ch-tx 'preload)
       ;; Short timeout expiry across polymorphic arms (exercises pctx timer & unreg)
       (call-with-values
        (lambda ()
          (fiber-select-ops
           (list (cons 'recv ch-rx)
                 (list 'send ch-tx 'sent-val)
                 (cons 'recv uch)
                 (cons 'recv bsub)
                 (cons 'recv wsub)
                 (cons 'recv ntf)
                 (cons 'recv os))
           #f 0.002 (lambda () (values -2 'sel-to))))
        (lambda (idx val)
          (if (and (fx= idx -2) (eq? val 'sel-to))
              (atomic-fxbox+/fetch! ok 1)
              (atomic-fxbox+/fetch! bad 1))))
       ;; Now fire each of the 7 arms across concurrent producers under marks + GC
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (with-continuation-mark mk 'gen-sel-tag
               (let ((ops (list (cons 'recv ch-rx)
                                (list 'send ch-tx 'sent-val)
                                (cons 'recv uch)
                                (cons 'recv bsub)
                                (cons 'recv wsub)
                                (cons 'recv ntf)
                                (cons 'recv os))))
                 (let loop ((got 0) (seen-mask 0) (good #t))
                   (if (fx< got 7)
                       (call-with-values
                        (lambda () (fiber-select-ops ops #f 2.0 (lambda () (values -2 'bad-to))))
                        (lambda (idx val)
                          (if (fx= got 3) (##gc))
                          (cond
                            ((fx= idx 0) (loop (fx+ got 1) (fxior seen-mask 1) (and good (eq? val 'from-ch))))
                            ((fx= idx 1) (loop (fx+ got 1) (fxior seen-mask 2) (and good (eq? val #t))))
                            ((fx= idx 2) (loop (fx+ got 1) (fxior seen-mask 4) (and good (eq? val 'from-uch))))
                            ((fx= idx 3) (loop (fx+ got 1) (fxior seen-mask 8) (and good (eq? val 'from-bc))))
                            ((fx= idx 4) (loop (fx+ got 1) (fxior seen-mask 16) (and good (eq? val 99))))
                            ((fx= idx 5) (loop (fx+ got 1) (fxior seen-mask 32) (and good (eq? val #t))))
                            ((fx= idx 6) (loop (fx+ got 1) (fxior seen-mask 64) (and good (eq? val 'from-os))))
                            (else (atomic-fxbox+/fetch! bad 1)))))
                       (if (and good (fx= seen-mask 127)
                                (eq? (continuation-mark-set-first #f mk) 'gen-sel-tag))
                           (atomic-fxbox+/fetch! ok 1)
                           (atomic-fxbox+/fetch! bad 1)))))))
           nu)
          (fiber-spawn
           (lambda ()
             (fiber-sleep! 0.0005)
             (fiber-send! ch-rx 'from-ch)
             (fiber-sleep! 0.0005)
             (let ((p0 (fiber-recv! ch-tx)))
               (if (eq? p0 'preload)
                   (atomic-fxbox+/fetch! ok 1)
                   (atomic-fxbox+/fetch! bad 1)))
             (fiber-sleep! 0.0005)
             (fiber-unbounded-send! uch 'from-uch)
             (fiber-sleep! 0.0005)
             (fiber-broadcast-send! bc 'from-bc)
             (fiber-sleep! 0.0005)
             (fiber-watch-send! w 99)
             (fiber-sleep! 0.0005)
             (fiber-notify-one! ntf)
             (fiber-sleep! 0.0005)
             (fiber-oneshot-send! os 'from-os))
           nu)))
       (if (eq? (fiber-recv! ch-tx) 'sent-val)
           (atomic-fxbox+/fetch! ok 1)
           (atomic-fxbox+/fetch! bad 1))))
   workers: p)
  (test-equal 4 (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; 14at: 6-slot timed cyclic barrier SMP stress (leader/follower conservation,
;; timeout slot refund, zero-timeout check, GC, SRFI-226 marks, OS-thread fallback).
(let* ((p (max 2 (##current-vm-processor-count)))
       (ok (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (mk (list 'bar-timed-mk)))
  (run-fibers
   (lambda ()
     (let* ((parties 4)
            (rounds 25)
            (bar (make-fiber-barrier parties))
            (leaders (make-atomic-fxbox 0)))
       ;; Zero-timeout miss when rem > 1
       (if (eq? (fiber-barrier-wait-timeout! bar 0 'z-to) 'z-to)
           (atomic-fxbox+/fetch! ok 1)
           (atomic-fxbox+/fetch! bad 1))
       ;; Real short timeout must refund participant slot cleanly
       (if (eq? (fiber-barrier-wait-timeout! bar 0.002 'bar-to) 'bar-to)
           (atomic-fxbox+/fetch! ok 1)
           (atomic-fxbox+/fetch! bad 1))
       ;; Concurrent 2-fiber timeout + refund check
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (if (eq? (fiber-barrier-wait-timeout! bar 0.002 't1) 't1)
                 (atomic-fxbox+/fetch! ok 1)
                 (atomic-fxbox+/fetch! bad 1)))
           nu)
          (fiber-spawn
           (lambda ()
             (if (eq? (fiber-barrier-wait-timeout! bar 0.002 't2) 't2)
                 (atomic-fxbox+/fetch! ok 1)
                 (atomic-fxbox+/fetch! bad 1)))
           nu)))
       ;; Full 4-party cyclic barrier across 25 generations (proves exact refund)
       (with-nursery
        (lambda (nu)
          (let lp ((id 0))
            (if (fx< id parties)
                (let ((wid id))
                  (fiber-spawn
                   (lambda ()
                     (with-continuation-mark mk wid
                       (let rlp ((r 0) (good #t))
                         (if (fx< r rounds)
                             (let ((res (if (fx= (fxand (fx+ r wid) 1) 0)
                                            (fiber-barrier-wait-timeout! bar 2.0 'bad-to)
                                            (fiber-barrier-wait! bar))))
                               (if (and (fx= wid 0) (fx= r 12)) (##gc))
                               (cond
                                 ((eq? res #t)
                                  (atomic-fxbox+/fetch! leaders 1)
                                  (rlp (fx+ r 1) good))
                                 ((eq? res #f)
                                  (rlp (fx+ r 1) good))
                                 (else
                                  (rlp (fx+ r 1) #f))))
                             (if (and good (eq? (continuation-mark-set-first #f mk) wid))
                                 (atomic-fxbox+/fetch! ok 1)
                                 (atomic-fxbox+/fetch! bad 1))))))
                   nu)
                  (lp (fx+ id 1)))))))
       (if (and (fx= (atomic-fxbox-ref leaders) rounds)
                (fx= (fiber-barrier-generation bar) rounds))
           (atomic-fxbox+/fetch! ok 1)
           (atomic-fxbox+/fetch! bad 1))))
   workers: p)
  ;; Non-fiber OS-thread fallback check
  (let ((b2 (make-fiber-barrier 2)))
    (test-equal 'os-bto (fiber-barrier-wait-timeout! b2 0.002 'os-bto))
    (test-equal 0 (fiber-barrier-generation b2)))
  (test-equal 9 (atomic-fxbox-ref ok))
  (test-equal 0 (atomic-fxbox-ref bad)))
