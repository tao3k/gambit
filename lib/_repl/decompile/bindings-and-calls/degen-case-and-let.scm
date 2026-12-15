
(define-prim ##degen-case-send
  (mk-degen ()
    (let ((val1 (##decomp (^ 0)))
          (val2 (##decomp (^ 1))))
      (##cons (##list (or (^ 2) 'else)
                      '=>
                      val1)
              val2))))

(define-prim ##degen-let
  (mk-degen ()
    (let ((n (macro-code-length $code)))
      (let loop ((i (##fx- n 2)) (vals '()))
        (if (##fx< 0 i)
            (loop (##fx- i 1)
                  (##cons (##decomp (macro-code-ref $code i)) vals))
            (let ((body
                   (##decomp (^ 0)))
                  (bindings
                   (##make-bindings
                    (##cte-frame-vars (macro-code-cte (^ 0)))
                    vals))
                  (form
                   (case (macro-code-ref $code (##fx- (macro-code-length $code) 1))
                     ((#f) 'let)
                     ((#t) 'letrec)
                     (else 'letrec*))))
              (##cons form
                      (##cons bindings
                              (##unbegin body)))))))))

(define-prim ##degen-let-values
  (mk-degen ()
    (let* ((n
            (macro-code-length $code))
           (body
            (##decomp (^ 0)))
           (bindings
            (##make-bindings-values
             (##cte-frame-vars (macro-code-cte (^ 0)))
             (macro-code-ref $code (##fx- n 2))
             $code))
           (form
            (case (macro-code-ref $code (##fx- (macro-code-length $code) 1))
              ((#f) 'let-values)
              ((#t) 'letrec-values)
              (else 'letrec*-values))))
      (##cons form
              (##cons bindings
                      (##unbegin body))))))

(define-prim (##make-bindings-values vars patterns $code)
  (let ((vars-vect (##list->vector vars))) ;;TODO: do conversion to vectors elsewhere
    (let loop1 ((i (##fx- (##vector-length patterns) 1))
                (j (##fx- (##vector-length vars-vect) 1))
                (bindings '()))

      (define (build j n lst)
        (if (##fx< 0 n)
            (build (##fx- j 1)
                   (##fx- n 1)
                   (##cons (##vector-ref vars-vect j) lst))
            (loop1 (##fx- i 1)
                   j
                   (##cons (##list lst
                                   (##decomp (macro-code-ref $code i)))
                           bindings))))

      (if (##fx<= i 0)
          bindings
          (let ((pattern (##vector-ref patterns i)))
            (if (##fx< pattern 0)
                (build (##fx- j 1)
                       (##fx- -1 pattern)
                       (##vector-ref vars-vect j))
                (build j
                       pattern
                       '())))))))

