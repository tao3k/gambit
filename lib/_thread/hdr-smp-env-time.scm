;;;----------------------------------------------------------------------------

;;; Representation of dynamic environments.

;; The dynamic environment contains the set of dynamically bound
;; "parameters" (such as the current input port and current exception
;; handler) that is attached to a continuation, and thereby to a
;; thread.

;; The dynamic environment stores the bindings of normal parameters in
;; a binary tree ordered using an integer identifier attached to the
;; parameter.  Some frequently used parameters (such as the current
;; input port and exception handler) are stored separately.

(##define-macro (macro-make-denv local dynwind im ds eh ip op rc)
  `(##vector ,local ,dynwind ,im ,ds ,eh ,ip ,op ,rc))
(##define-macro (macro-denv-local d)                    `(macro-vector-slot 0 ,d))
(##define-macro (macro-denv-local-set! d x)             `(macro-vector-slot 0 ,d ,x))
(##define-macro (macro-denv-dynwind d)                  `(macro-vector-slot 1 ,d))
(##define-macro (macro-denv-dynwind-set! d x)           `(macro-vector-slot 1 ,d ,x))
(##define-macro (macro-denv-interrupt-mask d)           `(macro-vector-slot 2 ,d))
(##define-macro (macro-denv-interrupt-mask-set! d x)    `(macro-vector-slot 2 ,d ,x))
(##define-macro (macro-denv-debugging-settings d)       `(macro-vector-slot 3 ,d))
(##define-macro (macro-denv-debugging-settings-set! d x)`(macro-vector-slot 3 ,d ,x))
(##define-macro (macro-denv-exception-handler d)        `(macro-vector-slot 4 ,d))
(##define-macro (macro-denv-exception-handler-set! d x) `(macro-vector-slot 4 ,d ,x))
(##define-macro (macro-denv-input-port d)               `(macro-vector-slot 5 ,d))
(##define-macro (macro-denv-input-port-set! d x)        `(macro-vector-slot 5 ,d ,x))
(##define-macro (macro-denv-output-port d)              `(macro-vector-slot 6 ,d))
(##define-macro (macro-denv-output-port-set! d x)       `(macro-vector-slot 6 ,d ,x))
(##define-macro (macro-denv-repl-context d)             `(macro-vector-slot 7 ,d))
(##define-macro (macro-denv-repl-context-set! d x)      `(macro-vector-slot 7 ,d ,x))

;;; Environment tree nodes.

(##define-macro (macro-make-env pv l r)        `(##vector ,pv ,l ,r))
(##define-macro (macro-env-param-val e)        `(macro-vector-slot 0 ,e))
(##define-macro (macro-env-param-val-set! e x) `(macro-vector-slot 0 ,e ,x))
(##define-macro (macro-env-left e)             `(macro-vector-slot 1 ,e))
(##define-macro (macro-env-left-set! e x)      `(macro-vector-slot 1 ,e ,x))
(##define-macro (macro-env-right e)            `(macro-vector-slot 2 ,e))
(##define-macro (macro-env-right-set! e x)     `(macro-vector-slot 2 ,e ,x))

;;; Dynamic-wind frames.

(##define-macro (macro-make-dynwind level before after cont)
  `(##vector ,level ,before ,after ,cont))
(##define-macro (macro-dynwind-level d)         `(macro-vector-slot 0 ,d))
(##define-macro (macro-dynwind-level-set! d x)  `(macro-vector-slot 0 ,d ,x))
(##define-macro (macro-dynwind-before d)        `(macro-vector-slot 1 ,d))
(##define-macro (macro-dynwind-before-set! d x) `(macro-vector-slot 1 ,d ,x))
(##define-macro (macro-dynwind-after d)         `(macro-vector-slot 2 ,d))
(##define-macro (macro-dynwind-after-set! d x)  `(macro-vector-slot 2 ,d ,x))
(##define-macro (macro-dynwind-cont d)          `(macro-vector-slot 3 ,d))
(##define-macro (macro-dynwind-cont-set! d x)   `(macro-vector-slot 3 ,d ,x))

;;; Parameter descriptors.

(##define-macro (macro-make-parameter-descr value hash set-filter get-filter)
  `(##vector ,value ,hash ,set-filter ,get-filter))

(##define-macro (macro-parameter-descr-value p)         `(macro-vector-slot 0 ,p))
(##define-macro (macro-parameter-descr-value-set! p x)  `(macro-vector-slot 0 ,p ,x))
(##define-macro (macro-parameter-descr-hash p)          `(macro-vector-slot 1 ,p))
(##define-macro (macro-parameter-descr-hash-set! p x)   `(macro-vector-slot 1 ,p ,x))
(##define-macro (macro-parameter-descr-set-filter p)    `(macro-vector-slot 2 ,p))
(##define-macro (macro-parameter-descr-set-filter-set! p x) `(macro-vector-slot 2 ,p ,x))
(##define-macro (macro-parameter-descr-get-filter p)    `(macro-vector-slot 3 ,p))
(##define-macro (macro-parameter-descr-get-filter-set! p x) `(macro-vector-slot 3 ,p ,x))

;;; Binding of special dynamic variables.

(##define-macro (macro-denv-set denv var val)
  `(let ((denv ,denv) (val ,val))

     (##declare (not interrupts-enabled))

     (macro-make-denv
      (macro-denv-local denv)
      ,(if (eq? var 'dynwind)
           `val
           `(macro-denv-dynwind denv))
      ,(if (eq? var 'interrupt-mask)
           `val
           `(macro-denv-interrupt-mask denv))
      ,(if (eq? var 'debugging-settings)
           `val
           `(macro-denv-debugging-settings denv))
      ,(if (eq? var 'exception-handler)
           `(##cons ##current-exception-handler val)
           `(macro-denv-exception-handler denv))
      ,(if (eq? var 'input-port)
           `(##cons ##current-input-port val)
           `(macro-denv-input-port denv))
      ,(if (eq? var 'output-port)
           `(##cons ##current-output-port val)
           `(macro-denv-output-port denv))
      ,(if (eq? var 'repl-context)
           `(##cons #f val)
           `(macro-denv-repl-context denv)))))

(##define-macro (macro-dynamic-bind var val thunk)
  `(##dynamic-env-bind
    (macro-denv-set (macro-thread-denv (macro-current-thread)) ,var ,val)
    ,thunk))

(##define-macro (macro-current-interrupt-mask)
  `(macro-denv-interrupt-mask (macro-thread-denv (macro-current-thread))))

(##define-macro (macro-debugging-settings-port)
  `(macro-denv-debugging-settings (macro-thread-denv (macro-current-thread))))

(##define-macro (macro-current-exception-handler)
  `(##cdr
    (macro-denv-exception-handler (macro-thread-denv (macro-current-thread)))))

(##define-macro (macro-current-exception-handler-set! val)
  `(##set-cdr!
    (macro-denv-exception-handler (macro-thread-denv (macro-current-thread)))
    ,val))

(##define-macro (macro-current-input-port)
  `(##cdr
    (macro-denv-input-port (macro-thread-denv (macro-current-thread)))))

(##define-macro (macro-current-input-port-set! val)
  `(##set-cdr!
    (macro-denv-input-port (macro-thread-denv (macro-current-thread)))
    ,val))

(##define-macro (macro-current-output-port)
  `(##cdr
    (macro-denv-output-port (macro-thread-denv (macro-current-thread)))))

(##define-macro (macro-current-output-port-set! val)
  `(##set-cdr!
    (macro-denv-output-port (macro-thread-denv (macro-current-thread)))
    ,val))

(##define-macro (macro-current-repl-context)
  `(##cdr
    (macro-denv-repl-context (macro-thread-denv (macro-current-thread)))))

(##define-macro (macro-current-repl-context-set! val)
  `(##set-cdr!
    (macro-denv-repl-context (macro-thread-denv (macro-current-thread)))
    ,val))

;;; Exception raising.

(##define-macro (macro-raise obj)
  `(let ((obj ,obj))
     (##declare
      (not safe) ;; avoid procedure check on the call to the handler
      (interrupts-enabled)) ;; make sure exceptions can be interrupted
     (if (macro-current-thread)
         ((macro-current-exception-handler) obj)
         (##exit-with-exception obj)))) ;; exit when exception is raised
                                        ;; before thread system is initialized

(##define-macro (macro-abort obj)
  `(let ((obj ,obj))
     (macro-raise obj)
     (##abort (macro-make-noncontinuable-exception obj))))

;;;----------------------------------------------------------------------------

;;; Representation of time objects.

(define-type time
  id: 9700b02a-724f-4888-8da8-9b0501836d8e
  type-exhibitor: macro-type-time
  constructor: macro-make-time
  implementer: implement-type-time
  opaque:
  macros:
  prefix: macro-

  unprintable:
  no-functional-setter:

  point
  ;; the following fields are for eventual compatibility with srfi-19
  type
  second
  nanosecond
)

(##define-macro (macro-absrel-time? obj)
  `(let ((obj ,obj))
     (or (##real? obj)
         (macro-time? obj))))

(##define-macro (macro-absrel-time-or-false? obj)
  `(let ((obj ,obj))
     (or (##not obj)
         (macro-absrel-time? obj))))

;;;----------------------------------------------------------------------------

;;; Root thread settings.

(##define-macro (macro-thread-root-base-priority)
  (exact->inexact 0))

(##define-macro (macro-thread-root-quantum)
  (exact->inexact 2/100))

(##define-macro (macro-thread-root-priority-boost)
  (exact->inexact (expt 10 -6)))

(##define-macro (macro-default-heartbeat-interval)
  (exact->inexact 1/100))

