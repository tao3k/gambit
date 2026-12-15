;;;============================================================================

;;; File: "_module.scm"

;;; Copyright (c) 1994-2024 by Marc Feeley, All Rights Reserved.

;;;============================================================================

(##include "_module#.scm")

(implement-type-modref)


(##include "_module/modref-and-parse.scm")
(##include "_module/search-and-build-path.scm")
(##include "_module/compile-install-load.scm")
(##include "_module/aliases-and-syntax.scm")
