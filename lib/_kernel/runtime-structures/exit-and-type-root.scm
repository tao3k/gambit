;;;============================================================================

;;; File: "_kernel/runtime-structures.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

;;;============================================================================

;;;----------------------------------------------------------------------------

;;; Program startup and exit.

(macro-case-target

 ((C)

(define-prim (##exit-with-err-code-no-cleanup err-code)
  (##c-code #<<end-of-code

   ___propagate_error (___PSP ___ARG1);
   ___RESULT = ___VOID; /* never reached */

end-of-code

   err-code))

))

(define ##exit-jobs (##make-jobs))

;;; (##add-exit-job! thunk) can be called to add a job to
;;; do when the program exits.  (##clear-exit-jobs!) clears the jobs.

(define-prim (##add-exit-job! thunk)
  (##add-job! ##exit-jobs thunk))

(define-prim (##clear-exit-jobs!)
  (##clear-jobs! ##exit-jobs))

(define ##cleaning-up? #f)

(define-prim (##exit-cleanup)
  (let ((is-in-cleanup? ##cleaning-up?))
    (set! ##cleaning-up? #t) ;; only do cleanup once
    (if (##not is-in-cleanup?)
        (begin
          (##execute-and-clear-jobs! ##exit-jobs)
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
