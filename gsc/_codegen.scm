;;;============================================================================

;;; File: "_codegen.scm"

;;; Copyright (c) 2010-2018 by Marc Feeley, All Rights Reserved.

;;;============================================================================

;;; This module implements the code generation infrastructure.

(namespace ("_codegen#") ("" include))
(include "~~lib/gambit#.scm")

(include "_asm#.scm")
(include "_codegen#.scm")

(codegen-implement)

;;;============================================================================
(include "_codegen/context-and-accessors.scm")
(include "_codegen/labels-and-encoding.scm")
(include "_codegen/fixups-and-object-table.scm")
