(define (univ-emit-getopnds ctx gvm-opnds)
  (map (lambda (gvm-opnd) (univ-emit-getopnd ctx gvm-opnd))
       gvm-opnds))

(define (univ-emit-setloc ctx gvm-loc val)

  (cond ((reg? gvm-loc)
         (^setreg (reg-num gvm-loc)
                  val))

        ((stk? gvm-loc)
         (^setstk (+ (stk-num gvm-loc) (ctx-stack-base-offset ctx))
                  val))

        ((glo? gvm-loc)
         (^setglo (glo-name gvm-loc)
                  val))

        ((clo? gvm-loc)
         (^setclo (^getopnd (clo-base gvm-loc))
                  (clo-index gvm-loc)
                  val))

        (else
         (compiler-internal-error
          "univ-emit-setloc, unknown 'gvm-loc':"
          gvm-loc))))

(define (univ-emit-obj* ctx obj force-var?)

  (cond ((or (false-object? obj)
             (boolean? obj))
         (^boolean-obj obj))

        ((number? obj)
         (cond ((not (real? obj)) ;; non-real complex number
                (univ-obj-use
                 ctx
                 obj
                 force-var?
                 (lambda ()
                   (^cpxnum-make (univ-emit-obj* ctx (real-part obj) #f)
                                 (univ-emit-obj* ctx (imag-part obj) #f)))))

               ((not (exact? obj)) ;; floating-point number
                (^flonum-box (^float obj)))

               ((not (integer? obj)) ;; non-integer rational number
                (univ-obj-use
                 ctx
                 obj
                 force-var?
                 (lambda ()
                   (^ratnum-make (univ-emit-obj* ctx (numerator obj) #f)
                                 (univ-emit-obj* ctx (denominator obj) #f)))))

               (else ;; exact integer
                (if (and (>= obj univ-fixnum-min)
                         (<= obj univ-fixnum-max))

                    (^fixnum-box (^int obj))

                    (univ-obj-use
                     ctx
                     obj
                     force-var?
                     (lambda ()
                       (^new 'bignum
                             (univ-num-array-constant
                              ctx
                              'bigdigit
                              (univ-bignum->digits obj)))))))))

        ((char? obj)
         (^char-obj obj force-var?))

        ((string? obj)
         (^string-obj obj force-var?))

        ((symbol-object? obj)
         (^symbol-obj obj force-var?))

        ((keyword-object? obj)
         (^keyword-obj obj force-var?))

        ((null? obj)
         (^null-obj))

        ((void-object? obj)
         (^void-obj))

        ((end-of-file-object? obj)
         (^eof))

        ((absent-object? obj)
         (^absent))

        ((deleted-object? obj)
         (^deleted))

        ((unused-object? obj)
         (^unused))

        ((unbound1-object? obj)
         (^unbound1))

        ((unbound2-object? obj)
         (^unbound2))

        ((optional-object? obj)
         (^optional))

        ((key-object? obj)
         (^key))

        ((rest-object? obj)
         (^rest))

        ((proc-obj? obj)
         (univ-emit-obj-proc-as ctx 'scmobj obj))

        ((pair? obj)
         (univ-obj-use
          ctx
          obj
          force-var?
          (lambda ()
            (^cons (univ-emit-obj* ctx (car obj) #f)
                   (univ-emit-obj* ctx (cdr obj) #f)))))

        ((vector-object? obj)
         (univ-obj-use
          ctx
          obj
          force-var?
          (lambda ()
            (^vector-box
             (^array-literal
              'scmobj
              (map (lambda (x) (univ-emit-obj* ctx x #f))
                   (vector->list obj)))))))

        ((u8vect? obj)
         (univ-obj-use
          ctx
          obj
          force-var?
          (lambda ()
            (^u8vector-box
             (univ-num-array-constant ctx 'u8 (u8vect->list obj))))))

        ((u16vect? obj)
         (univ-obj-use
          ctx
          obj
          force-var?
          (lambda ()
            (^u16vector-box
             (univ-num-array-constant ctx 'u16 (u16vect->list obj))))))

        ((u32vect? obj)
         (univ-obj-use
          ctx
          obj
          force-var?
          (lambda ()
            (^u32vector-box
             (univ-num-array-constant ctx 'u32 (u32vect->list obj))))))

        ((u64vect? obj)
         (univ-obj-use
          ctx
          obj
          force-var?
          (lambda ()
            (^u64vector-box
             (univ-num-array-constant ctx 'u64 (u64vect->list obj))))))

        ((s8vect? obj)
         (univ-obj-use
          ctx
          obj
          force-var?
          (lambda ()
            (^s8vector-box
             (univ-num-array-constant ctx 's8 (s8vect->list obj))))))

        ((s16vect? obj)
         (univ-obj-use
          ctx
          obj
          force-var?
          (lambda ()
            (^s16vector-box
             (univ-num-array-constant ctx 's16 (s16vect->list obj))))))

        ((s32vect? obj)
         (univ-obj-use
          ctx
          obj
          force-var?
          (lambda ()
            (^s32vector-box
             (univ-num-array-constant ctx 's32 (s32vect->list obj))))))

        ((s64vect? obj)
         (univ-obj-use
          ctx
          obj
          force-var?
          (lambda ()
            (^s64vector-box
             (univ-num-array-constant ctx 's64 (s64vect->list obj))))))

        ((f32vect? obj)
         (univ-obj-use
          ctx
          obj
          force-var?
          (lambda ()
            (^f32vector-box
             (univ-num-array-constant ctx 'f32 (f32vect->list obj))))))

        ((f64vect? obj)
         (univ-obj-use
          ctx
          obj
          force-var?
          (lambda ()
            (^f64vector-box
             (univ-num-array-constant ctx 'f64 (f64vect->list obj))))))

        ((structure-object? obj)
         (univ-obj-use
          ctx
          obj
          force-var?
          (lambda ()
            (let* ((slots
                    (structure->list obj))
                   (cyclic?
                    (eq? (car slots) obj)))
              (^structure-box
               (^array-literal
                'scmobj
                (cons (if cyclic? ;; the root type descriptor is cyclic
                          (^null) ;; handle this specially
                          (univ-emit-obj* ctx (car slots) #f))
                      (map (lambda (x) (univ-emit-obj* ctx x #f))
                           (cdr slots)))))))))

        ((box-object? obj)
         (univ-obj-use
          ctx
          obj
          force-var?
          (lambda ()
            (^box (^obj (unbox-object obj))))))

        (else
         (compiler-user-warning #f "UNIMPLEMENTED OBJECT:" obj)
         (^str
          (string-append
           "UNIMPLEMENTED OBJECT: "
           (object->string obj))))))

(define (univ-emit-obj-proc-as ctx type obj)
  (let* ((name
          (proc-obj-name obj))
         (parent-entry-point
          (if (proc-obj-code obj) ;; procedure defined in this module?
              (univ-emit-this-mod-jumpable ctx (gvm-proc-use ctx name) #f)
              (^getpeps (string->symbol name)))))
    (if (eq? type 'scmobj)
        (^conv* 'scmobj (^upcast* 'parententrypt 'entrypt parent-entry-point))
        (^upcast* 'parententrypt type parent-entry-point))))

(define (univ-emit-obj ctx obj)
  (univ-emit-obj* ctx obj #t))

(define (univ-obj-type obj)

  (cond ((or (false-object? obj)
             (boolean? obj))
         'boolean)

        ((number? obj)
         (cond ((not (real? obj)) ;; non-real complex number
                'cpxnum)

               ((not (exact? obj)) ;; floating-point number
                'flonum)

               ((not (integer? obj)) ;; non-integer rational number
                'ratnum)

               (else ;; exact integer
                (if (and (>= obj univ-fixnum-min)
                         (<= obj univ-fixnum-max))
                    'fixnum
                    'bignum))))

        ((char? obj)
         'char)

        ((string? obj)
         'string)

        ((symbol-object? obj)
         'symbol)

        ((keyword-object? obj)
         'keyword)

        ((null? obj)
         'null)

        ((void-object? obj)
         'void)

        ((end-of-file-object? obj)
         'eof)

        ((absent-object? obj)
         'absent)

        ((deleted-object? obj)
         'deleted)

        ((unused-object? obj)
         'unused)

        ((or (unbound1-object? obj)
             (unbound2-object? obj))
         'unbound)

        ((optional-object? obj)
         'optional)

        ((key-object? obj)
         'key)

        ((rest-object? obj)
         'rest)

        ((proc-obj? obj)
         (if (proc-obj-code obj) ;; procedure defined in this module?
             'jumpable
             'parententrypoint))

        ((pair? obj)
         'pair)

        ((vector-object? obj)
         'vector)

        ((u8vect? obj)
         'u8vector)

        ((u16vect? obj)
         'u16vector)

        ((u32vect? obj)
         'u32vector)

        ((u64vect? obj)
         'u64vector)

        ((s8vect? obj)
         's8vector)

        ((s16vect? obj)
         's16vector)

        ((s32vect? obj)
         's32vector)

        ((s64vect? obj)
         's64vector)

        ((f32vect? obj)
         'f32vector)

        ((f64vect? obj)
         'f64vector)

        ((structure-object? obj)
         'structure)

        (else
         ;;TODO: handle these types better
         ;;  box
         ;;  closure
         ;;  continuation
         ;;  foreign
         ;;  promise
         ;;  values
         ;;  will
         'scmobj)))

(define univ-mdigit-width 14)
(define univ-mdigit-base (expt 2 univ-mdigit-width))
(define univ-mdigit-base-minus-1 (- univ-mdigit-base 1))

(define (univ-bignum->digits obj)

  (define (dig n len rest)
    (cond ((= len 1)
           (cons n rest))
          (else
           (let* ((hi-len (quotient len 2))
                  (lo-len (- len hi-len))
                  (lo-len-bits (* univ-mdigit-width lo-len)))
             (let* ((hi (arithmetic-shift n (- lo-len-bits)))
                    (lo (- n (arithmetic-shift hi lo-len-bits))))
               (dig lo
                    lo-len
                    (dig hi
                         hi-len
                         rest)))))))

  (let* ((width (integer-length obj))
         (len (+ (quotient width univ-mdigit-width) 1)))
    (dig (if (< obj 0)
           (+ (arithmetic-shift 1 (* univ-mdigit-width len)) obj)
           obj)
         len
         '())))

(define (univ-typed-array-constructor ctx type)
  (case (target-name (ctx-target ctx))

    ((js)
     (case type
       ((s8)  "Int8Array")
       ((u8)  "Uint8Array")
       ((s16) "Int16Array")
       ((u16) "Uint16Array")
       ((s32) "Int32Array")
       ((u32) "Uint32Array")
       ((f32) "Float32Array")
       ((f64) "Float64Array")
       (else  #f)))

    ((python)
     (case type
       ((u8) "bytearray")
       (else #f)))

    (else
     #f)))

(define (univ-array-constructor ctx type)
  (or (univ-typed-array-constructor ctx type)
      (case (target-name (ctx-target ctx))
        ((js)
         "Array")
        ((python)
         "list")
        (else
         #f))))

(define (univ-emit-array-literal ctx type elems)
  (case (target-name (ctx-target ctx))

    ((js python ruby)
     (let ((array (^ "[" (univ-separated-list "," elems) "]"))
           (typed-array-constructor (univ-typed-array-constructor ctx type)))
       (if typed-array-constructor
           (^new* typed-array-constructor (list array))
           array)))

    ((php)
     (^apply "array" elems))

    ((java)
     (^ "new " (^type (list 'array type)) "{" (univ-separated-list "," elems) "}"))

    ((go)
     (^ "[]" (^type type) "{" (univ-separated-list "," elems) "}"))

    (else
     (compiler-internal-error
      "univ-emit-array-literal, unknown target"))))

(define (univ-emit-extensible-array-literal ctx type elems)
  (case (target-name (ctx-target ctx))

    ((python)
     (let ((key-vals
            (let loop ((i 0) (lst elems) (rev-kv '()))
              (if (pair? lst)
                  (loop (+ i 1)
                        (cdr lst)
                        (cons (^ i ":" (car lst)) rev-kv))
                  (reverse rev-kv)))))
       (^ "{" (univ-separated-list "," key-vals) "}")))

    (else
     (univ-emit-array-literal ctx type elems))))

(define (univ-emit-new-array ctx type len)
  (case (target-name (ctx-target ctx))

    ((js)
     (^new (list 'array type) len))

    ((php)
     (^if-expr 'scmobj
               (^= len (^int 0)) ;; array_fill does not like len=0
               (^array-literal type '())
               (^call-prim
                "array_fill"
                (^int 0)
                len
                (^int 0))))

    ((python)
     (^* (^ "[" (^int 0) "]") len))

    ((ruby)
     (^call-prim (^member "Array" 'new) len))

    ((java)
     (^ "new " (^type type) "[" len "]"))

    ((go)
     (^ "make(" (^type (list 'array type)) "," len ")"))

    (else
     (compiler-internal-error
      "univ-emit-new-array, unknown target"))))

(define (univ-emit-make-array ctx type return len init)
  (case (target-name (ctx-target ctx))

    ((js)
     ;; TODO: add for loop constructor
     (let ((elems (^local-var 'elems)))
       (^ (^var-declaration
           (list 'array type)
           elems
           (^new-array type len))
          "
          for (var i=0; i<" len "; i++) {
            " elems "[i] = " init ";
          }
          "
          (return elems))))

    ((php)
     (return
      (^if-expr 'scmobj
                (^= len (^int 0)) ;; array_fill does not like len=0
                (^array-literal type '())
                (^call-prim
                 "array_fill"
                 (^int 0)
                 len
                 init))))

    ((python)
     (return
      (^* (^array-literal type (list init)) len)))

    ((ruby)
     (return
      (^call-prim (^member "Array" 'new) len init)))

    ((java)
     ;; TODO: add for loop constructor
     (let ((elems (^local-var 'elems)))
       (^ (^var-declaration
           (list 'array type)
           elems
           (^new-array type len))
          "
          for (int i=0; i<" len "; i++) {
            " elems "[i] = " init ";
          }
          "
          (return elems))))

    ((go)
     (^ "~~~TODO1:univ-emit-make-array~~~"))

    (else
     (compiler-internal-error
      "univ-emit-make-array, unknown target"))))

(define (univ-num-array-constant ctx type elems)
  (if (and (memq (target-name (ctx-target ctx)) '(js python))
           (memq type '(u8 u16 u32 bigdigit unicode))
           (univ-compactness>=? ctx 6))

      (let ((s (base92-encode (list->vector elems))))
        (^call-prim
         (^rts-method-use 'base92_decode)
         (^str s)))

      (^array-literal type (map (lambda (n) (^num-of-type type n)) elems))))

(define univ-renamed-fields
  '(
    ;; classes ctrlpt and part of entrypt, parententrypoint, and returnpt
    (id        . a)
    (parent    . b)

    ;; classes entrypt and part of parententrypoint
    ;;(id        . a)
    ;;(parent    . b)
    (nfree     . c)

    ;; class parententrypoint
    ;;(id        . a)
    ;;(parent    . b)
    ;;(nfree     . c)
    (name      . d)
    (ctrlpts   . e)
    (info      . f)
    (prim      . g)

    ;; class returnpt
    ;;(id        . a)
    ;;(parent    . b)
    (fs        . h) ;; must not clash with nfree field to implement procedure?
    (link      . d)

    ;; class closure
    (slots     . a)

    ;; class promise
    (state     . a)

    ;; class will
    (testator  . a)
    (action    . b)

    ;; class values
    (vals      . a)

    ;; class fixnum, flonum, boolean, box and part of foreign
    (val       . a)

    ;; class foreign
    ;;(val       . a)
    (tags      . b)

    ;; class scheme
    (scmobj    . a)

    ;; class bignum
    (digits    . a)

    ;; class ratnum
    (num       . a)
    (den       . b)

    ;; class cpxnum
    (real      . a)
    (imag      . b)

    ;; class pair
    (car       . a)
    (cdr       . b)

    ;; class vector, u8vector, etc
    (elems     . a)

    ;; class structure and frame
    (slots     . a)

    ;; class continuation
    (frame     . a)
    (denv      . b)

    ;; class char
    (code      . a)

    ;; class string
    (codes     . a)

    ;; class modlinkinfo
    ;;(name      . d)
    (index     . a)
    (preload   . b)

    ;; class symbol and keyword
    (hname     . a)
    ;;(name      . d)
    (hash      . b)
    (interned  . c)))

(define (univ-field-rename ctx name)
  (if (univ-compactness>=? ctx 5)
      (let ((x (assq name univ-renamed-fields)))
        (or (and x (cdr x)) name))
      (if (and (eq? name 'name)
               (eq? 'js (target-name (ctx-target ctx))))
          '_name ;; avoid clash with builtin "name" attribute of functions
          name)))

(define (univ-rts-field-low-level-name ctx name)
  (if (univ-compactness>=? ctx 5)
      (case name
        ((r0)        'r)
        ((r1)        'a)
        ((r2)        'b)
        ((r3)        'c)
        ((r4)        'd)
        ((glo)       'g)
        ((stack)     's)
        ((sp)        't)
        ((nargs)     'n)
        ((peps)      'e)
        ((pollcount) 'q)
        ((inttemp1)  'o)
        ((inttemp2)  'h)
        (else        name))
      name))

(define (univ-rts-method-low-level-name ctx name)
  (if (univ-compactness>=? ctx 5)
      (case name
        ((poll)                 'p)
        ((wrong_nargs)          'w)
        ((make_interned_symbol) 'i)
        ((check_procedure_glo)  'u)
        ((ctrlpt_init)          'j)
        ((returnpt_init)        'k)
        ((entrypt_init)         'l)
        ((parententrypt_init)   'm)
        ((flonumbox)            'F)
        ((flonump)              'f)
        ((vectorbox)            'V)
        ((vectorp)              'v)
        ((stringbox)            'Z)
;;        ((stringp)              'z)
        ((cons)                 'X)
        ((pairp)                'x)
        ((jsnumberp)            'y)
        ((base92_decode)        'z)
        (else                   name))
      name))

(define univ-c-id-reserved 260)

(define univ-cst-prefix "cst")
(define univ-bb-prefix "bb")
(define univ-capitalized-bb-prefix "Bb")

(define (univ-compactness>=? ctx level)
  (>= (or (univ-get-semantics-changing-option ctx 'compactness)
          (target-compactness (ctx-target ctx)))
      level))

;; =============================================================================

(define (gvm-lbl-use ctx lbl)
  (univ-emit-this-mod-jumpable ctx (gvm-lbl-use-aux ctx lbl) #f))

(define (gvm-lbl-use-aux ctx lbl)
  (gvm-bb-use ctx (lbl-num lbl) (ctx-ns ctx)))

(define (gvm-proc-use ctx name)
  (gvm-bb-use ctx 1 (scheme-id->c-id name)))

(define (gvm-bb-use ctx num ns)
  (let ((id (lbl->id ctx num ns)))
    ;;TODO: remove?
    ;;(use-global ctx (univ-emit-mod-field ctx "ZZZ" id))
    id))

(define (lbl->id ctx num ns)
  (label->id ctx univ-bb-prefix num ns))

(define (label->id ctx prefix num ns)
  (let* ((key (vector prefix num ns))
         (label-table (ctx-label-table ctx)))
    (or (table-ref label-table key #f)
        (let* ((label-ns
                (ctx-label-ns ctx))
               (id
                (if label-ns
                    (string-append
                     (nonneg-integer->c-id
                      (+ univ-c-id-reserved (table-length label-table)))
                     label-ns)
                    (^ prefix num "_" ns))))
          (table-set! label-table key id)
          id))))

(define (univ-foldr-range lo hi rest fn)
  (if (<= lo hi)
      (univ-foldr-range
       lo
       (- hi 1)
       (fn hi rest)
       fn)
      rest))

(define (univ-pop-args-to-vars ctx nb-args)
  (let ((nb-stacked (max 0 (- nb-args (univ-nb-arg-regs ctx)))))
    (univ-foldr-range
     1
     nb-args
     (^)
     (lambda (i rest)
       (^ rest
          (let ((x (- i nb-stacked)))
            (if (>= x 1)
                (^var-declaration
                 'scmobj
                 (^local-var (^ 'arg i))
                 (^getreg x))
                (^pop (lambda (expr)
                        (^var-declaration
                         'scmobj
                         (^local-var (^ 'arg i))
                         expr))))))))))

(define (univ-push-args ctx)
  (univ-foldr-range
   0
   (- (univ-nb-arg-regs ctx) 1)
   (^)
   (lambda (i rest)
     (^if (^> (^getnargs) i)
          (^ (^push (^getreg (+ i 1)))
             rest)))))

(define (univ-pop-args-to-regs ctx lo)
  (univ-foldr-range
   0
   (- (univ-nb-arg-regs ctx) 1)
   (^)
   (lambda (i rest)
     (let ((x
            (^ rest
               (^pop (lambda (expr)
                       (^setreg (+ i 1) expr))))))
       (if (< i lo)
           x
           (^if (^> (^getnargs) (- i lo))
                x))))))

(define (univ-min-memoized-fixnum ctx) 0)
(define (univ-max-memoized-fixnum ctx) 256)

;;;============================================================================
