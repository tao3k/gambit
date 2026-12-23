(include "#.scm")

(define (join-worker! label timeout t)
  (let ((res (thread-join! t timeout 'timeout)))
    (when (eq? res 'timeout)
      (error (string-append label ": worker timed out") t))
    res))

(define (run-barrier-workers! label n-threads timeout body #!optional (settle 0.0))
  (let ((gate (make-mutex label)))
    (mutex-lock! gate)
    (let ((ts
           (let spawn ((tid 0) (acc '()))
             (if (= tid n-threads)
                 acc
                 (spawn (+ tid 1)
                        (cons
                         (thread-start!
                          (make-thread
                           (lambda ()
                             (mutex-lock! gate)
                             (mutex-unlock! gate)
                             (body tid))))
                         acc))))))
      (when (> settle 0.0)
        (thread-sleep! settle))
      (mutex-unlock! gate)
      (for-each (lambda (t) (join-worker! label timeout t)) ts))))

;;; Multi-subsystem SMP concurrency soak stress test exercising:
;;;   - high-frequency cross-core thread-interrupt! (detached queue & INTR_OTHER re-arm)
;;;   - GC-keyed hash-table rehash + table-for-each cursors + multi-core wills
;;;   - concurrent mutex abandonment, thread-group churn, lazy mailboxes, promises, and pipes.

(define (run-interrupt-soak)
  (let* ((n-targets 4)
         (per-target 4000)
         (counts (make-vector n-targets 0))
         (wrong? (vector #f))
         (stop? (vector #f))
         (targets
          (list->vector
           (map (lambda (_)
                  (thread-start!
                   (make-thread
                    (lambda ()
                      (let spin ((k 0))
                        (if (not (##vector-ref-acquire stop? 0))
                            (begin
                              (if (= (modulo k 64) 0) (thread-yield!))
                              (spin (+ k 1)))))))))
                '(0 1 2 3))))
         (senders
          (map (lambda (tid)
                 (let ((t (vector-ref targets tid)))
                   (thread-start!
                    (make-thread
                     (lambda ()
                       (let loop ((n 0))
                         (if (< n per-target)
                             (begin
                               (thread-interrupt!
                                t
                                (lambda ()
                                  (if (not (eq? (current-thread) t))
                                      (##vector-cas! wrong? 0 #t #f))
                                  (vector-set! counts tid (+ (vector-ref counts tid) 1))))
                               (loop (+ n 1))))))))))
               '(0 1 2 3))))
    (for-each thread-join! senders)
    (let wait ((i 0))
      (if (< i n-targets)
          (let ((m (make-mutex)))
            (mutex-lock! m)
            (thread-interrupt! (vector-ref targets i) (lambda () (mutex-unlock! m)))
            (mutex-lock! m)
            (wait (+ i 1)))))
    (##vector-cas! stop? 0 #t #f)
    (let j ((i 0))
      (if (< i n-targets)
          (begin (thread-join! (vector-ref targets i)) (j (+ i 1)))))
    (test-assert (not (##vector-ref-acquire wrong? 0)))
    (let c ((i 0))
      (if (< i n-targets)
          (begin (test-equal per-target (vector-ref counts i)) (c (+ i 1)))))))

(define (run-mixed-runtime-soak)
  (let* ((tbl (make-table test: eq?))
         (keys
          (let mk ((i 0) (acc '()))
            (if (< i 120)
                (mk (+ i 1) (cons (cons 'k i) acc))
                acc)))
         (fin-m (make-mutex))
         (finalized 0)
         (will-total 200))
    (for-each (lambda (k) (table-set! tbl k (cdr k))) keys)
    (let* ((t1 (thread-start!
                (make-thread
                 (lambda ()
                   (let loop ((i 0))
                     (if (< i 40)
                         (begin
                           (let alloc ((j 0) (acc '()))
                             (if (< j 120)
                                 (alloc (+ j 1) (cons (make-vector 16 j) acc))
                                 acc))
                           (##gc)
                           (thread-yield!)
                           (loop (+ i 1)))))))))
           (t2 (thread-start!
                (make-thread
                 (lambda ()
                   (let loop ((i 0))
                     (if (< i 120)
                         (let ((cnt 0))
                           (table-for-each (lambda (k v) (set! cnt (+ cnt 1))) tbl)
                           (test-equal 120 cnt)
                           (thread-yield!)
                           (loop (+ i 1)))))))))
           (t3 (thread-start!
                (make-thread
                 (lambda ()
                   (let loop ((i 0))
                     (if (< i will-total)
                         (begin
                           (make-will (vector 'w i)
                                      (lambda (_)
                                        (mutex-lock! fin-m)
                                        (set! finalized (+ finalized 1))
                                        (mutex-unlock! fin-m)))
                           (loop (+ i 1)))))))))
           (t4 (thread-start!
                (make-thread
                 (lambda ()
                   (receive (in out) (open-u8vector-pipe '(buffering: #f))
                     (let* ((w (thread-start!
                                (make-thread
                                 (lambda ()
                                   (let loop ((i 0))
                                     (if (< i 2000)
                                         (begin
                                           (write-u8 (modulo i 251) out)
                                           (loop (+ i 1)))))
                                   (close-output-port out)))))
                            (ok
                             (let loop ((i 0) (good #t))
                               (let ((b (read-u8 in)))
                                 (if (eof-object? b)
                                     (and good (= i 2000))
                                     (loop (+ i 1) (and good (= b (modulo i 251)))))))))
                       (thread-join! w)
                       (close-input-port in)
                       (test-assert ok))))))))
      (for-each thread-join! (list t1 t2 t3 t4))
      (let gc-wait ((i 0))
        (let ((cur (begin (mutex-lock! fin-m)
                          (let ((v finalized)) (mutex-unlock! fin-m) v))))
          (if (and (< i 30) (< cur will-total))
              (begin (##gc) (thread-sleep! 0.01) (gc-wait (+ i 1))))))
      (test-equal will-total (begin (mutex-lock! fin-m)
                                    (let ((v finalized)) (mutex-unlock! fin-m) v))))))

(run-interrupt-soak)
(run-mixed-runtime-soak)

;; 3. Safe vector-inc! must validate fixnum tag atomically under concurrent writes
(define (run-checked-vector-inc-race)
  ;; 3a. Deterministic controlled checks: non-fixnum elements raise type-exception
  ;;     and remain strictly eq? intact (no tag corruption).
  (for-each
   (lambda (sentinel)
     (let ((v (vector sentinel))
           (raised #f))
       (with-exception-catcher
        (lambda (e)
          (if (type-exception? e)
              (set! raised #t)
              (raise e)))
        (lambda () (vector-inc! v 0 1)))
       (test-assert raised)
       (test-assert (eq? (vector-ref v 0) sentinel))))
   (list 'not-a-fixnum "str" #f (cons 1 2)))

  ;; 3b. Concurrent flipper + checked vector-inc! race: verify both fixnum increments
  ;;     and type exceptions execute safely without ever corrupting non-fixnum slots.
  (let* ((v (vector 0))
         (done (vector #f))
         (bad-caught 0)
         (ok-count 0)
         (flipper
          (thread-start!
           (make-thread
            (lambda ()
              (let loop ((i 0))
                (if (not (##vector-ref-acquire done 0))
                    (begin
                      (let ((cur (##vector-ref-acquire v 0)))
                        (##vector-cas! v 0 (if (even? i) 0 'non-fixnum) cur))
                      (loop (+ i 1))))))))))
    (let loop ((i 0))
      (if (< i 3000)
          (begin
            (with-exception-catcher
             (lambda (e)
               (if (type-exception? e)
                   (set! bad-caught (+ bad-caught 1))
                   (raise e)))
             (lambda ()
               (declare (standard-bindings) (safe))
               (let ((prev (vector-inc! v 0 1)))
                 (test-assert (fixnum? prev))
                 (set! ok-count (+ ok-count 1)))))
            (loop (+ i 1)))))
    (##vector-cas! done 0 #t #f)
    (thread-join! flipper)
    (test-equal 3000 (+ ok-count bad-caught))
    (let ((final (##vector-ref-acquire v 0)))
      (test-assert (or (fixnum? final) (eq? final 'non-fixnum))))))

(run-checked-vector-inc-race)

;; 4. Concurrent forcing of root returning independent child promises a vs b
;;    must never cross-contaminate a or b, must agree on root, and must preserve
;;    O(1) tail space across deep delay-force chains.
(define (run-multi-child-promise-race)
  (let* ((main (current-thread))
         (t1 #f)
         (gate (make-mutex))
         (a-entered #f)
         (a (delay (begin
                     (if (not a-entered)
                         (begin (set! a-entered #t) (thread-send main 'in-a)))
                     (mutex-lock! gate)
                     (mutex-unlock! gate)
                     'a)))
         (b (delay 'b))
         (root
          (delay-force
           (begin
             (thread-send main 'in-root)
             (thread-receive)
             (if (eq? (current-thread) t1) a b))))
         (racer (lambda () (force root))))
    (mutex-lock! gate)
    (set! t1 (thread-start! (make-thread racer)))
    (test-equal 'in-root (thread-receive))
    (let ((t2 (thread-start! (make-thread racer))))
      (test-equal 'in-root (thread-receive))
      (thread-send t1 'go)
      (test-equal 'in-a (thread-receive))
      (thread-send t2 'go)
      (thread-sleep! 0.02)
      (mutex-unlock! gate)
      (let ((r1 (thread-join! t1 5.0 'timeout))
            (r2 (thread-join! t2 5.0 'timeout)))
        (test-equal r1 r2)
        (test-equal r1 (force root))
        (test-equal 'a (force a))
        (test-equal 'b (force b)))))

  ;; Deep delay-force tail chain (O(1) space check)
  (letrec ((chain (lambda (n)
                    (delay-force (if (= n 0) 'tail-ok (chain (- n 1)))))))
    (test-equal 'tail-ok (force (chain 50000)))))

(run-multi-child-promise-race)

;;;---------------------------------------------------------------------------
;;; 6. Concurrent will-execute! exact-once claim, final-will registry CAS
;;;    compaction, and deferred user-interrupt CAS delivery under SMP.

(define (run-will-execute-and-user-intr-race)
  ;; 8 threads racing on will-execute! across 600 shared wills:
  ;; every will action must run strictly once with its intact testator.
  (let* ((n 600)
         (counts (make-vector n 0))
         (bad-testators (vector 0))
         (wills (make-vector n #f))
         (gate (make-mutex 'will-gate)))
    (let init ((i 0))
      (when (< i n)
        (let ((tag (cons 'testator i)))
          (vector-set!
           wills i
           (make-will
            tag
            (lambda (t)
              (if (and (pair? t) (eq? (car t) 'testator) (= (cdr t) i))
                  (##vector-inc! counts i 1)
                  (##vector-inc! bad-testators 0 1))))))
        (init (+ i 1))))
    (run-barrier-workers!
     "will-execute" 8 10.0
     (lambda (tid)
       (let loop ((i 0))
         (when (< i n)
           (will-execute! (vector-ref wills i))
           (loop (+ i 1)))))
     0.01)
    (test-equal 0 (vector-ref bad-testators 0))
    (let verify ((i 0))
      (when (< i n)
        (test-equal 1 (vector-ref counts i))
        (test-equal #f (will-testator (vector-ref wills i)))
        (verify (+ i 1)))))

  ;; Final-will registry CAS compaction keeps all live wills continuously visible.
  ;; Hold strong references to live-testators across GC so they are not collected.
  (let* ((live-testators
          (let mk ((i 0) (acc '()))
            (if (= i 16) acc (mk (+ i 1) (cons (cons 'live i) acc)))))
         (live-wills
          (map (lambda (obj) (##make-final-will obj (lambda (t) t))) live-testators))
         (dead-wills
          (let mk ((i 0) (acc '()))
            (if (= i 16)
                acc
                (let ((w (##make-final-will (cons 'dead i) (lambda (t) t))))
                  (will-execute! w)
                  (mk (+ i 1) (cons w acc)))))))
    (##gc)
    (##gc-final-will-registry!)
    (let ((reg (##final-will-registry-load)))
      (for-each (lambda (w) (test-assert (and (memq w reg) #t))) live-wills)
      (for-each (lambda (w) (test-equal #f (memq w reg))) dead-wills))
    (test-equal 16 (length live-testators))
    (for-each will-execute! live-wills)
    (##gc-final-will-registry!))

  ;; Concurrent defer-user-interrupts vs current-user-interrupt-handler swap:
  ;; never loses a pending interrupt and never double-delivers a single deferral.
  (let ((saved (current-user-interrupt-handler))
        (fired (vector 0)))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (let loop ((round 0))
          (when (< round 200)
            (current-user-interrupt-handler defer-user-interrupts)
            (let ((h (lambda () (##vector-inc! fired 0 1))))
              (run-barrier-workers!
               "defer-user-interrupts" 2 5.0
               (lambda (tid)
                 (if (= tid 0)
                     (defer-user-interrupts)
                     (current-user-interrupt-handler h))))
              (current-user-interrupt-handler h))
            (loop (+ round 1))))
        (test-equal 200 (vector-ref fired 0)))
      (lambda ()
        (current-user-interrupt-handler saved)))))

(run-will-execute-and-user-intr-race)

;; 7. Concurrent bignum division (##reciprocal-cache-box), exception/foreign
;;    handler-table registration + lookup, and OS database lookups (user-info,
;;    user-name, group-info, service-info, protocol-info, host-info).
(define (run-cache-handler-and-os-db-stress)
  ;; 7a. Heavy parallel large-bignum division stressing ##reciprocal-cache-box
  ;;     across 8 threads + concurrent GC pressure (forces eq? gcht rehash).
  (let* ((n-threads 8)
         (divisors
          (let mk ((k 0) (acc '()))
            (if (= k 12)
                (list->vector acc)
                (mk (+ k 1)
                    (cons (+ (expt 3 (+ 900 (* k 37))) (+ 101 (* k 17))) acc)))))
         (errors (vector 0)))
    (run-barrier-workers!
     "reciprocal-cache" n-threads 15.0
     (lambda (tid)
       (let loop ((i 0))
         (when (< i 30)
           (let* ((v (vector-ref divisors (modulo (+ tid i) 12)))
                  (q-exp (+ (expt 5 (+ 400 (* 19 (modulo i 7)))) tid i))
                  (r-exp (modulo (+ (* tid 1009) (* i 37)) v))
                  (u (+ (* q-exp v) r-exp))
                  (q (quotient u v))
                  (r (remainder u v)))
             (unless (and (= q q-exp) (= r r-exp))
               (##vector-inc! errors 0 1)))
           (when (= (modulo i 10) 0)
             (##gc))
           (loop (+ i 1))))))
    (test-equal 0 (vector-ref errors 0))
    ;; Verify cache table was never leaked out of ##reciprocal-cache-box
    (test-assert (and (vector-ref ##reciprocal-cache-box 0) #t)))

  ;; 7b. Concurrent structure-display-exception-handler & foreign-write-handler
  ;;     registration + lookup + readtable-copy under SMP.
  (let* ((n-threads 6)
         (rt (##readtable-copy (current-readtable)))
         (errors (vector 0)))
    (run-barrier-workers!
     "handler-table" n-threads 10.0
     (lambda (tid)
       (let ((id (string->uninterned-symbol "exc-hdl-id"))
             (tag (string->uninterned-symbol "for-wr-tag")))
         (let loop ((i 0))
           (when (< i 60)
             (let ((fn (lambda (a b) i)))
               (##structure-display-exception-handler-register! id fn)
               (unless (eq? (##structure-display-exception-handler-ref id) fn)
                 (##vector-inc! errors 0 1))
               (##readtable-foreign-write-handler-register! rt tag fn)
               (let ((cp (##readtable-copy rt)))
                 (unless (##readtable? cp)
                   (##vector-inc! errors 0 1)))
               (##structure-display-exception-handler-register! id #f)
               (##readtable-foreign-write-handler-register! rt tag #f))
             (loop (+ i 1)))))))
    (test-equal 0 (vector-ref errors 0)))

  ;; 7c. Concurrent OS database lookups (user-info, user-name, group-info,
  ;;     service-info, protocol-info, host-info) stressing per-family leaf mutexes.
  (let* ((uname (with-exception-catcher (lambda (e) #f) (lambda () (user-name))))
         (uinfo (and (string? uname)
                     (with-exception-catcher (lambda (e) #f) (lambda () (user-info uname)))))
         ;; Windows NetUser API supports string lookup only (fixnum UID returns UNIMPL_ERR).
         (uinfo-uid (and uinfo
                         (with-exception-catcher (lambda (e) #f)
                           (lambda () (user-info (user-info-uid uinfo))))))
         (ginfo (and uinfo-uid
                     (with-exception-catcher (lambda (e) #f)
                       (lambda () (group-info (user-info-gid uinfo-uid))))))
         (pinfo (with-exception-catcher (lambda (e) #f) (lambda () (protocol-info "tcp"))))
         (sinfo (with-exception-catcher (lambda (e) #f) (lambda () (service-info "http" "tcp"))))
         (hinfo (with-exception-catcher (lambda (e) #f) (lambda () (host-info "127.0.0.1"))))
         (gate (make-mutex 'osdb-gate))
         (errors (vector 0)))
    (mutex-lock! gate)
    (let ((threads
           (let spawn ((tid 0) (acc '()))
             (if (= tid 8)
                 acc
                 (spawn (+ tid 1)
                        (cons
                         (thread-start!
                          (make-thread
                           (lambda ()
                             (mutex-lock! gate)
                             (mutex-unlock! gate)
                             (let loop ((i 0))
                               (when (< i 40)
                                 (when uname
                                   (unless (equal? (user-name) uname)
                                     (##vector-inc! errors 0 1)))
                                 (when uinfo
                                   (let ((u (user-info uname)))
                                     (unless (and (equal? (user-info-name u) (user-info-name uinfo))
                                                  (equal? (user-info-home u) (user-info-home uinfo)))
                                       (##vector-inc! errors 0 1))))
                                 (when uinfo-uid
                                   (let ((u (user-info (user-info-uid uinfo-uid))))
                                     (unless (and (equal? (user-info-name u) (user-info-name uinfo-uid))
                                                  (equal? (user-info-home u) (user-info-home uinfo-uid)))
                                       (##vector-inc! errors 0 1))))
                                 (when ginfo
                                   (let ((g (group-info (group-info-gid ginfo))))
                                     (unless (equal? (group-info-name g) (group-info-name ginfo))
                                       (##vector-inc! errors 0 1))))
                                 (when pinfo
                                   (let ((p (protocol-info "tcp")))
                                     (unless (and (equal? (protocol-info-name p) (protocol-info-name pinfo))
                                                  (= (protocol-info-number p) (protocol-info-number pinfo)))
                                       (##vector-inc! errors 0 1))))
                                 (when sinfo
                                   (let ((s (service-info "http" "tcp")))
                                     (unless (and (equal? (service-info-name s) (service-info-name sinfo))
                                                  (= (service-info-port-number s) (service-info-port-number sinfo)))
                                       (##vector-inc! errors 0 1))))
                                 (when hinfo
                                   (let ((h (host-info "127.0.0.1")))
                                     (unless (equal? (host-info-addresses h) (host-info-addresses hinfo))
                                       (##vector-inc! errors 0 1))))
                                 (loop (+ i 1)))))))
                         acc))))))
      (let* ((gc-stop (vector #f))
             (gc-threads
              (let spawn-gc ((k 0) (acc '()))
                (if (= k 2)
                    acc
                    (spawn-gc (+ k 1)
                              (cons
                               (thread-start!
                                (make-thread
                                 (lambda ()
                                   (mutex-lock! gate)
                                   (mutex-unlock! gate)
                                   (let gloop ((n 0))
                                     (unless (or (##vector-ref-acquire gc-stop 0) (>= n 40))
                                       (make-u8vector 65536 0)
                                       (##gc)
                                       (thread-yield!)
                                       (gloop (+ n 1)))))))
                               acc))))))
        (mutex-unlock! gate)
        (for-each
         (lambda (t)
           (when (eq? (thread-join! t 15.0 'timeout) 'timeout)
             (##vector-inc! errors 0 1)))
         threads)
        (##vector-cas! gc-stop 0 #t #f)
        (for-each
         (lambda (t)
           (when (eq? (thread-join! t 15.0 'timeout) 'timeout)
             (##vector-inc! errors 0 1)))
         gc-threads)
        (test-equal 0 (vector-ref errors 0)))))

  ;; 7d. Concurrent path-normalize + current-directory (cwd_mut serialization)
  ;;     and concurrent heartbeat-interval get/set (heartbeat_mut serialization).
  (let* ((orig-dir (current-directory))
         (parent-dir (path-normalize ".." #f orig-dir))
         (hb-buf (f64vector 0.0))
         (orig-hb (begin (##get-heartbeat-interval! hb-buf 0) (f64vector-ref hb-buf 0)))
         (errors (vector 0)))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (run-barrier-workers!
         "cwd-heartbeat" 8 15.0
         (lambda (tid)
           (parameterize ((current-directory orig-dir))
             (let ((local-hb (f64vector 0.0)))
               (let loop ((i 0))
                 (when (< i 30)
                   (let ((n (path-normalize "." #f parent-dir)))
                     (unless (equal? n parent-dir)
                       (##vector-inc! errors 0 1)))
                   (when (= (modulo tid 2) 0)
                     (current-directory (if (= (modulo i 2) 0) parent-dir orig-dir)))
                   (##set-heartbeat-interval! (if (= (modulo tid 2) 0) 0.002 0.005))
                   (##get-heartbeat-interval! local-hb 0)
                   (let ((hb (f64vector-ref local-hb 0)))
                     (unless (and (flonum? hb) (##fl>= hb 0.0))
                       (##vector-inc! errors 0 1)))
                   (loop (+ i 1))))))))
        (test-equal 0 (vector-ref errors 0)))
      (lambda ()
        (current-directory orig-dir)
        (##set-heartbeat-interval! orig-hb))))

  ;; 7e. Concurrent TTY mode reset stressing mode_save_stack_mut serialization
  ;;     and async-signal-safe SIGWINCH/SIGCONT epoch handling across 8 cores.
  (let ((errors (vector 0)))
    (run-barrier-workers!
     "tty-reset" 8 10.0
     (lambda (tid)
       (let loop ((i 0))
         (when (< i 40)
           (with-exception-catcher
            (lambda (e) (##vector-inc! errors 0 1))
            (lambda () (##os-device-tty-mode-reset)))
           (loop (+ i 1))))))
    (test-equal 0 (vector-ref errors 0)))

  ;; 7f. Rapid thread-join!/yield! context-switch chain (> 20,000 consecutive
  ;;     ___THREAD_SAVE break frames, exceeding one 65536-word stack msection)
  ;;     verifying ##thread-resume-execution! polls stack_limit before smashing
  ;;     stack_msection->next.
  (let* ((n-waves 200)
         (fanout 120)
         (done (vector 0)))
    (let wave ((w 0))
      (when (< w n-waves)
        (let ((ts
               (let spawn ((i 0) (acc '()))
                 (if (= i fanout)
                     acc
                     (spawn (+ i 1)
                            (cons (thread-start!
                                   (make-thread
                                    (lambda ()
                                      (thread-yield!)
                                      (##vector-inc! done 0 1))))
                                  acc))))))
          (for-each thread-join! ts))
        (wave (+ w 1))))
    (test-equal (* n-waves fanout) (vector-ref done 0)))

  ;; 7g. Concurrent shared device-condvar ##wait-for-io! vs
  ;;     ##device-condvar-broadcast-no-reschedule! across 8 SMP cores on a
  ;;     shared loopback TCP socket (stresses condvar -> processor btq-deq
  ;;     detach/re-attach without torn links or lost I/O wakeups).
  (let* ((srv (open-tcp-server (list port-number: 0 local-address: "127.0.0.1" reuse-address: #t)))
         (port-num (socket-info-port-number (tcp-server-socket-info srv)))
         (cli #f)
         (srv-conn #f)
         (total-bytes 2000)
         (read-count (vector 0))
         (errors (vector 0)))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (let ((accepter (thread-start! (make-thread (lambda () (read srv))))))
          (set! cli (open-tcp-client (list server-address: "127.0.0.1" port-number: port-num)))
          (set! srv-conn (thread-join! accepter 5.0 #f)))
        (test-assert (port? srv-conn))
        (let* ((n-readers 6)
               (readers
                (let spawn ((i 0) (acc '()))
                  (if (= i n-readers)
                      acc
                      (spawn (+ i 1)
                             (cons
                              (thread-start!
                               (make-thread
                                (lambda ()
                                  (let loop ()
                                    (let ((b (read-u8 cli)))
                                      (unless (eof-object? b)
                                        (##vector-inc! read-count 0 1)
                                        (loop)))))))
                              acc)))))
               (writer
                (thread-start!
                 (make-thread
                  (lambda ()
                    (let loop ((i 0))
                      (when (< i total-bytes)
                        (write-u8 (bitwise-and i 255) srv-conn)
                        (when (= (modulo i 5) 0)
                          (force-output srv-conn)
                          (thread-yield!))
                        (loop (+ i 1))))
                    (force-output srv-conn)
                    (close-port srv-conn)
                    (set! srv-conn #f))))))
          (join-worker! "tcp-writer" 15.0 writer)
          (for-each
           (lambda (r)
             (join-worker! "tcp-reader" 15.0 r))
           readers)
          (test-equal 0 (vector-ref errors 0))
          (test-equal total-bytes (vector-ref read-count 0))))
      (lambda ()
        (when cli (close-port cli))
        (when srv-conn (close-port srv-conn))
        (close-port srv)))))

(run-cache-handler-and-os-db-stress)

;; 8. Tree-barrier synchronous operation stress (concurrent GC + parallel
;;    allocations hammering barrier_sync_op release-acquire publication).
(define (run-tree-barrier-sync-op-stress)
  (let* ((n-threads 8)
         (gate (make-mutex 'barrier-gate))
         (completed (vector 0))
         (errors (vector 0)))
    (mutex-lock! gate)
    (let ((threads
           (let spawn ((tid 0) (acc '()))
             (if (= tid n-threads)
                 acc
                 (spawn (+ tid 1)
                        (cons
                         (thread-start!
                          (make-thread
                           (lambda ()
                             (mutex-lock! gate)
                             (mutex-unlock! gate)
                             (let loop ((i 0))
                               (when (< i 40)
                                 (let ((v (make-u8vector 8192 (bitwise-and (+ tid i) 255))))
                                   (unless (= (u8vector-ref v 4096) (bitwise-and (+ tid i) 255))
                                     (##vector-inc! errors 0 1)))
                                 (when (= (modulo (+ i tid) 4) 0)
                                   (##gc))
                                 (loop (+ i 1))))
                             (##vector-inc! completed 0 1))))
                         acc))))))
      (mutex-unlock! gate)
      (for-each
       (lambda (t)
         (when (eq? (thread-join! t 15.0 'timeout) 'timeout)
           (##vector-inc! errors 0 1)))
       threads)
      (test-equal 0 (vector-ref errors 0))
      (test-equal n-threads (vector-ref completed 0)))))

(run-tree-barrier-sync-op-stress)

;; 9. Idle-processor queue (`vm.processor-deq`) integrity under cross-processor
;;    migration and wakeup bursts (`define-deq` self-reset `remove!` and
;;    `##wake-up-one-processor` atomic head pop).
(cond-expand
  (enable-smp
   (define (run-processor-deq-integrity-stress)
     (let ((nproc (##current-vm-processor-count)))
       (when (> nproc 1)
         (let* ((n-threads (* nproc 2))
                (errors (vector 0))
                (threads
                 (let spawn ((i 0) (acc '()))
                   (if (= i n-threads)
                       acc
                       (spawn (+ i 1)
                              (cons
                               (thread-start!
                                (make-thread
                                 (lambda ()
                                   (let loop ((k 0))
                                     (when (< k 200)
                                       (##thread-migrate-to! (modulo (+ i k) nproc))
                                       (when (= (modulo k 25) 0)
                                         (##wake-up-one-processor))
                                       (loop (+ k 1)))))))
                               acc))))))
           (for-each
            (lambda (t)
              (when (eq? (thread-join! t 15.0 'timeout) 'timeout)
                (##vector-inc! errors 0 1)))
            threads)
           ;; Verify every peer processor remains alive and observable in
           ;; `vm.processor-deq` (zero silently wiped/orphaned processors and
           ;; zero duplicate/corrupted ring entries), tolerating transient
           ;; 1000 Hz heartbeat wakeups on oversubscribed CI runners.
           (let* ((expected (- nproc 1))
                  (seen (make-vector nproc #f))
                  (seen-count
                   (lambda ()
                     (let loop ((i 0) (c 0))
                       (if (= i nproc)
                           c
                           (loop (+ i 1) (if (vector-ref seen i) (+ c 1) c)))))))
             (let wait-idle ((tries 0))
               (let* ((waiting (##waiting-processors))
                      (cnt (length waiting))
                      (cur-id (##current-processor-id))
                      (snap-seen (make-vector nproc #f)))
                 (test-assert (<= cnt expected))
                 (vector-set! seen cur-id #t)
                 (for-each
                  (lambda (p)
                    (let ((pid (processor-id p)))
                      (test-assert (not (vector-ref snap-seen pid)))
                      (vector-set! snap-seen pid #t)
                      (vector-set! seen pid #t)))
                  waiting)
                 (if (or (= cnt expected)
                         (= (seen-count) nproc)
                         (>= tries 60))
                     (begin
                       (test-equal 0 (vector-ref errors 0))
                       (test-assert (or (= cnt expected)
                                        (= (seen-count) nproc))))
                     (begin
                       (thread-sleep! 0.025)
                       (wait-idle (+ tries 1)))))))))))
   (run-processor-deq-integrity-stress))
  (else (void)))
