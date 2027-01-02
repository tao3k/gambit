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
                     (let ((wvar (targ-stk-cache-enter slot #f)))
                       (targ-emit (list "SET_W" wvar (list "STK" off)))
                       wvar)
                     (list "STK" off))))))

        ((glo? opnd)
         (let* ((name (glo-name opnd))
                (cached (targ-glo-cache-probe name)))
           (targ-use-glo name #f)
           (targ-glo-cache-consume-read! name)
           (if cached
               cached
               (let ((gcode (targ-c-id-glo2 (symbol->string name))))
                 (if (targ-glo-cache-eligible? name)
                     (let ((wvar (targ-glo-cache-enter name)))
                       (targ-emit (list "SET_W" wvar gcode))
                       wvar)
                     gcode)))))

        ((clo? opnd)
         (let ((cached (targ-clo-cache-probe opnd))
               (base (clo-base opnd)))
           (targ-clo-cache-consume-read! opnd)
           (if cached
               (begin
                 (if (stk? base)
                     (targ-stk-cache-consume-read! (stk-num base)))
                 cached)
               (let ((ccode (list "CLO"
                                  (targ-opnd base)
                                  (clo-index opnd))))
                 (if (targ-clo-cache-eligible? opnd)
                     (let ((wvar (targ-clo-cache-enter opnd)))
                       (targ-emit (list "SET_W" wvar ccode))
                       wvar)
                     ccode)))))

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
         (targ-clo-cache-invalidate-base! loc)
         (targ-opnd loc))

        ((stk? loc)
         (if targ-fp-cache-enabled?
           (targ-fp-cache-invalidate loc))
         (targ-stk-cache-consume-write! (stk-num loc))
         (targ-stk-cache-invalidate loc)
         (targ-clo-cache-invalidate-base! loc)
         (targ-rd-fp)
         (list "STK" (- (stk-num loc) targ-proc-fp)))

        ((glo? loc)
         (let ((name (glo-name loc)))
           (targ-glo-cache-invalidate name)
           (targ-use-glo name #t)
           (targ-c-id-glo2 (symbol->string name))))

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
           (targ-clo-cache-invalidate-base! loc)
           (list 'set-r n val)))

        ((stk? loc)
         (let ((slot (stk-num loc)))
           (targ-stk-cache-consume-write! slot)
           (targ-clo-cache-invalidate-base! loc)
           (let ((existing (targ-stk-cache-probe-entry slot)))
             (cond (existing
                    (vector-set! existing 2 #t)
                    (list "SET_W" (vector-ref existing 1) val))
                   ((targ-stk-cache-write-eligible? slot)
                    (let ((wvar (targ-stk-cache-enter slot #t)))
                      (list "SET_W" wvar val)))
                   (else
                    (targ-stk-cache-invalidate loc)
                    (targ-rd-fp)
                    (list "SET_STK" (- slot targ-proc-fp) val))))))

        ((glo? loc)
         (let* ((name (glo-name loc))
                (idx (targ-use-glo name #t))
                (gid (targ-c-id-glo (symbol->string name))))
           (if (targ-glo-cache-eligible? name)
               (let ((wvar (or (targ-glo-cache-probe name)
                               (targ-glo-cache-enter name))))
                 (list 'seq
                       (list "SET_W" wvar val)
                       (list "SET_GLO" idx gid wvar)))
               (begin
                 (targ-glo-cache-invalidate name)
                 (list "SET_GLO" idx gid val)))))

        ((clo? loc)
         (targ-clo-cache-clear!)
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
      (if (stk? loc)
        (targ-stk-cache-consume-write! (stk-num loc)))
      (targ-fp-cache-invalidate loc)
      (targ-stk-cache-invalidate loc)
      (targ-clo-cache-invalidate-base! loc)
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

;; Extended non-GC region dual-home clean-copy + dirty-bit deferred writeback
;; cache for GVM stack slots, non-mutated global cells, and immutable closure
;; environment slots across straight-line superblocks.

(define targ-stk-cache-enabled? #f)
(set! targ-stk-cache-enabled? #t)

(define (targ-stk-cache-disable!)
  (targ-stk-cache-flush-all!)
  (set! targ-stk-cache-active? #f)
  (set! targ-stk-cache #f)
  (set! targ-glo-cache #f)
  (set! targ-clo-cache #f))

(define (targ-stk-cache-init!)
  (targ-stk-cache-flush-all!)
  (set! targ-stk-cache-active? #t)
  (set! targ-stk-cache (cons 0 '()))
  (set! targ-glo-cache '())
  (set! targ-clo-cache '()))

(define (targ-stk-cache-alloc-var!)
  (let* ((idx (car targ-stk-cache))
         (next-idx (+ idx 1))
         (wvar (targ-stk-cache-var idx)))
    (set-car! targ-stk-cache next-idx)
    (if (> next-idx targ-proc-max-stk-cache-vars)
      (begin
        (set! targ-proc-max-stk-cache-vars next-idx)
        (if (> next-idx targ-module-max-stk-cache-vars)
          (set! targ-module-max-stk-cache-vars next-idx))))
    wvar))

(define (targ-stk-cache-consume-read! slot)
  (if targ-bb-stk-uses
    (let ((rem (stretchable-vector-ref targ-bb-stk-uses slot)))
      (if (> rem 0)
        (stretchable-vector-set! targ-bb-stk-uses slot (- rem 1))))))

(define (targ-stk-cache-consume-write! slot)
  (if targ-bb-stk-writes
    (let ((rem (stretchable-vector-ref targ-bb-stk-writes slot)))
      (if (> rem 0)
        (stretchable-vector-set! targ-bb-stk-writes slot (- rem 1))))))

(define (targ-stk-cache-eligible? slot)
  (and targ-stk-cache-enabled?
       targ-stk-cache-active?
       targ-stk-cache
       targ-bb-stk-uses
       (>= (stretchable-vector-ref targ-bb-stk-uses slot) 1)))

(define (targ-stk-cache-write-eligible? slot)
  (and targ-stk-cache-enabled?
       targ-stk-cache-active?
       targ-stk-cache
       targ-bb-stk-uses
       targ-bb-stk-writes
       (or (>= (stretchable-vector-ref targ-bb-stk-uses slot) 1)
           (>= (stretchable-vector-ref targ-bb-stk-writes slot) 1)
           (and targ-bb-exit-frame
                (not (targ-frame-slot-needed? slot targ-bb-exit-frame))))))

(define (targ-stk-cache-var idx)
  (list (string-append "w" (number->string idx))))

(define (targ-stk-cache-probe-entry slot)
  (and targ-stk-cache-enabled?
       targ-stk-cache-active?
       targ-stk-cache
       (let loop ((lst (cdr targ-stk-cache)))
         (if (pair? lst)
             (let ((entry (car lst)))
               (if (= (vector-ref entry 0) slot)
                   entry
                   (loop (cdr lst))))
             #f))))

(define (targ-stk-cache-probe slot)
  (let ((entry (targ-stk-cache-probe-entry slot)))
    (and entry (vector-ref entry 1))))

(define (targ-stk-cache-enter slot dirty?)
  (let* ((wvar (targ-stk-cache-alloc-var!))
         (entry (vector slot wvar dirty?)))
    (set-cdr! targ-stk-cache (cons entry (cdr targ-stk-cache)))
    wvar))

(define (targ-stk-cache-flush-live! frame)
  (if (and targ-stk-cache (pair? (cdr targ-stk-cache)))
      (for-each
       (lambda (entry)
         (if (vector-ref entry 2)
             (let ((slot (vector-ref entry 0))
                   (wvar (vector-ref entry 1)))
               (if (or (and targ-bb-stk-uses
                            (> (stretchable-vector-ref targ-bb-stk-uses slot) 0))
                       (targ-frame-slot-needed? slot frame)
                       (and targ-proc-entry-frame
                            (targ-frame-slot-needed? slot targ-proc-entry-frame))
                       (and targ-proc-exit-frame
                            (targ-frame-slot-needed? slot targ-proc-exit-frame)))
                   (begin
                     (targ-rd-fp)
                     (targ-emit (list "SET_STK" (- slot targ-proc-fp) wvar))))
               (vector-set! entry 2 #f))))
       (reverse (cdr targ-stk-cache)))))

(define (targ-stk-cache-flush-all!)
  (if (and targ-stk-cache (pair? (cdr targ-stk-cache)))
      (for-each
       (lambda (entry)
         (if (vector-ref entry 2)
             (let ((slot (vector-ref entry 0))
                   (wvar (vector-ref entry 1)))
               (targ-rd-fp)
               (targ-emit (list "SET_STK" (- slot targ-proc-fp) wvar))
               (vector-set! entry 2 #f))))
       (reverse (cdr targ-stk-cache)))))

(define (targ-stk-cache-invalidate opnd)
  (if (and targ-stk-cache (stk? opnd))
    (let ((slot (stk-num opnd)))
      (let loop ((lst (cdr targ-stk-cache)) (acc '()))
        (if (pair? lst)
          (if (= (vector-ref (car lst) 0) slot)
            (set-cdr! targ-stk-cache (append (reverse acc) (cdr lst)))
            (loop (cdr lst) (cons (car lst) acc))))))))

(define (targ-glo-cache-consume-read! name)
  (if targ-bb-glo-uses
      (let ((rem (table-ref targ-bb-glo-uses name 0)))
        (if (> rem 0)
            (table-set! targ-bb-glo-uses name (- rem 1))))))

(define (targ-glo-cache-eligible? name)
  (and targ-stk-cache-enabled?
       targ-stk-cache-active?
       targ-stk-cache
       targ-bb-glo-uses
       (>= (table-ref targ-bb-glo-uses name 0) 1)))

(define (targ-glo-cache-probe name)
  (and targ-stk-cache-enabled?
       targ-stk-cache-active?
       targ-glo-cache
       (let ((entry (assq name targ-glo-cache)))
         (and entry (cdr entry)))))

(define (targ-glo-cache-enter name)
  (let ((wvar (targ-stk-cache-alloc-var!)))
    (set! targ-glo-cache (cons (cons name wvar) targ-glo-cache))
    wvar))

(define (targ-glo-cache-invalidate name)
  (if targ-glo-cache
      (let loop ((lst targ-glo-cache) (acc '()))
        (if (pair? lst)
            (if (eq? (caar lst) name)
                (set! targ-glo-cache (append (reverse acc) (cdr lst)))
                (loop (cdr lst) (cons (car lst) acc)))))))

(define (targ-glo-cache-clear!)
  (if targ-glo-cache
      (set! targ-glo-cache '())))

(define (targ-clo-cache-consume-read! opnd)
  (if targ-bb-clo-uses
      (let ((rem (table-ref targ-bb-clo-uses opnd 0)))
        (if (> rem 0)
            (table-set! targ-bb-clo-uses opnd (- rem 1))))))

(define (targ-clo-cache-eligible? opnd)
  (and targ-stk-cache-enabled?
       targ-stk-cache-active?
       targ-stk-cache
       targ-bb-clo-uses
       (>= (table-ref targ-bb-clo-uses opnd 0) 1)))

(define (targ-clo-cache-probe opnd)
  (and targ-stk-cache-enabled?
       targ-stk-cache-active?
       targ-clo-cache
       (let ((entry (assv opnd targ-clo-cache)))
         (and entry (cdr entry)))))

(define (targ-clo-cache-enter opnd)
  (let ((wvar (targ-stk-cache-alloc-var!)))
    (set! targ-clo-cache (cons (cons opnd wvar) targ-clo-cache))
    wvar))

(define (targ-clo-cache-invalidate-base! loc)
  (if targ-clo-cache
      (let loop ((lst targ-clo-cache) (acc '()))
        (if (pair? lst)
            (let ((entry (car lst)))
              (if (eqv? (clo-base (car entry)) loc)
                  (loop (cdr lst) acc)
                  (loop (cdr lst) (cons entry acc))))
            (set! targ-clo-cache (reverse acc))))))

(define (targ-clo-cache-clear!)
  (if targ-clo-cache
      (set! targ-clo-cache '())))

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

