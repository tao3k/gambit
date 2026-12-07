;;;----------------------------------------------------------------------------

;;; Compile time environments

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; Representation of local variables (up and over) and global variables.

(##define-macro (mk-loc-access src var up over) `(##vector ,var ,up ,over))
(##define-macro (loc-access? x) `(##vector? ,x))
(##define-macro (loc-access-var x) `(##vector-ref ,x 0))
(##define-macro (loc-access-up x) `(##vector-ref ,x 1))
(##define-macro (loc-access-over x) `(##vector-ref ,x 2))

(##define-macro (mk-glo-access src id)
  `(##make-global-var ,id))

(##define-macro (glo-access? x)
  `(##not (##vector? ,x)))

(##define-macro (glo-access-ref var)
  `(##global-var-ref ,var))

(##define-macro (glo-access-set! var val)
  `(##global-var-set! ,var ,val))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; Representation of compile time environments

;; There are 4 types of structures in a compile time environment:
;;
;;    top        end of the environment and container for current state
;;    frame      binding context for variables
;;    macro      binding context for a macro
;;    namespace  binding context for a namespace

(define (##cte-top top-cte)
  (##vector top-cte))

(define (##cte-top? cte)
  (##fx= (##vector-length cte) 1))

(define (##cte-top-cte cte)
  (##vector-ref cte 0))

(define (##cte-top-cte-set! cte new-cte)
  (##vector-set! cte 0 new-cte))

(define (##cte-parent-cte cte)
  (##vector-ref cte 0))

(define (##cte-parent-cte-set! cte new-cte)
  (##vector-set! cte 0 new-cte))

(define (##cte-frame parent-cte vars)
  (##vector parent-cte vars))

(define (##cte-frame? cte)
  (##fx= (##vector-length cte) 2))

(define (##cte-frame-vars cte)
  (##vector-ref cte 1))

(define (##cte-frame-i parent-cte vars)
  (##cte-frame parent-cte
               vars)) ;; equivalent to: (map ##var-i vars)

(define (##var-i name)
  name)

(define (##var-i? x)
  (##not (##pair? x)))

(define (##var-i-name x)
  x)

(define (##var-c name boxed?)
  (##cons name boxed?))

(define (##var-c? x)
  (##pair? x))

(define (##var-c-name x)
  (##car x))

(define (##var-c-boxed? x)
  (##cdr x))

(define (##cte-macro parent-cte name descr)
  (##vector parent-cte name descr))

(define (##cte-macro? cte)
  (and (##fx= (##vector-length cte) 3)
       (##not (##string? (##vector-ref cte 1))))) ;; distinguish from namespace

(define (##cte-macro-name cte)
  (##vector-ref cte 1))

(define (##cte-macro-descr cte)
  (##vector-ref cte 2))

(define (##cte-decl parent-cte name value)
  (##vector parent-cte name value #f))

(define (##cte-decl? cte)
  (##fx= (##vector-length cte) 4))

(define (##cte-decl-name cte)
  (##vector-ref cte 1))

(define (##cte-decl-value cte)
  (##vector-ref cte 2))

(define (##cte-namespace parent-cte prefix aliases)
  (##vector parent-cte prefix aliases))

(define (##cte-namespace? cte)
  (and (##fx= (##vector-length cte) 3)
       (##string? (##vector-ref cte 1)))) ;; distinguish from macro

(define (##cte-namespace-prefix cte)
  (##vector-ref cte 1))

(define (##cte-namespace-aliases cte)
  (##vector-ref cte 2))

(define (##cte-macro-table parent-cte table)
  (##vector parent-cte table #f #f #f))

(define (##cte-macro-table? cte)
  (##fx= (##vector-length cte) 5))

(define (##cte-macro-table-table cte)
  (##vector-ref cte 1))

;; Open-addressed power-of-2 hash table backed purely by plain Scheme vectors
;; (#(slots count), with slots storing alternating (symbol, descr) pairs and
;; #f in unused key slots). Keeping CTE chains pure Scheme vectors avoids
;; embedding ##table / gc-hash-table objects inside interpreted closures and
;; preserves 100% portability across targets and object->u8vector serdes.
(define (##cte-macro-table-make)
  (##vector (##make-vector 32 #f) 0))

(define (##cte-macro-table-copy tbl)
  (let* ((slots (##vector-ref tbl 0))
         (len (##vector-length slots))
         (new-slots (##make-vector len #f)))
    (##subvector-move! slots 0 len new-slots 0)
    (##vector new-slots (##vector-ref tbl 1))))

(define (##cte-macro-table-ref tbl name)
  (let* ((slots (##vector-ref tbl 0))
         (len (##vector-length slots))
         (cap-mask (##fx- (##fxarithmetic-shift-right len 1) 1))
         (step-mask (##fx- len 2)))
    (let loop ((i (##fxarithmetic-shift-left
                   (##fxand (##symbol-hash name) cap-mask)
                   1)))
      (let ((k (##vector-ref slots i)))
        (cond ((##eq? k name)
               (##vector-ref slots (##fx+ i 1)))
              ((##not k)
               #f)
              (else
               (loop (##fxand (##fx+ i 2) step-mask))))))))

(define (##cte-macro-table-insert-slots! slots name descr)
  (let* ((len (##vector-length slots))
         (cap-mask (##fx- (##fxarithmetic-shift-right len 1) 1))
         (step-mask (##fx- len 2)))
    (let loop ((i (##fxarithmetic-shift-left
                   (##fxand (##symbol-hash name) cap-mask)
                   1)))
      (let ((k (##vector-ref slots i)))
        (cond ((##eq? k name)
               (##vector-set! slots (##fx+ i 1) descr)
               #f)
              ((##not k)
               (##vector-set! slots (##fx+ i 1) descr)
               (##vector-set! slots i name)
               #t)
              (else
               (loop (##fxand (##fx+ i 2) step-mask))))))))

(define (##cte-macro-table-set! tbl name descr)
  (let ((slots (##vector-ref tbl 0)))
    (if (##cte-macro-table-insert-slots! slots name descr)
        (let ((count (##fx+ (##vector-ref tbl 1) 1))
              (len (##vector-length slots)))
          (##vector-set! tbl 1 count)
          (if (##fx>= (##fxarithmetic-shift-left count 2) len)
              (let ((new-slots (##make-vector (##fxarithmetic-shift-left len 1) #f)))
                (let loop ((i 0))
                  (if (##fx< i len)
                      (let ((k (##vector-ref slots i)))
                        (if k
                            (##cte-macro-table-insert-slots!
                             new-slots
                             k
                             (##vector-ref slots (##fx+ i 1))))
                        (loop (##fx+ i 2)))))
                (##vector-set! tbl 0 new-slots)))))))

(define (##cte-macro-table-for-each proc tbl)
  (let* ((slots (##vector-ref tbl 0))
         (len (##vector-length slots)))
    (let loop ((i 0))
      (if (##fx< i len)
          (let ((k (##vector-ref slots i)))
            (if k
                (proc k (##vector-ref slots (##fx+ i 1))))
            (loop (##fx+ i 2)))))))
