;;;----------------------------------------------------------------------------

;; Implementation of UDP ports.

(macro-case-target

 ((C)

(implement-check-type-udp-port)
(define-fail-check-type udp-input-port 'udp-input-port)
(define-fail-check-type udp-output-port 'udp-output-port)

(define-prim (##make-udp-psettings
              settings
              fail
              succeed)

  (define allowed-settings
    '(address:
      port-number:
      local-address:
      local-port-number:
      direction:))

  (##make-psettings
   (macro-direction-inout)
   allowed-settings
   settings
   fail
   succeed))

(define-prim (##make-udp-port device id psettings)
  (let* ((direction
          (macro-psettings-direction psettings))
         (mutex
          (macro-make-port-mutex))
         (rkind
          (if (##fx= direction (macro-direction-out))
              (macro-none-kind)
              (macro-udp-kind)))
         (wkind
          (if (##fx= direction (macro-direction-in))
              (macro-none-kind)
              (macro-udp-kind)))
         (roptions
          0)
         (rtimeout
          #t)
         (rtimeout-thunk
          #f)
         (woptions
          0)
         (wtimeout
          #t)
         (wtimeout-thunk
          #f)
         (rdevice-condvar
          (and (##not (##fx= rkind (macro-none-kind)))
               (##make-io-condvar-for-reading device)))
         (wdevice-condvar
          (and (##not (##fx= wkind (macro-none-kind)))
               (##make-io-condvar-for-writing device))))

    (define (name port)

      ;; It is assumed that the thread **does not** have exclusive
      ;; access to the port.

      (##declare (not interrupts-enabled))

      id)

    (define (wait port direction)

      ;; It is assumed that the thread **does not** have exclusive
      ;; access to the port.

      (##declare (not interrupts-enabled))
      (if (##fx= direction (macro-direction-in))

        (##wait-for-io!
         (macro-udp-port-rdevice-condvar port)
         (macro-port-rtimeout port))

        (##wait-for-io!
         (macro-udp-port-wdevice-condvar port)
         (macro-port-wtimeout port))))

    (define (close port prim arg1)

      ;; It is assumed that the thread **does not** have exclusive
      ;; access to the port.

      (##declare (not interrupts-enabled))

      (macro-port-mutex-lock! port) ;; get exclusive access to port

      (let ((result
             (##close-device
              port
              (macro-udp-port-rdevice-condvar port)
              (macro-udp-port-wdevice-condvar port)
              prim)))
        (macro-port-mutex-unlock! port)
        (if (##fixnum? result)
            (##raise-os-io-exception port #f result prim arg1)
            result)))

    (define (set-rtimeout port timeout thunk)

      ;; It is assumed that the thread **does not** have exclusive
      ;; access to the port.

      (##declare (not interrupts-enabled))

      (macro-port-mutex-lock! port) ;; get exclusive access to port

      (macro-port-rtimeout-set! port timeout)
      (macro-port-rtimeout-thunk-set! port thunk)
      (##condvar-signal-no-reschedule!
       (macro-udp-port-rdevice-condvar port)
       #t)
      (macro-port-mutex-unlock! port)
      (##void))

    (define (set-wtimeout port timeout thunk)

      ;; It is assumed that the thread **does not** have exclusive
      ;; access to the port.

      (##declare (not interrupts-enabled))

      (macro-port-mutex-lock! port) ;; get exclusive access to port

      (macro-port-wtimeout-set! port timeout)
      (macro-port-wtimeout-thunk-set! port thunk)
      (##condvar-signal-no-reschedule!
       (macro-udp-port-wdevice-condvar port)
       #t)
      (macro-port-mutex-unlock! port)
      (##void))

    (define (read-datum port re)

      ;; It is assumed that the thread **does not** have exclusive
      ;; access to the port.

      (##declare (not interrupts-enabled))

      (##udp-read-subu8vector #f #f #f port read #!eof))

    (define (write-datum port obj we)

      ;; It is assumed that the thread **does not** have exclusive
      ;; access to the port.

      (##declare (not interrupts-enabled))

      (macro-check-u8vector
        obj
        1
        (write obj port)
        (##udp-write-subu8vector obj #f #f port write)))

    (define (newline port)

      ;; It is assumed that the thread **does not** have exclusive
      ;; access to the port.

      (##declare (not interrupts-enabled))

      (##void))

    (define (force-output port level prim arg1 arg2 arg3 arg4)

      ;; It is assumed that the thread **does not** have exclusive
      ;; access to the port.

      (##declare (not interrupts-enabled))

      (##void))

    (let ((port
           (macro-make-udp-port
            mutex
            rkind
            wkind
            name
            wait
            close
            roptions
            rtimeout
            rtimeout-thunk
            set-rtimeout
            woptions
            wtimeout
            wtimeout-thunk
            set-wtimeout
            #f ;; io-exception-handler
            read-datum
            write-datum
            newline
            force-output
            rdevice-condvar
            wdevice-condvar
            #f ;; latest-source
            )))
      (if rdevice-condvar
        (##io-condvar-port-set! rdevice-condvar port))
      (if wdevice-condvar
        (##io-condvar-port-set! wdevice-condvar port))
      port)))

(define-prim (##open-udp
              raise-os-exception?
              cont
              prim
              port-number-or-address-or-settings)

  (define (psettings->options psettings)
    0)

  (define (fail)
    (##fail-check-exact-integer-or-string-or-settings 1 prim port-number-or-address-or-settings))

  (##make-udp-psettings
   (cond ((##eq? port-number-or-address-or-settings (macro-absent-obj))
          '())
         ((##fixnum? port-number-or-address-or-settings)
          (##list 'local-port-number: port-number-or-address-or-settings))
         ((##string? port-number-or-address-or-settings)
          (##list 'local-address: port-number-or-address-or-settings))
         (else
          port-number-or-address-or-settings))
   fail
   (lambda (psettings)

     (define (stage1)
       (let ((local-address-or-host
              (macro-psettings-local-address psettings)))
         (if (##string? local-address-or-host)
             (let ((info (##host-info local-address-or-host #f)))
               (if (##fixnum? info)
                   (if raise-os-exception?
                       (##raise-os-exception #f info prim port-number-or-address-or-settings)
                       (cont info))
                 (stage2 (##car (macro-host-info-addresses info)))))
             (stage2 local-address-or-host))))

     (define (stage2 local-address)
       (let ((address-or-host
              (macro-psettings-address psettings)))
         (if (##string? address-or-host)
             (let ((info (##host-info address-or-host #f)))
               (if (##fixnum? info)
                   (if raise-os-exception?
                       (##raise-os-exception #f info prim port-number-or-address-or-settings)
                       (cont info))
                 (stage3 local-address
                         (##car (macro-host-info-addresses info)))))
             (stage3 local-address
                     address-or-host))))

     (define (stage3 local-address address)
       (let* ((local-port-number
               (macro-psettings-local-port-number psettings))
              (port-number
               (macro-psettings-port-number psettings))
              (local-a
               (if (##null? local-address)
                   (macro-localhost) ;; default local-address to localhost
                   local-address))
              (local-pn
               (if (##null? local-port-number)
                   #f ;; default to automatically assigned port number
                   local-port-number))
              (device
               (##os-device-udp-open
                local-a
                local-pn
                (psettings->options psettings))))
         (if (##fixnum? device)
             (if raise-os-exception?
                 (##raise-os-exception #f device prim port-number-or-address-or-settings)
                 (cont device))

             (let ((result (##os-device-udp-socket-info device #f)))
               (if (##fixnum? result)

                   (##raise-os-exception #f result prim port-number-or-address-or-settings)

                   (let* ((info
                           (##socket-info-setup! result))
                          (a
                           (macro-socket-info-address info))
                          (pn
                           (macro-socket-info-port-number info))
                          (port
                           (##make-udp-port
                            device
                            (##list 'udp
                                    (or a "*")
                                    pn)
                            psettings)))

                     (let ((wdevice-condvar
                            (macro-udp-port-wdevice-condvar port)))
                       (if wdevice-condvar
                           (##os-device-udp-destination-set!
                            wdevice-condvar
                            (if (##null? address)
                                (or a (macro-localhost))
                                address)
                            (if (##null? port-number)
                                pn
                                port-number))))

                     (cont port)))))))

     (stage1))))

(define-prim (open-udp
              #!optional
              (port-number-or-address-or-settings (macro-absent-obj)))
  (##open-udp
   #t
   (lambda (port) port)
   open-udp
   port-number-or-address-or-settings))

(define-prim (##udp-read-subu8vector u8vect start end port prim eof)

  (##declare (not interrupts-enabled))

  (define (err code)

    ;; signal an error

    (macro-port-mutex-unlock! port)
    (if u8vect
        (##raise-os-io-exception port #f code prim u8vect start end port)
        (##raise-os-io-exception port #f code prim port)))

  (macro-port-mutex-lock! port) ;; get exclusive access to port

  (let loop ()
    (let ((result
           (##os-device-udp-read-subu8vector
            (macro-udp-port-rdevice-condvar port)
            u8vect
            start
            end)))

      (if (and (##fixnum? result) (##fx< result 0))

          ;; the read caused an error

          (cond ((##fx= result ##err-code-EINTR)

                 ;; the read was interrupted, so try again

                 (loop))

                ((##fx= result ##err-code-EAGAIN)

                 ;; the read would block, so wait and then try again

                 (macro-port-mutex-unlock! port)
                 (let ((continue?
                        (or (##wait-for-io!
                             (macro-udp-port-rdevice-condvar port)
                             (macro-port-rtimeout port))
                            ((macro-port-rtimeout-thunk port)))))
                   (if continue?
                       (begin
                         (macro-port-mutex-lock! port) ;; regain access to port
                         (loop))
                       eof)))

                (else

                 (err result)))

          (begin
            (macro-port-mutex-unlock! port)
            result)))))

(define-prim (udp-read-subu8vector
              u8vect
              start
              end
              #!optional
              (port (macro-absent-obj)))
  (macro-force-vars (u8vect start end port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-input-port)
               port)))
    (macro-check-u8vector
      u8vect
      1
      (udp-read-subu8vector u8vect start end port)
      (macro-check-mutable
        u8vect
        1
        (udp-read-subu8vector u8vect start end port)
        (macro-check-index-range-incl
          start
          2
          0
          (##u8vector-length u8vect)
          (udp-read-subu8vector u8vect start end port)
          (macro-check-index-range-incl
            end
            3
            start
            (##u8vector-length u8vect)
            (udp-read-subu8vector u8vect start end port)
            (macro-check-udp-input-port
              p
              4
              (udp-read-subu8vector u8vect start end port)
              (##udp-read-subu8vector u8vect start end p udp-read-subu8vector #f)))))))))

(define-prim (##udp-read-u8vector port)
  (##udp-read-subu8vector #f #f #f port udp-read-u8vector #f))

(define-prim (udp-read-u8vector
              #!optional
              (port (macro-absent-obj)))
  (macro-force-vars (port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-input-port)
               port)))
      (macro-check-udp-input-port
        p
        1
        (udp-read-u8vector port)
        (##udp-read-u8vector p)))))

(define-prim (##udp-socket-info source port prim)

  (macro-port-mutex-lock! port) ;; get exclusive access to port

  (let ((result
         (##os-device-udp-socket-info
          (macro-condvar-name
           (or (macro-udp-port-rdevice-condvar port)
               (macro-udp-port-wdevice-condvar port)))
          source)))

    (if (##fixnum? result)

        (begin
          (macro-port-mutex-unlock! port)
          (##raise-os-io-exception port #f result prim port))

        (let ((info
               (cond ((##eq? result #f) ;; no message received yet
                      result)
                     ((##eq? result #t) ;; same address as last time
                      ;; return last socket info
                      (macro-udp-port-latest-source port))
                     (else
                      (let ((info (##socket-info-setup! result)))
                        (if source
                            (begin
                              ;; new address... remember for next time
                              (macro-udp-port-latest-source-set! port info)))
                        info)))))
          (macro-port-mutex-unlock! port)
          info))))

(define-prim (##udp-local-socket-info port)
  (##udp-socket-info #f port udp-local-socket-info))

(define-prim (udp-local-socket-info
              #!optional
              (port (macro-absent-obj)))
  (macro-force-vars (port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-input-port)
               port)))
      (macro-check-udp-port
        p
        1
        (udp-local-socket-info port)
        (##udp-local-socket-info p)))))

(define-prim (##udp-source-socket-info port)
  (##udp-socket-info #t port udp-source-socket-info))

(define-prim (udp-source-socket-info
              #!optional
              (port (macro-absent-obj)))
  (macro-force-vars (port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-input-port)
               port)))
      (macro-check-udp-input-port
        p
        1
        (udp-source-socket-info port)
        (##udp-source-socket-info p)))))

(define-prim (##udp-socket-receive-buffer-size port)

  (macro-port-mutex-lock! port) ;; get exclusive access to port

  (let ((result
         (##os-device-udp-socket-receive-buffer-size
          (macro-condvar-name
           (or (macro-udp-port-rdevice-condvar port)
               (macro-udp-port-wdevice-condvar port))))))

    (macro-port-mutex-unlock! port)
    result))

(define-prim (##udp-socket-send-buffer-size port)

  (macro-port-mutex-lock! port) ;; get exclusive access to port

  (let ((result
         (##os-device-udp-socket-send-buffer-size
          (macro-condvar-name
           (or (macro-udp-port-rdevice-condvar port)
               (macro-udp-port-wdevice-condvar port))))))

    (macro-port-mutex-unlock! port)
    result))

(define-prim (##udp-write-subu8vector u8vect start end port prim)

  (##declare (not interrupts-enabled))

  (define (err code)

    ;; signal an error

    (macro-port-mutex-unlock! port)
    (if start
        (##raise-os-io-exception port #f code prim u8vect start end port)
        (##raise-os-io-exception port #f code prim u8vect port)))

  (macro-port-mutex-lock! port) ;; get exclusive access to port

  (let loop ()
    (let ((result
           (##os-device-udp-write-subu8vector
            (macro-udp-port-wdevice-condvar port)
            u8vect
            start
            end)))

      (if (and (##fixnum? result) (##fx< result 0))

          ;; the write caused an error

          (cond ((##fx= result ##err-code-EINTR)

                 ;; the write was interrupted, so try again

                 (loop))

                ((##fx= result ##err-code-EAGAIN)

                 ;; the write would block, so wait and then try again

                 (macro-port-mutex-unlock! port)
                 (let ((continue?
                        (or (##wait-for-io!
                             (macro-udp-port-wdevice-condvar port)
                             (macro-port-wtimeout port))
                            ((macro-port-wtimeout-thunk port)))))
                   (if continue?
                       (begin
                         (macro-port-mutex-lock! port) ;; regain access to port
                         (loop))
                       #f)))

                (else

                 (err result)))

          (begin
            (macro-port-mutex-unlock! port)
            result)))))

(define-prim (##udp-write-u8vector u8vect port)
  (##udp-write-subu8vector
   u8vect
   0
   (##u8vector-length u8vect)
   port
   udp-write-u8vector))

(define-prim (udp-write-u8vector
              u8vect
              #!optional
              (port (macro-absent-obj)))
  (macro-force-vars (u8vect port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-output-port)
               port)))
    (macro-check-u8vector
      u8vect
      1
      (udp-write-u8vector u8vect port)
      (macro-check-udp-output-port
        p
        2
        (udp-write-u8vector u8vect port)
        (##udp-write-u8vector u8vect p))))))

(define-prim (udp-write-subu8vector
              u8vect
              start
              end
              #!optional
              (port (macro-absent-obj)))
  (macro-force-vars (u8vect start end port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-output-port)
               port)))
    (macro-check-u8vector
      u8vect
      1
      (udp-write-subu8vector u8vect start end port)
      (macro-check-index-range-incl
        start
        2
        0
        (##u8vector-length u8vect)
        (udp-write-subu8vector u8vect start end port)
        (macro-check-index-range-incl
          end
          3
          start
          (##u8vector-length u8vect)
          (udp-write-subu8vector u8vect start end port)
          (macro-check-udp-output-port
            p
            4
            (udp-write-subu8vector u8vect start end port)
            (##udp-write-subu8vector
             u8vect
             start
             end
             port
             udp-write-subu8vector))))))))

(define-prim (udp-destination-set!
              address
              port-number
              #!optional
              (port (macro-absent-obj)))

  (macro-force-vars (address port-number port)
    (let ()

      (define (stage1)
        (if (##string? address)
            (let ((info (##host-info address #f)))
              (if (##fixnum? info)
                  (##raise-os-exception #f info udp-destination-set! address port-number port)
                  (stage2 (##car (macro-host-info-addresses info)))))
            (stage2 address)))

      (define (stage2 address)
        (macro-check-index-range-incl
          port-number
          2
          0
          65535
          (udp-destination-set! address port-number port)
          (let ((p
                 (if (##eq? port (macro-absent-obj))
                     (macro-current-output-port)
                     port)))
            (macro-check-udp-output-port
              p
              3
              (udp-destination-set! address port-number port)
              (let ((code
                     (##os-device-udp-destination-set!
                      (macro-udp-port-wdevice-condvar p)
                      address
                      port-number)))
                (if (##fx< code 0)
                    (##raise-os-exception #f code udp-destination-set! address port-number port)
                    (##void)))))))

      (stage1))))

))

