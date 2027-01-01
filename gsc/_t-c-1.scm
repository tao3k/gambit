;;;============================================================================

;;; File: "_t-c-1.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

(include "fixnum.scm")

(include-adt "_envadt.scm")
(include-adt "_gvmadt.scm")
(include-adt "_ptreeadt.scm")
(include-adt "_sourceadt.scm")

'(begin;**************brad
(##include "_gvmadt.scm")
(##include "_utilsadt.scm")
(##include "_hostadt.scm")
)

(##include "_t-c-1/target-params.scm")
(##include "_t-c-1/mir/abi-layout.scm")
(##include "_t-c-1/mir/helpers.scm")
(##include "_t-c-1/mir/eligibility.scm")
(##include "_t-c-1/mir/emit-ctx.scm")
(##include "_t-c-1/mir/emit-f64-cond.scm")
(##include "_t-c-1/mir/emit-expr.scm")
(##include "_t-c-1/mir/emit-data.scm")
(##include "_t-c-1/mir/emit-module.scm")
(##include "_t-c-1/mir/emit-dyn-o1.scm")
(##include "_t-native/buf.scm")
(##include "_t-native/arm64.scm")
(##include "_t-native/arm64-fp.scm")
(##include "_t-native/macho64.scm")
(##include "_t-native/abi-layout.scm")
(##include "_t-native/module-meta.scm")
(##include "_t-native/data.scm")
(##include "_t-native/eligibility.scm")
(##include "_t-native/lower-gc.scm")
(##include "_t-native/lower-expr.scm")
(##include "_t-native/lower-cond.scm")
(##include "_t-native/lower-stmt.scm")
(##include "_t-native/driver.scm")
(##include "_t-c-1/module-dump-core.scm")
(##include "_t-c-1/sym-key-glo-dump.scm")
(##include "_t-c-1/link-file-gen.scm")
(##include "_t-c-1/zero-gc-c99-types.scm")
(##include "_t-c-1/zero-gc-c99-bounds.scm")
(##include "_t-c-1/zero-gc-c99-ipc.scm")
(##include "_t-c-1/zero-gc-c99-sroa.scm")
(##include "_t-c-1/zero-gc-c99.scm")
(##include "_t-c-1/zero-gc-c99-driver.scm")
(##include "_t-c-1/zero-gc-bare.scm")
