;;;============================================================================

;;; File: "_kernel/alloc-univ.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

;;;============================================================================


   (define-prim (##make-vector k #!optional (fill 0))
     (##make-vector k fill))

   (define-prim (##make-string k #!optional (fill #\nul))
     (##make-string k fill))

   (define-prim (##make-u8vector k #!optional (fill 0))
     (##make-u8vector k fill))

   (macro-if-s8vector
   (define-prim (##make-s8vector k #!optional (fill 0))
     (##make-s8vector k fill)))

   (macro-if-u16vector
   (define-prim (##make-u16vector k #!optional (fill 0))
     (##make-u16vector k fill)))

   (macro-if-s16vector
   (define-prim (##make-s16vector k #!optional (fill 0))
     (##make-s16vector k fill)))

   (macro-if-u32vector
   (define-prim (##make-u32vector k #!optional (fill 0))
     (##make-u32vector k fill)))

   (macro-if-s32vector
   (define-prim (##make-s32vector k #!optional (fill 0))
     (##make-s32vector k fill)))

   (macro-if-u64vector
   (define-prim (##make-u64vector k #!optional (fill 0))
     (##make-u64vector k fill)))

   (macro-if-s64vector
   (define-prim (##make-s64vector k #!optional (fill 0))
     (##make-s64vector k fill)))

   (macro-if-f32vector
   (define-prim (##make-f32vector k #!optional (fill 0.0))
     (##make-f32vector k fill)))

   (define-prim (##make-f64vector k #!optional (fill 0.0))
     (##make-f64vector k fill))

   (define-prim (##make-values k #!optional (fill 0))
     (##make-values k fill))

