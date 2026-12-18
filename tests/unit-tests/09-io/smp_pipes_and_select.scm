(include "#.scm")

;;; Concurrent pipe FIFO integrity (shared mutex across reader/writer endpoints)
;;; and concurrent select/close port safety under SMP.

;; 1. Concurrent u8vector pipe byte-order FIFO preservation
(define (test-concurrent-u8vector-pipe)
  (receive (in out) (open-u8vector-pipe '(buffering: #f))
    (let* ((n-chunks 200)
           (chunk-size 64)
           (total-bytes (* n-chunks chunk-size))
           (writer
            (thread-start!
             (make-thread
              (lambda ()
                (let loop ((c 0))
                  (if (< c n-chunks)
                      (let ((buf (make-u8vector chunk-size)))
                        (let fill ((i 0))
                          (if (< i chunk-size)
                              (begin
                                (u8vector-set! buf i (modulo (+ (* c chunk-size) i) 251))
                                (fill (+ i 1)))))
                        (write-subu8vector buf 0 chunk-size out)
                        (force-output out)
                        (loop (+ c 1)))))
                (close-output-port out)))))
           (reader
            (thread-start!
             (make-thread
              (lambda ()
                (let ((buf (make-u8vector chunk-size)))
                  (let loop ((pos 0) (ok #t))
                    (let ((n (read-subu8vector buf 0 chunk-size in)))
                      (if (= n 0)
                          (cons pos ok)
                          (let chk ((i 0) (cur-ok ok))
                            (if (< i n)
                                (chk (+ i 1)
                                     (and cur-ok
                                          (= (u8vector-ref buf i)
                                             (modulo (+ pos i) 251))))
                                (loop (+ pos n) cur-ok))))))))))))
      (thread-join! writer)
      (let ((res (thread-join! reader)))
        (close-input-port in)
        (test-equal total-bytes (car res))
        (test-assert (cdr res))))))

(test-concurrent-u8vector-pipe)

;; 2. Concurrent object/vector pipe FIFO preservation
(define (test-concurrent-vector-pipe)
  (receive (in out) (open-vector-pipe)
    (let* ((count 400)
           (writer
            (thread-start!
             (make-thread
              (lambda ()
                (let loop ((i 0))
                  (if (< i count)
                      (begin
                        (write i out)
                        (if (= (modulo i 16) 0) (force-output out))
                        (loop (+ i 1)))))
                (close-output-port out)))))
           (reader
            (thread-start!
             (make-thread
              (lambda ()
                (let loop ((expected 0) (ok #t))
                  (let ((v (read in)))
                    (if (eof-object? v)
                        (cons expected ok)
                        (loop (+ expected 1) (and ok (equal? v expected)))))))))))
      (thread-join! writer)
      (let ((res (thread-join! reader)))
        (close-input-port in)
        (test-equal count (car res))
        (test-assert (cdr res))))))

(test-concurrent-vector-pipe)

;; 3. Concurrent reader wait racing close-port on pipes (device refcount safety)
(define (test-concurrent-pipe-close-race rounds)
  (let loop ((r 0))
    (if (< r rounds)
        (receive (in out) (open-u8vector-pipe)
          (let* ((reader
                  (thread-start!
                   (make-thread
                    (lambda ()
                      (with-exception-catcher
                       (lambda (e)
                         (if (not (or (os-exception? e)
                                      (error-exception? e)))
                             (raise e)))
                       (lambda ()
                         (read-u8 in)))))))
                 (closer
                  (thread-start!
                   (make-thread
                    (lambda ()
                      (thread-yield!)
                      (close-output-port out)
                      (close-input-port in))))))
            (thread-join! closer)
            (thread-join! reader)
            (loop (+ r 1)))))))

(test-concurrent-pipe-close-race 30)

;; 4. Native OS TCP loopback socket select close-race: establish deterministically
;;    that reader has entered its waiting state on the native descriptor before
;;    closer calls close-port (no timing-only sleep assumption).
(define (test-concurrent-tcp-select-close-race rounds)
  (let ((srv (open-tcp-server (list port-number: 0 reuse-address: #t))))
    (let ((port (socket-info-port-number (tcp-server-socket-info srv))))
      (let loop ((r 0))
        (if (< r rounds)
            (let* ((client (open-tcp-client
                            (list server-address: "127.0.0.1"
                                  port-number: port)))
                   (peer (read srv))
                   (entered (make-mutex))
                   (reader
                    (begin
                      (mutex-lock! entered)
                      (thread-start!
                       (make-thread
                        (lambda ()
                          (with-exception-catcher
                           (lambda (e)
                             (if (not (or (os-exception? e)
                                          (error-exception? e)))
                                 (raise e))
                             'closed-exc)
                           (lambda ()
                             (mutex-unlock! entered)
                             (read-u8 peer)))))))))
              ;; Wait until reader is inside read-u8 and parked in waiting state
              (mutex-lock! entered)
              (mutex-unlock! entered)
              (let wait-blocked ((tries 0))
                (if (and (< tries 200)
                         (not (thread-state-waiting? (thread-state reader))))
                    (begin
                      (thread-yield!)
                      (if (= (modulo tries 20) 19) (thread-sleep! 0.001))
                      (wait-blocked (+ tries 1)))))
              (test-assert (thread-state-waiting? (thread-state reader)))
              (close-port peer)
              (close-port client)
              (test-assert (not (eq? (thread-join! reader 5.0 'timeout) 'timeout)))
              (loop (+ r 1)))))
      (close-port srv))))

(test-concurrent-tcp-select-close-race 20)

;; 5. Concurrent OS device-group add/remove stress (exercises ___device_group
;;    list synchronization across concurrent open/close on multiple processors).
(define (test-concurrent-device-group-stress n-threads rounds)
  (let* ((srv (open-tcp-server (list port-number: 0 reuse-address: #t)))
         (port (socket-info-port-number (tcp-server-socket-info srv)))
         (done #f)
         (acceptor
          (thread-start!
           (make-thread
            (lambda ()
              (let loop ()
                (let ((p (with-exception-catcher
                          (lambda (e) #f)
                          (lambda () (read srv)))))
                  (if p
                      (begin
                        (close-port p)
                        (loop)))))))))
         (workers
          (let mk ((t 0) (acc '()))
            (if (< t n-threads)
                (mk (+ t 1)
                    (cons
                     (thread-start!
                      (make-thread
                       (lambda ()
                         (let loop ((r 0))
                           (if (< r rounds)
                               (begin
                                 (let ((d (open-directory ".")))
                                   (close-port d))
                                 (let ((c (open-tcp-client
                                           (list server-address: "127.0.0.1"
                                                 port-number: port))))
                                   (close-port c))
                                 (loop (+ r 1)))))
                         'ok)))
                     acc))
                acc))))
    (for-each (lambda (th) (test-equal 'ok (thread-join! th))) workers)
    (close-port srv)
    (thread-join! acceptor)))

(test-concurrent-device-group-stress 6 20)

;; 6. Concurrent cross-processor ___alloc_rc / ___release_rc stress via
;;    file-info objects allocated on one core and collected on others.
(define (test-concurrent-rc-alloc-release n-threads rounds)
  (let* ((shared (make-vector n-threads #f))
         (workers
          (let mk ((t 0) (acc '()))
            (if (< t n-threads)
                (mk (+ t 1)
                    (cons
                     (thread-start!
                      (make-thread
                       (lambda ()
                         (let loop ((r 0))
                           (if (< r rounds)
                               (let ((fi (file-info ".")))
                                 (test-assert (file-info? fi))
                                 (let* ((slot (modulo (+ t r) n-threads))
                                        (old (##vector-ref-acquire shared slot)))
                                   (##vector-cas! shared slot fi old))
                                 (if (= (modulo r 25) 0) (##gc))
                                 (loop (+ r 1)))))
                         'ok)))
                     acc))
                acc))))
    (for-each (lambda (th) (test-equal 'ok (thread-join! th))) workers)
    (let clr ((i 0))
      (if (< i n-threads)
          (begin (vector-set! shared i #f) (clr (+ i 1)))))
    (##gc)))

(test-concurrent-rc-alloc-release 6 80)

;; 7. Concurrent setenv / getenv / ##os-environ stress across processors
;;    (validates ___shell_mod.environ_lock serialization without heap UAF).
(define (test-concurrent-shell-environ n-threads rounds)
  (let* ((prefix "GAMBIT_SMP_ENV_TEST_")
         (workers
          (let mk ((t 0) (acc '()))
            (if (< t n-threads)
                (mk (+ t 1)
                    (cons
                     (thread-start!
                      (make-thread
                       (lambda ()
                         (let ((key (string-append prefix (number->string t))))
                           (let loop ((r 0))
                             (if (< r rounds)
                                 (let ((val (string-append "v-" (number->string t) "-" (number->string r))))
                                   (setenv key val)
                                   (let ((got (getenv key #f)))
                                     (test-equal val got))
                                   (if (= (modulo r 15) 0)
                                       (test-assert (list? (##os-environ))))
                                   (loop (+ r 1)))))
                           (setenv key)
                           'ok))))
                     acc))
                acc))))
    (for-each (lambda (th) (test-equal 'ok (thread-join! th))) workers)))

(test-concurrent-shell-environ 6 60)

;; 8. Concurrent short-lived subprocess spawning across processors: verifies
;;    per-PID reaping never loses child exit statuses across fork-to-register
;;    gaps (reproduces multi-core SIGCHLD waitpid(-1) loss).
(define (test-concurrent-short-lived-subprocesses n-threads rounds)
  (let ((true-bin (cond ((file-exists? "/usr/bin/true") "/usr/bin/true")
                        ((file-exists? "/bin/true") "/bin/true")
                        (else #f))))
    (if true-bin
        (let ((workers
               (let mk ((t 0) (acc '()))
                 (if (< t n-threads)
                     (mk (+ t 1)
                         (cons
                          (thread-start!
                           (make-thread
                            (lambda ()
                              (let loop ((i 0))
                                (if (< i rounds)
                                    (let* ((p (open-process (list path: true-bin)))
                                           (s (process-status p 5 'timeout)))
                                      (close-port p)
                                      (if (equal? s 0)
                                          (loop (+ i 1))
                                          (list 'failed t i s)))
                                    'ok)))))
                          acc))
                     acc))))
          (for-each (lambda (th) (test-equal 'ok (thread-join! th))) workers)))))

(test-concurrent-short-lived-subprocesses 6 30)

;; 9. Regression: failed device borrow (foreign-release! while condvar is queued
;;    in ___os_condvar_select alongside a live device) must not dispatch NULL
;;    vtable in ___device_select, must wake the released waiter without hanging,
;;    and must preserve read/write/event mapping for the live device.
(define (test-select-null-borrow-alongside-live-device rounds)
  (let* ((srv (open-tcp-server (list server-address: "127.0.0.1" port-number: 0 reuse-address: #t)))
         (port (socket-info-port-number (tcp-server-socket-info srv))))
    (let loop ((r 0))
      (when (< r rounds)
        (let* ((cli-rel (open-tcp-client (list server-address: "127.0.0.1" port-number: port)))
               (peer-rel (read srv))
               (cli-live (open-tcp-client (list server-address: "127.0.0.1" port-number: port)))
               (peer-live (read srv))
               (dev-rel (##port-device peer-rel))
               (w-rel
                (thread-start!
                 (make-thread
                  (lambda ()
                    (with-exception-catcher
                     (lambda (e) 'woke-closed)
                     (lambda ()
                       (let ((b (read-u8 peer-rel)))
                         (if (eof-object? b) 'woke-eof 'woke-byte))))))))
               (w-live
                (thread-start!
                 (make-thread
                  (lambda ()
                    (read-u8 peer-live))))))
          ;; Wait until both device-port waiters are queued in ___os_condvar_select
          (let wait-both ((tries 0))
            (when (and (< tries 200)
                       (not (and (thread-state-waiting? (thread-state w-rel))
                                 (thread-state-waiting? (thread-state w-live)))))
              (thread-yield!)
              (if (= (modulo tries 20) 19) (thread-sleep! 0.001))
              (wait-both (+ tries 1))))
          ;; Release peer-rel's foreign device directly while queued alongside peer-live
          (foreign-release! dev-rel)
          ;; Write to live peer so select runs with slot 0 = NULL borrow and slot 1 = live fd
          (write-u8 73 cli-live)
          (force-output cli-live)
          (test-equal 73 (thread-join! w-live 5.0 'timeout))
          (let ((rel-res (thread-join! w-rel 5.0 'timeout)))
            (test-assert (or (eq? rel-res 'woke-closed) (eq? rel-res 'woke-eof))))
          (with-exception-catcher (lambda (e) #f) (lambda () (close-port peer-rel)))
          (close-port cli-rel)
          (close-port peer-live)
          (close-port cli-live)
          (loop (+ r 1)))))
    (close-port srv)))

(test-select-null-borrow-alongside-live-device 10)
(test-assert #t)
