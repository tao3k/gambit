(include "#.scm")

;; Regression suite for SMP readtable-copy immutability, concurrent port
;; timeout-set! across port families, and rapid kqueue/epoll FD reuse.

(define (run-readtable-copy-immutability-test)
  (let* ((src (##make-standard-readtable))
         (orig-case (readtable-case-conversion? src))
         (orig-kw (readtable-keywords-allowed? src))
         (errors (vector 0))
         (threads
          (let loop ((i 0) (acc '()))
            (if (= i 4)
                acc
                (loop (+ i 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let iter ((k 0))
                             (when (< k 120)
                               (let* ((cp (##readtable-copy src))
                                      (cp2 (readtable-case-conversion?-set cp (not orig-case)))
                                      (cp3 (readtable-keywords-allowed?-set cp2 (not orig-kw))))
                                 ;; Mutating copy's chartables must NEVER mutate src.
                                 (##readtable-char-class-set! cp3 #\a #f #f)
                                 (when (or (not (eq? (readtable-case-conversion? src) orig-case))
                                           (not (eq? (readtable-keywords-allowed? src) orig-kw)))
                                   (##vector-inc! errors 0 1))
                                 (let ((x (with-input-from-string "(alpha 1 2)"
                                            (lambda () (read)))))
                                   (when (not (equal? x '(alpha 1 2)))
                                     (##vector-inc! errors 0 1))))
                               (iter (+ k 1)))))))
                       acc))))))
    (for-each thread-join! threads)
    (test-equal 0 (vector-ref errors 0))))

(define (run-port-timeout-family-races)
  (let ((errors (vector 0)))
    ;; 1. String/vector ports concurrent timeout-set! + read/write
    (let* ((sp (open-string))
           (vp (open-vector))
           (stop (vector 0)))
      (input-port-timeout-set! sp 0.005 (lambda () #f))
      (output-port-timeout-set! sp 0.005 (lambda () #f))
      (input-port-timeout-set! vp 0.005 (lambda () #f))
      (output-port-timeout-set! vp 0.005 (lambda () #f))
      (let ((setter
             (thread-start!
              (make-thread
               (lambda ()
                 (let loop ((i 0))
                   (when (= (##vector-ref-acquire stop 0) 0)
                     (input-port-timeout-set! sp (if (even? i) 0.002 0.005) (lambda () #f))
                     (output-port-timeout-set! sp (if (even? i) 0.002 0.005) (lambda () #f))
                     (input-port-timeout-set! vp (if (even? i) 0.002 0.005) (lambda () #f))
                     (output-port-timeout-set! vp (if (even? i) 0.002 0.005) (lambda () #f))
                     (thread-yield!)
                     (loop (+ i 1))))))))
            (reader
             (thread-start!
              (make-thread
               (lambda ()
                 (let loop ((i 0))
                   (when (< i 80)
                     (write-char #\x sp)
                     (force-output sp)
                     (let ((c (read-char sp)))
                       (when (not (or (eqv? c #\x) (eof-object? c)))
                         (##vector-inc! errors 0 1)))
                     (write i vp)
                     (force-output vp)
                     (let ((v (read vp)))
                       (when (not (or (eqv? v i) (eof-object? v)))
                         (##vector-inc! errors 0 1)))
                     (loop (+ i 1)))))))))
        (thread-join! reader)
        (##vector-cas! stop 0 1 0)
        (thread-join! setter)
        (close-port sp)
        (close-port vp)))

    ;; 2. TCP server + client concurrent timeout-set! + rapid close/FD reuse
    ;; Timeout thunks must return #f to abort on timeout (a truthy thunk
    ;; intentionally loops forever with the expired absolute timeout).
    (let* ((srv (open-tcp-server (list server-address: "127.0.0.1" port-number: 0 reuse-address: #t)))
           (port (socket-info-port-number (tcp-server-socket-info srv)))
           (stop (vector 0))
           (tsetter
            (thread-start!
             (make-thread
              (lambda ()
                (let loop ((i 0))
                  (when (= (##vector-ref-acquire stop 0) 0)
                    (input-port-timeout-set! srv (if (even? i) 0.02 0.05) (lambda () #f))
                    (thread-sleep! 0.001)
                    (loop (+ i 1))))))))
           (accepter
            (thread-start!
             (make-thread
              (lambda ()
                (let loop ((accepted 0))
                  (when (and (< accepted 24)
                             (= (##vector-ref-acquire stop 0) 0))
                    (let ((c (read srv)))
                      (if (port? c)
                          (begin
                            (input-port-timeout-set! c 1.0 (lambda () #f))
                            (output-port-timeout-set! c 1.0 (lambda () #f))
                            (let ((b (read-u8 c)))
                              (when (fixnum? b)
                                (write-u8 b c)
                                (force-output c)))
                            (close-port c)
                            (loop (+ accepted 1)))
                          (loop accepted))))))))))
      (let loop ((i 0))
        (when (< i 24)
          (let ((cli (open-tcp-client (list server-address: "127.0.0.1" port-number: port))))
            (input-port-timeout-set! cli 2.0 (lambda () #f))
            (output-port-timeout-set! cli 2.0 (lambda () #f))
            (write-u8 (modulo i 251) cli)
            (force-output cli)
            (let ((got (read-u8 cli)))
              (when (not (eqv? got (modulo i 251)))
                (##vector-inc! errors 0 1)))
            (close-port cli))
          (loop (+ i 1))))
      (##vector-cas! stop 0 1 0)
      (thread-join! accepter)
      (thread-join! tsetter)
      (close-port srv))

    ;; 3. UDP port concurrent timeout-set!
    ;; Note: input-port-timeout-set! signals rcondvar so blocked readers pick up
    ;; the new timeout; pause 3ms between updates so the 1ms relative timeout
    ;; can fire deterministically on both p1/Non-SMP and multi-core SMP.
    (let* ((u (open-udp (list local-address: "127.0.0.1" local-port-number: 0)))
           (stop (vector 0)))
      (input-port-timeout-set! u 0.001 (lambda () #f))
      (output-port-timeout-set! u 0.001 (lambda () #f))
      (let ((tsetter
             (thread-start!
              (make-thread
               (lambda ()
                 (let loop ((i 0))
                   (when (= (##vector-ref-acquire stop 0) 0)
                     (input-port-timeout-set! u 0.001 (lambda () #f))
                     (output-port-timeout-set! u 0.001 (lambda () #f))
                     (thread-sleep! 0.003)
                     (loop (+ i 1)))))))))
        (let loop ((i 0))
          (when (< i 15)
            (let ((res (read u)))
              (when (not (or (eq? res #f) (eof-object? res)))
                (##vector-inc! errors 0 1)))
            (loop (+ i 1))))
        (##vector-cas! stop 0 1 0)
        (thread-join! tsetter)
        (close-port u)))

    (test-equal 0 (vector-ref errors 0))))

(define (run-gensym-and-parameter-smp-races)
  (let ((errors (vector 0))
        (shared-syms (let loop ((i 0) (acc '()))
                       (if (= i 64) acc (loop (+ i 1) (cons (gensym) acc))))))
    ;; 1. Concurrent (symbol->string g) on shared uninterned gensyms must
    ;;    preserve canonical eq? string identity with zero data races.
    (let* ((results (make-vector 4 #f))
           (threads
            (let loop ((t 0) (acc '()))
              (if (= t 4)
                  acc
                  (loop (+ t 1)
                        (cons
                         (thread-start!
                          (make-thread
                           (lambda ()
                             (let ((strs (map symbol->string shared-syms)))
                               (vector-set! results t strs))
                             (let iter ((k 0))
                               (when (< k 100)
                                 (let ((g (gensym))
                                       (p (make-parameter k)))
                                   (when (not (= (p) k))
                                     (##vector-inc! errors 0 1))
                                   (when (not (string? (symbol->string g)))
                                     (##vector-inc! errors 0 1)))
                                 (iter (+ k 1)))))))
                         acc))))))
      (for-each thread-join! threads)
      (let ((ref0 (vector-ref results 0)))
        (let check-t ((t 1))
          (when (< t 4)
            (for-each
             (lambda (s0 st)
               (when (not (eq? s0 st))
                 (##vector-inc! errors 0 1)))
             ref0
             (vector-ref results t))
            (check-t (+ t 1))))))
    (test-equal 0 (vector-ref errors 0))))

(run-readtable-copy-immutability-test)
(run-port-timeout-family-races)
(run-gensym-and-parameter-smp-races)
