;;;----------------------------------------------------------------------------

;;; Program startup and exit.

(macro-case-target

 ((C)

;; Single-winner latch for VM termination: prevents two SMP processors from
;; concurrently calling ___propagate_error (which would race OP_VM_RESIZE in
;; ___cleanup() on processor 0 against OP_PROCESSOR_0_THROW_ERROR from another
;; processor whose ___BEGIN_TRY catcher has already unwound).
(define ##exiting-box (##vector #f))

(define-prim (##exit-with-err-code-no-cleanup err-code)
  (if (##eq? (##vector-cas! ##exiting-box 0 #t #f) #f)
      (##c-code #<<end-of-code

   ___propagate_error (___PSP ___ARG1);
   ___RESULT = ___VOID; /* never reached */

end-of-code

       err-code)
      ;; If this is an idle SMP worker processor (no current Scheme thread),
      ;; return immediately to the idle scheduler loop so OP_VM_RESIZE during
      ;; ___cleanup() can join it cleanly without touching Scheme mutexes or
      ;; condvars from a threadless processor.
      (if (##not (macro-current-thread))
          (##void)
          ;; Block (never spin-yield) so a high-priority loser cannot starve a
          ;; lower-priority winner on single-processor or oversubscribed runs.
          (let* ((mut (##make-mutex 'exiting-park))
                 (cv (##make-condvar 'exiting-park)))
            (let park ()
              (##mutex-lock! mut)
              (##mutex-signal-and-condvar-wait! mut cv #t)
              (park))))))

))

(define ##exit-jobs (##make-jobs))

;;; (##add-exit-job! thunk) can be called to add a job to
;;; do when the program exits.  (##clear-exit-jobs!) clears the jobs.

(define-prim (##add-exit-job! thunk)
  (##add-job! ##exit-jobs thunk))

(define-prim (##clear-exit-jobs!)
  (##clear-jobs! ##exit-jobs))

(define ##cleaning-up? #f)
;; Blocking exit-cleanup synchronization:
;;   ##exit-cleanup-state is #f (idle) -> owner thread (in progress) -> 'done.
;; Competing callers block on a condition variable (never spin-yield) so a
;; higher-priority exiter never starves a lower-priority cleanup owner.
(define ##exit-cleanup-sync-box (##vector #f))
(define ##exit-cleanup-state #f)

(define-prim (##exit-cleanup-sync)
  (let ((pair (##vector-ref-acquire ##exit-cleanup-sync-box 0)))
    (or pair
        (let* ((fresh (##cons (##make-mutex 'exit-cleanup)
                              (##make-condvar 'exit-cleanup)))
               (prev (##vector-cas! ##exit-cleanup-sync-box 0 fresh #f)))
          (if (##eq? prev #f) fresh prev)))))

(define-prim (##exit-cleanup)
  (if (and (macro-current-thread)
           (##vector? ##exit-cleanup-sync-box)
           (##procedure? ##make-mutex)
           (##procedure? ##make-condvar))
      (let* ((self (or (macro-current-thread) 'in-progress))
             (sync (##exit-cleanup-sync))
             (mut (##car sync))
             (cv (##cdr sync))
             (role
              (let ((held #f))
                (##dynamic-wind
                 (lambda ()
                   (##declare (not interrupts-enabled))
                   (##mutex-lock! mut)
                   (set! held #t))
                 (lambda ()
                   (##declare (not interrupts-enabled))
                   (let wait ()
                     (cond ((##eq? ##exit-cleanup-state #f)
                            (set! ##exit-cleanup-state self)
                            'owner)
                           ((##eq? ##exit-cleanup-state self)
                            ;; Recursive exit by cleanup owner: proceed without self-deadlock.
                            'recursive)
                           ((##eq? ##exit-cleanup-state 'done)
                            ;; Cleanup already finished.
                            'done)
                           (else
                            ;; Block on completion condvar until owner publishes 'done.
                            (let ()
                              (##declare (not interrupts-enabled))
                              (set! held #f)
                              (##mutex-signal-and-condvar-wait! mut cv #t))
                            (let ()
                              (##declare (not interrupts-enabled))
                              (##mutex-lock! mut)
                              (set! held #t))
                            (wait)))))
                 (lambda ()
                   (##declare (not interrupts-enabled))
                   (if held
                       (begin
                         (set! held #f)
                         (##mutex-unlock! mut))))))))
        (if (##eq? role 'owner)
            ;; Unique cleanup owner: always publish 'done and broadcast on normal
            ;; return, exception, or non-local unwind so blocked waiters wake up.
            (##dynamic-wind
             (lambda () (##void))
             (lambda ()
               (set! ##cleaning-up? #t)
               (##execute-and-clear-jobs! ##exit-jobs)
               (##execute-final-wills!))
             (lambda ()
               (##with-mutex
                mut
                (lambda ()
                  (set! ##exit-cleanup-state 'done)
                  (##condvar-signal! cv #t)))))))
      (if (##not ##cleaning-up?)
          (begin
            (set! ##cleaning-up? #t)
            (if (##vector? ##exit-jobs)
                (##execute-and-clear-jobs! ##exit-jobs))
            (##execute-final-wills!)))))

(define-prim (##exit-with-err-code err-code)
  (##exit-cleanup)
  (##exit-with-err-code-no-cleanup err-code))

(define-prim (##exit #!optional (status (macro-EXIT-CODE-OK)))
  (##exit-with-err-code (##fx+ status 1)))

(define-prim (##exit-abruptly #!optional (status (macro-EXIT-CODE-SOFTWARE)))
  (##exit-with-err-code-no-cleanup (##fx+ status 1)))

(define-prim (##exit-with-exception exc)
  (##exit (macro-EXIT-CODE-SOFTWARE)))

(define-prim (##intr-terminate-handler-set! handler)
  (##interrupt-vector-set! 1 handler)) ;; ___INTR_TERMINATE

(define ##feature-intr-terminate
  (##intr-terminate-handler-set! ##exit-abruptly))

(macro-case-target
 ((C)
  ##feature-intr-terminate)
 (else))

;;;----------------------------------------------------------------------------

(define-prim (##first-argument arg1 #!optional arg2 arg3 #!rest others)
  arg1)

(define-prim (##with-no-result-expected thunk)
  (##declare (not interrupts-enabled))
  (##first-argument (thunk))) ;; force nontail-call to thunk

(define-prim (##with-no-result-expected-toplevel thunk)
  (##declare (not interrupts-enabled))
  (##first-argument (thunk))) ;; force nontail-call to thunk

(define-prim (##dead-end)
  (##declare (interrupts-enabled))
  (##dead-end)) ;; endless loop

(define-prim (dead-end)
  (##dead-end)) ;; endless loop

(define-prim (##poll-point) ;; TODO: add a corresponding inlined primitive
  (##declare (interrupts-enabled) (not inline)) ;; make sure the poll point is generated
  (define (dummy) (##void))
  (dummy))

(define-prim (poll-point) ;; TODO: add a corresponding inlined primitive
  (##declare (interrupts-enabled) (not inline)) ;; make sure the poll point is generated
  (define (dummy) (##void))
  (dummy))

;;;----------------------------------------------------------------------------

;;; Version information.

(define-prim&proc (system-version)

  (##define-macro (comp-version)
    (c#compiler-version))

  (comp-version))

(define ##os-system-version-string-saved
  (let ()

    (##define-macro (comp-system-version-string)
      (system-version-string))

    (macro-case-target
     ((C)
      (or ((c-lambda () char-string "___return(___STAMP_VERSION);"))
          (comp-system-version-string)))
     (else
      (comp-system-version-string)))))

(define-prim&proc (system-version-string)
  ##os-system-version-string-saved)

(define ##os-system-type-saved
  (let ()

    (define (str-list->sym-list lst)
      (if (##null? lst)
          '()
          (##cons (##make-interned-symbol (##car lst))
                  (str-list->sym-list (##cdr lst)))))

    (macro-case-target
     ((C)
      (str-list->sym-list
       ((c-lambda ()
                  nonnull-char-string-list
          "___os_system_type"))))
     (else
      '(unknown system type)))))

(define-prim&proc (system-type)
  ##os-system-type-saved)

(define ##os-system-type-string-saved
  (macro-case-target
   ((C)
    ((c-lambda ()
               nonnull-char-string
      "___os_system_type_string")))
   (else
    "unknown-system-type")))

(define-prim&proc (system-type-string)
  ##os-system-type-string-saved)

(define ##os-configure-command-string-saved
  (let ()

    (##define-macro (comp-configure-command-string)
      (configure-command-string))

    (macro-case-target
     ((C)
      ((c-lambda ()
                 nonnull-char-string
        "___os_configure_command_string")))
     (else
      (comp-configure-command-string)))))

(define-prim&proc (configure-command-string)
  ##os-configure-command-string-saved)

(define ##system-stamp-saved
  (let ()

    (##define-macro (comp-system-stamp)
      (system-stamp))

    (macro-case-target
     ((C)
      ((c-lambda ()
                 unsigned-int64
        "___return(___U64_add_U64_U64
                   (___U64_mul_UM32_UM32 (___STAMP_YMD, 1000000),
                    ___U64_from_UM32 (___STAMP_HMS)));")))
     (else
      (comp-system-stamp)))))

(define-prim&proc (system-stamp)
  ##system-stamp-saved)

;;;----------------------------------------------------------------------------

;;; Structure support.

;; For bootstraping purposes the type of type objects must be
;; explicitly constructed.  It is as though the following form had
;; been used:
;;
;;   (define-type type
;;     id: ...special-type...
;;     extender: ...
;;     (id      unprintable:)
;;     (name    unprintable: equality-skip:)
;;     (flags   unprintable: equality-skip:)
;;     (super   unprintable: equality-skip:)
;;     (fields  unprintable: equality-skip:)
;;   )

(##define-macro (macro-type-type-constant)
  (let ((type-type
         (##structure
          #f ;; this structure's type descriptor is itself! (set later)
          '##type-5
          'type
          '26 ;; extensible|concrete|nongenerative
          '#f
          '#(id 1 #f name 5 #f flags 5 #f super 5 #f fields 5 #f))))
    (##structure-type-set! type-type type-type) ;; self reference
    `',type-type))

(define ##type-type (macro-type-type-constant))

(define-prim (##type-id type)
  (##unchecked-structure-ref type 1 ##type-type ##type-id))

(define-prim (##type-name type)
  (##unchecked-structure-ref type 2 ##type-type ##type-name))

(define-prim (##type-flags type)
  (##unchecked-structure-ref type 3 ##type-type ##type-flags))

(define-prim (##type-super type)
  (##unchecked-structure-ref type 4 ##type-type ##type-super))

(define-prim (##type-fields type)
  (##unchecked-structure-ref type 5 ##type-type ##type-fields))

(define-prim (##structure-direct-instance-of? obj type-id)
  (and (##structure? obj)
       (##eq? (##type-id (##structure-type obj))
              type-id)))

(define-prim (##structure-instance-of? obj type-id)
  (and (##structure? obj)
       (let loop ((c (##structure-type obj)))
         (if (##eq? (##type-id c) type-id)
           #t
           (let ((super (##type-super c)))
             (and super
                  (loop super)))))))

(define-prim (##type? obj)
  (##structure-instance-of? obj (##type-id ##type-type)))

(define-prim (##structure-type obj)
  (##unchecked-structure-ref obj 0 #f #f))

(define-prim (##structure-type-set! obj type)
  (##unchecked-structure-set! obj type i #f #f))

(define-prim (##make-structure type len)
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ type_;
___SCMOBJ len;

___POP_ARGS2(type_, len);

n = ___INT(len);

___GC_SAVE1(___ps, type_);
___ALLOC_SCMOBJ_INLINE(STRUCTURE, ___WORD, n, 0);
___GC_RESTORE1(___ps, type_);

___INIT_SCMOBJ_INLINE(STRUCTURE, ___WORD, ___UWORD, n, type_);

___RESULT = result;

___PUSH_ARGS2(type_, len);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-structure type len))
        result)))

(define-prim (##structure-length obj))

(define-prim (##structure type . fields)

  (define (make-struct fields i)
    (if (##pair? fields)
        (let ((s (make-struct (##cdr fields) (##fx+ i 1))))
          (##unchecked-structure-set! s (##car fields) i type #f)
          s)
        (##make-structure type i)))

  (make-struct fields 1))

(define-prim (##structure-ref obj i type proc)
  (if (##structure-instance-of? obj (##type-id type))
    (##unchecked-structure-ref obj i type proc)
    (##raise-type-exception
     1
     type
     (if proc proc ##structure-ref)
     (if proc (##list obj) (##list obj i type proc)))))

(define-prim (##structure-set! obj val i type proc)
  (if (##structure-instance-of? obj (##type-id type))
    (begin
      (##unchecked-structure-set! obj val i type proc)
      (##void))
    (##raise-type-exception
     1
     type
     (if proc proc ##structure-set!)
     (if proc (##list obj val) (##list obj val i type proc)))))

(define-prim (##structure-set obj val i type proc)
  (if (##structure-instance-of? obj (##type-id type))
    (let ((result (##structure-copy obj)))
      (##unchecked-structure-set! result val i type proc)
      result)
    (##raise-type-exception
     1
     type
     (if proc proc ##structure-set)
     (if proc (##list obj val) (##list obj val i type proc)))))

(define-prim (##structure-cas! obj val oldval i type proc)
  (if (##structure-instance-of? obj (##type-id type))
    (begin
      (##unchecked-structure-cas! obj val oldval i type proc)
      (##void))
    (##raise-type-exception
     1
     type
     (if proc proc ##structure-cas!)
     (if proc (##list obj val oldval) (##list obj val oldval i type proc)))))

(define-prim (##direct-structure-ref obj i type proc)
  (if (##structure-direct-instance-of? obj (##type-id type))
    (##unchecked-structure-ref obj i type proc)
    (##raise-type-exception
     1
     type
     (if proc proc ##direct-structure-ref)
     (if proc (##list obj) (##list obj i type proc)))))

(define-prim (##direct-structure-set! obj val i type proc)
  (if (##structure-direct-instance-of? obj (##type-id type))
    (begin
      (##unchecked-structure-set! obj val i type proc)
      (##void))
    (##raise-type-exception
     1
     type
     (if proc proc ##direct-structure-set!)
     (if proc (##list obj val) (##list obj val i type proc)))))

(define-prim (##direct-structure-set obj val i type proc)
  (if (##structure-direct-instance-of? obj (##type-id type))
    (let ((result (##structure-copy obj)))
      (##unchecked-structure-set! result val i type proc)
      result)
    (##raise-type-exception
     1
     type
     (if proc proc ##direct-structure-set)
     (if proc (##list obj val) (##list obj val i type proc)))))

(define-prim (##direct-structure-cas! obj val oldval i type proc)
  (if (##structure-direct-instance-of? obj (##type-id type))
    (begin
      (##unchecked-structure-cas! obj val oldval i type proc)
      (##void))
    (##raise-type-exception
     1
     type
     (if proc proc ##direct-structure-cas!)
     (if proc (##list obj val oldval) (##list obj val oldval i type proc)))))

(define-prim (##unchecked-structure-ref obj i type proc))

(define-prim (##unchecked-structure-set! obj val i type proc))

(define-prim (##unchecked-structure-cas! obj val oldval i type proc))

(define-prim (##structure-copy obj)
  (let* ((len (##structure-length obj))
         (type (##structure-type obj))
         (result (##make-structure type len)))
    (let loop ((i (##fx- len 1)))
      (if (##fx> i 0)
          (begin
            (##unchecked-structure-set!
             result
             (##unchecked-structure-ref obj i type ##structure-copy)
             i
             type
             ##structure-copy)
            (loop (##fx- i 1)))
          result))))

;;;----------------------------------------------------------------------------

;; The kernel is responsible for executing each module of the program
;; in sequence.  The vector of module execution procedures is in the
;; program descriptor.

(define ##main ;; this procedure is called after the program is loaded
  (lambda () #f))

(define-prim (##main-set! thunk)
  (set! ##main thunk))

(macro-case-target

 ((C)

  (define ##program-descr
    (##c-code "___RESULT = ___GSTATE->program_descr;"))

  (define ##vm-main-module-ref
    (##c-code "___RESULT = ___VMSTATE_FROM_PSTATE(___ps)->main_module_ref;"))

  (define-prim (##init-mod module-descr)
    (let ((module-struct (macro-module-descr-module-struct module-descr)))
      (and module-struct
           (##c-code
            "___RESULT = ___CAST(___module_struct*,___FOREIGN_PTR_FIELD(___ARG1))->init_mod (___PSPNC);"
            module-struct)))))

 (else

  (define-prim (##init-mod module-descr)
    #f)))

(##main-set!
 (lambda ()
   (##exit-cleanup)))

(define ##registered-modules '()) ;; legacy inspection binding (see ##registered-modules-box)
(define ##registered-modules-box (##vector '()))

(define-prim (##registered-modules-box-load)
  (##vector-ref-acquire ##registered-modules-box 0))

(define-prim (##lookup-registered-module module-ref)
  (let ((x (##lookup-module module-ref (##registered-modules-box-load))))
    (and x (##car x))))

(define-prim (##remove-module-pair target lst)
  (if (##eq? lst target)
      (##cdr lst)
      (##cons (##car lst) (##remove-module-pair target (##cdr lst)))))

(define-prim (##remove-registered-module module-ref)
  (##declare (not interrupts-enabled))
  (let loop ()
    (let* ((cur (##registered-modules-box-load))
           (x (##lookup-module module-ref cur)))
      (if x
          (let ((next (##remove-module-pair x cur)))
            (if (##eq? (##vector-cas! ##registered-modules-box 0 next cur) cur)
                (##void)
                (loop)))
          #f))))

(define-prim (##lookup-module module-ref modules)
  (let loop ((lst modules))
    (if (##pair? lst)
        (let ((module (##car lst)))
          (if (and module (##eq? module-ref (macro-module-module-ref module)))
              lst
              (loop (##cdr lst))))
        #f)))

(define-prim (##register-module-descr! module-ref module-descr)
  ;; Lock-free persistent list update via ##vector-cas! paired with acquire
  ;; loads so concurrent module registration/removal cannot drop entries.
  (##declare (not interrupts-enabled))
  (let ((module (macro-make-module module-ref module-descr)))
    (let loop ()
      (let* ((cur (##registered-modules-box-load))
             (x (##lookup-module module-ref cur))
             (next (##cons module
                           (if x
                               (##remove-module-pair x cur)
                               cur))))
        (if (##eq? (##vector-cas! ##registered-modules-box 0 next cur) cur)
            module
            (loop))))))

(define-prim (##register-module-descrs module-descrs)
  (let loop1 ((i 0)
              (rev-preload-module-refs '()))
    (if (##fx< i (##vector-length module-descrs))
        (let* ((module-descr
                (##vector-ref module-descrs i))
               (module-refs
                (macro-module-descr-supply-modules module-descr)))
          (let loop2 ((j 0))
            (if (##fx< j (##vector-length module-refs))
                (let ((module-ref (##vector-ref module-refs j)))
                  (##register-module-descr! module-ref module-descr)
                  (loop2 (##fx+ j 1)))))
          (loop1 (##fx+ i 1)
                 (if (##fx= (##fxand 1 (macro-module-descr-flags module-descr))
                            0) ;; preload flag is off?
                     rev-preload-module-refs
                     (##cons (##vector-last module-refs)
                             rev-preload-module-refs))))
        (##reverse! rev-preload-module-refs))))

(implement-library-type-module-not-found-exception)

(define-prim (##raise-module-not-found-exception proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   #f
   #f
   #f
   (lambda (procedure arguments dummy1 dummy2 dummy3)
     (macro-raise
      (macro-make-module-not-found-exception
       procedure
       arguments)))))

(define-prim (##default-get-module module-ref)
  (or (##lookup-registered-module module-ref)
      (##raise-module-not-found-exception
       ##default-get-module
       module-ref)))

(define ##get-module
  ##default-get-module)

(define-prim (##get-module-set! x)
  (set! ##get-module x))

(define-prim (##collect-modules module-refs
                                #!optional
                                (level 999999)) ;; init up to highest level

  (define visited '()) ;; modules visited to correctly handle shared deps

  (define (visited! module-ref)
    (set! visited (##cons module-ref visited)))

  (define (visited? module-ref)
    (let loop ((lst visited))
      (if (##pair? lst)
          (or (##eq? module-ref (##car lst))
              (loop (##cdr lst)))
          #f)))

  (define (visit module-ref rev-collected-modules)
    (if (visited? module-ref)
        rev-collected-modules
        (let ((module (##get-module module-ref)))
          (visited! module-ref)
          (if (and module
                   (##fx< (macro-module-stage module) level))
              (let ((dependencies (macro-module-descr-demand-modules
                                    (macro-module-module-descr module))))
                (let loop ((i 0)
                           (rev-collected-modules rev-collected-modules))
                  (if (##fx< i (##vector-length dependencies))
                      (loop (##fx+ i 1)
                            (visit (##vector-ref dependencies i)
                                   rev-collected-modules))
                      (##cons module rev-collected-modules))))
              rev-collected-modules))))

  (define (collect module-refs rev-collected-modules)
    (if (##vector? module-refs)

        (let loop ((i 0)
                   (rev-collected-modules rev-collected-modules))
          (if (##fx< i (##vector-length module-refs))
              (loop (##fx+ i 1)
                    (visit (##vector-ref module-refs i)
                           rev-collected-modules))
              (##reverse! rev-collected-modules)))

        (let loop ((probe module-refs)
                   (rev-collected-modules rev-collected-modules))
          (if (##pair? probe)
              (loop (##cdr probe)
                    (visit (##car probe)
                           rev-collected-modules))
              (##reverse! rev-collected-modules)))))

  (collect module-refs '()))

(define-prim (##init-modules modules
                             #!optional
                             (level (macro-module-last-init-stage)))

  (let loop1 ((stage 1))

    (define (init module)
      (let* ((s (macro-module-stage module))
             (module-descr (macro-module-module-descr module)))
        (cond ((##fx>= s stage))
              ((##fx= s 0)
               (macro-module-stage-set! module 1)
               (##init-mod module-descr))
              ((##fx= s 1)
               (macro-module-stage-set! module 2)
               ((macro-module-descr-thunk module-descr))))))

    (if (##fx<= stage level)
        (let loop2 ((modules modules))
          (if (##pair? modules)
              (let ((module (##car modules)))
                (if (##fx<= (macro-module-stage module) stage)
                    (if (or (##fx< stage level) (##pair? (##cdr modules)))
                        (begin
                          (init module)
                          (loop2 (##cdr modules)))
                        (init module))
                    (loop2 (##cdr modules))))
              (loop1 (##fx+ stage 1)))))))

(define-prim (##load-modules module-refs
                             #!optional
                             (level (macro-module-last-init-stage)))
  (let ((modules (##collect-modules module-refs level)))
    (##init-modules modules level)))

(define-prim (##load-module module-ref
                            #!optional
                            (level (macro-module-last-init-stage)))
  (##load-modules (##list module-ref) level))

(define-prim (##load-vm)
  (let* ((module-descrs
          (##vector-ref ##program-descr 0))
         (this-module-descr
          (##vector-ref module-descrs 0))
         (this-module-ref
          (##vector-last
           (macro-module-descr-supply-modules this-module-descr))))
    (##init-mod this-module-descr) ;; first stage init of this module
    (let* ((preload-module-refs (##register-module-descrs module-descrs))
           (this-module (##lookup-registered-module this-module-ref)))
      (if this-module
          (begin
            (macro-module-stage-set! this-module 2) ;; this module init done
            (##load-modules preload-module-refs)
            (##load-module ##vm-main-module-ref)
            (##main))))))

(macro-case-target
 ((C)
  (##load-vm)))

;;;============================================================================
