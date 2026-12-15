(define string-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'string))

(define s8vector-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    's8vector))

(define u8vector-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'u8vector))

(define s16vector-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    's16vector))

(define u16vector-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'u16vector))

(define s32vector-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    's32vector))

(define u32vector-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'u32vector))

(define f32vector-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'f32vector))

(define s64vector-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    's64vector))

(define u64vector-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'u64vector))

(define f64vector-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'f64vector))

(define flonum-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'flonum)) ; XXX size

(define bignum-desc
  (ref-desc
    'subtyped
    (lambda (val) #f)
    'bignum))

;;-----------------------------------------------------------------------------

; FIXME Check if fixnum on target, not compilation machine
(define (object->desc object) ; XXX
  (cond ((fixnum? object)             fixnum-desc)
        ((char? object)               char-desc)
        ((eq? object #f)              fal-desc)
        ((eq? object #t)              tru-desc)
        ((null? object)               nul-desc)
        ((end-of-file-object? object) eof-desc)
        ((void-object? object)        void-desc)
        ((absent-object? object)      absent-desc)
        ((unbound1-object? object)    unb1-desc)
        ((unbound2-object? object)    unb2-desc)
        ((optional-object? object)    optional-desc)
        ((key-object? object)         keyobj-desc)
        ((rest-object? object)        rest-desc)
        ((unused-object? object)      unused-desc)
        ((deleted-object? object)     deleted-desc)
        ((pair? object)               pair-desc)
        ((vector? object)             vector-desc)
        ((rational? object)           ratnum-desc)
        ((complex? object)            cpxnum-desc)
        ((structure-object? object)   structure-desc)
        ((box? object)                boxvalues-desc)
        ((##meroon? object)           meroon-desc)
        ((##jazz? object)             jazz-desc)
        ((symbol? object)             symbol-desc)
        ((keyword? object)            keyword-desc)
        ((##frame? object)            frame-desc)
        ((continuation? object)       continuation-desc)
        ((promise? object)            promise-desc)
        ; TODO weak-desc
        ((procedure? object)          procedure-desc)
        ((##return? object)           return-desc)
        ((foreign? object)            foreign-desc)
        ((string? object)             string-desc)
        ((s8vect? object)             s8vector-desc)
        ((u8vect? object)             u8vector-desc)
        ((s16vect? object)            s16vector-desc)
        ((u16vect? object)            u16vector-desc)
        ((s32vect? object)            s32vector-desc)
        ((u32vect? object)            u32vector-desc)
        ((f32vect? object)            f32vector-desc)
        ((s64vect? object)            s64vector-desc)
        ((u64vect? object)            u64vector-desc)
        ((f64vect? object)            f64vector-desc)
        ((flonum? object)             flonum-desc)
        ((integer? object)            bignum-desc)
        (else (compiler-internal-error
                "object->desc, no description for object" object))))

(define (imm-object? object)
  (imm-desc? (object->desc object)))

(define (ref-object? object)
  (ref-desc? (object->desc object)))

(define (imm-encode object)
  (let ((desc (object->desc object)))
    (if (imm-desc? desc)
        ((imm-encoder desc) object)
        (compiler-internal-error
          "imm-encode, object not of immediate type" object))))

(define (ref-encode object)
  (let ((desc (object->desc object)))
    (if (ref-desc? desc)
        ((ref-encoder desc) object)
        (compiler-internal-error
          "ref-encode, object not of reference type" object))))

;;=============================================================================
