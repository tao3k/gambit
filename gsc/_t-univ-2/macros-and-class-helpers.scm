;;----------------------------------------------------------------------------

(define (univ-class
         root-name
         properties
         extends
         class-fields
         instance-fields
         class-methods
         instance-methods
         class-classes
         constructor
         inits)
  (vector 'class
          root-name
          properties
          extends
          class-fields
          instance-fields
          class-methods
          instance-methods
          class-classes
          constructor
          inits))

(define (univ-class-root-name class-descr)        (vector-ref class-descr 1))
(define (univ-class-properties class-descr)       (vector-ref class-descr 2))
(define (univ-class-extends class-descr)          (vector-ref class-descr 3))
(define (univ-class-class-fields class-descr)     (vector-ref class-descr 4))
(define (univ-class-instance-fields class-descr)  (vector-ref class-descr 5))
(define (univ-class-class-methods class-descr)    (vector-ref class-descr 6))
(define (univ-class-instance-methods class-descr) (vector-ref class-descr 7))
(define (univ-class-class-classes class-descr)    (vector-ref class-descr 8))
(define (univ-class-constructor class-descr)      (vector-ref class-descr 9))
(define (univ-class-inits class-descr)            (vector-ref class-descr 10))

(define (univ-method
         name
         properties
         result-type
         params
         #!optional
         (attribs '())
         (body #f)
         (modifier #f))
  (vector 'method
          name
          properties
          result-type
          params
          attribs
          body
          modifier))

(define (univ-method-name method-descr)        (vector-ref method-descr 1))
(define (univ-method-properties method-descr)  (vector-ref method-descr 2))
(define (univ-method-result-type method-descr) (vector-ref method-descr 3))
(define (univ-method-params method-descr)      (vector-ref method-descr 4))
(define (univ-method-attribs method-descr)     (vector-ref method-descr 5))
(define (univ-method-body method-descr)        (vector-ref method-descr 6))
(define (univ-method-modifier method-descr)    (vector-ref method-descr 7))

(define (univ-method? x) (eq? (vector-ref x 0) 'method))

(define (univ-field name type #!optional (init #f) (properties '()))
  (vector 'field name properties type init))

(define (univ-field-name field-descr)       (vector-ref field-descr 1))
(define (univ-field-properties field-descr) (vector-ref field-descr 2))
(define (univ-field-type field-descr)       (vector-ref field-descr 3))
(define (univ-field-init field-descr)       (vector-ref field-descr 4))

(define (univ-field-inherited? field-descr)
  (memq 'inherited (univ-field-properties field-descr)))

(define (univ-decl-properties decl) (vector-ref decl 2))

(define (univ-def-kind x) (if (vector? x) (vector-ref x 0) 'init))

(define (univ-rename-fields ctx fields)
  (map (lambda (f)
         (univ-field (univ-field-rename ctx (univ-field-name f))
                     (univ-field-type f)
                     (univ-field-init f)
                     (univ-field-properties f)))
       fields))

;;----------------------------------------------------------------------------

(define univ-rtlib-feature-table (make-table))

(define (univ-rtlib-feature ctx feature)
  (let ((f (table-ref univ-rtlib-feature-table feature #f)))
    (if f
        ((vector-ref f 1) ctx feature)
        (old-univ-rtlib-feature ctx feature))))

(define (univ-define-rtlib-feature name feature)
  (table-set! univ-rtlib-feature-table name (vector 'field feature)))

;; Emit one top-level procedure per registration group. Pass the original
;; local bindings explicitly so installation order and captures are unchanged.
(define-macro (univ-rtlib-features . forms)
  (let collect ((rest forms) (locals '()) (parameters '()))
    (if (and (pair? rest) (eq? (caar rest) 'define))
        (let ((binding (cadar rest)))
          (collect (cdr rest)
                   (cons (car rest) locals)
                   (cons (if (pair? binding) (car binding) binding)
                         parameters)))
        (let ((names
               (map (lambda (group)
                      (string->symbol
                       (string-append "univ-install-rtlib-"
                                      (symbol->string (cadr group)))))
                    rest))
              (params (reverse parameters)))
          `(begin
             ,@(map (lambda (name group)
                      `(define (,name ,@params)
                         (declare (not inline))
                         ,@(cddr group)))
                    names rest)
             (let ()
               (declare (not inline))
               ,@(reverse locals)
               ,@(map (lambda (name) `(,name ,@params)) names)))))))

