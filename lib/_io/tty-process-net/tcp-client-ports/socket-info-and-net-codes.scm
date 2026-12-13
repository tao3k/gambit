(implement-library-type-socket-info)

(define-prim (##socket-info-setup! si)
  (##structure-type-set! si (macro-type-socket-info))
  (##unchecked-structure-set!
   si
   (##net-family-decode (##unchecked-structure-ref si 1 #f #f))
   1
   #f
   #f)
  si)

(define-prim (##tcp-client-socket-info
              port
              prim
              #!optional
              (raise-os-exception? #t))
  (let loop ()
    (let ((result
           (##os-device-tcp-client-socket-info
            (macro-condvar-name
             (or (macro-device-port-wdevice-condvar port)
                 (macro-device-port-rdevice-condvar port)))
            (##eq? prim tcp-client-peer-socket-info))))
      (if (##fixnum? result)

          (if (and (##fx= result ##err-code-EAGAIN)
                   (or (##wait-for-io!
                        (macro-device-port-wdevice-condvar port)
                        (macro-port-wtimeout port))
                       ((macro-port-wtimeout-thunk port))))
              (loop)
              (if raise-os-exception?
                  (##raise-os-io-exception port #f result prim port)
                  result))

          (##socket-info-setup! result)))))

(define-prim (##tcp-client-local-socket-info port)
  (##tcp-client-socket-info port tcp-client-local-socket-info))

(define-prim (tcp-client-local-socket-info port)
  (macro-force-vars (port)
    (macro-check-tcp-client-port port 1 (tcp-client-local-socket-info port)
      (##tcp-client-local-socket-info port))))

(define-prim (tcp-client-self-socket-info port) ;;TODO: deprecated
  (macro-force-vars (port)
    (macro-check-tcp-client-port port 1 (tcp-client-self-socket-info port)
      (##tcp-client-local-socket-info port))))

(define-prim (##tcp-client-peer-socket-info port)
  (##tcp-client-socket-info port tcp-client-peer-socket-info))

(define-prim (tcp-client-peer-socket-info port)
  (macro-force-vars (port)
    (macro-check-tcp-client-port port 1 (tcp-client-peer-socket-info port)
      (##tcp-client-peer-socket-info port))))

(implement-library-type-address-info)

(define-prim (##net-family-encode x)
  (case x
    ((INET)  -1)
    ((INET6) -2)
    (else    x)))

(define-prim (##net-family-decode x)
  (case x
    ((-1) 'INET)
    ((-2) 'INET6)
    (else x)))

(define-prim (##net-socket-type-encode x)
  (case x
    ((STREAM) -1)
    ((DGRAM)  -2)
    ((RAW)    -3)
    (else     x)))

(define-prim (##net-socket-type-decode x)
  (case x
    ((-1) 'STREAM)
    ((-2) 'DGRAM)
    ((-3) 'RAW)
    (else x)))

(define-prim (##net-protocol-encode x)
  (case x
    ((UDP) -1)
    ((TCP) -2)
    (else  x)))

(define-prim (##net-protocol-decode x)
  (case x
    ((-1) 'UDP)
    ((-2) 'TCP)
    (else x)))

(define-prim (##address-info-setup! ai)
  (##structure-type-set! ai (macro-type-address-info))
  (##unchecked-structure-set!
   ai
   (##net-family-decode (##unchecked-structure-ref ai 1 #f #f))
   1
   #f
   #f)
  (##unchecked-structure-set!
   ai
   (##net-socket-type-decode (##unchecked-structure-ref ai 2 #f #f))
   2
   #f
   #f)
  (##unchecked-structure-set!
   ai
   (##net-protocol-decode (##unchecked-structure-ref ai 3 #f #f))
   3
   #f
   #f)
  (##socket-info-setup! (##unchecked-structure-ref ai 4 #f #f))
  ai)

