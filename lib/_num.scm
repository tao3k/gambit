;;;============================================================================

;;; File: "_num.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2004-2026 by Brad Lucier, All Rights Reserved.

;;;============================================================================

(##include "_num/c-decls-and-predicates.scm")
(##include "_num/arithmetic-basic.scm")
(##include "_num/arithmetic-div-gcd.scm")
(##include "_num/gcd-lcm-and-round.scm")
(##include "_num/transcendental-log-trig.scm")
(##include "_num/expt-and-sqrt.scm")
(##include "_num/number-to-string.scm")
(##include "_num/string-to-number.scm")
(##include "_num/bitwise-lists-and-vectors.scm")
(##include "_num/bitwise-and-fixnum.scm")
(macro-if-bignum (begin

;;; Bignum related constants.

(##include "_num/bignum-core.scm")
(##include "_num/bignum-mul.scm")
(##include "_num/bignum-shift-and-div.scm")
))

(##include "_num/exact-int-and-ratnum.scm")
(##include "_num/flonum-ops.scm")
(##include "_num/flonum-exact-and-random.scm")
