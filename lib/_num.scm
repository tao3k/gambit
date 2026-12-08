;;;============================================================================

;;; File: "_num.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2004-2026 by Brad Lucier, All Rights Reserved.

;;;============================================================================

(##include "_num/c-decls.scm")
(##include "_num/exceptions-predicates.scm")
(##include "_num/arithmetic.scm")
(##include "_num/gcd-round.scm")
(##include "_num/trig-hyperbolic.scm")
(##include "_num/sqrt-expt-exact.scm")
(##include "_num/string-conversion.scm")
(##include "_num/bitwise.scm")
(##include "_num/fixnum-ops.scm")

(macro-if-bignum (begin
(##include "_num/bignum-core.scm")
(##include "_num/bignum-mul.scm")
(##include "_num/bignum-div.scm")
))

(##include "_num/exact-int-ops.scm")
(##include "_num/ratnum-ops.scm")
(##include "_num/flonum-ops.scm")
(##include "_num/cpxnum-ops.scm")

;;;============================================================================
