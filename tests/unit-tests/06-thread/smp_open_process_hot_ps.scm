;;; Regression test for concurrent SMP open-process / process-status / thread-join!
;;; under hot host-proc parameter passing (-D___PASS_HOT_PS_IN_HOST_PROC_PARAMS).
;;; Exercises non-allocating c-lambda wrappers (##os-device-stream-open-process,
;;; ##os-device-process-status, ##os-device-close) concurrently with GC and
;;; thread-group locking.

(include "#.scm")

(define (find-true-binary)
  (cond
   ((file-exists? "/usr/bin/true") "/usr/bin/true")
   ((file-exists? "/bin/true") "/bin/true")
   (else #f)))

(let ((true-path (find-true-binary)))
  (when true-path
    (let ((fg (current-thread))
          (workers 0)
          (completed 0)
          (errors '())
          (queue (let lp ((i 120) (r '()))
                   (if (= i 0) r (lp (- i 1) (cons i r))))))
      (let loop ()
        (let ((ready (and (pair? queue) (< workers 4))))
          (cond
           ((and (< 0 workers) (thread-receive (and ready 0) #f))
            => (lambda (msg)
                 (set! workers (- workers 1))
                 (let ((res (thread-join! (car msg) 15.0 'timeout)))
                   (when (eq? res 'timeout)
                     (set! errors (cons (list 'timeout (cadr msg)) errors))))
                 (set! completed (+ completed 1))
                 (loop)))
           (ready
            (let ((item (car queue)))
              (set! queue (cdr queue))
              (set! workers (+ workers 1))
              (thread-start!
               (make-thread
                (lambda ()
                  (with-exception-catcher
                   (lambda (exn)
                     (set! errors (cons (list item exn) errors)))
                   (lambda ()
                     (dynamic-wind
                       (lambda () #!void)
                       (lambda ()
                         (let* ((proc (open-process
                                       (list path: true-path
                                             arguments: '()
                                             stdout-redirection: #f)))
                                (status (process-status proc 15.0 'timeout)))
                           (close-port proc)
                           (unless (eqv? status 0)
                             (error "bad process status" status))))
                       (lambda ()
                         (thread-send fg (list (current-thread) item)))))))
                (list 'worker: item)))
              (loop))))))
      (test-equal 120 completed)
      (test-equal '() errors))))
