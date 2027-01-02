;;;----------------------------------------------------------------------------

(define (targ-opnd opnd) ; fetch GVM operand

  (if (and targ-fp-cache-enabled? (or (reg? opnd) (stk? opnd)))
    (targ-fp-cache-write-if-dirty opnd))

  (cond ((reg? opnd)
         (let ((n (reg-num opnd)))
           (targ-rd-reg n)
           (cons 'r n)))

        ((stk? opnd)
         (let* ((slot (stk-num opnd))
                (cached (targ-stk-cache-probe slot)))
           (targ-stk-cache-consume-read! slot)
           (if cached
               cached
               (let ((off (- slot targ-proc-fp)))
                 (targ-rd-fp)
                 (if (targ-stk-cache-eligible? slot)
                     (let ((wvar (targ-stk-cache-enter slot)))
                       (targ-emit (list "SET_W" wvar (list "STK" off)))
                       wvar)
                     (list "STK" off))))))

        ((glo? opnd)
         (let ((name (glo-name opnd)))
           (targ-use-glo name #f)
           (targ-c-id-glo2 (symbol->string name))))

        ((clo? opnd)
         (list "CLO"
               (targ-opnd (clo-base opnd))
               (clo-index opnd)))

        ((lbl? opnd)
         (let ((n (lbl-num opnd)))
           (list "LBL" (targ-ref-lbl-val n))))

        ((obj? opnd)
         (targ-use-obj (obj-val opnd)))

        (else
         (compiler-internal-error
           "targ-opnd, unknown 'opnd'" opnd))))

(define (targ-loc-opnd loc)

  (cond ((reg? loc)
         (let ((n (reg-num loc)))
           (targ-wr-reg n))
         (targ-opnd loc))

        ((stk? loc)
         (if targ-fp-cache-enabled?
           (targ-fp-cache-invalidate loc))
         (targ-stk-cache-invalidate loc)
         (targ-rd-fp)
         (list "STK" (- (stk-num loc) targ-proc-fp)))

        ((glo? loc)
         (let ((name (glo-name loc)))
           (targ-use-glo name #t))
         (targ-opnd loc))

        (else
         (targ-opnd loc))))

(define (targ-loc loc val) ; store GVM location
  (let ((x (targ-loc-no-invalidate loc val)))

    (if (and targ-fp-cache-enabled? (or (reg? loc) (stk? loc)))
      (targ-fp-cache-invalidate loc))

    x))

(define (targ-loc-no-invalidate loc val) ; store GVM location without
                                         ; invalidating flonum cache
  (cond ((reg? loc)
         (let ((n (reg-num loc)))
           (targ-wr-reg n)
           (list 'set-r n val)))

        ((stk? loc)
         (let* ((slot (stk-num loc))
                (off (- slot targ-proc-fp)))
           (targ-rd-fp)
           (if (targ-stk-cache-eligible? slot)
               (let ((wvar (or (targ-stk-cache-probe slot)
                               (targ-stk-cache-enter slot))))
                 (list "SET_STK_W" off wvar val))
               (begin
                 (targ-stk-cache-invalidate loc)
                 (list "SET_STK" off val)))))

        ((glo? loc)
         (let ((name (glo-name loc)))
           (list "SET_GLO"
                 (targ-use-glo name #t)
                 (targ-c-id-glo (symbol->string name))
                 val)))

        ((clo? loc)
         (list "SET_CLO"
               (targ-opnd (clo-base loc))
               (clo-index loc)))

        (else
         (compiler-internal-error
           "targ-loc, unknown 'loc'" loc))))

(define (targ-opnd* opnd flo?) ; fetch a GVM operand in unboxed form (an unboxed flonum when flo? is not #f)
  (cond ((not flo?)
         (targ-opnd opnd))
        ((and (obj? opnd)
              (eq? (targ-obj-type (obj-val opnd)) 'subtyped)
              (eq? (targ-obj-subtype (obj-val opnd)) 'flonum)
              targ-use-c-fp-constants?
              (not (targ-unusual-float? (obj-val opnd))))
         (obj-val opnd))
        (else
         (let ((f64unbox
                (case flo?
                  ((iflonum) "F64UNBOXI")
                  (else      "F64UNBOX"))))
           (if (and targ-fp-cache-enabled? (or (reg? opnd) (stk? opnd)))
               (let ((stamp1 (targ-fp-cache-probe opnd)))
                 (if stamp1
                     (begin
                       (if (stk? opnd)
                           (targ-stk-cache-consume-read! (stk-num opnd)))
                       (targ-unboxed-loc->code opnd stamp1))
                     (let* ((stamp2 (targ-fp-cache-enter opnd #f))
                            (code (targ-unboxed-loc->code opnd stamp2)))
                       (targ-emit
                        (list "SET_F64" code (list f64unbox (targ-opnd opnd))))
                       code)))
               (list f64unbox (targ-opnd opnd)))))))

(define (targ-loc-flo loc val fs) ; store unboxed flonum to GVM location
  (if (and targ-fp-cache-enabled? (or (reg? loc) (stk? loc)))
    (begin
      (targ-fp-cache-invalidate loc)
      (targ-stk-cache-invalidate loc)
      (let* ((stamp (targ-fp-cache-enter loc #t))
             (code (targ-unboxed-loc->code loc stamp)))
        (list "SET_F64" code val)))
    (targ-loc loc (list "F64BOX" val))))

;;;----------------------------------------------------------------------------

(define (targ-adjust-stack fs)
  (if (= targ-proc-fp fs)
    #f
    (let ((fp targ-proc-fp))
      (set! targ-proc-fp fs)
      (targ-rd-fp)
      (targ-wr-fp)
      (list "ADJFP" (- fs fp)))))

(define (targ-sn-opnd opnd sn)
  (cond ((stk? opnd)
         (max (stk-num opnd) sn))
        ((clo? opnd)
         (targ-sn-opnd (clo-base opnd) sn))
        (else
         sn)))

(define (targ-sn-opnds opnds sn)
  (if (pair? opnds)
    (targ-sn-opnd (car opnds) (targ-sn-opnds (cdr opnds) sn))
    sn))

(define (targ-sn-loc loc sn)
  (if loc
    (targ-sn-opnd loc sn)
    sn))

;;;----------------------------------------------------------------------------

;; Basic-block clean-copy stack scalar cache management.
;; Eliminates redundant stack reloads across heap allocations and pointer writes
;; under -fno-strict-aliasing while remaining strictly local to non-GC regions.

(define targ-stk-cache-enabled? #f)
(set! targ-stk-cache-enabled? #t)

(define (targ-stk-cache-disable!)
  (set! targ-stk-cache-active? #f)
  (set! targ-stk-cache #f))

(define (targ-stk-cache-init!)
  (set! targ-stk-cache-active? #t)
  (set! targ-stk-cache (cons 0 '())))

(define (targ-stk-cache-consume-read! slot)
  (if targ-bb-stk-uses
    (let ((rem (stretchable-vector-ref targ-bb-stk-uses slot)))
      (if (> rem 0)
        (stretchable-vector-set! targ-bb-stk-uses slot (- rem 1))))))

(define (targ-stk-cache-eligible? slot)
  (and targ-stk-cache-enabled?
       targ-stk-cache-active?
       targ-stk-cache
       targ-bb-stk-uses
       (>= (stretchable-vector-ref targ-bb-stk-uses slot) 1)))

(define (targ-stk-cache-var idx)
  (list (string-append "w" (number->string idx))))

(define (targ-stk-cache-probe slot)
  (and targ-stk-cache-enabled?
       targ-stk-cache-active?
       targ-stk-cache
       (let ((entry (assv slot (cdr targ-stk-cache))))
         (and entry (cdr entry)))))

(define (targ-stk-cache-enter slot)
  (let* ((idx (car targ-stk-cache))
         (next-idx (+ idx 1))
         (wvar (targ-stk-cache-var idx)))
    (set-car! targ-stk-cache next-idx)
    (set-cdr! targ-stk-cache (cons (cons slot wvar) (cdr targ-stk-cache)))
    (if (> next-idx targ-proc-max-stk-cache-vars)
      (begin
        (set! targ-proc-max-stk-cache-vars next-idx)
        (if (> next-idx targ-module-max-stk-cache-vars)
          (set! targ-module-max-stk-cache-vars next-idx))))
    wvar))

(define (targ-stk-cache-invalidate opnd)
  (if (and targ-stk-cache (stk? opnd))
    (let ((slot (stk-num opnd)))
      (let loop ((lst (cdr targ-stk-cache)) (acc '()))
        (if (pair? lst)
          (if (= (caar lst) slot)
            (set-cdr! targ-stk-cache (append (reverse acc) (cdr lst)))
            (loop (cdr lst) (cons (car lst) acc))))))))

;; Floating point number cache management.

(define targ-use-c-fp-constants? #f)
(set! targ-use-c-fp-constants? #t)

(define targ-fp-cache-enabled? #f)
(set! targ-fp-cache-enabled? #t)

(define (targ-fp-cache-init)
  (set! targ-fp-cache (vector 0 '#() 0)))

(define (targ-fp-cache-size)
  (vector-ref targ-fp-cache 0))

(define (targ-fp-cache-write loc stamp)
  (targ-heap-reserve targ-flonum-space #t)
  (targ-emit
    (targ-loc-no-invalidate
      loc
      (list "F64BOX" (targ-unboxed-loc->code loc stamp)))))

(define (targ-fp-cache-write-if-dirty loc)
  (let ((v (vector-ref targ-fp-cache 1)))
    (let ((n (vector-length v)))
      (let loop ((i 0))
        (if (< i n)
          (let ((x (vector-ref v i)))
            (if (and x (vector-ref x 1) (eqv? (vector-ref x 0) loc))
              (begin
                (targ-fp-cache-write loc (vector-ref x 2))
                (vector-set! x 1 #f))
              (loop (+ i 1)))))))))

(define (targ-fp-cache-enter opnd dirty?) ; allocate new entry for opnd
  (let* ((v1
          (vector-ref targ-fp-cache 1))
         (stamp
          (let ((n (+ (vector-ref targ-fp-cache 2) 1)))
            (vector-set! targ-fp-cache 2 n)
            n))
         (entry
          (vector opnd dirty? stamp)))
    (let ((n (vector-length v1)))
      (let loop1 ((i 0))
        (if (< i n)
          (if (vector-ref v1 i)
            (loop1 (+ i 1))
            (vector-set! v1 i entry))
          (let ((v2 (make-vector (+ (* n 2) 1) #f)))
            (let loop2 ((i 0))
              (if (< i n)
                (begin
                  (vector-set! v2 i (vector-ref v1 i))
                  (loop2 (+ i 1)))))
            (vector-set! v2 n entry)
            (vector-set! targ-fp-cache 0 (+ n 1))
            (vector-set! targ-fp-cache 1 v2)))))
    stamp))

(define (targ-fp-cache-probe opnd) ; opnd must be a reg or stack slot
  (let ((v (vector-ref targ-fp-cache 1)))
    (let ((n (vector-length v)))
      (let loop ((i 0))
        (if (< i n)
          (let ((x (vector-ref v i)))
            (if (and x (eqv? (vector-ref x 0) opnd))
              (vector-ref x 2)
              (loop (+ i 1))))
          #f)))))

(define (targ-fp-cache-invalidate opnd) ; opnd must be a reg or stack slot
  (let ((v (vector-ref targ-fp-cache 1)))
    (let ((n (vector-length v)))
      (let loop ((i 0))
        (if (< i n)
          (let ((x (vector-ref v i)))
            (if (and x (eqv? (vector-ref x 0) opnd))
              (vector-set! v i #f))
            (loop (+ i 1))))))))

;;;============================================================================

;; DATABASE OF PRIMITIVES

(define (targ-op name descr)
  (descr (targ-get-prim-info name)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-apply-alloc compute-space proc-safe? side-effects? flo-result? f)
  (targ-setup-inlinable-proc
    proc-safe?
    side-effects?
    flo-result?
    (lambda (opnds sn)
      (targ-heap-reserve-and-check
        (compute-space (length opnds))
        flo-result?
        (targ-sn-opnds opnds sn))
      (f opnds sn))))

(define (targ-apply-cons)
  (targ-apply-alloc
    (lambda (n) targ-pair-space)
    #t ;; proc-safe?
    #f ;; side-effects?
    #f ;; flo-result?
    (targ-apply-simp-generator #f #f "CONS")))

(define (targ-apply-xcons)
  (targ-apply-alloc
    (lambda (n) targ-pair-space)
    #t ;; proc-safe?
    #f ;; side-effects?
    #f ;; flo-result?
    (targ-apply-simp-generator #f #f "XCONS")))

(define (targ-apply-list)
  (targ-apply-alloc
    (lambda (n) (* n targ-pair-space))
    #t ;; proc-safe?
    #f ;; side-effects?
    #f ;; flo-result?
    (lambda (opnds sn)
      (cond ((null? opnds)
             '("NUL"))
            ((null? (cdr opnds))
             (list "CONS" (targ-opnd (car opnds)) '("NUL")))
            (else
             (let* ((rev-elements (reverse (map targ-opnd opnds)))
                    (n (length rev-elements)))
               (targ-emit
                 (list "BEGIN_ALLOC_LIST" (targ-c-unsigned-long n) (car rev-elements)))
               (for-each-index (lambda (elem i)
                                 (targ-emit
                                   (list "ADD_LIST_ELEM" (+ i 1) elem)))
                               (cdr rev-elements))
               (targ-emit
                 (list "END_ALLOC_LIST" n))
               (list "GET_LIST" n)))))))

(define (targ-apply-box)
  (targ-apply-alloc
    (lambda (n) targ-box-space)
    #t ;; proc-safe?
    #f ;; side-effects?
    #f ;; flo-result?
    (targ-apply-simp-generator #f #f "BOX")))

(define (targ-apply-make-will)
  (targ-apply-alloc
    (lambda (n) targ-will-space)
    #t ;; proc-safe?
    'expr ;; this is an expression with side-effects
    #f ;; flo-result?
    (lambda (opnds sn)
      (targ-apply-simp-gen opnds #f "MAKEWILL"))))

(define (targ-apply-make-delay-promise)
  (targ-apply-alloc
    (lambda (n) targ-delay-promise-space)
    #t ;; proc-safe?
    #f ;; side-effects?
    #f ;; flo-result?
    (targ-apply-simp-generator #f #f "MAKEDELAYPROMISE")))

(define (targ-apply-make-continuation)
  (targ-apply-alloc
    (lambda (n) targ-continuation-space)
    #t ;; proc-safe?
    #f ;; side-effects?
    #f ;; flo-result?
    (targ-apply-simp-generator #f #f "MAKECONTINUATION")))

(define (targ-apply-ratnum-make)
  (targ-apply-alloc
    (lambda (n) targ-ratnum-space)
    #t ;; proc-safe?
    #f ;; side-effects?
    #f ;; flo-result?
    (targ-apply-simp-generator #f #f "RATNUMMAKE")))

(define (targ-apply-cpxnum-make)
  (targ-apply-alloc
    (lambda (n) targ-cpxnum-space)
    #t ;; proc-safe?
    #f ;; side-effects?
    #f ;; flo-result?
    (targ-apply-simp-generator #f #f "CPXNUMMAKE")))

(define (targ-apply-make-symbol)
  (targ-apply-alloc
    (lambda (n) targ-symbol-space)
    #t ;; proc-safe?
    #f ;; side-effects?
    #f ;; flo-result?
    (targ-apply-simp-generator #f #f "MAKESYMBOL")))

(define (targ-apply-make-keyword)
  (targ-apply-alloc
    (lambda (n) targ-keyword-space)
    #t ;; proc-safe?
    #f ;; side-effects?
    #f ;; flo-result?
    (targ-apply-simp-generator #f #f "MAKEKEYWORD")))

(define (targ-apply-vector-s kind)
  (targ-apply-vector #t kind))

(define (targ-apply-vector-u kind)
  (targ-apply-vector #f kind))

(define (targ-apply-vector proc-safe? kind)
  (targ-setup-inlinable-proc
    proc-safe?
    #f ;; side-effects?
    #f ;; flo-result?
    (lambda (opnds sn)
      (let ((n (length opnds)))
        (if (and (eq? kind 'values) (= n 1))

          (targ-opnd (car opnds))

          (let ()

            (define (compute-space n)
              (case kind
                ((string)    (targ-string-space n))
                ((s8vector)  (targ-s8vector-space n))
                ((u8vector)  (targ-s8vector-space n))
                ((s16vector) (targ-s8vector-space (* n 2)))
                ((u16vector) (targ-s8vector-space (* n 2)))
                ((s32vector) (targ-s8vector-space (* n 4)))
                ((u32vector) (targ-s8vector-space (* n 4)))
                ((s64vector) (targ-s8vector-space (* n 8)))
                ((u64vector) (targ-s8vector-space (* n 8)))
                ((f32vector) (targ-s8vector-space (* n 4)))
                ((f64vector) (targ-s8vector-space (* n 8)))
                ((values)    (targ-vector-space n))
                ((structure) (targ-vector-space n))
                (else        (targ-vector-space n))))

            (define begin-allocator-name
              (case kind
                ((string)    "BEGIN_ALLOC_STRING")
                ((s8vector)  "BEGIN_ALLOC_S8VECTOR")
                ((u8vector)  "BEGIN_ALLOC_U8VECTOR")
                ((s16vector) "BEGIN_ALLOC_S16VECTOR")
                ((u16vector) "BEGIN_ALLOC_U16VECTOR")
                ((s32vector) "BEGIN_ALLOC_S32VECTOR")
                ((u32vector) "BEGIN_ALLOC_U32VECTOR")
                ((s64vector) "BEGIN_ALLOC_S64VECTOR")
                ((u64vector) "BEGIN_ALLOC_U64VECTOR")
                ((f32vector) "BEGIN_ALLOC_F32VECTOR")
                ((f64vector) "BEGIN_ALLOC_F64VECTOR")
                ((values)    "BEGIN_ALLOC_VALUES")
                ((structure) "BEGIN_ALLOC_STRUCTURE")
                (else        "BEGIN_ALLOC_VECTOR")))

            (define end-allocator-name
              (case kind
                ((string)    "END_ALLOC_STRING")
                ((s8vector)  "END_ALLOC_S8VECTOR")
                ((u8vector)  "END_ALLOC_U8VECTOR")
                ((s16vector) "END_ALLOC_S16VECTOR")
                ((u16vector) "END_ALLOC_U16VECTOR")
                ((s32vector) "END_ALLOC_S32VECTOR")
                ((u32vector) "END_ALLOC_U32VECTOR")
                ((s64vector) "END_ALLOC_S64VECTOR")
                ((u64vector) "END_ALLOC_U64VECTOR")
                ((f32vector) "END_ALLOC_F32VECTOR")
                ((f64vector) "END_ALLOC_F64VECTOR")
                ((values)    "END_ALLOC_VALUES")
                ((structure) "END_ALLOC_STRUCTURE")
                (else        "END_ALLOC_VECTOR")))

            (define add-element
              (case kind
                ((string)    "ADD_STRING_ELEM")
                ((s8vector)  "ADD_S8VECTOR_ELEM")
                ((u8vector)  "ADD_U8VECTOR_ELEM")
                ((s16vector) "ADD_S16VECTOR_ELEM")
                ((u16vector) "ADD_U16VECTOR_ELEM")
                ((s32vector) "ADD_S32VECTOR_ELEM")
                ((u32vector) "ADD_U32VECTOR_ELEM")
                ((s64vector) "ADD_S64VECTOR_ELEM")
                ((u64vector) "ADD_U64VECTOR_ELEM")
                ((f32vector) "ADD_F32VECTOR_ELEM")
                ((f64vector) "ADD_F64VECTOR_ELEM")
                ((values)    "ADD_VALUES_ELEM")
                ((structure) "ADD_STRUCTURE_ELEM")
                (else        "ADD_VECTOR_ELEM")))

            (define getter-operation
              (case kind
                ((string)    "GET_STRING")
                ((s8vector)  "GET_S8VECTOR")
                ((u8vector)  "GET_U8VECTOR")
                ((s16vector) "GET_S16VECTOR")
                ((u16vector) "GET_U16VECTOR")
                ((s32vector) "GET_S32VECTOR")
                ((u32vector) "GET_U32VECTOR")
                ((s64vector) "GET_S64VECTOR")
                ((u64vector) "GET_U64VECTOR")
                ((f32vector) "GET_F32VECTOR")
                ((f64vector) "GET_F64VECTOR")
                ((values)    "GET_VALUES")
                ((structure) "GET_STRUCTURE")
                (else        "GET_VECTOR")))

            (targ-heap-reserve-and-check
              (compute-space n)
              #f
              (targ-sn-opnds opnds sn))

            (let* ((flo?
                    (and (or (eq? kind 'f32vector) (eq? kind 'f64vector))
                         'flonum))
                   (elements
                    (map (lambda (opnd) (targ-opnd* opnd flo?)) opnds)))
              (targ-emit
                (list begin-allocator-name (targ-c-unsigned-long n)))
              (for-each-index (lambda (elem i)
                                (targ-emit
                                  (list add-element i elem)))
                              elements)
              (targ-emit
                (list end-allocator-name n))
              (list getter-operation n))))))))

(define (targ-apply-small-alloc-u vect-kind name)
  (targ-apply-small-alloc #f vect-kind name))

(define (targ-apply-small-alloc proc-safe? vect-kind name)
  (targ-setup-inlinable-proc
   (lambda (env)
     (or proc-safe?
         (not (safe? env))))
    #f ;; side-effects?
    #f ;; flo-result?
    (lambda (opnds sn)
      (targ-heap-reserve-and-check
       (targ-s8vector-space (targ-max-small-allocation 's8vector))
       #f
       (targ-sn-opnds opnds sn))
      (targ-emit (cons (string-append name (number->string (length opnds)))
                       (map targ-opnd opnds)))
      '("GET_SMALL_ALLOC"))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-apply-force)
  (lambda (prim)
    (proc-obj-inlinable?-set! prim (lambda (env) #t))
    (proc-obj-inline-set!
      prim
      (lambda (opnds loc sn)
        (let ((lbl (targ-new-lbl))
              (opnd (car opnds))
              (sn* (targ-sn-loc loc sn)))

          (targ-update-fr targ-proc-entry-frame)
          (targ-emit (targ-adjust-stack sn*))
          (targ-emit (list "FORCE1"
                           (targ-ref-lbl-val lbl)
                           (targ-opnd opnd)))
;;          (targ-repr-exit-block! lbl)
;;          (targ-repr-end-block!)
          (targ-gen-label-return* lbl 'return-internal)
          (targ-emit (list "FORCE2"))
          (if loc
            (targ-emit (targ-loc loc (list "FORCE3")))))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-apply-first-argument)
  (targ-setup-inlinable-proc*
    #t ;; proc-safe?
    (lambda (opnds sn)
      (targ-opnd (car opnds)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-apply-check-heap-limit)
  (lambda (prim)
    (proc-obj-inlinable?-set! prim (lambda (env) #t))
    (proc-obj-inline-set!
      prim
      (lambda (opnds loc sn)
        (if (> targ-proc-heap-reserved 0)
            (targ-update-fr-and-check-heap 0 sn))
        (if loc
            (targ-emit
             (targ-loc loc (targ-opnd (make-obj false-object)))))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-apply-cpu-cycle-count start?)
  (lambda (prim)
    (proc-obj-inlinable?-set! prim (lambda (env) #t))
    (proc-obj-inline-set!
      prim
      (lambda (opnds loc sn)
        (targ-emit (list (if start?
                             "CPUCYCLECOUNTSTART"
                             "CPUCYCLECOUNTEND")))
        (if loc
            (targ-emit
             (targ-loc loc '("GET_CPUCYCLECOUNT"))))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-apply-flscalbn flo?)
  (targ-apply-alloc
   (lambda (n) 0) ; targ-apply-alloc accounts for space for flonum result
   #f ;; proc-safe?
   #f ;; side-effects?
   #t ;; flo-result?
   (lambda (opnds sn)
     (let ((opnd1 (car opnds))
           (opnd2 (cadr opnds)))
       (list "F64SCALBN" (targ-opnd* opnd1 flo?) (targ-opnd opnd2))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-apply-flilogb flo?)
  (targ-setup-inlinable-proc
   #f ;; proc-safe?
   #f ;; side-effects?
   #f ;; flo-result?
   (lambda (opnds sn)
     (let ((opnd1 (car opnds)))
       (list "F64ILOGB" (targ-opnd* opnd1 flo?))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-ifjump-simp-s flo? name)
  (targ-ifjump-simp #t flo? name))

(define (targ-ifjump-simp-u flo? name)
  (targ-ifjump-simp #f flo? name))

(define (targ-ifjump-simp-se-u flo? name)
  (targ-setup-test-proc-with-se
    #f
    flo?
    #f ;; not optimizable in apply-ifjump
    'expr
    (targ-ifjump-simp-generator flo? name)))

(define (targ-ifjump-simp proc-safe? flo? name)
  (targ-setup-test-proc*
    proc-safe?
    flo?
    #f ;; not optimizable in apply-ifjump
    (targ-ifjump-simp-generator flo? name)))

(define (targ-ifjump-fold-s flo? name)
  (targ-ifjump-fold #t flo? name))

(define (targ-ifjump-fold-u flo? name)
  (targ-ifjump-fold #f flo? name))

(define (targ-ifjump-fold proc-safe? flo? name)
  (targ-setup-test-proc*
    proc-safe?
    flo?
    #f ;; not optimizable in apply-ifjump
    (targ-ifjump-fold-generator flo? name)))

(define (targ-ifjump-apply-s name)
  (targ-ifjump-apply #t name))

(define (targ-ifjump-apply-u name)
  (targ-ifjump-apply #f name))

(define (targ-ifjump-apply proc-safe? name)
  (targ-setup-inlinable-proc*
    proc-safe?
    (targ-apply-simp-generator #f #f name)))

(define (targ-apply-simp-s flo? side-effects? ssb-space name)
  (targ-apply-simp #t flo? side-effects? ssb-space name))

(define (targ-apply-simp-u flo? side-effects? ssb-space name)
  (targ-apply-simp #f flo? side-effects? ssb-space name))

(define (targ-apply-simp proc-safe? flo? side-effects? ssb-space name); prim. with non-flonum result
  (targ-setup-inlinable-proc
    proc-safe?
    side-effects?
    #f ;; flo-result?
    (targ-apply-simp-generator flo? ssb-space name)))

(define (targ-apply-fold-s flo? name0 name1 name2 . maybe-name2constyx)
  (let* ((name2consty
          (if (pair? maybe-name2constyx)
              (car maybe-name2constyx)
              name2))
         (name2constx
          (if (and (pair? maybe-name2constyx) (pair? (cdr maybe-name2constyx)))
              (cadr maybe-name2constyx)
              name2))
         (fixnum32?
          (and (pair? maybe-name2constyx)
               (pair? (cdr maybe-name2constyx))
               (pair? (cddr maybe-name2constyx))
               (caddr maybe-name2constyx))))
    (targ-apply-fold #t flo? name0 name1 name2 name2consty name2constx fixnum32?)))

