
(define-prim&proc (char-downcase (char char))
  (macro-char-downcase char))

(define-prim&proc (char-foldcase (char char))
  (macro-char-foldcase char))

(define-prim&proc (digit-value (char char))
  (macro-digit-value char))

;;;----------------------------------------------------------------------------

;;; Character set operations.

(macro-define-standard-char-sets)

(implement-type-char-set)

(define-fail-check-type char-set
  (macro-type-char-set))

(define-macro (macro-boundaries-length boundaries)
  `(u32vector-length ,boundaries))

(define-macro (macro-boundaries-ref boundaries i)
  `(u32vector-ref ,boundaries ,i))

(define-macro (macro-boundaries-set! boundaries i val)
  `(u32vector-set! ,boundaries ,i ,val))

(define-macro (macro-boundaries-empty)
  `'#u32())

(define-macro (macro-boundaries-copy boundaries)
  `(u32vector-copy ,boundaries))

(define-macro (macro-list->boundaries lst)
  `(list->u32vector ,lst))

(define-macro (macro-boundaries . boundaries)
  `(u32vector ,@boundaries))

;;;----------------------------------------------------------------------------

;;; General procedures

(define-prim&proc (char-set? (object object))
  (macro-char-set? object))

(define-primitive (char-set=2
                   (char-set1 char-set)
                   (char-set2 char-set))
  (cond ((not (macro-char-set? char-set1))
         '(1))
        ((not (macro-char-set? char-set2))
         '(2))
        (else
         (or (eq? char-set1 char-set2) ;; obvious quick check
             (and
              ;; check for same complement flag
              (fx= (fxand 1 (macro-char-set-hi-lo-complement char-set1))
                   (fxand 1 (macro-char-set-hi-lo-complement char-set2)))
              ;; check for same boundaries
              (let* ((boundaries1 (macro-char-set-boundaries char-set1))
                     (boundaries2 (macro-char-set-boundaries char-set2))
                     (len1 (macro-boundaries-length boundaries1))
                     (len2 (macro-boundaries-length boundaries2)))
                (and (fx= len1 len2)
                     (let loop ((i (fx- len1 1)))
                       (if (fx< i 0)
                           #t
                           (and (fx= (macro-boundaries-ref boundaries1 i)
                                     (macro-boundaries-ref boundaries2 i))
                                (loop (fx- i 1))))))))))))

(define-prim-nary-bool (##char-set= x y)
  #t
  #t
  (##char-set=2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (char-set= x y)
  #t
  (if (macro-char-set? x) #t '(1))
  (##char-set=2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-char-set))

(define-primitive (char-set<=2 char-set1 char-set2)

  (define (loop boundaries1 boundaries2 i1 lo1 hi1 i2 lo2 hi2)
    (cond ((fx> hi1 hi2)
           ;; hi1+1 is not in char-set2
           #f)
          ((fx> hi1 lo2)
           ;; lo1..hi1 intersects with lo2..hi2
           (if (fx>= lo1 lo2)
               ;; lo1..hi1 is nested in lo2..hi2
               (if (fx<= i1 0)
                   ;; all ranges of char-set1 have been checked
                   #t
                   ;; check the next range of char-set1
                   (let ((i1 (fx- i1 2)))
                     (loop boundaries1
                           boundaries2
                           i1
                           (if (fx< i1 0)
                               0
                               (macro-boundaries-ref boundaries1 i1))
                           (macro-boundaries-ref boundaries1 (fx+ i1 1))
                           i2
                           lo2
                           hi2)))
               ;; lo1-1 is not in char-set2
               #f))
          (else
           ;; lo1..hi1 is a range before lo2..hi2
           (if (fx<= i2 0)
               ;; all ranges of char-set2 have been checked (but not char-set1)
               #f
               ;; check the next range of char-set2
               (let ((i2 (fx- i2 2)))
                 (loop boundaries1
                       boundaries2
                       i1
                       lo1
                       hi1
                       i2
                       (if (fx< i2 0)
                           0
                           (macro-boundaries-ref boundaries2 i2))
                       (macro-boundaries-ref boundaries2 (fx+ i2 1))))))))

  (define (check-boundaries)
    (let ((boundaries1 (macro-char-set-boundaries char-set1)))

      (define (start1 i1 hi1)
        (let ((lo1 (if (fx< i1 0) 0 (macro-boundaries-ref boundaries1 i1)))
              (boundaries2 (macro-char-set-boundaries char-set2)))

          (define (start2 i2 hi2)
            (let ((lo2 (if (fx< i2 0) 0 (macro-boundaries-ref boundaries2 i2))))
              (loop boundaries1 boundaries2 i1 lo1 hi1 i2 lo2 hi2)))

          (let ((i2 (fx- (macro-boundaries-length boundaries2) 1)))
            (if (fxodd? (fxxor i2 (macro-char-set-hi-lo-complement char-set2)))
                ;; last boundary is the start of an "out" section
                (if (fx< i2 0)
                    #f ;; char-set2 is empty, so it is a subset of char-set1
                    (start2 (fx- i2 1) (macro-boundaries-ref boundaries2 i2)))
                ;; last boundary is the start of an "in" section which goes up
                ;; to (##max-char-code)
                (start2 i2 (fx+ 1 (##max-char-code)))))))

      (let ((i1 (fx- (macro-boundaries-length boundaries1) 1)))
        (if (fxodd? (fxxor i1 (macro-char-set-hi-lo-complement char-set1)))
            ;; last boundary is the start of an "out" section
            (if (fx< i1 0)
                #t ;; char-set1 is empty, so it is a subset of char-set2
                (start1 (fx- i1 1) (macro-boundaries-ref boundaries1 i1)))
            ;; last boundary is the start of an "in" section which goes up
            ;; to (##max-char-code)
            (start1 i1 (fx+ 1 (##max-char-code)))))))

  (cond ((not (macro-char-set? char-set1))
         '(1))
        ((not (macro-char-set? char-set2))
         '(2))
        (else
         (or (eq? char-set1 char-set2) ;; obvious quick check
             (check-boundaries)))))

(define-prim-nary-bool (##char-set<= x y)
  #t
  #t
  (##char-set<=2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (char-set<= x y)
  #t
  (if (macro-char-set? x) #t '(1))
  (##char-set<=2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-char-set))

(define-prim&proc (char-set-hash (char-set char-set) (bound nonnegative-exact-integer 0))
  (define char-set-salt 137193901)
  (let* ((boundaries (macro-char-set-boundaries char-set))
         (len (macro-boundaries-length boundaries)))
    (let loop ((h (macro-hash-combine
                   char-set-salt
                   (fxand 1 (macro-char-set-hi-lo-complement char-set))))
               (i (fx- len 1)))
      (if (fx< i 0)
          (if (and (fixnum? bound) (fx> bound 0))
              (fxremainder h bound)
              (fxand h (macro-max-fixnum32)))
          (loop (macro-hash-combine h (macro-boundaries-ref boundaries i))
                (fx- i 1))))))
