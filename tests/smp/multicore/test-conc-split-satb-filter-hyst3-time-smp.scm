;;; Adversarial SMP stress test for:
;;;   1. Domain-isolated concurrency sub-headers across std/num/kernel/thread/gc/concurrent/srfi-230
;;;   2. Snapshot-filtered SATB dequeue barrier preserving mature movable & mature still objects
;;;      while filtering cross-core young objects under concurrent major GC
;;;   3. Convoy-resistant bi-monotone AIMD yield control under dedicated & oversubscribed workers
;;;   4. Single-lookup zero-roundtrip ##current-time-point fast flonum boxing across nursery GCs

(import (srfi 230)
        (gambit concurrent))

(declare (standard-bindings) (extended-bindings) (block))

(define (assert-true msg cond)
  (when (not cond)
    (error (string-append "ASSERT FAILED: " msg))))

;; Test 1: Concurrent ##current-time-point fast boxing across nursery boundaries
(define (test-fast-time-point-smp)
  (let* ((n-workers 8)
         (iters 40000)
         (threads
          (let loop ((w 0) (acc '()))
            (if (= w n-workers)
                acc
                (loop (+ w 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let ((t-first (##current-time-point)))
                             (assert-true "first time-point flonum" (flonum? t-first))
                             (assert-true "first time-point positive" (> t-first 1000000000.0))
                             (let iloop ((i 0) (acc-sum 0.0))
                               (if (= i iters)
                                   (begin
                                     (assert-true "final time-point valid" (>= (##current-time-point) (- t-first 10.0)))
                                     acc-sum)
                                   (let ((tp (##current-time-point)))
                                     (when (not (flonum? tp))
                                       (error "non-flonum time-point" tp))
                                     ;; Also mix small allocations to force nursery refills mid-loop
                                     (let ((tmp (if (= (bitwise-and i 63) 0) (cons i tp) #f)))
                                       (iloop (+ i 1) (+ acc-sum (if tmp 1.0 0.0)))))))))))
                       acc)))))
         (vals (map thread-join! threads)))
    (for-each (lambda (v) (assert-true "time worker sum" (> v 0.0))) vals)))

;; Test 2: SATB snapshot preservation for mature movable & mature still payloads
;;         plus cross-core young payloads through lf-queue-try-dequeue! & -or!
(define (test-satb-snapshot-lfq-smp)
  (let* ((q (make-lf-queue))
         (n-mature 512)
         (n-still 64)
         ;; Pre-allocate mature movable vectors and mature still vectors (len 1024 > MSECTION_BIGGEST)
         (mature-objs (make-vector n-mature #f))
         (still-objs (make-vector n-still #f)))
    (let loop ((i 0))
      (when (< i n-mature)
        (let ((v (vector 'mature i (make-vector 16 (+ i 7)))))
          (vector-set! mature-objs i v)
          (lf-queue-enqueue! q v))
        (loop (+ i 1))))
    (let loop ((i 0))
      (when (< i n-still)
        (let ((s (make-vector 1024 (+ 10000 i))))
          (vector-set! still-objs i s)
          (lf-queue-enqueue! q s))
        (loop (+ i 1))))
    ;; Promote mature-objs & still-objs into mature / major-still snapshot
    (##gc)
    ;; Drop external roots so the LFQ is the ONLY live reference to mature & still objects
    (let loop ((i 0))
      (when (< i n-mature) (vector-set! mature-objs i #f) (loop (+ i 1))))
    (let loop ((i 0))
      (when (< i n-still) (vector-set! still-objs i #f) (loop (+ i 1))))
    ;; Spawn churn threads to drive minor + concurrent major GC cycles while dequeuing
    (let* ((n-young-prods 4)
           (young-per-prod 4000)
           (total-expected (+ n-mature n-still (* n-young-prods young-per-prod)))
           (got-mature (make-atomic-fxbox 0))
           (got-still (make-atomic-fxbox 0))
           (got-young (make-atomic-fxbox 0))
           (stop-churn (make-atomic-fxbox 0))
           (churners
            (let loop ((c 0) (acc '()))
              (if (= c 2) acc
                  (let ((th (thread-start!
                             (make-thread
                              (lambda ()
                                (let ((ring (make-vector 512 #f)))
                                  (let cloop ((k 0))
                                    (when (= (atomic-fxbox-ref stop-churn (memory-order acquire)) 0)
                                      (vector-set! ring (bitwise-and k 511)
                                                   (vector k (make-vector 32 k)))
                                      (when (= (bitwise-and k 1023) 0)
                                        (thread-yield!))
                                      (cloop (+ k 1))))))))))
                    (loop (+ c 1) (cons th acc))))))
           (producers
            (let loop ((p 0) (acc '()))
              (if (= p n-young-prods) acc
                  (let ((th (thread-start!
                             (make-thread
                              (lambda ()
                                (let ploop ((i 0))
                                  (when (< i young-per-prod)
                                    (lf-queue-enqueue! q (vector 'young p i (make-vector 4 i)))
                                    (ploop (+ i 1)))))))))
                    (loop (+ p 1) (cons th acc))))))
           (consumers
            (let loop ((w 0) (acc '()))
              (if (= w 4) acc
                  (let ((th (thread-start!
                             (make-thread
                              (lambda ()
                                (let ((saved '()))
                                  (let dloop ((idle 0))
                                    (let ((tot (+ (atomic-fxbox-ref got-mature (memory-order acquire))
                                                  (atomic-fxbox-ref got-still (memory-order acquire))
                                                  (atomic-fxbox-ref got-young (memory-order acquire)))))
                                      (when (< tot total-expected)
                                        (if (= (bitwise-and idle 1) 0)
                                            (let ((item (lf-queue-try-dequeue-or! q #f)))
                                              (if item
                                                  (begin
                                                    (cond
                                                      ((= (vector-length item) 1024)
                                                       (let ((tag (vector-ref item 0)))
                                                         (assert-true "still intact" (and (>= tag 10000) (= (vector-ref item 1023) tag))))
                                                       (set! saved (cons item saved))
                                                       (atomic-fxbox+/fetch! got-still 1 (memory-order release)))
                                                      ((eq? (vector-ref item 0) 'mature)
                                                       (let ((idx (vector-ref item 1))
                                                             (sub (vector-ref item 2)))
                                                         (assert-true "mature intact" (= (vector-ref sub 15) (+ idx 7))))
                                                       (set! saved (cons item saved))
                                                       (atomic-fxbox+/fetch! got-mature 1 (memory-order release)))
                                                      (else
                                                       (assert-true "young intact" (eq? (vector-ref item 0) 'young))
                                                       (atomic-fxbox+/fetch! got-young 1 (memory-order release))))
                                                    (dloop 0))
                                                  (begin
                                                    (when (> idle 16) (thread-yield!))
                                                    (dloop (+ idle 1)))))
                                            (call-with-values (lambda () (lf-queue-try-dequeue! q))
                                              (lambda (ok? item)
                                                (if ok?
                                                    (begin
                                                      (cond
                                                        ((= (vector-length item) 1024)
                                                         (let ((tag (vector-ref item 0)))
                                                           (assert-true "still2 intact" (and (>= tag 10000) (= (vector-ref item 1023) tag))))
                                                         (set! saved (cons item saved))
                                                         (atomic-fxbox+/fetch! got-still 1 (memory-order release)))
                                                        ((eq? (vector-ref item 0) 'mature)
                                                         (let ((idx (vector-ref item 1))
                                                               (sub (vector-ref item 2)))
                                                           (assert-true "mature2 intact" (= (vector-ref sub 15) (+ idx 7))))
                                                         (set! saved (cons item saved))
                                                         (atomic-fxbox+/fetch! got-mature 1 (memory-order release)))
                                                        (else
                                                         (assert-true "young2 intact" (eq? (vector-ref item 0) 'young))
                                                         (atomic-fxbox+/fetch! got-young 1 (memory-order release))))
                                                      (dloop 0))
                                                    (begin
                                                      (when (> idle 16) (thread-yield!))
                                                      (dloop (+ idle 1))))))))))
                                  ;; Trigger GC while holding saved mature & still objects to verify SATB survival!
                                  (##gc)
                                  (for-each
                                   (lambda (obj)
                                     (if (= (vector-length obj) 1024)
                                         (assert-true "still post-gc" (= (vector-ref obj 0) (vector-ref obj 1023)))
                                         (assert-true "mature post-gc" (eq? (vector-ref obj 0) 'mature))))
                                   saved)
                                  (length saved)))))))
                    (loop (+ w 1) (cons th acc)))))))
      (for-each thread-join! producers)
      (for-each thread-join! consumers)
      (atomic-fxbox-set! stop-churn 1 (memory-order release))
      (for-each thread-join! churners)
      (assert-true "got all mature" (= (atomic-fxbox-ref got-mature (memory-order acquire)) n-mature))
      (assert-true "got all still" (= (atomic-fxbox-ref got-still (memory-order acquire)) n-still))
      (assert-true "got all young" (= (atomic-fxbox-ref got-young (memory-order acquire)) (* n-young-prods young-per-prod))))))

;; Test 3: Dedicated & oversubscribed AIMD hyst3 yield + Chase-Lev wave barrier stress
(define (test-aimd-hyst3-wave-barrier-smp)
  (let* ((waves 48)
         (tasks-per-round 256)
         (n-stealers 11)
         (q0 (make-ws-deque 1024))
         (done (make-atomic-fxbox 0))
         (gate (make-atomic-fxbox 0))
         (stealers
          (let loop ((w 0) (acc '()))
            (if (= w n-stealers) acc
                (loop (+ w 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let sloop ((spins 0) (cs 0))
                             (if (< (atomic-fxbox-ref gate (memory-order acquire)) 0)
                                 cs
                                 (call-with-values (lambda () (ws-deque-try-steal! q0))
                                   (lambda (ok? task)
                                     (if ok?
                                         (begin
                                           (atomic-fxbox+/fetch! done 1 (memory-order release))
                                           (sloop 0 (+ cs task)))
                                         (if (< spins 32)
                                             (sloop (+ spins 1) cs)
                                             (begin
                                               (thread-yield!)
                                               (sloop 0 cs)))))))))))
                       acc))))))
    (let wloop ((wv 0))
      (when (< wv waves)
        (let ((target (* (+ wv 1) tasks-per-round)))
          (let ploop ((k 0))
            (when (< k tasks-per-round)
              (ws-deque-push! q0 (+ (* wv tasks-per-round) k))
              (ploop (+ k 1))))
          (let drain ()
            (call-with-values (lambda () (ws-deque-try-pop! q0))
              (lambda (ok? _task)
                (when ok?
                  (atomic-fxbox+/fetch! done 1 (memory-order release))
                  (drain)))))
          (let wait ()
            (when (< (atomic-fxbox-ref done (memory-order acquire)) target)
              (thread-yield!)
              (wait))))
        (wloop (+ wv 1))))
    (atomic-fxbox-set! gate -1 (memory-order release))
    (for-each thread-join! stealers)
    (assert-true "all waves done" (= (atomic-fxbox-ref done (memory-order acquire)) (* waves tasks-per-round)))))

;; Test 4: Cross-domain header smoke (std_num, kernel_rest, gc_mem, concurrent_ds, srfi/230)
(define (kw-rest-fn a #!key (x 10) (y 20) #!rest r)
  (+ a x y (length r)))

(define (test-cross-domain-smoke)
  (assert-true "number->string neg" (string=? (number->string -1234567890) "-1234567890"))
  (assert-true "length list" (= (length '(1 2 3 4 5 6 7 8 9)) 9))
  (assert-true "kw-rest" (= (kw-rest-fn 5 x: 1 y: 2 7 8 9) 11))
  (let ((fv (make-f64vector 64 2.5)))
    (assert-true "f64vector fill" (= (f64vector-ref fv 63) 2.5)))
  (let ((tbl (make-concurrent-table 64)))
    (concurrent-table-set! tbl 42 'ok)
    (assert-true "ct ref" (eq? (concurrent-table-ref tbl 42 #f) 'ok))))

(test-fast-time-point-smp)
(test-satb-snapshot-lfq-smp)
(test-aimd-hyst3-wave-barrier-smp)
(test-cross-domain-smoke)
(println "CONC-SPLIT-SATB-HYST3-TIME-SMP-PASS")
