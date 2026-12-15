;;; Unit test for SMP device-port byte-position serialization,
;;; cross-processor close-device condvar wakeup, and reentrant OS error formatting.
;;; Runs under both C (SMP / single-threaded) and JS targets.

(include "#.scm")

(define (join-worker! label timeout t)
  (let ((res (thread-join! t timeout 'timeout)))
    (when (eq? res 'timeout)
      (error (string-append label ": worker timed out") t))
    res))

(define (run-barrier-workers! label n-threads timeout body)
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
      (mutex-unlock! gate)
      (for-each (lambda (t) (join-worker! label timeout t)) ts))))

(define (run-device-port-seek-stress)
  (let* ((tmp-path (string-append "smp-seek-test-"
                                  (number->string (##os-getpid))
                                  ".tmp"))
         (payload (make-u8vector 256 0)))
    (let init ((i 0))
      (when (< i 256)
        (u8vector-set! payload i i)
        (init (+ i 1))))
    (dynamic-wind
      (lambda ()
        (call-with-output-file tmp-path
          (lambda (p) (write-subu8vector payload 0 256 p))))
      (lambda ()
        ;; 1. Concurrent input-port-byte-position + read-u8 across all cores.
        ;;    Holding port-mutex across flush-input-buffering + seek guarantees
        ;;    that reading immediately after seeking to k never sees corrupted
        ;;    buffer bounds or crashes.
        (let* ((p (open-input-file tmp-path))
               (errors (vector 0))
               (nproc (max 2 (##current-vm-processor-count)))
               (nthreads (* 2 nproc)))
          (run-barrier-workers!
           "seek-in" nthreads 15.0
           (lambda (tid)
             (let loop ((i 0))
               (when (< i 120)
                 (with-exception-catcher
                   (lambda (e) (##vector-inc! errors 0 1))
                   (lambda ()
                     (if (= (modulo tid 2) 0)
                         (let ((pos (input-port-byte-position p (modulo i 200))))
                           (unless (and (integer? pos) (>= pos 0) (<= pos 256))
                             (##vector-inc! errors 0 1)))
                         (let ((b (read-u8 p)))
                           (unless (or (eof-object? b)
                                       (and (integer? b) (>= b 0) (< b 256)))
                             (##vector-inc! errors 0 1))))))
                 (loop (+ i 1))))))
          (close-input-port p)
          (test-equal 0 (vector-ref errors 0)))

        ;; 2. Concurrent output-port-byte-position + write-u8 across all cores.
        ;;    Verifies unlocked force-output + locked wlo==whi recheck has zero
        ;;    deadlock and zero exceptions.
        (let* ((p (open-output-file (list path: tmp-path truncate: #f)))
               (errors (vector 0))
               (nproc (max 2 (##current-vm-processor-count)))
               (nthreads (* 2 nproc)))
          (run-barrier-workers!
           "seek-out" nthreads 15.0
           (lambda (tid)
             (let loop ((i 0))
               (when (< i 100)
                 (with-exception-catcher
                   (lambda (e) (##vector-inc! errors 0 1))
                   (lambda ()
                     (if (= (modulo tid 2) 0)
                         (let ((pos (output-port-byte-position p (modulo i 128))))
                           (unless (and (integer? pos) (>= pos 0))
                             (##vector-inc! errors 0 1)))
                         (write-u8 (modulo (+ tid i) 256) p))))
                 (loop (+ i 1))))))
          (close-output-port p)
          (test-equal 0 (vector-ref errors 0))))
      (lambda ()
        (with-exception-catcher
          (lambda (e) #f)
          (lambda () (delete-file tmp-path)))))))

(define (run-close-device-wakeup-stress)
  ;; Cross-processor close-port while another thread is blocked in TCP accept.
  (let ((errors (vector 0))
        (nproc (##current-vm-processor-count)))
    (let loop ((iter 0))
      (when (< iter 12)
        (let* ((srv (open-tcp-server 0))
               (ready (make-mutex 'acc-ready))
               (woke (vector #f))
               (t (make-thread
                   (lambda ()
                     (mutex-unlock! ready)
                     (with-exception-catcher
                       (lambda (e) (vector-set! woke 0 #t))
                       (lambda ()
                         (let ((c (read srv)))
                           (when (port? c) (close-port c))
                           (vector-set! woke 0 #t))))))))
          (mutex-lock! ready)
          (if (> nproc 1)
              (##thread-start-on! (modulo (+ iter 1) nproc) t)
              (thread-start! t))
          (mutex-lock! ready)
          (mutex-unlock! ready)
          (thread-sleep! 0.005)
          (close-port srv)
          (when (eq? (thread-join! t 5.0 'timeout) 'timeout)
            (##vector-inc! errors 0 1))
          (unless (vector-ref woke 0)
            (##vector-inc! errors 0 1)))
        (loop (+ iter 1))))
    (test-equal 0 (vector-ref errors 0))))

(define (run-reentrant-os-err-string-stress)
  ;; Concurrent OS error formatting across all processors verifies stack-local
  ;; errno_to_string_r / error_number_to_string_r produces identical strings.
  (let* ((codes (vector ##err-code-ENOENT ##err-code-EACCES ##err-code-EEXIST ##err-code-EINTR))
         (expected (vector (##os-err-code->string (vector-ref codes 0))
                           (##os-err-code->string (vector-ref codes 1))
                           (##os-err-code->string (vector-ref codes 2))
                           (##os-err-code->string (vector-ref codes 3))))
         (errors (vector 0))
         (nproc (max 2 (##current-vm-processor-count)))
         (nthreads (* 2 nproc)))
    (run-barrier-workers!
     "err-fmt" nthreads 15.0
     (lambda (tid)
       (let loop ((i 0))
         (when (< i 300)
           (let* ((idx (modulo (+ tid i) 4))
                  (got (##os-err-code->string (vector-ref codes idx))))
             (unless (equal? got (vector-ref expected idx))
               (##vector-inc! errors 0 1)))
           (loop (+ i 1))))))
    (test-equal 0 (vector-ref errors 0))))

(cond-expand
  ((or enable-smp (not js))
   (run-device-port-seek-stress)
   (run-close-device-wakeup-stress)
   (run-reentrant-os-err-string-stress))
  (else
   ;; JS universal target: verify error-string & basic port-position API availability
   (test-assert (procedure? input-port-byte-position))
   (test-assert (procedure? output-port-byte-position))))
