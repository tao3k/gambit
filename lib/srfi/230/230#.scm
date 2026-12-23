;;;============================================================================

;;; File: "230#.scm"

;;; SRFI 230: Atomic Operations

;;;============================================================================

(##namespace ("srfi/230#"
  memory-order
  memory-order?
  make-atomic-flag
  make-padded-atomic-flag
  atomic-flag?
  atomic-flag-test-and-set!
  atomic-flag-clear!
  make-atomic-box
  make-padded-atomic-box
  atomic-box?
  atomic-box-ref
  atomic-box-set!
  atomic-box-swap!
  atomic-box-compare-and-swap!
  make-atomic-fxbox
  make-padded-atomic-fxbox
  atomic-fxbox?
  atomic-fxbox-ref
  atomic-fxbox-set!
  atomic-fxbox-swap!
  atomic-fxbox-compare-and-swap!
  atomic-fxbox+/fetch!
  atomic-fxbox-/fetch!
  atomic-fxbox-and/fetch!
  atomic-fxbox-ior/fetch!
  atomic-fxbox-xor/fetch!
  make-atomic-pair
  make-padded-atomic-pair
  atomic-pair?
  atomic-pair-ref
  atomic-pair-set!
  atomic-pair-swap!
  atomic-pair-compare-and-swap!
  atomic-fence))

;; SRFI 230: Only the name of <memory-order symbol> is significant, even if
;; lexically shadowed, and any other symbol is a syntax violation.
(##define-syntax memory-order
  (lambda (src)
    (let* ((s (if (##source? src) src (##make-source src #f)))
           (form (##source-strip s)))
      (if (and (##pair? form)
               (##pair? (##cdr form))
               (##null? (##cddr form)))
          (let ((sym (##source-strip (##cadr form))))
            (if (and (##symbol? sym)
                     (or (##eq? sym 'relaxed)
                         (##eq? sym 'acquire)
                         (##eq? sym 'release)
                         (##eq? sym 'acquire-release)
                         (##eq? sym 'sequentially-consistent)))
                (##sourcify (##list (##sourcify '##quote s)
                                    (##sourcify sym s))
                            s)
                (##raise-expression-parsing-exception
                 'ill-formed-special-form
                 s)))
          (##raise-expression-parsing-exception
           'ill-formed-special-form
           s)))))

;;;============================================================================
