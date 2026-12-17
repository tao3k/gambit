;;; Unit test for SMP fork-heartbeat safety, bounded-space delay-force with
;;; retained intermediate promises and competing children, process-port zombie
;;; reaping, atomic will claim/testator visibility, and serialized exit cleanup.
;;; Runs under both C (SMP / single-threaded) and JS universal targets.

(include "#.scm")

(define (join-worker! label timeout t)
  (let ((res (thread-join! t timeout 'timeout)))
    (when (eq? res 'timeout)
      (error (string-append label ": worker timed out") t))
    res))

;; 1. Bounded-space delay-force with a retained intermediate promise AND
;;    competing threads evaluating independent child promises.
(define (run-delay-force-space-and-isolation-test)
  ;; Retained intermediate promise: forcing root absorbs children into root so
  ;; mid never retains an O(N) forwarding chain.
  (letrec ((chain (lambda (n)
                    (delay-force (if (= n 0) 42 (chain (- n 1)))))))
    (let* ((mid (chain 20000))
           (root (delay-force mid)))
      (test-equal 42 (force root))
      (test-equal 42 (force mid))))

  ;; Competing threads returning distinct child promises from the same root:
  ;; the losing caller must never overwrite or redirect the independent child.
  (let loop ((round 0))
    (when (< round 30)
      (let* ((k (vector 0))
             (c1 (delay 'alpha))
             (c2 (delay 'beta))
             (m (make-mutex 'df-iso))
             (cv (make-condition-variable 'df-iso-cv))
             (entered #f)
             (root (delay-force
                     (let ((n (##vector-inc! k 0 1)))
                       (if (= n 0)
                           (begin
                             (mutex-lock! m)
                             (set! entered #t)
                             (condition-variable-broadcast! cv)
                             (mutex-unlock! m)
                             (thread-yield!)
                             c1)
                           c2)))))
        (let ((t1 (thread-start! (make-thread (lambda () (force root)))))
              (t2 (thread-start!
                   (make-thread
                    (lambda ()
                      (mutex-lock! m)
                      (let wait ()
                        (unless entered
                          (mutex-unlock! m cv)
                          (mutex-lock! m)
                          (wait)))
                      (mutex-unlock! m)
                      (force root))))))
          (let ((r1 (join-worker! "delay-force-t1" 10.0 t1))
                (r2 (join-worker! "delay-force-t2" 10.0 t2)))
            (test-assert (and (eq? r1 r2)
                              (or (eq? r1 'alpha) (eq? r1 'beta))))
            (test-equal 'alpha (force c1))
            (test-equal 'beta (force c2)))))
      (loop (+ round 1)))))

;; 2. Atomic will claim, will-testator visibility, and final-will compaction.
(define (run-atomic-will-visibility-test)
  (let* ((n 64)
         (counts (make-vector n 0))
         (errors (vector 0))
         (wills (make-vector n #f)))
    (let init ((i 0))
      (when (< i n)
        (let ((tag (cons 'w i)))
          (vector-set!
           wills i
           (make-will
            tag
            (lambda (t)
              (if (and (pair? t) (eq? (car t) 'w) (= (cdr t) i))
                  (##vector-inc! counts i 1)
                  (##vector-inc! errors 0 1))))))
        (init (+ i 1))))
    (let ((gate (make-mutex 'will-vis-gate)))
      (mutex-lock! gate)
      (let ((workers
             (let spawn ((tid 0) (acc '()))
               (if (= tid 6)
                   acc
                   (spawn
                    (+ tid 1)
                    (cons
                     (thread-start!
                      (make-thread
                       (lambda ()
                         (mutex-lock! gate)
                         (mutex-unlock! gate)
                         (let loop ((i 0))
                           (when (< i n)
                             (let ((w (vector-ref wills i)))
                               (if (= (modulo tid 2) 0)
                                   (will-execute! w)
                                   (let ((t (will-testator w)))
                                     (unless (or (eq? t #f)
                                                 (and (pair? t)
                                                      (eq? (car t) 'w)
                                                      (= (cdr t) i)))
                                       (##vector-inc! errors 0 1)))))
                             (loop (+ i 1)))))))
                     acc))))))
        (mutex-unlock! gate)
        (for-each (lambda (t) (join-worker! "will-vis" 10.0 t)) workers)))
    (test-equal 0 (vector-ref errors 0))
    (let check ((i 0))
      (when (< i n)
        (test-equal 1 (vector-ref counts i))
        (test-equal #f (will-testator (vector-ref wills i)))
        (check (+ i 1))))))

;; 3. POSIX process tests: fork vs concurrent heartbeat interval changes,
;;    closed-but-retained process ports reaped without zombies, and
;;    concurrent/recursive exit cleanup serialization (via child gsi).
(define (posix-host?)
  (and (file-exists? "/bin/sh")
       (file-exists? "/bin/ps")
       (file-exists? "/bin/sleep")))

(define (run-fork-heartbeat-and-reap-test)
  (when (posix-host?)
    ;; 3a. Concurrent ##set-heartbeat-interval! while forking child processes:
    ;;     child resets heartbeat state lock-free without touching heartbeat_mut.
    (let* ((hb-buf (f64vector 0.0))
           (orig-hb (begin (##get-heartbeat-interval! hb-buf 0)
                           (f64vector-ref hb-buf 0)))
           (stop (vector #f))
           (true-path (if (file-exists? "/usr/bin/true") "/usr/bin/true" "/bin/true")))
      (dynamic-wind
        (lambda () #f)
        (lambda ()
          (let ((hb-worker
                 (thread-start!
                  (make-thread
                   (lambda ()
                     (let loop ((i 0))
                       (unless (##vector-ref-acquire stop 0)
                         (##set-heartbeat-interval! 0.01)
                         (when (= (modulo i 64) 0)
                           (if (= (##current-vm-processor-count) 1)
                               (thread-sleep! 0.001)
                               (thread-yield!)))
                         (loop (+ i 1)))))))))
            (let loop ((i 0))
              (when (< i 24)
                (let ((p (open-process (list path: true-path))))
                  (test-equal 0 (process-status p 10.0 'timeout))
                  (close-port p))
                (loop (+ i 1))))
            (##vector-cas! stop 0 #t #f)
            (join-worker! "fork-heartbeat" 10.0 hb-worker)))
        (lambda ()
          (##set-heartbeat-interval! orig-hb))))

    ;; 3b. Closed-but-retained process ports are proactively reaped by SIGCHLD
    ;;     sweep so exited children do not accumulate as zombies, while
    ;;     process-status still returns the cached exit code.
    (let ((ports
           (let spawn ((i 0) (acc '()))
             (if (= i 6)
                 acc
                 (let ((p (open-process (list path: "/bin/sleep"
                                              arguments: (list "0.05")))))
                   (close-port p)
                   (spawn (+ i 1) (cons p acc)))))))
      (thread-sleep! 0.35)
      (##gc)
      (thread-sleep! 0.05)
      (let* ((pid-list
              (let fmt ((xs (map process-pid ports)))
                (if (null? (cdr xs))
                    (number->string (car xs))
                    (string-append (number->string (car xs)) "," (fmt (cdr xs))))))
             (ps-p (open-process (list path: "/bin/ps"
                                       arguments: (list "-o" "stat=" "-p" pid-list))))
             (out (read-line ps-p #f)))
        (close-port ps-p)
        (when (string? out)
          (let scan ((i 0))
            (when (< i (string-length out))
              (test-assert (not (char=? (string-ref out i) #\Z)))
              (scan (+ i 1))))))
      (for-each
       (lambda (p)
         (test-equal 0 (process-status p 10.0 'timeout)))
       ports))))

(define (find-gsi-executable)
  (let ((exe (##os-executable-path)))
    (cond ((file-exists? "../gsi/gsi") "../gsi/gsi")
          ((file-exists? "../../gsi/gsi") "../../gsi/gsi")
          ((and (string? exe)
                (>= (string-length exe) 3)
                (string=? (substring exe (- (string-length exe) 3) (string-length exe)) "gsi")
                (file-exists? exe))
           exe)
          (else #f))))

(define (run-exit-cleanup-serialization-test)
  (when (posix-host?)
    (let ((exe (find-gsi-executable)))
      (when exe
        ;; Child program: thread-1 enters exit cleanup and sleeps inside JOB1;
        ;; main thread concurrently calls (exit 0) and must wait until JOB1 and
        ;; JOB2 both complete before exiting.
        (let* ((prog
                (string-append
                 "(define m (make-mutex))"
                 "(define cv (make-condition-variable))"
                 "(define started #f)"
                 "(##add-exit-job! (lambda () (println \"JOB2-DONE\")))"
                 "(##add-exit-job! (lambda ()"
                 "  (mutex-lock! m) (set! started #t)"
                 "  (condition-variable-broadcast! cv) (mutex-unlock! m)"
                 "  (thread-sleep! 0.05)"
                 "  (println \"JOB1-DONE\")))"
                 "(thread-start! (make-thread (lambda () (exit 0))))"
                 "(mutex-lock! m)"
                 "(let wait () (unless started (mutex-unlock! m cv) (mutex-lock! m) (wait)))"
                 "(mutex-unlock! m)"
                 "(exit 0)"))
               (p (open-process (list path: exe
                                      arguments: (list "-:p2" "-f" "-e" prog))))
               (out (read-line p #f))
               (st (process-status p 10.0 'timeout)))
          (close-port p)
          (test-equal 0 st)
          (test-assert (string? out))
          (let ((has-substr?
                 (lambda (hay needle)
                   (let ((hl (string-length hay))
                         (nl (string-length needle)))
                     (let loop ((i 0))
                       (cond ((> (+ i nl) hl) #f)
                             ((string=? (substring hay i (+ i nl)) needle) #t)
                             (else (loop (+ i 1)))))))))
            (test-assert (has-substr? out "JOB1-DONE"))
            (test-assert (has-substr? out "JOB2-DONE"))))

        ;; Recursive exit invoked by the cleanup owner itself must not deadlock.
        (let* ((prog-rec
                "(##add-exit-job! (lambda () (println \"REC-OK\") (force-output) (exit 0))) (exit 0)")
               (p (open-process (list path: exe
                                      arguments: (list "-:p2" "-f" "-e" prog-rec))))
               (out (read-line p #f))
               (st (process-status p 10.0 'timeout)))
          (close-port p)
          (test-equal 0 st)
          (test-assert (and (string? out)
                            (>= (string-length out) 6)
                            (string=? (substring out 0 6) "REC-OK"))))))))

;; 5. Concurrent foreign-release! + foreign-released? + process-signal/pid NULL guard:
;;    8 threads race to release the same real process-device foreign object while
;;    observers concurrently query foreign-released?, process-pid, and process-signal.
(define (run-concurrent-foreign-release-and-signal-test)
  (when (posix-host?)
    (let loop ((iter 0))
      (when (< iter 48)
        (let* ((p (open-process (list path: "/bin/echo" arguments: (list "ok"))))
               (dev (##port-device p)))
          (process-status p 10.0 'timeout)
          (close-port p)
          (let ((start-m (make-mutex))
                (start-cv (make-condition-variable))
                (go? #f))
            (let ((workers
                   (let mk ((i 0) (acc '()))
                     (if (= i 8)
                         acc
                         (mk (+ i 1)
                             (cons
                              (thread-start!
                               (make-thread
                                (lambda ()
                                  (mutex-lock! start-m)
                                  (let wait ()
                                    (unless go?
                                      (mutex-unlock! start-m start-cv)
                                      (mutex-lock! start-m)
                                      (wait)))
                                  (mutex-unlock! start-m)
                                  (if (= (modulo i 4) 3)
                                      (begin
                                        (foreign-released? dev)
                                        (##os-device-process-pid dev)
                                        (##os-device-process-signal dev 0)
                                        (##os-device-process-status dev))
                                      (foreign-release! dev))
                                  'ok)))
                              acc))))))
              (mutex-lock! start-m)
              (set! go? #t)
              (condition-variable-broadcast! start-cv)
              (mutex-unlock! start-m)
              (for-each (lambda (t) (test-equal 'ok (thread-join! t 10.0 'timeout)))
                        workers)
              (test-assert (foreign-released? dev))
              (test-equal 0 (##os-device-process-pid dev))
              (test-assert (< (##os-device-process-signal dev 0) 0))
              (test-assert (< (##os-device-process-status dev) 0)))))
        (loop (+ iter 1))))))

;; 6. Compiled delay-force shared-closure ABA regression:
;;    GSC can lift a closed top-level thunk shared across two distinct promises.
;;    Absorption must change the computation token so a stale racer cannot
;;    CAS-claim root and overwrite an independent child promise.
(define *aba-main* #f)
(define *aba-t1* #f)
(define *aba-gate* #f)
(define *aba-a* #f)
(define *aba-b* #f)
(define *aba-entered-a* #f)

(define (aba-shared)
  (if *aba-entered-a*
      (begin
        (thread-send *aba-main* 'in-a)
        (mutex-lock! *aba-gate*)
        (mutex-unlock! *aba-gate*)
        (delay 'a))
      (begin
        (thread-send *aba-main* 'in-root)
        (thread-receive)
        (if (eq? (current-thread) *aba-t1*)
            (begin (set! *aba-entered-a* #t) *aba-a*)
            *aba-b*))))

(define (aba-make)
  (delay-force (aba-shared)))

(define (run-delay-force-shared-closure-aba-test)
  (let iter ((round 0))
    (when (< round 8)
      (set! *aba-main* (current-thread))
      (set! *aba-t1* #f)
      (set! *aba-gate* (make-mutex))
      (mutex-lock! *aba-gate*)
      (set! *aba-b* (delay 'b))
      (set! *aba-entered-a* #f)
      (set! *aba-a* (aba-make))
      (let* ((root (aba-make))
             (racer (lambda () (force root))))
        (set! *aba-t1* (thread-start! (make-thread racer)))
        (test-equal 'in-root (thread-receive 5.0 'timeout))
        (let ((t2 (thread-start! (make-thread racer))))
          (test-equal 'in-root (thread-receive 5.0 'timeout))
          (thread-send *aba-t1* 'go)
          (test-equal 'in-a (thread-receive 5.0 'timeout))
          (thread-send t2 'go)
          (thread-receive 0.05 'did-not-enter-a)
          (mutex-unlock! *aba-gate*)
          (test-equal '(a a a a b)
                      (list (thread-join! *aba-t1* 5.0 'timeout)
                            (thread-join! t2 5.0 'timeout)
                            (force root)
                            (force *aba-a*)
                            (force *aba-b*)))))
      (iter (+ round 1)))))

;; 7. Priority-inversion exit-cleanup watchdog regression (-:p1):
;;    A higher-priority competing caller must block on the cleanup completion
;;    condition rather than spin-yielding ahead of a lower-priority owner.
(define (run-priority-exit-cleanup-watchdog-test)
  (when (posix-host?)
    (let ((exe (##os-executable-path)))
      (when (and (string? exe) (file-exists? exe))
        (let* ((prog
                (string-append
                 "(define main (current-thread))"
                 "(##add-exit-job! (lambda () (display \"job 2\") (newline) (force-output)))"
                 "(##add-exit-job! (lambda ()"
                 "  (display \"job 1 starts\") (newline) (force-output)"
                 "  (thread-send main 'starting)"
                 "  (thread-sleep! 0.05)"
                 "  (display \"job 1 ends\") (newline) (force-output)))"
                 "(thread-start! (make-thread (lambda () (exit 0))))"
                 "(thread-receive)"
                 "(thread-base-priority-set! (current-thread) 100)"
                 "(exit 0)"))
               (p (open-process (list path: exe
                                      arguments: (list "-:p1" "-f" "-e" prog))))
               (st (process-status p 5.0 'timeout)))
          (when (eq? st 'timeout)
            (##os-device-process-signal (##port-device p) 9)
            (process-status p 2.0 'timeout))
          (let ((out (read-line p #f)))
            (close-port p)
            (test-equal 0 st)
            (test-assert (string? out))
            (let ((has-substr?
                   (lambda (hay needle)
                     (let ((hl (string-length hay))
                           (nl (string-length needle)))
                       (let loop ((i 0))
                         (cond ((> (+ i nl) hl) #f)
                               ((string=? (substring hay i (+ i nl)) needle) #t)
                               (else (loop (+ i 1)))))))))
              (test-assert (has-substr? out "job 1 starts"))
              (test-assert (has-substr? out "job 1 ends"))
              (test-assert (has-substr? out "job 2")))))))))

;; 8. Ordinary open-process post-registration reap (no subsequent child exit):
;;    On Linux /proc/<pid>/stat verifies the child is not left in 'Z' state
;;    before process-status is polled; on all POSIX hosts verifies status==0
;;    promptly even under concurrent polling and heartbeat churn.
(define (run-open-process-post-reg-reap-test)
  (when (posix-host?)
    (let* ((true-bin (if (file-exists? "/bin/true") "/bin/true" "/usr/bin/true"))
           (has-proc? (file-exists? "/proc/self/stat"))
           (done (vector #f))
           (done-p (open-process (list path: true-bin))))
      (test-equal 0 (process-status done-p 5.0 'timeout))
      (let ((poller
             (thread-start!
              (make-thread
               (lambda ()
                 (let loop ()
                   (unless (##vector-ref-acquire done 0)
                     (process-status done-p 0 #f)
                     (thread-yield!)
                     (loop))))))))
        (let loop ((i 0))
          (when (< i 80)
            (let* ((p (open-process (list path: true-bin)))
                   (pid (process-pid p)))
              (when (and has-proc? (> pid 0))
                (thread-sleep! 0.01)
                (let ((stat-path (string-append "/proc/" (number->string pid) "/stat")))
                  (when (file-exists? stat-path)
                    (let* ((line (with-exception-catcher
                                   (lambda (e) #f)
                                   (lambda ()
                                     (call-with-input-file stat-path read-line))))
                           (is-zombie?
                            (and (string? line)
                                 (let lp ((k (- (string-length line) 1)))
                                   (cond ((< k 0) #f)
                                         ((char=? (string-ref line k) #\))
                                          (and (< (+ k 2) (string-length line))
                                               (char=? (string-ref line (+ k 2)) #\Z)))
                                         (else (lp (- k 1))))))))
                      (when is-zombie?
                        (thread-sleep! 0.25)
                        (let ((line2 (with-exception-catcher
                                       (lambda (e) #f)
                                       (lambda ()
                                         (call-with-input-file stat-path read-line)))))
                          (test-assert
                           (not (and (string? line2)
                                     (let lp ((k (- (string-length line2) 1)))
                                       (cond ((< k 0) #f)
                                             ((char=? (string-ref line2 k) #\))
                                              (and (< (+ k 2) (string-length line2))
                                                   (char=? (string-ref line2 (+ k 2)) #\Z)))
                                             (else (lp (- k 1))))))))))))))
              (test-equal 0 (process-status p 5.0 'timeout))
              (close-port p))
            (loop (+ i 1))))
        (##vector-cas! done 0 #t #f)
        (thread-join! poller 5.0 'timeout)
        (close-port done-p)))))

;; 9. Strict-priority -:p1 preemption watchdog for unified blocking lazy mutexes
;;    (serial-number tables, promise metadata merge, and handler tables).
(define (run-priority-blocking-sync-watchdog-test)
  (when (posix-host?)
    (let ((exe (##os-executable-path)))
      (when (and (string? exe) (file-exists? exe))
        (let* ((script
                (string-append
                 "(let ((done #f) (lo-count 0))"
                 "  (let ((lo (make-thread"
                 "             (lambda ()"
                 "               (let lp ((i 0))"
                 "                 (when (not done)"
                 "                   (set! lo-count (+ lo-count 1))"
                 "                   (object->serial-number (make-vector 32 i))"
                 "                   (letrec ((mk (lambda (n) (if (= n 0) (delay i) (delay-force (mk (- n 1)))))))"
                 "                     (force (mk 16)))"
                 "                   (lp (+ i 1))))))))"
                 "    (thread-base-priority-set! lo -1.0)"
                 "    (let ((hi (make-thread"
                 "               (lambda ()"
                 "                 (let lp ((i 0))"
                 "                   (when (< i 120)"
                 "                     (thread-sleep! 0.001)"
                 "                     (object->serial-number (cons i i))"
                 "                     (letrec ((mk (lambda (n) (if (= n 0) (delay i) (delay-force (mk (- n 1)))))))"
                 "                       (force (mk 8)))"
                 "                     (lp (+ i 1))))"
                 "                 (set! done #t)))))"
                 "      (thread-base-priority-set! hi 100.0)"
                 "      (thread-start! lo)"
                 "      (thread-start! hi)"
                 "      (thread-join! hi)"
                 "      (thread-join! lo)"
                 "      (display (if (> lo-count 0) \"OK\" \"ZERO\")))))"))
               (p (open-process (list path: exe
                                      arguments: (list "-:p1" "-f" "-e" script))))
               (st (process-status p 8.0 'timeout)))
          (when (eq? st 'timeout)
            (##os-device-process-signal (##port-device p) 9)
            (process-status p 2.0 'timeout))
          (let ((out (read-line p)))
            (close-port p)
            (test-equal 0 st)
            (test-equal "OK" out)))))))

(cond-expand
  ((or enable-smp (not js))
   (run-delay-force-space-and-isolation-test)
   (run-delay-force-shared-closure-aba-test)
   (run-atomic-will-visibility-test)
   (run-fork-heartbeat-and-reap-test)
   (run-exit-cleanup-serialization-test)
   (run-priority-exit-cleanup-watchdog-test)
   (run-concurrent-foreign-release-and-signal-test)
   (run-open-process-post-reg-reap-test)
   (run-priority-blocking-sync-watchdog-test))
  (else
   ;; JS universal target: verify bounded delay-force and will API semantics
   (run-delay-force-space-and-isolation-test)
   (run-delay-force-shared-closure-aba-test)
   (run-atomic-will-visibility-test)))
