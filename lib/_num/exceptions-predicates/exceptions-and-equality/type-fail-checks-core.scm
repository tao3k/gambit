;;;============================================================================

;;; File: "_num/exceptions-predicates.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2004-2026 by Brad Lucier, All Rights Reserved.

;;;============================================================================

;;;============================================================================

;;; Implementation of exceptions.

(implement-library-type-range-exception)

(define-prim (##raise-range-exception arg-num proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   arg-num
   #f
   #f
   (lambda (procedure arguments arg-num dummy1 dummy2)
     (macro-raise
      (macro-make-range-exception procedure arguments arg-num)))))

(implement-library-type-divide-by-zero-exception)

(define-prim (##raise-divide-by-zero-exception proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   #f
   #f
   #f
   (lambda (procedure arguments dummy1 dummy2 dummy3)
     (macro-raise
      (macro-make-divide-by-zero-exception procedure arguments)))))

(implement-library-type-fixnum-overflow-exception)

(define-prim (##raise-fixnum-overflow-exception proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   #f
   #f
   #f
   (lambda (procedure arguments dummy1 dummy2 dummy3)
     (macro-raise
      (macro-make-fixnum-overflow-exception procedure arguments)))))

;;;----------------------------------------------------------------------------

;;; Define type checking procedures.
;;; If you add another, update the list in _repl.scm.

(define-fail-check-type exact-unsigned-int8 'exact-unsigned-int8)
(define-fail-check-type exact-unsigned-int8-list 'exact-unsigned-int8-list)

(macro-if-s8vector
 (begin
   (define-fail-check-type exact-signed-int8 'exact-signed-int8)
   (define-fail-check-type exact-signed-int8-list 'exact-signed-int8-list)))

(macro-if-u16vector
 (begin
   (define-fail-check-type exact-unsigned-int16 'exact-unsigned-int16)
   (define-fail-check-type exact-unsigned-int16-list 'exact-unsigned-int16-list)))

(macro-if-s16vector
 (begin
   (define-fail-check-type exact-signed-int16 'exact-signed-int16)
   (define-fail-check-type exact-signed-int16-list 'exact-signed-int16-list)))


(macro-if-u32vector
 (begin
   (define-fail-check-type exact-unsigned-int32 'exact-unsigned-int32)
   (define-fail-check-type exact-unsigned-int32-list 'exact-unsigned-int32-list)))

(macro-if-s32vector
 (begin
   (define-fail-check-type exact-signed-int32 'exact-signed-int32)
   (define-fail-check-type exact-signed-int32-list 'exact-signed-int32-list)))

(macro-if-u64vector
 (begin
   (define-fail-check-type exact-unsigned-int64 'exact-unsigned-int64)
   (define-fail-check-type exact-unsigned-int64-list 'exact-unsigned-int64-list)))

(macro-if-s64vector
 (begin
   (define-fail-check-type exact-signed-int64 'exact-signed-int64)
   (define-fail-check-type exact-signed-int64-list 'exact-signed-int64-list)))

(define-fail-check-type inexact-real 'inexact-real)
(define-fail-check-type inexact-real-list 'inexact-real-list)

(define-fail-check-type number 'number)
(define-fail-check-type real 'real)
(define-fail-check-type finite-real 'finite-real)
(define-fail-check-type rational 'rational)
