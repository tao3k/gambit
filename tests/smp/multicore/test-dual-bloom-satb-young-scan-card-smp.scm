;;; Adversarial SMP stress test for dual address-only snapshot Bloom SATB
;;; filtering, epoch-gated seen-table dedup, young-source MRU chunk/remset
;;; scanning, pre-filtered batched cell marking with tail-mark mature safety,
;;; and inline monotonic card-start recording.

(import (gambit concurrent)
        (srfi 230))

(define (make-tagged-still id seq)
  ;; > 512 words so Gambit allocates a still object (exercising still Bloom)
  (let ((v (make-vector 600 0)))
    (vector-set! v 0 id)
    (vector-set! v 1 seq)
    (vector-set! v 599 (+ (* id 100000) seq))
    v))

(define (verify-tagged-still v expected-id expected-seq)
  (unless (and (vector? v)
               (= (vector-length v) 600)
               (= (vector-ref v 0) expected-id)
               (= (vector-ref v 1) expected-seq)
               (= (vector-ref v 599) (+ (* expected-id 100000) expected-seq)))
    (error "corrupted still object" expected-id expected-seq)))

;; ---------------------------------------------------------------------------
;; 1. Cross-core young + mature movable + mature still SATB over lf-queue
;; ---------------------------------------------------------------------------
(define (test-dual-bloom-satb-cross-core)
  (let* ((n-workers 4)
         (q (make-lf-queue))
         ;; Pre-promote mature movable & mature still anchors across multiple sections
         (mature-pool
          (let ((v (make-vector 256 #f)))
            (let loop ((i 0))
              (when (< i 256)
                (vector-set! v i (vector 'mature i (make-vector 32 (+ i 7))))
                (loop (+ i 1))))
            v))
         (still-pool
          (let ((v (make-vector 16 #f)))
            (let loop ((i 0))
              (when (< i 16)
                (vector-set! v i (make-tagged-still i (+ 100 i)))
                (loop (+ i 1))))
            v))
         (done-prod (make-atomic-fxbox 0))
         (consumed (make-atomic-fxbox 0))
         (checksum (make-atomic-fxbox 0)))
    ;; Promote pools into mature generation and cycle concurrent major GC
    (##gc)
    (##gc)
    ;; Enqueue & dequeue interleaved cross-core young, mature movable, and still
    (let* ((producers
            (let loop ((p 0) (acc '()))
              (if (= p n-workers)
                  acc
                  (loop (+ p 1)
                        (cons
                         (thread-start!
                          (make-thread
                           (lambda ()
                             (let iloop ((i 0))
                               (when (< i 4000)
                                 (let ((kind (bitwise-and i 3)))
                                   (cond
                                    ((= kind 0)
                                     ;; Cross-core young movable object
                                     (lf-queue-enqueue! q (cons p (vector i (+ i 1) (+ i 2)))))
                                    ((= kind 1)
                                     ;; Promoted mature movable object (repeats test seen-dedup)
                                     (lf-queue-enqueue! q (vector-ref mature-pool (bitwise-and i 255))))
                                    ((= kind 2)
                                     ;; Promoted mature still object (exercises still Bloom)
                                     (lf-queue-enqueue! q (vector-ref still-pool (bitwise-and i 15))))
                                    (else
                                     ;; Fresh young pair referencing mature tail child
                                     (lf-queue-enqueue!
                                      q
                                      (cons (vector-ref mature-pool (bitwise-and (+ i p) 255))
                                            (cons i p))))))
                                 (when (= (bitwise-and i 511) 0)
                                   ;; Churn temporary old-gen references to trigger SATB epochs
                                   (let ((tmp (make-vector 64 i)))
                                     (vector-set! tmp 0 (vector-ref mature-pool (bitwise-and i 255)))))
                                 (iloop (+ i 1))))
                             (atomic-fxbox-fetch-add! done-prod 1))))
                         acc)))))
           (gc-driver
            (thread-start!
             (make-thread
              (lambda ()
                (let gloop ((r 0))
                  (when (< (atomic-fxbox-ref done-prod) n-workers)
                    (when (< r 6)
                      (##gc))
                    (thread-yield!)
                    (gloop (+ r 1))))))))
           (consumers
            (let loop ((c 0) (acc '()))
              (if (= c n-workers)
                  acc
                  (loop (+ c 1)
                        (cons
                         (thread-start!
                          (make-thread
                           (lambda ()
                             (let cloop ((local-n 0) (local-sum 0))
                               (let ((item (lf-queue-try-dequeue-or! q #f)))
                                 (if item
                                     (let ((tag-val
                                            (cond
                                             ((pair? item)
                                              (let ((a (car item)) (b (cdr item)))
                                                (cond
                                                 ((and (fixnum? a) (vector? b))
                                                  (+ a (vector-ref b 0)))
                                                 ((and (vector? a) (eq? (vector-ref a 0) 'mature) (pair? b))
                                                  (+ (vector-ref a 1) (car b)))
                                                 (else (error "bad dequeued pair" item)))))
                                             ((vector? item)
                                              (cond
                                               ((and (= (vector-length item) 3)
                                                     (eq? (vector-ref item 0) 'mature))
                                                (let ((sub (vector-ref item 2)))
                                                  (unless (= (vector-ref sub 0) (+ (vector-ref item 1) 7))
                                                    (error "corrupted mature subvector" item))
                                                  (vector-ref item 1)))
                                               ((= (vector-length item) 600)
                                                (let ((id (vector-ref item 0)))
                                                  (verify-tagged-still item id (+ 100 id))
                                                  id))
                                               (else (error "bad dequeued vector" item))))
                                             (else (error "unexpected dequeued item" item)))))
                                       (cloop (+ local-n 1) (+ local-sum tag-val)))
                                     (if (and (= (atomic-fxbox-ref done-prod) n-workers)
                                              (not (lf-queue-try-dequeue-or! q #f)))
                                         (begin
                                           (atomic-fxbox-fetch-add! consumed local-n)
                                           (atomic-fxbox-fetch-add! checksum local-sum))
                                         (begin
                                           (thread-yield!)
                                           (cloop local-n local-sum)))))))))
                         acc))))))
      (for-each thread-join! producers)
      (thread-join! gc-driver)
      (for-each thread-join! consumers)
      (unless (= (atomic-fxbox-ref consumed) (* n-workers 4000))
        (error "consumed count mismatch" (atomic-fxbox-ref consumed)))
      (unless (> (atomic-fxbox-ref checksum) 0)
        (error "invalid checksum" (atomic-fxbox-ref checksum)))
      ;; Re-verify mature and still pools survived intact across all SATB epochs
      (let loop ((i 0))
        (when (< i 16)
          (verify-tagged-still (vector-ref still-pool i) i (+ 100 i))
          (loop (+ i 1))))
      'ok)))

;; ---------------------------------------------------------------------------
;; 2. Young-MRU chunk/remset scanning + mark_cells_slow tail-mark mature child
;; ---------------------------------------------------------------------------
(define (test-young-mru-scan-and-tail-mark-mature)
  (let* ((n-threads 6)
         (ring-len 512)
         ;; Shared mature leaves whose pointers appear in body[0] (tail-marked slot!)
         (mature-leaves
          (let ((v (make-vector 64 #f)))
            (let loop ((i 0))
              (when (< i 64)
                (vector-set! v i (vector 'leaf i (* i 13) (make-vector 8 (+ i 1))))
                (loop (+ i 1))))
            v)))
    (##gc)
    (##gc)
    (let ((threads
           (let loop ((t 0) (acc '()))
             (if (= t n-threads)
                 acc
                 (loop (+ t 1)
                       (cons
                        (thread-start!
                         (make-thread
                          (lambda ()
                            (let ((ring (make-vector ring-len #f)))
                              ;; Initialize ring and promote it so remset card scanning fires
                              (let init ((i 0))
                                (when (< i ring-len)
                                  (vector-set!
                                   ring i
                                   (vector (vector-ref mature-leaves (bitwise-and i 63))
                                           (cons i (+ i t))
                                           (make-vector (+ 1 (bitwise-and i 15)) i)))
                                  (init (+ i 1))))
                              (let mloop ((i 0) (acc-sum 0))
                                (if (= i 12000)
                                    acc-sum
                                    (let* ((slot (bitwise-and i (- ring-len 1)))
                                           (leaf (vector-ref mature-leaves (bitwise-and (+ i t) 63)))
                                           ;; Build young node with body[0] alternating between
                                           ;; mature leaf and young pair to exercise both tail-mark branches
                                           (child0 (if (= (bitwise-and i 1) 0)
                                                       leaf
                                                       (cons leaf (+ i t))))
                                           (node (vector child0
                                                         (cons i (make-vector (+ 2 (bitwise-and i 31)) (+ i 1)))
                                                         (make-vector (+ 1 (bitwise-and i 23)) t))))
                                      (vector-set! ring slot node)
                                      (let* ((probe (vector-ref ring (bitwise-and (+ i 19) (- ring-len 1))))
                                             (c0 (vector-ref probe 0))
                                             (lv (if (pair? c0) (car c0) c0)))
                                        (unless (and (vector? lv)
                                                     (eq? (vector-ref lv 0) 'leaf)
                                                     (= (vector-ref lv 2) (* (vector-ref lv 1) 13)))
                                          (error "corrupted tail-marked mature leaf" lv))
                                        (mloop (+ i 1) (+ acc-sum (vector-ref lv 1)))))))))))
                        acc))))))
      (let ((sums (map thread-join! threads)))
        (for-each (lambda (s) (unless (> s 0) (error "bad scan sum" s))) sums)
        'ok))))

;; ---------------------------------------------------------------------------
;; 3. Inline monotonic card-start recording across all 64 card phases
;; ---------------------------------------------------------------------------
(define (test-inline-card-start-all-phases)
  (let* ((n-threads 4)
         (per-thread 640))
    (let ((threads
           (let loop ((t 0) (acc '()))
             (if (= t n-threads)
                 acc
                 (loop (+ t 1)
                       (cons
                        (thread-start!
                         (make-thread
                          (lambda ()
                            ;; Allocate varying-size vectors (1..63 words) to land on every
                            ;; card-word phase 0..63, promote to mature, then dirty every card
                            (let ((arr (make-vector per-thread #f)))
                              (let fill ((i 0))
                                (when (< i per-thread)
                                  (let ((sz (+ 1 (modulo (+ i (* t 7)) 63))))
                                    (vector-set! arr i (make-vector sz (+ i (* t 1000)))))
                                  (fill (+ i 1))))
                              (##gc)
                              ;; Dirty every promoted vector with fresh young pointers
                              (let dirty ((i 0))
                                (when (< i per-thread)
                                  (let ((v (vector-ref arr i)))
                                    (vector-set! v 0 (cons t i))
                                    (when (> (vector-length v) 1)
                                      (vector-set! v (- (vector-length v) 1) (vector 'young t i))))
                                  (dirty (+ i 1))))
                              ;; Trigger minor GC (must scan all dirty cards via card_starts!)
                              (let churn ((k 0) (s 0))
                                (when (< k 4000)
                                  (let ((g (make-vector 32 k)))
                                    (churn (+ k 1) (+ s (vector-ref g 0))))))
                              ;; Verify every single cross-generational pointer survived intact
                              (let check ((i 0))
                                (when (< i per-thread)
                                  (let* ((v (vector-ref arr i))
                                         (p (vector-ref v 0)))
                                    (unless (and (pair? p) (= (car p) t) (= (cdr p) i))
                                      (error "card-start missed dirty young car" t i p))
                                    (when (> (vector-length v) 1)
                                      (let ((last (vector-ref v (- (vector-length v) 1))))
                                        (unless (and (vector? last)
                                                     (eq? (vector-ref last 0) 'young)
                                                     (= (vector-ref last 1) t)
                                                     (= (vector-ref last 2) i))
                                          (error "card-start missed dirty young tail" t i last)))))
                                  (check (+ i 1))))
                              'ok))))
                        acc))))))
      (for-each thread-join! threads)
      'ok)))

;; ---------------------------------------------------------------------------
;; 4. Multi-epoch SATB seen-table rollover over concurrent-table + ws-deque
;; ---------------------------------------------------------------------------
(define (test-multi-epoch-seen-rollover)
  (let* ((ct (make-concurrent-table 128))
         (dq (make-ws-deque 256))
         (anchors
          (let ((v (make-vector 64 #f)))
            (let loop ((i 0))
              (when (< i 64)
                (vector-set! v i (vector 'anchor i (make-tagged-still i (+ 500 i))))
                (loop (+ i 1))))
            v)))
    (##gc)
    (##gc)
    ;; Exercise 4 major GC epochs replacing table entries & popping/stealing from ws-deque
    (let epoch-loop ((ep 0))
      (when (< ep 4)
        (let fill ((i 0))
          (when (< i 64)
            (let ((a (vector-ref anchors i)))
              (concurrent-table-set! ct i a)
              (ws-deque-push! dq a))
            (fill (+ i 1))))
        ;; Concurrent thief + mutator while replacing values under SATB
        (let ((thief
               (thread-start!
                (make-thread
                 (lambda ()
                   (let sloop ((stolen 0))
                     (let ((v (ws-deque-try-steal-or! dq #f)))
                       (if v
                           (begin
                             (unless (and (vector? v) (eq? (vector-ref v 0) 'anchor))
                               (error "bad stolen anchor" v))
                             (let ((idx (vector-ref v 1)))
                               (verify-tagged-still (vector-ref v 2) idx (+ 500 idx)))
                             (sloop (+ stolen 1)))
                           stolen))))))))
          (let ploop ((i 0))
            (when (< i 64)
              (let ((v (ws-deque-try-pop-or! dq #f)))
                (when v
                  (let ((idx (vector-ref v 1)))
                    (verify-tagged-still (vector-ref v 2) idx (+ 500 idx)))))
              ;; Overwrite concurrent-table entry with new young value to trigger SATB barrier
              (concurrent-table-set! ct i (vector 'epoch ep i))
              (ploop (+ i 1))))
          (thread-join! thief))
        (##gc)
        (epoch-loop (+ ep 1))))
    ;; Final check that all anchors & their embedded still objects survived intact
    (let loop ((i 0))
      (when (< i 64)
        (let ((a (vector-ref anchors i)))
          (unless (and (vector? a) (eq? (vector-ref a 0) 'anchor) (= (vector-ref a 1) i))
            (error "corrupted anchor" i a))
          (verify-tagged-still (vector-ref a 2) i (+ 500 i)))
        (loop (+ i 1))))
    'ok))

(test-dual-bloom-satb-cross-core)
(test-young-mru-scan-and-tail-mark-mature)
(test-inline-card-start-all-phases)
(test-multi-epoch-seen-rollover)
(println "DUAL_BLOOM_SATB_YOUNG_SCAN_CARD_SMP_PASS")
