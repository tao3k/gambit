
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
