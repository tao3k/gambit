(include "#.scm")

;; Threads that wait for devices, without epoll, with it, and with the
;; change from one to the other while they wait.

(define (cpu)
  (f64vector-ref (##process-statistics) 0))

(define server
  (exit0-when-unimplemented-operation-os-exception
   (lambda ()
     (open-tcp-server
      (list local-address: "127.0.0.1" local-port-number: 0 backlog: 128)))))

(define server-port
  (socket-info-port-number (tcp-server-socket-info server)))

(define (connect) ;; returns the two ends
  (let ((client
         (open-tcp-client
          (list address: "127.0.0.1" port-number: server-port))))
    (force-output client)
    (cons client (read server))))

(define (close-both ends)
  (close-port (car ends))
  (close-port (cdr ends)))

(define (send-byte n port)
  (write-u8 n port)
  (force-output port))

(define (reader port)
  (thread-start! (make-thread (lambda () (read-u8 port)))))

(define (check-devices)

  ;; each of many threads gets its own byte, with descriptors that are
  ;; closed and used again, and a collection while they wait

  (do ((round 0 (+ round 1)))
      ((= round 3))
    (let* ((n (if (= round 1) 100 40))
           (ends (map (lambda (i) (connect)) (iota n)))
           (readers (map (lambda (e) (reader (cdr e))) ends)))
      (thread-sleep! .01)
      (##gc)
      (for-each (lambda (e i) (send-byte i (car e)))
                (reverse ends)
                (iota n))
      (test-equal (reverse (iota n))
                  (map (lambda (t) (thread-join! t 5 'late)) readers))
      (for-each close-both ends)))

  ;; the end of the connection

  (let* ((ends (connect))
         (t (reader (cdr ends))))
    (thread-sleep! .01)
    (close-port (car ends))
    (test-assert (eof-object? (thread-join! t 5 'late)))
    (close-port (cdr ends)))

  ;; a port closed by another thread than the one that waits for it, whose
  ;; descriptor is used again at once

  (let* ((ends (connect))
         (t (thread-start!
             (make-thread
              (lambda ()
                (with-exception-catcher
                 (lambda (e) 'closed)
                 (lambda ()
                   (if (eof-object? (read-u8 (cdr ends)))
                       'closed
                       'read))))))))
    (thread-sleep! .01)
    (close-port (cdr ends))
    (let ((ends2 (connect)))
      (send-byte 7 (car ends2))
      (test-equal 7 (read-u8 (cdr ends2)))
      (test-equal 'closed (thread-join! t 5 'late))
      (close-both ends2))
    (close-port (car ends)))

  ;; timeouts, and waiting again for the same device

  (let* ((ends (connect))
         (port (cdr ends))
         (start (time->seconds (current-time))))
    (input-port-timeout-set! port .02 (lambda () #f))
    (test-assert (eof-object? (read-u8 port)))
    (input-port-timeout-set! port .02 (lambda () #f))
    (test-assert (eof-object? (read-u8 port)))
    (let ((elapsed (- (time->seconds (current-time)) start)))
      (test-assert (>= elapsed .039)))
    (send-byte 9 (car ends))
    (input-port-timeout-set! port 5 (lambda () #f))
    (test-equal 9 (read-u8 port))

    ;; input that nobody waits for doesn't keep the processor busy

    (send-byte 10 (car ends))
    (let ((before (cpu)))
      (thread-sleep! .3)
      (test-assert (< (- (cpu) before) .15)))
    (test-equal 10 (read-u8 port))
    (close-both ends))

  ;; more output than the device takes at once

  (let* ((ends (connect))
         (size 3000000)
         (writer
          (thread-start!
           (make-thread
            (lambda ()
              (write-subu8vector (make-u8vector size 5) 0 size (car ends))
              (force-output (car ends))
              (close-output-port (car ends))))))
         (buffer (make-u8vector 65536)))
    (thread-sleep! .01)
    (let loop ((total 0))
      (let ((n (read-subu8vector buffer 0 65536 (cdr ends))))
        (if (> n 0)
            (loop (+ total n))
            (test-equal size total))))
    (thread-join! writer)
    (close-both ends))

  ;; other devices: a process, while a thread waits for a socket

  (let* ((ends (connect))
         (t (reader (cdr ends)))
         (process
          (exit0-when-unimplemented-operation-os-exception
           (lambda ()
             (open-process (list path: "cat" stdin-redirection: #t))))))
    (write 'hello process)
    (close-output-port process)
    (test-equal 'hello (read process))
    (test-equal 0 (process-status process))
    (close-port process)
    (send-byte 11 (car ends))
    (test-equal 11 (thread-join! t 5 'late))
    (close-both ends)))

(##io-epoll-set! #f)
(check-devices)

(if (##io-epoll-set! #t)
    (begin
      (check-devices)
      (let* ((ends (map (lambda (i) (connect)) (iota 10)))
             (readers (map (lambda (e) (reader (cdr e))) ends)))
        (for-each
         (lambda (e t i)
           (##io-epoll-set! (odd? i))
           (thread-sleep! .002)
           (send-byte i (car e))
           (test-equal i (thread-join! t 5 'late)))
         ends
         readers
         (iota 10))
        (for-each close-both ends))))
