(include "#.scm")

;; Systematic 4-Harness SMP Adversarial Matrix:
;;   Harness A: Strict-priority -:p1 watchdog across all blocking runtime primitives
;;   Harness B: Synchronous exception injection lock-leak detector across locked APIs
;;   Harness C: Compiled (block) closure-lifting ABA & atomic read/close-stage stress
;;   Harness D: OS-level FD-leak & concurrent TCP-server close-vs-select oracle

(declare (standard-bindings) (extended-bindings) (block))

(define (posix-host?)
  (let ((os (caddr (system-type))))
    (and (not (eq? os 'mingw32))
         (not (eq? os 'mingw64))
         (not (eq? os 'win32))
         (not (eq? os 'win64))
         (not (eq? os 'msys)))))

(define (count-open-fds)
  (cond
    ((file-exists? "/proc/self/fd")
     (length (directory-files "/proc/self/fd")))
    ((file-exists? "/dev/fd")
     (length (directory-files "/dev/fd")))
    (else #f)))

;; ============================================================================
;; Harness A: Strict-priority -:p1 preemption watchdog across ALL blocking sync
;;            primitives (serial-number, promises, handler tables, bignum cache,
;;            and module config). Any spin-wait or yield-spin livelocks here.
;; ============================================================================
(define (run-harness-a-strict-priority-matrix)
  (when (posix-host?)
    (let ((exe (##os-executable-path)))
      (when (and (string? exe) (file-exists? exe))
        (let* ((script
                (string-append
                 "(let ((done #f) (lo-iters 0)"
                 "      (rt (##readtable-copy (current-readtable)))"
                 "      (big-u (expt 3 700)) (big-v (+ (expt 3 320) 17)))"
                 "  (let ((lo (make-thread"
                 "             (lambda ()"
                 "               (let lp ((i 0))"
                 "                 (when (not done)"
                 "                   (set! lo-iters (+ lo-iters 1))"
                 "                   (object->serial-number (make-vector 16 i))"
                 "                   (letrec ((mk (lambda (n) (if (= n 0) (delay i) (delay-force (mk (- n 1)))))))"
                 "                     (force (mk 12)))"
                 "                   (let ((k (string->uninterned-symbol \"lo-k\")))"
                 "                     (##structure-display-exception-handler-register! k (lambda (a b) #f))"
                 "                     (##structure-display-exception-handler-register! k #f)"
                 "                     (##readtable-foreign-write-handler-register! rt k (lambda (a b) #f))"
                 "                     (##readtable-foreign-write-handler-register! rt k #f))"
                 "                   (quotient big-u big-v)"
                 "                   (lp (+ i 1))))))))"
                 "    (thread-base-priority-set! lo -1.0)"
                 "    (let ((hi (make-thread"
                 "               (lambda ()"
                 "                 (let lp ((i 0))"
                 "                   (when (< i 100)"
                 "                     (thread-sleep! 0.001)"
                 "                     (object->serial-number (cons i i))"
                 "                     (letrec ((mk (lambda (n) (if (= n 0) (delay i) (delay-force (mk (- n 1)))))))"
                 "                       (force (mk 6)))"
                 "                     (let ((k (string->uninterned-symbol \"hi-k\")))"
                 "                       (##structure-display-exception-handler-register! k (lambda (a b) #t))"
                 "                       (##structure-display-exception-handler-ref k)"
                 "                       (##structure-display-exception-handler-register! k #f)"
                 "                       (##readtable-foreign-write-handler-register! rt k (lambda (a b) #t))"
                 "                       (##readtable-foreign-write-handler-register! rt k #f))"
                 "                     (quotient big-u big-v)"
                 "                     (lp (+ i 1))))"
                 "                 (set! done #t)))))"
                 "      (thread-base-priority-set! hi 100.0)"
                 "      (thread-start! lo)"
                 "      (thread-start! hi)"
                 "      (thread-join! hi)"
                 "      (thread-join! lo)"
                 "      (display (if (> lo-iters 0) \"MATRIX-P1-OK\" \"ZERO\")))))"))
               (p (open-process (list path: exe
                                      arguments: (list "-:p1" "-f" "-e" script))))
               (st (process-status p 10.0 'timeout)))
          (when (eq? st 'timeout)
            (##os-device-process-signal (##port-device p) 9)
            (process-status p 2.0 'timeout))
          (let ((out (read-line p)))
            (close-port p)
            (test-equal 0 st)
            (test-equal "MATRIX-P1-OK" out)))))))

;; ============================================================================
;; Harness B: Systematic synchronous exception injection across locked APIs.
;;            Each API is hit with malformed inputs (NUL, non-BMP, bad types,
;;            closed ports), then a separate thread acquires the same subsystem
;;            under a strict 3s watchdog to prove ZERO lock leaks.
;; ============================================================================
(define (assert-peer-completes thunk)
  (let* ((t (thread-start! (make-thread thunk)))
         (res (thread-join! t 3.0 'timeout)))
    (test-assert (not (eq? res 'timeout)))
    res))

(define (run-harness-b-exception-lock-leak-matrix)
  ;; B1. Module search-order & whitelist mutexes (NUL + non-BMP + wrong types)
  (let ((bad-inputs (list (string #\a (integer->char 0) #\b)
                          (string (integer->char #x1F600))
                          12345
                          #f)))
    (for-each
     (lambda (bad)
       (with-exception-catcher (lambda (e) #f)
         (lambda () (module-search-order-add! bad)))
       (with-exception-catcher (lambda (e) #f)
         (lambda () (module-whitelist-add! bad))))
     bad-inputs)
    (assert-peer-completes
     (lambda ()
       (let ((sentinel "__smp_adv_probe_dir__"))
         (module-search-order-add! sentinel)
         (module-search-order-reset!)
         'ok))))

  ;; B2. Serial-number mutex (unbound serial number exception + concurrent acquire)
  (with-exception-catcher (lambda (e) #f)
    (lambda () (serial-number->object 999999999)))
  (with-exception-catcher (lambda (e) #f)
    (lambda () (serial-number->object -1)))
  (assert-peer-completes
   (lambda ()
     (let* ((obj (list 'adv-sn))
            (sn (object->serial-number obj)))
       (test-assert (eq? obj (serial-number->object sn)))
       'ok)))

  ;; B3. REPL trace/break mutex (non-procedure & invalid arguments)
  (with-exception-catcher (lambda (e) #f)
    (lambda () (trace 42)))
  (with-exception-catcher (lambda (e) #f)
    (lambda () (break "not-a-proc")))
  (assert-peer-completes
   (lambda ()
     (eval '(begin (define (smp-adv-trace-fn x) (+ x 1))
                   (trace smp-adv-trace-fn)
                   (untrace smp-adv-trace-fn)))
     'ok))

  ;; B4. TCP service mutex (invalid server registration exception + peer update)
  (with-exception-catcher (lambda (e) #f)
    (lambda () (tcp-service-register! -999 (lambda () #f))))
  (assert-peer-completes
   (lambda ()
     (with-exception-catcher (lambda (e) 'caught)
       (lambda () (tcp-service-unregister! -999)))
     'ok))

  ;; B5. Handler-table lazy mutexes (forced sync exception inside critical section)
  (let ((rt (##readtable-copy (current-readtable))))
    (with-exception-catcher (lambda (e) #f)
      (lambda () (##with-foreign-write-handler-lock (lambda () (error "injected-fw")))))
    (with-exception-catcher (lambda (e) #f)
      (lambda () (##with-structure-display-exception-handler-lock (lambda () (error "injected-sd")))))
    (assert-peer-completes
     (lambda ()
       (let ((tag (string->uninterned-symbol "adv-tag")))
         (##readtable-foreign-write-handler-register! rt tag (lambda (a b) #f))
         (##readtable-foreign-write-handler-register! rt tag #f)
         (##structure-display-exception-handler-register! tag (lambda (a b) #f))
         (##structure-display-exception-handler-register! tag #f)
         'ok)))))

;; ============================================================================
;; Harness C: Compiled (block) TCP-server concurrent close-port vs select +
;;            foreign-address acquire load + striped foreign borrow torture.
;; ============================================================================
(define (run-harness-c-tcp-close-and-foreign-borrow)
  (let ((errors (vector 0)))
    (let iter ((round 0))
      (when (< round 24)
        (let* ((srv (open-tcp-server (list port-number: 0 reuse-address: #t)))
               (true-path (and (posix-host?)
                               (cond ((file-exists? "/bin/true") "/bin/true")
                                     ((file-exists? "/usr/bin/true") "/usr/bin/true")
                                     (else #f))))
               (proc (and true-path (open-process (list path: true-path))))
               (dev (and proc (##port-device proc)))
               (start-m (make-mutex))
               (start-cv (make-condition-variable))
               (go? #f))
          (when proc (process-status proc 5.0 'timeout))
          (let ((workers
                 (let mk ((i 0) (acc '()))
                   (if (= i 6)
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
                                (with-exception-catcher
                                 (lambda (e) #f)
                                 (lambda ()
                                   (case (modulo i 3)
                                     ((0)
                                      ;; Non-blocking read/select probe racing close-port
                                      (input-port-timeout-set! srv 0.005 (lambda () #f))
                                      (read srv))
                                     ((1)
                                      ;; Concurrent close-port (exercises atomic read_stage CAS)
                                      (close-port srv)
                                      (when dev (foreign-release! dev)))
                                     (else
                                      ;; Concurrent foreign-released? + foreign-address acquire reads
                                      (when dev
                                        (foreign-released? dev)
                                        (let ((addr (##foreign-address dev)))
                                          (unless (and (integer? addr) (>= addr 0))
                                            (##vector-inc! errors 0 1)))))))))))
                            acc))))))
            (mutex-lock! start-m)
            (set! go? #t)
            (condition-variable-broadcast! start-cv)
            (mutex-unlock! start-m)
            (for-each (lambda (t) (test-assert (not (eq? (thread-join! t 5.0 'timeout) 'timeout))))
                      workers)
            (with-exception-catcher (lambda (e) #f) (lambda () (close-port srv)))
            (when proc (with-exception-catcher (lambda (e) #f) (lambda () (close-port proc))))))
        (iter (+ round 1))))
    (test-equal 0 (vector-ref errors 0))))

;; ============================================================================
;; Harness D: OS-level FD-leak oracle across concurrent pipes + TCP servers.
;; ============================================================================
(define (run-harness-d-fd-leak-oracle)
  (when (posix-host?)
    (##gc)
    (let ((fd-before (count-open-fds)))
      (when fd-before
        (let ((workers
               (let mk ((i 0) (acc '()))
                 (if (= i 4)
                     acc
                     (mk (+ i 1)
                         (cons
                          (thread-start!
                           (make-thread
                            (lambda ()
                              (let lp ((k 0))
                                (when (< k 25)
                                  (receive (r w) (open-u8vector-pipe)
                                    (write-u8 42 w)
                                    (force-output w)
                                    (read-u8 r)
                                    (close-port w)
                                    (close-port r))
                                  (let ((srv (open-tcp-server (list port-number: 0 reuse-address: #t))))
                                    (close-port srv))
                                  (lp (+ k 1)))))))
                          acc))))))
          (for-each (lambda (t) (test-assert (not (eq? (thread-join! t 10.0 'timeout) 'timeout))))
                    workers)
          (##gc)
          (let ((fd-after (count-open-fds)))
            (test-assert (and fd-after (<= fd-after (+ fd-before 4))))))))))

(cond-expand
  ((or enable-smp (not js))
   (run-harness-a-strict-priority-matrix)
   (run-harness-b-exception-lock-leak-matrix)
   (run-harness-c-tcp-close-and-foreign-borrow)
   (run-harness-d-fd-leak-oracle))
  (else
   (run-harness-b-exception-lock-leak-matrix)))
