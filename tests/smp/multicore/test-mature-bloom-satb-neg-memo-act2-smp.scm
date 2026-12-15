;;; Adversarial multicore stress test for:
;;;   1. Single-source Bloom-gated mature radix probe (`mature_radix_lookup_bloom_ro`)
;;;      across SATB filtering, complete-chunk mature-miss scanning (act 1 & 2),
;;;      and mark source-miss resolution.
;;;   2. Unified evacuating young-source MRU bypass and concurrent-major skip
;;;      decisions (`act == 2` strong-black and weak-traversal paths) ensuring
;;;      evacuating mature objects are never falsely skipped.
;;;   3. Per-processor SATB seen-table mature negative memoization + epoch-reset
;;;      isolation across interleaved peer local-nursery GCs and multiple major
;;;      epochs.
;;;   4. Staged SATB pre-filter in lock-free concurrent queues and work-stealing
;;;      deques (`lf-queue-try-dequeue!`, `ws-deque-try-pop!`).

(import (srfi 230)
        (gambit concurrent))

(define (make-mature-payload id tag)
  (let ((still (make-u8vector 4096 (bitwise-and (+ id tag) 255)))
        (inner (vector id tag (* id 17) (+ tag 31))))
    (vector 'mature-node id tag inner still)))

(define (verify-mature-payload obj expected-id expected-tag)
  (and (vector? obj)
       (= (vector-length obj) 5)
       (eq? (vector-ref obj 0) 'mature-node)
       (= (vector-ref obj 1) expected-id)
       (= (vector-ref obj 2) expected-tag)
       (let ((inner (vector-ref obj 3))
             (still (vector-ref obj 4)))
         (and (vector? inner)
              (= (vector-ref inner 0) expected-id)
              (= (vector-ref inner 1) expected-tag)
              (= (vector-ref inner 2) (* expected-id 17))
              (= (vector-ref inner 3) (+ expected-tag 31))
              (u8vector? still)
              (= (u8vector-length still) 4096)
              (= (u8vector-ref still 0) (bitwise-and (+ expected-id expected-tag) 255))
              (= (u8vector-ref still 4095) (bitwise-and (+ expected-id expected-tag) 255))))))

;;; Phase 1: Multi-core lf-queue & ws-deque mixed young + mature + still SATB
;;; pipeline exercising staged pre-filter, negative mature memoization, and
;;; peer local-nursery reallocation across concurrent major epochs.
(define (run-phase-1 n-workers)
  (let* ((q (make-lf-queue))
         (dq (make-ws-deque 1024))
         (shared-mature (make-vector 64 #f))
         (shared-still (make-vector 32 #f))
         (n-items 2000)
         (done (make-atomic-fxbox 0))
         (errors (make-atomic-fxbox 0)))
    (let init-m ((i 0))
      (when (< i 64)
        (vector-set! shared-mature i (make-mature-payload i 101))
        (init-m (+ i 1))))
    (let init-s ((i 0))
      (when (< i 32)
        (let ((u (make-u8vector 8192 (bitwise-and (+ i 7) 255))))
          (vector-set! shared-still i u))
        (init-s (+ i 1))))
    ;; Promote shared-mature and shared-still to old generation
    (##gc)
    (##gc)

    ;; Spawn cross-core producers + consumers + local-nursery churners
    (let* ((half (max 1 (quotient n-workers 2)))
           (prods
            (let lp ((w 0) (acc '()))
              (if (= w half) acc
                  (lp (+ w 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let loop ((i 0))
                             (when (< i n-items)
                               ;; Mix brand-new cross-core young vectors, repeated mature nodes,
                               ;; and mature still vectors in the same lock-free queue.
                               (let* ((m (vector-ref shared-mature (bitwise-and (+ i w) 63)))
                                      (s (vector-ref shared-still (bitwise-and (+ i w) 31)))
                                      (young-msg (vector 'msg w i m s (make-vector 6 i))))
                                 (lf-queue-enqueue! q young-msg)
                                 (when (= (bitwise-and i 7) 0)
                                   (lf-queue-enqueue! q m))
                                 (when (= (bitwise-and i 15) 0)
                                   (lf-queue-enqueue! q s))
                                 ;; Trigger local nursery pressure on producer core
                                 (let ((tmp (make-vector 64 i)))
                                   (when (not (= (vector-ref tmp 0) i))
                                     (atomic-fxbox+/fetch! errors 1 (memory-order relaxed)))))
                               (loop (+ i 1)))))))
                       acc)))))
           (cons-target (+ (* half n-items)
                           (* half (quotient (+ n-items 7) 8))
                           (* half (quotient (+ n-items 15) 16))))
           (consumers
            (let lp ((w 0) (acc '()))
              (if (= w half) acc
                  (lp (+ w 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let loop ((spins 0))
                             (when (< (atomic-fxbox-ref done (memory-order acquire)) cons-target)
                               (call-with-values
                                   (lambda () (lf-queue-try-dequeue! q))
                                 (lambda (ok? item)
                                   (if ok?
                                       (begin
                                         (cond
                                           ((u8vector? item)
                                            (when (not (= (u8vector-length item) 8192))
                                              (atomic-fxbox+/fetch! errors 1 (memory-order relaxed))))
                                           ((and (vector? item) (eq? (vector-ref item 0) 'mature-node))
                                            (when (not (verify-mature-payload item (vector-ref item 1) 101))
                                              (atomic-fxbox+/fetch! errors 1 (memory-order relaxed))))
                                           ((and (vector? item) (eq? (vector-ref item 0) 'msg))
                                            (let ((m (vector-ref item 3))
                                                  (s (vector-ref item 4)))
                                              (when (or (not (verify-mature-payload m (vector-ref m 1) 101))
                                                        (not (u8vector? s))
                                                        (not (= (u8vector-length s) 8192)))
                                                (atomic-fxbox+/fetch! errors 1 (memory-order relaxed)))))
                                           (else
                                            (atomic-fxbox+/fetch! errors 1 (memory-order relaxed))))
                                         (atomic-fxbox+/fetch! done 1 (memory-order release))
                                         (loop 0))
                                       (begin
                                         (when (> spins 16) (thread-yield!))
                                         (loop (+ spins 1)))))))))))
                       acc)))))
           ;; Owner ws-deque push/pop cycling mature + young payloads under SATB
           (dq-ok
            (let dloop ((k 0))
              (if (= k 512)
                  #t
                  (let ((m (vector-ref shared-mature (bitwise-and k 63))))
                    (ws-deque-push! dq m)
                    (ws-deque-push! dq (vector 'young-dq k m))
                    (call-with-values (lambda () (ws-deque-try-pop! dq))
                      (lambda (ok1 v1)
                        (call-with-values (lambda () (ws-deque-try-pop! dq))
                          (lambda (ok2 v2)
                            (if (and ok1 ok2
                                     (vector? v1) (eq? (vector-ref v1 0) 'young-dq)
                                     (verify-mature-payload v2 (bitwise-and k 63) 101))
                                (dloop (+ k 1))
                                #f))))))))))
      (for-each thread-join! prods)
      (for-each thread-join! consumers)
      ;; Force major cycle completion and re-verify all mature payloads survived
      (##gc)
      (let chk ((i 0))
        (when (< i 64)
          (when (not (verify-mature-payload (vector-ref shared-mature i) i 101))
            (atomic-fxbox+/fetch! errors 1 (memory-order relaxed)))
          (chk (+ i 1))))
      (and dq-ok
           (= (atomic-fxbox-ref done (memory-order acquire)) cons-target)
           (= (atomic-fxbox-ref errors (memory-order acquire)) 0)))))

;;; Phase 2: Heavy old-gen ring churn + repeated overwrites of already-marked
;;; mature objects + weak-key tables across concurrent major/minor transitions,
;;; exercising act == 2 young-source bypass & weak-traversal skip decisions.
(define (run-phase-2 n-workers)
  (let* ((ring-len 512)
         (rings (make-vector n-workers #f))
         (weak-tbls (make-vector n-workers #f))
         (anchor-keys (make-vector n-workers #f))
         (errors (make-atomic-fxbox 0)))
    (let init ((w 0))
      (when (< w n-workers)
        (let ((r (make-vector ring-len #f))
              (wt (make-table weak-keys: #t test: eq?))
              (ak (make-vector 32 #f)))
          (let lp ((i 0))
            (when (< i ring-len)
              (vector-set! r i (make-mature-payload (+ (* w 1000) i) 202))
              (lp (+ i 1))))
          (let lp2 ((j 0))
            (when (< j 32)
              (let ((k (vector 'weak-anchor w j)))
                (vector-set! ak j k)
                (table-set! wt k (+ (* w 100) j)))
              (lp2 (+ j 1))))
          (vector-set! rings w r)
          (vector-set! weak-tbls w wt)
          (vector-set! anchor-keys w ak))
        (init (+ w 1))))
    ;; Promote all rings, weak tables, and anchor keys into mature sections
    (##gc)
    (##gc)

    (let ((threads
           (let sp ((w 0) (acc '()))
             (if (= w n-workers) acc
                 (sp (+ w 1)
                     (cons
                      (thread-start!
                       (make-thread
                        (lambda ()
                          (let ((r (vector-ref rings w))
                                (wt (vector-ref weak-tbls w))
                                (ak (vector-ref anchor-keys w)))
                            (let loop ((iter 0))
                              (when (< iter 4000)
                                (let* ((slot (bitwise-and iter (- ring-len 1)))
                                       (old (vector-ref r slot)))
                                  ;; Repeatedly overwrite mature slots with both young and
                                  ;; previously-promoted mature objects to hit seen-table
                                  ;; positive and negative mature memoization paths.
                                  (if (= (bitwise-and iter 3) 0)
                                      (vector-set! r slot (vector 'young-rep w iter old))
                                      (vector-set! r slot (vector-ref r (bitwise-and (+ slot 17) (- ring-len 1)))))
                                  ;; Transient weak entries mixed with anchored mature keys
                                  (when (= (bitwise-and iter 31) 0)
                                    (table-set! wt (vector 'ephemeral w iter) iter)
                                    (let* ((aj (bitwise-and (quotient iter 32) 31))
                                           (v (table-ref wt (vector-ref ak aj) #f)))
                                      (when (not (eqv? v (+ (* w 100) aj)))
                                        (atomic-fxbox+/fetch! errors 1 (memory-order relaxed)))))
                                  ;; Periodic allocation burst to drive minor GCs during major marking
                                  (when (= (bitwise-and iter 63) 0)
                                    (let ((burst (make-vector 256 iter)))
                                      (when (not (= (vector-ref burst 255) iter))
                                        (atomic-fxbox+/fetch! errors 1 (memory-order relaxed))))))
                                (loop (+ iter 1))))
                            ;; Verify all anchored weak-table entries survived
                            (let chk ((j 0))
                              (when (< j 32)
                                (let ((v (table-ref wt (vector-ref ak j) #f)))
                                  (when (not (eqv? v (+ (* w 100) j)))
                                    (atomic-fxbox+/fetch! errors 1 (memory-order relaxed))))
                                (chk (+ j 1))))))))
                      acc))))))
      (for-each thread-join! threads)
      (##gc)
      ;; Post-GC final weak-anchor survival verification
      (let chk-w ((w 0))
        (when (< w n-workers)
          (let ((wt (vector-ref weak-tbls w))
                (ak (vector-ref anchor-keys w)))
            (let chk-j ((j 0))
              (when (< j 32)
                (when (not (eqv? (table-ref wt (vector-ref ak j) #f) (+ (* w 100) j)))
                  (atomic-fxbox+/fetch! errors 1 (memory-order relaxed)))
                (chk-j (+ j 1)))))
          (chk-w (+ w 1))))
      (= (atomic-fxbox-ref errors (memory-order acquire)) 0))))

(let* ((np (max 2 (##current-vm-processor-count)))
       (p1 (run-phase-1 (min 12 np)))
       (p2 (run-phase-2 (min 12 np))))
  (if (and p1 p2)
      (begin
        (println "MATURE_BLOOM_SATB_NEG_MEMO_ACT2_SMP_PASS processors=" np)
        (exit 0))
      (begin
        (println "MATURE_BLOOM_SATB_NEG_MEMO_ACT2_SMP_FAIL p1=" p1 " p2=" p2)
        (exit 1))))
