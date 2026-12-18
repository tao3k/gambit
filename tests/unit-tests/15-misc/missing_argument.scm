(include "#.scm")

(declare (extended-bindings))

;; The missing argument object, #!missing-argument.

(define ma '#!missing-argument)

;; It self-evaluates, and is eq? to itself only.

(test-assert (eq? ma #!missing-argument))
(test-assert (eq? '#!missing-argument #!missing-argument))
(test-assert (eq? ma (car (list #!missing-argument))))
(test-assert (not (eq? ma (##absent-object))))
(test-assert (not (eq? ma #!void)))
(test-assert (not (eq? ma #f)))
(test-assert (not (eq? ma #!unbound)))
(test-assert (not (eq? ma #!unbound2)))
(test-assert (not (eq? ma #!optional)))
(test-assert (not (eq? ma #!eof)))
(test-assert (not (eq? ma '())))
(test-assert (eqv? ma #!missing-argument))
(test-assert (equal? (list ma) (list #!missing-argument)))
(test-assert (not (symbol? ma)))
(test-assert (not (procedure? ma)))

;; Writing and reading.

(test-equal "#!missing-argument" (object->string ma))
(test-equal "(#!missing-argument)" (object->string (list ma)))
(test-equal "#!missing-argument"
            (call-with-output-string "" (lambda (p) (write ma p))))
(test-equal "#!missing-argument"
            (call-with-output-string "" (lambda (p) (display ma p))))
(test-assert (eq? ma (with-input-from-string "#!missing-argument" read)))
(test-assert (eq? ma (with-input-from-string (object->string ma) read)))
(test-equal (list 1 ma 2)
            (with-input-from-string "(1 #!missing-argument 2)" read))
(test-assert (eq? ma (eval '#!missing-argument)))
(test-assert (eq? ma (eval ''#!missing-argument)))

;; Serialization.

(test-assert (eq? ma (u8vector->object (object->u8vector ma))))
(test-equal (vector 1 ma "x")
            (u8vector->object (object->u8vector (vector 1 ma "x"))))

;; Use as the constant default of an optional parameter: an explicitly
;; passed absent object is an ordinary argument.

(define (which #!optional (x '#!missing-argument))
  (if (##eq? x '#!missing-argument) 'omitted 'supplied))

(define (which2 a #!optional (x #!missing-argument) (y #!missing-argument))
  (list a
        (if (##eq? x #!missing-argument) 'omitted x)
        (if (##eq? y #!missing-argument) 'omitted y)))

(define (run f) (list (f) (f (##absent-object)) (f '#(#!void)) (f #!void)))

(test-equal '(omitted supplied supplied supplied) (run which))
(test-equal '(omitted supplied supplied supplied)
            (run (lambda (#!optional (x '#!missing-argument))
                   (if (##eq? x '#!missing-argument) 'omitted 'supplied))))
(test-equal '(1 omitted omitted) (which2 1))
(test-equal '(1 2 omitted) (which2 1 2))
(test-equal '(1 2 3) (which2 1 2 3))
(test-assert (eq? (##absent-object) (cadr (which2 1 (##absent-object)))))

;; In the C runtime it is the special immediate -12.  (##type-cast is the
;; identity in the universal backends, which represent it with a class.)

(define-macro (unless-target-js . body)
  (let ((t (with-exception-catcher
            (lambda (e) 'C)
            (lambda () (compilation-target)))))
    (if (memq 'js (if (pair? t) t (list t)))
        '(begin)
        `(begin ,@body))))

(unless-target-js
 (test-assert (eq? ma (##type-cast -12 (##type #f)))))
