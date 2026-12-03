;;;============================================================================

;;; File: "_ptree1.scm"

;;; Copyright (c) 1994-2025 by Marc Feeley, All Rights Reserved.

(include "fixnum.scm")

(include-adt "_envadt.scm")
(include-adt "_gvmadt.scm")
(include     "_ptreeadt.scm")
(include-adt "_sourceadt.scm")

'(begin;**************brad
(##include "_sourceadt.scm")
(##include "_envadt.scm")
(##include "_utilsadt.scm")
(##include "_hostadt.scm")
)

;;;----------------------------------------------------------------------------
;;
;; Parse tree manipulation module: (part 1)
;; ------------------------------

;; This module contains procedures to construct the parse tree of a Scheme
;; expression and manipulate the parse tree.

(define next-node-stamp #f)

(define (node-children-set! x y)
  (vector-set! x 2 y)
  (for-each (lambda (child) (node-parent-set! child x)) y)
  (node-fv-invalidate! x))

(define (node-fv-invalidate! x)
  (let loop ((node x))
    (if node
      (begin
        (node-fv-set! node #t)
        (node-bfv-set! node #t)
        (loop (node-parent node))))))

(##include "_ptree1/adt-and-utils.scm")
(##include "_ptree1/normalize-and-top.scm")
(##include "_ptree1/pt-core-and-lambda.scm")
(##include "_ptree1/pt-body-and-control.scm")
(##include "_ptree1/syntax-predicates-and-bindings.scm")
(##include "_ptree1/declarations-and-macros.scm")
