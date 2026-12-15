(implement-check-type-pair)
(implement-check-type-pair-list)
(implement-check-type-deeper-pair-tree)
(implement-check-type-list-list)
(implement-check-type-list)
(implement-check-type-longer-list)
(implement-check-type-proper-list)
(implement-check-type-proper-or-circular-list)

;;;----------------------------------------------------------------------------

(define-prim&proc (pair? (obj object)))

(define-prim&proc (cons (obj1 object)
                        (obj2 object)))

(##define-macro (define-prim&proc-c...r from-length to-length)

  (define (gen-name pattern)

    (define (ads pattern)
      (if (= pattern 1)
          ""
          (string-append (ads (quotient pattern 2))
                         (if (odd? pattern) "d" "a"))))

    (string->symbol (string-append "c" (ads pattern) "r")))

  (define (gen3 i j)
    (if (> i j)
        `()
        (let ((name (gen-name i)))

          (define (gen1 var pattern)
            (if (<= pattern 3)
                `(primitive (,(if (= pattern 3) `cdr `car) ,var))
                `(let ((x (primitive (,(if (odd? pattern) `cdr `car) ,var))))
                   ,(gen1 'x (quotient pattern 2)))))

          (define (gen2 var pattern)
            (let ((body
                   (if (<= pattern 3)
                       `(primitive (,(if (= pattern 3) `cdr `car) ,var))
                       `(let ((x (primitive (,(if (odd? pattern) `cdr `car) ,var))))
                          (macro-force-vars (x)
                            ,(gen2 'x (quotient pattern 2)))))))
              (if (eq? var 'pair) ;; avoid repeating initial pair check
                  body
                  `(macro-check-deeper-pair-tree-pair ,var '(1 . pair) ((%procedure%) pair)
                     ,body))))

          `((define-primitive (,name (pair pair))
              ,(gen1 'pair i))

            (define-procedure (,name (pair pair))
              (macro-force-vars (pair)
                ,(gen2 'pair i)))

            ,@(gen3 (+ i 1) j)))))

  `(begin ,@(gen3 (expt 2 from-length) (- (expt 2 (+ to-length 1)) 1))))

(define-prim&proc-c...r 1 4) ;; define car to cddddr

(define-primitive (set-car! (pair (and pair mutable))
                            (obj  object)))

(define-procedure (set-car! (pair (and pair mutable))
                            (obj  object))
  (primitive (set-car! pair obj))
  (void))

(define-primitive (set-cdr! (pair (and pair mutable))
                            (obj  object)))

(define-procedure (set-cdr! (pair (and pair mutable))
                            (obj  object))
  (primitive (set-cdr! pair obj))
  (void))

(define-prim&proc (null? (obj object)))

;; Floyd's tortoise and hare algorithm for cycle detection

;; https://en.wikipedia.org/wiki/Cycle_detection

;; These procedures may get into an infinite loop if another thread
;; mutates "lst" (if fast and slow each point to disconnected cycles).

(define-primitive (possibly-cyclic-tail lst)
  (let loop ((fast lst) (slow lst))
    (macro-force-vars (fast)
      (if (not (pair? fast))
          fast
          (let ((fast (cdr fast)))
            (macro-force-vars (fast slow)
              (cond ((eq? fast slow)
                     ;; Cycle detected. Return some pair in the cycle.
                     fast)
                    ((not (pair? slow))
                     ;; This case is possible if other threads mutate
                     ;; the list.
                     slow)
                    ((pair? fast)
                     (loop (cdr fast) (cdr slow)))
                    (else
                     fast))))))))

(define-prim&proc (proper-list? (x object))
  (null? (primitive (possibly-cyclic-tail x))))

(define-prim&proc (circular-list? (x object))
  (pair? (primitive (possibly-cyclic-tail x))))

(define-prim&proc (dotted-list? (x object))
  (let ((tail (primitive (possibly-cyclic-tail x))))
    (not (or (null? tail) (pair? tail)))))

(define-prim&proc (list? (x object))
  (null? (primitive (possibly-cyclic-tail x))))

(define-prim&proc (list (objs object) ...)
  objs)

(##define-macro (macro-length-unroll-prim k x n loop-id)

  (define (gen i cur)
    (if (= i k)
        `(,loop-id ,cur (fx+ ,n ,k))
        `(if (pair? ,cur)
             (let ((next (cdr ,cur)))
               ,(gen (+ i 1) 'next))
             ,(if (= i 0) n `(fx+ ,n ,i)))))

  (gen 0 x))

(##define-macro (macro-length-unroll-checked k x n loop-id done-id)

  (define (gen i cur)
    (if (= i k)
        `(,loop-id ,cur (fx+ ,n ,k))
        `(macro-force-vars (,cur)
           (if (pair? ,cur)
               (let ((next (cdr ,cur)))
                 ,(gen (+ i 1) 'next))
               (,done-id ,cur ,(if (= i 0) n `(fx+ ,n ,i)))))))

  (gen 0 x))

(define-prim (##length-prim-slow list)
  (let loop ((x list) (n 0))
    (macro-length-unroll-prim 16 x n loop)))

(define-prim (##length-public-slow list)
  (letrec ((done
            (lambda (x n)
              (macro-check-proper-list-null* x list '(1 . list) (length list)
                n)))
           (loop
            (lambda (x n)
              (macro-length-unroll-checked 16 x n loop done))))
    (loop list 0)))

(macro-case-target
 ((C)
  (define-prim (##length list)
    (##declare (not interrupts-enabled))
    ;; Note: peels 0..3-element lists directly before the 4x tagged-fixnum loop
    ;; and delegates >64-element, improper, promise, or circular lists to the
    ;; interruptible slow path via #f fallback.
    (let ((r (##c-code
              "___SCMOBJ x = ___ARG1;
               if (!___PAIRP(x)) {
                 ___RESULT = ___conc_list_len_peel_ok(___NULLP(x) ? 1 : 0, UINT64_C(0), UINT64_C(64))
                             ? ___FIX(0) : ___FAL;
               } else if (x = ___CDR(x), !___PAIRP(x)) {
                 ___RESULT = ___conc_list_len_peel_ok(___NULLP(x) ? 1 : 0, UINT64_C(1), UINT64_C(64))
                             ? ___FIX(1) : ___FAL;
               } else if (x = ___CDR(x), !___PAIRP(x)) {
                 ___RESULT = ___conc_list_len_peel_ok(___NULLP(x) ? 1 : 0, UINT64_C(2), UINT64_C(64))
                             ? ___FIX(2) : ___FAL;
               } else if (x = ___CDR(x), !___PAIRP(x)) {
                 ___RESULT = ___conc_list_len_peel_ok(___NULLP(x) ? 1 : 0, UINT64_C(3), UINT64_C(64))
                             ? ___FIX(3) : ___FAL;
               } else {
                 const uint64_t step1 = (uint64_t)___CAST(___UWORD, ___FIX(1));
                 const uint64_t step4 = (uint64_t)___CAST(___UWORD, ___FIX(4));
                 const uint64_t cap = (uint64_t)___CAST(___UWORD, ___FIX(64));
                 uint64_t n_raw = step4;
                 x = ___CDR(x);
                 while (___conc_list_len_tagged_step_ok(n_raw, cap, step4) && ___PAIRP(x)) {
                   x = ___CDR(x); n_raw += step1;
                   if (!___PAIRP(x)) break;
                   x = ___CDR(x); n_raw += step1;
                   if (!___PAIRP(x)) break;
                   x = ___CDR(x); n_raw += step1;
                   if (!___PAIRP(x)) break;
                   x = ___CDR(x); n_raw += step1;
                 }
                 ___RESULT = ___conc_list_len_tagged_fast_ok(___NULLP(x) ? 1 : 0, n_raw, cap)
                             ? ___CAST(___SCMOBJ, ___CAST(___UWORD, n_raw))
                             : ___FAL;
               }"
              list)))
      (if r
          r
          (##length-prim-slow list))))

  (define-prim (length list)
    (##declare (not interrupts-enabled))
    ;; Note: peels 0..3-element lists directly before the 4x tagged-fixnum loop
    ;; and delegates >64-element, improper, promise, or circular lists to the
    ;; interruptible checked slow path via #f fallback.
    (let ((r (##c-code
              "___SCMOBJ x = ___ARG1;
               if (!___PAIRP(x)) {
                 ___RESULT = ___conc_list_len_peel_ok(___NULLP(x) ? 1 : 0, UINT64_C(0), UINT64_C(64))
                             ? ___FIX(0) : ___FAL;
               } else if (x = ___CDR(x), !___PAIRP(x)) {
                 ___RESULT = ___conc_list_len_peel_ok(___NULLP(x) ? 1 : 0, UINT64_C(1), UINT64_C(64))
                             ? ___FIX(1) : ___FAL;
               } else if (x = ___CDR(x), !___PAIRP(x)) {
                 ___RESULT = ___conc_list_len_peel_ok(___NULLP(x) ? 1 : 0, UINT64_C(2), UINT64_C(64))
                             ? ___FIX(2) : ___FAL;
               } else if (x = ___CDR(x), !___PAIRP(x)) {
                 ___RESULT = ___conc_list_len_peel_ok(___NULLP(x) ? 1 : 0, UINT64_C(3), UINT64_C(64))
                             ? ___FIX(3) : ___FAL;
               } else {
                 const uint64_t step1 = (uint64_t)___CAST(___UWORD, ___FIX(1));
                 const uint64_t step4 = (uint64_t)___CAST(___UWORD, ___FIX(4));
                 const uint64_t cap = (uint64_t)___CAST(___UWORD, ___FIX(64));
                 uint64_t n_raw = step4;
                 x = ___CDR(x);
                 while (___conc_list_len_tagged_step_ok(n_raw, cap, step4) && ___PAIRP(x)) {
                   x = ___CDR(x); n_raw += step1;
                   if (!___PAIRP(x)) break;
                   x = ___CDR(x); n_raw += step1;
                   if (!___PAIRP(x)) break;
                   x = ___CDR(x); n_raw += step1;
                   if (!___PAIRP(x)) break;
                   x = ___CDR(x); n_raw += step1;
                 }
                 ___RESULT = ___conc_list_len_tagged_fast_ok(___NULLP(x) ? 1 : 0, n_raw, cap)
                             ? ___CAST(___SCMOBJ, ___CAST(___UWORD, n_raw))
                             : ___FAL;
               }"
              list)))
      (if r
          r
          (##length-public-slow list)))))

 (else
  (define-primitive (length (list proper-list))

    ;; Note: this code enters an infinite loop when given a circular list

    (##length-prim-slow list))

  (define-procedure (length (list proper-list))

    ;; Note: this code enters an infinite loop when given a circular list

    (##length-public-slow list))))

(define-prim&proc (length+ (clist proper-or-circular-list))

  (define (err x)
    (if (eq? x clist)
        (macro-fail-check-list '(1 . clist) ((%procedure%) clist))
        (macro-fail-check-proper-or-circular-list '(1 . clist) ((%procedure%) clist))))

  (let loop ((len 0) (fast clist) (slow clist))
    (macro-force-vars (fast)
      (cond ((null? fast)
             (fx* 2 len))
            ((not (pair? fast))
             (err fast))
            (else
             (let ((fast (cdr fast)))
               (macro-force-vars (fast slow)
                 (cond ((eq? fast slow)
                        ;; Cycle detected.
                        #f)
                       ((null? slow)
                        len)
                       ((not (pair? slow))
                        ;; This case is possible if other threads mutate
                        ;; the list.
                        (err slow))
                       ((null? fast)
                        (fx+ 1 (fx* 2 len)))
                       ((not (pair? fast))
                        (err fast))
                       (else
                        (loop (fx+ len 1) (cdr fast) (cdr slow)))))))))))

(define-primitive (proper-list-append2 (list1 list)
                                       (list2 list))

  (define (app list1 list2)
    (if (pair? list1)
        (cons (car list1) (app (cdr list1) list2))
        (and (null? list1)
             list2)))

  (app list1 list2))

(define-primitive (append2 (list1 list)
                           (list2 list))

  (define (app list1 list2)
    (if (pair? list1)
        (cons (car list1) (app (cdr list1) list2))
        list2))

  (app list1 list2))

(define-primitive (append-lists (list-of-lists proper-list))
  (if (pair? list-of-lists)
      (let ((rlst (reverse list-of-lists)))
        (let loop ((rlst (cdr rlst)) (result (car rlst)))
          (if (pair? rlst)
              (loop (cdr rlst)
                    (primitive (append2 (car rlst) result)))
              result)))
      '()))

(define-primitive (append (list1 list (macro-absent-obj))
                          (list2 list (macro-absent-obj))
                          (lists list) ...)
  (if (eq? list2 (macro-absent-obj))
      (if (eq? list1 (macro-absent-obj))
          '()
          list1)
      (if (null? lists)
          (primitive (append2 list1 list2))
          (primitive (append-lists (cons list1 (cons list2 lists)))))))

(define-procedure (append (list1 list (macro-absent-obj))
                          (list2 list (macro-absent-obj))
                          (lists list) ...)

  (define (append-multiple list1 other-lists arg-num1)
    (if (null? other-lists)
        list1
        (macro-force-vars (list1)
          (if (null? list1)
              (append-multiple (car other-lists)
                               (cdr other-lists)
                               (fx+ arg-num1 1))
              (list-expected-check
               (if (pair? list1)
                   (append-multiple-pair list1
                                         other-lists
                                         arg-num1
                                         (fx+ arg-num1 1))
                   (fx- arg-num1))))))) ;; error: list expected

  (define (append-multiple-pair list1 other-lists arg-num1 arg-num2)
    ;; list1 is a pair, returns fixnum on error
    (let ((list2 (car other-lists))
          (tail (cdr other-lists)))
      (if (null? tail)
          (append-2-pair list1 list2 arg-num1)
          (macro-force-vars (list2)
            (if (null? list2)
                (append-multiple-pair list1
                                      tail
                                      arg-num1
                                      (fx+ arg-num2 1))
                (if (pair? list2)
                    (let ((result
                           (append-multiple-pair list2
                                                 tail
                                                 arg-num2
                                                 (fx+ arg-num2 1))))
                      (macro-if-checks
                       (if (fixnum? result)
                           result
                           (append-2-pair list1 result arg-num1))
                       (append-2-pair list1 result arg-num1)))
                    (fx- arg-num2))))))) ;; error: list expected

  (define (append-2-pair list1 list2 arg-num1)
    ;; list1 is a pair, returns fixnum on error
    (let ((result (cons (car list1) '())))
      (let loop ((last result) (tail (cdr list1)))
        (macro-force-vars (tail)
          (if (pair? tail)
              (let ((next (cons (car tail) '())))
                (set-cdr! last next)
                (loop next (cdr tail)))
              (begin
                (set-cdr! last list2)
                (macro-if-checks
                 (if (null? tail)
                     result
                     arg-num1) ;; error: proper list expected
                 result)))))))

  (define (list-expected-check result)
    (macro-if-checks
     (if (fixnum? result)
         (if (fx< result 0)
             (macro-fail-check-list (fx- result) ((%procedure%) list1 list2 . lists))
             (macro-fail-check-proper-list result ((%procedure%) list1 list2 . lists)))
         result)
     result))

  (cond ((eq? list2 (macro-absent-obj))
         (if (eq? list1 (macro-absent-obj))
             '()
             list1))
        ((null? lists)
         (macro-force-vars (list1)
           (if (null? list1)
               list2
               (list-expected-check
                (if (pair? list1)
                    (append-2-pair list1 list2 1)
                    -1))))) ;; error: list expected
        (else
         (append-multiple list1 (cons list2 lists) 1))))

(define-prim&proc (append! (lists list) ...)

  (define (return result)
    (macro-if-checks
     (if (pair? result)
         result
         (if (fx< result 0)
             (macro-fail-check-mutable (fx- result) ((%procedure%) . lists))
             (let ((arg-num (fxquotient result 2)))
               (if (fxeven? result)
                   (macro-fail-check-list arg-num ((%procedure%) . lists))
                   (macro-fail-check-proper-list arg-num ((%procedure%) . lists))))))
     result))

  (define (append-rest first other-lists arg-num)
    (let ((pair (last-pair first)))

      (define (set-end! end)
        (set-cdr! pair end)
        first)

      (define (loop probe arg-num)
        (let ((first (car probe))
              (rest (cdr probe)))
          (if (not (pair? rest))
              (set-end! first)
              (macro-force-vars (first)
                (if (pair? first)
                    (macro-if-checks
                     (let ((end (append-rest first rest arg-num)))
                       (if (pair? end)
                           (set-end! end)
                           end)) ;; propagate error
                     (set-end! (append-rest first rest arg-num)))
                    (macro-if-checks
                     (if (null? first)
                         (loop rest (fx+ arg-num 1))
                         (fx* 2 arg-num)) ;; error: list expected
                     (loop rest (fx+ arg-num 1))))))))

      (macro-if-checks
       (cond ((not (primitive (mutable? pair)))
              (fx- arg-num)) ;; error: nonmutable object
             ((not (null? (cdr pair)))
              (fx+ 1 (fx* 2 arg-num))) ;; error: proper list expected
             (else
              (loop other-lists (fx+ arg-num 1))))
       (loop other-lists (fx+ arg-num 1)))))

  (if (not (pair? lists))
      '()
      (let loop1 ((probe lists) (arg-num 1))
        (let ((first (car probe))
              (rest (cdr probe)))
          (if (not (pair? rest))
              first
              (macro-force-vars (first)
                (if (pair? first)
                    (return (append-rest first rest arg-num))
                    (macro-if-checks
                     (if (null? first)
                         (loop1 rest (fx+ arg-num 1))
                         (return (fx* 2 arg-num))) ;; error: list expected
                     (loop1 rest (fx+ arg-num 1))))))))))

(define-primitive (proper-list-reverse (list list))
  (let loop ((x list) (result '()))
    (if (pair? x)
        (loop (cdr x) (cons (car x) result))
        (and (null? x)
             result))))

(define-primitive (reverse (list proper-list))
  (let loop ((x list) (result '()))
    (if (pair? x)
        (loop (cdr x) (cons (car x) result))
        result)))

(define-procedure (reverse (list proper-list))
  (let loop ((x list) (result '()))
    (macro-force-vars (x)
      (if (pair? x)
          (loop (cdr x) (cons (car x) result))
          (macro-check-proper-list-null* x list '(1 . list) ((%procedure%) list)
            result)))))

(define-primitive (list-ref (list pair)
                            (k    index))
  (let loop ((x list) (i k))
    (if (fx< 0 i)
        (loop (cdr x) (fx- i 1))
        (car x))))

(define-procedure (list-ref (list pair)
                            (k    index))
  (let loop ((x list) (i k))
    (if (fx< 0 i)
        (let ((cdr-x (cdr x)))
          (macro-force-vars (cdr-x)
            (macro-check-longer-list-pair
              cdr-x
              '(1 . list)
              ((%procedure%) list k)
              (loop cdr-x (fx- i 1)))))
        (car x))))

(define-primitive (list-set! (list pair)
                             (k    index)
                             (obj  object))
  (let loop ((x list) (i k))
    (if (fx< 0 i)
        (loop (cdr x) (fx- i 1))
        (begin
          (set-car! x obj)
          (void)))))

(define-procedure (list-set! (list pair)
                             (k    index)
                             (obj  object))
  (let loop ((x list) (i k))
    (if (fx< 0 i)
        (let ((cdr-x (cdr x)))
          (macro-force-vars (cdr-x)
            (macro-check-longer-list-pair
              cdr-x
              '(1 . list)
              ((%procedure%) list k obj)
              (loop cdr-x (fx- i 1)))))
        (macro-check-mutable x '(1 . list) ((%procedure%) list k obj)
          (begin
            (set-car! x obj)
            (void))))))

(define-primitive (list-set (list pair)
                            (k    index)
                            (obj  object))

  (define (set x i)
    (if (fx< 0 i)
        (cons (car x) (set (cdr x) (fx- i 1)))
        (cons obj (cdr x))))

  (set list k))

(define-procedure (list-set (list pair)
                            (k    index)
                            (obj  object))

  (define (process x i obj)
    (let ((cdr-x (cdr x)))
      (if (fx< 0 i)
          (macro-force-vars (cdr-x)
            (macro-if-checks
             (and (pair? cdr-x)
                  (let ((r (process cdr-x (fx- i 1) obj)))
                    (if (pair? r)
                        (cons (car x) r)
                        r)))
             (let ((r (process cdr-x (fx- i 1) obj)))
               (if (pair? r)
                   (cons (car x) r)
                   r))))
          (cons obj cdr-x))))

  (macro-if-checks
   (let ((r (process list k obj)))
     (or r
         (macro-fail-check-longer-list '(1 . list) ((%procedure%) list k obj))))
   (process list k obj)))

