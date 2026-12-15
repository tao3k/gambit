
(define-prim (open-process path-or-settings)
  (macro-force-vars (path-or-settings)
    (##open-process path-or-settings)))

(define-prim (##open-input-process path-or-settings)
  (##open-process-generic
   (macro-direction-in)
   #t
   (lambda (port) port)
   open-input-process
   path-or-settings))

(define-prim (open-input-process path-or-settings)
  (macro-force-vars (path-or-settings)
    (##open-input-process path-or-settings)))

(define-prim (##open-output-process path-or-settings)
  (##open-process-generic
   (macro-direction-out)
   #t
   (lambda (port) port)
   open-output-process
   path-or-settings))

(define-prim (open-output-process path-or-settings)
  (macro-force-vars (path-or-settings)
    (##open-output-process path-or-settings)))

(define-prim (##call-with-input-process path-or-settings proc)
  (##open-process-generic
   (macro-direction-in)
   #t
   (lambda (port)
     (let ((results ;; may get bound to a multiple-values object
            (proc port)))
       (##close-port port)
       (##process-status port) ;; wait for process to terminate
       results))
   call-with-input-process
   path-or-settings
   proc))

(define-prim (call-with-input-process path-or-settings proc)
  (macro-force-vars (path-or-settings proc)
    (macro-check-procedure
      proc
      2
      (call-with-input-process path-or-settings proc)
      (##call-with-input-process path-or-settings proc))))

(define-prim (##call-with-output-process path-or-settings proc)
  (##open-process-generic
   (macro-direction-out)
   #t
   (lambda (port)
     (let ((results ;; may get bound to a multiple-values object
            (proc port)))
       (##force-output port)
       (##close-port port)
       (##process-status port) ;; wait for process to terminate
       results))
   call-with-output-process
   path-or-settings
   proc))

(define-prim (call-with-output-process path-or-settings proc)
  (macro-force-vars (path-or-settings proc)
    (macro-check-procedure
      proc
      2
      (call-with-output-process path-or-settings proc)
      (##call-with-output-process path-or-settings proc))))

(define-prim (##with-input-from-process path-or-settings thunk)
  (##open-process-generic
   (macro-direction-in)
   #t
   (lambda (port)
     (let ((results ;; may get bound to a multiple-values object
            (macro-dynamic-bind input-port port thunk)))
       (##close-port port)
       (##process-status port) ;; wait for process to terminate
       results))
   with-input-from-process
   path-or-settings
   thunk))

(define-prim (with-input-from-process path-or-settings thunk)
  (macro-force-vars (path-or-settings thunk)
    (macro-check-procedure
      thunk
      2
      (with-input-from-process path-or-settings thunk)
      (##with-input-from-process path-or-settings thunk))))

(define-prim (##with-output-to-process path-or-settings thunk)
  (##open-process-generic
   (macro-direction-out)
   #t
   (lambda (port)
     (let ((results ;; may get bound to a multiple-values object
            (macro-dynamic-bind output-port port thunk)))
       (##force-output port)
       (##close-port port)
       (##process-status port) ;; wait for process to terminate
       results))
   with-output-to-process
   path-or-settings
   thunk))

(define-prim (with-output-to-process path-or-settings thunk)
  (macro-force-vars (path-or-settings thunk)
    (macro-check-procedure
      thunk
      2
      (with-output-to-process path-or-settings thunk)
      (##with-output-to-process path-or-settings thunk))))

(define-prim (##process-pid port)
  (##os-device-process-pid (##port-device port)))

(define-prim (process-pid port)
  (macro-force-vars (port)
    (macro-check-process-port
      port
      1
      (process-pid port)
      (##process-pid port))))

(define-prim (##process-status
              port
              #!optional
              (absrel-timeout (macro-absent-obj))
              (timeout-val (macro-absent-obj)))

  (define (err)
    (##raise-unterminated-process-exception
     port
     process-status
     port
     timeout-val))
  (let ((timeout
         (if (##eq? absrel-timeout (macro-absent-obj))
             #t
             (macro-time-point
              (##timeout->time absrel-timeout)))))
    (let loop ()
      (if (##wait-for-io!
           (macro-device-port-event-condvar port)
           timeout)

          ;; ##wait-for-io! returned before timeout
          (let ((result (##os-device-process-status (##port-device port))))
            (cond ((##not result)
                   ;; the process is not yet terminated, so wait some more
                   (loop))
                  ((##fx< result 0)
                   (##raise-os-io-exception port #f result process-status port))
                  (else
                   result)))

          ;; timeout expired
          (if (##eq? timeout-val (macro-absent-obj))
              (err)
              timeout-val)))))

(define-prim (process-status
              port
              #!optional
              (absrel-timeout (macro-absent-obj))
              (timeout-val (macro-absent-obj)))
  (macro-force-vars (port absrel-timeout)
    (macro-check-process-port
      port
      1
      (process-status port absrel-timeout timeout-val)
      (if (or (##eq? absrel-timeout (macro-absent-obj))
              (macro-absrel-time-or-false? absrel-timeout))
          (##process-status port absrel-timeout timeout-val)
          (##fail-check-absrel-time-or-false
           2
           process-status
           port
           absrel-timeout
           timeout-val)))))

