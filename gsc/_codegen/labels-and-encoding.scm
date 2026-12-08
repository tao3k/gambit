(define (codegen-context-label-struct-position cgc)
  (vector-ref cgc (+ (asm-code-block-size) 10)))

(define (codegen-context-label-struct-position-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 10) x))

;; Resource tracking

(define (codegen-context-registers-status cgc)
  (vector-ref cgc (+ (asm-code-block-size) 11)))

(define (codegen-context-registers-status-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 11) x))

(define (codegen-context-memory-allocated cgc)
  (vector-ref cgc (+ (asm-code-block-size) 12)))

(define (codegen-context-memory-allocated-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 12) x))

;; Label tables

(define (codegen-context-primitive-labels-table cgc)
  (vector-ref cgc (+ (asm-code-block-size) 13)))

(define (codegen-context-primitive-labels-table-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 13) x))

(define (codegen-context-proc-labels-table cgc)
  (vector-ref cgc (+ (asm-code-block-size) 14)))

(define (codegen-context-proc-labels-table-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 14) x))

(define (codegen-context-other-labels-table cgc)
  (vector-ref cgc (+ (asm-code-block-size) 15)))

(define (codegen-context-other-labels-table-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 15) x))

;; Utils

;; Utils - Fixups

(define (codegen-context-fixup-locs-add! cgc lbl width)
  (codegen-context-fixup-locs-set!
     cgc
     (cons (cons lbl width)
           (codegen-context-fixup-locs cgc))))

(define (codegen-context-fixup-locs->vector cgc)
  (let ((lst
         (c#sort-list
          (codegen-context-fixup-locs cgc)
          (lambda (x y)
            (fx< (asm-label-pos (car x)) (asm-label-pos (car y))))))
        (svect
         (c#make-stretchable-vector #f)))

    (define nb-fixup-encodings 2) ;; number of fixup encodings
    (define max-dist 127) ;; (- (quotient 256 nb-fixup-encodings) 1)

    (let loop1 ((i 0) (last-pos 0) (lst lst))
      (if (pair? lst)
          (let* ((x (car lst))
                 (next-pos (asm-label-pos (car x)))
                 (dist (fx- next-pos last-pos)))
            (let loop2 ((i i) (dist dist))
              (if (fx>= dist max-dist)
                  (let ((n (fxmin (fxquotient dist max-dist)
                                  (fx- nb-fixup-encodings 1))))
                    ;; distance too large, insert "skip noop"
                    (c#stretchable-vector-set! svect i n)
                    (loop2 (fx+ i 1)
                           (fx- dist (fx* n max-dist))))
                  (if (fx= (cdr x) 32)
                      (begin
                        ;; 32 bit = 4 byte fixup
                        (c#stretchable-vector-set!
                         svect
                         i
                         (fx+ 0 (fx* nb-fixup-encodings (fx+ dist 1))))
                        (loop1 (fx+ i 1)
                               (fx+ next-pos 4)
                               (cdr lst)))
                      (begin
                        ;; 64 bit = 8 byte fixup
                        (c#stretchable-vector-set!
                         svect
                         i
                         (fx+ 1 (fx* nb-fixup-encodings (fx+ dist 1))))
                        (loop1 (fx+ i 1)
                               (fx+ next-pos 8)
                               (cdr lst)))))))
          (c#stretchable-vector-set! svect i 0)))
    (list->u8vector (c#stretchable-vector->list svect))))

