;;;============================================================================

;;; File: "230.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; SRFI 230, Atomic Operations
;;;
;;; Lowered to native C23 atomics + generational card + Yuasa SATB barriers
;;; (___gc_atomic_slot_* & ___atomic_uword_fetch_*) when compiled for C target,
;;; with a 100% atomic GC-barriered ##vector-cas!/##vector-inc! fallback when
;;; interpreted directly by gsi without precompiled .o1 modules.

(##supply-module srfi/230)

(##namespace ("srfi/230#"))
(##include "~~lib/gambit/prim/prim#.scm")
(##include "~~lib/_gambit#.scm")

(##include "230#.scm")

(declare (extended-bindings))
(declare (not safe))
(declare (block))

;;;============================================================================
;;; Compile-time target detection: C-compiled (gsc) vs interpreted (gsi)
;;;============================================================================

(##define-macro (macro-if-c-compiled then-expr else-expr)
  (let ((co (##global-var-ref (##make-global-var '##compilation-options))))
    (if (and (##not (##unbound? co))
             (let ((t (##assq 'target co)))
               (or (##not t) (##eq? (##cadr t) 'C))))
        then-expr
        else-expr)))

(macro-if-c-compiled
 (c-declare
  "#include <stdint.h>
#include \"../../_conc/kernel_rest.h\""
  procedure-host)
 (begin))

;;;============================================================================
;;; Memory Order Encoding
;;;   0 = relaxed
;;;   1 = acquire
;;;   2 = release
;;;   3 = acquire-release
;;;   4 = sequentially-consistent
;;;============================================================================

(define (memory-order? obj)
  (or (##eq? obj 'relaxed)
      (##eq? obj 'acquire)
      (##eq? obj 'release)
      (##eq? obj 'acquire-release)
      (##eq? obj 'sequentially-consistent)))

(declare (not inline))
(define (bad-memory-order order proc)
  (##raise-type-exception 1 'memory-order proc (##list order)))
(declare (inline))

(##define-macro (macro-order->code order proc)
  `(cond ((##eq? ,order (macro-absent-obj)) 4)
         ((##eq? ,order 'acquire) 1)
         ((##eq? ,order 'relaxed) 0)
         ((##eq? ,order 'release) 2)
         ((##eq? ,order 'sequentially-consistent) 4)
         ((##eq? ,order 'acquire-release) 3)
         (else (bad-memory-order ,order ,proc))))

(##define-macro (macro-load-order->code order proc)
  `(cond ((##eq? ,order (macro-absent-obj)) 4)
         ((##eq? ,order 'acquire) 1)
         ((##eq? ,order 'relaxed) 0)
         ((##eq? ,order 'sequentially-consistent) 4)
         (else (bad-memory-order ,order ,proc))))

(##define-macro (macro-store-order->code order proc)
  `(cond ((##eq? ,order (macro-absent-obj)) 4)
         ((##eq? ,order 'release) 2)
         ((##eq? ,order 'relaxed) 0)
         ((##eq? ,order 'sequentially-consistent) 4)
         (else (bad-memory-order ,order ,proc))))

(##define-macro (macro-dispatch-load-order order proc op . args)
  `(cond ((##eq? ,order 'acquire) (,op ,@args 1))
         ((##eq? ,order 'relaxed) (,op ,@args 0))
         ((or (##eq? ,order (macro-absent-obj))
              (##eq? ,order 'sequentially-consistent))
          (,op ,@args 4))
         (else (bad-memory-order ,order ,proc))))

(##define-macro (macro-dispatch-store-order order proc op . args)
  `(cond ((##eq? ,order 'release) (,op ,@args 2))
         ((##eq? ,order 'relaxed) (,op ,@args 0))
         ((or (##eq? ,order (macro-absent-obj))
              (##eq? ,order 'sequentially-consistent))
          (,op ,@args 4))
         (else (bad-memory-order ,order ,proc))))

(##define-macro (macro-dispatch-rmw-order order proc op . args)
  `(cond ((##eq? ,order 'release) (,op ,@args 2))
         ((##eq? ,order 'acquire) (,op ,@args 1))
         ((##eq? ,order 'relaxed) (,op ,@args 0))
         ((##eq? ,order 'acquire-release) (,op ,@args 3))
         ((or (##eq? ,order (macro-absent-obj))
              (##eq? ,order 'sequentially-consistent))
          (,op ,@args 4))
         (else (bad-memory-order ,order ,proc))))

;;;============================================================================
;;; Low-Level Inline GC-Barriered Vector-Slot Atomic Macros
;;;============================================================================

(define fence-scratch (##make-vector 16 0))

(##define-macro (macro-raw-fence! code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append "___atomic_fence_order(" (number->string code) "); ___RESULT = ___VOID;"))
         `(##c-code "___atomic_fence_order((int)___INT(___ARG1)); ___RESULT = ___VOID;"
                    ,code))
    (begin
      (##vector-cas! fence-scratch 0 0 0)
      (##void))))

(##define-macro (macro-raw-slot-load vec idx code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
              ___RESULT = ___gc_atomic_slot_load(___s, " (number->string code) ");")
           ,vec ,idx)
         `(##c-code
           "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
            ___RESULT = ___gc_atomic_slot_load(___s, (int)___INT(___ARG3));"
           ,vec ,idx ,code))
    (##vector-cas! ,vec ,idx #!unbound #!unbound)))

(##define-macro (macro-raw-slot-exchange! vec idx newval code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
              ___RESULT = ___gc_atomic_slot_exchange(
                ___ps, ___ARG1, ___s, ___ARG3, " (number->string code) ",
                ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));")
           ,vec ,idx ,newval)
         `(##c-code
           "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
            ___RESULT = ___gc_atomic_slot_exchange(
              ___ps, ___ARG1, ___s, ___ARG3, (int)___INT(___ARG4),
              ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));"
           ,vec ,idx ,newval ,code))
    (let ((v ,vec) (i ,idx) (nv ,newval))
      (let loop ((old (##vector-cas! v i #!unbound #!unbound)))
        (let ((prev (##vector-cas! v i nv old)))
          (if (##eq? prev old)
              old
              (loop prev)))))))

(##define-macro (macro-raw-slot-store-void! vec idx newval code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
              ___gc_atomic_slot_exchange(
                ___ps, ___ARG1, ___s, ___ARG3, " (number->string code) ",
                ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
              ___RESULT = ___VOID;")
           ,vec ,idx ,newval)
         `(##c-code
           "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
            ___gc_atomic_slot_exchange(
              ___ps, ___ARG1, ___s, ___ARG3, (int)___INT(___ARG4),
              ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
            ___RESULT = ___VOID;"
           ,vec ,idx ,newval ,code))
    (begin
      (macro-raw-slot-exchange! ,vec ,idx ,newval ,code)
      (##void))))

(##define-macro (macro-raw-slot-cas! vec idx expected desired code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
              ___RESULT = ___gc_atomic_slot_cas(
                ___ps, ___ARG1, ___s, ___ARG3, ___ARG4, " (number->string code) ",
                ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));")
           ,vec ,idx ,expected ,desired)
         `(##c-code
           "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
            ___RESULT = ___gc_atomic_slot_cas(
              ___ps, ___ARG1, ___s, ___ARG3, ___ARG4, (int)___INT(___ARG5),
              ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));"
           ,vec ,idx ,expected ,desired ,code))
    (##vector-cas! ,vec ,idx ,desired ,expected)))

(##define-macro (macro-raw-fx-load vec idx code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___s), " (number->string code) "));")
           ,vec ,idx)
         `(##c-code
           "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___s), (int)___INT(___ARG3)));"
           ,vec ,idx ,code))
    (##vector-cas! ,vec ,idx #!unbound #!unbound)))

(##define-macro (macro-raw-fx-store! vec idx val code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
              ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s),
                                   ___CAST(___WORD, ___ARG3), " (number->string code) ");
              ___RESULT = ___VOID;")
           ,vec ,idx ,val)
         `(##c-code
           "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
            ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s),
                                 ___CAST(___WORD, ___ARG3), (int)___INT(___ARG4));
            ___RESULT = ___VOID;"
           ,vec ,idx ,val ,code))
    (let ((v ,vec) (i ,idx) (nv ,val))
      (let loop ((old (##vector-cas! v i #!unbound #!unbound)))
        (let ((prev (##vector-cas! v i nv old)))
          (if (##eq? prev old) (##void) (loop prev)))))))

(##define-macro (macro-raw-fx-exchange! vec idx val code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_word_exchange(___CAST(___VOLATILE ___WORD*, ___s),
                                        ___CAST(___WORD, ___ARG3), " (number->string code) "));")
           ,vec ,idx ,val)
         `(##c-code
           "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_word_exchange(___CAST(___VOLATILE ___WORD*, ___s),
                                      ___CAST(___WORD, ___ARG3), (int)___INT(___ARG4)));"
           ,vec ,idx ,val ,code))
    (let ((v ,vec) (i ,idx) (nv ,val))
      (let loop ((old (##vector-cas! v i #!unbound #!unbound)))
        (let ((prev (##vector-cas! v i nv old)))
          (if (##eq? prev old) old (loop prev)))))))

(##define-macro (macro-raw-flag-tas! vec idx code)
  `(##not (##fx= (macro-raw-fx-exchange! ,vec ,idx 1 ,code) 0)))

(##define-macro (macro-raw-fx-cas! vec idx expected desired code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, ___s),
                                   ___CAST(___WORD, ___ARG3),
                                   ___CAST(___WORD, ___ARG4), " (number->string code) "));")
           ,vec ,idx ,expected ,desired)
         `(##c-code
           "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, ___s),
                                 ___CAST(___WORD, ___ARG3),
                                 ___CAST(___WORD, ___ARG4), (int)___INT(___ARG5)));"
           ,vec ,idx ,expected ,desired ,code))
    (##vector-cas! ,vec ,idx ,desired ,expected)))

(##define-macro (macro-raw-fx-fetch-add! vec idx delta code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_uword_fetch_add(___CAST(___VOLATILE ___WORD*, ___s),
                                          ___CAST(___WORD, ___ARG3), " (number->string code) "));")
           ,vec ,idx ,delta)
         `(##c-code
           "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_uword_fetch_add(___CAST(___VOLATILE ___WORD*, ___s),
                                        ___CAST(___WORD, ___ARG3), (int)___INT(___ARG4)));"
           ,vec ,idx ,delta ,code))
    (##vector-inc! ,vec ,idx ,delta)))

(##define-macro (macro-raw-fx-fetch-sub! vec idx delta code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_uword_fetch_sub(___CAST(___VOLATILE ___WORD*, ___s),
                                          ___CAST(___WORD, ___ARG3), " (number->string code) "));")
           ,vec ,idx ,delta)
         `(##c-code
           "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_uword_fetch_sub(___CAST(___VOLATILE ___WORD*, ___s),
                                        ___CAST(___WORD, ___ARG3), (int)___INT(___ARG4)));"
           ,vec ,idx ,delta ,code))
    (let ((v ,vec) (i ,idx) (d ,delta))
      (let loop ((old (##vector-cas! v i #!unbound #!unbound)))
        (let* ((next (##fxwrap- old d))
               (prev (##vector-cas! v i next old)))
          (if (##eq? prev old) old (loop prev)))))))

(##define-macro (macro-raw-fx-fetch-and! vec idx mask code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_uword_fetch_and(___CAST(___VOLATILE ___WORD*, ___s),
                                          ___CAST(___WORD, ___ARG3), " (number->string code) "));")
           ,vec ,idx ,mask)
         `(##c-code
           "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_uword_fetch_and(___CAST(___VOLATILE ___WORD*, ___s),
                                        ___CAST(___WORD, ___ARG3), (int)___INT(___ARG4)));"
           ,vec ,idx ,mask ,code))
    (let ((v ,vec) (i ,idx) (m ,mask))
      (let loop ((old (##vector-cas! v i #!unbound #!unbound)))
        (let* ((next (##fxand old m))
               (prev (##vector-cas! v i next old)))
          (if (##eq? prev old) old (loop prev)))))))

(##define-macro (macro-raw-fx-fetch-ior! vec idx mask code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_uword_fetch_ior(___CAST(___VOLATILE ___WORD*, ___s),
                                          ___CAST(___WORD, ___ARG3), " (number->string code) "));")
           ,vec ,idx ,mask)
         `(##c-code
           "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_uword_fetch_ior(___CAST(___VOLATILE ___WORD*, ___s),
                                        ___CAST(___WORD, ___ARG3), (int)___INT(___ARG4)));"
           ,vec ,idx ,mask ,code))
    (let ((v ,vec) (i ,idx) (m ,mask))
      (let loop ((old (##vector-cas! v i #!unbound #!unbound)))
        (let* ((next (##fxior old m))
               (prev (##vector-cas! v i next old)))
          (if (##eq? prev old) old (loop prev)))))))

(##define-macro (macro-raw-fx-fetch-xor! vec idx mask code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_uword_fetch_xor(___CAST(___VOLATILE ___WORD*, ___s),
                                          ___CAST(___WORD, ___ARG3), " (number->string code) "));")
           ,vec ,idx ,mask)
         `(##c-code
           "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_uword_fetch_xor(___CAST(___VOLATILE ___WORD*, ___s),
                                        ___CAST(___WORD, ___ARG3), (int)___INT(___ARG4)));"
           ,vec ,idx ,mask ,code))
    (let ((v ,vec) (i ,idx) (m ,mask))
      (let loop ((old (##vector-cas! v i #!unbound #!unbound)))
        (let* ((next (##fxxor old m))
               (prev (##vector-cas! v i next old)))
          (if (##eq? prev old) old (loop prev)))))))

;;; Exported internal helpers for (gambit parallel) Chase-Lev ring buffer
;;; (prevents C23/TSan speculative stealer data races on wrapped ring slots).
(##define-macro (macro-with-vector-index vec idx proc body)
  `(if (##vector? ,vec)
       (if (##fixnum? ,idx)
           (if (and (##fx>= ,idx 0) (##fx< ,idx (##vector-length ,vec)))
               ,body
               (##raise-range-exception 2 ,proc ,vec ,idx))
           (##raise-type-exception 2 'fixnum ,proc (##list ,vec ,idx)))
       (##raise-type-exception 1 'vector ,proc (##list ,vec ,idx))))

(define (vector-atomic-ref vec idx #!optional (order (macro-absent-obj)))
  (macro-with-vector-index vec idx vector-atomic-ref
    (macro-dispatch-load-order order vector-atomic-ref macro-raw-slot-load vec idx)))

(define (vector-atomic-set! vec idx val #!optional (order (macro-absent-obj)))
  (macro-with-vector-index vec idx vector-atomic-set!
    (macro-dispatch-store-order order vector-atomic-set! macro-raw-slot-store-void! vec idx val)))

(define (vector-atomic-swap! vec idx val #!optional (order (macro-absent-obj)))
  (macro-with-vector-index vec idx vector-atomic-swap!
    (macro-dispatch-rmw-order order vector-atomic-swap! macro-raw-slot-exchange! vec idx val)))

(define (vector-atomic-cas! vec idx expected desired #!optional (order (macro-absent-obj)))
  (macro-with-vector-index vec idx vector-atomic-cas!
    (macro-dispatch-rmw-order order vector-atomic-cas! macro-raw-slot-cas! vec idx expected desired)))

;;;============================================================================
;;; Single-Hop Inline Atomic Macros for Embedded-Slot Padded Structures (Field 0)
;;;============================================================================

(##define-macro (macro-raw-struct-slot-load obj code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
              ___RESULT = ___gc_atomic_slot_load(___s, " (number->string code) ");")
           ,obj)
         `(##c-code
           "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
            ___RESULT = ___gc_atomic_slot_load(___s, (int)___INT(___ARG2));"
           ,obj ,code))
    (##unchecked-structure-cas! ,obj #!unbound #!unbound 1 #f #f)))

(##define-macro (macro-raw-struct-slot-exchange! obj newval code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
              ___RESULT = ___gc_atomic_slot_exchange(
                ___ps, ___ARG1, ___s, ___ARG2, " (number->string code) ",
                ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));")
           ,obj ,newval)
         `(##c-code
           "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
            ___RESULT = ___gc_atomic_slot_exchange(
              ___ps, ___ARG1, ___s, ___ARG2, (int)___INT(___ARG3),
              ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));"
           ,obj ,newval ,code))
    (let ((o ,obj) (nv ,newval))
      (let loop ((old (##unchecked-structure-cas! o #!unbound #!unbound 1 #f #f)))
        (let ((prev (##unchecked-structure-cas! o nv old 1 #f #f)))
          (if (##eq? prev old)
              old
              (loop prev)))))))

(##define-macro (macro-raw-struct-slot-store-void! obj newval code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
              ___gc_atomic_slot_exchange(
                ___ps, ___ARG1, ___s, ___ARG2, " (number->string code) ",
                ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
              ___RESULT = ___VOID;")
           ,obj ,newval)
         `(##c-code
           "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
            ___gc_atomic_slot_exchange(
              ___ps, ___ARG1, ___s, ___ARG2, (int)___INT(___ARG3),
              ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
            ___RESULT = ___VOID;"
           ,obj ,newval ,code))
    (begin
      (macro-raw-struct-slot-exchange! ,obj ,newval ,code)
      (##void))))

(##define-macro (macro-raw-struct-slot-cas! obj expected desired code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
              ___RESULT = ___gc_atomic_slot_cas(
                ___ps, ___ARG1, ___s, ___ARG2, ___ARG3, " (number->string code) ",
                ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));")
           ,obj ,expected ,desired)
         `(##c-code
           "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
            ___RESULT = ___gc_atomic_slot_cas(
              ___ps, ___ARG1, ___s, ___ARG2, ___ARG3, (int)___INT(___ARG4),
              ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));"
           ,obj ,expected ,desired ,code))
    (##unchecked-structure-cas! ,obj ,desired ,expected 1 #f #f)))

(##define-macro (macro-raw-struct-fx-load obj code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___s), " (number->string code) "));")
           ,obj)
         `(##c-code
           "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___s), (int)___INT(___ARG2)));"
           ,obj ,code))
    (##unchecked-structure-cas! ,obj #!unbound #!unbound 1 #f #f)))

(##define-macro (macro-raw-struct-fx-store! obj val code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
              ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s),
                                   ___CAST(___WORD, ___ARG2), " (number->string code) ");
              ___RESULT = ___VOID;")
           ,obj ,val)
         `(##c-code
           "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
            ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s),
                                 ___CAST(___WORD, ___ARG2), (int)___INT(___ARG3));
            ___RESULT = ___VOID;"
           ,obj ,val ,code))
    (let ((o ,obj) (nv ,val))
      (let loop ((old (##unchecked-structure-cas! o #!unbound #!unbound 1 #f #f)))
        (let ((prev (##unchecked-structure-cas! o nv old 1 #f #f)))
          (if (##eq? prev old) (##void) (loop prev)))))))

(##define-macro (macro-raw-struct-fx-exchange! obj val code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_word_exchange(___CAST(___VOLATILE ___WORD*, ___s),
                                        ___CAST(___WORD, ___ARG2), " (number->string code) "));")
           ,obj ,val)
         `(##c-code
           "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_word_exchange(___CAST(___VOLATILE ___WORD*, ___s),
                                      ___CAST(___WORD, ___ARG2), (int)___INT(___ARG3)));"
           ,obj ,val ,code))
    (let ((o ,obj) (nv ,val))
      (let loop ((old (##unchecked-structure-cas! o #!unbound #!unbound 1 #f #f)))
        (let ((prev (##unchecked-structure-cas! o nv old 1 #f #f)))
          (if (##eq? prev old) old (loop prev)))))))

(##define-macro (macro-raw-struct-flag-tas! obj code)
  `(##not (##fx= (macro-raw-struct-fx-exchange! ,obj 1 ,code) 0)))

(##define-macro (macro-raw-struct-fx-cas! obj expected desired code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, ___s),
                                   ___CAST(___WORD, ___ARG2),
                                   ___CAST(___WORD, ___ARG3), " (number->string code) "));")
           ,obj ,expected ,desired)
         `(##c-code
           "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, ___s),
                                 ___CAST(___WORD, ___ARG2),
                                 ___CAST(___WORD, ___ARG3), (int)___INT(___ARG4)));"
           ,obj ,expected ,desired ,code))
    (##unchecked-structure-cas! ,obj ,desired ,expected 1 #f #f)))

(##define-macro (macro-raw-struct-fx-fetch-add! obj delta code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_uword_fetch_add(___CAST(___VOLATILE ___WORD*, ___s),
                                          ___CAST(___WORD, ___ARG2), " (number->string code) "));")
           ,obj ,delta)
         `(##c-code
           "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_uword_fetch_add(___CAST(___VOLATILE ___WORD*, ___s),
                                        ___CAST(___WORD, ___ARG2), (int)___INT(___ARG3)));"
           ,obj ,delta ,code))
    (let ((o ,obj) (d ,delta))
      (let loop ((old (##unchecked-structure-cas! o #!unbound #!unbound 1 #f #f)))
        (let* ((next (##fxwrap+ old d))
               (prev (##unchecked-structure-cas! o next old 1 #f #f)))
          (if (##eq? prev old) old (loop prev)))))))

(##define-macro (macro-raw-struct-fx-fetch-sub! obj delta code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_uword_fetch_sub(___CAST(___VOLATILE ___WORD*, ___s),
                                          ___CAST(___WORD, ___ARG2), " (number->string code) "));")
           ,obj ,delta)
         `(##c-code
           "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_uword_fetch_sub(___CAST(___VOLATILE ___WORD*, ___s),
                                        ___CAST(___WORD, ___ARG2), (int)___INT(___ARG3)));"
           ,obj ,delta ,code))
    (let ((o ,obj) (d ,delta))
      (let loop ((old (##unchecked-structure-cas! o #!unbound #!unbound 1 #f #f)))
        (let* ((next (##fxwrap- old d))
               (prev (##unchecked-structure-cas! o next old 1 #f #f)))
          (if (##eq? prev old) old (loop prev)))))))

(##define-macro (macro-raw-struct-fx-fetch-and! obj mask code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_uword_fetch_and(___CAST(___VOLATILE ___WORD*, ___s),
                                          ___CAST(___WORD, ___ARG2), " (number->string code) "));")
           ,obj ,mask)
         `(##c-code
           "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_uword_fetch_and(___CAST(___VOLATILE ___WORD*, ___s),
                                        ___CAST(___WORD, ___ARG2), (int)___INT(___ARG3)));"
           ,obj ,mask ,code))
    (let ((o ,obj) (m ,mask))
      (let loop ((old (##unchecked-structure-cas! o #!unbound #!unbound 1 #f #f)))
        (let* ((next (##fxand old m))
               (prev (##unchecked-structure-cas! o next old 1 #f #f)))
          (if (##eq? prev old) old (loop prev)))))))

(##define-macro (macro-raw-struct-fx-fetch-ior! obj mask code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_uword_fetch_ior(___CAST(___VOLATILE ___WORD*, ___s),
                                          ___CAST(___WORD, ___ARG2), " (number->string code) "));")
           ,obj ,mask)
         `(##c-code
           "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_uword_fetch_ior(___CAST(___VOLATILE ___WORD*, ___s),
                                        ___CAST(___WORD, ___ARG2), (int)___INT(___ARG3)));"
           ,obj ,mask ,code))
    (let ((o ,obj) (m ,mask))
      (let loop ((old (##unchecked-structure-cas! o #!unbound #!unbound 1 #f #f)))
        (let* ((next (##fxior old m))
               (prev (##unchecked-structure-cas! o next old 1 #f #f)))
          (if (##eq? prev old) old (loop prev)))))))

(##define-macro (macro-raw-struct-fx-fetch-xor! obj mask code)
  `(macro-if-c-compiled
    ,(if (##fixnum? code)
         `(##c-code
           ,(string-append
             "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
              ___RESULT = ___CAST(___SCMOBJ,
                ___atomic_uword_fetch_xor(___CAST(___VOLATILE ___WORD*, ___s),
                                          ___CAST(___WORD, ___ARG2), " (number->string code) "));")
           ,obj ,mask)
         `(##c-code
           "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
            ___RESULT = ___CAST(___SCMOBJ,
              ___atomic_uword_fetch_xor(___CAST(___VOLATILE ___WORD*, ___s),
                                        ___CAST(___WORD, ___ARG2), (int)___INT(___ARG3)));"
           ,obj ,mask ,code))
    (let ((o ,obj) (m ,mask))
      (let loop ((old (##unchecked-structure-cas! o #!unbound #!unbound 1 #f #f)))
        (let* ((next (##fxxor old m))
               (prev (##unchecked-structure-cas! o next old 1 #f #f)))
          (if (##eq? prev old) old (loop prev)))))))

;;;============================================================================
;;; Disjoint SRFI-230 Atomic Types (Single-Object 128-Byte Cache-Line Padded)
;;;============================================================================

(##define-type atomic-flag
  id: 8B42D1A1-5C7E-4D1A-9F3B-230000000001
  type-exhibitor: macro-type-atomic-flag
  constructor: macro-make-atomic-flag
  implementer: implement-type-atomic-flag
  macros:
  prefix: macro-
  opaque:
  (val unprintable:)
  (p1 read-only: unprintable:) (p2 read-only: unprintable:)
  (p3 read-only: unprintable:) (p4 read-only: unprintable:)
  (p5 read-only: unprintable:) (p6 read-only: unprintable:)
  (p7 read-only: unprintable:) (p8 read-only: unprintable:)
  (p9 read-only: unprintable:) (p10 read-only: unprintable:)
  (p11 read-only: unprintable:) (p12 read-only: unprintable:)
  (p13 read-only: unprintable:) (p14 read-only: unprintable:)
  (p15 read-only: unprintable:))
(implement-type-atomic-flag)

(##define-type atomic-box
  id: 8B42D1A1-5C7E-4D1A-9F3B-230000000002
  type-exhibitor: macro-type-atomic-box
  constructor: macro-make-atomic-box
  implementer: implement-type-atomic-box
  macros:
  prefix: macro-
  opaque:
  (val unprintable:)
  (p1 read-only: unprintable:) (p2 read-only: unprintable:)
  (p3 read-only: unprintable:) (p4 read-only: unprintable:)
  (p5 read-only: unprintable:) (p6 read-only: unprintable:)
  (p7 read-only: unprintable:) (p8 read-only: unprintable:)
  (p9 read-only: unprintable:) (p10 read-only: unprintable:)
  (p11 read-only: unprintable:) (p12 read-only: unprintable:)
  (p13 read-only: unprintable:) (p14 read-only: unprintable:)
  (p15 read-only: unprintable:))
(implement-type-atomic-box)

(##define-type atomic-fxbox
  id: 8B42D1A1-5C7E-4D1A-9F3B-230000000003
  type-exhibitor: macro-type-atomic-fxbox
  constructor: macro-make-atomic-fxbox
  implementer: implement-type-atomic-fxbox
  macros:
  prefix: macro-
  opaque:
  (val unprintable:)
  (p1 read-only: unprintable:) (p2 read-only: unprintable:)
  (p3 read-only: unprintable:) (p4 read-only: unprintable:)
  (p5 read-only: unprintable:) (p6 read-only: unprintable:)
  (p7 read-only: unprintable:) (p8 read-only: unprintable:)
  (p9 read-only: unprintable:) (p10 read-only: unprintable:)
  (p11 read-only: unprintable:) (p12 read-only: unprintable:)
  (p13 read-only: unprintable:) (p14 read-only: unprintable:)
  (p15 read-only: unprintable:))
(implement-type-atomic-fxbox)

(##define-type atomic-pair
  id: 8B42D1A1-5C7E-4D1A-9F3B-230000000004
  type-exhibitor: macro-type-atomic-pair
  constructor: macro-make-atomic-pair
  implementer: implement-type-atomic-pair
  macros:
  prefix: macro-
  opaque:
  (cell read-only: unprintable:))
(implement-type-atomic-pair)

;;;============================================================================
;;; Inline Type Checks (2-arg cold exception helpers keep hot paths zero-frame)
;;;============================================================================

(declare (not inline))
(define (raise-bad-type arg-id type-id proc x)
  (##raise-type-exception arg-id type-id proc (##list x)))

(define (%bad-atomic-flag proc x)
  (##raise-type-exception 1 (macro-type-atomic-flag) proc (##list x)))

(define (%bad-atomic-box proc x)
  (##raise-type-exception 1 (macro-type-atomic-box) proc (##list x)))

(define (%bad-atomic-fxbox proc x)
  (##raise-type-exception 1 (macro-type-atomic-fxbox) proc (##list x)))

(define (%bad-fx1 proc x)
  (##raise-type-exception 1 'fixnum proc (##list x)))

(define (%bad-fx2 proc x)
  (##raise-type-exception 2 'fixnum proc (##list x)))

(define (%bad-fx3 proc x)
  (##raise-type-exception 3 'fixnum proc (##list x)))
(declare (inline))

;; Sealed opaque types: compare structure type descriptor pointer directly
;; before falling back to UUID comparison for cross-module deserialized values.
(##define-macro (macro-atomic-flag-fast? x)
  `(and (##structure? ,x)
        (or (##eq? (##structure-type ,x) (macro-type-atomic-flag))
            (macro-atomic-flag? ,x))))

(##define-macro (macro-atomic-box-fast? x)
  `(and (##structure? ,x)
        (or (##eq? (##structure-type ,x) (macro-type-atomic-box))
            (macro-atomic-box? ,x))))

(##define-macro (macro-atomic-fxbox-fast? x)
  `(and (##structure? ,x)
        (or (##eq? (##structure-type ,x) (macro-type-atomic-fxbox))
            (macro-atomic-fxbox? ,x))))

(##define-macro (macro-atomic-pair-fast? x)
  `(and (##structure? ,x)
        (or (##eq? (##structure-type ,x) (macro-type-atomic-pair))
            (macro-atomic-pair? ,x))))

(##define-macro (macro-check-flag x proc)
  `(if (##not (macro-atomic-flag-fast? ,x))
       (%bad-atomic-flag ,proc ,x)))

(##define-macro (macro-check-box x proc)
  `(if (##not (macro-atomic-box-fast? ,x))
       (%bad-atomic-box ,proc ,x)))

(##define-macro (macro-check-fxbox x proc)
  `(if (##not (macro-atomic-fxbox-fast? ,x))
       (%bad-atomic-fxbox ,proc ,x)))

(##define-macro (macro-check-pair x proc)
  `(if (##not (macro-atomic-pair-fast? ,x))
       (raise-bad-type 1 (macro-type-atomic-pair) ,proc ,x)))

(##define-macro (macro-check-fixnum x arg-id proc)
  `(if (##not (##fixnum? ,x))
       (raise-bad-type ,arg-id 'fixnum ,proc ,x)))

;;;============================================================================
;;; Atomic Flags
;;;============================================================================

(define (make-atomic-flag)
  (macro-make-atomic-flag 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0))

(define (atomic-flag? obj)
  (macro-atomic-flag-fast? obj))

(define (atomic-flag-test-and-set! flag #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  (if (macro-atomic-flag-fast? flag)
      (macro-dispatch-rmw-order order atomic-flag-test-and-set!
                                macro-raw-struct-flag-tas! flag)
      (%bad-atomic-flag atomic-flag-test-and-set! flag)))

(define (atomic-flag-clear! flag #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  (if (macro-atomic-flag-fast? flag)
      (macro-dispatch-store-order order atomic-flag-clear!
                                  macro-raw-struct-fx-store! flag 0)
      (%bad-atomic-flag atomic-flag-clear! flag)))

;;;============================================================================
;;; Atomic Boxes (GC-Barriered: Generational Card + Yuasa SATB via Exchange/CAS)
;;;============================================================================

(define (make-atomic-box obj)
  (macro-make-atomic-box obj #f #f #f #f #f #f #f #f #f #f #f #f #f #f #f))

(define (atomic-box? obj)
  (macro-atomic-box-fast? obj))

(##define-macro (macro-atomic-box-direct? x)
  `(and (##structure? ,x)
        (##eq? (##structure-type ,x) (macro-type-atomic-box))))

(declare (not inline))
(define (%atomic-box-ref-slow box order)
  (if (macro-atomic-box? box)
      (macro-dispatch-load-order order atomic-box-ref
                                 macro-raw-struct-slot-load box)
      (%bad-atomic-box atomic-box-ref box)))

(define (%atomic-box-set-slow! box obj order)
  (if (macro-atomic-box? box)
      (macro-dispatch-store-order order atomic-box-set!
                                  macro-raw-struct-slot-store-void! box obj)
      (%bad-atomic-box atomic-box-set! box)))

(define (%atomic-box-swap-slow! box obj order)
  (if (macro-atomic-box? box)
      (macro-dispatch-rmw-order order atomic-box-swap!
                                macro-raw-struct-slot-exchange! box obj)
      (%bad-atomic-box atomic-box-swap! box)))

(define (%atomic-box-cas-slow! box expected desired order)
  (if (macro-atomic-box? box)
      (macro-dispatch-rmw-order order atomic-box-compare-and-swap!
                                macro-raw-struct-slot-cas! box expected desired)
      (%bad-atomic-box atomic-box-compare-and-swap! box)))
(declare (inline))

(define (atomic-box-ref box #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  (if (macro-atomic-box-direct? box)
      (macro-if-c-compiled
       (let ((c (##c-code
                 "___RESULT = ___FIX(___conc_atomic_order_fast_code(
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG1)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG2)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG3)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ABSENT)),
                    1, 0));"
                 order 'acquire 'relaxed)))
         (if (##fx>= c 0)
             (##c-code
              "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
               int ___c = (int)___INT(___ARG2);
               if (___c == 1)
                 ___RESULT = ___gc_atomic_slot_load(___s, 1);
               else if (___c == 0)
                 ___RESULT = ___gc_atomic_slot_load(___s, 0);
               else
                 ___RESULT = ___gc_atomic_slot_load(___s, 4);"
              box c)
             (%atomic-box-ref-slow box order)))
       (macro-dispatch-load-order order atomic-box-ref
                                  macro-raw-struct-slot-load box))
      (%atomic-box-ref-slow box order)))

(define (atomic-box-set! box obj #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  ;; Uses atomic_exchange (never load+shade+store) so concurrent writers can
  ;; never lose an overwritten mature pointer during Concurrent SATB Major GC.
  (if (macro-atomic-box-direct? box)
      (macro-if-c-compiled
       (let ((c (##c-code
                 "___RESULT = ___FIX(___conc_atomic_order_fast_code(
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG1)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG2)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG3)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ABSENT)),
                    2, 0));"
                 order 'release 'relaxed)))
         (if (##fx>= c 0)
             (##c-code
              "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
               ___gc_atomic_slot_exchange(
                 ___ps, ___ARG1, ___s, ___ARG2, (int)___INT(___ARG3),
                 ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
               ___RESULT = ___VOID;"
              box obj c)
             (%atomic-box-set-slow! box obj order)))
       (macro-dispatch-store-order order atomic-box-set!
                                   macro-raw-struct-slot-store-void! box obj))
      (%atomic-box-set-slow! box obj order)))

(define (atomic-box-swap! box obj #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  (if (macro-atomic-box-direct? box)
      (macro-if-c-compiled
       (let ((c (##c-code
                 "___RESULT = ___FIX(___conc_atomic_rmw_order_fast_code(
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG1)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG2)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG3)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG4)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ABSENT))));"
                 order 'acquire-release 'release 'relaxed)))
         (if (##fx>= c 0)
             (##c-code
              "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
               ___RESULT = ___gc_atomic_slot_exchange(
                 ___ps, ___ARG1, ___s, ___ARG2, (int)___INT(___ARG3),
                 ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));"
              box obj c)
             (%atomic-box-swap-slow! box obj order)))
       (macro-dispatch-rmw-order order atomic-box-swap!
                                 macro-raw-struct-slot-exchange! box obj))
      (%atomic-box-swap-slow! box obj order)))

(define (atomic-box-compare-and-swap! box expected desired
                                      #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  (if (macro-atomic-box-direct? box)
      (macro-if-c-compiled
       (let ((c (##c-code
                 "___RESULT = ___FIX(___conc_atomic_rmw_order_fast_code(
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG1)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG2)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG3)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG4)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ABSENT))));"
                 order 'acquire-release 'release 'relaxed)))
         (if (##fx>= c 0)
             (##c-code
              "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
               ___RESULT = ___gc_atomic_slot_cas(
                 ___ps, ___ARG1, ___s, ___ARG2, ___ARG3, (int)___INT(___ARG4),
                 ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));"
              box expected desired c)
             (%atomic-box-cas-slow! box expected desired order)))
       (macro-dispatch-rmw-order order atomic-box-compare-and-swap!
                                 macro-raw-struct-slot-cas! box expected desired))
      (%atomic-box-cas-slow! box expected desired order)))

;;;============================================================================
;;; Atomic Fixnum Boxes (Zero-Barrier Hardware Atomic RMW, 00-Tag Preserving)
;;;============================================================================

(define (make-atomic-fxbox fx)
  (if (##fixnum? fx)
      (macro-make-atomic-fxbox fx 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0)
      (%bad-fx1 make-atomic-fxbox fx)))

(define (atomic-fxbox? obj)
  (macro-atomic-fxbox-fast? obj))

(##define-macro (macro-atomic-fxbox-direct? x)
  `(and (##structure? ,x)
        (##eq? (##structure-type ,x) (macro-type-atomic-fxbox))))

(declare (not inline))
(define (%atomic-fxbox-ref-slow fxbox order)
  (if (macro-atomic-fxbox? fxbox)
      (macro-dispatch-load-order order atomic-fxbox-ref
                                 macro-raw-struct-fx-load fxbox)
      (%bad-atomic-fxbox atomic-fxbox-ref fxbox)))

(define (%atomic-fxbox-set-slow! fxbox fx order)
  (if (macro-atomic-fxbox? fxbox)
      (if (##fixnum? fx)
          (macro-dispatch-store-order order atomic-fxbox-set!
                                      macro-raw-struct-fx-store! fxbox fx)
          (%bad-fx2 atomic-fxbox-set! fx))
      (%bad-atomic-fxbox atomic-fxbox-set! fxbox)))

(define (%atomic-fxbox-fetch-add-slow! fxbox fx order)
  (if (macro-atomic-fxbox? fxbox)
      (if (##fixnum? fx)
          (macro-dispatch-rmw-order order atomic-fxbox-fetch-add!
                                    macro-raw-struct-fx-fetch-add! fxbox fx)
          (%bad-fx2 atomic-fxbox-fetch-add! fx))
      (%bad-atomic-fxbox atomic-fxbox-fetch-add! fxbox)))

(define (%atomic-fxbox-fetch-sub-slow! fxbox fx order)
  (if (macro-atomic-fxbox? fxbox)
      (if (##fixnum? fx)
          (macro-dispatch-rmw-order order atomic-fxbox-fetch-sub!
                                    macro-raw-struct-fx-fetch-sub! fxbox fx)
          (%bad-fx2 atomic-fxbox-fetch-sub! fx))
      (%bad-atomic-fxbox atomic-fxbox-fetch-sub! fxbox)))

(define (%atomic-fxbox-swap-slow! fxbox fx order)
  (if (macro-atomic-fxbox? fxbox)
      (if (##fixnum? fx)
          (macro-dispatch-rmw-order order atomic-fxbox-swap!
                                    macro-raw-struct-fx-exchange! fxbox fx)
          (%bad-fx2 atomic-fxbox-swap! fx))
      (%bad-atomic-fxbox atomic-fxbox-swap! fxbox)))

(define (%atomic-fxbox-cas-slow! fxbox expected desired order)
  (if (macro-atomic-fxbox? fxbox)
      (if (##fixnum? expected)
          (if (##fixnum? desired)
              (macro-dispatch-rmw-order order atomic-fxbox-compare-and-swap!
                                        macro-raw-struct-fx-cas! fxbox expected desired)
              (%bad-fx3 atomic-fxbox-compare-and-swap! desired))
          (%bad-fx2 atomic-fxbox-compare-and-swap! expected))
      (%bad-atomic-fxbox atomic-fxbox-compare-and-swap! fxbox)))

(define (%atomic-fxbox-fetch-and-slow! fxbox fx order)
  (if (macro-atomic-fxbox? fxbox)
      (if (##fixnum? fx)
          (macro-dispatch-rmw-order order atomic-fxbox-fetch-and!
                                    macro-raw-struct-fx-fetch-and! fxbox fx)
          (%bad-fx2 atomic-fxbox-fetch-and! fx))
      (%bad-atomic-fxbox atomic-fxbox-fetch-and! fxbox)))

(define (%atomic-fxbox-fetch-ior-slow! fxbox fx order)
  (if (macro-atomic-fxbox? fxbox)
      (if (##fixnum? fx)
          (macro-dispatch-rmw-order order atomic-fxbox-fetch-ior!
                                    macro-raw-struct-fx-fetch-ior! fxbox fx)
          (%bad-fx2 atomic-fxbox-fetch-ior! fx))
      (%bad-atomic-fxbox atomic-fxbox-fetch-ior! fxbox)))

(define (%atomic-fxbox-fetch-xor-slow! fxbox fx order)
  (if (macro-atomic-fxbox? fxbox)
      (if (##fixnum? fx)
          (macro-dispatch-rmw-order order atomic-fxbox-fetch-xor!
                                    macro-raw-struct-fx-fetch-xor! fxbox fx)
          (%bad-fx2 atomic-fxbox-fetch-xor! fx))
      (%bad-atomic-fxbox atomic-fxbox-fetch-xor! fxbox)))
(declare (inline))

(define (atomic-fxbox-ref fxbox #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  (if (macro-atomic-fxbox-direct? fxbox)
      (macro-if-c-compiled
       (let ((r (##c-code
                 "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                  int ___c = ___conc_atomic_order_fast_code(
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG2)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG3)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG4)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ABSENT)),
                    1, 0);
                  if (___c == 1)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___s), 1));
                  else if (___c == 0)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___s), 0));
                  else if (___c == 4)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___s), 4));
                  else
                    ___RESULT = ___UNB2;"
                 fxbox order 'acquire 'relaxed)))
         (if (##eq? r #!unbound2)
             (%atomic-fxbox-ref-slow fxbox order)
             r))
       (macro-dispatch-load-order order atomic-fxbox-ref
                                  macro-raw-struct-fx-load fxbox))
      (%atomic-fxbox-ref-slow fxbox order)))

(define (atomic-fxbox-set! fxbox fx #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  (if (and (macro-atomic-fxbox-direct? fxbox) (##fixnum? fx))
      (macro-if-c-compiled
       (let ((r (##c-code
                 "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                  int ___c = ___conc_atomic_order_fast_code(
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG3)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG4)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG5)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ABSENT)),
                    2, 0);
                  if (___c == 2) {
                    ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 2);
                    ___RESULT = ___VOID;
                  } else if (___c == 0) {
                    ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 0);
                    ___RESULT = ___VOID;
                  } else if (___c == 4) {
                    ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 4);
                    ___RESULT = ___VOID;
                  } else
                    ___RESULT = ___UNB2;"
                 fxbox fx order 'release 'relaxed)))
         (if (##eq? r #!unbound2)
             (%atomic-fxbox-set-slow! fxbox fx order)
             r))
       (macro-dispatch-store-order order atomic-fxbox-set!
                                   macro-raw-struct-fx-store! fxbox fx))
      (%atomic-fxbox-set-slow! fxbox fx order)))

(define (atomic-fxbox-swap! fxbox fx #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  (if (and (macro-atomic-fxbox-direct? fxbox) (##fixnum? fx))
      (macro-if-c-compiled
       (let ((r (##c-code
                 "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                  int ___c = ___conc_atomic_rmw_order_fast_code(
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG3)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG4)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG5)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG6)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ABSENT)));
                  if (___c == 3)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_word_exchange(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 3));
                  else if (___c == 2)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_word_exchange(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 2));
                  else if (___c == 0)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_word_exchange(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 0));
                  else if (___c == 4)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_word_exchange(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 4));
                  else
                    ___RESULT = ___UNB2;"
                 fxbox fx order 'acquire-release 'release 'relaxed)))
         (if (##eq? r #!unbound2)
             (%atomic-fxbox-swap-slow! fxbox fx order)
             r))
       (macro-dispatch-rmw-order order atomic-fxbox-swap!
                                 macro-raw-struct-fx-exchange! fxbox fx))
      (%atomic-fxbox-swap-slow! fxbox fx order)))

(define (atomic-fxbox-compare-and-swap! fxbox expected desired
                                        #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  (if (and (macro-atomic-fxbox-direct? fxbox)
           (##fixnum? expected)
           (##fixnum? desired))
      (macro-if-c-compiled
       (let ((r (##c-code
                 "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                  int ___c = ___conc_atomic_rmw_order_fast_code(
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG4)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG5)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG6)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG7)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ABSENT)));
                  if (___c == 3)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), ___CAST(___WORD, ___ARG3), 3));
                  else if (___c == 2)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), ___CAST(___WORD, ___ARG3), 2));
                  else if (___c == 0)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), ___CAST(___WORD, ___ARG3), 0));
                  else if (___c == 4)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), ___CAST(___WORD, ___ARG3), 4));
                  else
                    ___RESULT = ___UNB2;"
                 fxbox expected desired order 'acquire-release 'release 'relaxed)))
         (if (##eq? r #!unbound2)
             (%atomic-fxbox-cas-slow! fxbox expected desired order)
             r))
       (macro-dispatch-rmw-order order atomic-fxbox-compare-and-swap!
                                 macro-raw-struct-fx-cas! fxbox expected desired))
      (%atomic-fxbox-cas-slow! fxbox expected desired order)))

(define (atomic-fxbox-fetch-add! fxbox fx #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  (if (and (macro-atomic-fxbox-direct? fxbox) (##fixnum? fx))
      (macro-if-c-compiled
       (let ((r (##c-code
                 "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                  int ___c = ___conc_atomic_order_fast_code(
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG3)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG4)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG5)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ABSENT)),
                    2, 0);
                  if (___c == 2)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_add(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 2));
                  else if (___c == 0)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_add(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 0));
                  else if (___c == 4)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_add(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 4));
                  else
                    ___RESULT = ___UNB2;"
                 fxbox fx order 'release 'relaxed)))
         (if (##eq? r #!unbound2)
             (%atomic-fxbox-fetch-add-slow! fxbox fx order)
             r))
       (macro-dispatch-rmw-order order atomic-fxbox-fetch-add!
                                 macro-raw-struct-fx-fetch-add! fxbox fx))
      (%atomic-fxbox-fetch-add-slow! fxbox fx order)))

(define (atomic-fxbox-fetch-sub! fxbox fx #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  (if (and (macro-atomic-fxbox-direct? fxbox) (##fixnum? fx))
      (macro-if-c-compiled
       (let ((r (##c-code
                 "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                  int ___c = ___conc_atomic_order_fast_code(
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG3)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG4)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG5)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ABSENT)),
                    2, 0);
                  if (___c == 2)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_sub(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 2));
                  else if (___c == 0)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_sub(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 0));
                  else if (___c == 4)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_sub(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 4));
                  else
                    ___RESULT = ___UNB2;"
                 fxbox fx order 'release 'relaxed)))
         (if (##eq? r #!unbound2)
             (%atomic-fxbox-fetch-sub-slow! fxbox fx order)
             r))
       (macro-dispatch-rmw-order order atomic-fxbox-fetch-sub!
                                 macro-raw-struct-fx-fetch-sub! fxbox fx))
      (%atomic-fxbox-fetch-sub-slow! fxbox fx order)))

(define (atomic-fxbox-fetch-and! fxbox fx #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  (if (and (macro-atomic-fxbox-direct? fxbox) (##fixnum? fx))
      (macro-if-c-compiled
       (let ((r (##c-code
                 "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                  int ___c = ___conc_atomic_rmw_order_fast_code(
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG3)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG4)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG5)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG6)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ABSENT)));
                  if (___c == 3)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_and(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 3));
                  else if (___c == 2)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_and(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 2));
                  else if (___c == 0)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_and(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 0));
                  else if (___c == 4)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_and(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 4));
                  else
                    ___RESULT = ___UNB2;"
                 fxbox fx order 'acquire-release 'release 'relaxed)))
         (if (##eq? r #!unbound2)
             (%atomic-fxbox-fetch-and-slow! fxbox fx order)
             r))
       (macro-dispatch-rmw-order order atomic-fxbox-fetch-and!
                                 macro-raw-struct-fx-fetch-and! fxbox fx))
      (%atomic-fxbox-fetch-and-slow! fxbox fx order)))

(define (atomic-fxbox-fetch-ior! fxbox fx #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  (if (and (macro-atomic-fxbox-direct? fxbox) (##fixnum? fx))
      (macro-if-c-compiled
       (let ((r (##c-code
                 "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                  int ___c = ___conc_atomic_rmw_order_fast_code(
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG3)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG4)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG5)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG6)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ABSENT)));
                  if (___c == 3)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_ior(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 3));
                  else if (___c == 2)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_ior(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 2));
                  else if (___c == 0)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_ior(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 0));
                  else if (___c == 4)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_ior(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 4));
                  else
                    ___RESULT = ___UNB2;"
                 fxbox fx order 'acquire-release 'release 'relaxed)))
         (if (##eq? r #!unbound2)
             (%atomic-fxbox-fetch-ior-slow! fxbox fx order)
             r))
       (macro-dispatch-rmw-order order atomic-fxbox-fetch-ior!
                                 macro-raw-struct-fx-fetch-ior! fxbox fx))
      (%atomic-fxbox-fetch-ior-slow! fxbox fx order)))

(define (atomic-fxbox-fetch-xor! fxbox fx #!optional (order (macro-absent-obj)))
  (declare (not interrupts-enabled))
  (if (and (macro-atomic-fxbox-direct? fxbox) (##fixnum? fx))
      (macro-if-c-compiled
       (let ((r (##c-code
                 "___WORD *___s = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                  int ___c = ___conc_atomic_rmw_order_fast_code(
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG3)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG4)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG5)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ARG6)),
                    ___CAST(uint64_t, ___CAST(___UWORD, ___ABSENT)));
                  if (___c == 3)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_xor(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 3));
                  else if (___c == 2)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_xor(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 2));
                  else if (___c == 0)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_xor(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 0));
                  else if (___c == 4)
                    ___RESULT = ___CAST(___SCMOBJ, ___atomic_uword_fetch_xor(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 4));
                  else
                    ___RESULT = ___UNB2;"
                 fxbox fx order 'acquire-release 'release 'relaxed)))
         (if (##eq? r #!unbound2)
             (%atomic-fxbox-fetch-xor-slow! fxbox fx order)
             r))
       (macro-dispatch-rmw-order order atomic-fxbox-fetch-xor!
                                 macro-raw-struct-fx-fetch-xor! fxbox fx))
      (%atomic-fxbox-fetch-xor-slow! fxbox fx order)))

;;;============================================================================
;;; Atomic Pairs (Lock-Free Immutable Cons-Cell Replacement: Zero Tear!)
;;;============================================================================

(define (make-atomic-pair car-val cdr-val)
  (let ((cell (##make-vector 16 #f)))
    (##vector-set! cell 0 (##cons car-val cdr-val))
    (macro-make-atomic-pair cell)))

(define (atomic-pair? obj)
  (macro-atomic-pair-fast? obj))

(define (atomic-pair-ref apair #!optional (order (macro-absent-obj)))
  (macro-check-pair apair atomic-pair-ref)
  (let ((p (macro-raw-slot-load (macro-atomic-pair-cell apair)
                                0
                                (macro-load-order->code order atomic-pair-ref))))
    (##values (##car p) (##cdr p))))

(define (atomic-pair-set! apair car-val cdr-val
                          #!optional (order (macro-absent-obj)))
  (macro-check-pair apair atomic-pair-set!)
  (macro-raw-slot-exchange! (macro-atomic-pair-cell apair)
                            0
                            (##cons car-val cdr-val)
                            (macro-store-order->code order atomic-pair-set!))
  (##void))

(define (atomic-pair-swap! apair car-val cdr-val
                           #!optional (order (macro-absent-obj)))
  (macro-check-pair apair atomic-pair-swap!)
  (let ((old (macro-raw-slot-exchange! (macro-atomic-pair-cell apair)
                                       0
                                       (##cons car-val cdr-val)
                                       (macro-order->code order atomic-pair-swap!))))
    (##values (##car old) (##cdr old))))

(define (atomic-pair-compare-and-swap! apair exp-car exp-cdr des-car des-cdr
                                       #!optional (order (macro-absent-obj)))
  (macro-check-pair apair atomic-pair-compare-and-swap!)
  (let* ((cell (macro-atomic-pair-cell apair))
         (code (macro-order->code order atomic-pair-compare-and-swap!))
         ;; Map RMW release/acq_rel orders to valid load orders (relaxed/acquire)
         ;; for the speculative read before CAS.
         (load-code (if (##fx= code 2) 0 (if (##fx= code 3) 1 code))))
    (let loop ((cur (macro-raw-slot-load cell 0 load-code))
               (desired #f))
      (let ((c-car (##car cur))
            (c-cdr (##cdr cur)))
        (if (and (##eq? c-car exp-car) (##eq? c-cdr exp-cdr))
            (let* ((des (or desired (##cons des-car des-cdr)))
                   (prev (macro-raw-slot-cas! cell 0 cur des code)))
              (if (##eq? prev cur)
                  (##values c-car c-cdr)
                  (loop prev des)))
            (##values c-car c-cdr))))))

(define atomic-fxbox+/fetch! atomic-fxbox-fetch-add!)
(define atomic-fxbox-/fetch! atomic-fxbox-fetch-sub!)
(define atomic-fxbox-and/fetch! atomic-fxbox-fetch-and!)
(define atomic-fxbox-ior/fetch! atomic-fxbox-fetch-ior!)
(define atomic-fxbox-xor/fetch! atomic-fxbox-fetch-xor!)

;;;============================================================================
;;; Memory Synchronization Fence
;;;============================================================================

(define (atomic-fence #!optional (order (macro-absent-obj)))
  (macro-dispatch-rmw-order order atomic-fence macro-raw-fence!))

;;;============================================================================
