;; Type tags are located in the lower 2 bits of an object.
(define type-tags
  '((fixnum   . 0)
    (special  . 2)   ; XXX USE_EVEN_TAG_FOR_SUBTYPED
    (mem1     . 1)   ; XXX USE_EVEN_TAG_FOR_SUBTYPED
    (mem2     . 3)
    (subtyped . 1)   ; XXX USE_EVEN_TAG_FOR_SUBTYPED
    (pair     . 3))) ; XXX USE_SAME_TAG_FOR_PAIRS_AND_SUBTYPED

(define (type-tag type)
  (cdr (assq type type-tags)))

(define type-tag-bits 2)
(define type-tag-mask
  (fx- (fxarithmetic-shift 1 type-tag-bits) 1))

;; Head type tags are located in the lower 3 bits of the head of memory
;; allocated objects.
(define head-type-tags
  '((movable0 . 0)
    (movable1 . 1)
    (movable2 . 2)
    (forw     . 3)
    (still    . 5)
    (perm     . 6)))

(define (head-type-tag head-type)
  (cdr (assq head-type head-type-tags)))

(define head-type-tag-bits 3)
(define head-type-tag-mask
  (fx- (fxarithmetic-shift 1 head-type-tag-bits) 1))

;; Subtype tags are located in the head of memory allocated objects.
(define subtype-tags
  '((vector       . 0)
    (pair         . 1)
    (ratnum       . 2)
    (cpxnum       . 3)
    (structure    . 4)
    (boxvalues    . 5)
    (meroon       . 6)
    (jazz         . 7)
    (symbol       . 8)
    (keyword      . 9)
    (frame        . 10)
    (continuation . 11)
    (promise      . 12)
    (weak         . 13)
    (procedure    . 14)
    (return       . 15)
    (foreign      . 18)
    (string       . 19)
    (s8vector     . 20)
    (u8vector     . 21)
    (s16vector    . 22)
    (u16vector    . 23)
    (s32vector    . 24)
    (u32vector    . 25)
    (f32vector    . 26)
    (s64vector    . 27)
    (u64vector    . 28)
    (f64vector    . 29)
    (flonum       . 30)
    (bignum       . 31)))

(define (subtype-tag subtype)
  (fxarithmetic-shift (cdr (assq subtype subtype-tags)) head-type-tag-bits))

(define subtype-tag-bits 5)
(define subtype-tag-mask
  (fxarithmetic-shift
    (fx- (fxarithmetic-shift 1 subtype-tag-bits) 1)
    head-type-tag-bits))

;; Lengths in bytes are located in the head of memory allocated objects.
(define length-mask
  (fxnot ; XXX
    (fx- (fxarithmetic-shift 1 (fx+ head-type-tag-bits subtype-tag-bits)) 1)))

;;-----------------------------------------------------------------------------

(define (body-offset type width)
  (fx- 0 (type-tag type) width))

(define (header-offset type width)
  (fx- 0 (type-tag type) width width))

;;-----------------------------------------------------------------------------

(define (desc-type desc)    (vector-ref desc 1))
(define (desc-encoder desc) (vector-ref desc 2))

(define (desc-type-tag desc)
  (type-tag (desc-type desc)))

(define (desc-encoder? encoder)
  (procedure? encoder))

;;-----------------------------------------------------------------------------

(define (imm-desc type encoder)
  (vector 'imm type encoder))

(define imm-type desc-type)
(define imm-encoder desc-encoder)

(define imm-type-tag desc-type-tag)

(define (imm-type? type)
  (or (eq? type 'fixnum)
      (eq? type 'special)))

(define imm-encoder? desc-encoder?)

(define (imm-desc? desc)
  (and (eq? 'imm (vector-ref desc 0))
       (imm-type?    (imm-type desc))
       (imm-encoder? (imm-encoder desc))))

;;-----------------------------------------------------------------------------

(define (ref-desc type encoder subtype #!optional (size #f))
  (vector 'ref type encoder subtype size))

(define ref-type desc-type)
(define ref-encoder desc-encoder)
(define (ref-subtype desc) (vector-ref desc 3))
(define (ref-size desc)    (vector-ref desc 4))

(define ref-type-tag desc-type-tag)
(define (ref-subtype-tag desc)
  (subtype-tag (ref-subtype desc)))

(define (ref-type? type)
  (or (eq? type 'subtyped)
      (eq? type 'pair)))

(define ref-encoder? desc-encoder?)

(define (ref-subtype? subtype)
  (assq subtype subtype-tags))

(define (ref-size? size)
  (or (fixnum? size) (eq? size #f)))

