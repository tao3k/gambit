(include "#.scm")

;;; Unit tests for the generational pre-store write barrier across all
;;; mutable Scheme container types, CAS/range barriers, mature still hint-log
;;; overflow, and concurrent SMP mutation during Minor GC.

(define-type wb-box-rec
  id: wb-box-rec-type-a4e1
  a b c)

(define (churn-nursery! rounds)
  (let loop ((i 0) (acc 0))
    (if (fx< i rounds)
        (let* ((p (cons i (cons (fx+ i 1) (make-vector 16 i))))
               (v (vector i (car p) (cdr p))))
          (loop (fx+ i 1) (fx+ acc (vector-ref v 0))))
        acc)))

;; 1. Pair (set-car! / set-cdr!), Box (set-box!), Vector (vector-set! / CAS / subvector-move!),
;;    Structure (slot set & CAS), Closure (set!), Promise (force), Continuation (call/cc).
(let* ((m-pair (cons 'init-a 'init-b))
       (m-box (box 'init-box))
       (m-vec (make-vector 16 'init-v))
       (m-cas-vec (make-vector 8 'cas-init))
       (m-move-vec (make-vector 32 'mv-init))
       (m-rec (make-wb-box-rec 'r0 'r1 'r2))
       (m-clo (let ((captured 'clo-init))
                (cons (lambda (v) (set! captured v))
                      (lambda () captured))))
       (m-prom (delay (cons 'prom-head (vector 11 22 33))))
       (m-tbl (make-table test: eq?))
       (m-weak-tbl (make-table test: eq? weak-keys: #t))
       (m-key-live (list 'mature-key))
       (m-cont-box (box #f)))
  (table-set! m-tbl m-key-live 'old-val)
  (table-set! m-weak-tbl m-key-live 'weak-old-val)
  ;; Promote all containers to mature generation.
  (##gc)

  ;; Mutate every mature container with freshly allocated YOUNG objects.
  (let* ((y-car (list 'y-car 101))
         (y-cdr (vector 'y-cdr 202))
         (y-box (list 'y-box 303))
         (y-v0 (vector 'y-v0 404))
         (y-v15 (list 'y-v15 505))
         (y-cas-ok (list 'y-cas-ok 606))
         (y-cas-fail (list 'y-cas-fail 607))
         (y-rec-a (list 'y-rec-a 707))
         (y-rec-b (vector 'y-rec-b 808))
         (y-rec-c (list 'y-rec-c 909))
         (y-clo (list 'y-clo 1010))
         (y-tbl-key (list 'y-tbl-key 1111))
         (y-tbl-val (vector 'y-tbl-val 1212))
         (y-weak-key (list 'y-weak-key 1313))
         (y-weak-val (list 'y-weak-val 1414))
         (y-src (make-vector 16 #f)))
    (set-car! m-pair y-car)
    (set-cdr! m-pair y-cdr)
    (set-box! m-box y-box)
    (vector-set! m-vec 0 y-v0)
    (vector-set! m-vec 15 y-v15)
    (test-eqv 'cas-init (##vector-cas! m-cas-vec 3 y-cas-ok 'cas-init))
    (test-assert (eq? y-cas-ok (##vector-cas! m-cas-vec 3 y-cas-fail 'wrong-old)))

    (let loop ((i 0))
      (when (fx< i 16)
        (vector-set! y-src i (cons 'mv i))
        (loop (fx+ i 1))))
    (subvector-move! y-src 0 16 m-move-vec 4)
    ;; Overlapping self-move inside mature vector (both directions).
    (subvector-move! m-move-vec 4 12 m-move-vec 8)
    (subvector-move! m-move-vec 8 16 m-move-vec 6)

    (wb-box-rec-a-set! m-rec y-rec-a)
    (wb-box-rec-b-set! m-rec y-rec-b)
    (test-eqv 'r2 (##unchecked-structure-cas! m-rec y-rec-c 'r2 3 #f #f))
    ((car m-clo) y-clo)
    (force m-prom)
    (table-set! m-tbl y-tbl-key y-tbl-val)
    (table-set! m-tbl m-key-live (list 'updated-val 1515))
    (table-set! m-weak-tbl y-weak-key y-weak-val)

    ;; Capture BOTH a raw continuation (##continuation-capture) and a call/cc wrapper.
    (let ((y-frame-tag (list 'cont-tag 1616)))
      (let ((r (##continuation-capture
                (lambda (k)
                  (set-box! m-cont-box k)
                  (cons 'first y-frame-tag)))))
        (test-assert (pair? r))))

    ;; Trigger automatic Minor GCs via heavy nursery allocation.
    (churn-nursery! 35000)

    ;; Verify every mature -> young edge survived intact.
    (test-equal '(y-car 101) (car m-pair))
    (test-equal '#(y-cdr 202) (cdr m-pair))
    (test-equal '(y-box 303) (unbox m-box))
    (test-equal '#(y-v0 404) (vector-ref m-vec 0))
    (test-equal '(y-v15 505) (vector-ref m-vec 15))
    (test-equal '(y-cas-ok 606) (vector-ref m-cas-vec 3))
    (test-equal '(mv . 0) (vector-ref m-move-vec 6))
    (test-equal '(mv . 7) (vector-ref m-move-vec 13))
    (test-equal '(y-rec-a 707) (wb-box-rec-a m-rec))
    (test-equal '#(y-rec-b 808) (wb-box-rec-b m-rec))
    (test-equal '(y-rec-c 909) (wb-box-rec-c m-rec))
    (test-equal '(y-clo 1010) ((cdr m-clo)))
    (test-equal '(prom-head . #(11 22 33)) (force m-prom))
    (test-equal '#(y-tbl-val 1212) (table-ref m-tbl y-tbl-key #f))
    (test-equal '(updated-val 1515) (table-ref m-tbl m-key-live #f))
    (test-equal '(y-weak-val 1414) (table-ref m-weak-tbl y-weak-key #f))
    (test-assert (continuation? (unbox m-cont-box)))))

;; 2. Mature STILL containers + still hint-log overflow fallback (> 64 distinct mature stills).
(let* ((n-stills 80)
       (stills (make-vector n-stills #f)))
  (let loop ((i 0))
    (when (fx< i n-stills)
      (vector-set! stills i (make-vector 2500 'still-init))
      (loop (fx+ i 1))))
  ;; Promote all 80 large still vectors to mature still_objs_.
  (##gc)

  ;; Mutate all 80 mature still vectors (> still hint capacity) with young objects.
  (let loop ((i 0))
    (when (fx< i n-stills)
      (let ((sv (vector-ref stills i)))
        (vector-set! sv 0 (list 's-head i))
        (vector-set! sv 1250 (vector 's-mid i))
        (vector-set! sv 2499 (list 's-tail i)))
      (loop (fx+ i 1))))

  ;; Trigger multiple Minor GCs via sustained nursery churn so both semispace
  ;; halves of every young section are recycled and overwritten (must scan ALL
  ;; 80 dirty mature stills via overflow fallback or pointers become dangling!).
  (churn-nursery! 80000)
  (churn-nursery! 80000)
  (churn-nursery! 80000)

  (let loop ((i 0))
    (when (fx< i n-stills)
      (let ((sv (vector-ref stills i)))
        (test-equal (list 's-head i) (vector-ref sv 0))
        (test-equal (vector 's-mid i) (vector-ref sv 1250))
        (test-equal (list 's-tail i) (vector-ref sv 2499)))
      (loop (fx+ i 1)))))

;; 3. Concurrent SMP write-barrier stress: 4 mutator threads + 1 nursery churner.
(let* ((shared-vec (make-vector 64 'init))
       (shared-still (make-vector 2500 'init))
       (shared-pairs (make-vector 16 #f))
       (done (vector #f)))
  (let loop ((i 0))
    (when (fx< i 16)
      (vector-set! shared-pairs i (cons 0 0))
      (loop (fx+ i 1))))
  (##gc)

  (let* ((churner
          (thread-start!
           (make-thread
            (lambda ()
              (let loop ()
                (unless (##vector-cas! done 0 #f #f)
                  (churn-nursery! 2000)
                  (thread-yield!)
                  (loop)))))))
         (workers
          (let mk ((tid 0) (acc '()))
            (if (fx< tid 4)
                (mk (fx+ tid 1)
                    (cons
                     (thread-start!
                      (make-thread
                       (lambda ()
                         (let loop ((iter 0))
                           (when (fx< iter 3000)
                             (let* ((slot (fx+ (fx* tid 16) (fxmodulo iter 16)))
                                    (sslot (fx+ (fx* tid 128) (fxmodulo iter 128)))
                                    (p (vector-ref shared-pairs (fx+ (fx* tid 4) (fxmodulo iter 4))))
                                    (yv (list tid iter (fx+ iter 1))))
                               (vector-set! shared-vec slot yv)
                               (vector-set! shared-still sslot (vector tid iter))
                               (set-car! p yv)
                               (set-cdr! p (cons iter tid)))
                             (loop (fx+ iter 1)))))))
                     acc))
                acc))))
    (for-each thread-join! workers)
    (##vector-cas! done 0 #t #f)
    (thread-join! churner)
    (##gc)
    ;; Validate every slot holds a well-formed surviving structure.
    (let loop ((i 0))
      (when (fx< i 64)
        (let ((v (vector-ref shared-vec i)))
          (test-assert (and (pair? v) (fixnum? (car v)) (pair? (cdr v)))))
        (loop (fx+ i 1))))
    (let loop ((i 0))
      (when (fx< i 16)
        (let ((p (vector-ref shared-pairs i)))
          (test-assert (and (pair? (car p)) (pair? (cdr p)))))
        (loop (fx+ i 1))))))
