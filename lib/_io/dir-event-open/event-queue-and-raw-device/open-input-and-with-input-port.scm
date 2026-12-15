
(define-prim (##open-input-file path-or-settings)
  (##open-file-generic
   (macro-direction-in)
   #t
   (lambda (port resolved-path) port)
   open-input-file
   path-or-settings))

(define-prim (open-input-file path-or-settings)
  (macro-force-vars (path-or-settings)
    (##open-input-file path-or-settings)))

(define-prim (open-binary-input-file path-or-settings)
  (##open-file-generic
   (macro-direction-in)
   #t
   (lambda (port resolved-path) port)
   open-binary-input-file
   path-or-settings))

(define-prim (##open-output-file path-or-settings)
  (##open-file-generic
   (macro-direction-out)
   #t
   (lambda (port resolved-path) port)
   open-output-file
   path-or-settings))

(define-prim (open-output-file path-or-settings)
  (macro-force-vars (path-or-settings)
    (##open-output-file path-or-settings)))

(define-prim (open-binary-output-file path-or-settings)
  (##open-file-generic
   (macro-direction-out)
   #t
   (lambda (port resolved-path) port)
   open-binary-output-file
   path-or-settings))

(define-prim (##call-with-input-file path-or-settings proc)
  (##open-file-generic
   (macro-direction-in)
   #t
   (lambda (port resolved-path)
     (let ((results ;; may get bound to a multiple-values object
            (proc port)))
       (##close-port port)
       results))
   call-with-input-file
   path-or-settings
   proc))

(define-prim (call-with-input-file path-or-settings proc)
  (macro-force-vars (path-or-settings proc)
    (macro-check-procedure
      proc
      2
      (call-with-input-file path-or-settings proc)
      (##call-with-input-file path-or-settings proc))))

(define-prim (##call-with-output-file path-or-settings proc)
  (##open-file-generic
   (macro-direction-out)
   #t
   (lambda (port resolved-path)
     (let ((results ;; may get bound to a multiple-values object
            (proc port)))
       (##force-output port)
       (##close-port port)
       results))
   call-with-output-file
   path-or-settings
   proc))

(define-prim (call-with-output-file path-or-settings proc)
  (macro-force-vars (path-or-settings proc)
    (macro-check-procedure
      proc
      2
      (call-with-output-file path-or-settings proc)
      (##call-with-output-file path-or-settings proc))))

(define-prim (##with-input-from-file path-or-settings thunk)
  (##open-file-generic
   (macro-direction-in)
   #t
   (lambda (port resolved-path)
     (let ((results ;; may get bound to a multiple-values object
            (macro-dynamic-bind input-port port thunk)))
       (##close-port port)
       results))
   with-input-from-file
   path-or-settings
   thunk))

(define-prim (with-input-from-file path-or-settings thunk)
  (macro-force-vars (path-or-settings thunk)
    (macro-check-procedure
      thunk
      2
      (with-input-from-file path-or-settings thunk)
      (##with-input-from-file path-or-settings thunk))))

(define-prim (##with-output-to-file path-or-settings thunk)
  (##open-file-generic
   (macro-direction-out)
   #t
   (lambda (port resolved-path)
     (let ((results ;; may get bound to a multiple-values object
            (macro-dynamic-bind output-port port thunk)))
       (##force-output port)
       (##close-port port)
       results))
   with-output-to-file
   path-or-settings
   thunk))

(define-prim (with-output-to-file path-or-settings thunk)
  (macro-force-vars (path-or-settings thunk)
    (macro-check-procedure
      thunk
      2
      (with-output-to-file path-or-settings thunk)
      (##with-output-to-file path-or-settings thunk))))

;;;----------------------------------------------------------------------------

(define-prim (##call-with-port port proc)
  (let ((results ;; may get bound to a multiple-values object
         (proc port)))
    (##close-port port)
    results))

(define-prim (call-with-port port proc)
  (macro-force-vars (port proc)
    (macro-check-port port 1 (call-with-port port proc)
      (macro-check-procedure proc 2 (call-with-port port proc)
        (##call-with-port port proc)))))

(define-prim (##with-input-from-port port thunk)
  (macro-dynamic-bind input-port port thunk))

(define-prim (with-input-from-port port thunk)
  (macro-force-vars (port thunk)
    (macro-check-input-port port 1 (with-input-from-port port thunk)
      (macro-check-procedure thunk 2 (with-input-from-port port thunk)
        (##with-input-from-port port thunk)))))
