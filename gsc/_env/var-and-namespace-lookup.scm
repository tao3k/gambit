(define next-var-stamp #f)

(define (var-lexical-level var)
  (let ((bound (var-bound var)))
    (if (or (eq? bound #f) (eq? bound #t))
        0
        (let loop ((node bound) (n 0))
          (if node
              (loop (node-parent node)
                    (+ n (if (prc? node) 1 0)))
              n)))))


;; temporary variables are used to name intermediate values

(define (make-temp-var name)
  (make-var name #t (ptset-empty) (ptset-empty) #f #t))

;; special variable used to denote the return address of a procedure

(define ret-var '())
(define ret-var-set '())

;; special variable used to denote the pointer to the closed variables

(define closure-env-var '())

;; special variable used to denote empty slots

(define empty-var '())

(define (resize-var-list lst n)
  (let loop ((lst lst) (n n))
    (cond ((= n 0) lst)
          ((< n 0) (loop (cdr lst) (+ n 1)))
          (else    (loop (cons empty-var lst) (- n 1))))))

;; structure that represents environments:

(define make-global-environment #f)
(set! make-global-environment
  (lambda ()
    (env-frame #f '())))

(define (env-frame env vars)
  (vector
   ;; All functional views of the frame share the ordered list and, for a
   ;; global frame, its name index. Lexical frames keep the existing list.
   (cons vars
         (and (not env)
              (let ((index (make-table 'test: eq?)))
                (for-each
                 (lambda (var)
                   (let ((name (var-name var)))
                     (if (not (table-ref index name #f))
                         (table-set! index name var))))
                 vars)
                index)))
   ;; macro definitions
   '()
   ;; declarations
   (if env (env-decl-ref env) '())
   ;; namespace
   '()
   ;; parent env
   env
   ;; externals. This field is only used in the global environment, but many
   ;; functional setter functions assume `make-global-environment` and
   ;; `env-frame` return the same shape of object.
   (if env (env-externals-ref env) (make-table))))

(define (env-new-var! env name source)
  (let* ((glob (not (env-parent-ref env)))
         (var (make-var name (not glob) (ptset-empty) (ptset-empty) source #f))
         (frame (vector-ref env 0)))
    (if glob
        (table-set! (cdr frame) name var))
    (set-car! frame (cons var (car frame)))
    var))

(define (env-macro env name def)
  (let ((name* (or (and (not (full-name? name))
                        (env-namespace-lookup env name))
                   name)))
    (env-macros-set env (cons (cons name* def) (env-macros-ref env)))))

(define (env-macros-set env macro)
  (vector (vector-ref env 0)
          macro
          (env-decl-ref env)
          (env-namespace-ref env)
          (env-parent-ref env)
          (env-externals-ref env)))

(define (env-declare env d)
  (env-decl-set env (cons d (env-decl-ref env))))

(define (env-decl-set env decl)
  (vector (vector-ref env 0)
          (env-macros-ref env)
          decl
          (env-namespace-ref env)
          (env-parent-ref env)
          (env-externals-ref env)))

(define (env-namespace env n)
  (env-namespace-set env (cons n (env-namespace-ref env))))

(define (env-namespace-set env namespace)
  (vector (vector-ref env 0)
          (env-macros-ref env)
          (env-decl-ref env)
          namespace
          (env-parent-ref env)
          (env-externals-ref env)))

(define (env-vars-ref env)              (car (vector-ref env 0)))
(define (env-macros-ref env)            (vector-ref env 1))
(define (env-decl-ref env)              (vector-ref env 2))
(define (env-namespace-ref env)         (vector-ref env 3))
(define (env-parent-ref env)            (vector-ref env 4))
(define (env-externals-ref env)         (vector-ref env 5))

(define (env-frame-lookup-var env name)
  (let* ((frame (vector-ref env 0))
         (index (cdr frame)))
    (if index
        (table-ref index name #f)
        (let loop ((vars (car frame)))
          (and (pair? vars)
               (let ((var (car vars)))
                 (if (eq? (var-name var) name)
                     var
                     (loop (cdr vars)))))))))

(define (env-namespace-lookup env name)
  (let loop ((lst (env-namespace-ref env)))
    (if (pair? lst)
        (let* ((x (car lst))
               (space (car x))
               (aliases (cdr x)))
          (if (null? aliases)
              (make-full-name space name)
              (let ((a (assq name aliases)))
                (if a
                    (make-full-name space (cdr a))
                    (loop (cdr lst))))))
        #f)))

