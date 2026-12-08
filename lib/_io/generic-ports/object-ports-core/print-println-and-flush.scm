
(macro-case-target

 ((C js python)

(define-prim (##print
              #!key (port (macro-current-output-port))
              #!rest body)
  (##print-aux body port))

(define-prim (print
              #!key (port (macro-absent-obj))
              #!rest body)
  (macro-force-vars (port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-output-port)
               port)))
      (macro-check-character-output-port p 2 (print port: p . body)
        (##print-aux body p)))))

(define-prim (##println
              #!key (port (macro-current-output-port))
              #!rest body)
  (##print-aux body port)
  (##newline port))

(define-prim (println
              #!key (port (macro-absent-obj))
              #!rest body)
  (macro-force-vars (port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-output-port)
               port)))
      (macro-check-character-output-port p 2 (println port: p . body)
        (begin
          (##print-aux body p)
          (##newline p))))))

))

(define-prim (##newline1 port)
  (##declare (not interrupts-enabled))
  ((macro-object-port-newline port) port))

(define-prim (##newline0)
  (##newline1 (macro-current-output-port)))

(define-prim (##newline
              #!optional
              (port (macro-absent-obj)))
  (if (##eq? port (macro-absent-obj))
      (##newline0)
      (##newline1 port)))

(define-prim (newline
              #!optional
              (port (macro-absent-obj)))
  (macro-force-vars (port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-output-port)
               port)))
      (macro-check-object-output-port p 1 (newline p)
        (##newline p)))))

(define-prim (##flush-input-buffering port)
  (##declare (not interrupts-enabled))
  (macro-character-port-peek-eof?-set! port #f)
  (macro-character-port-rlo-set! port (macro-character-port-rhi port))
  (if (macro-byte-input-port? port)
      (macro-byte-port-rlo-set! port (macro-byte-port-rhi port)))
  (##void))

(define-prim (##force-output
              #!optional
              (port (macro-current-output-port))
              (level (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  ((macro-object-port-force-output port)
   port
   (if (##eq? level (macro-absent-obj)) 0 level)
   force-output
   port
   level
   (macro-absent-obj)
   (macro-absent-obj)))

(define-prim (##force-output-catching-exceptions port)

  ;; Ignoring exceptions helps avoid infinite loops when forcing the
  ;; output of predefined ports at program exit (for example the
  ;; disk might be full while forcing stdout redirected to a file
  ;; and an attempt to write an error message on stdout for this
  ;; exception would also raise an exception).
  ;; Also avoid installing exception catcher when thread system
  ;; is not yet initialized.

  (if (macro-current-thread)
      (##with-exception-catcher
       (lambda (e) #f)
       (lambda ()
         (##force-output port)))))

(define-prim (force-output
              #!optional
              (port (macro-absent-obj))
              (level (macro-absent-obj)))
  (macro-force-vars (port level)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-output-port)
               port)))
      (macro-check-object-output-port
        p
        1
        (force-output p level)
        (if (##eq? level (macro-absent-obj))
            (##force-output p)
            (macro-check-index-range-incl
              level
              2
              0
              2
              (force-output p level)
              (##force-output p level)))))))

(define-prim (flush-output-port
              #!optional
              (port (macro-absent-obj)))
  (macro-force-vars (port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-output-port)
               port)))
      (macro-check-object-output-port
        p
        1
        (flush-output-port p)
        (##force-output p)))))

