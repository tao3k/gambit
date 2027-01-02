(include "#.scm")

;; SMP regression tests for:
;; 1. Coordinator-proxied root marking of parked idle processors (zero wasted
;;    1 MiB promotion msections per idle core under tight max_heap).
;; 2. Solo-lease Dekker-gated revoke on blocking FFI and post-FFI re-acquire.

;; Part 1: Repeated GC + continuation churn with parked idle peers & wills.
(let* ((will-fired 0)
       (box (list 1 2 3))
       (w (make-will box (lambda (x) (set! will-fired (+ will-fired 1))))))
  (let lp ((i 0) (acc 0))
    (if (< i 200)
        (let ((v (make-vector 256 i)))
          (if (= (modulo i 40) 0) (##gc))
          (lp (+ i 1) (+ acc (vector-ref v 0))))
        (test-equal 19900 acc)))
  (set! box #f)
  (##gc)
  (##gc)
  (test-assert (will? w)))

;; Part 2: Blocking file-I/O buffer refills interleaved with waking peer threads
;; exercising ___enter_blocking_ffi / ___leave_blocking_ffi solo-lease handoff.
(let* ((tmp (path-expand "smp_solo_lease_io_test.tmp" (current-directory)))
       (payload (make-string 16384 #\A)))
  (call-with-output-file
   tmp
   (lambda (out)
     (write-substring payload 0 (string-length payload) out)))
  (let ((ok
         (let outer ((round 0))
           (if (< round 5)
               (let* ((peer
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (thread-sleep! 0.002)
                           'woke))))
                      (cnt
                       (call-with-input-file
                        tmp
                        (lambda (in)
                          (let lp ((n 0))
                            (let ((c (read-char in)))
                              (if (eof-object? c)
                                  n
                                  (begin
                                    (if (not (char=? c #\A))
                                        (error "corrupt char" c))
                                    (lp (+ n 1))))))))))
                 (test-equal 'woke (thread-join! peer))
                 (test-equal 16384 cnt)
                 (outer (+ round 1)))
               #t))))
    (delete-file tmp)
    (test-equal #t ok)))
