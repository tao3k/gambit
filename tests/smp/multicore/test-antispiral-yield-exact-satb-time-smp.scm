;; Adversarial SMP stress test for:
;;   1. Packed-burst anti-spiral OS-yield escalation & interrupt/STW latency
;;   2. Exact snapshot-aware SATB filtering across cross-core young nurseries,
;;      mature movable graphs, and mature still vectors under concurrent major GC
;;   3. Direct real-time clock conversion precision and concurrent monotonicity
(declare (standard-bindings) (extended-bindings) (block))

(import (srfi 230)
        (gambit concurrent))

(define (make-mature-node id)
  (let ((still-buf (make-f64vector 256 (exact->inexact (+ id 1)))))
    (vector id
            (vector (+ id 10) (+ id 20) (+ id 30) (+ id 40))
            still-buf)))

(define (verify-mature-node node expected-id)
  (let* ((id (vector-ref node 0))
         (sub (vector-ref node 1))
         (sb (vector-ref node 2)))
    (and (= id expected-id)
         (= (vector-ref sub 0) (+ expected-id 10))
         (= (vector-ref sub 3) (+ expected-id 40))
         (= (f64vector-length sb) 256)
         (= (f64vector-ref sb 0) (exact->inexact (+ expected-id 1)))
         (= (f64vector-ref sb 255) (exact->inexact (+ expected-id 1))))))

;; Test 1: Tight spin-yield escalation + synchronous interrupt & STW GC liveness
(define (test-antispiral-yield-and-interrupt!)
  (let* ((np (##current-vm-processor-count))
         (n-spinners (max 4 np))
         (gate (make-atomic-fxbox 0))
         (ready (make-atomic-fxbox 0))
         (intr-hits (make-atomic-fxbox 0))
         (t0 (##current-time-point))
         (spinners
          (let loop ((i 0) (acc '()))
            (if (= i n-spinners)
                acc
                (loop (+ i 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (atomic-fxbox-fetch-add! ready 1 (memory-order release))
                           (let spin ((k 0))
                             (if (= (atomic-fxbox-ref gate (memory-order acquire)) 0)
                                 (begin
                                   (thread-yield!)
                                   (spin (+ k 1)))
                                 k)))))
                       acc))))))
    ;; Wait until all spinners are active
    (let wait-ready ()
      (when (< (atomic-fxbox-ref ready (memory-order acquire)) n-spinners)
        (thread-yield!)
        (wait-ready)))
    ;; Deliver synchronous interrupts to every spinning thread + trigger STW GC
    (let round-loop ((r 0))
      (when (< r 4)
        (for-each
         (lambda (th)
           (thread-interrupt!
            th
            (lambda ()
              (atomic-fxbox-fetch-add! intr-hits 1 (memory-order release)))))
         spinners)
        (##gc)
        (round-loop (+ r 1))))
    ;; Release gate and join all spinners
    (atomic-fxbox-set! gate 1 (memory-order release))
    (let ((total-spins
           (let join ((ts spinners) (acc 0))
             (if (null? ts) acc
                 (join (cdr ts) (+ acc (thread-join! (car ts))))))))
      (let ((dt (- (##current-time-point) t0))
            (hits (atomic-fxbox-ref intr-hits (memory-order acquire)))
            (expected-hits (* 4 n-spinners)))
        (when (not (= hits expected-hits))
          (error "interrupt count mismatch" hits expected-hits))
        (when (> dt 8.0)
          (error "spin-yield escalation stall detected" dt))
        (list n-spinners hits total-spins)))))

;; Test 2: Cross-core young nursery + mature movable & still exact SATB soundness
(define (test-exact-satb-cross-core!)
  (let* ((np (##current-vm-processor-count))
         (half (max 2 (quotient np 2)))
         (n-mature 1024)
         (mature-arr (make-vector n-mature #f))
         (retained (make-vector n-mature #f))
         (q (make-lf-queue))
         (dq (make-ws-deque 512))
         (msgs-per-prod 1500)
         (total-msgs (* half msgs-per-prod)))
    ;; Populate mature movable + mature still graph and promote to old-gen
    (let init ((i 0))
      (when (< i n-mature)
        (vector-set! mature-arr i (make-mature-node i))
        (init (+ i 1))))
    (##gc)
    (##gc)
    ;; Run cross-core young producer/consumer pipeline concurrently with mature
    ;; slot overwriting (moving mature pointers into `retained` so SATB must keep
    ;; every live snapshot object intact across concurrent major GC cycles)
    (let* ((consumers
            (let spawn ((c 0) (acc '()))
              (if (= c half)
                  acc
                  (spawn (+ c 1)
                         (cons
                          (thread-start!
                           (make-thread
                            (lambda ()
                              (let loop ((got 0) (cs 0) (spins 0))
                                (if (= got msgs-per-prod)
                                    cs
                                    (call-with-values
                                        (lambda () (lf-queue-try-dequeue! q))
                                      (lambda (ok? item)
                                        (if ok?
                                            (let ((v0 (vector-ref item 0))
                                                  (sub (vector-ref item 1)))
                                              (loop (+ got 1)
                                                    (+ cs v0 (vector-ref sub 0))
                                                    0))
                                            (if (< spins 16)
                                                (loop got cs (+ spins 1))
                                                (begin
                                                  (thread-yield!)
                                                  (loop got cs 0)))))))))))
                          acc)))))
           (producers
            (let spawn ((p 0) (acc '()))
              (if (= p half)
                  acc
                  (spawn (+ p 1)
                         (cons
                          (thread-start!
                           (make-thread
                            (lambda ()
                              (let loop ((m 0))
                                (when (< m msgs-per-prod)
                                  ;; Allocate fresh cross-core young vectors + churn
                                  (let* ((tag (+ (* p msgs-per-prod) m))
                                         (young-sub (vector tag (+ tag 1) (+ tag 2) (+ tag 3)))
                                         (msg (vector tag young-sub (make-vector 6 tag))))
                                    (lf-queue-enqueue! q msg))
                                  (loop (+ m 1)))))))
                          acc)))))
           ;; Owner thread concurrently overwrites mature-arr slots while moving
           ;; the original mature movable+still nodes into `retained` + ws-deque
           (mutator
            (thread-start!
             (make-thread
              (lambda ()
                (let loop ((i 0))
                  (when (< i n-mature)
                    (let ((old-node (vector-ref mature-arr i)))
                      ;; Overwrite mature slot with fresh young vector (triggers SATB)
                      (vector-set! mature-arr i (vector i 'replaced))
                      ;; Push/pop through ws-deque (exercises ws-deque-try-pop! SATB)
                      (ws-deque-push! dq old-node)
                      (call-with-values (lambda () (ws-deque-try-pop! dq))
                        (lambda (ok? popped)
                          (when (not ok?) (error "ws-deque owner pop failed"))
                          (vector-set! retained i popped))))
                    (when (= (modulo i 256) 255)
                      (##gc))
                    (loop (+ i 1)))))))))
      (for-each thread-join! producers)
      (let ((cs-sum
             (let join ((cs consumers) (acc 0))
               (if (null? cs) acc
                   (join (cdr cs) (+ acc (thread-join! (car cs))))))))
        (thread-join! mutator)
        ;; Force full GC sweep and verify EVERY retained mature movable + still node
        (##gc)
        (##gc)
        (let check ((i 0))
          (when (< i n-mature)
            (when (not (verify-mature-node (vector-ref retained i) i))
              (error "mature SATB corruption detected at index" i))
            (check (+ i 1))))
        (let ((expected-cs (* total-msgs (- total-msgs 1))))
          ;; Sum_{k=0..total-msgs-1} (k + k) = total-msgs * (total-msgs - 1)
          (when (not (= cs-sum expected-cs))
            (error "cross-core young queue checksum mismatch" cs-sum expected-cs)))
        (list total-msgs n-mature)))))

;; Test 3: Direct real-time clock conversion precision & concurrent monotonicity
(define (test-direct-realtime-clock!)
  (let* ((np (##current-vm-processor-count))
         (n-threads (max 4 np))
         (iters 4000)
         (ref-sec (time->seconds (current-time)))
         (threads
          (let spawn ((i 0) (acc '()))
            (if (= i n-threads)
                acc
                (spawn (+ i 1)
                       (cons
                        (thread-start!
                         (make-thread
                          (lambda ()
                            (let ((t-first (##current-time-point)))
                              (let loop ((k 0) (prev t-first) (ok-count 0))
                                (if (= k iters)
                                    (let ((t-last (##current-time-point)))
                                      (if (and (flonum? t-first)
                                               (flonum? t-last)
                                               (> t-first 1.5e9)
                                               (>= t-last (- t-first 1.0))
                                               (< (abs (- t-first ref-sec)) 10.0)
                                               (= ok-count iters))
                                          ok-count
                                          (error "clock sanity failure" t-first t-last ref-sec ok-count)))
                                    (let ((now (##current-time-point)))
                                      (if (and (flonum? now) (> now 1.5e9) (>= now (- prev 1.0)))
                                          (loop (+ k 1) now (+ ok-count 1))
                                          (error "clock regression" prev now)))))))))
                        acc))))))
    (let join ((ts threads) (acc 0))
      (if (null? ts) acc
          (join (cdr ts) (+ acc (thread-join! (car ts))))))))

(let* ((r1 (test-antispiral-yield-and-interrupt!))
       (r2 (test-exact-satb-cross-core!))
       (r3 (test-direct-realtime-clock!)))
  (println "ANTISPIRAL-YIELD-EXACT-SATB-TIME-SMP-PASS"
           " procs=" (##current-vm-processor-count)
           " yield_intr=" r1
           " satb=" r2
           " clock_reads=" r3))
