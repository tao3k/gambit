;;;============================================================================

;;; File: "_system.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

;;;============================================================================

;;; System procedures

(##include "~~lib/gambit/char/char-set#.scm") ;; for char-set equality and hashing

(macro-case-target

 ((C)

(c-declare #<<c-declare-end

#include "mem.h"

c-declare-end
procedure-host)

))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; Basic type predicates.

(define-prim (##fixnum? obj))

(define-prim (##fixnums?
              #!optional
              (obj1 (macro-absent-obj))
              (obj2 (macro-absent-obj))
              #!rest
              others)
  (cond ((##eq? obj1 (macro-absent-obj))
         #t)
        ((##not (##fixnum? obj1))
         #f)
        ((##eq? obj2 (macro-absent-obj))
         #t)
        ((##not (##fixnum? obj2))
         #f)
        (else
         (let loop ((others others))
           (if (##pair? others)
               (and (##fixnum? (##car others))
                    (loop (##cdr others)))
               #t)))))

(define-prim (##flonum? obj))

(define-prim (##flonums?
              #!optional
              (obj1 (macro-absent-obj))
              (obj2 (macro-absent-obj))
              #!rest
              others)
  (cond ((##eq? obj1 (macro-absent-obj))
         #t)
        ((##not (##flonum? obj1))
         #f)
        ((##eq? obj2 (macro-absent-obj))
         #t)
        ((##not (##flonum? obj2))
         #f)
        (else
         (let loop ((others others))
           (if (##pair? others)
               (and (##flonum? (##car others))
                    (loop (##cdr others)))
               #t)))))

(define-prim (##iflonum? obj))

(define-prim (##iflonums?
              #!optional
              (obj1 (macro-absent-obj))
              (obj2 (macro-absent-obj))
              #!rest
              others)
  (cond ((##eq? obj1 (macro-absent-obj))
         #t)
        ((##not (##iflonum? obj1))
         #f)
        ((##eq? obj2 (macro-absent-obj))
         #t)
        ((##not (##iflonum? obj2))
         #f)
        (else
         (let loop ((others others))
           (if (##pair? others)
               (and (##iflonum? (##car others))
                    (loop (##cdr others)))
               #t)))))

;; (##vector? obj) is defined in "_std.scm"

(macro-if-bignum (define-prim (##bignum? obj)))
(macro-if-ratnum (define-prim (##ratnum? obj)))
(macro-if-cpxnum (define-prim (##cpxnum? obj)))
(define-prim (##structure? obj))
(define-prim (##frame? obj))
(define-prim (##continuation? obj))
(define-prim (##promise? obj))
(define-prim (##return? obj))

;; (##string? obj) is defined in "_std.scm"
;; (##s8vector? obj) is defined in "_std.scm"
;; (##u8vector? obj) is defined in "_std.scm"
;; (##s16vector? obj) is defined in "_std.scm"
;; (##u16vector? obj) is defined in "_std.scm"
;; (##s32vector? obj) is defined in "_std.scm"
;; (##u32vector? obj) is defined in "_std.scm"
;; (##s64vector? obj) is defined in "_std.scm"
;; (##u64vector? obj) is defined in "_std.scm"
;; (##f32vector? obj) is defined in "_std.scm"
;; (##f64vector? obj) is defined in "_std.scm"

(define-prim (##unbound? obj))
(define-prim (##foreign? obj))

(macro-case-target
 ((C)
  (define-prim (##type obj))
  (define-prim (##type-cast obj type))
  (define-prim (##subtype obj))
  (define-prim (##subtype-set! obj subtype))))

;; The following definitions only make sense with the C backend but need
;; to be defined for all backends.

(define-prim (##subtyped? obj) #f)
(define-prim (##subtyped.vector? obj) #f)
(define-prim (##subtyped.symbol? obj) #f)
(define-prim (##subtyped.flonum? obj) #f)
(macro-if-bignum (define-prim (##subtyped.bignum? obj) #f))
(define-prim (##special? obj) #f)
(define-prim (##meroon? obj) #f)
(define-prim (##jazz? obj) #f)
(define-prim (##gc-hash-table? obj) #f)

;;;----------------------------------------------------------------------------

;;; Support for the quasiquote special form.

;;; imports:

;;; exports:
;;;    (##quasi-append ...)
;;;    (##quasi-cons ...)
;;;    (##quasi-list ...)
;;;    (##quasi-list->vector ...)
;;;    (##quasi-vector ...)

;;;----------------------------------------------------------------------------

(define-prim (##quasi-append lst1 lst2)
  (macro-force-vars (lst1)
    (if (##pair? lst1)
        (let ((result (##cons (##car lst1) '())))
          (##set-cdr!
           (let loop ((end result) (x (##cdr lst1)))
             (macro-force-vars (x)
               (if (##pair? x)
                   (let ((tail (##cons (##car x) '())))
                     (##set-cdr! end tail)
                     (loop tail (##cdr x)))
                   end)))
           lst2)
          result)
        lst2)))

(define-prim (##quasi-list . lst)
  lst)

(define-prim (##quasi-cons obj1 obj2)
  (##cons obj1 obj2))

(define-prim (##quasi-list->vector lst)
  (let loop1 ((x lst) (n 0))
    (macro-force-vars (x)
      (if (##pair? x)
          (loop1 (##cdr x) (##fx+ n 1))
          (let ((vect (##make-vector n 0)))
            (let loop2 ((x lst) (i 0))
              (macro-force-vars (x)
                (if (and (##pair? x)  ;; double check in case another
                         (##fx< i n)) ;; thread mutates the list
                    (begin
                      (##vector-set! vect i (##car x))
                      (loop2 (##cdr x) (##fx+ i 1)))
                    vect))))))))

(define-prim (##quasi-vector . lst)
  (##quasi-list->vector lst))

