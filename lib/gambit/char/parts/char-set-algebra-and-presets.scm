
(define-primitive (char-set-union2-possibly-no-alloc
                   (char-set1 char-set)
                   (char-set2 char-set))
  (cond ((eq? char-set1 ##char-set:empty)
         char-set2)
        ((eq? char-set2 ##char-set:empty)
         char-set1)
        (else
         (primitive
          (char-set-union2 char-set1 char-set2)))))

(define-primitive (char-set-union2
                   (char-set1 char-set)
                   (char-set2 char-set))
  (primitive
   (boundaries-list->char-set
    (primitive
     (char-set-merge-boundaries
      (macro-char-set-boundaries char-set1)
      (macro-char-set-boundaries char-set2)
      (macro-char-set-hi-lo-complement char-set1)
      (macro-char-set-hi-lo-complement char-set2)))
    0)))

(define-primitive (char-set-intersection2
                   (char-set1 char-set)
                   (char-set2 char-set))
  (primitive
   (boundaries-list->char-set
    (primitive
     (char-set-merge-boundaries
      (macro-char-set-boundaries char-set1)
      (macro-char-set-boundaries char-set2)
      (fxxor 1 (macro-char-set-hi-lo-complement char-set1))
      (fxxor 1 (macro-char-set-hi-lo-complement char-set2))))
    1)))

(define-primitive (char-set-difference2
                   (char-set1 char-set)
                   (char-set2 char-set))
  (primitive
   (boundaries-list->char-set
    (primitive
     (char-set-merge-boundaries
      (macro-char-set-boundaries char-set1)
      (macro-char-set-boundaries char-set2)
      (fxxor 1 (macro-char-set-hi-lo-complement char-set1))
      (macro-char-set-hi-lo-complement char-set2)))
    1)))

(define-primitive (char-set-xor2
                   (char-set1 char-set)
                   (char-set2 char-set))
  (primitive
   (char-set-union2
    (primitive (char-set-difference2 char-set1 char-set2))
    (primitive (char-set-difference2 char-set2 char-set1)))))

(define-prim-nary (##char-set-union x y)
  ##char-set:empty
  x
  (##char-set-union2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (char-set-union x y)
  ##char-set:empty
  x
  (##char-set-union2 x y)
  macro-force-vars
  macro-check-char-set)

(define-prim-nary (##char-set-intersection x y)
  ##char-set:full
  x
  (##char-set-intersection2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (char-set-intersection x y)
  ##char-set:full
  x
  (##char-set-intersection2 x y)
  macro-force-vars
  macro-check-char-set)

(define-prim-nary (##char-set-difference x y)
  ()
  x
  (##char-set-difference2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (char-set-difference x y)
  ()
  x
  (##char-set-difference2 x y)
  macro-force-vars
  macro-check-char-set)

(define-prim-nary (##char-set-xor x y)
  ##char-set:empty
  x
  (##char-set-xor2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (char-set-xor x y)
  ##char-set:empty
  x
  (##char-set-xor2 x y)
  macro-force-vars
  macro-check-char-set)

(define-prim&proc (char-set-diff+intersection
                   (char-set1 char-set)
                   (char-set2 char-set) ...)
  (let loop ((lst char-set2)
             (i 2)
             (diff char-set1)
             (intersection char-set1))
    (if (pair? lst)
        (let ((cs (car lst)))
          (macro-force-vars (cs)
            (macro-check-char-set cs i (char-set-diff+intersection char-set1 . char-set2)
              (loop (cdr lst)
                    (fx+ i 1)
                    (primitive (char-set-difference diff cs))
                    (primitive (char-set-intersection intersection cs))))))
        (values diff intersection))))

;; The following procedures are defined in terms of the purely functional
;; variants defined above. This could be improved for higher performance.

(define-prim&proc (char-set-union!
                   (cs1 (and char-set mutable))
                   (cs2 char-set) ...)
  (apply (primitive char-set-union) (cons cs1 cs2)))

(define-prim&proc (char-set-intersection!
                   (cs1 (and char-set mutable))
                   (cs2 char-set) ...)
  (apply (primitive char-set-intersection) (cons cs1 cs2)))

(define-prim&proc (char-set-difference!
                   (cs1 (and char-set mutable))
                   (cs2 char-set) ...)
  (apply (primitive char-set-difference) (cons cs1 cs2)))

(define-prim&proc (char-set-xor!
                   (cs1 (and char-set mutable))
                   (cs2 char-set) ...)
  (apply (primitive char-set-xor) (cons cs1 cs2)))

(define-prim&proc (char-set-diff+intersection!
                   (cs1 (and char-set mutable))
                   (cs2 char-set) ...)
  (apply (primitive char-set-diff+intersection) (cons cs1 cs2)))

;;;----------------------------------------------------------------------------

;;; Standard character sets

(define char-set:lower-case   ##char-set:lower-case)
(define char-set:upper-case   ##char-set:upper-case)
(define char-set:title-case   ##char-set:title-case)
(define char-set:letter       ##char-set:letter)
(define char-set:digit        ##char-set:digit)
(define char-set:letter+digit ##char-set:letter+digit)
(define char-set:graphic      ##char-set:graphic)
(define char-set:printing     ##char-set:printing)
(define char-set:whitespace   ##char-set:whitespace)
(define char-set:iso-control  ##char-set:iso-control)
(define char-set:punctuation  ##char-set:punctuation)
(define char-set:symbol       ##char-set:symbol)
(define char-set:hex-digit    ##char-set:hex-digit)
(define char-set:blank        ##char-set:blank)
(define char-set:ascii        ##char-set:ascii)
(define char-set:empty        ##char-set:empty)
(define char-set:full         ##char-set:full)

;;;============================================================================
