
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
