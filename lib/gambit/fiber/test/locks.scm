;;;============================================================================

;;; File: "locks.scm"

;;; (gambit fiber) — Mutex, Barrier, RWLock, Condvar, Once, Latch & Notify Tests

;;;============================================================================

;; Lock-free fiber-mutex: validation, double-unlock guard, exception-safe
;; unwind release, and 40-fiber x 50-op = 2,000 strict mutual exclusion stress.
(let ((m (make-fiber-mutex)))
  (test-equal #t (fiber-mutex? m))
  (test-equal #f (fiber-mutex? 'not-mtx))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-mutex-try-lock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-mutex-lock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-mutex-unlock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-mutex 'bad (lambda () 1)) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-mutex m 'bad) #f)))
  ;; Unlocking an unlocked mutex must raise an error
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-mutex-unlock! m) #f)))
  (test-equal #t (fiber-mutex-try-lock! m))
  (test-equal #f (fiber-mutex-try-lock! m))
  (fiber-mutex-unlock! m)
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-mutex-unlock! m) #f))))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (mtx (make-fiber-mutex))
       (cur-active (make-atomic-fxbox 0))
       (max-active (make-atomic-fxbox 0))
       (non-atomic-sum 0)
       (unwind-err #f)
       (post-unwind-locked? #f))
  (run-fibers
   (lambda ()
     ;; Exception inside with-fiber-mutex must release the mutex cleanly
     (set! unwind-err
       (with-exception-catcher
        (lambda (e) e)
        (lambda ()
          (with-fiber-mutex mtx (lambda () (raise 'mtx-boom))))))
     (set! post-unwind-locked? (fiber-mutex-try-lock! mtx))
     (if post-unwind-locked? (fiber-mutex-unlock! mtx))
     ;; 40 fibers x 50 critical sections = 2,000 strictly serialized updates
     (with-nursery
      (lambda (n)
        (let lp ((i 0))
          (if (fx< i 40)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let inner ((k 0))
                     (if (fx< k 50)
                         (begin
                           (with-fiber-mutex
                            mtx
                            (lambda ()
                              (let ((now (fx+ (atomic-fxbox+/fetch! cur-active 1) 1)))
                                (let mx ()
                                  (let ((m (atomic-fxbox-ref max-active)))
                                    (if (fx> now m)
                                        (if (not (fx= (atomic-fxbox-compare-and-swap! max-active m now) m))
                                            (mx)))))
                                (let ((prev non-atomic-sum))
                                  (if (fx= (fxand k 7) 0) (fiber-yield))
                                  (set! non-atomic-sum (fx+ prev 1)))
                                (atomic-fxbox+/fetch! cur-active -1))))
                           (inner (fx+ k 1))))))
                 n)
                (lp (fx+ i 1))))))))
   workers: w)
  (test-equal 'mtx-boom unwind-err)
  (test-equal #t post-unwind-locked?)
  (test-equal 1 (atomic-fxbox-ref max-active))
  (test-equal 0 (atomic-fxbox-ref cur-active))
  (test-equal 2000 non-atomic-sum))

;; Reusable multi-generation fiber-barrier: validation, parties=1 fast path,
;; and 8 fibers x 5 consecutive generations verifying exact single-leader
;; election per generation and strict lockstep phase ordering.
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-barrier 0) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-barrier -3) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-barrier 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-barrier-wait! 'bad) #f)))
(let ((b1 (make-fiber-barrier 1)))
  (test-equal #t (fiber-barrier? b1))
  (test-equal #t (fiber-barrier-wait! b1))
  (test-equal #t (fiber-barrier-wait! b1)))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (parties 8)
       (gens 5)
       (bar (make-fiber-barrier parties))
       (phase-marks (make-vector parties -1))
       (gen-leaders (make-vector gens 0))
       (total-leaders (make-atomic-fxbox 0))
       (ordering-errors (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        (let lp ((id 0))
          (if (fx< id parties)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let glp ((g 0))
                     (if (fx< g gens)
                         (begin
                           (if (fx= (fxand (fx+ id g) 3) 0) (fiber-yield))
                           (vector-set! phase-marks id g)
                           (let ((leader? (fiber-barrier-wait! bar)))
                             (if leader?
                                 (begin
                                   (atomic-fxbox+/fetch! total-leaders 1)
                                   (vector-set! gen-leaders g
                                                (fx+ (vector-ref gen-leaders g) 1))))
                             ;; Every party must have recorded phase >= g before anyone exits gen g
                             (let chk ((j 0))
                               (if (fx< j parties)
                                   (begin
                                     (if (fx< (vector-ref phase-marks j) g)
                                         (atomic-fxbox+/fetch! ordering-errors 1))
                                     (chk (fx+ j 1)))))
                             ;; Second barrier ensures all readers finish checking gen g before g+1 writes
                             (fiber-barrier-wait! bar)
                             (glp (fx+ g 1)))))))
                 n)
                (lp (fx+ id 1))))))))
   workers: w)
  (test-equal gens (atomic-fxbox-ref total-leaders))
  (test-equal 0 (atomic-fxbox-ref ordering-errors))
  (let chk ((g 0))
    (if (fx< g gens)
        (begin
          (test-equal 1 (vector-ref gen-leaders g))
          (chk (fx+ g 1))))))

;; Writer-fair lock-free fiber-rwlock: validation, double/cross-unlock guards,
;; writer-fairness (queued writer blocks new fast-path readers), exception-safe
;; unwind release, and 24-reader + 8-writer multi-core exclusion & zero torn reads.
(let ((rw (make-fiber-rwlock)))
  (test-equal #t (fiber-rwlock? rw))
  (test-equal #f (fiber-rwlock? 'not-rw))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-try-read-lock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-lock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-unlock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-try-write-lock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-lock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-unlock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-read-lock 'bad (lambda () 1)) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-write-lock rw 'bad) #f)))
  ;; Double-unlock & cross-unlock must raise errors
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-unlock! rw) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-unlock! rw) #f)))
  ;; Multiple concurrent readers block writers; cross-unlock rejected
  (test-equal #t (fiber-rwlock-try-read-lock! rw))
  (test-equal #t (fiber-rwlock-try-read-lock! rw))
  (test-equal #f (fiber-rwlock-try-write-lock! rw))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-unlock! rw) #f)))
  (fiber-rwlock-read-unlock! rw)
  (test-equal #f (fiber-rwlock-try-write-lock! rw))
  (fiber-rwlock-read-unlock! rw)
  ;; Exclusive writer blocks readers and other writers; cross-unlock rejected
  (test-equal #t (fiber-rwlock-try-write-lock! rw))
  (test-equal #f (fiber-rwlock-try-read-lock! rw))
  (test-equal #f (fiber-rwlock-try-write-lock! rw))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-unlock! rw) #f)))
  (fiber-rwlock-write-unlock! rw)
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-unlock! rw) #f))))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (rw (make-fiber-rwlock))
       (active-r (make-atomic-fxbox 0))
       (active-w (make-atomic-fxbox 0))
       (overlap-errs (make-atomic-fxbox 0))
       (torn-reads (make-atomic-fxbox 0))
       (reads-done (make-atomic-fxbox 0))
       (shared-a 0)
       (shared-b 0)
       (r-unwind-err #f)
       (w-unwind-err #f)
       (writer-fair-blocked? #f))
  (run-fibers
   (lambda ()
     ;; 1. Exception unwind releases both read and write locks cleanly
     (set! r-unwind-err
       (with-exception-catcher
        (lambda (e) e)
        (lambda () (with-fiber-read-lock rw (lambda () (raise 'rw-r-boom))))))
     (set! w-unwind-err
       (with-exception-catcher
        (lambda (e) e)
        (lambda () (with-fiber-write-lock rw (lambda () (raise 'rw-w-boom))))))
     ;; 2. Writer-fairness: queued writer blocks new fast-path try-read-lock!
     (let ((writer-ran? #f))
       (with-nursery
        (lambda (n)
          (fiber-rwlock-read-lock! rw)
          (fiber-spawn
           (lambda ()
             (with-fiber-write-lock rw (lambda () (set! writer-ran? #t))))
           n)
          (fiber-sleep! 0.01)
          (set! writer-fair-blocked? (not (fiber-rwlock-try-read-lock! rw)))
          (fiber-rwlock-read-unlock! rw)))
       (test-equal #t writer-ran?))
     ;; 3. Multi-core stress: 24 readers x 60 + 8 writers x 25 = 200 writes, 1440 reads
     (with-nursery
      (lambda (n)
        (let rlp ((i 0))
          (if (fx< i 24)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let inner ((k 0))
                     (if (fx< k 60)
                         (begin
                           (with-fiber-read-lock
                            rw
                            (lambda ()
                              (atomic-fxbox+/fetch! active-r 1)
                              (if (not (fx= (atomic-fxbox-ref active-w) 0))
                                  (atomic-fxbox+/fetch! overlap-errs 1))
                              (let ((a shared-a))
                                (if (fx= (fxand k 7) 0) (fiber-yield))
                                (let ((b shared-b))
                                  (if (not (fx= a b))
                                      (atomic-fxbox+/fetch! torn-reads 1))))
                              (atomic-fxbox+/fetch! active-r -1)
                              (atomic-fxbox+/fetch! reads-done 1)))
                           (inner (fx+ k 1))))))
                 n)
                (rlp (fx+ i 1)))))
        (let wlp ((i 0))
          (if (fx< i 8)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let inner ((k 0))
                     (if (fx< k 25)
                         (begin
                           (with-fiber-write-lock
                            rw
                            (lambda ()
                              (let ((nw (fx+ (atomic-fxbox+/fetch! active-w 1) 1)))
                                (if (or (not (fx= nw 1))
                                        (not (fx= (atomic-fxbox-ref active-r) 0)))
                                    (atomic-fxbox+/fetch! overlap-errs 1))
                                (let ((next (fx+ shared-a 1)))
                                  (set! shared-a next)
                                  (if (fx= (fxand k 3) 0) (fiber-yield))
                                  (set! shared-b next))
                                (atomic-fxbox+/fetch! active-w -1))))
                           (inner (fx+ k 1))))))
                 n)
                (wlp (fx+ i 1))))))))
   workers: w)
  (test-equal 'rw-r-boom r-unwind-err)
  (test-equal 'rw-w-boom w-unwind-err)
  (test-equal #t writer-fair-blocked?)
  (test-equal 0 (atomic-fxbox-ref overlap-errs))
  (test-equal 0 (atomic-fxbox-ref torn-reads))
  (test-equal 0 (atomic-fxbox-ref active-r))
  (test-equal 0 (atomic-fxbox-ref active-w))
  (test-equal 1440 (atomic-fxbox-ref reads-done))
  (test-equal 200 shared-a)
  (test-equal 200 shared-b))

;; Fiber condition variable (fiber-condvar): validation, unlocked-mutex check,
;; timeout: 0 & 0.015s re-acquiring mutex, early-cancelled 10s timeout on signal,
;; broadcast wakeup to 12 parked waiters, and 4x100 producer-consumer bounded
;; buffer built strictly on fiber-mutex + two fiber-condvars.
(let ((cv (make-fiber-condvar))
      (mtx (make-fiber-mutex)))
  (test-equal #t (fiber-condvar? cv))
  (test-equal #f (fiber-condvar? 'not-cv))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-condvar-wait! 'bad mtx) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-condvar-wait! cv 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-condvar-wait! cv mtx -1) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-condvar-signal! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-condvar-broadcast! 'bad) #f)))
  ;; Waiting with an unlocked mutex must raise an error
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-condvar-wait! cv mtx) #f))))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (to0-res 'unset)
       (to0-held? #f)
       (to15-res 'unset)
       (to15-held? #f)
       (sig-res 'unset)
       (sig-held? #f)
       (bcast-woken (make-atomic-fxbox 0))
       (pc-sum (make-atomic-fxbox 0))
       (pc-cnt (make-atomic-fxbox 0))
       (t0 (real-time)))
  (run-fibers
   (lambda ()
     ;; 1. Timeout 0 & 0.015s return #f and guarantee mutex is re-acquired
     (let ((cv (make-fiber-condvar))
           (mtx (make-fiber-mutex)))
       (with-fiber-mutex
        mtx
        (lambda ()
          (set! to0-res (fiber-condvar-wait! cv mtx 0))
          (set! to0-held? (not (fiber-mutex-try-lock! mtx)))
          (set! to15-res (fiber-condvar-wait! cv mtx 0.015))
          (set! to15-held? (not (fiber-mutex-try-lock! mtx))))))
     ;; 2. Signal wakes waiter with 10s timeout in <0.5s, returns #t & holds mutex
     (let ((cv (make-fiber-condvar))
           (mtx (make-fiber-mutex))
           (ready? #f))
       (with-nursery
        (lambda (n)
          (fiber-spawn
           (lambda ()
             (fiber-sleep! 0.008)
             (with-fiber-mutex
              mtx
              (lambda ()
                (set! ready? #t)
                (fiber-condvar-signal! cv))))
           n)
          (with-fiber-mutex
           mtx
           (lambda ()
             (let lp ()
               (if (not ready?)
                   (begin
                     (set! sig-res (fiber-condvar-wait! cv mtx 10.0))
                     (lp))))
             (set! sig-held? (not (fiber-mutex-try-lock! mtx))))))))
     ;; 3. Broadcast wakes all 12 parked waiters simultaneously
     (let ((cv (make-fiber-condvar))
           (mtx (make-fiber-mutex))
           (go? #f)
           (parked (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (n)
          (let lp ((i 0))
            (if (fx< i 12)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (with-fiber-mutex
                      mtx
                      (lambda ()
                        (atomic-fxbox+/fetch! parked 1)
                        (let wait ()
                          (if (not go?)
                              (begin
                                (fiber-condvar-wait! cv mtx)
                                (wait))))
                        (atomic-fxbox+/fetch! bcast-woken 1))))
                   n)
                  (lp (fx+ i 1)))))
          (let wait-all ()
            (if (fx< (atomic-fxbox-ref parked) 12)
                (begin (fiber-yield) (wait-all))))
          (with-fiber-mutex
           mtx
           (lambda ()
             (set! go? #t)
             (fiber-condvar-broadcast! cv))))))
     ;; 4. Bounded buffer (cap = 4): 4 producers x 100 items, 4 consumers via mutex + 2 condvars
     (let ((mtx (make-fiber-mutex))
           (not-full (make-fiber-condvar))
           (not-empty (make-fiber-condvar))
           (buf (make-vector 4 0))
           (hd 0)
           (tl 0)
           (cnt 0)
           (done-prods 0))
       (with-nursery
        (lambda (n)
          (let plp ((id 0))
            (if (fx< id 4)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let inner ((k 0))
                       (if (fx< k 100)
                           (begin
                             (with-fiber-mutex
                              mtx
                              (lambda ()
                                (let wait-space ()
                                  (if (fx= cnt 4)
                                      (begin (fiber-condvar-wait! not-full mtx) (wait-space))))
                                (vector-set! buf tl k)
                                (set! tl (fxmodulo (fx+ tl 1) 4))
                                (set! cnt (fx+ cnt 1))
                                (fiber-condvar-signal! not-empty)))
                             (inner (fx+ k 1)))))
                     (with-fiber-mutex
                      mtx
                      (lambda ()
                        (set! done-prods (fx+ done-prods 1))
                        (if (fx= done-prods 4)
                            (fiber-condvar-broadcast! not-empty)))))
                   n)
                  (plp (fx+ id 1)))))
          (let clp ((id 0))
            (if (fx< id 4)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let inner ((lsum 0) (lcnt 0))
                       (let ((val
                              (with-fiber-mutex
                               mtx
                               (lambda ()
                                 (let wait-item ()
                                   (cond
                                     ((fx> cnt 0)
                                      (let ((v (vector-ref buf hd)))
                                        (set! hd (fxmodulo (fx+ hd 1) 4))
                                        (set! cnt (fx- cnt 1))
                                        (fiber-condvar-signal! not-full)
                                        v))
                                     ((fx= done-prods 4)
                                      #!eof)
                                     (else
                                      (fiber-condvar-wait! not-empty mtx)
                                      (wait-item))))))))
                         (if (eof-object? val)
                             (begin
                               (atomic-fxbox+/fetch! pc-sum lsum)
                               (atomic-fxbox+/fetch! pc-cnt lcnt))
                             (inner (fx+ lsum val) (fx+ lcnt 1))))))
                   n)
                  (clp (fx+ id 1)))))))))
   workers: w)
  (test-equal #f to0-res)
  (test-equal #t to0-held?)
  (test-equal #f to15-res)
  (test-equal #t to15-held?)
  (test-equal #t sig-res)
  (test-equal #t sig-held?)
  (test-equal #t (< (- (real-time) t0) 0.5))
  (test-equal 12 (atomic-fxbox-ref bcast-woken))
  (test-equal 400 (atomic-fxbox-ref pc-cnt))
  (test-equal (fx* 4 4950) (atomic-fxbox-ref pc-sum)))

;; Poison-free single-init fiber-once: validation, 16-fiber race executing
;; initializer strictly once, and poison-free rollback & retry when initial
;; attempts raise exceptions while sibling waiters are parked.
(let ((o (make-fiber-once)))
  (test-equal #t (fiber-once? o))
  (test-equal #f (fiber-once? 'not-once))
  (test-equal #f (fiber-once-done? o))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-once-done? 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-once-call! 'bad (lambda () 1)) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-once-call! o 'bad) #f))))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (init-runs (make-atomic-fxbox 0))
       (results (make-vector 16 #f))
       (retry-attempts (make-atomic-fxbox 0))
       (retry-errs (make-atomic-fxbox 0))
       (retry-ok (make-atomic-fxbox 0))
       (o1 (make-fiber-once))
       (o2 (make-fiber-once)))
  (run-fibers
   (lambda ()
     ;; 1. 16 competing fibers -> strictly 1 initializer run, all get 9001
     (with-nursery
      (lambda (n)
        (let lp ((i 0))
          (if (fx< i 16)
              (let ((idx i))
                (fiber-spawn
                 (lambda ()
                   (if (fx= (fxand idx 3) 0) (fiber-yield))
                   (vector-set! results idx
                     (fiber-once-call!
                      o1
                      (lambda ()
                        (fiber-sleep! 0.008)
                        (atomic-fxbox+/fetch! init-runs 1)
                        9001))))
                 n)
                (lp (fx+ i 1)))))))
     ;; 2. Poison-free retry: first 2 attempts fail, 3rd commits for all callers
     (with-nursery
      (lambda (n)
        (let lp ((i 0))
          (if (fx< i 8)
              (begin
                (fiber-spawn
                 (lambda ()
                   (with-exception-catcher
                    (lambda (e)
                      (if (eq? e 'init-transient-fail)
                          (atomic-fxbox+/fetch! retry-errs 1)))
                    (lambda ()
                      (let ((v (fiber-once-call!
                                o2
                                (lambda ()
                                  (let ((att (fx+ (atomic-fxbox+/fetch! retry-attempts 1) 1)))
                                    (fiber-yield)
                                    (if (fx<= att 2)
                                        (raise 'init-transient-fail)
                                        'recovered-ok))))))
                        (if (eq? v 'recovered-ok)
                            (atomic-fxbox+/fetch! retry-ok 1))))))
                 n)
                (lp (fx+ i 1))))))))
   workers: w)
  (test-equal #t (fiber-once-done? o1))
  (test-equal 1 (atomic-fxbox-ref init-runs))
  (let chk ((i 0) (bad 0))
    (if (fx= i 16)
        (test-equal 0 bad)
        (chk (fx+ i 1) (if (fx= (vector-ref results i) 9001) bad (fx+ bad 1)))))
  (test-equal #t (fiber-once-done? o2))
  (test-equal 2 (atomic-fxbox-ref retry-errs))
  (test-equal 6 (atomic-fxbox-ref retry-ok))
  (test-equal 'recovered-ok (fiber-once-call! o2 (lambda () 'should-not-run))))

;; Lock-free countdown fiber-latch: validation, pre-closed count=0, 16-worker
;; concurrent countdown with strictly 1 zero-crossing, extra count-down no-op,
;; 6-waiter broadcast, and fiber-select composition via fiber-latch-channel.
(let ((l0 (make-fiber-latch 0)))
  (test-equal #t (fiber-latch? l0))
  (test-equal #f (fiber-latch? 'not-latch))
  (test-equal 0 (fiber-latch-count l0))
  (test-equal #f (fiber-latch-count-down! l0))
  (test-equal #t (fiber-channel-closed? (fiber-latch-channel l0)))
  (fiber-latch-wait! l0)
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-latch -1) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-latch-count 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-latch-channel 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-latch-count-down! l0 -1) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-latch-wait! 'bad) #f))))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (latch (make-fiber-latch 16))
       (zero-crosses (make-atomic-fxbox 0))
       (waiters-woken (make-atomic-fxbox 0))
       (sel-latch-res #f))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        ;; 6 broadcast waiters + 1 fiber-select waiter
        (let wlp ((i 0))
          (if (fx< i 6)
              (begin
                (fiber-spawn
                 (lambda ()
                   (fiber-latch-wait! latch)
                   (if (fx= (fiber-latch-count latch) 0)
                       (atomic-fxbox+/fetch! waiters-woken 1)))
                 n)
                (wlp (fx+ i 1)))))
        (fiber-spawn
         (lambda ()
           (set! sel-latch-res
             (fiber-select
               (recv: (fiber-latch-channel latch) (_) 'latch-fired)
               (timeout: 2.0 'timed-out))))
         n)
        ;; 16 workers counting down concurrently
        (let clp ((i 0))
          (if (fx< i 16)
              (begin
                (fiber-spawn
                 (lambda ()
                   (if (fx= (fxand i 3) 0) (fiber-yield))
                   (if (fiber-latch-count-down! latch)
                       (atomic-fxbox+/fetch! zero-crosses 1)))
                 n)
                (clp (fx+ i 1))))))))
   workers: w)
  (test-equal 0 (fiber-latch-count latch))
  (test-equal #f (fiber-latch-count-down! latch))
  (test-equal 1 (atomic-fxbox-ref zero-crosses))
  (test-equal 6 (atomic-fxbox-ref waiters-woken))
  (test-equal 'latch-fired sel-latch-res))


;; Permit-storing event notify (fiber-notify): validation, stored-permit
;; coalescing (clamped at 1), notify-waiters! non-storing semantics, 12-waiter
;; broadcast wakeup, timeout handling, and multi-core notify-one stress.
(test-assert (not (fiber-notify? 123)))
(test-error (fiber-notify-one! 123))
(test-error (fiber-notify-waiters! 123))
(test-error (fiber-notify-wait! 123))
(test-error (fiber-notify-wait! (make-fiber-notify) -1))
(test-error (fiber-notify-wait! (make-fiber-notify) 'bad))

(run-fibers
 (lambda ()
   ;; Coalesced single stored permit: multiple notify-one! with 0 waiters store at most 1
   (let ((n (make-fiber-notify)))
     (test-assert (fiber-notify? n))
     (fiber-notify-one! n)
     (fiber-notify-one! n)
     (fiber-notify-one! n)
     (test-equal #t (fiber-notify-wait! n 0.05 'timeout))
     (test-equal 'timeout (fiber-notify-wait! n 0.01 'timeout)))

   ;; notify-waiters! with 0 waiters does NOT store a lingering permit
   (let ((n (make-fiber-notify)))
     (fiber-notify-waiters! n)
     (test-equal 'timeout (fiber-notify-wait! n 0.01 'timeout)))

   ;; notify-waiters! wakes all 12 parked waiters simultaneously
   (let ((n (make-fiber-notify))
         (ready (make-atomic-fxbox 0))
         (woken (make-atomic-fxbox 0)))
     (with-nursery
      (lambda (nu)
        (let loop ((i 0))
          (if (fx< i 12)
              (begin
                (fiber-spawn
                 (lambda ()
                   (atomic-fxbox+/fetch! ready 1)
                   (if (eq? (fiber-notify-wait! n 2.0 'timeout) #t)
                       (atomic-fxbox+/fetch! woken 1)))
                 nu)
                (loop (fx+ i 1)))))
        (let spin ()
          (if (fx< (atomic-fxbox-ref ready) 12)
              (begin (fiber-yield) (spin))))
        (fiber-sleep! 0.005)
        (fiber-notify-waiters! n)))
     (test-equal 12 (atomic-fxbox-ref woken))
     ;; No lingering permit stored after broadcast
     (test-equal 'timeout (fiber-notify-wait! n 0.005 'timeout)))

   ;; Multi-core notify-one! ping-pong across 200 sequential wakeups
   (let ((n1 (make-fiber-notify))
         (n2 (make-fiber-notify))
         (count (make-atomic-fxbox 0)))
     (with-nursery
      (lambda (nu)
        (fiber-spawn
         (lambda ()
           (let lp ((i 0))
             (if (fx< i 200)
                 (begin
                   (fiber-notify-wait! n1)
                   (atomic-fxbox+/fetch! count 1)
                   (fiber-notify-one! n2)
                   (lp (fx+ i 1))))))
         nu)
        (fiber-spawn
         (lambda ()
           (let lp ((i 0))
             (if (fx< i 200)
                 (begin
                   (fiber-notify-one! n1)
                   (fiber-notify-wait! n2)
                   (lp (fx+ i 1))))))
         nu)))
     (test-equal 200 (atomic-fxbox-ref count)))))

;;;----------------------------------------------------------------------------
;;; Lazy Token-Bucket Rate Limiter (fiber-rate-limiter)

;; Validation
(test-equal #f (fiber-rate-limiter? 42))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-rate-limiter 0) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-rate-limiter -5 2) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-rate-limiter 10 0) #f)))
(let ((rl (make-fiber-rate-limiter 10 2)))
  (test-equal #t (fiber-rate-limiter? rl))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rate-limiter-try-acquire! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rate-limiter-try-acquire! rl 0) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rate-limiter-try-acquire! rl 3) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rate-limiter-acquire! rl 3) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rate-limiter-acquire! rl 1 -0.1) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-rate-limit 'bad (lambda () 1)) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-rate-limit rl 'bad) #f))))

(run-fibers
 (lambda ()
   ;; Burst cap & non-blocking exhaustion + timeout failure
   (let ((rl (make-fiber-rate-limiter 2 3)))
     (test-equal #t (fiber-rate-limiter-try-acquire! rl 1))
     (test-equal #t (fiber-rate-limiter-try-acquire! rl 2))
     (test-equal #f (fiber-rate-limiter-try-acquire! rl 1))
     (test-equal #f (fiber-rate-limiter-acquire! rl 1 0.005)))

   ;; Lazy refill over time & burst clamp + with-fiber-rate-limit
   (let ((rl (make-fiber-rate-limiter 200 2)))
     (test-equal #t (fiber-rate-limiter-try-acquire! rl 2))
     (test-equal #f (fiber-rate-limiter-try-acquire! rl 1))
     (fiber-sleep! 0.025)
     ;; Clamped to burst = 2 (cannot acquire 3, can acquire 2, 3rd fails)
     (test-equal #t (fiber-rate-limiter-try-acquire! rl 2))
     (test-equal #f (fiber-rate-limiter-try-acquire! rl 1))
     (test-equal 'paced (with-fiber-rate-limit rl (lambda () 'paced))))

   ;; Multi-fiber SMP pacing conservation (12 fibers x 1 token at 500 tokens/s, burst=2)
   (let ((rl (make-fiber-rate-limiter 500 2))
         (granted (make-atomic-fxbox 0))
         (t0 (real-time)))
     (with-nursery
      (lambda (nu)
        (let lp ((i 0))
          (if (fx< i 12)
              (begin
                (fiber-spawn
                 (lambda ()
                   (if (fiber-rate-limiter-acquire! rl 1 2.0)
                       (atomic-fxbox+/fetch! granted 1)))
                 nu)
                (lp (fx+ i 1)))))))
     (let ((elapsed (- (real-time) t0)))
       (test-equal 12 (atomic-fxbox-ref granted))
       ;; 12 tokens with initial burst 2 => need 10 refilled tokens at 500/s => >= 15ms (slack for clock jitter)
       (test-equal #t (>= elapsed 0.015))))))

;;;----------------------------------------------------------------------------
;;; Lock-Free Single-Word One-Shot Channel (fiber-oneshot) & Wait-Bit Mutex Stress

;; Validation
(test-equal #f (fiber-oneshot? 123))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-oneshot-send! 'bad 1) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-oneshot-try-recv! 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-oneshot-recv! 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-oneshot-close! 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-oneshot-closed? 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-oneshot-ready? 'bad) #f)))

;; Send-before-recv & close-before-recv (including #f payload edge case)
(let ((os (make-fiber-oneshot)))
  (test-equal #t (fiber-oneshot? os))
  (test-equal #f (fiber-oneshot-closed? os))
  (test-equal #f (fiber-oneshot-ready? os))
  (test-equal 'empty (fiber-oneshot-try-recv! os 'empty))
  (test-equal #t (fiber-oneshot-send! os #f))
  (test-equal #f (fiber-oneshot-send! os 'second))
  (test-equal #f (fiber-oneshot-close! os))
  (test-equal #f (fiber-oneshot-closed? os))
  (test-equal #t (fiber-oneshot-ready? os))
  (test-equal #f (fiber-oneshot-try-recv! os 'empty))
  (test-equal #f (fiber-oneshot-recv! os)))

(let ((os (make-fiber-oneshot)))
  (test-equal #t (fiber-oneshot-close! os))
  (test-equal #f (fiber-oneshot-close! os))
  (test-equal #f (fiber-oneshot-send! os 'too-late))
  (test-equal #t (fiber-oneshot-closed? os))
  (test-equal #t (fiber-oneshot-ready? os))
  (test-equal #!eof (fiber-oneshot-try-recv! os 'empty))
  (test-equal #!eof (fiber-oneshot-recv! os)))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p))))
  (run-fibers
   (lambda ()
     ;; 1. Recv-park-then-send direct handoff (including #f payload)
     (let ((os (make-fiber-oneshot))
           (got 'unset))
       (with-nursery
        (lambda (nu)
          (fiber-spawn (lambda () (set! got (fiber-oneshot-recv! os))) nu)
          (fiber-yield)
          (test-equal #t (fiber-oneshot-send! os #f))))
       (test-equal #f got))

     ;; 2. Recv-park-then-close wakes parked receiver with #!eof
     (let ((os (make-fiber-oneshot))
           (got 'unset))
       (with-nursery
        (lambda (nu)
          (fiber-spawn (lambda () (set! got (fiber-oneshot-recv! os))) nu)
          (fiber-yield)
          (test-equal #t (fiber-oneshot-close! os))))
       (test-equal #!eof got)
       (test-equal #t (fiber-oneshot-closed? os)))

     ;; 3. Multi-core SMP oneshot race stress (400 send-vs-recv + 200 send-vs-close-vs-recv)
     (let ((sum (make-atomic-fxbox 0))
           (race-ok (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 400)
                (let ((os (make-fiber-oneshot)))
                  (fiber-spawn (lambda () (fiber-oneshot-send! os i)) nu)
                  (fiber-spawn (lambda () (atomic-fxbox+/fetch! sum (fiber-oneshot-recv! os))) nu)
                  (lp (fx+ i 1)))))
          (let lp2 ((i 0))
            (if (fx< i 200)
                (let ((os (make-fiber-oneshot))
                      (s-won (make-atomic-fxbox 0))
                      (c-won (make-atomic-fxbox 0)))
                  (fiber-spawn (lambda () (if (fiber-oneshot-send! os 'val) (atomic-fxbox-set! s-won 1))) nu)
                  (fiber-spawn (lambda () (if (fiber-oneshot-close! os) (atomic-fxbox-set! c-won 1))) nu)
                  (fiber-spawn
                   (lambda ()
                     (let ((v (fiber-oneshot-recv! os)))
                       (if (or (eq? v 'val) (eof-object? v))
                           (atomic-fxbox+/fetch! race-ok 1))))
                   nu)
                  (lp2 (fx+ i 1)))))))
       (test-equal 79800 (atomic-fxbox-ref sum))
       (test-equal 200 (atomic-fxbox-ref race-ok)))

     ;; 4. High-contention waiter-bit-in-state fiber-mutex SMP stress (12 fibers x 1000 ops)
     (let ((mtx (make-fiber-mutex))
           (ctr 0))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 12)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let jlp ((j 0))
                       (if (fx< j 1000)
                           (begin
                             (fiber-mutex-lock! mtx)
                             (set! ctr (fx+ ctr 1))
                             (fiber-mutex-unlock! mtx)
                             (jlp (fx+ j 1))))))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 12000 ctr))

     ;; 5. Waiter-bit-in-state fiber-semaphore SMP contention & batch release stress
     (let ((sem (make-fiber-semaphore 3))
           (active (make-atomic-fxbox 0))
           (max-active (make-atomic-fxbox 0))
           (done (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 12)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let jlp ((j 0))
                       (if (fx< j 250)
                           (begin
                             (fiber-semaphore-acquire! sem)
                             (let ((now (fx+ (atomic-fxbox+/fetch! active 1) 1)))
                               (let upd ()
                                 (let ((m (atomic-fxbox-ref max-active)))
                                   (if (and (fx> now m)
                                            (not (fx= (atomic-fxbox-compare-and-swap! max-active m now) m)))
                                       (upd)))))
                             (if (fx= (fxand j 7) 0) (fiber-yield))
                             (atomic-fxbox+/fetch! active -1)
                             (fiber-semaphore-release! sem 1)
                             (atomic-fxbox+/fetch! done 1)
                             (jlp (fx+ j 1))))))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 3000 (atomic-fxbox-ref done))
       (test-equal 0 (atomic-fxbox-ref active))
       (test-equal #t (fx<= (atomic-fxbox-ref max-active) 3)))

     ;; Batch permit release with leftover conservation (0 -> 8 waiters -> release 3 + 7 => 2 leftover)
     (let ((sem (make-fiber-semaphore 0))
           (woken (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 8)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (fiber-semaphore-acquire! sem)
                     (atomic-fxbox+/fetch! woken 1))
                   nu)
                  (lp (fx+ i 1)))))
          (fiber-sleep! 0.005)
          (fiber-semaphore-release! sem 3)
          (fiber-yield)
          (fiber-semaphore-release! sem 7)))
       (test-equal 8 (atomic-fxbox-ref woken))
       (test-equal #t (fiber-semaphore-try-acquire! sem))
       (test-equal #t (fiber-semaphore-try-acquire! sem))
       (test-equal #f (fiber-semaphore-try-acquire! sem)))

     ;; 6. Waiter-bit-in-state writer-fair fiber-rwlock SMP contention & exclusion stress
     (let ((rw (make-fiber-rwlock))
           (readers (make-atomic-fxbox 0))
           (writers (make-atomic-fxbox 0))
           (bad (make-atomic-fxbox 0))
           (r-ops (make-atomic-fxbox 0))
           (w-ops (make-atomic-fxbox 0)))
       ;; Unlock-when-unlocked error checks
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-unlock! rw) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-unlock! rw) #f)))
       (with-nursery
        (lambda (nu)
          (let rlp ((i 0))
            (if (fx< i 8)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let jlp ((j 0))
                       (if (fx< j 200)
                           (begin
                             (fiber-rwlock-read-lock! rw)
                             (atomic-fxbox+/fetch! readers 1)
                             (if (fx> (atomic-fxbox-ref writers) 0)
                                 (atomic-fxbox+/fetch! bad 1))
                             (if (fx= (fxand j 7) 0) (fiber-yield))
                             (atomic-fxbox+/fetch! readers -1)
                             (fiber-rwlock-read-unlock! rw)
                             (atomic-fxbox+/fetch! r-ops 1)
                             (jlp (fx+ j 1))))))
                   nu)
                  (rlp (fx+ i 1)))))
          (let wlp ((i 0))
            (if (fx< i 4)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let jlp ((j 0))
                       (if (fx< j 150)
                           (begin
                             (fiber-rwlock-write-lock! rw)
                             (let ((w-now (fx+ (atomic-fxbox+/fetch! writers 1) 1)))
                               (if (or (fx> w-now 1) (fx> (atomic-fxbox-ref readers) 0))
                                   (atomic-fxbox+/fetch! bad 1)))
                             (if (fx= (fxand j 3) 0) (fiber-yield))
                             (atomic-fxbox+/fetch! writers -1)
                             (fiber-rwlock-write-unlock! rw)
                             (atomic-fxbox+/fetch! w-ops 1)
                             (jlp (fx+ j 1))))))
                   nu)
                  (wlp (fx+ i 1)))))))
       (test-equal 0 (atomic-fxbox-ref bad))
       (test-equal 1600 (atomic-fxbox-ref r-ops))
       (test-equal 600 (atomic-fxbox-ref w-ops))
       ;; Lock is cleanly free after stress
       (test-equal #t (fiber-rwlock-try-write-lock! rw))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-unlock! rw) #f)))
       (fiber-rwlock-write-unlock! rw))

     ;; 7. Lock-free 3-state fiber-notify: stored permit, broadcast, timeout-vs-notify zero-loss
     (let ((n (make-fiber-notify)))
       ;; notify-waiters! on empty stores NO permit
       (fiber-notify-waiters! n)
       (test-equal 'to (fiber-notify-wait! n 0 'to))
       ;; notify-one! coalesces at most 1 permit; notify-waiters! preserves stored permit
       (fiber-notify-one! n)
       (fiber-notify-one! n)
       (fiber-notify-waiters! n)
       (test-equal #t (fiber-notify-wait! n 0 'to))
       (test-equal 'to (fiber-notify-wait! n 0 'to))
       ;; Broadcast wakes all 8 parked waiters without storing a lingering permit
       (let ((ready (make-atomic-fxbox 0))
             (woken (make-atomic-fxbox 0)))
         (with-nursery
          (lambda (nu)
            (let lp ((i 0))
              (if (fx< i 8)
                  (begin
                    (fiber-spawn
                     (lambda ()
                       (atomic-fxbox+/fetch! ready 1)
                       (if (eq? (fiber-notify-wait! n 2.0 'to) #t)
                           (atomic-fxbox+/fetch! woken 1)))
                     nu)
                    (lp (fx+ i 1)))))
            (let spin ()
              (if (fx< (atomic-fxbox-ref ready) 8)
                  (begin (fiber-yield) (spin))))
            (fiber-sleep! 0.005)
            (fiber-notify-waiters! n)))
         (test-equal 8 (atomic-fxbox-ref woken))
         (test-equal 'to (fiber-notify-wait! n 0 'to))))

     ;; Timeout-vs-notify-one! zero lost permit race stress (60 rounds)
     (let ((ok-rounds 0))
       (let rlp ((r 0))
         (if (fx< r 60)
             (let ((n (make-fiber-notify))
                   (got #f))
               (with-nursery
                (lambda (nu)
                  (fiber-spawn (lambda () (set! got (fiber-notify-wait! n 0.001 'to))) nu)
                  (fiber-spawn (lambda () (fiber-yield) (fiber-notify-one! n)) nu)))
               (if (or (eq? got #t)
                       (eq? (fiber-notify-wait! n 0 'miss) #t))
                   (set! ok-rounds (fx+ ok-rounds 1)))
               (rlp (fx+ r 1)))))
       (test-equal 60 ok-rounds))

     ;; 8. Lazy done-ch + single-waiter fiber-latch stress & late channel close
     (let ((l0 (make-fiber-latch 0)))
       (test-equal 0 (fiber-latch-count l0))
       (fiber-latch-wait! l0)
       (let ((ch0 (fiber-latch-channel l0)))
         (test-equal #t (fiber-channel-closed? ch0))
         (test-equal 'done (fiber-select (recv: ch0 (_) 'done) (default: 'open)))))

     (let ((l1 (make-fiber-latch 5))
           (woken #f))
       (with-nursery
        (lambda (nu)
          (fiber-spawn (lambda () (fiber-latch-wait! l1) (set! woken #t)) nu)
          (fiber-yield)
          (test-equal #f (fiber-latch-count-down! l1 2))
          (test-equal 3 (fiber-latch-count l1))
          (test-equal #t (fiber-latch-count-down! l1 10))
          (test-equal #f (fiber-latch-count-down! l1 1))))
       (test-equal #t woken)
       (test-equal 0 (fiber-latch-count l1))
       ;; Late materialization after single-waiter completion is immediately closed
       (let ((ch1 (fiber-latch-channel l1)))
         (test-equal #t (fiber-channel-closed? ch1))))

     ;; Multi-waiter broadcast on lazy fiber-latch across SMP workers
     (let ((lm (make-fiber-latch 12))
           (done-w (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let wlp ((i 0))
            (if (fx< i 8)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (fiber-latch-wait! lm)
                     (atomic-fxbox+/fetch! done-w 1))
                   nu)
                  (wlp (fx+ i 1)))))
          (let clp ((i 0))
            (if (fx< i 12)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (fiber-yield)
                     (fiber-latch-count-down! lm 1))
                   nu)
                  (clp (fx+ i 1)))))))
       (test-equal 8 (atomic-fxbox-ref done-w))
       (test-equal 0 (fiber-latch-count lm)))

     ;; 9. Wait-free fiber-once-try-get (uninit, rollback, #f payload, committed)
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-once-try-get 'bad) #f)))
     (let ((o1 (make-fiber-once)))
       (test-equal #f (fiber-once-try-get o1))
       (test-equal 'unset (fiber-once-try-get o1 'unset))
       ;; Faulting init rolls back cleanly; try-get still returns default
       (test-equal 'err (with-exception-catcher (lambda (e) e)
                          (lambda () (fiber-once-call! o1 (lambda () (raise 'err))))))
       (test-equal 'unset (fiber-once-try-get o1 'unset))
       ;; Commit #f payload (distinguishable from custom default)
       (test-equal #f (fiber-once-call! o1 (lambda () #f)))
       (test-equal #t (fiber-once-done? o1))
       (test-equal #f (fiber-once-try-get o1 'unset)))

     ;; 10. 4-state waiter-bit fiber-once contended SMP commit & poison-free rollback stress
     (let ((o-stress (make-fiber-once))
           (attempts (make-atomic-fxbox 0))
           (errs (make-atomic-fxbox 0))
           (sum (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 12)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let retry ()
                       (let ((r (with-exception-catcher
                                 (lambda (e)
                                   (atomic-fxbox+/fetch! errs 1)
                                   'failed)
                                 (lambda ()
                                   (fiber-once-call!
                                    o-stress
                                    (lambda ()
                                      (let ((k (fx+ (atomic-fxbox+/fetch! attempts 1) 1)))
                                        (fiber-yield)
                                        (if (fx<= k 2)
                                            (raise 'transient)
                                            777))))))))
                         (if (eq? r 'failed)
                             (retry)
                             (atomic-fxbox+/fetch! sum r)))))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 3 (atomic-fxbox-ref attempts))
       (test-equal 2 (atomic-fxbox-ref errs))
       (test-equal 9324 (atomic-fxbox-ref sum))
       (test-equal 777 (fiber-once-try-get o-stress 'unset)))

     ;; 11. FIFO multi-permit waiter-bit fiber-semaphore & available-permits
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-available-permits 'bad) #f)))
     (let ((sem (make-fiber-semaphore 4)))
       (test-equal 4 (fiber-semaphore-available-permits sem))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-try-acquire! sem -1) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-acquire! sem -1) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-semaphore sem (lambda () 1) -1) #f)))
       ;; Zero-permit acquire is a no-op
       (test-equal #t (fiber-semaphore-try-acquire! sem 0))
       (test-equal #t (fiber-semaphore-acquire! sem 0))
       (test-equal 4 (fiber-semaphore-available-permits sem))
       ;; Uncontended multi-permit try-acquire / with-fiber-semaphore
       (test-equal #t (fiber-semaphore-try-acquire! sem 3))
       (test-equal 1 (fiber-semaphore-available-permits sem))
       (test-equal #f (fiber-semaphore-try-acquire! sem 2))
       (fiber-semaphore-release! sem 3)
       (test-equal 4 (fiber-semaphore-available-permits sem))
       (test-equal 'ok (with-fiber-semaphore sem
                         (lambda ()
                           (test-equal 1 (fiber-semaphore-available-permits sem))
                           'ok)
                         3))
       (test-equal 4 (fiber-semaphore-available-permits sem))
       ;; Strict FIFO zero-starvation: hold 2, waiter A asks for 3 (parks with 2 banked),
       ;; try-acquire(1) MUST return #f (no line-cutting!), waiter B asks for 1 (parks behind A).
       ;; Releasing 1 wakes A (holding 3), NOT B; releasing 1 more wakes B.
       (test-equal #t (fiber-semaphore-try-acquire! sem 2))
       (test-equal 2 (fiber-semaphore-available-permits sem))
       (let ((a-entered (make-fiber-oneshot))
             (a-got (make-fiber-oneshot))
             (b-entered (make-fiber-oneshot))
             (b-got (make-fiber-oneshot))
             (order '())
             (cutter-res 'unset))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! a-entered #t)
               (fiber-semaphore-acquire! sem 3)
               (set! order (cons 'A order))
               (fiber-oneshot-send! a-got #t)
               (fiber-semaphore-release! sem 3))
             nu)
            (fiber-oneshot-recv! a-entered)
            ;; Spin until A has parked (available-permits drops to 0 when wait-bit is set)
            (let wait-a ()
              (if (fx> (fiber-semaphore-available-permits sem) 0)
                  (begin (fiber-yield) (wait-a))))
            ;; Cutter MUST fail even though 2 permits are banked for A
            (set! cutter-res (fiber-semaphore-try-acquire! sem 1))
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! b-entered #t)
               (fiber-semaphore-acquire! sem 1)
               (set! order (cons 'B order))
               (fiber-oneshot-send! b-got #t)
               (fiber-semaphore-release! sem 1))
             nu)
            (fiber-oneshot-recv! b-entered)
            (fiber-yield)
            ;; Release 1 -> banked becomes 3 -> A wakes first, holds 3, releases 3 -> wakes B!
            (fiber-semaphore-release! sem 1)
            (fiber-oneshot-recv! a-got)
            (fiber-oneshot-recv! b-got)
            ;; Release our final held permit
            (fiber-semaphore-release! sem 1)))
         (test-equal #f cutter-res)
         (test-equal '(A B) (reverse order))
         (test-equal 4 (fiber-semaphore-available-permits sem))))

     ;; Multi-permit SMP conservation stress (cap=5, mixed 1/2/3 permit acquisitions across 12 fibers)
     (let ((sem (make-fiber-semaphore 5))
           (active (make-atomic-fxbox 0))
           (max-active (make-atomic-fxbox 0))
           (ops (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 12)
                (let ((need (fx+ 1 (fxmodulo i 3))))
                  (fiber-spawn
                   (lambda ()
                     (let jlp ((j 0))
                       (if (fx< j 120)
                           (begin
                             (with-fiber-semaphore
                              sem
                              (lambda ()
                                (let ((now (fx+ (atomic-fxbox+/fetch! active need) need)))
                                  (let upd ()
                                    (let ((m (atomic-fxbox-ref max-active)))
                                      (if (and (fx> now m)
                                               (not (fx= (atomic-fxbox-compare-and-swap! max-active m now) m)))
                                          (upd)))))
                                (if (fx= (fxand j 7) 0) (fiber-yield))
                                (atomic-fxbox+/fetch! active (fx- 0 need)))
                              need)
                             (atomic-fxbox+/fetch! ops 1)
                             (jlp (fx+ j 1))))))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 1440 (atomic-fxbox-ref ops))
       (test-equal 0 (atomic-fxbox-ref active))
       (test-equal #t (fx<= (atomic-fxbox-ref max-active) 5))
       (test-equal 5 (fiber-semaphore-available-permits sem)))

     ;; 12. Leader zero-capture multi-generation fiber-barrier SMP stress (8 parties x 100 gens)
     (let ((bar (make-fiber-barrier 8))
           (leaders (make-atomic-fxbox 0))
           (arrivals (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 8)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let glp ((g 0))
                       (if (fx< g 100)
                           (begin
                             (if (fx= (fxand (fx+ i g) 7) 0) (fiber-yield))
                             (if (fiber-barrier-wait! bar)
                                 (atomic-fxbox+/fetch! leaders 1))
                             (atomic-fxbox+/fetch! arrivals 1)
                             (glp (fx+ g 1))))))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 100 (atomic-fxbox-ref leaders))
       (test-equal 800 (atomic-fxbox-ref arrivals)))

     ;; 13. Dekker lock-free timed fiber-oneshot-recv-timeout! & timer heap compaction
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-oneshot-recv-timeout! 'bad 0.1) #f)))
     (let ((os (make-fiber-oneshot)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-oneshot-recv-timeout! os -1) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-oneshot-recv-timeout! os 'bad) #f)))
       ;; Zero-timeout & real-timeout leave oneshot cleanly reusable in EMPTY(0)
       (test-equal 'to0 (fiber-oneshot-recv-timeout! os 0 'to0))
       (test-equal 'to1 (fiber-oneshot-recv-timeout! os 0.005 'to1))
       ;; Reuse after timeout: send #f payload and receive it accurately
       (test-equal #t (fiber-oneshot-send! os #f))
       (test-equal #f (fiber-oneshot-recv-timeout! os 1.0 'to-never))
       (test-equal #f (fiber-oneshot-recv-timeout! os 0 'to-never)))

     ;; Closed oneshot returns #!eof immediately via recv-timeout!
     (let ((osc (make-fiber-oneshot)))
       (test-equal #t (fiber-oneshot-close! osc))
       (test-equal #!eof (fiber-oneshot-recv-timeout! osc 0 'to))
       (test-equal #!eof (fiber-oneshot-recv-timeout! osc 1.0 'to)))

     ;; Concurrent park-then-send & park-then-close on recv-timeout! + timer compaction burst
     (let ((ok-burst (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 200)
                (let ((os (make-fiber-oneshot))
                      (started (make-fiber-oneshot)))
                  (fiber-spawn
                   (lambda ()
                     (fiber-oneshot-send! started #t)
                     (let ((v (fiber-oneshot-recv-timeout! os 10.0 'to)))
                       (if (fx= v i) (atomic-fxbox+/fetch! ok-burst 1))))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (fiber-oneshot-recv! started)
                     (fiber-oneshot-send! os i))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 200 (atomic-fxbox-ref ok-burst)))

     ;; Live timer fires accurately right after 200 cancelled long-deadline timers compacted
     (let ((os-live (make-fiber-oneshot)))
       (test-equal 'live-fired (fiber-oneshot-recv-timeout! os-live 0.01 'live-fired)))

     ;; Dekker race stress: 120 rounds of tight 0.0003s timeout racing concurrent send!
     ;; Every round MUST either receive 77 directly OR time out and then observe 77 via recv!.
     (let ((race-ok 0))
       (let rlp ((r 0))
         (if (fx< r 120)
             (let ((os (make-fiber-oneshot))
                   (got 'unset))
               (with-nursery
                (lambda (nu)
                  (fiber-spawn
                   (lambda () (set! got (fiber-oneshot-recv-timeout! os 0.0003 'to)))
                   nu)
                  (fiber-spawn
                   (lambda () (if (fx= (fxand r 1) 0) (fiber-yield)) (fiber-oneshot-send! os 77))
                   nu)))
               (cond
                 ((eq? got 77)
                  (set! race-ok (fx+ race-ok 1)))
                 ((eq? got 'to)
                  ;; Oneshot cleanly reverted to EMPTY(0), so sender's 77 is still preserved!
                  (if (eq? (fiber-oneshot-recv! os) 77)
                      (set! race-ok (fx+ race-ok 1)))))
               (rlp (fx+ r 1)))))
       (test-equal 120 race-ok))

     ;; 14. Timed FIFO multi-permit fiber-semaphore-acquire-timeout! & head-of-line cascade
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-acquire-timeout! 'bad 0.1) #f)))
     (let ((sem (make-fiber-semaphore 4)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-acquire-timeout! sem -1) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-acquire-timeout! sem 'bad) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-acquire-timeout! sem 0.1 -1) #f)))
       ;; Zero-count no-op & uncontended fast acquire
       (test-equal #t (fiber-semaphore-acquire-timeout! sem 0 0 'to))
       (test-equal #t (fiber-semaphore-acquire-timeout! sem 0 2 'to))
       (test-equal 2 (fiber-semaphore-available-permits sem))
       ;; Zero-timeout miss when insufficient permits
       (test-equal 'to0 (fiber-semaphore-acquire-timeout! sem 0 3 'to0))
       ;; Head-of-line timeout cascade: A(need=3, 15ms timeout) parks with banked=2,
       ;; B(need=1, untimed) parks behind A; when A times out, cascade immediately wakes B!
       (let ((a-res 'unset)
             (b-got #f)
             (b-entered (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (set! a-res (fiber-semaphore-acquire-timeout! sem 0.015 3 'timed-out)))
             nu)
            ;; Wait until A has parked and raised wait-bit (available-permits -> 0)
            (let wait-a ()
              (if (fx> (fiber-semaphore-available-permits sem) 0)
                  (begin (fiber-yield) (wait-a))))
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! b-entered #t)
               (fiber-semaphore-acquire! sem 1)
               (set! b-got #t)
               (fiber-semaphore-release! sem 1))
             nu)
            (fiber-oneshot-recv! b-entered)))
         (test-equal 'timed-out a-res)
         (test-equal #t b-got)
         (test-equal 2 (fiber-semaphore-available-permits sem)))
       ;; Release our initial 2 held permits -> full 4 conserved
       (fiber-semaphore-release! sem 2)
       (test-equal 4 (fiber-semaphore-available-permits sem)))

     ;; Timed semaphore SMP race stress: 80 rounds racing tight timeout vs release!
     ;; Verifies exact permit conservation (zero leaked permits) every single round.
     (let ((sem-race-ok 0))
       (let rlp ((r 0))
         (if (fx< r 80)
             (let ((sem (make-fiber-semaphore 0))
                   (got 'unset))
               (with-nursery
                (lambda (nu)
                  (fiber-spawn
                   (lambda ()
                     (set! got (fiber-semaphore-acquire-timeout! sem 0.0004 2 'to))
                     (if (eq? got #t)
                         (fiber-semaphore-release! sem 2)))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (if (fx= (fxand r 1) 0) (fiber-yield))
                     (fiber-semaphore-release! sem 2))
                   nu)))
               (if (and (or (eq? got #t) (eq? got 'to))
                        (fx= (fiber-semaphore-available-permits sem) 2))
                   (set! sem-race-ok (fx+ sem-race-ok 1)))
               (rlp (fx+ r 1)))))
       (test-equal 80 sem-race-ok))

     ;; 15. Multi-worker sharded timer wheel concurrent sleep + cancel stress
     (let ((shard-done (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 12)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (fiber-sleep! 0.005)
                     (let ((os (make-fiber-oneshot)))
                       (fiber-oneshot-recv-timeout! os 0.003 'to))
                     (atomic-fxbox+/fetch! shard-done 1))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 12 (atomic-fxbox-ref shard-done)))

     ;; 16. Timed wait-bit fiber-mutex-lock-timeout!: validation, fast path, timeout +
     ;;     unlink preserving wait-bit for live follower, timely handoff, and 60-round race
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-mutex-lock-timeout! 'bad 0.1) #f)))
     (let ((m (make-fiber-mutex)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-mutex-lock-timeout! m -1) #f)))
       (test-equal #t (fiber-mutex-lock-timeout! m 0 'to))
       (test-equal 'to0 (fiber-mutex-lock-timeout! m 0 'to0))
       ;; While holder holds m: timed waiter A times out (unlinks), untimed follower B
       ;; stays queued and MUST receive ownership cleanly when holder unlocks!
       (let ((a-res 'unset)
             (b-got #f)
             (a-done (make-fiber-oneshot))
             (b-ready (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (set! a-res (fiber-mutex-lock-timeout! m 0.005 'to-a))
               (fiber-oneshot-send! a-done #t))
             nu)
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! b-ready #t)
               (fiber-mutex-lock! m)
               (set! b-got #t)
               (fiber-mutex-unlock! m))
             nu)
            (fiber-oneshot-recv! a-done)
            (fiber-oneshot-recv! b-ready)
            (fiber-yield)
            (fiber-mutex-unlock! m)))
         (test-equal 'to-a a-res)
         (test-equal #t b-got))
       ;; Timely unlock handoff to parked timed waiter
       (fiber-mutex-lock! m)
       (let ((got 'unset)
             (ready (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! ready #t)
               (set! got (fiber-mutex-lock-timeout! m 2.0 'to-never))
               (if (eq? got #t) (fiber-mutex-unlock! m)))
             nu)
            (fiber-oneshot-recv! ready)
            (fiber-yield)
            (fiber-mutex-unlock! m)))
         (test-equal #t got))
       ;; Mutex is cleanly unlocked afterwards
       (test-equal #t (fiber-mutex-try-lock! m))
       (fiber-mutex-unlock! m))

     ;; 60-round tight contention race: unlock vs short timed lock + live follower
     ;; Verifies strict mutual exclusion (active <= 1) and zero leaked ownership!
     (let ((mtx-race-ok 0))
       (let rlp ((r 0))
         (if (fx< r 60)
             (let ((m (make-fiber-mutex))
                   (active (make-atomic-fxbox 0))
                   (violated (make-atomic-fxbox 0))
                   (b-got (make-atomic-fxbox 0)))
               (fiber-mutex-lock! m)
               (with-nursery
                (lambda (nu)
                  (fiber-spawn
                   (lambda ()
                     (if (eq? (fiber-mutex-lock-timeout! m 0.0004 'to) #t)
                         (begin
                           (if (not (fx= (atomic-fxbox+/fetch! active 1) 0))
                               (atomic-fxbox+/fetch! violated 1))
                           (atomic-fxbox-/fetch! active 1)
                           (fiber-mutex-unlock! m))))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (fiber-mutex-lock! m)
                     (if (not (fx= (atomic-fxbox+/fetch! active 1) 0))
                         (atomic-fxbox+/fetch! violated 1))
                     (atomic-fxbox-/fetch! active 1)
                     (atomic-fxbox-set! b-got 1)
                     (fiber-mutex-unlock! m))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (if (fx= (fxand r 1) 0) (fiber-yield))
                     (fiber-mutex-unlock! m))
                   nu)))
               (if (and (fx= (atomic-fxbox-ref violated) 0)
                        (fx= (atomic-fxbox-ref b-got) 1)
                        (fiber-mutex-try-lock! m))
                   (begin
                     (fiber-mutex-unlock! m)
                     (set! mtx-race-ok (fx+ mtx-race-ok 1))))
               (rlp (fx+ r 1)))))
       (test-equal 60 mtx-race-ok))

     ;; 17. Direct zero-channel timed fiber-latch-wait-timeout!: validation, already-zero,
     ;;     sequential stale-waiter cleanup, timely wake, and 6-waiter mixed broadcast
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-latch-wait-timeout! 'bad 0.1) #f)))
     (let ((l0 (make-fiber-latch 0)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-latch-wait-timeout! l0 -1) #f)))
       (test-equal #t (fiber-latch-wait-timeout! l0 0 'to)))
     (let ((lt (make-fiber-latch 2)))
       (test-equal 'to0 (fiber-latch-wait-timeout! lt 0 'to0))
       (test-equal 'to1 (fiber-latch-wait-timeout! lt 0.002 'to1))
       (test-equal 'to2 (fiber-latch-wait-timeout! lt 0.002 'to2))
       (let ((woken (make-atomic-fxbox 0))
             (ready (make-atomic-fxbox 0)))
         (with-nursery
          (lambda (nu)
            (let lp ((i 0))
              (if (fx< i 6)
                  (begin
                    (fiber-spawn
                     (lambda ()
                       (atomic-fxbox+/fetch! ready 1)
                       (if (fx= (fxand i 1) 0)
                           (if (eq? (fiber-latch-wait-timeout! lt 2.0 'to-never) #t)
                               (atomic-fxbox+/fetch! woken 1))
                           (begin
                             (fiber-latch-wait! lt)
                             (atomic-fxbox+/fetch! woken 1))))
                     nu)
                    (lp (fx+ i 1)))))
            (let spin ()
              (if (fx< (atomic-fxbox-ref ready) 6)
                  (begin (fiber-yield) (spin))))
            (fiber-yield)
            (fiber-latch-count-down! lt 1)
            (fiber-latch-count-down! lt 1)))
         (test-equal 6 (atomic-fxbox-ref woken))))

     ;; 18. Timed writer-fair wait-bit RWLock: read-lock-timeout! & write-lock-timeout!
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-lock-timeout! 'bad 0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-lock-timeout! 'bad 0.1) #f)))
     (let ((rw (make-fiber-rwlock)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-lock-timeout! rw -1) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-lock-timeout! rw -1) #f)))
       ;; Fast paths & 0-timeout
       (test-equal #t (fiber-rwlock-write-lock-timeout! rw 0 'to))
       (test-equal 'to-r (fiber-rwlock-read-lock-timeout! rw 0 'to-r))
       (test-equal 'to-w (fiber-rwlock-write-lock-timeout! rw 0 'to-w))
       (fiber-rwlock-write-unlock! rw)
       (test-equal #t (fiber-rwlock-read-lock-timeout! rw 0 'to))
       (test-equal 'to-w (fiber-rwlock-write-lock-timeout! rw 0 'to-w))
       ;; Writer-timeout reader-cascade: R1 holds read lock, timed W1 queues,
       ;; R2 queues behind W1 -> W1 times out -> R2 MUST wake IMMEDIATELY while R1 STILL holds read lock!
       (let ((w1-res 'unset)
             (r2-entered (make-fiber-oneshot))
             (r1-release (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (set! w1-res (fiber-rwlock-write-lock-timeout! rw 0.005 'to-w1)))
             nu)
            (fiber-spawn
             (lambda ()
               ;; Deterministically wait until W1 has parked (writer-fairness makes try-read fail)
               (let wait-w1 ()
                 (if (fiber-rwlock-try-read-lock! rw)
                     (begin
                       (fiber-rwlock-read-unlock! rw)
                       (fiber-yield)
                       (wait-w1))))
               (fiber-rwlock-read-lock! rw)
               (fiber-oneshot-send! r2-entered #t)
               (fiber-oneshot-recv! r1-release)
               (fiber-rwlock-read-unlock! rw))
             nu)
            ;; Wait for R2 to acquire read lock BEFORE R1 unlocks!
            (test-equal #t (fiber-oneshot-recv-timeout! r2-entered 2.0 'deadlock))
            (fiber-oneshot-send! r1-release #t)
            (fiber-rwlock-read-unlock! rw)))
         (test-equal 'to-w1 w1-res))
       ;; Timely write & read handoffs
       (fiber-rwlock-write-lock! rw)
       (let ((r-got 'unset)
             (ready (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! ready #t)
               (set! r-got (fiber-rwlock-read-lock-timeout! rw 2.0 'to))
               (if (eq? r-got #t) (fiber-rwlock-read-unlock! rw)))
             nu)
            (fiber-oneshot-recv! ready)
            (fiber-yield)
            (fiber-rwlock-write-unlock! rw)))
         (test-equal #t r-got))
       (test-equal #t (fiber-rwlock-try-write-lock! rw))
       (fiber-rwlock-write-unlock! rw))

     ;; 60-round tight RWLock race: timed writers + readers + unlock verifying RW mutual exclusion
     (let ((rw-race-ok 0))
       (let rlp ((r 0))
         (if (fx< r 60)
             (let ((rw (make-fiber-rwlock))
                   (r-act (make-atomic-fxbox 0))
                   (w-act (make-atomic-fxbox 0))
                   (bad (make-atomic-fxbox 0)))
               (fiber-rwlock-read-lock! rw)
               (atomic-fxbox+/fetch! r-act 1)
               (with-nursery
                (lambda (nu)
                  (fiber-spawn
                   (lambda ()
                     (if (eq? (fiber-rwlock-write-lock-timeout! rw 0.0004 'to) #t)
                         (begin
                           (atomic-fxbox+/fetch! w-act 1)
                           (if (or (fx> (atomic-fxbox-ref r-act) 0)
                                   (fx> (atomic-fxbox-ref w-act) 1))
                               (atomic-fxbox+/fetch! bad 1))
                           (atomic-fxbox-/fetch! w-act 1)
                           (fiber-rwlock-write-unlock! rw))))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (if (eq? (fiber-rwlock-read-lock-timeout! rw 1.0 'to) #t)
                         (begin
                           (atomic-fxbox+/fetch! r-act 1)
                           (if (fx> (atomic-fxbox-ref w-act) 0)
                               (atomic-fxbox+/fetch! bad 1))
                           (atomic-fxbox-/fetch! r-act 1)
                           (fiber-rwlock-read-unlock! rw))
                         (atomic-fxbox+/fetch! bad 1)))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (if (fx= (fxand r 1) 0) (fiber-yield))
                     (atomic-fxbox-/fetch! r-act 1)
                     (fiber-rwlock-read-unlock! rw))
                   nu)))
               (if (and (fx= (atomic-fxbox-ref bad) 0)
                        (fiber-rwlock-try-write-lock! rw))
                   (begin
                     (fiber-rwlock-write-unlock! rw)
                     (set! rw-race-ok (fx+ rw-race-ok 1))))
               (rlp (fx+ r 1)))))
       (test-equal 60 rw-race-ok))

     ;; 19. Timed poison-free fiber-once-call-timeout!: validation, fast path,
     ;;     zero/short timeout during running init, timely wake on commit,
     ;;     poison-free rollback + takeover, and 60-round tight SMP race
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-once-call-timeout! 'bad (lambda () 1) 0.1) #f)))
     (let ((o0 (make-fiber-once)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-once-call-timeout! o0 'not-proc 0.1) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-once-call-timeout! o0 (lambda () 1) -1) #f)))
       ;; Uninit runs thunk directly even with 0 timeout; committed returns wait-free
       (test-equal 777 (fiber-once-call-timeout! o0 (lambda () 777) 0 'to))
       (test-equal 777 (fiber-once-call-timeout! o0 (lambda () (error "must not run")) 0 'to))
       (test-equal #t (fiber-once-done? o0)))

     ;; Timeout while initializer is running leaves once unpoisoned; later commit wakes remaining waiters
     (let ((o1 (make-fiber-once))
           (gate (make-fiber-oneshot))
           (in-init (make-fiber-oneshot))
           (init-res 'unset)
           (to-res 'unset)
           (late-res 'unset))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (set! init-res
                   (fiber-once-call!
                    o1
                    (lambda ()
                      (fiber-oneshot-send! in-init #t)
                      (fiber-oneshot-recv! gate)
                      'committed-ok))))
           nu)
          (fiber-oneshot-recv! in-init)
          ;; Zero-timeout & short-timeout while running return timeout-val
          (test-equal 'to0 (fiber-once-call-timeout! o1 (lambda () 'never) 0 'to0))
          (set! to-res (fiber-once-call-timeout! o1 (lambda () 'never) 0.005 'to-short))
          ;; Spawn a second timed waiter that waits generously until commit
          (let ((w-ready (make-fiber-oneshot)))
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! w-ready #t)
               (set! late-res (fiber-once-call-timeout! o1 (lambda () 'never) 2.0 'to-never)))
             nu)
            (fiber-oneshot-recv! w-ready)
            (fiber-yield)
            (fiber-oneshot-send! gate #t))))
       (test-equal 'to-short to-res)
       (test-equal 'committed-ok init-res)
       (test-equal 'committed-ok late-res))

     ;; Poison-free rollback wakes timed waiter to take over and succeed (even returning #f!)
     (let ((o2 (make-fiber-once))
           (in-init (make-fiber-oneshot))
           (fail-gate (make-fiber-oneshot))
           (w-ready (make-fiber-oneshot))
           (err-caught #f)
           (takeover-res 'unset))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (set! err-caught
                   (with-exception-catcher
                    (lambda (e) e)
                    (lambda ()
                      (fiber-once-call!
                       o2
                       (lambda ()
                         (fiber-oneshot-send! in-init #t)
                         (fiber-oneshot-recv! fail-gate)
                         (raise 'init-failed)))))))
           nu)
          (fiber-oneshot-recv! in-init)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! w-ready #t)
             (set! takeover-res (fiber-once-call-timeout! o2 (lambda () #f) 2.0 'to-never)))
           nu)
          (fiber-oneshot-recv! w-ready)
          (fiber-yield)
          (fiber-oneshot-send! fail-gate #t)))
       (test-equal 'init-failed err-caught)
       (test-equal #f takeover-res)
       (test-equal #t (fiber-once-done? o2))
       (test-equal #f (fiber-once-try-get o2 'missing)))

     ;; 60-round tight SMP race: slow/failing initializer + timed waiters + untimed waiter
     (let ((once-race-ok 0))
       (let rlp ((r 0))
         (if (fx< r 60)
             (let ((o (make-fiber-once))
                   (inits (make-atomic-fxbox 0))
                   (bad (make-atomic-fxbox 0))
                   (untimed-val 'unset))
               (with-nursery
                (lambda (nu)
                  ;; Initializer: even rounds succeed, odd rounds fail once
                  (fiber-spawn
                   (lambda ()
                     (with-exception-catcher
                      (lambda (_) #f)
                      (lambda ()
                        (fiber-once-call!
                         o
                         (lambda ()
                           (fiber-yield)
                           (if (fx= (fxand r 1) 1)
                               (raise 'odd-fail)
                               (begin
                                 (atomic-fxbox+/fetch! inits 1)
                                 (fx+ 1000 r))))))))
                   nu)
                  ;; 2 short timed waiters that may time out or win takeover on odd rounds
                  (let tlp ((j 0))
                    (if (fx< j 2)
                        (begin
                          (fiber-spawn
                           (lambda ()
                             (let ((v (fiber-once-call-timeout!
                                       o
                                       (lambda ()
                                         (atomic-fxbox+/fetch! inits 1)
                                         (fx+ 1000 r))
                                       0.0005
                                       'to)))
                               (if (not (or (eq? v 'to) (eqv? v (fx+ 1000 r))))
                                   (atomic-fxbox+/fetch! bad 1))))
                           nu)
                          (tlp (fx+ j 1)))))
                  ;; 1 untimed waiter guaranteed to observe or commit (1000 + r)
                  (fiber-spawn
                   (lambda ()
                     (set! untimed-val
                           (fiber-once-call!
                            o
                            (lambda ()
                              (atomic-fxbox+/fetch! inits 1)
                              (fx+ 1000 r)))))
                   nu)))
               (if (and (fx= (atomic-fxbox-ref bad) 0)
                        (fx= (atomic-fxbox-ref inits) 1)
                        (eqv? untimed-val (fx+ 1000 r))
                        (fiber-once-done? o))
                   (set! once-race-ok (fx+ once-race-ok 1)))
               (rlp (fx+ r 1)))))
       (test-equal 60 once-race-ok))

     ;; 20. Generation-safe timed reusable barrier (`fiber-barrier-wait-timeout!`),
     ;;     `fiber-barrier-parties`, `fiber-barrier-generation`, and wait-free capacity queries
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-barrier-parties 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-barrier-generation 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-barrier-wait-timeout! 'bad 0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-channel-capacity 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-capacity 'bad) #f)))
     (test-equal 0 (fiber-channel-capacity (make-fiber-channel 0)))
     (test-equal 16 (fiber-channel-capacity (make-fiber-channel 16)))
     (test-equal 8 (fiber-channel-capacity (make-fiber-spsc-channel 8)))
     (test-equal 7 (fiber-broadcast-capacity (make-fiber-broadcast 7)))

     ;; Single-party barrier completes immediately even at 0 timeout
     (let ((b1 (make-fiber-barrier 1)))
       (test-equal 1 (fiber-barrier-parties b1))
       (test-equal 0 (fiber-barrier-generation b1))
       (test-equal #t (fiber-barrier-wait-timeout! b1 0 'to))
       (test-equal 1 (fiber-barrier-generation b1))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-barrier-wait-timeout! b1 -1) #f))))

     ;; 3-party barrier: 0-timeout returns default 'timeout (unambiguous with #f follower),
     ;; 2 concurrent timed waiters time out cleanly & refund slots, then 3 live fibers complete gen 0->1
     (let ((b3 (make-fiber-barrier 3)))
       (test-equal 3 (fiber-barrier-parties b3))
       (test-equal 0 (fiber-barrier-generation b3))
       (test-equal 'timeout (fiber-barrier-wait-timeout! b3 0))
       (let ((r1 'unset) (r2 'unset))
         (with-nursery
          (lambda (nu)
            (fiber-spawn (lambda () (set! r1 (fiber-barrier-wait-timeout! b3 0.004 'to1))) nu)
            (fiber-spawn (lambda () (set! r2 (fiber-barrier-wait-timeout! b3 0.004 'to2))) nu)))
         (test-equal 'to1 r1)
         (test-equal 'to2 r2)
         ;; Generation MUST NOT have advanced!
         (test-equal 0 (fiber-barrier-generation b3)))
       ;; Now 2 timed + 1 untimed fiber complete gen 0 -> 1 cleanly (1 leader #t, 2 followers #f)
       (let ((leaders (make-atomic-fxbox 0))
             (followers (make-atomic-fxbox 0)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (let ((r (fiber-barrier-wait-timeout! b3 2.0 'to)))
                 (if (eq? r #t) (atomic-fxbox+/fetch! leaders 1))
                 (if (eq? r #f) (atomic-fxbox+/fetch! followers 1))))
             nu)
            (fiber-spawn
             (lambda ()
               (let ((r (fiber-barrier-wait-timeout! b3 2.0 'to)))
                 (if (eq? r #t) (atomic-fxbox+/fetch! leaders 1))
                 (if (eq? r #f) (atomic-fxbox+/fetch! followers 1))))
             nu)
            (fiber-spawn
             (lambda ()
               (let ((r (fiber-barrier-wait! b3)))
                 (if (eq? r #t) (atomic-fxbox+/fetch! leaders 1))
                 (if (eq? r #f) (atomic-fxbox+/fetch! followers 1))))
             nu)))
         (test-equal 1 (atomic-fxbox-ref leaders))
         (test-equal 2 (atomic-fxbox-ref followers))
         (test-equal 1 (fiber-barrier-generation b3))))

     ;; 60-round tight SMP barrier-timeout race (3-party barrier, 2 timed + 2 live arrivers):
     ;; Verifies exact participant conservation across every round (generation advances iff 3 live arrived!)
     (let ((bar-race-ok 0))
       (let rlp ((r 0))
         (if (fx< r 60)
             (let ((b (make-fiber-barrier 3))
                   (leaders (make-atomic-fxbox 0))
                   (followers (make-atomic-fxbox 0))
                   (timeouts (make-atomic-fxbox 0))
                   (bad (make-atomic-fxbox 0)))
               (with-nursery
                (lambda (nu)
                  ;; 2 short timed waiters
                  (let tlp ((j 0))
                    (if (fx< j 2)
                        (begin
                          (fiber-spawn
                           (lambda ()
                             (let ((res (fiber-barrier-wait-timeout! b 0.0004 'to)))
                               (cond
                                 ((eq? res #t) (atomic-fxbox+/fetch! leaders 1))
                                 ((eq? res #f) (atomic-fxbox+/fetch! followers 1))
                                 ((eq? res 'to) (atomic-fxbox+/fetch! timeouts 1))
                                 (else (atomic-fxbox+/fetch! bad 1)))))
                           nu)
                          (tlp (fx+ j 1)))))
                  ;; 1 generous timed waiter
                  (fiber-spawn
                   (lambda ()
                     (if (fx= (fxand r 1) 0) (fiber-yield))
                     (let ((res (fiber-barrier-wait-timeout! b 0.005 'to)))
                       (cond
                         ((eq? res #t) (atomic-fxbox+/fetch! leaders 1))
                         ((eq? res #f) (atomic-fxbox+/fetch! followers 1))
                         ((eq? res 'to) (atomic-fxbox+/fetch! timeouts 1))
                         (else (atomic-fxbox+/fetch! bad 1)))))
                   nu)))
               (let ((g (fiber-barrier-generation b))
                     (ld (atomic-fxbox-ref leaders))
                     (fl (atomic-fxbox-ref followers))
                     (to (atomic-fxbox-ref timeouts)))
                 (if (and (fx= (atomic-fxbox-ref bad) 0)
                          (fx= (fx+ ld (fx+ fl to)) 3)
                          (or (and (fx= g 1) (fx= ld 1) (fx= fl 2) (fx= to 0))
                              (and (fx= g 0) (fx= ld 0) (fx= fl 0) (fx= to 3))))
                     (begin
                       ;; Barrier MUST remain completely reusable for a clean subsequent generation!
                       (let ((ld2 (make-atomic-fxbox 0)))
                         (with-nursery
                          (lambda (nu)
                            (let lp ((k 0))
                              (if (fx< k 3)
                                  (begin
                                    (fiber-spawn
                                     (lambda ()
                                       (if (fiber-barrier-wait! b)
                                           (atomic-fxbox+/fetch! ld2 1)))
                                     nu)
                                    (lp (fx+ k 1)))))))
                         (if (and (fx= (atomic-fxbox-ref ld2) 1)
                                  (fx= (fiber-barrier-generation b) (fx+ g 1)))
                             (set! bar-race-ok (fx+ bar-race-ok 1)))))))
               (rlp (fx+ r 1)))))
       (test-equal 60 bar-race-ok)))
   workers: w))

;;;============================================================================
