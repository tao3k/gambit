;;;----------------------------------------------------------------------------

(define-prim (##call-with-current-continuation
              receiver
              #!optional
              (lift1 (macro-absent-obj))
              (lift2 (macro-absent-obj))
              (lift3 (macro-absent-obj))
              #!rest
              others)

  (define-macro (reify-continuation cont)
    `(lambda (#!optional
              (result1 (macro-absent-obj))
              #!rest
              others)
       (##continuation-return-aux
        ,cont
        (cond ((##eq? result1 (macro-absent-obj))
               (##values))
              ((##null? others)
               result1)
              (else
               (##list->values (##cons result1 others)))))))

  (macro-force-vars (receiver)
    (macro-check-procedure
     receiver
     1
     (call-with-current-continuation receiver lift1 lift2 lift3 . others)
     (cond ((##not (##null? others))
            (let ((lifts
                   (##cons lift1
                           (##cons lift2
                                   (##cons lift3
                                           others)))))
              (##continuation-capture
               (lambda (cont)
                 (##apply
                  receiver
                  (##cons (reify-continuation cont) lifts))))))
           ((##not (##eq? lift3 (macro-absent-obj)))
            (##continuation-capture
             (lambda (cont lift1 lift2 lift3)
               (receiver (reify-continuation cont) lift1 lift2 lift3))
             lift1
             lift2
             lift3))
           ((##not (##eq? lift2 (macro-absent-obj)))
            (##continuation-capture
             (lambda (cont lift1 lift2)
               (receiver (reify-continuation cont) lift1 lift2))
             lift1
             lift2))
           ((##not (##eq? lift1 (macro-absent-obj)))
            (##continuation-capture
             (lambda (cont lift1)
               (receiver (reify-continuation cont) lift1))
             lift1))
           (else
            (##continuation-capture
             (lambda (cont)
               (receiver (reify-continuation cont)))))))))

(define call-with-current-continuation ##call-with-current-continuation)
(##global-var-primitive-set! (##make-global-var 'call-with-current-continuation) call-with-current-continuation)

(define call/cc call-with-current-continuation)
(##global-var-primitive-set! (##make-global-var 'call/cc) call/cc)

(define ##initial-dynwind
  '#(0)) ;; only the "level" field is needed

(define-prim (##list->values lst)
  (let loop1 ((x lst) (n 0))
    (if (##pair? x)
        (loop1 (##cdr x) (##fx+ n 1))
        (if (##fx= n 1)
            (##car lst)
            (let ((vals (##make-values n)))
              (let loop2 ((x lst) (i 0))
                (if (and (##pair? x)  ;; double check in case another
                         (##fx< i n)) ;; thread mutates the list
                    (let ((elem (##car x)))
                      (##values-set! vals i elem)
                      (loop2 (##cdr x) (##fx+ i 1)))
                    vals)))))))

(define-prim (##values->list vals #!optional (start 0))
  (if (##values? vals)
      (let loop ((lst '()) (i (##fx- (##values-length vals) 1)))
        (if (##fx< i start)
            lst
            (loop (##cons (##values-ref vals i) lst) (##fx- i 1))))
      (if (##fx= start 0)
          (##list vals)
          '())))

(define-prim (##values
              #!optional
              (val1 (macro-absent-obj))
              (val2 (macro-absent-obj))
              (val3 (macro-absent-obj))
              #!rest
              others)
  (cond ((##eq? val2 (macro-absent-obj))
         (if (##eq? val1 (macro-absent-obj))
             (##values)
             val1))
        ((##eq? val3 (macro-absent-obj))
         (##values val1 val2))
        ((##null? others)
         (##values val1 val2 val3))
        (else
         (##list->values
          (##cons val1 (##cons val2 (##cons val3 others)))))))

(define-prim (values
              #!optional
              (val1 (macro-absent-obj))
              (val2 (macro-absent-obj))
              (val3 (macro-absent-obj))
              #!rest
              others)
  (cond ((##eq? val2 (macro-absent-obj))
         (if (##eq? val1 (macro-absent-obj))
           (##values)
           val1))
        ((##eq? val3 (macro-absent-obj))
         (##values val1 val2))
        ((##null? others)
         (##values val1 val2 val3))
        (else
         (##list->values
          (##cons val1 (##cons val2 (##cons val3 others)))))))

(define-prim (##call-with-values producer consumer)
  (let ((results ;; may get bound to a multiple-values object
         (producer)))
    (if (##not (##values? results))
        (consumer results)
        (let ((len (##values-length results)))
          (cond ((##fx= len 2)
                 (consumer (##values-ref results 0)
                           (##values-ref results 1)))
                ((##fx= len 3)
                 (consumer (##values-ref results 0)
                           (##values-ref results 1)
                           (##values-ref results 2)))
                ((##fx= len 0)
                 (consumer))
                (else
                 (##apply consumer (##values->list results))))))))

(define-prim (call-with-values producer consumer)
  (macro-force-vars (producer consumer)
    (macro-check-procedure producer 1 (call-with-values producer consumer)
      (macro-check-procedure consumer 2 (call-with-values producer consumer)
        (##call-with-values producer consumer)))))

(define-prim (##dynamic-wind before thunk after)
  (##continuation-capture
   (lambda (cont)
     (before)
     (let* ((dynwind
             (macro-denv-dynwind
              (macro-thread-denv (macro-current-thread))))
            (new-dynwind
             (macro-make-dynwind
              (##fx+ (macro-dynwind-level dynwind) 1)
              before
              after
              cont))
            (results ;; may get bound to a multiple-values object
             (macro-dynamic-bind dynwind
              new-dynwind
              thunk)))
       (after)
       results))))

(define-prim (dynamic-wind before thunk after)
  (macro-force-vars (before thunk after)
    (macro-check-procedure before 1 (dynamic-wind before thunk after)
      (macro-check-procedure thunk 2 (dynamic-wind before thunk after)
        (macro-check-procedure after 3 (dynamic-wind before thunk after)
          (##dynamic-wind before thunk after))))))

(define-prim (##procedure->continuation proc)
  (##declare (not interrupts-enabled))
  (##closure-ref proc 1))

(define-prim ##thread-save!
  (##first-argument
   (lambda (proc #!rest args)
     (##declare (not interrupts-enabled))
     (##thread-save! (lambda (thread) (##apply proc (##cons thread args)))))))

(define-prim ##thread-restore!
  (##first-argument
   (lambda (thread proc #!rest args)
     (##declare (not interrupts-enabled))
     (##thread-restore! thread (lambda () (##apply proc args))))))

(define-prim (continuation? obj)
  (##continuation? obj))

(define-prim (##continuation-capture-aux receiver lift1 lift2 lift3 others)
  (##declare (not interrupts-enabled))
  (cond ((##eq? lift1 (macro-absent-obj))
         (##continuation-capture receiver))
        ((##eq? lift2 (macro-absent-obj))
         (##continuation-capture receiver lift1))
        ((##eq? lift3 (macro-absent-obj))
         (##continuation-capture receiver lift1 lift2))
        ((##null? others)
         (##continuation-capture receiver lift1 lift2 lift3))
        (else
         (let ((lifts
                (##cons lift1
                        (##cons lift2
                                (##cons lift3
                                        others)))))
           (##continuation-capture
            (lambda (cont)
              (##apply receiver (##cons cont lifts))))))))

(define-prim (##continuation-capture
              receiver
              #!optional
              (lift1 (macro-absent-obj))
              (lift2 (macro-absent-obj))
              (lift3 (macro-absent-obj))
              #!rest
              others)
  (##continuation-capture-aux receiver lift1 lift2 lift3 others))

(define-prim (continuation-capture
              receiver
              #!optional
              (lift1 (macro-absent-obj))
              (lift2 (macro-absent-obj))
              (lift3 (macro-absent-obj))
              #!rest
              others)
  (macro-check-procedure receiver 1 (continuation-capture receiver lift1 lift2 lift3 . others)
    (##continuation-capture-aux receiver lift1 lift2 lift3 others)))

(define-prim ##continuation-graft-no-winding
  (##first-argument
   (lambda (cont
            proc
            #!optional
            (arg1 (macro-absent-obj))
            (arg2 (macro-absent-obj))
            (arg3 (macro-absent-obj))
            #!rest
            others)
     (##declare (not interrupts-enabled))
     (cond ((##eq? arg1 (macro-absent-obj))
            (##continuation-graft-no-winding cont proc))
           ((##eq? arg2 (macro-absent-obj))
            (##continuation-graft-no-winding cont proc arg1))
           ((##eq? arg3 (macro-absent-obj))
            (##continuation-graft-no-winding cont proc arg1 arg2))
           ((##null? others)
            (##continuation-graft-no-winding cont proc arg1 arg2 arg3))
           (else
            (let ((args
                   (##cons arg1
                           (##cons arg2
                                   (##cons arg3
                                           others)))))
              (##continuation-graft-no-winding cont ##apply proc args)))))))

(define-prim ##continuation-return-no-winding
  (##first-argument
   (lambda (cont results)
     (##declare (not interrupts-enabled))
     (##continuation-return-no-winding cont results))))

(define-prim (##continuation-unwind-wind src dst continue)

  (define (unwind-src src dst continue) ;; src level > dst level
    (define (after-done)
      (let ((new-src (macro-dynwind-parent src)))
        (cond ((##fx< (macro-dynwind-level dst)
                      (macro-dynwind-level new-src))
               (unwind-src new-src dst continue))
              ((and (##not (##eq? new-src dst))
                    (##fx< 0 (macro-dynwind-level new-src)))
               (unwind-src-wind-dst new-src dst continue))
              (else
               (continue)))))
    (if (macro-dynwind-mutex-guard? src)
        (begin
          (##dynamic-env-bind
           (macro-denv-set (macro-thread-denv (macro-current-thread))
                           dynwind
                           (macro-dynwind-cont src))
           (lambda ()
             (##mutex-unlock-defer! (macro-dynwind-before src))))
          (after-done))
        (##continuation-graft-no-winding
         (macro-dynwind-cont src)
         (lambda ()
           ((macro-dynwind-after src))
           (after-done)))))

  (define (wind-dst src dst continue) ;; src level < dst level
    (let* ((new-dst (macro-dynwind-parent dst))
           (new-continue
            (if (macro-dynwind-mutex-guard? dst)
                (lambda ()
                  (##mutex-lock-defer! (macro-dynwind-before dst))
                  (continue))
                (lambda ()
                  (##continuation-graft-no-winding
                   (macro-dynwind-cont dst)
                   (lambda ()
                     ((macro-dynwind-before dst))
                     (continue)))))))
      (cond ((##fx< (macro-dynwind-level src)
                    (macro-dynwind-level new-dst))
             (wind-dst src new-dst new-continue))
            ((and (##not (##eq? src new-dst))
                  (##fx< 0 (macro-dynwind-level new-dst)))
             (unwind-src-wind-dst src new-dst new-continue))
            (else
             (new-continue)))))

  (define (unwind-src-wind-dst src dst continue) ;; src level = dst level
    (define (after-done)
      (let* ((new-src (macro-dynwind-parent src))
             (new-dst (macro-dynwind-parent dst))
             (new-continue
              (if (macro-dynwind-mutex-guard? dst)
                  (lambda ()
                    (##mutex-lock-defer! (macro-dynwind-before dst))
                    (continue))
                  (lambda ()
                    (##continuation-graft-no-winding
                     (macro-dynwind-cont dst)
                     (lambda ()
                       ((macro-dynwind-before dst))
                       (continue)))))))
        (if (and (##not (##eq? new-src new-dst))
                 (##not (##fx= (macro-dynwind-level new-src) 0)))
          (unwind-src-wind-dst
           new-src
           new-dst
           (lambda () (new-continue)))
          (new-continue))))
    (if (macro-dynwind-mutex-guard? src)
        (begin
          (##dynamic-env-bind
           (macro-denv-set (macro-thread-denv (macro-current-thread))
                           dynwind
                           (macro-dynwind-cont src))
           (lambda ()
             (##mutex-unlock-defer! (macro-dynwind-before src))))
          (after-done))
        (##continuation-graft-no-winding
         (macro-dynwind-cont src)
         (lambda ()
           ((macro-dynwind-after src))
           (after-done)))))

  (let ((src-level
         (macro-dynwind-level src))
        (dst-level
         (macro-dynwind-level dst)))
    (cond ((##fx< dst-level src-level)
           (unwind-src src dst continue))
          ((##fx< src-level dst-level)
           (wind-dst src dst continue))
          (else
           (unwind-src-wind-dst src dst continue)))))

(define-prim (##continuation-graft-aux cont proc arg1 arg2 arg3 others)

  (##declare (not interrupts-enabled))

  (define (continue)
    (cond ((##eq? arg1 (macro-absent-obj))
           (##continuation-graft-no-winding cont proc))
          ((##eq? arg2 (macro-absent-obj))
           (##continuation-graft-no-winding cont proc arg1))
          ((##eq? arg3 (macro-absent-obj))
           (##continuation-graft-no-winding cont proc arg1 arg2))
          ((##null? others)
           (##continuation-graft-no-winding cont proc arg1 arg2 arg3))
          (else
           (let ((args
                  (##cons arg1
                          (##cons arg2
                                  (##cons arg3
                                          others)))))
             (##continuation-graft-no-winding cont ##apply proc args)))))

  (let* ((src
          (macro-denv-dynwind
           (macro-thread-denv (macro-current-thread))))
         (dst
          (macro-denv-dynwind
           (macro-continuation-denv cont))))
    (if (or (##eq? src dst) ;; check common case (same dynamic-wind context)
            (and (##fx= (macro-dynwind-level src) 0)
                 (##fx= (macro-dynwind-level dst) 0)))
        (continue)
        (##continuation-unwind-wind src dst (lambda () (continue))))))

(define-prim (##continuation-graft
              cont
              proc
              #!optional
              (arg1 (macro-absent-obj))
              (arg2 (macro-absent-obj))
              (arg3 (macro-absent-obj))
              #!rest
              others)
  (##continuation-graft-aux cont proc arg1 arg2 arg3 others))

(define-prim (continuation-graft
              cont
              proc
              #!optional
              (arg1 (macro-absent-obj))
              (arg2 (macro-absent-obj))
              (arg3 (macro-absent-obj))
              #!rest
              others)
  (macro-check-continuation cont 1 (continuation-graft cont proc arg1 arg2 arg3 . others)
    (macro-check-procedure proc 2 (continuation-graft cont proc arg1 arg2 arg3 . others)
      (##continuation-graft-aux cont proc arg1 arg2 arg3 others))))

(define-prim (##continuation-return-aux cont results)

  (##declare (not interrupts-enabled))

  (define (continue)
    (##continuation-return-no-winding cont results))

  (let* ((src
          (macro-denv-dynwind
           (macro-thread-denv (macro-current-thread))))
         (dst
          (macro-denv-dynwind
           (macro-continuation-denv cont))))
    (if (or (##eq? src dst) ;; check common case (same dynamic-wind context)
            (and (##fx= (macro-dynwind-level src) 0)
                 (##fx= (macro-dynwind-level dst) 0)))
        (continue)
        (##continuation-unwind-wind src dst (lambda () (continue))))))

(define-prim (##continuation-return
              cont
              #!optional
              (result1 (macro-absent-obj))
              #!rest
              others)
  (##continuation-return-aux
   cont
   (cond ((##eq? result1 (macro-absent-obj))
          (##values))
         ((##null? others)
          result1)
         (else
          (##list->values (##cons result1 others))))))

(define-prim (continuation-return
              cont
              #!optional
              (result1 (macro-absent-obj))
              #!rest
              others)
  (macro-check-continuation cont 1 (continuation-return cont result1 . others)
   (##continuation-return-aux
    cont
    (cond ((##eq? result1 (macro-absent-obj))
           (##values))
          ((##null? others)
           result1)
          (else
           (##list->values (##cons result1 others)))))))

