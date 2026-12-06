(include "#.scm")

;; current-readtable is a parameter; extra args raise nontail, not test-error-tail.
(test-assert (readtable? (current-readtable)))

;; The gsi script line normally enables keywords on the input readtable.
(define (read-script-key)
  (let* ((rt (readtable-keywords-allowed?-set (current-readtable) #f))
         (port (open-input-string "#!/usr/bin/gsi\nkey:"))
         (script (##read-all-as-a-begin-expr-from-port port rt)))
    (cadr (##desourcify (vector-ref script 1)))))

(let ((setup ##readtable-setup-for-language!))
  (dynamic-wind
    (lambda () (##readtable-setup-for-language-set! (lambda (rt language) (void))))
    (lambda () (test-equal (string->symbol "key:") (read-script-key)))
    (lambda () (##readtable-setup-for-language-set! setup))))

(test-equal (string->keyword "key") (read-script-key))
