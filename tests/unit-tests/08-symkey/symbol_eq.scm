(include "#.scm")

;; These names are only called outside test-* in prim_symbol.scm.
(test-eq #t (symbol=? 'a 'a 'a))
(test-eq #f (symbol=? 'a 'b))
(test-eq 'a (string->symbol "a"))
(test-equal "a" (symbol->string 'a))
(test-error-tail type-exception? (symbol=? 'a 1))
(test-error-tail type-exception? (string->symbol 1))
(test-error-tail type-exception? (symbol->string 1))
(test-error-tail wrong-number-of-arguments-exception? (string->symbol))
(test-error-tail wrong-number-of-arguments-exception? (symbol->string))
(test-error-tail wrong-number-of-arguments-exception? (symbol->string 'a 1))

;; names that are special in some of the target languages
(for-each
 (lambda (name)
   (test-eq (string->symbol name) (string->symbol (string-copy name)))
   (test-eq (string->keyword name) (string->keyword (string-copy name))))
 '("__proto__" "constructor" "hasOwnProperty" "toString"))
