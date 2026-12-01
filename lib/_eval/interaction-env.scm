;;;----------------------------------------------------------------------------

;; Load support libraries

(define-prim (##load-support-libraries)

  (##define-macro (macro-extension-file)
    "~~lib/gambext")

  (##load (macro-extension-file)
          (lambda (script-line script-path) #f)
          #f ;; must be #f for the macros to be added to the interaction environment
          #f
          #f
          #f))

;;;----------------------------------------------------------------------------

;;; Interaction environment and syntactic aliases.

(define ##interaction-cte
  (let ((##interaction-cte (##make-top-cte)))

    (define-runtime-syntax lambda
      (##make-alias-syntax '##lambda))

    (define-runtime-syntax quote
      (##make-alias-syntax '##quote))

    (define-runtime-syntax let
      (##make-alias-syntax '##let))

    (define-runtime-syntax define
      (##make-alias-syntax '##define))

    (define-runtime-syntax quasiquote
      (##make-alias-syntax '##quasiquote))

    (define-runtime-syntax set!
      (##make-alias-syntax '##set!))

    (define-runtime-syntax if
      (##make-alias-syntax '##if))

    (define-runtime-syntax cond
      (##make-alias-syntax '##cond))

    (define-runtime-syntax and
      (##make-alias-syntax '##and))

    (define-runtime-syntax or
      (##make-alias-syntax '##or))

    (define-runtime-syntax case
      (##make-alias-syntax '##case))

    (define-runtime-syntax let*
      (##make-alias-syntax '##let*))

    (define-runtime-syntax letrec
      (##make-alias-syntax '##letrec))

    (define-runtime-syntax letrec*
      (##make-alias-syntax '##letrec*))

    (define-runtime-syntax let-values
      (##make-alias-syntax '##let-values))

    (define-runtime-syntax let*-values
      (##make-alias-syntax '##let*-values))

    (define-runtime-syntax letrec-values
      (##make-alias-syntax '##letrec-values))

    (define-runtime-syntax letrec*-values
      (##make-alias-syntax '##letrec*-values))

    (define-runtime-syntax define-values
      (##make-alias-syntax '##define-values))

    (define-runtime-syntax do
      (##make-alias-syntax '##do))

    (define-runtime-syntax guard
      (##make-alias-syntax '##guard))

    (define-runtime-syntax r7rs-guard
      (##make-alias-syntax '##r7rs-guard))

    (define-runtime-syntax delay
      (##make-alias-syntax '##delay))

    (define-runtime-syntax delay-force
      (##make-alias-syntax '##delay))

    (define-runtime-syntax future
      (##make-alias-syntax '##future))

    (define-runtime-syntax c-define-type
      (##make-alias-syntax '##c-define-type))

    (define-runtime-syntax c-declare
      (##make-alias-syntax '##c-declare))

    (define-runtime-syntax c-initialize
      (##make-alias-syntax '##c-initialize))

    (define-runtime-syntax c-lambda
      (##make-alias-syntax '##c-lambda))

    (define-runtime-syntax c-define
      (##make-alias-syntax '##c-define))

    (define-runtime-syntax begin
      (##make-alias-syntax '##begin))

    (define-runtime-syntax define-macro
      (##make-alias-syntax '##define-macro))

    (define-runtime-syntax define-type
      (##make-alias-syntax '##define-type))

    (define-runtime-syntax define-type-of-thread
      (##make-alias-syntax '##define-type-of-thread))

    (define-runtime-syntax define-record-type
      (##make-alias-syntax '##define-record-type))

    (define-runtime-syntax define-structure
      (##make-alias-syntax '##define-structure))

    (define-runtime-syntax parameterize
      (##make-alias-syntax '##parameterize))

    (define-runtime-syntax receive
      (##make-alias-syntax '##receive))

    (define-runtime-syntax include
      (##make-alias-syntax '##include))

    (define-runtime-syntax include-ci
      (##make-alias-syntax '##include-ci))

    (define-runtime-syntax declare
      (##make-alias-syntax '##declare))

    (define-runtime-syntax namespace
      (##make-alias-syntax '##namespace))

    (define-runtime-syntax this-source-file
      (##make-alias-syntax '##this-source-file))

    (define-runtime-syntax cond-expand
      (##make-alias-syntax '##cond-expand))

    (define-runtime-syntax case-lambda
      (##make-alias-syntax '##case-lambda))

    (define-runtime-syntax when
      (##make-alias-syntax '##when))

    (define-runtime-syntax unless
      (##make-alias-syntax '##unless))

    (define-runtime-syntax syntax-error
      (##make-alias-syntax '##syntax-error))

    (define-runtime-syntax define-syntax
      (##make-alias-syntax '##define-syntax))

    (define-runtime-syntax syntax-rules
      (lambda (src)
        ((##eval '(##let ()
                    (##demand-module _define-library/define-library-expand)
                    syn#syntax-rules-form-transformer))
         src)))

    (define-runtime-syntax define-library
      (lambda (src)
        ((##eval '(##let ()
                    (##demand-module _define-library/define-library-expand)
                    _define-library/define-library-expand#define-library-expand))
         src)))

    (define-runtime-syntax import
      (lambda (src)
        ((##eval '(##let ()
                    (##demand-module _define-library/define-library-expand)
                    _define-library/define-library-expand#import-expand))
         src)))

    ##interaction-cte))

;;;============================================================================
