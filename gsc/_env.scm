;;;============================================================================

;;; File: "_env.scm"

;;; Copyright (c) 1994-2021 by Marc Feeley, All Rights Reserved.

(include "fixnum.scm")

(include     "_envadt.scm")
(include-adt "_gvmadt.scm")
(include-adt "_ptreeadt.scm")
(include-adt "_sourceadt.scm")

;;;----------------------------------------------------------------------------

;;;; Environment manipulation and declaration handling module

;;;----------------------------------------------------------------------------

(include "_env/var-and-namespace-lookup.scm")
(include "_env/namespace-and-decl-ops.scm")
(include "_env/name-predicates-and-decls.scm")
