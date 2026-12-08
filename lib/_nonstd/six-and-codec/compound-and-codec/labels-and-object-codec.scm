
;; There is no predefined semantics for the following infix forms:
;;
;; (define-runtime-macro (six.label identifier stat)
;;   `(void))
;;
;; (define-runtime-macro (six.goto expr)
;;   `(void))
;;
;; (define-runtime-macro (six.switch expr stat)
;;   `(void))
;;
;; (define-runtime-macro (six.case expr stat)
;;   `(void))
;;
;; (define-runtime-macro (six.break)
;;   `(void))
;;
;; (define-runtime-macro (six.continue)
;;   `(void))
;;
;; (define-runtime-macro (six.return . expr)
;;   `(void))
;;
;; (define-runtime-macro (six.clause expr)
;;   `(void))
;;
;; (define-runtime-macro (six.x:-y x y)
;;   `(void))
;;
;; (define-runtime-macro (six.!)
;;   `(void))
;;
;; (define-runtime-macro (six.**x x)
;;   `(void))
;;
;; (define-runtime-macro (six.import x)
;;   `(void))
;;
;; (define-runtime-macro (six.from-import x y)
;;   `(void))
;;
;; (define-runtime-macro (six.from-import-* x)
;;   `(void))
;;
;; (define-runtime-macro (six.xinstanceofy x y)
;;   `(void))
;;
;; (define-runtime-macro (six.typeofx x)
;;   `(void))
;;
;; (define-runtime-macro (six.awaitx x)
;;   `(void))
;;
;; (define-runtime-macro (six.asyncx x)
;;   `(void))
;;
;; (define-runtime-macro (six.yieldx x)
;;   `(void))

;;;----------------------------------------------------------------------------

;;; Object encoding/decoding.

(define-prim (##object->encoding obj)
  (let* ((hi (##type-cast obj (macro-type-fixnum)))
         (lo (##type obj)))
    (##+ (##arithmetic-shift
          (if (##fx< hi 0) (##- hi ##bignum.2*min-fixnum) hi)
          2)
         lo)))

(define-prim (##encoding->object encoding)
  (let* ((hi (##arithmetic-shift encoding -2))
         (lo (##bitwise-and encoding 3))
         (x (if (##fixnum? hi) hi (##+ hi ##bignum.2*min-fixnum))))
    (##type-cast x lo)))

;;;============================================================================
