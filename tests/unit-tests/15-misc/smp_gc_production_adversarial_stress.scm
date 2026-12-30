;;; Adversarial SMP x Generational GC production bug-hunting & architecture test:
;;;   1. Per-Window Escape Isolation & Self-Healing Zero-STW Local Nursery:
;;;      4 worker threads interleave cross-thread mailbox/shared-vector publishes
;;;      (tainting the current 512 KiB window) with bursts of core-private ephemeral
;;;      allocation AND cross-window mutations into older unpromoted young objects
;;;      ((set-car! older-young-pair fresh-active-window-obj)), verifying zero
;;;      dangling pointers and continuous L2 local nursery self-healing.
;;;   2. Untimed IDLE_PARKED Solo-Mutator Lease:
;;;      Alternates 16 waves of single-thread shared-graph mutation on -:p4 (while
;;;      3 sibling processors sleep in untimed IDLE_PARKED under wb_solo_lease_==1)
;;;      with immediate 8-thread concurrent reader/mutator bursts and timed
;;;      thread-sleep! waves (toq sleepers blocking solo lease), verifying full
;;;      memory-model visibility of relaxed solo stores upon peer wakeup.
;;;   3. Concurrent Yuasa SATB + Sparse Immix EVAC_TRACKED + Continuation Capture
;;;      + Multi-card ##vector-shrink! + Weak eq? Hash Tables + Wills under 4 cores.

(define (assert-true cond label info)
  (if (not cond)
      (error "smp_gc_production_adversarial_stress failure" label info)))

;; Phase 1: Per-window self-healing Zero-STW local nursery + prev-young -> active-window trap.
(define *shared-ring* (make-vector 64 #f))
(define *phase1-errors* (make-vector 4 #f))

(define (run-window-worker tid)
  (let ((older-local-spine (cons 'root 0)))
    (let wave ((w 0))
      (if (< w 24)
          (begin
            ;; 1% shared escape: publish a fresh message into *shared-ring* (taints current window).
            (vector-set! *shared-ring*
                         (+ (* tid 16) (modulo w 16))
                         (vector 'msg tid w (cons tid (* w 17))))
            ;; Allocate > 1.2 MiB of pure core-private ephemeral data across >= 2 window rollovers
            ;; so the worker rotates onto a self-healed 512 KiB window and runs Zero-STW half-flips.
            (let ((sum
                   (let churn ((n 36000) (acc 0))
                     (if (> n 0)
                         (let ((v (make-vector 8 n)))
                           (churn (- n 1) (+ acc (vector-ref v 0))))
                         acc))))
              (if (not (= sum (/ (* 36000 36001) 2)))
                  (vector-set! *phase1-errors* tid (list 'bad-sum w sum))))
            ;; Adversarial cross-window mutation: store a brand-new object from the
            ;; self-healed active window into `older-local-spine` (allocated in an earlier
            ;; young/mature section) WITHOUT touching any shared global, then churn another
            ;; 600 KiB to try to trick local_nursery_collect into reclaiming the target!
            (let ((fresh-leaf (cons (+ (* tid 1000) w) (make-string 12 #\x))))
              (set-cdr! older-local-spine (cons fresh-leaf (cdr older-local-spine)))
              (let churn2 ((n 20000) (acc 0))
                (if (> n 0)
                    (let ((p (cons n acc)))
                      (churn2 (- n 1) (car p)))))
              (let ((head-leaf (car (cdr older-local-spine))))
                (if (not (and (pair? head-leaf)
                              (= (car head-leaf) (+ (* tid 1000) w))
                              (= (string-length (cdr head-leaf)) 12)))
                    (vector-set! *phase1-errors* tid (list 'corrupt-cross-window w head-leaf)))))
            (wave (+ w 1)))))
    ;; Verify entire older-local-spine chain remained 100% intact.
    (let verify-spine ((cur (cdr older-local-spine)) (expect 23))
      (if (>= expect 0)
          (begin
            (if (not (and (pair? cur)
                          (pair? (car cur))
                          (= (car (car cur)) (+ (* tid 1000) expect))))
                (vector-set! *phase1-errors* tid (list 'spine-mismatch expect)))
            (verify-spine (cdr cur) (- expect 1)))))))

(let ((ts (map (lambda (tid)
                 (thread-start! (make-thread (lambda () (run-window-worker tid)))))
               '(0 1 2 3))))
  (for-each thread-join! ts))

(let check-p1 ((i 0))
  (if (< i 4)
      (begin
        (assert-true (not (vector-ref *phase1-errors* i))
                     'phase1-worker
                     (vector-ref *phase1-errors* i))
        (check-p1 (+ i 1)))))

;; Phase 2: Solo-Mutator Lease acquire -> relaxed graph build -> multi-core fanout -> re-park.
(define *solo-graph* (make-vector 128 #f))
(##gc)

;; Let sibling cores settle into untimed IDLE_PARKED.
(let settle ((n 25000))
  (if (> n 0)
      (begin (cons n n) (settle (- n 1)))))

(let solo-wave ((w 0))
  (if (< w 14)
      (begin
        ;; Single active mutator builds deep pointer trees into Mature *solo-graph*
        ;; and global bindings while siblings sleep in untimed IDLE_PARKED.
        (let fill ((k 0))
          (if (< k 128)
              (let* ((a (vector (+ w k) (cons w (* k 3)) (make-vector 5 (+ w k 99))))
                     (b (cons a (vector 'node w k a))))
                (vector-set! *solo-graph* k b)
                (fill (+ k 1)))))
        ;; Every odd wave also parks 1 timed sleeper (toq) concurrently to exercise
        ;; non-untimed sleep transitions alongside immediate 6-worker reader/mutator fanout!
        (let ((sleeper
               (if (odd? w)
                   (thread-start! (make-thread (lambda () (thread-sleep! 0.002))))
                   #f))
              (readers
               (map (lambda (rid)
                      (thread-start!
                       (make-thread
                        (lambda ()
                          (let verify ((step 0))
                            (if (< step 128)
                                (let* ((idx (modulo (+ step (* rid 19)) 128))
                                       (cell (vector-ref *solo-graph* idx))
                                       (a (car cell))
                                       (nd (cdr cell)))
                                  (assert-true (= (vector-ref a 0) (+ w idx))
                                               'solo-publish-a0
                                               (list w rid idx (vector-ref a 0)))
                                  (assert-true (equal? (vector-ref a 1) (cons w (* idx 3)))
                                               'solo-publish-pair
                                               (list w rid idx))
                                  (assert-true (= (vector-ref (vector-ref a 2) 4) (+ w idx 99))
                                               'solo-publish-vec5
                                               (list w rid idx))
                                  (assert-true (eq? (vector-ref nd 3) a)
                                               'solo-publish-eq
                                               (list w rid idx))
                                  (verify (+ step 1)))))))))
                    '(0 1 2 3 4 5))))
          (for-each thread-join! readers)
          (if sleeper (thread-join! sleeper)))
        ;; Trigger heartbeat/safepoint on sole remaining mutator so solo lease re-acquires.
        (let reacquire ((n 20000))
          (if (> n 0)
              (begin (cons n w) (reacquire (- n 1)))))
        (solo-wave (+ w 1)))))

;; Phase 3: Concurrent 4-core GC production stress (continuations + shrink + weak eq? table + wills).
(define *conc-weak* (make-table 'weak-keys: #t 'test: eq?))
(define *conc-mutex* (make-mutex))
(define *will-count* 0)

(let ((workers
       (map (lambda (wid)
              (thread-start!
               (make-thread
                (lambda ()
                  (let iter ((r 0))
                    (if (< r 10)
                        (let ((shr (make-vector 200 #f))
                              (key (vector 'wkey wid r))
                              (kbox #f))
                          (let f ((i 0))
                            (if (< i 200)
                                (begin
                                  (vector-set! shr i (cons wid (+ r i)))
                                  (f (+ i 1)))))
                          (mutex-lock! *conc-mutex*)
                          (table-set! *conc-weak* key (+ (* wid 100) r))
                          (mutex-unlock! *conc-mutex*)
                          (make-will key
                                     (lambda (k)
                                       (mutex-lock! *conc-mutex*)
                                       (set! *will-count* (+ *will-count* 1))
                                       (mutex-unlock! *conc-mutex*)))
                          (let ((v
                                 (+ 10
                                    (call-with-current-continuation
                                     (lambda (k)
                                       (set! kbox k)
                                       5)))))
                            (if (= v 15)
                                (kbox 25))
                            (assert-true (= v 35) 'smp-cont-resume v))
                          (let churn ((n 25000))
                            (if (> n 0)
                                (begin (make-vector 6 n) (churn (- n 1)))))
                          (##vector-shrink! shr 70)
                          (##vector-shrink! shr 9)
                          (assert-true (equal? (vector-ref shr 8) (cons wid (+ r 8)))
                                       'smp-shrunk-slot
                                       (vector-ref shr 8))
                          (iter (+ r 1)))))))))
            '(0 1 2 3))))
  (for-each thread-join! workers))

(##gc)
(thread-sleep! 0.005)
(assert-true (> *will-count* 0) 'smp-wills-executed *will-count*)
