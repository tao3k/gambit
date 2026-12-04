;;;============================================================================

;;; File: "thread.scm"

;;; Copyright (c) 2003 by Marc Feeley, All Rights Reserved.

;;; Version 1.3 (august 14, 2000)

(##define-macro (macro-if-gambit-3.0 yes no)
  no)

(##define-macro (macro-not-yet-implemented)
  `(##void));;;;;;;;;;;*************

;;;----------------------------------------------------------------------------

(define ##current-exception-handler
  (##make-parameter
   (lambda (exc)
     (##thread-end-with-uncaught-exception! exc))
   (lambda (val)
     (macro-check-procedure val 1 (##current-exception-handler val)
       val))))

(define current-exception-handler
  ##current-exception-handler)

(define ##current-readtable
  (##make-parameter
   ##main-readtable
   (lambda (val)
     (macro-check-readtable val 1 (##current-readtable val)
       val))))

(define current-readtable
  ##current-readtable)

(##open-all-predefined)

(define ##current-input-port
  (##make-parameter
   ##stdin-port
   (lambda (val)
     (macro-check-input-port val 1 (##current-input-port val)
       val))))

(define current-input-port
  ##current-input-port)

(define ##current-output-port
  (##make-parameter
   ##stdout-port
   (lambda (val)
     (macro-check-output-port val 1 (##current-output-port val)
       val))))

(define current-output-port
  ##current-output-port)

(define ##current-error-port
  (##make-parameter
   ##stderr-port
   (lambda (val)
     (macro-check-output-port val 1 (##current-error-port val)
       val))))

(define current-error-port
  ##current-error-port)

(define ##initial-current-directory-saved
  (let ((current-dir
         (##os-path-normalize-directory #f)))
    (if (##fixnum? current-dir)
        (##exit-with-err-code current-dir)
        current-dir)))

(define-prim (##current-directory-set-filter val)
  (if (##eq? val (macro-absent-obj))
      ##initial-current-directory-saved
      (macro-check-string val 1 (##current-directory val)
        (##path-normalize-directory-existing val))))

(define ##initial-current-directory
  (##make-parameter
   (macro-absent-obj)
   ##current-directory-set-filter))

(define initial-current-directory
  ##initial-current-directory)

(define-prim (##path-normalize-directory-existing path)
  (let ((normalized-dir
         (##os-path-normalize-directory (##path-expand path))))
    (if (##fixnum? normalized-dir)
        (##raise-os-exception #f normalized-dir ##current-directory path)
        normalized-dir)))

(define ##current-directory
  (##make-parameter
   (macro-absent-obj)
   ##current-directory-set-filter))

(define current-directory
  ##current-directory)

(define-prim (##parameter? obj)
  (##declare (not interrupts-enabled))
  (and (##procedure? obj)
       (##closure? obj)
       (##eq? (##closure-code obj)
              (##closure-code ##current-exception-handler))))

(##define-macro (macro-parameter-descr param)
  `(##closure-ref ,param 1))

(define-prim (##parameterize1 param val thunk)
  (##declare (not interrupts-enabled))
  (macro-check-procedure param 1 (##parameterize1 param val thunk)
    (macro-check-procedure thunk 3 (##parameterize1 param val thunk)
      (if (##parameter? param)
        (##dynamic-let
         param
         (let ((descr (macro-parameter-descr param)))
           ((macro-parameter-descr-set-filter descr) val))
         thunk)
        (let ((save (param)))
          (##dynamic-wind
           (lambda () ;; before
             (param val))
           thunk
           (lambda () ;; after
             (param save))))))))

(define-prim (##dynamic-ref param)
  (##declare (not interrupts-enabled))
  (cond ((##eq? param ##current-exception-handler)
         (macro-current-exception-handler))
        ((##eq? param ##current-input-port)
         (macro-current-input-port))
        ((##eq? param ##current-output-port)
         (macro-current-output-port))
        (else
         (let* ((current-thread
                 (macro-current-thread))
                (c1
                 (macro-thread-denv-cache1 current-thread)))
           (if (##eq? param (##car c1))
             (##cdr c1)
             (let ((c2 (macro-thread-denv-cache2 current-thread)))
               (if (##eq? param (##car c2))
                 (begin
                   (macro-thread-denv-cache2-set! current-thread c1)
                   (macro-thread-denv-cache1-set! current-thread c2)
                   (##cdr c2))
                 (let ((c3 (macro-thread-denv-cache3 current-thread)))
                   (if (##eq? param (##car c3))
                     (begin
                       (macro-thread-denv-cache3-set! current-thread c2)
                       (macro-thread-denv-cache2-set! current-thread c1)
                       (macro-thread-denv-cache1-set! current-thread c3)
                       (##cdr c3))
                     (let* ((denv
                             (macro-thread-denv current-thread))
                            (x
                             (##env-lookup (macro-denv-local denv) param)))
                       (if x
                         (begin
                           (macro-thread-denv-cache3-set!
                            current-thread
                            (macro-thread-denv-cache2 current-thread))
                           (macro-thread-denv-cache2-set!
                            current-thread
                            (macro-thread-denv-cache1 current-thread))
                           (macro-thread-denv-cache1-set!
                            current-thread
                            x)
                           (##cdr x))
                         (let ((descr (macro-parameter-descr param)))
                           (macro-parameter-descr-value descr)))))))))))))

(define-prim (##dynamic-set! param val)
  (##declare (not interrupts-enabled))
  (cond ((##eq? param ##current-exception-handler)
         (macro-current-exception-handler-set! val)
         (##void))
        ((##eq? param ##current-input-port)
         (macro-current-input-port-set! val)
         (##void))
        ((##eq? param ##current-output-port)
         (macro-current-output-port-set! val)
         (##void))
        (else
         (let* ((current-thread
                 (macro-current-thread))
                (c1
                 (macro-thread-denv-cache1 current-thread)))
           (if (##eq? param (##car c1))
             (begin
               (##set-cdr! c1 val)
               (##void))
             (let ((c2 (macro-thread-denv-cache2 current-thread)))
               (if (##eq? param (##car c2))
                 (begin
                   (macro-thread-denv-cache2-set! current-thread c1)
                   (macro-thread-denv-cache1-set! current-thread c2)
                   (##set-cdr! c2 val)
                   (##void))
                 (let ((c3 (macro-thread-denv-cache3 current-thread)))
                   (if (##eq? param (##car c3))
                     (begin
                       (macro-thread-denv-cache3-set! current-thread c2)
                       (macro-thread-denv-cache2-set! current-thread c1)
                       (macro-thread-denv-cache1-set! current-thread c3)
                       (##set-cdr! c3 val)
                       (##void))
                     (let* ((denv
                             (macro-thread-denv current-thread))
                            (x
                             (##env-lookup (macro-denv-local denv) param)))
                       (if x
                         (begin
                           (macro-thread-denv-cache3-set!
                            current-thread
                            (macro-thread-denv-cache2 current-thread))
                           (macro-thread-denv-cache2-set!
                            current-thread
                            (macro-thread-denv-cache1 current-thread))
                           (macro-thread-denv-cache1-set!
                            current-thread
                            x)
                           (##set-cdr! x val)
                           (##void))
                         (let ((descr (macro-parameter-descr param)))
                           (macro-parameter-descr-value-set! descr val)
                           (##void)))))))))))))

(define-prim (##dynamic-let param val thunk)
  (##declare (not interrupts-enabled))
  (cond ((##eq? param ##current-exception-handler)
         (macro-dynamic-bind exception-handler
          val
          thunk))
        ((##eq? param ##current-input-port)
         (macro-dynamic-bind input-port
          val
          thunk))
        ((##eq? param ##current-output-port)
         (macro-dynamic-bind output-port
          val
          thunk))
        (else
         (let* ((param-val
                 (##cons param val))
                (denv
                 (macro-thread-denv (macro-current-thread)))
                (new-local-denv
                 (##env-insert (macro-denv-local denv) param-val)))
           (##dynamic-env-bind
            (macro-make-denv
             new-local-denv
             (macro-denv-dynwind denv)
             (macro-denv-interrupt-mask denv)
             (macro-denv-debugging-settings denv)
             (macro-denv-exception-handler denv)
             (macro-denv-input-port denv)
             (macro-denv-output-port denv)
             (macro-denv-repl-context denv))
            thunk)))))

(define-prim (##dynamic-env->list denv)
  (##cons (macro-denv-exception-handler denv)
          (##cons (macro-denv-input-port denv)
                  (##cons (macro-denv-output-port denv)
                          (##env-flatten (macro-denv-local denv)
                                         '())))))

(define-prim (##env-insert env param-val)
  (let* ((param
          (##car param-val))
         (hash-param
          (macro-parameter-descr-hash
           (macro-parameter-descr param))))

    (define (insert env)
      (if (##null? env)
        (macro-make-env
         param-val
         '()
         '())
        (let* ((x
                (macro-env-param-val env))
               (param-x
                (##car x))
               (hash-param-x
                (macro-parameter-descr-hash
                 (macro-parameter-descr param-x))))
          (cond ((##fx< hash-param hash-param-x)
                 (macro-make-env
                  x
                  (insert (macro-env-left env))
                  (macro-env-right env)))
                ((or (##fx< hash-param-x hash-param)
                     (##not (##eq? param-x param)))
                 (macro-make-env
                  x
                  (macro-env-left env)
                  (insert (macro-env-right env))))
                (else
                 (macro-make-env
                  param-val
                  (macro-env-left env)
                  (macro-env-right env)))))))

    (insert env)))

;; This procedure which mutates the dynamic environment is not
;; currently used and its usefullness in a multithreaded system is
;; doubtful.

#;
(define-prim (##env-insert! env param val)
  (##declare (not interrupts-enabled))
  (let ((hash-param
         (macro-parameter-descr-hash
          (macro-parameter-descr param))))

    (define (insert! env)
      (let* ((x
              (macro-env-param-val env))
             (param-x
              (##car x))
             (hash-param-x
              (macro-parameter-descr-hash
               (macro-parameter-descr param-x))))
        (cond ((##fx< hash-param hash-param-x)
               (let ((branch (macro-env-left env)))
                 (if (##null? branch)
                   (let ((y (##cons param val)))
                     (macro-env-left-set! env (macro-make-env y '() '()))
                     (##void))
                   (insert! branch))))
              ((or (##fx< hash-param-x hash-param)
                   (##not (##eq? param-x param)))
               (let ((branch (macro-env-right env)))
                 (if (##null? branch)
                   (let ((y (##cons param val)))
                     (macro-env-right-set! env (macro-make-env y '() '()))
                     (##void))
                   (insert! branch))))
              (else
               (##set-cdr! x val)
               (##void)))))

    (insert! env)))

(define-prim (##env-lookup env param)
  (##declare (not interrupts-enabled))
  (let ((hash-param
         (macro-parameter-descr-hash
          (macro-parameter-descr param))))

    (define (lookup env)
      (if (##null? env)
        #f
        (let* ((x
                (macro-env-param-val env))
               (param-x
                (##car x))
               (hash-param-x
                (macro-parameter-descr-hash
                 (macro-parameter-descr param-x))))
          (cond ((##fx< hash-param hash-param-x)
                 (lookup (macro-env-left env)))
                ((or (##fx< hash-param-x hash-param)
                     (##not (##eq? param-x param)))
                 (lookup (macro-env-right env)))
                (else
                 x)))))

    (lookup env)))

(define-prim (##env-flatten env tail)

  (define (flatten env tail)
    (if (##null? env)
      tail
      (##cons (macro-env-param-val env)
              (flatten (macro-env-left env)
                       (flatten (macro-env-right env)
                                tail)))))

  (flatten env tail))

;;;----------------------------------------------------------------------------

;;; Implementation of time objects.

(define-prim (##absrel-timeout->timeout absrel-timeout)
  (cond ((##not absrel-timeout)
         #t)
        ((macro-time? absrel-timeout)
         (macro-update-current-time!)
         (let ((current-time
                (macro-current-time
                 (macro-thread-floats (macro-current-processor))))
               (point
                (macro-time-point absrel-timeout)))
           (and (##fl< current-time point)
                point)))
        ((and (##fixnum? absrel-timeout)
              (##not (##fx< 0 absrel-timeout)))
         #f)
        (else
         (let ((flonum-absrel-timeout
                (macro-real->inexact absrel-timeout)))
           (and (##flpositive? flonum-absrel-timeout)
                (begin
                  (macro-update-current-time!)
                  (let ((current-time
                         (macro-current-time
                          (macro-thread-floats (macro-current-processor)))))
                    (##fl+ current-time
                           flonum-absrel-timeout))))))))

(define-prim (##timeout->time absrel-timeout)
  (cond ((##not absrel-timeout)
         (macro-make-time (macro-inexact-+inf) #f #f #f))
        ((macro-time? absrel-timeout)
         absrel-timeout)
        ((##real? absrel-timeout)
         (let ((flonum-absrel-timeout
                (macro-real->inexact absrel-timeout)))
           (macro-update-current-time!)
           (let ((current-time
                  (macro-current-time
                   (macro-thread-floats (macro-current-processor)))))
             (macro-make-time
              (##fl+ current-time flonum-absrel-timeout)
              #f
              #f
              #f))))
        (else
         (##fail-check-absrel-time-or-false
          1
          timeout->time
          absrel-timeout))))

;;;----------------------------------------------------------------------------

;;; Implementation of blocked thread queues and timeout queues.

(implement-btq) ;; defines ##btq-insert!, etc
(implement-toq) ;; defines ##toq-insert!, etc

;;;----------------------------------------------------------------------------

;;; Inlined thread primitives.

(define-prim (##current-thread))
(define-prim (##current-processor))
(define-prim (##current-processor-id))
(define-prim (##processor id))
(define-prim (##current-vm))

(define-prim (##primitive-lock! btq i j))
(define-prim (##primitive-trylock! btq i j))
(define-prim (##primitive-unlock! btq i j))

(define-prim (##object-before? x y))

;;;----------------------------------------------------------------------------

;;; Tier 3.2 atomic scheduler primitives (Dekker wakeup & lock-free steal peek).
;;; Uses existing processor slot 15 (unused-field15, sole writer = owning proc):
;;;   bits 0..21  (#x3fffff)  : monotonic unpinned-enqueue epoch (sole writer)
;;;   bits 22..28 (#x1fc00000): per-processor rotating steal cursor (sole writer)
;;; All values stay within positive 29-bit fixnum range (32-bit & 64-bit safe).

(##define-macro (macro-struct-slot-acquire obj idx)
  `(##c-code
    "___RESULT = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ___FXINDX_WORD(___BODY_AS(___ARG1, ___tSTRUCTURE), ___ARG2)));"
    ,obj ,idx))

(##define-macro (macro-struct-slot-release-set! obj idx val)
  `(##c-code
    "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tSTRUCTURE), ___ARG2);
     ___GC_WRITE_BARRIER(___ps, ___ARG1, ___s, ___ARG3);
     ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, ___s), ___ARG3);
     ___RESULT = ___VOID;"
    ,obj ,idx ,val))

(##define-macro (macro-shared-memory-barrier!)
  `(##c-code "___SHARED_MEMORY_BARRIER(); ___RESULT = ___VOID;"))

(##define-macro (macro-cpu-relax!)
  `(##c-code "___CPU_RELAX(); ___RESULT = ___VOID;"))

(##define-macro (macro-processor-runq-nonempty? proc)
  `(let ((p ,proc))
     (##not (##eq? (macro-struct-slot-acquire p 7) p))))

;; Lazy self-cleaning wait-free runqueue non-empty summary updates (always
;; called while holding the target processor's low-level lock, serializing
;; transitions per id while keeping distinct processor bits interference-free;
;; id >= word bits updates the unbounded runq_nonempty_hi_ counter).
;; Hot local dequeues perform zero global RMWs; stale bits are cleared lazily
;; under lock(proc) upon idle entry or when a thief observes an empty victim.
(##define-macro (macro-processor-runq-insert! proc thread)
  `(let ((p ,proc))
     (##btq-insert! p ,thread)
     (##c-code
      "___WORD id = ___INT(___ARG1);
       ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
       ___processor_state tps = ___PSTATE_FROM_PROCESSOR_ID(id, vm);
       if (___WORD_LOAD_RELAXED(&tps->mem.runq_bit_active_) == 0) {
         ___WORD_STORE_RELAXED(&tps->mem.runq_bit_active_, 1);
         if (id >= 0 && id < ___WORD_WIDTH)
           ___WORD_FETCH_OR_RELEASE(
             &vm->mem.runq_nonempty_mask_,
             ___CAST(___WORD, ___CAST(___UWORD, 1) << id));
         else if (id >= ___WORD_WIDTH)
           ___WORD_FETCH_ADD_RELEASE(&vm->mem.runq_nonempty_hi_, 1);
       }
       ___RESULT = ___VOID;"
      (macro-processor-id p))))

(##define-macro (macro-processor-runq-remove! proc thread)
  `(##btq-remove! ,thread))

(##define-macro (macro-processor-runq-clear-if-empty! proc)
  `(let ((p ,proc))
     (if (##eq? (macro-btq-leftmost p) p)
         (##c-code
          "___WORD id = ___INT(___ARG1);
           ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
           ___processor_state tps = ___PSTATE_FROM_PROCESSOR_ID(id, vm);
           if (___WORD_LOAD_RELAXED(&tps->mem.runq_bit_active_) != 0) {
             ___WORD_STORE_RELAXED(&tps->mem.runq_bit_active_, 0);
             if (id >= 0 && id < ___WORD_WIDTH)
               ___WORD_FETCH_AND_RELEASE(
                 &vm->mem.runq_nonempty_mask_,
                 ___CAST(___WORD, ~(___CAST(___UWORD, 1) << id)));
             else if (id >= ___WORD_WIDTH)
               ___WORD_FETCH_ADD_RELEASE(&vm->mem.runq_nonempty_hi_, -1);
           }
           ___RESULT = ___VOID;"
          (macro-processor-id p)))))

(##define-macro (macro-vm-idle-processor-count-acquire vm)
  `(macro-struct-slot-acquire ,vm 19))

(##define-macro (macro-vm-idle-processor-count-release-set! vm count)
  `(macro-struct-slot-release-set! ,vm 19 ,count))

(##define-macro (macro-processor-enqueue-epoch-acquire proc)
  `(let ((w (macro-struct-slot-acquire ,proc 15)))
     (if (##fixnum? w) (##fxand w #x3fffff) 0)))

(##define-macro (macro-processor-steal-cursor-advance! proc np)
  `(##c-code
    "___SCMOBJ p = ___ARG1;
     ___WORD span = ___INT(___ARG2) - 1;
     ___VOLATILE ___WORD *slot15 =
       ___CAST(___VOLATILE ___WORD*, &___BODY_AS(p, ___tSTRUCTURE)[15]);
     ___WORD raw = *slot15;
     ___WORD bits = ___FIXNUMP(raw) ? raw : ___FIX(0);
     ___WORD epoch = ___FIXAND(bits, ___FIX(0x3fffff));
     ___WORD cur = (___INT(bits) >> 22) & 0x7f;
     ___WORD next = (span > 0) ? ((cur + 1 >= span) ? 0 : cur + 1) : 0;
     ___WORD_STORE_RELAXED(slot15, ___FIXIOR(___FIX(next << 22), epoch));
     ___RESULT = ___FIX(next);"
    ,proc ,np))

(define-prim (##vm-enqueue-epoch-sum)
  (##declare (not interrupts-enabled))
  (let ((np (##current-vm-processor-count)))
    (let loop ((i 0) (acc 0))
      (if (##fx< i np)
          (loop (##fx+ i 1)
                (##fxand (##fx+ acc (macro-processor-enqueue-epoch-acquire (##processor i)))
                         #x3ffffff))
          acc))))

(##define-macro (macro-notify-idle-after-local-enqueue! proc)
  `(if (##c-code
        "___SCMOBJ proc = ___ARG1;
         ___SCMOBJ vm = ___ARG2;
         ___VOLATILE ___WORD *slot15 =
           ___CAST(___VOLATILE ___WORD*, &___BODY_AS(proc, ___tSTRUCTURE)[15]);
         ___WORD raw = *slot15;
         ___WORD bits = ___FIXNUMP(raw) ? raw : ___FIX(0);
         ___WORD epoch = ___FIXAND(___FIXADD(___FIXAND(bits, ___FIX(0x3fffff)), ___FIX(1)), ___FIX(0x3fffff));
         ___WORD cursor = ___FIXAND(bits, ___FIX(0x1fc00000));
         ___WORD_STORE_RELEASE(slot15, ___FIXIOR(cursor, epoch));
         ___SHARED_MEMORY_BARRIER();
         ___WORD idle = ___WORD_LOAD_ACQUIRE(
           ___CAST(___VOLATILE ___WORD*, &___BODY_AS(vm, ___tSTRUCTURE)[19]));
         ___RESULT = ___BOOLEAN(___FIXGT(idle, ___FIX(0)));"
        ,proc
        (macro-current-vm))
       (##wake-up-one-processor)))

;;;----------------------------------------------------------------------------

;;; Operations on processor run queues.

(##define-macro (macro-add-thread-to-run-queue-of-current-processor-without-locking! thread)
  `(macro-processor-runq-insert! (macro-current-processor) ,thread))

(##define-macro (macro-add-thread-to-run-queue-of-current-processor! thread)
  `(let ((thread ,thread))
     (macro-lock-current-processor!)
     (macro-add-thread-to-run-queue-of-current-processor-without-locking! thread)
     (macro-unlock-current-processor!)))

(define-prim (##add-thread-to-run-queue-of-current-processor-preferably-out-of-line! thread)

  (##declare (not interrupts-enabled))

  (let ((pinned (macro-thread-pinned thread)))
    (if pinned
        (begin
          ;; the thread is pinned to a processor, so add it to that run queue
          (let ((processor pinned))
            (macro-lock-processor! processor)
            (macro-processor-runq-insert! processor thread)
            (macro-unlock-processor! processor)
            (##wait-abort! processor)))
        (begin
          ;; Preserve L1 cache/cohort locality for synchronous mutex and
          ;; thread-interrupt handoffs without cross-core wake storms;
          ;; active siblings can still steal via lock-free peek + HoL bypass.
          (macro-add-thread-to-run-queue-of-current-processor! thread)))))

(##define-macro (macro-add-thread-to-run-queue-of-current-processor-preferably! thread)
  `(##add-thread-to-run-queue-of-current-processor-preferably-out-of-line! ,thread))

(define-prim (##add-thread-to-run-queue-of-some-processor-out-of-line! thread)

  (##declare (not interrupts-enabled))

  (define (add-to-current-processor!)
    (macro-add-thread-to-run-queue-of-current-processor! thread)
    (macro-notify-idle-after-local-enqueue! (macro-current-processor)))

  (define (add-balanced-p2c!)
    (let ((np (##current-vm-processor-count)))
      (if (##fx<= np 1)
          (add-to-current-processor!)
          (let* ((self-id (##current-processor-id))
                 (pick
                  (##c-code
                   "___WORD np = ___INT(___ARG1);
                    ___WORD sid = ___INT(___ARG2);
                    ___WORD span = np - 1;
                    unsigned int cur = ___ps->mem.spawn_cursor_++;
                    ___WORD rot = (sid + 1 + ___CAST(___WORD, cur % ___CAST(unsigned int, span))) % np;
                    if (np <= ___WORD_WIDTH) {
                      ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
                      ___UWORD valid = (np == ___WORD_WIDTH)
                        ? ~___CAST(___UWORD, 0)
                        : ((___CAST(___UWORD, 1) << np) - ___CAST(___UWORD, 1));
                      ___UWORD mask = ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&vm->mem.runq_nonempty_mask_));
                      ___UWORD empty = valid & ~mask & ~(___CAST(___UWORD, 1) << sid);
                      if (empty != 0) {
                        ___UWORD hi = empty >> rot;
                        ___UWORD bits = (hi != 0) ? hi : empty;
                        ___WORD off = (hi != 0) ? rot : 0;
                        int bit;
                        #if defined(__GNUC__) || defined(__clang__)
                        #if ___WORD_WIDTH == 64
                        bit = __builtin_ctzll(___CAST(unsigned long long, bits));
                        #else
                        bit = __builtin_ctz(___CAST(unsigned int, bits));
                        #endif
                        #else
                        bit = 0;
                        while ((bits & 1u) == 0u) { bits >>= 1; bit++; }
                        #endif
                        ___RESULT = ___FIX(off + bit);
                      } else {
                        ___RESULT = ___FIX(-1 - rot);
                      }
                    } else {
                      ___RESULT = ___FIX(-1 - rot);
                    }"
                   np self-id)))
            (if (##fx>= pick 0)
                (let* ((p1 (##processor pick))
                       (id2 (let ((nxt (##fx+ pick 1)))
                              (let ((c (if (##fx>= nxt np) 0 nxt)))
                                (if (##fx= c self-id)
                                    (let ((c2 (##fx+ c 1)))
                                      (if (##fx>= c2 np) 0 c2))
                                    c))))
                       (p2 (##processor id2)))
                  (cond ((macro-trylock-processor! p1)
                         (macro-processor-runq-insert! p1 thread)
                         (macro-unlock-processor! p1)
                         (macro-notify-idle-after-local-enqueue! (macro-current-processor)))
                        ((and (##not (##eq? p2 p1))
                              (macro-trylock-processor! p2))
                         (macro-processor-runq-insert! p2 thread)
                         (macro-unlock-processor! p2)
                         (macro-notify-idle-after-local-enqueue! (macro-current-processor)))
                        (else
                         (add-to-current-processor!))))
                (let* ((id1 (##fx- -1 pick))
                       (id2 (let ((nxt (##fx+ id1 1)))
                              (let ((c (if (##fx>= nxt np) 0 nxt)))
                                (if (##fx= c self-id)
                                    (let ((c2 (##fx+ c 1)))
                                      (if (##fx>= c2 np) 0 c2))
                                    c))))
                       (p1 (##processor id1))
                       (p2 (##processor id2))
                       (first (if (##not (macro-processor-runq-nonempty? p1))
                                  p1
                                  (if (##not (macro-processor-runq-nonempty? p2))
                                      p2
                                      p1)))
                       (second (if (##eq? first p1) p2 p1)))
                  (cond ((macro-trylock-processor! first)
                         (macro-processor-runq-insert! first thread)
                         (macro-unlock-processor! first)
                         (macro-notify-idle-after-local-enqueue! (macro-current-processor)))
                        ((and (##not (##eq? second first))
                              (macro-trylock-processor! second))
                         (macro-processor-runq-insert! second thread)
                         (macro-unlock-processor! second)
                         (macro-notify-idle-after-local-enqueue! (macro-current-processor)))
                        (else
                         (add-to-current-processor!)))))))))

  (let ((pinned (macro-thread-pinned thread)))
    (if pinned
        (begin
          ;; the thread is pinned to a processor, so add it to that run queue
          (let ((processor pinned))
            (macro-lock-processor! processor)
            (macro-processor-runq-insert! processor thread)
            (macro-unlock-processor! processor)
            (##wait-abort! processor)))
        (let ((vm (macro-current-vm)))
          (if (or (##fx<= (macro-vm-idle-processor-count-acquire vm) 0)
                  (##not (macro-trylock-current-vm!)))
              (add-balanced-p2c!)
              (let ((processor (macro-processor-deq-head vm)))
                (if (##eq? processor vm)
                    (begin
                      ;; no processor is currently idle
                      (macro-unlock-current-vm!)
                      (add-balanced-p2c!))
                    (begin
                      ;; a processor that is currently idle was found
                      (macro-processor-deq-remove! processor)
                      (macro-processor-deq-init! processor)
                      (macro-vm-idle-processor-count-release-set!
                       vm
                       (##fx- (macro-vm-idle-processor-count vm) 1))
                      (macro-unlock-current-vm!)
                      (macro-lock-processor! processor)
                      (macro-processor-runq-insert! processor thread)
                      (macro-unlock-processor! processor)
                      (##wait-abort-no-remove! processor)))))))))

(##define-macro (macro-add-thread-to-run-queue-of-some-processor! thread)
  `(##add-thread-to-run-queue-of-some-processor-out-of-line! ,thread))

;;;----------------------------------------------------------------------------

;; The procedure ##thread-lock-remove-btq-toq! acquires the low-level
;; lock of a thread and also removes the thread from any blocked
;; thread queue (processor run queue, mutex or condition variable) and
;; timeout queue containing the thread.

(define-prim (##thread-lock-remove-btq-toq! thread proc arg1)

  (##declare (not interrupts-enabled))

  (let try-again ()

    (define (continue)

      ;; Remove thread from any timeout queue.

      (let ((toq (macro-thread-toq-container thread)))
        (if toq
            (begin
              (macro-lock-toq! toq)
              (##toq-remove! thread) ;; remove thread from toq
              (macro-unlock-toq! toq))))

      ;; The helper owns the lock until the decision callback returns.  The
      ;; callback updates locked thread/queue state and returns an action;
      ;; it must not dispatch user code or release the lock itself.
      (let ((result (proc arg1)))
        (macro-unlock-thread! thread)
        result))

    ;; acquire low-level lock of thread
    (macro-lock-thread! thread)

    ;; Remove thread from any blocked thread queue (run queue, mutex or
    ;; condition variable).

    (let ((btq (macro-thread-btq-container thread)))
      (if (##not btq)

          (continue)

          (if (macro-processor? btq)

              (begin

                ;; The blocked thread queue is the run queue of a processor.

                (macro-lock-processor! btq)
                (macro-processor-runq-remove! btq thread) ;; remove thread from btq
                (macro-unlock-processor! btq)

                (continue))

              (begin

                ;; The blocked thread queue is a mutex or condition variable.

                ;; To prevent cross-locking, the mutex or condition
                ;; variable must be acquired using a trylock.

                (if (##not (macro-trylock-btq! btq))

                    (begin

                      ;; release low-level lock of thread
                      (macro-unlock-thread! thread)

                      (try-again))

                    (begin

                      (##btq-remove! thread) ;; remove thread from btq

                      ;; release low-level lock of mutex or condition variable
                      (macro-unlock-btq! btq)

                      (continue)))))))))

