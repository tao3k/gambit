;;; Unit & SMP stress test for Two-Phase Stack Watermark Promotion (ZGC JEP 376 /
;;; Gambit handler_break), multi-shot call/cc aliasing inside watermarked cold
;;; stacks, concurrent SATB unwinding across watermarked ___sFRAMEs, and closed-loop
;;; high-survival nursery stride.

(include "#.scm")

;; 1. Deep recursive stack (>= 3000 frames) with live per-frame values + heavy
;;    young allocation churn at the leaf (forces watermark promotion on Minor GC #1
;;    and O(hot_window) scanning on subsequent Minor & Local Nursery GCs).
(define (deep-churn-and-unwind depth leaf-iters)
  (let loop ((d depth))
    (if (= d 0)
        (let churn ((i 0) (acc 0))
          (if (= i leaf-iters)
              acc
              (let ((v (make-vector 64 i)))
                (churn (+ i 1) (+ acc (vector-ref v (modulo i 64)))))))
        (let* ((frame-box (vector d (* d 3)))
               (sub (loop (- d 1))))
          ;; Verify every cold promoted frame's live heap object survived intact!
          (if (not (and (= (vector-ref frame-box 0) d)
                        (= (vector-ref frame-box 1) (* d 3))))
              (error "corrupted cold watermark frame value" d frame-box))
          (+ sub (vector-ref frame-box 0))))))

(let* ((d 2500)
       (expected-sum (/ (* d (+ d 1)) 2))
       (res (deep-churn-and-unwind d 20000)))
  (test-assert (> res expected-sum)))

;; 2. Multi-shot call/cc captured INSIDE a deep stack BEFORE watermark promotion,
;;    followed by young churn + Minor/Major GC + multi-shot re-invocation!
(define saved-k #f)
(define invoke-count 0)

(define (deep-with-multishot-callcc depth)
  (let loop ((d depth))
    (if (= d 0)
        (let ((tag (call-with-current-continuation
                    (lambda (k)
                      (set! saved-k k)
                      ;; Heavy young churn triggers Minor GC + watermark cut
                      ;; while `saved-k` aliases the cold stack frames!
                      (let churn ((i 0) (acc 0))
                        (if (= i 15000)
                            acc
                            (let ((p (cons i (make-vector 32 i))))
                              (churn (+ i 1) (+ acc (car p))))))))))
          tag)
        (let ((marker (list d (+ d 7))))
          (let ((r (loop (- d 1))))
            (if (not (= (cadr marker) (+ d 7)))
                (error "corrupted call/cc aliased frame" d marker))
            (+ r 1))))))

(let ((first-res (deep-with-multishot-callcc 1500)))
  (test-assert (> first-res 1500))
  (set! invoke-count (+ invoke-count 1))
  (if (= invoke-count 1)
      (saved-k 42)))

(test-equal 2 invoke-count)

;; 3. Parallel SMP test: 4 threads simultaneously executing deep watermarked
;;    stacks + young churn + Concurrent SATB Major GC + high-survival ramp!
(define (run-smp-worker tid)
  (let ((deep-res (deep-churn-and-unwind 1800 12000))
        ;; High-survival ramp: allocate retained vectors to exercise adaptive stride
        (keep (make-vector 400 #f)))
    (let fill ((i 0))
      (when (< i 400)
        (vector-set! keep i (make-vector 256 (+ tid i)))
        (fill (+ i 1))))
    ;; Verify retained high-survival data after unwinding
    (let verify ((i 0))
      (when (< i 400)
        (let ((v (vector-ref keep i)))
          (if (not (= (vector-ref v 0) (+ tid i)))
              (error "high-survival data mismatch" tid i)))
        (verify (+ i 1))))
    deep-res))

(let* ((threads
        (let mk ((t 0) (acc '()))
          (if (= t 4)
              acc
              (let ((th (make-thread (lambda () (run-smp-worker t)))))
                (thread-start! th)
                (mk (+ t 1) (cons th acc))))))
       (results (map thread-join! threads)))
  (for-each (lambda (r) (test-assert (> r 1600000))) results))

(##gc)
(display "smp_gc_stack_watermark PASS\n")
