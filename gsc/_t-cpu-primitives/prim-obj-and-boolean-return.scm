;;-----------------------------------------------------------------------------

;; ***** Primitives

;;  A primitive is a function taking:
;;  CGC
;;  ResultAction
;;  Arguments
;;    ResultAction = Copy location-opnd
;;                 | Branch true-jump-location false-jump-location
;;                 | Return fun-label fun-name
;;
;;  It also has some other values: arity, inlinable and testable.

(define (make-prim-obj fun arity inlinable testable #!optional (apply-ifjump-fusable #f))
  (vector 'prim fun arity inlinable testable apply-ifjump-fusable))
(define (get-primitive-function prim-object)        (vector-ref prim-object 1))
(define (get-primitive-arity prim-object)           (vector-ref prim-object 2))
(define (get-primitive-inlinable? prim-object)      (vector-ref prim-object 3))
(define (get-primitive-testable? prim-object)       (vector-ref prim-object 4))
(define (get-primitive-jump-inlinable? prim-object) (vector-ref prim-object 5))

(define (then-jump true-location false-location #!optional (move-loc #f))
  (list 'jump true-location false-location move-loc))
(define (then-jump?               then) (eqv? 'jump (car then)))
(define (then-jump-move?          then) (not (eq? #f (then-jump-store-location then))))
(define (then-jump-true-location  then) (cadr then))
(define (then-jump-false-location then) (caddr then))
(define (then-jump-store-location then) (cadddr then))

(define (then-move  store-location) (cons 'mov store-location))
(define (then-move? then) (eq? 'mov (car then)))
(define (then-move-store-location then) (cdr then))

(define (then-return fun-label fun-name) (list 'return fun-label fun-name))
(define (then-return? then) (eq? 'return (car then)))
(define (then-return-label then) (cadr then))
(define (then-return-prim-name then) (caddr then))

(define then-nothing '(nop))
(define (then-nothing? then) (eq? 'nop (car then)))

;; ***** Primitives - High level instructions

(define (am-if cgc opnd1 opnd2 condition on-true on-false #!optional (actions-return #f) (opnds-width #f))
  (let ((true-label (make-unique-label cgc "if-true" #f))
        (false-label (make-unique-label cgc "if-false" #f))
        (continue-label (make-unique-label cgc "continue-label" #f))
        (test (mk-test condition opnd1 opnd2)))
    (cond
      ((and on-true on-false)
        (am-compare-jump cgc test #f false-label opnds-width)
        (on-true cgc)
        (if (not actions-return)
          (am-jmp cgc continue-label))
        (am-lbl cgc false-label)
        (on-false cgc)
        (am-lbl cgc continue-label))
      (on-true
        (am-compare-jump cgc test #f continue-label opnds-width)
        (on-true cgc)
        (if (not actions-return)
          (am-jmp cgc continue-label)))
      (on-false
        (am-compare-jump cgc test continue-label #f opnds-width)
        (on-false cgc)
        (if (not actions-return)
          (am-jmp cgc continue-label))))))

(define (am-if-eq cgc opnd1 opnd2 on-true on-false #!optional (actions-return #f) (opnds-width #f))
  (am-if cgc opnd1 opnd2 condition-equal on-true on-false actions-return opnds-width))

(define (am-return-const cgc result-action value)
  (cond
    ((then-jump? result-action)
      (if (then-jump-move? result-action)
        (am-mov cgc
          (then-jump-store-location result-action)
          (make-obj-opnd value)
          (get-word-width-bits cgc)))
      (if value
        (if (then-jump-true-location result-action)
          (am-jmp cgc (then-jump-true-location result-action)))
        (if (then-jump-false-location result-action)
          (am-jmp cgc (then-jump-false-location result-action)))))
    ((then-move? result-action)
      (am-mov cgc
        (then-move-store-location result-action)
        (make-obj-opnd value)
        (get-word-width-bits cgc)))
    ((then-return? result-action)
      (am-mov cgc
        (get-register cgc 1)
        (make-obj-opnd value)
        (get-word-width-bits cgc))
      (am-jmp cgc (get-register cgc 0)))
    ((then-nothing? result-action) #f) ; XXX
    (else
      (compiler-internal-error "prim-return-const - Unknown result-action" result-action))))

(define (am-return-opnd cgc result-action opnd #!key (opnd-not-false #f))
  (cond
    ((then-jump? result-action)
      (let ((false-opnd (make-obj-opnd #f))
            (true-jmp (then-jump-true-location result-action))
            (false-jmp (then-jump-false-location result-action)))
        (if (then-jump-move? result-action)
          (am-mov cgc
            (then-jump-store-location result-action) opnd
            (get-word-width-bits cgc)))
        (if opnd-not-false
          (if true-jmp (am-jmp cgc true-jmp))
          (load-if-necessary cgc '(reg mem) opnd
            (lambda (opnd)
              (am-compare-jump cgc
                (mk-test condition-not-equal opnd false-opnd)
                true-jmp false-jmp
                (get-word-width-bits cgc)))))))
    ((then-move? result-action)
      (let ((mov-loc (then-move-store-location result-action)))
        (am-mov cgc mov-loc opnd (get-word-width-bits cgc))))
    ((then-return? result-action)
      (am-mov cgc (get-register cgc 1) opnd (get-word-width-bits cgc))
      (am-jmp cgc (get-register cgc 0)))
    ((then-nothing? result-action) #f) ; XXX
    (else
      (compiler-internal-error "prim-return-opnd - Unknown result-action" result-action))))

(define (am-return-boolean cgc result-action action #!key (fall-through #t))
  (define width (get-word-width-bits cgc))
  (let ((true-label (make-unique-label cgc "if-true" #f))
        (false-label (make-unique-label cgc "if-false" #f))
        (continue-label (make-unique-label cgc "continue-label" #f)))
    (cond
      ((then-jump? result-action)
        (let* ((true-dst (then-jump-true-location result-action))
               (false-dst (then-jump-false-location result-action)))

          (if (then-jump-move? result-action)
            (let ((mov-loc (then-jump-store-location result-action))
                  (lbl1 (if fall-through true-label false-label))
                  (lbl2 (if fall-through false-label true-label))
                  (dst1 (if fall-through true-dst false-dst))
                  (dst2 (if fall-through false-dst true-dst)))

              (action true-label false-label)

              (am-lbl cgc lbl1)
              (am-mov cgc mov-loc (make-obj-opnd fall-through) width)
              (if dst1
                (am-jmp cgc dst1)
                (am-jmp cgc continue-label))

              (am-lbl cgc lbl2)
              (am-mov cgc mov-loc (make-obj-opnd (not fall-through)) width)
              (if dst2 (am-jmp cgc dst2))
              (am-lbl cgc continue-label))

            (begin
              (action
                (if true-dst true-dst continue-label)
                (if false-dst false-dst continue-label))
              (am-lbl cgc continue-label)))))
      ((then-move? result-action)
        (let ((mov-loc (then-move-store-location result-action)))
          (action true-label false-label)

          (am-lbl cgc (if fall-through true-label false-label))
          (am-mov cgc mov-loc (make-obj-opnd fall-through) width)
          (am-jmp cgc continue-label)

          (am-lbl cgc (if fall-through false-label true-label))
          (am-mov cgc mov-loc (make-obj-opnd (not fall-through)) width)
          (am-lbl cgc continue-label)))
      ((then-return? result-action)
        (action true-label false-label)

        (am-lbl cgc (if fall-through true-label false-label))
        (am-mov cgc (get-register cgc 1) (make-obj-opnd fall-through) width)
        (am-jmp cgc (get-register cgc 0))

        (am-lbl cgc (if fall-through false-label true-label))
        (am-mov cgc (get-register cgc 1) (make-obj-opnd (not fall-through)) width)
        (am-jmp cgc (get-register cgc 0)))
      ((then-nothing? result-action)
        (action true-label false-label)
        (am-lbl cgc true-label)
        (am-lbl cgc false-label))
      (else
        (compiler-internal-error "prim-return-boolean - Unknown result-action" result-action)))))

