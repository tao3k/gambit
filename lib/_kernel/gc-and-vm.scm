;;;============================================================================

;;; File: "_kernel/gc-and-vm.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

;;;============================================================================

(define-prim (##check-heap-limit)
  (##declare (not interrupts-enabled))
  (##check-heap-limit))

(define-prim (##check-heap)
  (##declare (not interrupts-enabled))
  (let ((result
         (##c-code #<<end-of-code

          if (___hp > ___ps->heap_limit || ___group_demand_before(___ps,___fp)==1
              || ___group_demand_blocked(___ps))
            {
              ___BOOL overflow;
              ___FRAME_STORE_RA(___R0)
              ___W_ALL
              if (___group_demand_blocked(___ps))
                overflow = 1;
              else
                overflow = ___heap_limit (___PSPNC) && ___garbage_collect (___PSP 0);
              ___group_demand_after(___ps, overflow);
              ___R_ALL
              ___SET_R0(___FRAME_FETCH_RA)
              if (overflow || ___group_demand_blocked(___ps))
                {
                  ___group_demand_retire(___ps);
                  ___RESULT = ___TRU;
                }
              else
                ___RESULT = ___FAL;
            }
          else
            ___RESULT = ___FAL;

end-of-code
)))
    (if result
      (##raise-heap-overflow-exception))))

(define-prim (##rest-param-check-heap proc args)
  (##declare (not interrupts-enabled))
  (let ((overflow (##gc-without-exceptions)))
    (if overflow
      (begin
        (##raise-heap-overflow-exception)
        (##rest-param-check-heap proc args))
      (##rest-param-resume-procedure proc args))))

(define-prim (##rest-param-heap-overflow proc args)
  (##raise-heap-overflow-exception)
  (##apply proc args))

(define-prim (##rest-param-resume-procedure proc args)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ proc;
   ___SCMOBJ args;
   int np;
   int i;

   ___POP_ARGS2(proc,args)

   np = ___INT(___VECTORLENGTH(args));

   for (i=0; i<np; i++)
     ___PUSH(___VECTORELEM(args, i))

   ___POP_ARGS_IN_REGS(np) /* load register arguments */

   ___COVER_REST_PARAM_RESUME_PROCEDURE;

   ___JUMPEXTPRM(___SET_NARGS(-1),proc)

   ___RESULT = ___FAL; /* avoid a warning that ___RESULT is not set */

end-of-code
))

(define-prim (##gc-without-exceptions)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___BOOL overflow;

   ___FRAME_STORE_RA(___R0)
   ___W_ALL
   ___WORD_STORE_RELEASE(&___VMSTATE_FROM_PSTATE(___ps)->mem.force_major_gc_, 1);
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
          ___FRAME_STORE_RA(___R0)
          ___W_ALL
          ___gc_request_contraction ();
          ___WORD_STORE_RELEASE(&___VMSTATE_FROM_PSTATE(___ps)->mem.force_major_gc_, 1);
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
     ##gc-finalizing-threads)))

 (else

  (define-prim (##gc-finalizing-threads-load)
    (##vector-ref ##gc-finalizing-threads 0))))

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
  ;; Acquire load pairs with ##vector-cas! publication so freshly allocated
  ;; cons cells are fully initialized before any concurrent reader traverses
  ;; car/cdr; failed CAS reuses the acquire-loaded prior head directly.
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
            (let ((prev (##vector-cas! ##gc-finalizing-threads 0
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
           ___WILL_NEXT_FIELD(will) = ___TAG(0, ___EXECUTABLE_WILL);
           will_res = will;
           break;
         }
     }
   ___TICKETLOCK_UNLOCK(exec_will_lock);
   ___RESULT = will_res;
#else
   ___WORD exec_wills = ___ps->mem.executable_wills_;

   if (___UNTAG(exec_wills) == 0) /* end of list? */
     ___RESULT = ___FAL;
   else
     {
       ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(exec_wills));
       ___ps->mem.executable_wills_ = ___WILL_NEXT_FIELD(will);
       ___WILL_NEXT_FIELD(will) = ___TAG(0, ___EXECUTABLE_WILL);
       ___RESULT = will;
     }
#endif

end-of-code
))

(define-prim (##gc-finalize!)
  (##declare (not interrupts-enabled))
  (let ((self (macro-current-thread)))
    ;; Non-reentrant per-thread finalization: if a second ___INTR_GC arrives
    ;; while `self` is already executing a will action (potentially holding a
    ;; non-reentrant SRFI-18 mutex), skip nested finalization; the outer loop
    ;; below will drain all newly executable wills once the current action ends.
    (if (##not (and self
                    (##gc-finalizing-member? self (##gc-finalizing-threads-load))))
        (let ((first-will (##gc-pop-executable-will!)))
          (if first-will
              (if (##gc-finalizing-enter! self)
                  (let ()
                    (##with-exception-catcher
                     (lambda (exc)
                       (##gc-finalizing-leave! self)
                       (##raise exc))
                     (lambda ()
                       (let drain ((will first-will))
                         (if will
                             (begin
                               (##will-execute! will)
                               (drain (##gc-pop-executable-will!)))
                             (##gc-final-will-registry!)))))
                    (##gc-finalizing-leave! self)))
              (##gc-final-will-registry!))))))

(define-prim (##will-execute! will)
  (##declare (not interrupts-enabled))
  (let ((testator (##will-testator will))
        (action (##will-action will)))
    (##will-testator-set! will #f) ;; zap testator
    (##will-action-set! will #f)   ;; and action procedure
    (let ()
      (##declare (interrupts-enabled))
      (if action
          (action testator))
      (##void))))

;; Lock-free SMP-safe final-will registry (1-slot vector updated via ##vector-cas!
;; paired with acquire loads for release->acquire publication of cons cells).
(define ##final-will-registry (##vector '()))

(macro-case-target

 ((C)

  (define-prim (##final-will-registry-load)
    (##c-code
     "___RESULT = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___FIX(0))));"
     ##final-will-registry)))

 (else

  (define-prim (##final-will-registry-load)
    (##vector-ref ##final-will-registry 0))))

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
  (let ((lst (##final-will-registry-take-all!)))
    (let loop ((x lst))
      (if (##not (##null? x))
        (let ((will (##car x)))
          (if (##will-action will)
            (##final-will-registry-push! will))
          (loop (##cdr x)))))))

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
            UCS-2-string
    "___return(___get_gambitdir ());"))

(define-prim ##set-gambitdir!
  (c-lambda (UCS-2-string)
            void
    "___set_gambitdir (___arg1);"))

(define-prim ##get-gambitdir-map
  (c-lambda ()
            nonnull-UCS-2-string-list
    "___return(___get_gambitdir_map ());"))

(define-prim ##set-gambitdir-map!
  (c-lambda (nonnull-UCS-2-string-list)
            void
    "___set_gambitdir_map (___arg1);"))

(define-prim (##get-module-search-order)
  (or ((c-lambda ()
                 nonnull-UCS-2-string-list
        "___return(___get_module_search_order ());"))
      '()))

(define-prim ##set-module-search-order!
  (c-lambda (nonnull-UCS-2-string-list)
            void
    "___set_module_search_order (___arg1);"))

(define-prim (##get-module-whitelist)
  (or ((c-lambda ()
                 nonnull-UCS-2-string-list
        "___return(___get_module_whitelist ());"))
      '()))

(define-prim ##set-module-whitelist!
  (c-lambda (nonnull-UCS-2-string-list)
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

(define ##current-vm-resize-ticket
  (c-lambda (scheme-object int)
            scheme-object
    "___return(___current_vm_resize_ticket(___PSP ___arg1, ___arg2));"))

(define ##startup-ready-status
  (c-lambda (scheme-object)
            scheme-object
    "___return(___startup_ready_status(___PSP ___arg1));"))

(define-prim (##startup-ready!)
  (##declare (not interrupts-enabled))
  (##c-code "___RESULT = ___startup_ready(___PSPNC);"))

(define (##current-vm-resize-ready thunk target)
  (let ((ticket (##current-vm-resize-ticket thunk target)))
    (if (##fx< ticket 0)
        ticket
        (let wait ()
          ;; Only the exact ticket can settle the request. Yield outside the
          ;; native gate so collective GC and other interrupts can proceed.
          (##declare (interrupts-enabled))
          (let ((status (##startup-ready-status ticket)))
            (if (##not status)
                (begin (##thread-yield!) (wait))
                status))))))

(define-prim (##current-vm-processor-count)
  (##declare (not interrupts-enabled))
  (##c-code
   "___RESULT = ___FIX(___VMSTATE_FROM_PSTATE(___ps)->processor_count);"))

