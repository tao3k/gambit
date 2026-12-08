;;;----------------------------------------------------------------------------

;; Compiler parameters module
;; --------------------------

;; This module contains definitions that parameterize the behavior of
;; the compiler.

;;;----------------------------------------------------------------------------

;; Specific symbols needed by the compiler.

(define **quote-sym            (string->canonical-symbol "##quote"))
(define **quasiquote-sym       (string->canonical-symbol "##quasiquote"))
(define **set!-sym             (string->canonical-symbol "##set!"))
(define **lambda-sym           (string->canonical-symbol "##lambda"))
(define **if-sym               (string->canonical-symbol "##if"))
(define **cond-sym             (string->canonical-symbol "##cond"))
(define **and-sym              (string->canonical-symbol "##and"))
(define **or-sym               (string->canonical-symbol "##or"))
(define **case-sym             (string->canonical-symbol "##case"))
(define **let-sym              (string->canonical-symbol "##let"))
(define **let*-sym             (string->canonical-symbol "##let*"))
(define **letrec-sym           (string->canonical-symbol "##letrec"))
(define **letrec*-sym          (string->canonical-symbol "##letrec*"))
(define **let-values-sym       (string->canonical-symbol "##let-values"))
(define **let*-values-sym      (string->canonical-symbol "##let*-values"))
(define **letrec-values-sym    (string->canonical-symbol "##letrec-values"))
(define **letrec*-values-sym   (string->canonical-symbol "##letrec*-values"))
(define **do-sym               (string->canonical-symbol "##do"))
(define **guard-sym            (string->canonical-symbol "##guard"))
(define **r7rs-guard-sym       (string->canonical-symbol "##r7rs-guard"))
(define **delay-sym            (string->canonical-symbol "##delay"))
(define **future-sym           (string->canonical-symbol "##future"))
(define **c-define-type-sym    (string->canonical-symbol "##c-define-type"))
(define **c-declare-sym        (string->canonical-symbol "##c-declare"))
(define **c-initialize-sym     (string->canonical-symbol "##c-initialize"))
(define **c-lambda-sym         (string->canonical-symbol "##c-lambda"))
(define **c-define-sym         (string->canonical-symbol "##c-define"))

(define **begin-sym            (string->canonical-symbol "##begin"))
(define **define-sym           (string->canonical-symbol "##define"))
(define **define-macro-sym     (string->canonical-symbol "##define-macro"))
(define **define-syntax-sym    (string->canonical-symbol "##define-syntax"))
(define **include-sym          (string->canonical-symbol "##include"))
(define **declare-sym          (string->canonical-symbol "##declare"))
(define **namespace-sym        (string->canonical-symbol "##namespace"))
(define **this-source-file-sym (string->canonical-symbol "##this-source-file"))

(define **declare-scope-sym    (string->canonical-symbol "##declare-scope"))
(define **namespace-scope-sym  (string->canonical-symbol "##namespace-scope"))
(define **macro-scope-sym      (string->canonical-symbol "##macro-scope"))

(define quote-sym              (string->canonical-symbol "quote"))
(define set!-sym               (string->canonical-symbol "set!"))
(define define-sym             (string->canonical-symbol "define"))
(define if-sym                 (string->canonical-symbol "if"))
(define and-sym                (string->canonical-symbol "and"))
(define or-sym                 (string->canonical-symbol "or"))
(define lambda-sym             (string->canonical-symbol "lambda"))
(define let-sym                (string->canonical-symbol "let"))
(define letrec-sym             (string->canonical-symbol "letrec"))
(define letrec*-sym            (string->canonical-symbol "letrec*"))
(define future-sym             (string->canonical-symbol "future"))
(define begin-sym              (string->canonical-symbol "begin"))

(define =>-sym                 (string->canonical-symbol "=>"))
(define else-sym               (string->canonical-symbol "else"))
(define not-sym                (string->canonical-symbol "not"))
(define quasiquote-sym         (string->canonical-symbol "quasiquote"))
(define unquote-sym            (string->canonical-symbol "unquote"))
(define unquote-splicing-sym   (string->canonical-symbol "unquote-splicing"))

(define **dead-end-sym         (string->canonical-symbol "##dead-end"))
(define **identity-sym         (string->canonical-symbol "##identity"))
(define **not-sym              (string->canonical-symbol "##not"))
(define **eq?-sym              (string->canonical-symbol "##eq?"))
(define **eqv?-sym             (string->canonical-symbol "##eqv?"))
(define **quasi-append-sym     (string->canonical-symbol "##quasi-append"))
(define **quasi-list-sym       (string->canonical-symbol "##quasi-list"))
(define **quasi-cons-sym       (string->canonical-symbol "##quasi-cons"))
(define **quasi-list->vector-sym (string->canonical-symbol "##quasi-list->vector"))
(define **quasi-vector-sym     (string->canonical-symbol "##quasi-vector"))
(define **case-memv-sym        (string->canonical-symbol "##case-memv"))
(define **box-sym              (string->canonical-symbol "##box"))
(define **unbox-sym            (string->canonical-symbol "##unbox"))
(define **set-box!-sym         (string->canonical-symbol "##set-box!"))
(define **make-delay-promise-sym (string->canonical-symbol "##make-delay-promise"))
(define **with-exception-catcher-sym (string->canonical-symbol "##with-exception-catcher"))
(define **raise-sym            (string->canonical-symbol "##raise"))
(define **r7rs-with-exception-catcher-sym (string->canonical-symbol "##r7rs-with-exception-catcher"))
(define **r7rs-reraise-sym     (string->canonical-symbol "##r7rs-reraise"))
(define **fixnum?-sym          (string->canonical-symbol "##fixnum?"))
(define **fixnums?-sym         (string->canonical-symbol "##fixnums?"))
(define **flonum?-sym          (string->canonical-symbol "##flonum?"))
(define **flonums?-sym         (string->canonical-symbol "##flonums?"))
(define **iflonum?-sym          (string->canonical-symbol "##iflonum?"))
(define **iflonums?-sym         (string->canonical-symbol "##iflonums?"))

(define ieee-scheme-sym        (string->canonical-symbol "ieee-scheme"))
(define r4rs-scheme-sym        (string->canonical-symbol "r4rs-scheme"))
(define r5rs-scheme-sym        (string->canonical-symbol "r5rs-scheme"))
(define gambit-scheme-sym      (string->canonical-symbol "gambit-scheme"))
(define multilisp-sym          (string->canonical-symbol "multilisp"))

(define constant-fold-sym      (string->canonical-symbol "constant-fold"))

(define lambda-lift-sym        (string->canonical-symbol "lambda-lift"))

(define inline-sym             (string->canonical-symbol "inline"))
(define inline-primitives-sym  (string->canonical-symbol "inline-primitives"))
(define inlining-limit-sym     (string->canonical-symbol "inlining-limit"))

(define block-sym              (string->canonical-symbol "block"))
(define separate-sym           (string->canonical-symbol "separate"))

(define core-sym               (string->canonical-symbol "core"))

(define standard-bindings-sym  (string->canonical-symbol "standard-bindings"))
(define extended-bindings-sym  (string->canonical-symbol "extended-bindings"))
(define run-time-bindings-sym  (string->canonical-symbol "run-time-bindings"))

(define safe-sym               (string->canonical-symbol "safe"))

(define warnings-sym           (string->canonical-symbol "warnings"))

(define interrupts-enabled-sym (string->canonical-symbol "interrupts-enabled"))
(define poll-on-return-sym     (string->canonical-symbol "poll-on-return"))

(define debug-sym              (string->canonical-symbol "debug"))
(define debug-location-sym     (string->canonical-symbol "debug-location"))
(define debug-source-sym       (string->canonical-symbol "debug-source"))
(define debug-environments-sym (string->canonical-symbol "debug-environments"))

(define environment-map-sym    (string->canonical-symbol "environment-map")) ;; deprecated: use debug-environments

(define proper-tail-calls-sym  (string->canonical-symbol "proper-tail-calls"))

(define generative-lambda-sym  (string->canonical-symbol "generative-lambda"))

(define optimize-dead-local-variables-sym (string->canonical-symbol "optimize-dead-local-variables"))

(define optimize-dead-definitions-sym (string->canonical-symbol "optimize-dead-definitions"))

(define generic-sym            (string->canonical-symbol "generic"))
(define fixnum-sym             (string->canonical-symbol "fixnum"))
(define flonum-sym             (string->canonical-symbol "flonum"))

(define mostly-generic-sym     (string->canonical-symbol "mostly-generic"))
(define mostly-fixnum-sym      (string->canonical-symbol "mostly-fixnum"))
(define mostly-flonum-sym      (string->canonical-symbol "mostly-flonum"))
(define mostly-iflonum-sym     (string->canonical-symbol "mostly-iflonum"))
(define mostly-fixnum-flonum-sym (string->canonical-symbol "mostly-fixnum-flonum"))
(define mostly-fixnum-iflonum-sym (string->canonical-symbol "mostly-fixnum-iflonum"))
(define mostly-flonum-fixnum-sym (string->canonical-symbol "mostly-flonum-fixnum"))
(define mostly-iflonum-fixnum-sym (string->canonical-symbol "mostly-iflonum-fixnum"))

(define allocation-limit-sym   (string->canonical-symbol "allocation-limit"))

(define int8-sym               (string->canonical-symbol "int8"))
(define unsigned-int8-sym      (string->canonical-symbol "unsigned-int8"))
(define int16-sym              (string->canonical-symbol "int16"))
(define unsigned-int16-sym     (string->canonical-symbol "unsigned-int16"))
(define int32-sym              (string->canonical-symbol "int32"))
(define unsigned-int32-sym     (string->canonical-symbol "unsigned-int32"))
(define int64-sym              (string->canonical-symbol "int64"))
(define unsigned-int64-sym     (string->canonical-symbol "unsigned-int64"))
(define float32-sym            (string->canonical-symbol "float32"))
(define float64-sym            (string->canonical-symbol "float64"))
(define void-sym               (string->canonical-symbol "void"))
(define char-sym               (string->canonical-symbol "char"))
(define signed-char-sym        (string->canonical-symbol "signed-char"))
(define unsigned-char-sym      (string->canonical-symbol "unsigned-char"))
(define ISO-8859-1-sym         (string->canonical-symbol "ISO-8859-1"))
(define UCS-2-sym              (string->canonical-symbol "UCS-2"))
(define UCS-4-sym              (string->canonical-symbol "UCS-4"))
(define wchar_t-sym            (string->canonical-symbol "wchar_t"))
(define size_t-sym             (string->canonical-symbol "size_t"))
(define ssize_t-sym            (string->canonical-symbol "ssize_t"))
(define ptrdiff_t-sym          (string->canonical-symbol "ptrdiff_t"))
(define short-sym              (string->canonical-symbol "short"))
(define unsigned-short-sym     (string->canonical-symbol "unsigned-short"))
(define int-sym                (string->canonical-symbol "int"))
(define unsigned-int-sym       (string->canonical-symbol "unsigned-int"))
(define long-sym               (string->canonical-symbol "long"))
(define unsigned-long-sym      (string->canonical-symbol "unsigned-long"))
(define long-long-sym          (string->canonical-symbol "long-long"))
(define unsigned-long-long-sym (string->canonical-symbol "unsigned-long-long"))
(define float-sym              (string->canonical-symbol "float"))
(define double-sym             (string->canonical-symbol "double"))
(define struct-sym             (string->canonical-symbol "struct"))
(define union-sym              (string->canonical-symbol "union"))
(define type-sym               (string->canonical-symbol "type"))
(define pointer-sym            (string->canonical-symbol "pointer"))
(define nonnull-pointer-sym    (string->canonical-symbol "nonnull-pointer"))
(define function-sym           (string->canonical-symbol "function"))
(define nonnull-function-sym   (string->canonical-symbol "nonnull-function"))
(define bool-sym               (string->canonical-symbol "bool"))
(define char-string-sym        (string->canonical-symbol "char-string"))
(define nonnull-char-string-sym(string->canonical-symbol "nonnull-char-string"))
(define nonnull-char-string-list-sym(string->canonical-symbol "nonnull-char-string-list"))
(define ISO-8859-1-string-sym   (string->canonical-symbol "ISO-8859-1-string"))
(define nonnull-ISO-8859-1-string-sym(string->canonical-symbol "nonnull-ISO-8859-1-string"))
(define nonnull-ISO-8859-1-string-list-sym(string->canonical-symbol "nonnull-ISO-8859-1-string-list"))
(define UTF-8-string-sym       (string->canonical-symbol "UTF-8-string"))
(define nonnull-UTF-8-string-sym(string->canonical-symbol "nonnull-UTF-8-string"))
(define nonnull-UTF-8-string-list-sym(string->canonical-symbol "nonnull-UTF-8-string-list"))
(define UTF-16-string-sym      (string->canonical-symbol "UTF-16-string"))
(define nonnull-UTF-16-string-sym(string->canonical-symbol "nonnull-UTF-16-string"))
(define nonnull-UTF-16-string-list-sym(string->canonical-symbol "nonnull-UTF-16-string-list"))
(define UCS-2-string-sym       (string->canonical-symbol "UCS-2-string"))
(define nonnull-UCS-2-string-sym(string->canonical-symbol "nonnull-UCS-2-string"))
(define nonnull-UCS-2-string-list-sym(string->canonical-symbol "nonnull-UCS-2-string-list"))
(define UCS-4-string-sym       (string->canonical-symbol "UCS-4-string"))
(define nonnull-UCS-4-string-sym(string->canonical-symbol "nonnull-UCS-4-string"))
(define nonnull-UCS-4-string-list-sym(string->canonical-symbol "nonnull-UCS-4-string-list"))
(define wchar_t-string-sym     (string->canonical-symbol "wchar_t-string"))
(define nonnull-wchar_t-string-sym(string->canonical-symbol "nonnull-wchar_t-string"))
(define nonnull-wchar_t-string-list-sym(string->canonical-symbol "nonnull-wchar_t-string-list"))
(define VARIANT-sym            (string->symbol "VARIANT"))
(define scheme-object-sym      (string->canonical-symbol "scheme-object"))

;;- - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; Note: the C id prefix must match the definition in the "gambit.h" header file.

(define c-id-prefix "___") ;; Identifier prefix for C identifiers generated by
                           ;; the C-interface and the C back-end.


;;- - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; C types available to the C-interface.

