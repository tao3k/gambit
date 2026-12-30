(include "#.scm")

;;; Parked-core concurrent Major GC, blocking pipe I/O during Major GC,
;;; multi-core subprocess fork/exec + pipe I/O under GC, and dynamic GC pressure.

(define (make-tree d)
  (if (fx= d 0)
      (vector 't 1 2 3)
      (let ((d1 (fx- d 1)))
        (cons (make-tree d1) (make-tree d1)))))

(define (gc-count)
  (let ((s (##process-statistics)))
    (inexact->exact (f64vector-ref s 6))))

;; 1. Parked core in long blocking sleep + blocking pipe read while active core
;;    drives multiple Concurrent Major GC cycles + explicit Full GCs.
(let* ((stop-pipe (call-with-values open-u8vector-pipe cons))
       (rd-port (car stop-pipe))
       (wr-port (cdr stop-pipe))
       (root-live (vector (list 'parked-pipe-sentinel 42)))
       (pipe-res (box #f))
       (sleep-res (box #f))
       (pipe-sleeper
        (thread-start!
         (make-thread
          (lambda ()
            (let ((local-keep (cons 'on-parked-stack (vector 10 20 30))))
              (let ((b (read-u8 rd-port)))
                (set-box! pipe-res (list b (car local-keep) (vector-ref (cdr local-keep) 2)))))))))
       (timer-sleeper
        (thread-start!
         (make-thread
          (lambda ()
            (let ((local-keep (list 'timer-stack 99)))
              (thread-sleep! 0.35)
              (set-box! sleep-res local-keep)))))))
  ;; Let both sleepers enter OS reactor / idle park cleanly.
  (thread-sleep! 0.03)
  (let ((gc0 (gc-count)))
    ;; Allocate enough long/medium-lived trees to drive multiple Minor + Major GCs
    ;; plus 3 explicit Full GCs while pipe-sleeper remains deterministically parked
    ;; on read-u8 until wr-port is written below (proves GC never blocks on parked cores).
    (let loop ((k 0))
      (when (fx< k 6)
        (let ((tr (make-tree 12)))
          (test-assert (pair? tr)))
        (when (fx= (fxmodulo k 2) 0)
          (##gc))
        (loop (fx+ k 1))))
    (let ((gc1 (gc-count)))
      (test-assert (fx> gc1 gc0))))
  ;; Wake pipe sleeper and verify both parked stacks survived multiple GCs intact.
  (write-u8 123 wr-port)
  (force-output wr-port)
  (thread-join! pipe-sleeper)
  (thread-join! timer-sleeper)
  (close-port rd-port)
  (close-port wr-port)
  (test-equal '(123 on-parked-stack 30) (unbox pipe-res))
  (test-equal '(timer-stack 99) (unbox sleep-res))
  (test-equal '(parked-pipe-sentinel 42) (vector-ref root-live 0)))

;; 2. Multi-core subprocess fork/exec + pipe I/O concurrent with GC & peer threads.
(let* ((err (box #f))
       (churn-stop (vector 0))
       (churner
        (thread-start!
         (make-thread
          (lambda ()
            (let loop ((i 0))
              (when (fx= (##vector-ref-acquire churn-stop 0) 0)
                (let ((v (make-vector 256 i)))
                  (vector-set! v 0 (cons 'churn i)))
                (when (fx= (fxmodulo i 400) 0) (##gc))
                (thread-yield!)
                (loop (fx+ i 1))))))))
       (spawn-subproc
        (lambda (id)
          (thread-start!
           (make-thread
            (lambda ()
              (with-exception-catcher
               (lambda (e) (set-box! err e))
               (lambda ()
                 (let loop ((r 0))
                   (when (fx< r 4)
                     (let* ((msg (string-append "fork-ok-" (number->string id) "-" (number->string r)))
                            (p (open-process
                                (list path: "/bin/sh"
                                      arguments: (list "-c" (string-append "printf '%s' " msg))
                                      stdin-redirection: #f
                                      stdout-redirection: #t
                                      stderr-redirection: #f)))
                            (out (read-line p #f))
                            (st (process-status p)))
                       (close-port p)
                       (unless (and (equal? out msg) (fx= st 0))
                         (error "subprocess mismatch" id r out st)))
                     (loop (fx+ r 1))))))))))))
  (when (file-exists? "/bin/sh")
    (let ((ws (list (spawn-subproc 0) (spawn-subproc 1) (spawn-subproc 2))))
      (for-each thread-join! ws)))
  (##vector-inc! churn-stop 0 1)
  (thread-join! churner)
  (test-equal #f (unbox err)))

;; 3. Parallel GC churn + rapid thread spawn/join + explicit minor/full GC mix.
(let* ((err (box #f))
       (stop (vector 0))
       (spawner
        (thread-start!
         (make-thread
          (lambda ()
            (with-exception-catcher
             (lambda (e) (set-box! err e))
             (lambda ()
               (let outer ((r 0))
                 (when (fx< r 12)
                   (let ((batch
                          (let mk ((i 0) (acc '()))
                            (if (fx= i 6)
                                acc
                                (mk (fx+ i 1)
                                    (cons
                                     (thread-start!
                                      (make-thread
                                       (lambda ()
                                         (let ((t (make-tree 9)))
                                           (test-assert (pair? t))))))
                                     acc))))))
                     (for-each thread-join! batch))
                   (outer (fx+ r 1))))))))))
       (gc-hammer
        (thread-start!
         (make-thread
          (lambda ()
            (let loop ((k 0))
              (when (fx= (##vector-ref-acquire stop 0) 0)
                (let ((t (make-tree 11)))
                  (test-assert (pair? t)))
                (when (fx= (fxmodulo k 3) 0) (##gc))
                (thread-yield!)
                (loop (fx+ k 1)))))))))
  (thread-join! spawner)
  (##vector-inc! stop 0 1)
  (thread-join! gc-hammer)
  (test-equal #f (unbox err)))
