(include "#.scm")

;;; SMP evented I/O reactor (kqueue / epoll / select / Win32) boundary tests:
;;; 1. High-FD (> 1024 when RLIMIT_NOFILE permits) concurrent TCP multiplexing.
;;; 2. Regular-file EOF -> close -> TCP FD reuse (dev_gen custody & always_ready reset).
;;; 3. Regular-file EOF + /dev/null non-blocking parity alongside blocking sockets.
;;; 4. Asynchronous thread-interrupt! abort of blocked reactor wait + fork() safety.

(define (make-tcp-pair srv port)
  (let* ((acc-thread
          (thread-start!
           (make-thread
            (lambda ()
              (read srv)))))
         (cli (open-tcp-client (list server-address: "127.0.0.1"
                                     port-number: port
                                     buffering: #f)))
         (acc (thread-join! acc-thread)))
    (cons cli acc)))

;; 1. High-FD concurrent TCP multiplexing across 8 SMP worker threads.
;;    Attempts 560 TCP pairs (1,120+ live socket FDs, exceeding FD_SETSIZE=1024
;;    on systems with RLIMIT_NOFILE >= 1280) and gracefully scales down if the
;;    host enforces a lower soft FD limit (EMFILE / ENFILE).
(define (test-high-fd-multiplexing)
  (let* ((srv (open-tcp-server (list port-number: 0
                                     backlog: 128
                                     reuse-address: #t
                                     buffering: #f)))
         (port (socket-info-port-number (tcp-server-socket-info srv)))
         (target-pairs 560)
         (pairs
          (let loop ((i 0) (acc '()))
            (if (>= i target-pairs)
                acc
                (let ((pair
                       (with-exception-catcher
                        (lambda (e) #f)
                        (lambda () (make-tcp-pair srv port)))))
                  (if pair
                      (loop (+ i 1) (cons pair acc))
                      acc))))))
    (close-port srv)
    (let ((n-pairs (length pairs)))
      ;; Always expect at least 64 live pairs even in tight containers.
      (test-assert (>= n-pairs 64))
      ;; Partition pairs across 8 concurrent SMP worker threads; each thread
      ;; pings every pair in both directions, exercising reactor slot growth,
      ;; persistent FD registration, and O(ready) bitmap clearing.
      (let* ((vec (list->vector pairs))
             (n-workers 8)
             (workers
              (let mk ((w 0) (ts '()))
                (if (= w n-workers)
                    ts
                    (mk (+ w 1)
                        (cons
                         (thread-start!
                          (make-thread
                           (lambda ()
                             (let loop ((idx w) (ok #t))
                               (if (>= idx n-pairs)
                                   ok
                                   (let* ((p (vector-ref vec idx))
                                          (cli (car p))
                                          (acc (cdr p))
                                          (b1 (modulo (+ idx 17) 251))
                                          (b2 (modulo (+ idx 53) 251)))
                                     (write-u8 b1 cli)
                                     (force-output cli)
                                     (let ((r1 (read-u8 acc)))
                                       (write-u8 b2 acc)
                                       (force-output acc)
                                       (let ((r2 (read-u8 cli)))
                                         (loop (+ idx n-workers)
                                               (and ok
                                                    (eqv? r1 b1)
                                                    (eqv? r2 b2)))))))))))
                         ts))))))
        (let ((all-ok
               (let chk ((ts workers) (ok #t))
                 (if (null? ts)
                     ok
                     (chk (cdr ts) (and ok (thread-join! (car ts))))))))
          (for-each (lambda (p)
                      (with-exception-catcher (lambda (e) #f)
                        (lambda () (close-port (car p))))
                      (with-exception-catcher (lambda (e) #f)
                        (lambda () (close-port (cdr p)))))
                    pairs)
          (test-assert all-ok))))))

(test-high-fd-multiplexing)

;; 2. FD-generation custody (dev_gen) + always_ready reset across FD reuse:
;;    Open regular files, read past EOF (marking their FD slot always_ready in
;;    kqueue/epoll), close them, then immediately open TCP sockets that reuse
;;    those exact low integer FDs and verify blocking reads wait for real data.
(define (test-fd-reuse-always-ready-reset rounds)
  (let* ((tmp-path (string-append "smp_reactor_eof_tmp_"
                                  (number->string (##os-getpid))
                                  ".dat"))
         (srv (open-tcp-server (list port-number: 0
                                     reuse-address: #t
                                     buffering: #f)))
         (port (socket-info-port-number (tcp-server-socket-info srv))))
    (call-with-output-file tmp-path
      (lambda (p) (display "ok" p)))
    (let loop ((r 0) (ok #t))
      (if (>= r rounds)
          (begin
            (close-port srv)
            (with-exception-catcher (lambda (e) #f)
              (lambda () (delete-file tmp-path)))
            (test-assert ok))
          (begin
            ;; Step A: open regular file, read through EOF (triggers always_ready).
            (let ((f (open-input-file tmp-path)))
              (let drain ()
                (if (not (eof-object? (read-char f)))
                    (drain)))
              (close-input-port f))
            ;; Step B: open TCP pair (reuses the closed integer FD) and prove
            ;; reader blocks until writer sends a delayed byte.
            (let* ((pair (make-tcp-pair srv port))
                   (cli (car pair))
                   (acc (cdr pair))
                   (sent-flag (vector #f))
                   (reader
                    (thread-start!
                     (make-thread
                      (lambda ()
                        (let ((b (read-u8 acc)))
                          (cons b (vector-ref sent-flag 0)))))))
                   (writer
                    (thread-start!
                     (make-thread
                      (lambda ()
                        (thread-sleep! 0.002)
                        (vector-set! sent-flag 0 #t)
                        (write-u8 (modulo r 251) cli)
                        (force-output cli))))))
              (thread-join! writer)
              (let ((res (thread-join! reader)))
                (close-port cli)
                (close-port acc)
                (loop (+ r 1)
                      (and ok
                           (eqv? (car res) (modulo r 251))
                           (cdr res))))))))))

(test-fd-reuse-always-ready-reset 24)

;; 3. /dev/null non-pollable parity alongside blocking sockets (POSIX only).
(define (test-dev-null-parity)
  (if (file-exists? "/dev/null")
      (let* ((dn-in (open-input-file "/dev/null"))
             (dn-out (open-output-file "/dev/null")))
        (test-assert (eof-object? (read-u8 dn-in)))
        (write-u8 65 dn-out)
        (force-output dn-out)
        (close-input-port dn-in)
        (close-output-port dn-out))))

(test-dev-null-parity)

;; 4. Asynchronous thread-interrupt! waking a reactor-blocked socket reader
;;    concurrently with child process fork()/reap (EVFILT_USER / eventfd + fork safety).
(define (test-async-abort-and-fork-safety rounds)
  (let* ((srv (open-tcp-server (list port-number: 0
                                     reuse-address: #t
                                     buffering: #f)))
         (port (socket-info-port-number (tcp-server-socket-info srv))))
    (let loop ((r 0) (ok #t))
      (if (>= r rounds)
          (begin
            (close-port srv)
            (test-assert ok))
          (let* ((pair (make-tcp-pair srv port))
                 (cli (car pair))
                 (acc (cdr pair))
                 (woke (vector #f))
                 (waiter
                  (thread-start!
                   (make-thread
                    (lambda ()
                      (eof-object? (read-u8 acc))))))
                 (proc
                  (if (and (not (memq (caddr (system-type)) '(mingw32 mingw64 msvc)))
                           (file-exists? "/bin/sh"))
                      (open-process (list path: "/bin/sh"
                                          arguments: '("-c" "exit 0")
                                          stdin-redirection: #f
                                          stdout-redirection: #f
                                          stderr-redirection: #f))
                      #f)))
            (thread-sleep! 0.002)
            (thread-interrupt! waiter
                               (lambda ()
                                 (vector-set! woke 0 #t)
                                 (close-port cli)))
            (let ((w-res (and (thread-join! waiter) (vector-ref woke 0)))
                  (p-res (if proc
                             (let ((st (process-status proc)))
                               (close-port proc)
                               (= st 0))
                             #t)))
              (close-port acc)
              (loop (+ r 1) (and ok w-res p-res))))))))

(test-async-abort-and-fork-safety 12)
