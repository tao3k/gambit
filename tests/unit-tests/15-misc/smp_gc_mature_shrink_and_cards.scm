(include "#.scm")

;;; Unit tests for mature in-place object shrinking (___GC_SHRINK_HEADER filler
;;; integrity) and multi-card dirty-card cursor boundary walking.

(define (churn-nursery! rounds)
  (let loop ((i 0) (acc 0))
    (if (fx< i rounds)
        (let ((p (cons i (make-vector 12 i))))
          (loop (fx+ i 1) (fx+ acc (car p))))
        acc)))

;; 1. Shrink adjacent mature movable vectors, strings, and typed vectors across
;;    64-word card boundaries, then dirty surviving slots and neighbors.
(let* ((n 24)
       (vecs (make-vector n #f))
       (strs (make-vector n #f))
       (u8s  (make-vector n #f))
       (s32s (make-vector n #f))
       (u64s (make-vector n #f))
       (f64s (make-vector n #f))
       (neighbors (make-vector n #f)))
  (let loop ((i 0))
    (when (fx< i n)
      (vector-set! vecs i (make-vector (fx+ 20 (fx* (fxmodulo i 5) 40)) (cons 'orig i)))
      (vector-set! strs i (make-string (fx+ 30 (fx* i 8)) #\a))
      (vector-set! u8s  i (make-u8vector (fx+ 40 (fx* i 16)) 7))
      (vector-set! s32s i (make-s32vector (fx+ 16 (fx* i 4)) -3))
      (vector-set! u64s i (make-u64vector (fx+ 12 (fx* i 3)) 99))
      (vector-set! f64s i (make-f64vector (fx+ 12 (fx* i 3)) 1.5))
      (vector-set! neighbors i (cons 'nb-a 'nb-b))
      (loop (fx+ i 1))))

  ;; Promote all containers into mature sections.
  (##gc)

  ;; Shrink every mature container in place to diverse word sizes (0, 1, 3, 17, 63, 64, 65).
  (let ((targets '#(0 1 2 3 7 17 63 64 65)))
    (let loop ((i 0))
      (when (fx< i n)
        (let* ((v (vector-ref vecs i))
               (new-vlen (fxmin (vector-length v) (vector-ref targets (fxmodulo i (vector-length targets)))))
               (s (vector-ref strs i))
               (u8 (vector-ref u8s i))
               (s32 (vector-ref s32s i))
               (u64 (vector-ref u64s i))
               (f64 (vector-ref f64s i)))
          (vector-shrink! v new-vlen)
          (string-shrink! s (fxmodulo i 13))
          (u8vector-shrink! u8 (fxmodulo (fx* i 5) 29))
          (s32vector-shrink! s32 (fxmodulo (fx* i 3) 11))
          (u64vector-shrink! u64 (fxmodulo (fx* i 2) 9))
          (f64vector-shrink! f64 (fxmodulo i 7))
          ;; Dirty both the shrunk vector's surviving slots AND its immediate neighbor.
          (when (fx> new-vlen 0)
            (vector-set! v 0 (list 'shrunk-v0 i))
            (when (fx> new-vlen 1)
              (vector-set! v (fx- new-vlen 1) (vector 'shrunk-vlast i))))
          (let ((nb (vector-ref neighbors i)))
            (set-car! nb (list 'nb-young-car i))
            (set-cdr! nb (vector 'nb-young-cdr i))))
        (loop (fx+ i 1)))))

  ;; Run multiple Minor GCs (walking dirty cards across filler headers!) and a Full GC.
  (churn-nursery! 35000)
  (churn-nursery! 35000)

  (let ((targets '#(0 1 2 3 7 17 63 64 65)))
    (let loop ((i 0))
      (when (fx< i n)
        (let* ((v (vector-ref vecs i))
               (orig-len (fx+ 20 (fx* (fxmodulo i 5) 40)))
               (exp-vlen (fxmin orig-len (vector-ref targets (fxmodulo i (vector-length targets)))))
               (nb (vector-ref neighbors i)))
          (test-eqv exp-vlen (vector-length v))
          (when (fx> exp-vlen 0)
            (test-equal (list 'shrunk-v0 i) (vector-ref v 0))
            (when (fx> exp-vlen 1)
              (test-equal (vector 'shrunk-vlast i) (vector-ref v (fx- exp-vlen 1)))))
          (test-eqv (fxmodulo i 13) (string-length (vector-ref strs i)))
          (test-eqv (fxmodulo (fx* i 5) 29) (u8vector-length (vector-ref u8s i)))
          (test-eqv (fxmodulo (fx* i 3) 11) (s32vector-length (vector-ref s32s i)))
          (test-eqv (fxmodulo (fx* i 2) 9) (u64vector-length (vector-ref u64s i)))
          (test-eqv (fxmodulo i 7) (f64vector-length (vector-ref f64s i)))
          (test-equal (list 'nb-young-car i) (car nb))
          (test-equal (vector 'nb-young-cdr i) (cdr nb)))
        (loop (fx+ i 1)))))

  ;; Full GC must also evacuate all shrunk objects and fillers cleanly.
  (##gc)
  (test-equal '(nb-young-car 0) (car (vector-ref neighbors 0))))

;; 2. Multi-card mature movable vector (220 words = 4 cards): dirty ALL 4 cards
;;    simultaneously and independently to exercise cursor boundary transitions.
(let* ((multi (make-vector 220 'init))
       (after (cons 'after-a 'after-b)))
  (##gc)
  ;; Dirty card 0, card 1, card 2, card 3 in the same mature vector + following pair.
  (vector-set! multi 1 (list 'c0 1))
  (vector-set! multi 70 (list 'c1 70))
  (vector-set! multi 140 (list 'c2 140))
  (vector-set! multi 215 (list 'c3 215))
  (set-car! after (vector 'after-young 999))

  (churn-nursery! 35000)

  (test-equal '(c0 1) (vector-ref multi 1))
  (test-equal '(c1 70) (vector-ref multi 70))
  (test-equal '(c2 140) (vector-ref multi 140))
  (test-equal '(c3 215) (vector-ref multi 215))
  (test-equal '#(after-young 999) (car after))

  ;; Now dirty ONLY card 2 and card 3 (skipping card 0 and card 1).
  (vector-set! multi 150 (list 'c2-b 150))
  (vector-set! multi 219 (list 'c3-b 219))
  (churn-nursery! 35000)
  (test-equal '(c0 1) (vector-ref multi 1))
  (test-equal '(c2-b 150) (vector-ref multi 150))
  (test-equal '(c3-b 219) (vector-ref multi 219)))
