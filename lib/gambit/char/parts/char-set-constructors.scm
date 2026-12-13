
;;;----------------------------------------------------------------------------

;;; Iterating over character sets

(define-macro (macro-end-of-char-set)
  -1)

(define-macro (macro-end-of-char-set? cursor)
  `(##eqv? -1 ,cursor))

(define-prim&proc (char-set-cursor (char-set char-set))
  (let* ((boundaries (macro-char-set-boundaries char-set))
         (i (fx- (macro-boundaries-length boundaries) 1)))
    (if (fxodd? (fxxor i (macro-char-set-hi-lo-complement char-set)))
        ;; last boundary is the start of an "out" section
        (if (fx< i 0)
            (macro-end-of-char-set) ;; no elements
            (primitive
             (char-set-cursor-range
              (if (fx<= i 0) 0 (macro-boundaries-ref boundaries (fx- i 1)))
              (macro-boundaries-ref boundaries i))))
        ;; last boundary is the start of an "in" section which goes up
        ;; to (##max-char-code)
        (primitive
         (char-set-cursor-range
          (if (fx< i 0) 0 (macro-boundaries-ref boundaries i))
          (fx+ 1 (##max-char-code)))))))

(define-primitive (char-set-cursor-range lo hi)

  (define (range lo hi)
    (let ((run-length (fxmin 256 (fx- hi lo))))
      (fx+ (fxarithmetic-shift-left (fx- run-length 1) 21)
           (fx- hi run-length))))

  (if (fx> hi #xe000) ;; remove surrogates area from range
      (range (fxmax lo #xe000) hi)
      (range lo (fxmin hi #xd800))))

(define-macro (macro-char-set-ref char-set cursor)
  `(##let ((char-set ,char-set)
           (cursor ,cursor))
     (##integer->char
      (##fx+ (##fxarithmetic-shift-right cursor 21)
             (##fxand cursor #x1fffff)))))

(define-prim&proc (char-set-ref (char-set char-set) (cursor fixnum))
  (macro-char-set-ref char-set cursor))

(define-macro (macro-char-set-cursor-next char-set cursor)
  `(##let ((char-set ,char-set)
           (cursor ,cursor))
     (##if (##fx>= cursor #x200000) ;; range not yet empty
           (##fx- cursor #x200000)
           (##char-set-cursor-next-nonneg char-set cursor))))

(define-prim&proc (char-set-cursor-next (char-set char-set) (cursor fixnum))
  (macro-char-set-cursor-next char-set cursor))

(define-primitive (char-set-cursor-next-nonneg char-set code)
  (if (fx<= code 0) ;; also true when code is end-of-char-set
      (macro-end-of-char-set)
      (let* ((boundaries
              (macro-char-set-boundaries char-set))
             (i
              (fx-
               (primitive
                (char-set-boundaries-lookup boundaries (fx- code 1)))
               1)))
        (if (fxodd? (fxxor i (macro-char-set-hi-lo-complement char-set)))
            (if (fx< i 0)
                (macro-end-of-char-set) ;; cursor reached end
                (primitive
                 (char-set-cursor-range
                  (if (fx<= i 0) 0 (macro-boundaries-ref boundaries (fx- i 1)))
                  (macro-boundaries-ref boundaries i))))
            (primitive
             (char-set-cursor-range
              (if (fx< i 0) 0 (macro-boundaries-ref boundaries i))
              code))))))

(define-prim&proc (end-of-char-set? (cursor fixnum))
  (macro-end-of-char-set? cursor))

(define-prim&proc (char-set-fold
                   (kons procedure)
                   (knil object)
                   (char-set char-set))
  (let loop ((cursor (primitive (char-set-cursor char-set))) (result knil))
    (if (macro-end-of-char-set? cursor)
        result
        (loop (macro-char-set-cursor-next char-set cursor)
              (kons (macro-char-set-ref char-set cursor) result)))))

(define-prim&proc (char-set-unfold
                   (p procedure)
                   (f procedure)
                   (g procedure)
                   (seed object)
                   (base-cs char-set ##char-set:empty))
  (let loop ((seed seed) (code-list '()))
    (let ((done? (p seed)))
      (macro-force-vars (done?)
        (if done?
            (primitive
             (char-set-union2-possibly-no-alloc
              base-cs
              (primitive (code-list->char-set code-list))))
            (let err ((char (f seed)))
              (macro-force-vars (char)
                (if (char? char)
                    (loop (g seed)
                          (cons (char->integer char) code-list))
                    (err (primitive
                          (fail-check-char 0 f seed)))))))))))

(define-prim&proc (char-set-unfold!
                   (p procedure)
                   (f procedure)
                   (g procedure)
                   (seed object)
                   (base-cs (and char-set mutable)))
  (primitive (char-set-unfold p f g seed base-cs)))

(define-prim&proc (char-set-for-each
                   (proc procedure)
                   (char-set char-set))
  (let loop ((cursor (primitive (char-set-cursor char-set))))
    (if (macro-end-of-char-set? cursor)
        (void)
        (begin
          (proc (macro-char-set-ref char-set cursor))
          (loop (macro-char-set-cursor-next char-set cursor))))))

(define-prim&proc (char-set-map
                   (proc procedure)
                   (char-set char-set))
  (let loop ((cursor (primitive (char-set-cursor char-set))) (code-list '()))
    (if (macro-end-of-char-set? cursor)
        (primitive (code-list->char-set code-list))
        (let ((char1 (macro-char-set-ref char-set cursor)))
          (let err ((char2 (proc char1)))
            (macro-force-vars (char2)
              (if (char? char2)
                  (loop (macro-char-set-cursor-next char-set cursor)
                        (cons (char->integer char2) code-list))
                  (err (primitive
                        (fail-check-char 0 proc char1))))))))))

;;;----------------------------------------------------------------------------

;;; Creating character sets

(define-prim&proc (char-set-copy (char-set char-set))
  (macro-make-char-set
   (macro-boundaries-copy (macro-char-set-boundaries char-set))
   ;; only keep complement bit so that future mutations don't need to mask it
   (fxand 1 (macro-char-set-hi-lo-complement char-set))))

(define-prim&proc (char-set (char char) ...)
  (let ((code-list (primitive (char-list->code-list char))))
    (if (fixnum? code-list)
        (macro-fail-check-char code-list ((%procedure%) . char))
        (primitive (code-list->char-set code-list)))))

(define-primitive (char->char-set (char char))
  (let ((code (char->integer char)))
    (if (fx<= code 0)
        (macro-make-char-set (macro-boundaries 1) 1)
        (if (fx>= code (##max-char-code))
            (macro-make-char-set (macro-boundaries code) 0)
            (macro-make-char-set (macro-boundaries code (fx+ 1 code)) 0)))))

(define-prim&proc (list->char-set
                   (char-list proper-list)
                   (base-cs char-set ##char-set:empty))
  (let ((code-list (primitive (char-list->code-list char-list))))
    (if (fixnum? code-list)
        (if (fx= 0 code-list)
            (macro-fail-check-proper-list
             '(1 . char-list)
             ((%procedure%) char-list base-cs))
            (macro-fail-check-char-list
             '(1 . char-list)
             ((%procedure%) char-list base-cs)))
        (primitive
         (char-set-union2-possibly-no-alloc
          base-cs
          (primitive (code-list->char-set code-list)))))))

(define-prim&proc (list->char-set!
                   (char-list proper-list)
                   (base-cs (and char-set mutable)))
  (let ((code-list (primitive (char-list->code-list char-list))))
    (if (fixnum? code-list)
        (if (fx= 0 code-list)
            (macro-fail-check-proper-list
             '(1 . char-list)
             ((%procedure%) char-list base-cs))
            (macro-fail-check-char-list
             '(1 . char-list)
             ((%procedure%) char-list base-cs)))
        (primitive
         (char-set-union2-possibly-no-alloc
          base-cs
          (primitive (code-list->char-set code-list)))))))
