;;;----------------------------------------------------------------------------

(define-prim (##dynamic-env-bind denv thunk)
  (##declare (not interrupts-enabled))
  (let* ((current-thread
          (macro-current-thread))
         (old-denv
          (macro-thread-denv current-thread)))
    (macro-thread-denv-set! current-thread denv)
    (let ((x (macro-env-param-val (macro-denv-local denv))))
      (macro-thread-denv-cache1-set! current-thread x)
      (macro-thread-denv-cache2-set! current-thread x)
      (macro-thread-denv-cache3-set! current-thread x)
      (let* ((results ; may get bound to a multiple-values object
              (thunk))
             (current-thread
              (macro-current-thread)))
        (macro-thread-denv-set! current-thread old-denv)
        (let ((x (macro-env-param-val (macro-denv-local old-denv))))
          (macro-thread-denv-cache1-set! current-thread x)
          (macro-thread-denv-cache2-set! current-thread x)
          (macro-thread-denv-cache3-set! current-thread x)
          results)))))

;;;----------------------------------------------------------------------------

;;; List and vector utilities.

(define-prim (##assq-cdr obj lst) ;; TODO: move elsewhere
  (let loop ((x lst))
    (if (##pair? x)
        (let ((couple (##car x)))
          (if (##eq? obj (##cdr couple))
              couple
              (loop (##cdr x))))
        #f)))

(define-prim (##assq obj lst) ;; TODO: move elsewhere
  (let loop ((x lst))
    (if (##pair? x)
        (let ((couple (##car x)))
          (if (##eq? obj (##car couple))
              couple
              (loop (##cdr x))))
        #f)))

(define-prim (##append-reverse! lst tail)
  (let loop ((prev tail) (curr lst))
    (if (##pair? curr)
        (let ((next (##cdr curr)))
          (##set-cdr! curr prev)
          (loop curr next))
        prev)))

(define-prim (##reverse! lst)
  (##append-reverse! lst '()))

(define-prim (##vector-last vect)
  (##vector-ref vect (##fx- (##vector-length vect) 1)))

;;;----------------------------------------------------------------------------

;;; Interrupt system.

(macro-case-target

 ((C)

(define-prim (##disable-interrupts!)
  (##declare (not interrupts-enabled))
  (##c-code "___EXT(___disable_interrupts_pstate) (___ps); ___RESULT = ___VOID;"))

(define-prim (##enable-interrupts!)
  (##declare (not interrupts-enabled))
  (##c-code "___EXT(___enable_interrupts_pstate) (___ps); ___RESULT = ___VOID;"))

(define-prim (##sync-op-interrupt!)

  (##declare (not interrupts-enabled))

  (##c-code #<<end-of-code

   ___FRAME_STORE_RA(___R0)
   ___W_ALL

   service_sync_op (___PSPNC);

   ___R_ALL
   ___SET_R0(___FRAME_FETCH_RA)

   ___RESULT = ___VOID;

end-of-code
))

(define-prim (##interrupt-handler)

  (##declare (not interrupts-enabled))

  (let loop ()
    (let ((id
           (##c-code
            "___RESULT = ___EXT(___service_interrupts_pstate) (___ps);")))
      (if id
          (let ((handler
                 (or (##vector-ref ##interrupt-vector id)
                     (lambda () (##void)))))

            ;; As an optimization, tail-call the handler when there
            ;; are no other interrupts pending.

            (if (##c-code "___RESULT = ___BOOLEAN(___fp < ___PTR_LOAD_ACQUIRE(&___ps->stack_trip));")
                (begin
                  (handler)
                  (loop))
                (handler)))))))

(define ##interrupt-vector
  (##vector ##sync-op-interrupt! #f #f #f #f #f #f))

(define-prim (##interrupt-vector-set! code handler)
  (##declare (not interrupts-enabled))
  (##vector-set! ##interrupt-vector code handler)
  (##void))

;;;----------------------------------------------------------------------------

;; The heartbeat is used to implement preemptive multithreading by
;; generating interrupts at regular intervals. The procedure
;; (##set-heartbeat-interval! seconds) sets the heartbeat
;; interrupt interval to the time closest to "seconds" seconds (a
;; flonum value). If "seconds" is negative, the heartbeat interrupt is
;; turned off.  If "seconds" is zero, the smallest possible interval
;; is used.  The procedure (##get-heartbeat-interval! u64vect i) is
;; used to retrieve the current heartbeat interval.

(define-prim (##get-heartbeat-interval! floats i)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___F64VECTORSET(___ARG1,
                   ___ARG2,
                   ___get_heartbeat_interval ());

   ___RESULT = ___VOID;

end-of-code

   floats
   i))

(define-prim (##set-heartbeat-interval! seconds)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___set_heartbeat_interval (___F64UNBOX(___ARG1));

   ___RESULT = ___VOID;

end-of-code

   seconds))

;;;----------------------------------------------------------------------------

;; High-level interrupts are handled by the Scheme thread scheduler on a
;; specific processor.

(define-prim (##raise-high-level-interrupt processor-id intr)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___processor_state ps =
     ___PSTATE_FROM_PROCESSOR_ID(___INT(___ARG1),
                                 ___VMSTATE_FROM_PSTATE(___ps));

   ___raise_high_level_interrupt_pstate (ps, ___ARG2);

   ___RESULT = ___VOID;

end-of-code

   processor-id
   intr))

(define-prim (##get-next-high-level-interrupt)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___RESULT = ___get_next_high_level_interrupt_pstate (___ps);

end-of-code
  ))

))

;;;----------------------------------------------------------------------------

;; Argument list transformation used when some exceptions are raised.

(define-prim (##argument-list-remove-absent! lst tail)
  (let loop ((lst1 tail)
             (lst2 #f)
             (lst3 lst))
    (if (##pair? lst3)
      (let ((val (##car lst3)))
        (if (##eq? val (macro-absent-obj))
          (loop lst1
                lst2
                (##cdr lst3))
          (loop (if lst2
                  (begin
                    (##set-cdr! lst2 lst3)
                    lst1)
                  lst3)
                lst3
                (##cdr lst3))))
      (begin
        (if lst2
          (##set-cdr! lst2 tail))
        lst1))))

(define-prim (##argument-list-remove-absent-keys! lst)
  (let loop ((lst1 #f)
             (lst2 #f)
             (lst3 lst))
    (if (and (##pair? lst3) (##keyword? (##car lst3)))
      (let ((val (##cadr lst3)))
        (if (##eq? val (macro-absent-obj))
          (loop lst1
                lst2
                (##cddr lst3))
          (loop (if lst2
                  (begin
                    (##set-cdr! lst2 lst3)
                    lst1)
                  lst3)
                (##cdr lst3)
                (##cddr lst3))))
      (let ((tail (if (##pair? lst3) (##car lst3) '())))
        (if lst2
          (begin
            (##set-cdr! lst2 tail)
            lst1)
          tail)))))

(define-prim (##argument-list-fix-rest-param! lst)
  (let loop ((curr #f) (next lst))
    (let ((tail (##cdr next)))
      (if (##pair? tail)
        (loop next tail)
        (if curr
          (begin
            (##set-cdr! curr (##car next))
            lst)
          (##car next))))))

(define-prim (##extract-procedure-and-arguments proc args val1 val2 val3 cont)
  (cond ((##null? proc)
         (cont (##car args)
               (##argument-list-remove-absent!
                (##argument-list-fix-rest-param! (##cdr args))
                '())
               val1
               val2
               val3))
        ((##pair? proc)
         (cont (##car proc)
               (##argument-list-remove-absent!
                args
                (##argument-list-remove-absent-keys! (##cdr proc)))
               val1
               val2
               val3))
        (else
         (cont proc
               (##argument-list-remove-absent! args '())
               val1
               val2
               val3))))

;;;----------------------------------------------------------------------------

;;; Implementation of exceptions.

(implement-library-type-type-exception)

(define-prim (##raise-type-exception arg-num type-id proc args)
  (##extract-procedure-and-arguments
   proc
   args
   arg-num
   type-id
   #f
   (lambda (procedure arguments arg-num type-id dummy)
     (macro-raise
      (macro-make-type-exception procedure arguments arg-num type-id)))))

(implement-library-type-heap-overflow-exception)

(implement-library-type-stack-overflow-exception)

(macro-case-target

 ((C)

(define-prim (##raise-heap-overflow-exception)
  (##declare (not interrupts-enabled))
  (##with-no-result-expected
   (lambda ()
     (macro-raise
      (macro-make-constant-heap-overflow-exception)))))

(define-prim (##raise-stack-overflow-exception)
  (##declare (not interrupts-enabled))
  (##with-no-result-expected
   (lambda ()
     (macro-raise
      (macro-make-constant-stack-overflow-exception)))))
))

(macro-case-target

 ((C js python)

(implement-library-type-nonprocedure-operator-exception)

(define-prim (##apply-global-with-procedure-check-nary gv . args)
  (##declare (not interrupts-enabled))
  (##apply-with-procedure-check (##global-var-ref gv) args))

(define-prim (##apply-with-procedure-check-nary oper . args)
  (##declare (not interrupts-enabled))
  (##apply-with-procedure-check oper args))

(define-prim (##apply-with-procedure-check oper args)
  (##declare (not interrupts-enabled))
  (macro-force-vars (oper)
    (if (##procedure? oper)
      (##apply oper args)
      (##raise-nonprocedure-operator-exception oper args #f #f))))

(define-prim (##raise-nonprocedure-operator-exception oper args code rte)
  (##declare (not interrupts-enabled))
  (macro-raise
   (macro-make-nonprocedure-operator-exception oper args code rte)))

(implement-library-type-wrong-number-of-arguments-exception)

(define-prim (##raise-wrong-number-of-arguments-exception-nary proc . args)
  (##declare (not interrupts-enabled))
  (##raise-wrong-number-of-arguments-exception proc args))

(define-prim (##raise-wrong-number-of-arguments-exception proc args)
  (##declare (not interrupts-enabled))
  (macro-raise
   (macro-make-wrong-number-of-arguments-exception proc args)))

(implement-library-type-wrong-number-of-values-exception)

(define-prim (##raise-wrong-number-of-values-exception vals)
  (##declare (not interrupts-enabled))
  (macro-raise
   (macro-make-wrong-number-of-values-exception vals)))

(implement-library-type-keyword-expected-exception)

(define-prim (##raise-keyword-expected-exception-nary proc . args)
  (##declare (not interrupts-enabled))
  (##raise-keyword-expected-exception proc args))

(define-prim (##raise-keyword-expected-exception proc args)
  (##declare (not interrupts-enabled))
  (macro-raise
   (macro-make-keyword-expected-exception proc args)))

(implement-library-type-unknown-keyword-argument-exception)

(define-prim (##raise-unknown-keyword-argument-exception-nary proc . args)
  (##declare (not interrupts-enabled))
  (##raise-unknown-keyword-argument-exception proc args))

(define-prim (##raise-unknown-keyword-argument-exception proc args)
  (##declare (not interrupts-enabled))
  (macro-raise
   (macro-make-unknown-keyword-argument-exception proc args)))

(implement-library-type-os-exception)

(define-prim (##raise-os-exception message code proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   message
   code
   #f
   (lambda (procedure arguments message code dummy)
     (macro-raise
      (cond ((##fx= code ##err-code-ENOENT)
             (macro-make-no-such-file-or-directory-exception procedure arguments))
            ((##fx= code ##err-code-EEXIST)
             (macro-make-file-exists-exception procedure arguments))
            ((##fx= code ##err-code-EACCES)
             (macro-make-permission-denied-exception procedure arguments))
            (else
             (macro-make-os-exception procedure arguments message code)))))))

(implement-library-type-no-such-file-or-directory-exception)

(define-prim (##raise-no-such-file-or-directory-exception proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   #f
   #f
   #f
   (lambda (procedure arguments dummy1 dummy2 dummy3)
     (macro-raise
      (macro-make-no-such-file-or-directory-exception
       procedure
       arguments)))))

(implement-library-type-file-exists-exception)

(define-prim (##raise-file-exists-exception proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   #f
   #f
   #f
   (lambda (procedure arguments dummy1 dummy2 dummy3)
     (macro-raise
      (macro-make-file-exists-exception
       procedure
       arguments)))))

(implement-library-type-permission-denied-exception)

(define-prim (##raise-permission-denied-exception proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   #f
   #f
   #f
   (lambda (procedure arguments dummy1 dummy2 dummy3)
     (macro-raise
      (macro-make-permission-denied-exception
       procedure
       arguments)))))
))

(implement-library-type-cfun-conversion-exception)

(implement-library-type-sfun-conversion-exception)

(implement-library-type-multiple-c-return-exception)

(implement-library-type-wrong-processor-c-return-exception)

(implement-library-type-number-of-arguments-limit-exception)

(macro-case-target

 ((C)

(define-prim (##raise-cfun-conversion-exception-nary code message proc . args)
  (##declare (not interrupts-enabled))
  (macro-raise
   (macro-make-cfun-conversion-exception proc args code message)))

(define-prim (##raise-sfun-conversion-exception code message proc)
  (##declare (not interrupts-enabled))
  (macro-raise
   (macro-make-sfun-conversion-exception proc '() code message)))

(define-prim (##raise-multiple-c-return-exception)
  (##declare (not interrupts-enabled))
  (macro-raise
   (macro-make-constant-multiple-c-return-exception)))

(define-prim (##raise-wrong-processor-c-return-exception)
  (##declare (not interrupts-enabled))
  (macro-raise
   (macro-make-constant-wrong-processor-c-return-exception)))

(define ##c-return-on-other-processor-hook #f)

(define-prim (##c-return-on-other-processor-hook-set! x)
  (set! ##c-return-on-other-processor-hook x))

(define-prim (##c-return-on-other-processor val id)
  (##declare (not interrupts-enabled))
  (let ((proc ##c-return-on-other-processor-hook))
    (if (##procedure? proc)
        (begin
          (proc id)
          val)
        (##raise-wrong-processor-c-return-exception))))

(define-prim (##raise-number-of-arguments-limit-exception proc args)
  (##declare (not interrupts-enabled))
  (macro-raise
   (macro-make-number-of-arguments-limit-exception proc args)))

))

;;; Shared acquire-ordered vector slot read (pairs with ##vector-cas! on SMP).

(macro-case-target
 ((c C)
  (cond-expand
   (enable-smp
    (define-prim (##vector-ref-acquire vect i)
      (##c-code
       "___RESULT = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2)));"
       vect
       i))
    (define-prim (##btq-owner-acquire node)
      (##c-code
       "___RESULT = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___BTQ_OWNER_FIELD(___ARG1)));"
       node)))
   (else
    (define-prim (##vector-ref-acquire vect i)
      (##vector-ref vect i))
    (define-prim (##btq-owner-acquire node)
      (##unchecked-structure-ref node 8 #f #f)))))
 (else
  (define-prim (##vector-ref-acquire vect i)
    (##vector-ref vect i))
  (define-prim (##btq-owner-acquire node)
    (##unchecked-structure-ref node 8 #f #f))))

;;; Unified lazy blocking mutex (safe to define before _thread.scm initializes;
;;; avoids busy-spin CAS locks and guarantees strict-priority -:p1 progress).

(define ##threading-ready-box (##vector #f))

(define-prim (##threading-ready-set!)
  (##vector-cas! ##threading-ready-box 0 #t #f)
  (##void))

(define-prim (##make-lazy-mutex name)
  (##vector #f name))

(define-prim (##lazy-mutex-get cell)
  (let ((mut (##vector-ref-acquire cell 0)))
    (or mut
        (let* ((fresh (##make-mutex (##vector-ref cell 1)))
               (prev (##vector-cas! cell 0 fresh #f)))
          (if (##eq? prev #f) fresh prev)))))

(define-prim (##with-lazy-mutex cell thunk)
  (if (##vector-ref-acquire ##threading-ready-box 0)
      (##with-mutex (##lazy-mutex-get cell) thunk)
      (thunk)))

;;; Implementation of promises.
;;; Fast path for resolved promises is a single lock-free acquire load of slot0.
;;; Metadata transitions (publish and delay-force child absorption) serialize
;;; briefly under ##promise-state-mutex while user thunks ALWAYS run unlocked
;;; with interrupts enabled (R7RS reentrant, zero spin-yield, zero ABA, depth <= 1).

(define ##promise-state-mutex (##make-lazy-mutex 'promise-state))

(define-prim (##force-out-of-line promise)

  (define (load-slot0 state)
    (##vector-ref-acquire state 0))

  (define (load-slot1 state)
    (##vector-ref-acquire state 1))

  (define (extract-thunk token)
    (if (##pair? token)
        (##car token)
        token))

  (define (find-root-state state)
    (let loop ((cur state))
      (if (##not (##eq? (load-slot0 cur) cur))
          cur
          (let ((t (load-slot1 cur)))
            (if (and (##vector? t) (##not (##eq? t cur)))
                (loop t)
                cur)))))

  (define (compress-promise-obj! p target)
    (if (##not (##eq? (##promise-state p) target))
        (##promise-state-set! p target)))

  (define (compress-promise! target)
    (compress-promise-obj! promise target))

  (define (inspect-state s)
    (let ((fast-v (load-slot0 s)))
      (if (##not (##eq? fast-v s))
          (begin
            (compress-promise! s)
            (##cons 'done fast-v))
          (##with-lazy-mutex
           ##promise-state-mutex
           (lambda ()
             (let* ((r (find-root-state s))
                    (v (load-slot0 r)))
               (if (##not (##eq? v r))
                   (begin
                     (compress-promise! r)
                     (##cons 'done v))
                   (begin
                     (compress-promise! r)
                     (##cons r (load-slot1 r))))))))))

  (define (commit-value! r1 expected-token val)
    (##with-lazy-mutex
     ##promise-state-mutex
     (lambda ()
       (let* ((r (find-root-state r1))
              (v (load-slot0 r)))
         (cond ((##not (##eq? v r))
                (compress-promise! r)
                (##cons 'done v))
               ((and (##eq? r r1) (##eq? (load-slot1 r1) expected-token))
                (##vector-cas! r1 0 val r1)
                (##vector-cas! r1 1 #f expected-token)
                (compress-promise! r1)
                (##cons 'done val))
               (else
                (compress-promise! r)
                (##cons r (load-slot1 r))))))))

  (define (absorb-child! r1 expected-token result1)
    (##with-lazy-mutex
     ##promise-state-mutex
     (lambda ()
       (let* ((r (find-root-state r1))
              (v (load-slot0 r)))
         (cond ((##not (##eq? v r))
                (compress-promise! r)
                (##cons 'done v))
               ((##not (and (##eq? r r1) (##eq? (load-slot1 r1) expected-token)))
                (compress-promise! r)
                (##cons r (load-slot1 r)))
               (else
                (let ((r2 (find-root-state (##promise-state result1))))
                  (if (##eq? r2 r1)
                      (##cons r1 expected-token)
                      (let ((v2 (load-slot0 r2)))
                        (if (##not (##eq? v2 r2))
                            (begin
                              (##vector-cas! r1 0 v2 r1)
                              (##vector-cas! r1 1 #f expected-token)
                              (compress-promise! r1)
                              (##cons 'done v2))
                            (let* ((t2 (load-slot1 r2))
                                   (new-token (##cons (extract-thunk t2) #f)))
                              ;; Forward r2 -> r1 and install a fresh token so
                              ;; shared compiled closures never ABA-alias.
                              (##vector-cas! r2 1 r1 t2)
                              (##vector-cas! r1 1 new-token expected-token)
                              (compress-promise-obj! result1 r1)
                              (compress-promise! r1)
                              (##cons r1 new-token))))))))))))

  (let loop ((step (inspect-state (##promise-state promise))))
    (if (##eq? (##car step) 'done)
        (##cdr step)
        (let* ((r1 (##car step))
               (expected-token (##cdr step))
               (result1 ((extract-thunk expected-token))))
          (if (##not (##promise? result1))
              (loop (commit-value! r1 expected-token result1))
              (loop (absorb-child! r1 expected-token result1)))))))

;;;----------------------------------------------------------------------------

;;; Jobs.

(cond-expand
 (enable-smp

  (macro-case-target
   ((C)
    (##define-macro (macro-jobs-load jobs)
      `(##c-code
        "___RESULT = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___FIX(0))));"
        ,jobs)))
   (else
    (##define-macro (macro-jobs-load jobs)
      `(##vector-ref ,jobs 0))))

  (define-prim (##make-jobs)
    (##vector '()))

  (define-prim (##add-job-at-tail! jobs job)
    (let loop ()
      (let* ((cur (macro-jobs-load jobs))
             (next
              (let snoc ((lst cur))
                (if (##pair? lst)
                    (##cons (##car lst) (snoc (##cdr lst)))
                    (##cons job '())))))
        (if (##not (##eq? (##vector-cas! jobs 0 next cur) cur))
            (loop)))))

  (define-prim (##add-job! jobs job)
    (let loop ()
      (let* ((cur (macro-jobs-load jobs))
             (next (##cons job cur)))
        (if (##not (##eq? (##vector-cas! jobs 0 next cur) cur))
            (loop)))))

  (define-prim (##execute-jobs! jobs)
    (let loop ((lst (macro-jobs-load jobs)))
      (if (##pair? lst)
          (begin
            ((##car lst))
            (loop (##cdr lst))))))

  (define-prim (##execute-and-clear-jobs! jobs)
    (let ((lst
           (let loop ()
             (let ((cur (macro-jobs-load jobs)))
               (if (##eq? (##vector-cas! jobs 0 '() cur) cur)
                   cur
                   (loop))))))
      (let exec ((l lst))
        (if (##pair? l)
            (begin
              ((##car l))
              (exec (##cdr l)))))))

  (define-prim (##clear-jobs! jobs)
    (let loop ()
      (let ((cur (macro-jobs-load jobs)))
        (if (##not (##eq? (##vector-cas! jobs 0 '() cur) cur))
            (loop))))
    (##void)))

 (else

  (define-prim (##make-jobs)
    (macro-make-fifo))

  (define-prim (##add-job-at-tail! jobs job)
    (macro-fifo-insert-at-tail! jobs job))

  (define-prim (##add-job! jobs job)
    (macro-fifo-insert-at-head! jobs job))

  (define-prim (##execute-jobs! jobs)
    (let loop ((lst (macro-fifo->list jobs)))
      (if (##pair? lst)
        (begin
          ((##car lst))
          (loop (##cdr lst))))))

  (define-prim (##execute-and-clear-jobs! jobs)
    (let loop ((lst (macro-fifo-remove-all! jobs)))
      (if (##pair? lst)
        (begin
          ((##car lst))
          (loop (##cdr lst))))))

  (define-prim (##clear-jobs! jobs)
    (macro-fifo-remove-all! jobs)
    (##void))))

;;;----------------------------------------------------------------------------

;;; Garbage collection.

