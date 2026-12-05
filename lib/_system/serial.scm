;;;----------------------------------------------------------------------------

;;; Serial numbers.

;;; imports:
;;; from _kernel.scm
;;;    (##extract-procedure-and-arguments ...)
;;;    (##raise-type-exception ...)
;;; from _num.scm
;;;    (##fail-check-exact-integer ...)
;;;    (##raise-range-exception ...)
;;; from _table.scm
;;;    (##make-table-aux ...)
;;;    (##table-ref ...)
;;;    (##table-set! ...)

;;; exports:
;;;    (##fail-check-unbound-serial-number-exception ...)
;;;    (##object->serial-number ...)
;;;    (##raise-unbound-serial-number-exception ...)
;;;    (##serial-number->object ...)
;;;    (object->serial-number ...)
;;;    (serial-number->object ...)
;;;    (unbound-serial-number-exception-arguments ...)
;;;    (unbound-serial-number-exception-procedure ...)
;;;    (unbound-serial-number-exception? ...)

;;;----------------------------------------------------------------------------

(implement-library-type-unbound-serial-number-exception)

(define-prim (##raise-unbound-serial-number-exception proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   #f
   #f
   #f
   (lambda (procedure arguments dummy1 dummy2 dummy3)
     (macro-raise
      (macro-make-unbound-serial-number-exception
       procedure
       arguments)))))

(define ##last-serial-number 0)

(define ##object-to-serial-number-table (##make-table-aux 0 #f #t #f ##eq?))
(define ##serial-number-to-object-table (##make-table-aux 0 #f #f #t ##eq?))

;; True-SMP DRF-0 TTAS spinlock protecting ##last-serial-number and both
;; serial-number weak GC hash tables. Spinning runs with interrupts enabled so
;; waiters always poll STW-GC barriers (e.g. during ##table-resize!) and yield
;; on -:p1. Atomic relaxed load on TTAS peek + acq_rel ##vector-cas! on acquire
;; + release store on unlock follow runtime-structures.scm's DRF-0 pattern.
(define ##serial-number-lock (##vector #f))

(macro-case-target

 ((C)

  (define-prim (##serial-number-lock-peek)
    (##declare (not interrupts-enabled))
    (##c-code
     "___RESULT = ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___FIX(0))));"
     ##serial-number-lock))

  (define-prim (##serial-number-unlock!)
    (##declare (not interrupts-enabled))
    (##c-code
     "___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___FIX(0))), ___FAL); ___RESULT = ___VOID;"
     ##serial-number-lock))

  (define-prim (##serial-number-cpu-relax!)
    (##declare (not interrupts-enabled))
    (##c-code "___CPU_RELAX(); ___RESULT = ___VOID;")))

 (else

  (define-prim (##serial-number-lock-peek)
    (##vector-ref ##serial-number-lock 0))

  (define-prim (##serial-number-unlock!)
    (##declare (not interrupts-enabled))
    (##vector-cas! ##serial-number-lock 0 #f #t)
    (##void))

  (define-prim (##serial-number-cpu-relax!)
    (##void))))

(define-prim (##serial-number-lock!)
  (##declare (not interrupts-enabled))
  (let spin ()
    (if (and (##not (##serial-number-lock-peek))
             (##eq? (##vector-cas! ##serial-number-lock 0 #t #f) #f))
        (##void)
        (begin
          (##serial-number-cpu-relax!)
          (let ()
            (##declare (interrupts-enabled))
            (spin))))))

(define-prim (##serial-number-raw-ref table key)
  (##declare (not interrupts-enabled))
  (let ((gcht (if (##mem-allocated? key)
                  (macro-table-gcht table)
                  (macro-table-hash table))))
    (if (and gcht (##not (##fixnum? gcht)))
        (##gc-hash-table-ref gcht key)
        (macro-unused-obj))))

(define-prim (##serial-number-raw-delete! table key)
  (##declare (not interrupts-enabled))
  (let ((gcht (if (##mem-allocated? key)
                  (macro-table-gcht table)
                  (macro-table-hash table))))
    (if (and gcht (##not (##fixnum? gcht)))
        (##gc-hash-table-set! gcht key (macro-absent-obj)))
    (##void)))

(define-prim (##object->serial-number-slow obj)
  (let ((pending-sn #f))
    (##dynamic-wind
     (lambda ()
       (##serial-number-lock!))
     (lambda ()
       (let loop ()
         (##declare (not interrupts-enabled))
         (or (##table-ref ##object-to-serial-number-table obj #f)
             (let* ((n ##last-serial-number)
                    (n+1 (or (##fx+? n 1) 0)))
               (set! ##last-serial-number n+1)
               (if (##not (##eq? (##table-ref ##serial-number-to-object-table
                                              n+1
                                              (macro-unused-obj))
                                 (macro-unused-obj)))
                   (loop)
                   (begin
                     ;; Publish reverse mapping (sn -> obj) before forward mapping
                     ;; (obj -> sn) and record pending-sn for non-allocating OOM
                     ;; rollback if resizing the forward table raises heap overflow.
                     (##table-set! ##serial-number-to-object-table n+1 obj)
                     (set! pending-sn n+1)
                     (##table-set! ##object-to-serial-number-table obj n+1)
                     (set! pending-sn #f)
                     n+1))))))
     (lambda ()
       (##declare (not interrupts-enabled))
       (if pending-sn
           (begin
             (##serial-number-raw-delete! ##serial-number-to-object-table pending-sn)
             (set! pending-sn #f)))
       (##serial-number-unlock!)))))

(define-prim (##object->serial-number obj)
  (##declare (not interrupts-enabled))
  (##serial-number-lock!)
  (let ((result (##serial-number-raw-ref ##object-to-serial-number-table obj)))
    (##serial-number-unlock!)
    (if (##not (##eq? result (macro-unused-obj)))
        result
        (let ()
          (##declare (interrupts-enabled))
          (##object->serial-number-slow obj)))))

(define-prim (object->serial-number obj)
  (##object->serial-number obj))

(define-prim (##serial-number->object
              sn
              #!optional
              (default-value (macro-absent-obj)))
  (##declare (not interrupts-enabled))
  (##serial-number-lock!)
  (let ((result (##serial-number-raw-ref ##serial-number-to-object-table sn)))
    (##serial-number-unlock!)
    (let ()
      (##declare (interrupts-enabled))
      (cond ((##not (##eq? result (macro-unused-obj)))
             result)
            ((##eq? default-value (macro-absent-obj))
             (##raise-unbound-serial-number-exception serial-number->object sn))
            (else
             default-value)))))

(define-prim (serial-number->object
              sn
              #!optional
              (default-value (macro-absent-obj)))
  (macro-force-vars (sn default-value)
    (macro-check-index sn 1 (serial-number->object sn default-value)
      (##serial-number->object sn default-value))))

