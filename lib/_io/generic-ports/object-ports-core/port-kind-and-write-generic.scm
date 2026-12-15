;;;----------------------------------------------------------------------------

;;; Implementation of generic object port procedures.

(define-prim (##port-of-kind? obj kind)
  (##declare (not interrupts-enabled))
  (and (macro-port? obj)
       (##fx= (##fxand (##port-kind obj) kind) kind)))

(define-prim (##port-kind port)
  (##declare (not interrupts-enabled))
  (let ((rkind (macro-port-rkind port)))
    (if (##fx= rkind (macro-none-kind))
        (macro-port-wkind port)
        rkind)))

(define-prim (##port-device port)
  (##declare (not interrupts-enabled))
  (if (##fx= (macro-port-rkind port) (macro-none-kind))
      (let ((wdevice-condvar (macro-device-port-wdevice-condvar port)))
        (macro-condvar-name wdevice-condvar))
      (let ((rdevice-condvar (macro-device-port-rdevice-condvar port)))
        (macro-condvar-name rdevice-condvar))))

(define-prim (##port-name port)
  (##declare (not interrupts-enabled))
  ((macro-port-name port) port))

(define-prim (##port-name-set! port name)
  (##declare (not interrupts-enabled))
  (macro-port-name-set! port (lambda (port) name)))

(define-prim (##read
              #!optional
              (port (macro-current-input-port)))

  (##declare (not interrupts-enabled))

  (if (macro-character-input-port? port)

      (let ()

        (define (read-with-cont port read-cont)
          (let* ((noop
                  (lambda (re x) x)) ;; do not wrap datum
                 (re
                  (##make-readenv
                   port
                   (macro-character-port-input-readtable port)
                   noop
                   noop
                   #f
                   '()
                   read-cont)))
            ((macro-object-port-read-datum port) port re)))

        (let ((handler (macro-port-io-exception-handler port)))
          (if (##procedure? handler) ;; optimization: only capture continuation when using custom exception handler
              (##continuation-capture
               (lambda (read-cont)
                 (read-with-cont port read-cont)))
              (read-with-cont port #f))))

      ((macro-object-port-read-datum port) port #f)))

(define-prim (read
              #!optional
              (port (macro-absent-obj)))
  (macro-force-vars (port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-input-port)
               port)))
      (macro-check-object-input-port p 1 (read p)
        (##read p)))))

(define-prim (##write-generic-to-character-port style port rt force? limit obj)

  (##declare (not interrupts-enabled))

  (let* ((sharing-allowed?
          (macro-readtable-sharing-allowed? rt))
         (mt1
          (and (if (##eq? sharing-allowed? 'default)
                   (or (##eq? style 'write-shared)
                       (##eq? style 'write)
                       (##eq? style 'display)
                       (##eq? style 'pretty-print))
                   sharing-allowed?)
               (##make-marktable))))

    (define (make-we style mt)
      (##make-writeenv
       style
       port
       rt
       mt
       force?
       (##output-port-width port)
       0
       0
       0
       limit
       (or (macro-readtable-max-unescaped-char rt)
           (##integer->char (##output-port-max-char-code port)))))

    (let* ((mt2
            (and mt1
                 (let ((we1 (make-we 'mark mt1)))
                   ((macro-object-port-write-datum port) port obj we1)
                   (let* ((seen
                           (macro-marktable-seen mt1))
                          (mask
                           ;; only use labels for cycles, unless sharing matters
                           (##fxior
                            seen
                            (if (if (##eq? sharing-allowed? 'default)
                                    (##eq? style 'write-shared)
                                    sharing-allowed?)
                                (##fxand
                                 (macro-not-part-of-a-cycle-and-is-shared)
                                 (macro-part-of-a-cycle))
                                (macro-part-of-a-cycle)))))
                     (if (##fx= -1 mask)
                         #f
                         (begin
                           (macro-marktable-mask-set! mt1 mask)
                           mt1))))))
           (we2
            (make-we style mt2)))
      ((macro-object-port-write-datum port) port obj we2)
      (##fx- limit (macro-writeenv-limit we2)))))

(define-prim (##write-with-style
              obj
              port
              max-length
              force?
              style)
  (if (macro-character-output-port? port)
      (begin
        (##write-generic-to-character-port
         style
         port
         (macro-character-port-output-readtable port)
         force?
         max-length
         obj)
        (##void))
      ((macro-object-port-write-datum port) port obj #f)))
