(define (ref-desc? desc)
  (and (eq? 'ref (vector-ref desc 0))
       (ref-type?    (ref-type desc))
       (ref-encoder? (ref-encoder desc))
       (ref-subtype? (ref-subtype desc))
       (ref-size?    (ref-size desc))))

;;-----------------------------------------------------------------------------

(define (tagged-value val type) ; XXX
  (+ (arithmetic-shift val type-tag-bits) (type-tag type)))

(define fixnum-desc
  (imm-desc
    'fixnum
    (lambda (val)
      (tagged-value val 'fixnum))))

(define char-desc
  (imm-desc
    'special
    (lambda (val)
      (tagged-value (char->integer val) 'special)))) ; XXX

(define (special-desc val)
  (imm-desc
    'special
    (lambda (#!optional (_ #f)) ; XXX
      (tagged-value val 'special))))

(define fal-desc      (special-desc -1))
(define tru-desc      (special-desc -2))
(define nul-desc      (special-desc -3))
(define eof-desc      (special-desc -4))
(define void-desc     (special-desc -5))
(define absent-desc   (special-desc -6))
(define unb1-desc     (special-desc -7))
(define unb2-desc     (special-desc -8))
(define optional-desc (special-desc -9))
(define keyobj-desc   (special-desc -10))
(define rest-desc     (special-desc -11))
(define unused-desc   (special-desc -14))
(define deleted-desc  (special-desc -15))

;;-----------------------------------------------------------------------------

; TODO Encoders

(define pair-desc
  (ref-desc
    'pair
    (lambda (val) #f)
    'pair 2))

(define vector-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'vector))

(define ratnum-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'ratnum 2))

(define cpxnum-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'cpxnum 2))

(define structure-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'structure))

(define boxvalues-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'boxvalues 1))

(define meroon-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'meroon))

(define jazz-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'jazz))

(define symbol-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'symbol 4))

(define keyword-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'keyword 3))

(define frame-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'frame))

(define continuation-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'continuation 2))

(define promise-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'promise 1))

(define weak-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'weak 3))

(define procedure-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'procedure))

(define return-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'return))

(define foreign-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'foreign 3))

