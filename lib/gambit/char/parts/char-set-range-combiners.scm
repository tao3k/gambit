
(define-primitive (char-list->code-list char-list)
  (let loop ((lst char-list) (codes '()))
    (macro-force-vars (lst)
      (if (pair? lst)
          (let ((char (car lst)))
            (macro-force-vars (char)
              (if (char? char)
                  (loop (cdr lst) (cons (char->integer char) codes))
                  (fx+ 1 (length codes))))) ;; "char expected" error
          (if (null? lst)
              codes
              0))))) ;; "improper list" error

(define-primitive (code-list->boundaries-list! code-list)
  (let loop ((lst (list-sort! fx>= code-list)) (prev -1) (boundaries-list '()))
    (if (pair? lst)
        (let ((code (car lst)))
          (loop (cdr lst)
                code
                (if (fx= code prev) ;; ignore duplicates
                    boundaries-list
                    (primitive (boundaries-list-add! boundaries-list code)))))
        boundaries-list)))

(define-primitive (boundaries-list-add! boundaries-list code)
  (if (pair? boundaries-list)
      (if (fx= (car boundaries-list)
               (let ((code+1 (fx+ 1 code)))
                 (if (macro-unicode-surrogate? code+1)
                     #xe000
                     code+1)))
          (begin
            ;; merge with current boundary
            (set-car! boundaries-list code)
            boundaries-list)
          (cons code
                (cons (fx+ 1 code)
                      boundaries-list)))
      (cons code
            (if (fx>= code (##max-char-code)) ;; don't add code+1 if redundant
                '()
                (cons (fx+ 1 code)
                      '())))))

(define-primitive (code-list->char-set code-list)
  (primitive
   (boundaries-list->char-set
    (primitive
     (code-list->boundaries-list! code-list))
    0)))

(define-primitive (boundaries-list->char-set boundaries-list complement)
  (if (and (pair? boundaries-list) (fx= 0 (car boundaries-list)))
      (macro-make-char-set
       (macro-list->boundaries (cdr boundaries-list))
       (fxxor 1 complement))
      (macro-make-char-set
       (macro-list->boundaries boundaries-list)
       complement)))

(define-prim&proc (string->char-set
                   (string string)
                   (base-cs char-set ##char-set:empty))
  (primitive (list->char-set (string->list string) base-cs)))

(define-prim&proc (string->char-set!
                   (string string)
                   (base-cs (and char-set mutable)))
  (primitive (list->char-set! (string->list string) base-cs)))

(define-prim&proc (char-set-filter
                   (pred procedure)
                   (char-set char-set)
                   (base-cs char-set ##char-set:empty))
  (let loop ((cursor (primitive (char-set-cursor char-set))) (code-list '()))
    (if (macro-end-of-char-set? cursor)
        (primitive
         (char-set-union2-possibly-no-alloc
          base-cs
          (primitive (code-list->char-set code-list))))
        (let ((char (macro-char-set-ref char-set cursor)))
          (let ((keep (pred char)))
            (macro-force-vars (keep)
              (loop (macro-char-set-cursor-next char-set cursor)
                    (if keep
                        (cons (char->integer char) code-list)
                        code-list))))))))

(define-prim&proc (char-set-filter!
                   (pred procedure)
                   (char-set char-set)
                   (base-cs (and char-set mutable)))
  (primitive (char-set-filter pred char-set base-cs)))

(define-prim&proc (ucs-range->char-set
                   (lower   fixnum)
                   (upper   fixnum)
                   (error?  object #f)
                   (base-cs char-set ##char-set:empty))

  (define (combine cs)
    (primitive
     (char-set-union2-possibly-no-alloc
      base-cs
      cs)))

  (let* ((lo
          (fxmax lower (if (fx< lower #xd800) 0 #xe000)))
         (hi
          (fxmax upper (if (fx< upper #xd800) 0 #xe000))))
    (if (fx>= lo hi)
        (combine ##char-set:empty)
        (if (and error? (fx> hi (fx+ 1 (##max-char-code))))
            (error "character range exceeds implementation limit")
            (if (fx> hi (##max-char-code)) ;; hi boundary not needed?
                (if (fx= lo 0) ;; lo boundary not needed?
                    (combine ##char-set:full)
                    (combine (macro-make-char-set (macro-boundaries lo) 0)))
                (if (fx= lo 0) ;; lo boundary not needed?
                    (combine (macro-make-char-set (macro-boundaries hi) 1))
                    (combine (macro-make-char-set (macro-boundaries lo hi) 0))))))))

(define-prim&proc (ucs-range->char-set!
                   (lower   fixnum)
                   (upper   fixnum)
                   (error?  object)
                   (base-cs (and char-set mutable)))
  (primitive (ucs-range->char-set lower upper error? base-cs)))

(define-prim&proc (->char-set (x object))
  (cond ((string? x)
         (primitive (string->char-set x)))
        ((char? x)
         (primitive (char->char-set x)))
        ((macro-char-set? x)
         x)
        (else
         (error "STRING, CHARACTER, or CHAR-SET expected" x))))

;;;----------------------------------------------------------------------------

;;; Querying character sets

(define-prim&proc (char-set-size (char-set char-set))
  (let ((boundaries (macro-char-set-boundaries char-set)))

    ;; Here are a few examples of the in-out boundaries and how they are added:
    ;;
    ;;      index:    0  1  2  3
    ;; boundaries:    a  b  c  d
    ;;                *--o  *--o    length = 4
    ;;             0--o  *--o       length = 3
    ;;                *--o          length = 2
    ;;             0--o             length = 1
    ;;                              length = 0

    (let loop ((i (fx- (macro-boundaries-length boundaries) 1)) (n 0))
      (if (fx<= i 0)
          (let* ((n
                  (if (fx= i 0)
                      (fx+ n (macro-boundaries-ref boundaries i)) ;; add last
                      n))
                 (n
                  (if (fxodd?
                       (fxxor i (macro-char-set-hi-lo-complement char-set)))
                      n
                      (fx- (fx+ 1 (##max-char-code)) n)))) ;; complement set
            (if (primitive (char-set-contains?-code char-set #xd800))
                (fx- n 2048) ;; remove surrogates area
                n))
          (loop (fx- i 2)
                (fx+ n
                     (fx- (macro-boundaries-ref boundaries i)
                          (macro-boundaries-ref boundaries (fx- i 1)))))))))

(define-prim&proc (char-set-count (pred procedure) (char-set char-set))
  (let loop ((cursor (primitive (char-set-cursor char-set))) (result 0))
    (if (macro-end-of-char-set? cursor)
        result
        (loop (macro-char-set-cursor-next char-set cursor)
              (if (pred (macro-char-set-ref char-set cursor))
                  (fx+ 1 result)
                  result)))))

(define-prim&proc (char-set->list (char-set char-set))
  (let loop ((cursor (primitive (char-set-cursor char-set))) (result '()))
    (if (macro-end-of-char-set? cursor)
        result
        (loop (macro-char-set-cursor-next char-set cursor)
              (cons (macro-char-set-ref char-set cursor) result)))))

(define-prim&proc (char-set->string (char-set char-set))
  (list->string (primitive (char-set->list char-set))))

