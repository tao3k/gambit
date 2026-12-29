(define-prim (##check-heap-limit)
  (##declare (not interrupts-enabled))
  (##check-heap-limit))

(define-prim (##check-heap)
  (##declare (not interrupts-enabled))
  (let ((result
         (##c-code #<<end-of-code

          if (___hp > ___ps->heap_limit)
            {
              ___BOOL overflow;
              ___FRAME_STORE_RA(___R0)
              ___W_ALL
              overflow = ___heap_limit (___PSPNC) && ___garbage_collect (___PSP 0);
              ___R_ALL
              ___SET_R0(___FRAME_FETCH_RA)
              if (overflow)
                ___RESULT = ___TRU;
              else
                ___RESULT = ___FAL;
            }
          else
            ___RESULT = ___FAL;

end-of-code
)))
    (if result
      (begin
        (##raise-heap-overflow-exception)
        (##check-heap)))))

(define-prim (##rest-param-check-heap proc args self)
  (##declare (not interrupts-enabled))
  (let ((overflow (##gc-without-exceptions)))
    (if overflow
      (begin
        (##raise-heap-overflow-exception)
        (##rest-param-check-heap proc args self))
      (let* ((n (##vector-length args))
             (last (##vector-ref args (##fx- n 1))))
        (if (##vector? last)
          (let ((m (##vector-length last)))
            (let loop ((idx 1) (acc (##vector-ref last 0)))
              (if (##fx< idx m)
                (loop (##fx+ idx 1) (##cons (##vector-ref last idx) acc))
                (begin
                  (##vector-set! args (##fx- n 1) acc)
                  (##rest-param-resume-procedure proc args self)))))
          (##rest-param-resume-procedure proc args self))))))

(define-prim (##rest-param-heap-overflow proc args)
  (##raise-heap-overflow-exception)
  (##apply proc args))

(define-prim (##rest-param-resume-procedure proc args self)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ proc;
   ___SCMOBJ args;
   ___SCMOBJ self;
   int np;
   int i;

   ___POP_ARGS3(proc,args,self)

   np = ___INT(___VECTORLENGTH(args));

   for (i=0; i<np; i++)
     ___PUSH(___VECTORELEM(args, i))

   ___POP_ARGS_IN_REGS(np) /* load register arguments */

   ___SELF = self;

   ___COVER_REST_PARAM_RESUME_PROCEDURE;

   ___JUMPEXTPRM(___SET_NARGS(-1),proc)

   ___RESULT = ___FAL; /* avoid a warning that ___RESULT is not set */

end-of-code
))

(define-prim (##gc-without-exceptions)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___BOOL overflow;

   /*
    * NOTE: Do NOT scrub ___ps->r[] here: ##rest-param-check-heap calls
    * ##gc-without-exceptions during handler_get_rest prologue while the
    * target closure remains live solely in ___PSSELF (___R4).
    */
   ___FRAME_STORE_RA(___R0)
   ___W_ALL
   overflow = ___garbage_collect (___PSP 0);
   ___R_ALL
   ___SET_R0(___FRAME_FETCH_RA)

   ___RESULT = ___BOOLEAN(overflow);

   ___COVER_GC_WITHOUT_EXCEPTIONS;

end-of-code
))

(define-prim (##gc)
  (let ((result
         (##c-code #<<end-of-code

          ___BOOL overflow;
          size_t ___i;
          ___FRAME_STORE_RA(___R0)
          ___W_ALL
          for (___i = 1; ___i < sizeof(___ps->r)/sizeof(*___ps->r); ___i++)
            ___ps->r[___i] = ___FAL;
          overflow = ___garbage_collect (___PSP 0);
          ___R_ALL
          ___SET_R0(___FRAME_FETCH_RA)
          ___RESULT = ___BOOLEAN(overflow);

end-of-code
)))
    (if result
      (begin
        (##raise-heap-overflow-exception)
        (##gc))
      (##void))))

(define ##gc-interrupt-jobs (##make-jobs))

;; (##add-gc-interrupt-job! thunk) can be called to add another job to
;; do after a GC.  (##clear-gc-interrupt-jobs!) clears the jobs.

(define-prim (##add-gc-interrupt-job! thunk)
  (##add-job! ##gc-interrupt-jobs thunk))

(define-prim (##clear-gc-interrupt-jobs!)
  (##clear-jobs! ##gc-interrupt-jobs))

(define ##gc-finalizing-threads (##vector '()))

(macro-case-target
 ((C)
  (define-prim (##gc-finalizing-threads-load)
    (##c-code
     "___RESULT = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___FIX(0))));"
     ##gc-finalizing-threads))
  (define-prim (##final-will-registry-load)
    (##c-code
     "___RESULT = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___FIX(0))));"
     ##final-will-registry))
  (define-prim (##will-action-load-acquire will)
    (##declare (not interrupts-enabled))
    (##c-code
     "#ifndef ___SINGLE_THREADED_VMS
      ___RESULT = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___WILL_ACTION_FIELD(___ARG1)));
      #else
      ___RESULT = ___WILL_ACTION_FIELD(___ARG1);
      #endif"
     will))
  (define-prim (##will-testator-load-acquire will)
    (##declare (not interrupts-enabled))
    (##c-code
     "{
        ___SCMOBJ ___wt;
      #ifndef ___SINGLE_THREADED_VMS
        ___wt = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___WILL_TESTATOR_FIELD(___ARG1)));
      #else
        ___wt = ___WILL_TESTATOR_FIELD(___ARG1);
      #endif
        ___RESULT = ___gc_weak_read_barrier(___ps, ___wt, ___EXT(___gc_satb_barrier_val));
      }"
     will))
  (define-prim (##will-testator-exchange! will newval)
    (##declare (not interrupts-enabled))
    (##c-code
     "#ifndef ___SINGLE_THREADED_VMS
      {
        ___WORD *___ws = &___WILL_TESTATOR_FIELD(___ARG1);
        for (;;)
          {
            ___WORD old = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ___ws));
            ___GC_WRITE_BARRIER(___ps, ___ARG1, ___ws, ___ARG2);
            if (___COMPARE_AND_SWAP_WORD(
                  ___CAST(___VOLATILE ___WORD*, ___ws),
                  old,
                  ___ARG2) == old)
              {
                ___RESULT = old;
                break;
              }
          }
      }
      #else
      {
        ___WORD *___ws = &___WILL_TESTATOR_FIELD(___ARG1);
        ___RESULT = *___ws;
        ___GC_STORE_SLOT(___ps, ___ARG1, ___ws, ___ARG2);
      }
      #endif"
     will
     newval))
  (define-prim (##will-claim-action! will expected)
    (##declare (not interrupts-enabled))
    (##c-code
     "#ifndef ___SINGLE_THREADED_VMS
      {
        ___WORD *___ws = &___WILL_ACTION_FIELD(___ARG1);
        ___GC_WRITE_BARRIER(___ps, ___ARG1, ___ws, ___FAL);
        ___RESULT = (___COMPARE_AND_SWAP_WORD(
                       ___CAST(___VOLATILE ___WORD*, ___ws),
                       ___ARG2,
                       ___FAL) == ___ARG2) ? ___TRU : ___FAL;
      }
      #else
      if (___WILL_ACTION_FIELD(___ARG1) == ___ARG2)
        {
          ___WORD *___ws = &___WILL_ACTION_FIELD(___ARG1);
          ___GC_STORE_SLOT(___ps, ___ARG1, ___ws, ___FAL);
          ___RESULT = ___TRU;
        }
      else
        ___RESULT = ___FAL;
      #endif"
     will
     expected)))
 (else
  (define-prim (##gc-finalizing-threads-load)
    (##vector-ref-acquire ##gc-finalizing-threads 0))
  (define-prim (##final-will-registry-load)
    (##vector-ref-acquire ##final-will-registry 0))
  (define-prim (##will-action-load-acquire will)
    (##will-action will))
  (define-prim (##will-testator-load-acquire will)
    (##will-testator will))
  (define-prim (##will-testator-exchange! will newval)
    (let ((old (##will-testator will)))
      (##will-testator-set! will newval)
      old))
  (define-prim (##will-claim-action! will expected)
    (if (##eq? (##will-action will) expected)
        (begin
          (##will-action-set! will #f)
          #t)
        #f))))

(define-prim (##gc-finalizing-member? self lst)
  (let loop ((x lst))
    (and (##pair? x)
         (or (##eq? (##car x) self)
             (loop (##cdr x))))))

(define-prim (##gc-finalizing-remq self lst)
  (cond ((##null? lst) '())
        ((##eq? (##car lst) self) (##cdr lst))
        (else (##cons (##car lst) (##gc-finalizing-remq self (##cdr lst))))))

(define-prim (##gc-finalizing-enter! self)
  (##declare (not interrupts-enabled))
  (if (##not self)
      #t
      (let loop ((cur (##gc-finalizing-threads-load)))
        (if (##gc-finalizing-member? self cur)
            #f
            (let ((prev (##vector-cas! ##gc-finalizing-threads 0 (##cons self cur) cur)))
              (if (##eq? prev cur)
                  #t
                  (loop prev)))))))

(define-prim (##gc-finalizing-leave! self)
  (##declare (not interrupts-enabled))
  (if self
      (let loop ((cur (##gc-finalizing-threads-load)))
        (if (##gc-finalizing-member? self cur)
            (let ((prev (##vector-cas! ##gc-finalizing-threads
                                       0
                                       (##gc-finalizing-remq self cur)
                                       cur)))
              (if (##not (##eq? prev cur))
                  (loop prev)))))))

(define-prim (##gc-pop-executable-will!)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

#ifndef ___SINGLE_THREADED_VMS
   static ___TICKETLOCK exec_will_lock = ___TICKETLOCK_INIT_STATIC;
   ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
   int self_id = ___PROCESSOR_ID(___ps, vm);
   int count = vm->processor_count;
   ___WORD will_res = ___FAL;
   int k;

   ___TICKETLOCK_LOCK(exec_will_lock);
   for (k = 0; k < count; k++)
     {
       ___processor_state p = ___PSTATE_FROM_PROCESSOR_ID((self_id + k) % count, vm);
       ___WORD exec_wills = p->mem.executable_wills_;
       if (___UNTAG(exec_wills) != 0)
         {
           ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(exec_wills));
           p->mem.executable_wills_ = ___WILL_NEXT_FIELD(will);
           will_res = will;
           break;
         }
     }
   ___TICKETLOCK_UNLOCK(exec_will_lock);
#if ___GENERATIONAL_GC
   if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) && will_res != ___FAL)
     ___gc_satb_barrier_val (___ps, will_res);
#endif
   ___RESULT = will_res;
#else
   ___WORD exec_wills = ___ps->mem.executable_wills_;

   if (___UNTAG(exec_wills) == 0) /* end of list? */
     ___RESULT = ___FAL;
   else
     {
       ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(exec_wills));
       ___ps->mem.executable_wills_ = ___WILL_NEXT_FIELD(will);
#if ___GENERATIONAL_GC
       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0))
         ___gc_satb_barrier_val (___ps, will);
#endif
       ___RESULT = will;
     }
#endif

end-of-code
))

(define-prim (##gc-register-thread-control-state-slot! slot-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

#if ___GENERATIONAL_GC
  ___WORD idx = ___INT(___ARG1);
  if (idx > 0)
    ___WORD_STORE_RELEASE(&___VMSTATE_FROM_PSTATE(___ps)->mem.thread_control_state_slot_, idx);
#endif
  ___RESULT = ___VOID;

end-of-code
   slot-idx))

(define-prim (##gc-register-tc-private-slot! slot-idx)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

#if ___GENERATIONAL_GC
  ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
  ___WORD idx = ___INT(___ARG1);
  if (idx > 0)
    {
#ifndef ___SINGLE_THREADED_VMS
      static ___TICKETLOCK tc_slot_reg_lock = ___TICKETLOCK_INIT_STATIC;
      ___TICKETLOCK_LOCK(tc_slot_reg_lock);
#endif
      {
        ___WORD cnt = ___WORD_LOAD_ACQUIRE(&vm->mem.tc_private_vec_slot_count_);
        ___WORD k;
        int found = 0;
        for (k = 0; k < cnt; k++)
          {
            if (vm->mem.tc_private_vec_slots_[k] == idx)
              {
                found = 1;
                break;
              }
          }
        if (!found && cnt < ___GC_MAX_TC_PRIVATE_SLOTS)
          {
            vm->mem.tc_private_vec_slots_[cnt] = idx;
            ___WORD_STORE_RELEASE(&vm->mem.tc_private_vec_slot_count_, cnt + 1);
          }
      }
#ifndef ___SINGLE_THREADED_VMS
      ___TICKETLOCK_UNLOCK(tc_slot_reg_lock);
#endif
    }
#endif
  ___RESULT = ___VOID;

end-of-code
   slot-idx))

(define-prim (##gc-has-executable-wills?)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

#ifndef ___SINGLE_THREADED_VMS
   ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
   int count = vm->processor_count;
   int k;
   ___RESULT = ___FAL;
   for (k = 0; k < count; k++)
     {
       ___processor_state p = ___PSTATE_FROM_PROCESSOR_ID(k, vm);
       if (___UNTAG(p->mem.executable_wills_) != 0)
         {
           ___RESULT = ___TRU;
           break;
         }
     }
#else
   ___RESULT = ___BOOLEAN(___UNTAG(___ps->mem.executable_wills_) != 0);
#endif

end-of-code
))

(define-prim (##vm-gc-intr-mark-pending!)
  (##declare (not interrupts-enabled))
  (##c-code
   "___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
    ___AW_STORE_RELEASE(&___vms->gc_intr_pending_, 1);
    ___SHARED_MEMORY_BARRIER();
    ___RESULT = ___VOID;"))

(define-prim (##gc-finalize!)
  (##declare (not interrupts-enabled))
  (let ((self (macro-current-thread)))
    ;; Non-reentrant per-thread finalization: skip nested GC interrupts while
    ;; `self` is already running a will action; pair entry/exit with
    ;; ##dynamic-wind so exceptions, call/cc escapes, and continuation re-entry
    ;; always leave the finalizing set balanced and re-arm gc_intr_pending_ if
    ;; an exception aborted mid-drain while executable wills still remain.
    (if (##not (and self
                    (##gc-finalizing-member? self (##gc-finalizing-threads-load))))
        (let ((first-will (##gc-pop-executable-will!)))
          (if first-will
              (let ((entered-thread #f))
                (##dynamic-wind
                 (lambda ()
                   (##declare (not interrupts-enabled))
                   (let ((cur (macro-current-thread)))
                     (set! entered-thread
                           (if (##gc-finalizing-enter! cur) cur #f))))
                 (lambda ()
                   (if (or entered-thread (##not (macro-current-thread)))
                       (let drain ((will first-will))
                         (if will
                             (begin
                               (##will-execute! will)
                               (drain (##gc-pop-executable-will!)))
                             (##gc-final-will-registry!)))))
                 (lambda ()
                   (##declare (not interrupts-enabled))
                   (if entered-thread
                       (let ((cur entered-thread))
                         (set! entered-thread #f)
                         (##gc-finalizing-leave! cur)))
                   (if (##gc-has-executable-wills?)
                       (##vm-gc-intr-mark-pending!)))))
              (##gc-final-will-registry!))))))

(define-prim (##will-execute! will)
  (##declare (not interrupts-enabled))
  (let loop ()
    (let ((action (##will-action-load-acquire will)))
      (if action
          (if (##will-claim-action! will action)
              (let ((testator (##will-testator-exchange! will #f)))
                (let ()
                  (##declare (interrupts-enabled))
                  (action testator))
                (##void))
              (loop))
          (##void)))))

;; Lock-free final-will registry updated via ##vector-cas!.
(define ##final-will-registry (##vector '()))

(define-prim (##final-will-registry-push! will)
  (##declare (not interrupts-enabled))
  (let loop ((cur (##final-will-registry-load)))
    (let ((prev (##vector-cas! ##final-will-registry 0 (##cons will cur) cur)))
      (if (##not (##eq? prev cur))
          (loop prev)))))

(define-prim (##final-will-registry-take-all!)
  (##declare (not interrupts-enabled))
  (let loop ((cur (##final-will-registry-load)))
    (if (##null? cur)
        '()
        (let ((prev (##vector-cas! ##final-will-registry 0 '() cur)))
          (if (##eq? prev cur)
              cur
              (loop prev))))))

(define-prim (##execute-final-wills!)
  (##declare (not interrupts-enabled))
  (let loop ((x (##final-will-registry-take-all!)))
    (if (##not (##null? x))
      (begin
        (##will-execute! (##car x))
        (loop (##cdr x))))))

(define-prim (##gc-final-will-registry!)
  (##declare (not interrupts-enabled))
  (let retry ((cur (##final-will-registry-load)))
    (if (##not (##null? cur))
        (let has-dead? ((x cur))
          (if (##pair? x)
              (if (##will-action-load-acquire (##car x))
                  (has-dead? (##cdr x))
                  (let filter ((y cur) (pruned '()))
                    (if (##pair? y)
                        (let ((will (##car y)))
                          (if (##will-action-load-acquire will)
                              (filter (##cdr y) (##cons will pruned))
                              (filter (##cdr y) pruned)))
                        (let ((prev (##vector-cas! ##final-will-registry 0 pruned cur)))
                          (if (##not (##eq? prev cur))
                              (retry prev)))))))))))

(define-prim (##make-final-will testator action)
  (let ((will (##make-will testator action)))
    (##final-will-registry-push! will)
    will))

(define-prim (##handle-gc-interrupt!)
  (##declare (not interrupts-enabled))
  (##gc-finalize!)
  (##execute-jobs! ##gc-interrupt-jobs))

(define-prim (##intr-gc-handler-set! handler)
  (##interrupt-vector-set! 4 handler)) ;; ___INTR_GC

(define ##feature-intr-gc
  (##intr-gc-handler-set! ##handle-gc-interrupt!))

(macro-case-target
 ((C)
  ##feature-intr-gc)
 (else))

;;;----------------------------------------------------------------------------

;;; Miscellaneous settings.

(define-prim (##get-min-heap)
  (##declare (not interrupts-enabled))
  (##c-code "___RESULT = ___FIX(___get_min_heap ());"))

(define-prim (##set-min-heap! bytes)
  (##declare (not interrupts-enabled))
  (##c-code
   "___set_min_heap (___INT(___ARG1)); ___RESULT = ___VOID;"
   bytes))

(define-prim (##get-max-heap)
  (##declare (not interrupts-enabled))
  (##c-code "___RESULT = ___FIX(___get_max_heap ());"))

(define-prim (##set-max-heap! bytes)
  (##declare (not interrupts-enabled))
  (##c-code
   "___set_max_heap (___INT(___ARG1)); ___RESULT = ___VOID;"
   bytes))

(define-prim (##get-live-percent)
  (##declare (not interrupts-enabled))
  (##c-code "___RESULT = ___FIX(___get_live_percent ());"))

(define-prim (##set-live-percent! percent)
  (##declare (not interrupts-enabled))
  (##c-code
   "___set_live_percent (___INT(___ARG1)); ___RESULT = ___VOID;"
   percent))

(define-prim (##get-parallelism-level)
  (##declare (not interrupts-enabled))
  (##c-code "___RESULT = ___FIX(___get_parallelism_level ());"))

(define-prim (##set-parallelism-level! level)
  (##declare (not interrupts-enabled))
  (##c-code
   "___set_parallelism_level (___INT(___ARG1)); ___RESULT = ___VOID;"
   level))

(define-prim (##get-standard-level)
  (##declare (not interrupts-enabled))
  (##c-code "___RESULT = ___FIX(___get_standard_level ());"))

(define-prim (##set-standard-level! level)
  (##declare (not interrupts-enabled))
  (##c-code
   "___set_standard_level (___INT(___ARG1)); ___RESULT = ___VOID;"
   level))

(define-prim (##get-debug-settings)
  (##declare (not interrupts-enabled))
  (##c-code "___RESULT = ___FIX(___get_debug_settings ());"))

(define-prim (##set-debug-settings! mask new-settings)
  (##declare (not interrupts-enabled))
  (##c-code
   "___RESULT =
      ___FIX(___set_debug_settings (___INT(___ARG1), ___INT(___ARG2)));"
   mask
   new-settings))

(define-prim (##get-io-settings index)
  (##declare (not interrupts-enabled))
  (##c-code
   "___RESULT = ___FIX(___get_io_settings (___INT(___ARG1)));"
   index))

(define-prim (##set-io-settings! index settings)
  (##declare (not interrupts-enabled))
  (##c-code
   "___set_io_settings (___INT(___ARG1), ___INT(___ARG2)); ___RESULT = ___VOID;"
   index
   settings))

(define-prim ##get-gambitdir
  (c-lambda ()
            UTF-16-string
    "___return(___get_gambitdir ());"))

(define-prim ##set-gambitdir!
  (c-lambda (UTF-16-string)
            void
    "___set_gambitdir (___arg1);"))

(define-prim ##get-gambitdir-map
  (c-lambda ()
            nonnull-UTF-16-string-list
    "___return(___get_gambitdir_map ());"))

(define-prim ##set-gambitdir-map!
  (c-lambda (nonnull-UTF-16-string-list)
            void
    "___set_gambitdir_map (___arg1);"))

(define-prim (##get-module-search-order)
  (or ((c-lambda ()
                 nonnull-UTF-16-string-list
        "___return(___get_module_search_order ());"))
      '()))

(define-prim ##set-module-search-order!
  (c-lambda (nonnull-UTF-16-string-list)
            void
    "___set_module_search_order (___arg1);"))

(define-prim (##get-module-whitelist)
  (or ((c-lambda ()
                 nonnull-UTF-16-string-list
        "___return(___get_module_whitelist ());"))
      '()))

(define-prim ##set-module-whitelist!
  (c-lambda (nonnull-UTF-16-string-list)
            void
    "___set_module_whitelist (___arg1);"))

(define-prim (##get-module-install-mode)
  (##declare (not interrupts-enabled))
  (##c-code "___RESULT = ___FIX(___get_module_install_mode ());"))

(define-prim (##set-module-install-mode! settings)
  (##declare (not interrupts-enabled))
  (##c-code
   "___set_module_install_mode (___INT(___ARG1)); ___RESULT = ___VOID;"
   settings))

(define-prim ##get-repl-client-addr
  (c-lambda ()
            UCS-2-string
    "___return(___get_repl_client_addr ());"))

(define-prim ##set-repl-client-addr!
  (c-lambda (UCS-2-string)
            void
    "___set_repl_client_addr (___arg1);"))

(define-prim ##get-repl-server-addr
  (c-lambda ()
            UCS-2-string
    "___return(___get_repl_server_addr ());"))

(define-prim ##set-repl-server-addr!
  (c-lambda (UCS-2-string)
            void
    "___set_repl_server_addr (___arg1);"))

;;;----------------------------------------------------------------------------

;;; CPU information.

(define-prim (##cpu-count #!optional (level -1))
  (##declare (not interrupts-enabled))
  (##c-code
   "___RESULT = ___FIX(___cpu_count (___INT(___ARG1)));"
   level))

(define-prim (##cpu-cache-size
              #!optional
              (instruction-cache #f)
              (level 0))
  (##declare (not interrupts-enabled))
  (##c-code
   "___RESULT =
       ___FIX(___cpu_cache_size (!___FALSEP(___ARG1), ___INT(___ARG2)));"
   instruction-cache
   level))

(define-prim (##cpu-cycle-count-start) 0)
(define-prim (##cpu-cycle-count-end)   0)

(define-prim (##core-count)
  (##declare (not interrupts-enabled))
  (##c-code
   "___RESULT = ___FIX(___core_count ());"))

;;;----------------------------------------------------------------------------

;;; VM resizing.

(define ##current-vm-resize
  (c-lambda (scheme-object int)
            scheme-object
     #<<end-of-code

     ___return(___EXT(___current_vm_resize) (___PSP ___arg1, ___arg2));

end-of-code
))

(define ##current-vm-processor-count
  (c-lambda ()
            scheme-object
     #<<end-of-code

     ___return(___FIX(___VMSTATE_FROM_PSTATE(___ps)->processor_count));

end-of-code
))

;;;----------------------------------------------------------------------------

;;; Memory allocation.

(define-prim (##still-copy obj)
  (##declare (not interrupts-enabled))
  (let ((o (##c-code #<<end-of-code

___SCMOBJ result;
___WORD head = ___HEADER(___ARG1);
___FRAME_STORE_RA(___R0)
___W_ALL
result = ___EXT(___alloc_scmobj) (___ps, ___HD_SUBTYPE(head), ___HD_BYTES(head));
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
if (!___FIXNUMP(result))
  {
    ___SIZE_TS words = ___HD_WORDS(head);
    ___WORD *body1 = ___BODY(___ARG1);
    ___WORD *body2 = ___BODY(result);
    while (words > 0)
      {
        *body2++ = *body1++;
        words--;
      }
    ___still_obj_refcount_dec (result);
  }
___RESULT = result;

end-of-code

            obj)))
    (if (##fixnum? o)
      (begin
        (##raise-heap-overflow-exception)
        (##still-copy obj))
      o)))

(define-prim (##still-obj-refcount-inc! obj)
  (##declare (not interrupts-enabled))
  (##c-code "___still_obj_refcount_inc (___ARG1); ___RESULT = ___ARG1;" obj))

(define-prim (##still-obj-refcount-dec! obj)
  (##declare (not interrupts-enabled))
  (##c-code "___still_obj_refcount_dec (___ARG1); ___RESULT = ___ARG1;" obj))

(define-prim (##zero-gc-stage-012! a0 a1 a2)
  (##declare (not interrupts-enabled))
  (##c-code "___ps->zero_gc_stage_[0]=___ARG1; ___ps->zero_gc_stage_[1]=___ARG2; ___ps->zero_gc_stage_[2]=___ARG3; ___RESULT=___VOID;"
            a0 a1 a2))

(define-prim (##zero-gc-stage-345! a3 a4 a5)
  (##declare (not interrupts-enabled))
  (##c-code "___ps->zero_gc_stage_[3]=___ARG1; ___ps->zero_gc_stage_[4]=___ARG2; ___ps->zero_gc_stage_[5]=___ARG3; ___RESULT=___VOID;"
            a3 a4 a5))

(define-prim (##zero-gc-stage-67! a6 a7)
  (##declare (not interrupts-enabled))
  (##c-code "___ps->zero_gc_stage_[6]=___ARG1; ___ps->zero_gc_stage_[7]=___ARG2; ___RESULT=___VOID;"
            a6 a7))

(define-prim (##call-in-zero-gc-region-staged scratch-words proc nargs)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___SCMOBJ local_args[8];
___SCMOBJ res;
int viol = 0;
int i;
___SIZE_TS sw = (___FIXNUMP(___ARG1) && ___INT(___ARG1) > 0)
                  ? ___CAST(___SIZE_TS, ___INT(___ARG1))
                  : 0;
int na = ___FIXNUMP(___ARG3) ? ___CAST(int, ___INT(___ARG3)) : -1;
for (i = 0; i < 8; i++)
  {
    local_args[i] = ___ps->zero_gc_stage_[i];
    ___ps->zero_gc_stage_[i] = ___FIX(0);
  }
___FRAME_STORE_RA(___R0)
___W_ALL
res = ___EXT(___call_in_zero_gc_region) (___ps, ___ARG2, na, local_args, sw, &viol);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
___ps->zero_gc_violation_ = viol;
___RESULT = (viol != 0) ? ___ABSENT : res;

end-of-code
            scratch-words proc nargs))

(define ##zero-gc-pre-enter-hook #f)

(define-prim (##zero-gc-pre-enter-hook-set! proc)
  (set! ##zero-gc-pre-enter-hook proc))

(define-prim (##call-in-zero-gc-request-arena-staged scratch-words proc nargs)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

___SCMOBJ local_args[8];
___SCMOBJ res;
int viol = 0;
int i;
___SIZE_TS sw = (___FIXNUMP(___ARG1) && ___INT(___ARG1) > 0)
                  ? ___CAST(___SIZE_TS, ___INT(___ARG1))
                  : 0;
int na = ___FIXNUMP(___ARG3) ? ___CAST(int, ___INT(___ARG3)) : -1;
for (i = 0; i < 8; i++)
  {
    local_args[i] = ___ps->zero_gc_stage_[i];
    ___ps->zero_gc_stage_[i] = ___FIX(0);
  }
___FRAME_STORE_RA(___R0)
___W_ALL
res = ___EXT(___call_in_zero_gc_request_arena) (___ps, ___ARG2, na, local_args, sw, &viol);
___R_ALL
___SET_R0(___FRAME_FETCH_RA)
___ps->zero_gc_violation_ = viol;
___RESULT = (viol != 0) ? ___ABSENT : res;

end-of-code
            scratch-words proc nargs))

(define-prim (##zero-gc-region-last-violation)
  (##declare (not interrupts-enabled))
  (##c-code "___RESULT = ___FIX(___ps->zero_gc_violation_);"))

(define-prim (##with-zero-gc-enclave-core
              allow-export?
              scratch-words
              proc
              a0 a1 a2 a3 a4 a5 a6 a7)
  (##declare (not interrupts-enabled))
  (let ((hook ##zero-gc-pre-enter-hook))
    (if (and hook
             (##c-code
              "___RESULT = ___BOOLEAN(___ps->zero_gc_region_active_ == 0 && ___ps->zero_gc_region_depth_ == 0);"))
        (hook)))
  (let* ((na (cond ((##eq? a0 (macro-absent-obj)) 0)
                   ((##eq? a1 (macro-absent-obj)) 1)
                   ((##eq? a2 (macro-absent-obj)) 2)
                   ((##eq? a3 (macro-absent-obj)) 3)
                   ((##eq? a4 (macro-absent-obj)) 4)
                   ((##eq? a5 (macro-absent-obj)) 5)
                   ((##eq? a6 (macro-absent-obj)) 6)
                   ((##eq? a7 (macro-absent-obj)) 7)
                   (else 8)))
         (res (begin
                (if (##fx> na 0) (##zero-gc-stage-012! a0 a1 a2))
                (if (##fx> na 3) (##zero-gc-stage-345! a3 a4 a5))
                (if (##fx> na 6) (##zero-gc-stage-67! a6 a7))
                (if allow-export?
                    (##call-in-zero-gc-request-arena-staged scratch-words proc na)
                    (##call-in-zero-gc-region-staged scratch-words proc na)))))
    (##c-code
     "if (___ps->zero_gc_region_active_ == 0 && ___ps->zero_gc_region_depth_ == 0)
        ___AW_STORE_RELEASE(&___ps->zero_gc_blocking_wait_, 0);
      ___RESULT = ___VOID;")
    (if (##eq? res (macro-absent-obj))
        (##raise (##vector 'zero-gc-region-violation (##zero-gc-region-last-violation) proc))
        res)))

(define-prim (##with-zero-gc-scratch-region
              scratch-words proc
              #!optional (a0 (macro-absent-obj)) (a1 (macro-absent-obj))
              (a2 (macro-absent-obj)) (a3 (macro-absent-obj))
              (a4 (macro-absent-obj)) (a5 (macro-absent-obj))
              (a6 (macro-absent-obj)) (a7 (macro-absent-obj)))
  (##with-zero-gc-enclave-core #f scratch-words proc a0 a1 a2 a3 a4 a5 a6 a7))

(define-prim (##with-zero-gc-region
              proc
              #!optional (a0 (macro-absent-obj)) (a1 (macro-absent-obj))
              (a2 (macro-absent-obj)) (a3 (macro-absent-obj))
              (a4 (macro-absent-obj)) (a5 (macro-absent-obj))
              (a6 (macro-absent-obj)) (a7 (macro-absent-obj)))
  (##with-zero-gc-enclave-core #f 0 proc a0 a1 a2 a3 a4 a5 a6 a7))

(define-prim (##with-zero-gc-request-arena-export
              scratch-words proc
              #!optional (a0 (macro-absent-obj)) (a1 (macro-absent-obj))
              (a2 (macro-absent-obj)) (a3 (macro-absent-obj))
              (a4 (macro-absent-obj)) (a5 (macro-absent-obj))
              (a6 (macro-absent-obj)) (a7 (macro-absent-obj)))
  (##with-zero-gc-enclave-core #t scratch-words proc a0 a1 a2 a3 a4 a5 a6 a7))

(define-prim (##zero-gc-region-stats)
  (let ((v (##make-vector 4 0)))
    (##c-code #<<end-of-code

___SCMOBJ v = ___ARG1;
___U64 entries = 0;
___U64 viols = 0;
___SIZE_TS peak = 0;
#ifndef ___SINGLE_THREADED_VMS
{
  ___virtual_machine_state vms = ___VMSTATE_FROM_PSTATE(___ps);
  int np = vms ? vms->processor_count : 1;
  int k;
  for (k = 0; k < np; k++)
    {
      ___processor_state kp = ___PSTATE_FROM_PROCESSOR_ID(k, vms);
      entries += kp->zero_gc_entries_;
      viols += kp->zero_gc_violations_;
      if (kp->zero_gc_scratch_peak_words_ > peak)
        peak = kp->zero_gc_scratch_peak_words_;
    }
}
#else
entries = ___ps->zero_gc_entries_;
viols = ___ps->zero_gc_violations_;
peak = ___ps->zero_gc_scratch_peak_words_;
#endif
___VECTORSET(v, ___FIX(0), ___FIX(entries))
___VECTORSET(v, ___FIX(1), ___FIX(viols))
___VECTORSET(v, ___FIX(2), ___FIX(peak))
___VECTORSET(v, ___FIX(3), ___FIX(___ps->zero_gc_region_depth_))
___RESULT = v;

end-of-code
              v)))

(define-prim (##make-vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___GC_SAVE1(___ps, fill);
___ALLOC_SCMOBJ_INLINE(VECTOR, ___WORD, n, 0);
___GC_RESTORE1(___ps, fill);

if (fill == ___ABSENT) fill = ___FIX(0);

___INIT_SCMOBJ_INLINE(VECTOR, ___WORD, ___UWORD, n, fill);

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-vector k fill))
        result)))

(define-prim (##make-string k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___ALLOC_SCMOBJ_INLINE(STRING, ___C, n, 0);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE(STRING, ___C, ___C, n, ___ORD(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-string k fill))
        result)))

(define-prim (##make-u8vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___ALLOC_SCMOBJ_INLINE(U8VECTOR, ___U8, n, 0);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE(U8VECTOR, ___U8, ___U8, n, ___INT(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-u8vector k fill))
        result)))

(macro-if-s8vector
(define-prim (##make-s8vector k #!optional (fill (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (let ((result (##c-code #<<end-of-code

___SCMOBJ result;
___SIZE_TS n;

___SCMOBJ k;
___SCMOBJ fill;

___POP_ARGS2(k, fill);

n = ___INT(k);

___ALLOC_SCMOBJ_INLINE(S8VECTOR, ___S8, n, 0);

if (fill != ___ABSENT)
  ___INIT_SCMOBJ_INLINE(S8VECTOR, ___S8, ___U8, n, ___INT(fill));

___RESULT = result;

___PUSH_ARGS2(k, fill);

end-of-code
)))
    (if (##fixnum? result)
        (begin
          (##raise-heap-overflow-exception)
          (##make-s8vector k fill))
        result))))

