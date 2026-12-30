;;;============================================================================

;;; File: "230.scm"

;;; SRFI 230: Atomic Operations

;;;============================================================================

(##supply-module srfi/230)

(##namespace ("srfi/230#"))
(##include "~~lib/gambit#.scm")
(##include "~~lib/_gambit#.scm")
(##include "230#.scm")

(declare (standard-bindings))
(declare (extended-bindings))
(declare (block))
(declare (not safe))
(declare (inlining-limit 400))

;;;----------------------------------------------------------------------------
;;; Memory orders
;;;----------------------------------------------------------------------------

(define (memory-order? obj)
  (and (##symbol? obj)
       (or (##eq? obj 'relaxed)
           (##eq? obj 'acquire)
           (##eq? obj 'release)
           (##eq? obj 'acquire-release)
           (##eq? obj 'sequentially-consistent))))

(define (%memory-order->code mo)
  (cond ((##eq? mo 'sequentially-consistent) 4)
        ((##eq? mo 'relaxed) 0)
        ((##eq? mo 'acquire) 1)
        ((##eq? mo 'release) 2)
        ((##eq? mo 'acquire-release) 3)
        (else (error "invalid SRFI 230 memory-order" mo))))

;;;----------------------------------------------------------------------------
;;; Opaque disjoint atomic types (slot 1 is the atomic ___SCMOBJ word).
;;; Cache-line-isolated subtypes extend each base type with 15 padding words
;;; (128 bytes total on 64-bit: full Apple Silicon 128 B and x86-64 2x64 B
;;; false-sharing isolation) while preserving slot 1 layout and predicates.
;;;----------------------------------------------------------------------------

(define-type atomic-flag
  id: 8B1C4E01-230A-4D7F-9A10-000000000001
  extender: define-type-of-atomic-flag
  constructor: %make-atomic-flag
  predicate: atomic-flag?
  (state unprintable:))

(define-type-of-atomic-flag padded-atomic-flag
  id: 8B1C4E01-230A-4D7F-9A10-000000000011
  constructor: %make-padded-atomic-flag
  predicate: %padded-atomic-flag?
  (p0 unprintable:) (p1 unprintable:) (p2 unprintable:) (p3 unprintable:)
  (p4 unprintable:) (p5 unprintable:) (p6 unprintable:) (p7 unprintable:)
  (p8 unprintable:) (p9 unprintable:) (p10 unprintable:) (p11 unprintable:)
  (p12 unprintable:) (p13 unprintable:) (p14 unprintable:))

(define-type atomic-box
  id: 8B1C4E02-230A-4D7F-9A10-000000000002
  extender: define-type-of-atomic-box
  constructor: %make-atomic-box
  predicate: atomic-box?
  (val unprintable:))

(define-type-of-atomic-box padded-atomic-box
  id: 8B1C4E02-230A-4D7F-9A10-000000000012
  constructor: %make-padded-atomic-box
  predicate: %padded-atomic-box?
  (p0 unprintable:) (p1 unprintable:) (p2 unprintable:) (p3 unprintable:)
  (p4 unprintable:) (p5 unprintable:) (p6 unprintable:) (p7 unprintable:)
  (p8 unprintable:) (p9 unprintable:) (p10 unprintable:) (p11 unprintable:)
  (p12 unprintable:) (p13 unprintable:) (p14 unprintable:))

(define-type atomic-fxbox
  id: 8B1C4E03-230A-4D7F-9A10-000000000003
  extender: define-type-of-atomic-fxbox
  constructor: %make-atomic-fxbox
  predicate: atomic-fxbox?
  (val unprintable:))

(define-type-of-atomic-fxbox padded-atomic-fxbox
  id: 8B1C4E03-230A-4D7F-9A10-000000000013
  constructor: %make-padded-atomic-fxbox
  predicate: %padded-atomic-fxbox?
  (p0 unprintable:) (p1 unprintable:) (p2 unprintable:) (p3 unprintable:)
  (p4 unprintable:) (p5 unprintable:) (p6 unprintable:) (p7 unprintable:)
  (p8 unprintable:) (p9 unprintable:) (p10 unprintable:) (p11 unprintable:)
  (p12 unprintable:) (p13 unprintable:) (p14 unprintable:))

(define-type atomic-pair
  id: 8B1C4E04-230A-4D7F-9A10-000000000004
  extender: define-type-of-atomic-pair
  constructor: %make-atomic-pair
  predicate: atomic-pair?
  (cell unprintable:))

(define-type-of-atomic-pair padded-atomic-pair
  id: 8B1C4E04-230A-4D7F-9A10-000000000014
  constructor: %make-padded-atomic-pair
  predicate: %padded-atomic-pair?
  (p0 unprintable:) (p1 unprintable:) (p2 unprintable:) (p3 unprintable:)
  (p4 unprintable:) (p5 unprintable:) (p6 unprintable:) (p7 unprintable:)
  (p8 unprintable:) (p9 unprintable:) (p10 unprintable:) (p11 unprintable:)
  (p12 unprintable:) (p13 unprintable:) (p14 unprintable:))

(define (%check-atomic-flag x proc)
  (if (##not (atomic-flag? x))
      (error "expected atomic-flag" proc x)))

(define (%check-atomic-box x proc)
  (if (##not (atomic-box? x))
      (error "expected atomic-box" proc x)))

(define (%check-atomic-fxbox x proc)
  (if (##not (atomic-fxbox? x))
      (error "expected atomic-fxbox" proc x)))

(define (%check-atomic-pair x proc)
  (if (##not (atomic-pair? x))
      (error "expected atomic-pair" proc x)))

(define (%check-fixnum x proc)
  (if (##not (##fixnum? x))
      (error "expected fixnum" proc x)))

;;;----------------------------------------------------------------------------
;;; Memory fence
;;;----------------------------------------------------------------------------

(define (atomic-fence #!optional (mo 'sequentially-consistent))
  (##atomic-fence (%memory-order->code mo)))

;;;----------------------------------------------------------------------------
;;; Atomic flags
;;;----------------------------------------------------------------------------

(define (make-atomic-flag)
  (%make-atomic-flag 0))

(define (make-padded-atomic-flag)
  (%make-padded-atomic-flag 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0))

(define (atomic-flag-test-and-set! flag #!optional (mo 'sequentially-consistent))
  (%check-atomic-flag flag 'atomic-flag-test-and-set!)
  (##atomic-flag-test-and-set! flag (%memory-order->code mo)))

(define (atomic-flag-clear! flag #!optional (mo 'sequentially-consistent))
  (%check-atomic-flag flag 'atomic-flag-clear!)
  (##atomic-flag-clear! flag (%memory-order->code mo)))

;;;----------------------------------------------------------------------------
;;; Atomic boxes
;;;----------------------------------------------------------------------------

(define (make-atomic-box obj)
  (%make-atomic-box obj))

(define (make-padded-atomic-box obj)
  (%make-padded-atomic-box obj 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0))

(define (atomic-box-ref box #!optional (mo 'sequentially-consistent))
  (%check-atomic-box box 'atomic-box-ref)
  (##atomic-box-ref box (%memory-order->code mo)))

(define (atomic-box-set! box obj #!optional (mo 'sequentially-consistent))
  (%check-atomic-box box 'atomic-box-set!)
  (##atomic-box-set! box obj (%memory-order->code mo)))

(define (atomic-box-swap! box obj #!optional (mo 'sequentially-consistent))
  (%check-atomic-box box 'atomic-box-swap!)
  (##atomic-box-swap! box obj (%memory-order->code mo)))

(define (atomic-box-compare-and-swap! box expected desired
                                      #!optional (mo 'sequentially-consistent))
  (%check-atomic-box box 'atomic-box-compare-and-swap!)
  (##atomic-box-compare-and-swap! box expected desired (%memory-order->code mo)))

;;;----------------------------------------------------------------------------
;;; Atomic fixnum boxes (immediate-only primitives: zero SATB/WB tax)
;;;----------------------------------------------------------------------------

(define (make-atomic-fxbox fx)
  (%check-fixnum fx 'make-atomic-fxbox)
  (%make-atomic-fxbox fx))

(define (make-padded-atomic-fxbox fx)
  (%check-fixnum fx 'make-padded-atomic-fxbox)
  (%make-padded-atomic-fxbox fx 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0))

(define (atomic-fxbox-ref fxbox #!optional (mo 'sequentially-consistent))
  (%check-atomic-fxbox fxbox 'atomic-fxbox-ref)
  (##atomic-box-ref fxbox (%memory-order->code mo)))

(define (atomic-fxbox-set! fxbox fx #!optional (mo 'sequentially-consistent))
  (%check-atomic-fxbox fxbox 'atomic-fxbox-set!)
  (%check-fixnum fx 'atomic-fxbox-set!)
  (##atomic-fxbox-set! fxbox fx (%memory-order->code mo)))

(define (atomic-fxbox-swap! fxbox fx #!optional (mo 'sequentially-consistent))
  (%check-atomic-fxbox fxbox 'atomic-fxbox-swap!)
  (%check-fixnum fx 'atomic-fxbox-swap!)
  (##atomic-fxbox-swap! fxbox fx (%memory-order->code mo)))

(define (atomic-fxbox-compare-and-swap! fxbox expected desired
                                        #!optional (mo 'sequentially-consistent))
  (%check-atomic-fxbox fxbox 'atomic-fxbox-compare-and-swap!)
  (%check-fixnum expected 'atomic-fxbox-compare-and-swap!)
  (%check-fixnum desired 'atomic-fxbox-compare-and-swap!)
  (##atomic-fxbox-compare-and-swap! fxbox expected desired (%memory-order->code mo)))

(define (atomic-fxbox+/fetch! fxbox delta #!optional (mo 'sequentially-consistent))
  (%check-atomic-fxbox fxbox 'atomic-fxbox+/fetch!)
  (%check-fixnum delta 'atomic-fxbox+/fetch!)
  (##atomic-fxbox+/fetch! fxbox delta (%memory-order->code mo)))

(define (atomic-fxbox-/fetch! fxbox delta #!optional (mo 'sequentially-consistent))
  (%check-atomic-fxbox fxbox 'atomic-fxbox-/fetch!)
  (%check-fixnum delta 'atomic-fxbox-/fetch!)
  (##atomic-fxbox-/fetch! fxbox delta (%memory-order->code mo)))

(define (atomic-fxbox-and/fetch! fxbox mask #!optional (mo 'sequentially-consistent))
  (%check-atomic-fxbox fxbox 'atomic-fxbox-and/fetch!)
  (%check-fixnum mask 'atomic-fxbox-and/fetch!)
  (##atomic-fxbox-and/fetch! fxbox mask (%memory-order->code mo)))

(define (atomic-fxbox-ior/fetch! fxbox mask #!optional (mo 'sequentially-consistent))
  (%check-atomic-fxbox fxbox 'atomic-fxbox-ior/fetch!)
  (%check-fixnum mask 'atomic-fxbox-ior/fetch!)
  (##atomic-fxbox-ior/fetch! fxbox mask (%memory-order->code mo)))

(define (atomic-fxbox-xor/fetch! fxbox mask #!optional (mo 'sequentially-consistent))
  (%check-atomic-fxbox fxbox 'atomic-fxbox-xor/fetch!)
  (%check-fixnum mask 'atomic-fxbox-xor/fetch!)
  (##atomic-fxbox-xor/fetch! fxbox mask (%memory-order->code mo)))

;;;----------------------------------------------------------------------------
;;; Atomic pairs (immutable pair pointer swap: wait-free ref/set!/swap!,
;;; lock-free linearizable CAS, DRF-0 acquire cell load, zero tearing/ABA)
;;;----------------------------------------------------------------------------

(define (make-atomic-pair a b)
  (%make-atomic-pair (##cons a b)))

(define (make-padded-atomic-pair a b)
  (%make-padded-atomic-pair (##cons a b) 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0))

(define (atomic-pair-ref ap #!optional (mo 'sequentially-consistent))
  (%check-atomic-pair ap 'atomic-pair-ref)
  (let ((cell (##atomic-pair-ref ap (%memory-order->code mo))))
    (##values (##car cell) (##cdr cell))))

(define (atomic-pair-set! ap a b #!optional (mo 'sequentially-consistent))
  (%check-atomic-pair ap 'atomic-pair-set!)
  (##atomic-box-set! ap (##cons a b) (%memory-order->code mo)))

(define (atomic-pair-swap! ap a b #!optional (mo 'sequentially-consistent))
  (%check-atomic-pair ap 'atomic-pair-swap!)
  (let* ((code (%memory-order->code mo))
         (swap-code (cond ((##fx= code 0) 1) ;; relaxed -> acquire before car/cdr
                          ((##fx= code 2) 3) ;; release -> acq-rel before car/cdr
                          (else code)))
         (old (##atomic-box-swap! ap (##cons a b) swap-code)))
    (##values (##car old) (##cdr old))))

(define (atomic-pair-compare-and-swap! ap exp-a exp-b new-a new-b
                                       #!optional (mo 'sequentially-consistent))
  (%check-atomic-pair ap 'atomic-pair-compare-and-swap!)
  (let* ((code (%memory-order->code mo))
         (cur (##atomic-pair-ref ap code)))
    ;; Lazy cons allocation: 0 heap allocations when current pair mismatches.
    (if (and (##eq? (##car cur) exp-a)
             (##eq? (##cdr cur) exp-b))
        (let ((old (##atomic-pair-compare-and-swap!
                    ap exp-a exp-b (##cons new-a new-b) code)))
          (##values (##car old) (##cdr old)))
        (##values (##car cur) (##cdr cur)))))

;;;============================================================================
