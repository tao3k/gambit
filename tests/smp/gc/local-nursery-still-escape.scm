;;; Adversarial regression contract concretizing Quint Models 20 & 21:
;;;   1. Young still objects (8.9 MB vectors) retained across heap_msection
;;;      switches (`bump_heap_section_for_demand` + `try_local_movable_nursery_gc_ext`).
;;;   2. Young still objects published to globals (`___store_global`) followed by
;;;      nursery churn and local compaction (`local_mov_sweep_young_still`).
;;;   3. Young still objects stored into mature vectors followed by section
;;;      switches and nursery churn (write-barrier bypass cache invalidation).
;;;   4. Cross-processor SMP green-thread migration calling rest-param
;;;      procedures across frozen `STACK_PARKED` sections (`rest_chain_frame_refused`).

(define *global-still-vec* #f)

(define (make-and-fill-large-still n tag)
  (let ((v (make-vector n #f)))
    (let loop ((i 0))
      (when (fx< i n)
        (vector-set! v i (fx+ i tag))
        (loop (fx+ i 1))))
    v))

(define (verify-large-still v n tag)
  (unless (and (vector? v) (fx= (vector-length v) n))
    (error "still vector corrupted length"))
  (for-each
    (lambda (idx)
      (let ((got (vector-ref v idx))
            (want (fx+ idx tag)))
        (unless (fx= got want)
          (error "still vector corrupted element" idx got want))))
    (list 0 1 17 (fxquotient n 4) (fxquotient n 2) (fx- n 2) (fx- n 1))))

(define (churn-nursery rounds)
  (let loop ((r 0) (acc 0))
    (if (fx< r rounds)
        (let ((p (cons r (vector r (fx+ r 1) (fx+ r 2)))))
          (loop (fx+ r 1) (fx+ acc (car p))))
        acc)))

;; Case 1: Model 20 counterexample 1 — multiple 8.9 MB young still vectors
;; allocated & populated across heap_msection switches + local nursery GC.
(define (test-section-switch-still-survival!)
  (let ((n #x110000))
    (let loop ((k 0) (acc '()))
      (if (fx< k 6)
          (let ((v (make-and-fill-large-still n (fx* k 1000))))
            (churn-nursery 40000)
            (verify-large-still v n (fx* k 1000))
            (loop (fx+ k 1) (cons v acc)))
          (let check ((xs acc) (k 5))
            (when (pair? xs)
              (verify-large-still (car xs) n (fx* k 1000))
              (check (cdr xs) (fx- k 1))))))))

;; Case 2: Model 20 counterexample 2 — young still object published to global
;; binding via `___store_global`, active nursery cleared, then heavy nursery churn.
(define (test-global-store-still-survival!)
  (let ((n 65536))
    (##gc)
    (let ((v (make-and-fill-large-still n 77)))
      (set! *global-still-vec* v))
    (churn-nursery 200000)
    (verify-large-still *global-still-vec* n 77)
    (set! *global-still-vec* #f)))

;; Case 3: Model 20 counterexample 3 — mature container + stale WB cache probe
;; across multiple section switches and nursery compactions (both young still
;; and active-nursery movable objects stored into the same mature card!).
(define (test-mature-wb-switch-still-survival!)
  (let ((mature-box (make-vector 16 #f))
        (n 32768))
    (##gc) ;; promote mature-box
    (let loop ((i 0))
      (when (fx< i 8)
        (let ((v (make-and-fill-large-still n (fx* i 31)))
              (m (vector (fx+ i 100) (cons i (fx+ i 200)))))
          (vector-set! mature-box i v)
          (vector-set! mature-box (fx+ i 8) m)
          (churn-nursery 80000)
          (verify-large-still (vector-ref mature-box i) n (fx* i 31))
          (let ((mv (vector-ref mature-box (fx+ i 8))))
            (unless (and (vector? mv)
                         (fx= (vector-ref mv 0) (fx+ i 100))
                         (pair? (vector-ref mv 1))
                         (fx= (car (vector-ref mv 1)) i)
                         (fx= (cdr (vector-ref mv 1)) (fx+ i 200)))
              (error "movable object in mature card corrupted across section switch" i mv)))
          (loop (fx+ i 1)))))
    (let check ((i 0))
      (when (fx< i 8)
        (verify-large-still (vector-ref mature-box i) n (fx* i 31))
        (let ((mv (vector-ref mature-box (fx+ i 8))))
          (unless (and (vector? mv)
                       (fx= (vector-ref mv 0) (fx+ i 100))
                       (fx= (cdr (vector-ref mv 1)) (fx+ i 200)))
            (error "movable object in mature card corrupted after churn" i mv)))
        (check (fx+ i 1))))))

;; Case 4: Model 21 counterexample 1 — cross-processor SMP migration calling
;; rest-param procedures across frozen STACK_PARKED caller sections.
(define (rest-sink a b . rest)
  (fx+ a (fx+ b (length rest))))

(define (deep-rest-walk depth)
  (if (fx<= depth 0)
      (begin
        (thread-yield!)
        (rest-sink 1 2 3 4 5 6 7 8))
      (let ((sub (deep-rest-walk (fx- depth 1))))
        (if (fx= (fxand depth 15) 0)
            (begin
              (thread-yield!)
              (fx+ sub (rest-sink depth 1 2 3)))
            (fx+ sub 1)))))

(define (test-smp-stack-parked-rest-migration!)
  (let* ((nthreads 16)
         (threads
           (let mk ((i 0) (acc '()))
             (if (fx< i nthreads)
                 (mk (fx+ i 1)
                     (cons
                       (thread-start!
                         (make-thread
                           (lambda ()
                             (let iter ((r 0) (sum 0))
                               (if (fx< r 8)
                                   (iter (fx+ r 1) (fx+ sum (deep-rest-walk 400)))
                                   sum)))))
                       acc))
                 acc))))
    (for-each
      (lambda (th)
        (let ((res (thread-join! th)))
          (unless (and (fixnum? res) (fx> res 0))
            (error "unexpected SMP rest-migration result" res))))
      threads)))

(test-section-switch-still-survival!)
(test-global-store-still-survival!)
(test-mature-wb-switch-still-survival!)
(test-smp-stack-parked-rest-migration!)
(display "LOCAL_NURSERY_AND_STACK_PARKED_CONTRACTS_OK\n")
