;;;============================================================================

;;; File: "timer.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Per-Scheduler Lazy Min-Heap Timer Wheel & Non-Blocking fiber-sleep!
;;;
;;; Spawns at most ONE lightweight Gambit timer thread per `run-fibers`
;;; scheduler on first timer use (0 threads when timers are unused), manages
;;; arbitrary numbers of concurrent sleepers and `fiber-select` `timeout:`
;;; clauses in O(log N) heap time with O(1) lock-free cancellation, sleeps at
;;; 0% CPU via `mutex-unlock!` condvar timeouts, and shuts down cleanly before
;;; `run-fibers` returns.

(define-type %timer-wheel
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000007
  constructor: %make-timer-wheel
  predicate: %timer-wheel?
  (mtx    %tw-mtx)
  (cv     %tw-cv)
  (heap   %tw-heap   %tw-heap-set!)
  (len    %tw-len    %tw-len-set!)
  (stop?  %tw-stop?  %tw-stop?-set!)
  (thread %tw-thread %tw-thread-set!))

;; Timer node layout: #(deadline-flonum kind state-fxatom payload)
;;   kind: 'sleep (payload = fk), 'select (payload = sel-entry),
;;         'cancel (payload = nursery), or 'cv-timeout (payload = cv-entry)
;;   state: 0 = ACTIVE, 1 = FIRED/CANCELLED

(define (%th-push! tw node)
  (let* ((heap (%tw-heap tw))
         (len (%tw-len tw))
         (cap (vector-length heap)))
    (if (fx= len cap)
        (let ((nheap (make-vector (fx* cap 2) #f)))
          (let cp ((i 0))
            (if (fx< i len)
                (begin
                  (vector-set! nheap i (vector-ref heap i))
                  (cp (fx+ i 1)))))
          (%tw-heap-set! tw nheap)
          (set! heap nheap)))
    (vector-set! heap len node)
    (%tw-len-set! tw (fx+ len 1))
    ;; Sift up by deadline (index 0)
    (let ((dl (vector-ref node 0)))
      (let up ((i len))
        (if (fx> i 0)
            (let* ((p (fxarithmetic-shift-right (fx- i 1) 1))
                   (pnode (vector-ref heap p)))
              (if (< dl (vector-ref pnode 0))
                  (begin
                    (vector-set! heap i pnode)
                    (vector-set! heap p node)
                    (up p)))))))))

(define (%th-pop! tw)
  (let* ((heap (%tw-heap tw))
         (len (%tw-len tw))
         (root (vector-ref heap 0))
         (nlen (fx- len 1)))
    (%tw-len-set! tw nlen)
    (if (fx= nlen 0)
        (vector-set! heap 0 #f)
        (let ((last (vector-ref heap nlen)))
          (vector-set! heap nlen #f)
          (vector-set! heap 0 last)
          (let ((dl (vector-ref last 0)))
            (let down ((i 0))
              (let ((l (fx+ (fx* i 2) 1)))
                (if (fx< l nlen)
                    (let* ((r (fx+ l 1))
                           (best (if (and (fx< r nlen)
                                          (< (vector-ref (vector-ref heap r) 0)
                                             (vector-ref (vector-ref heap l) 0)))
                                     r l))
                           (bnode (vector-ref heap best)))
                      (if (< (vector-ref bnode 0) dl)
                          (begin
                            (vector-set! heap i bnode)
                            (vector-set! heap best last)
                            (down best))))))))))
    root))

(define (%timer-loop sched tw)
  (let ((mtx (%tw-mtx tw))
        (cv (%tw-cv tw)))
    (let loop ()
      (mutex-lock! mtx)
      (cond
        ((%tw-stop? tw)
         (mutex-unlock! mtx)
         #!void)
        ((fx= (%tw-len tw) 0)
         (mutex-unlock! mtx cv)
         (loop))
        (else
         (let* ((root (vector-ref (%tw-heap tw) 0))
                (state (vector-ref root 2)))
           (if (not (fx= (%fxatom-load-rlx state) 0))
               (begin
                 (%th-pop! tw)
                 (mutex-unlock! mtx)
                 (loop))
               (let* ((now (real-time))
                      (rem (- (vector-ref root 0) now)))
                 (if (<= rem 0.0)
                     (let ((node (%th-pop! tw)))
                       (mutex-unlock! mtx)
                       (let ((st (vector-ref node 2)))
                         (if (fx= (%fxatom-cas-seq! st 0 1) 0)
                             (let ((kind (vector-ref node 1))
                                   (payload (vector-ref node 3)))
                               (vector-set! node 3 #f)
                               (cond
                                 ((eq? kind 'sleep)
                                  (%fk-val-set! payload #!void)
                                  (%sched-enqueue-global! sched payload))
                                 ((eq? kind 'cancel)
                                  (nursery-cancel! payload))
                                 ((eq? kind 'cv-timeout)
                                  (%cv-timeout-entry! payload))
                                 (else
                                  (%ch-sel-wake-entry! payload))))))
                       (loop))
                     (begin
                       (mutex-unlock! mtx cv rem)
                       (loop)))))))))))

(define (%sched-ensure-timer! sched)
  (let ((tw (%sched-timer sched)))
    (if tw
        tw
        (let ((tlock (%sched-timer-lock sched)))
          (%spin-lock! tlock)
          (let ((existing (%sched-timer sched)))
            (if existing
                (begin
                  (%spin-unlock! tlock)
                  existing)
                (let* ((ntw (%make-timer-wheel
                             (make-mutex 'fiber-timer)
                             (make-condition-variable 'fiber-timer-cv)
                             (make-vector 16 #f)
                             0
                             #f
                             #f))
                       (thr (make-thread (lambda () (%timer-loop sched ntw)))))
                  (%tw-thread-set! ntw thr)
                  (%sched-timer-set! sched ntw)
                  (%spin-unlock! tlock)
                  (thread-start! thr)
                  ntw)))))))

(define (%timer-schedule! sched deadline kind payload)
  (let* ((tw (%sched-ensure-timer! sched))
         (mtx (%tw-mtx tw))
         (cv (%tw-cv tw))
         (node (vector deadline kind (%make-fxatom 0) payload)))
    (mutex-lock! mtx)
    (%th-push! tw node)
    (if (eq? (vector-ref (%tw-heap tw) 0) node)
        (condition-variable-signal! cv))
    (mutex-unlock! mtx)
    node))

;; O(1) lock-free cancellation: only the winner of CAS(0 -> 1) clears the
;; payload reference so a concurrent %timer-loop firing never observes #f.
(define (%timer-cancel! node)
  (if node
      (if (fx= (%fxatom-cas-seq! (vector-ref node 2) 0 1) 0)
          (vector-set! node 3 #f))))

(define (%timer-shutdown! sched)
  (let ((tw (%sched-timer sched)))
    (if tw
        (let ((mtx (%tw-mtx tw))
              (cv (%tw-cv tw))
              (thr (%tw-thread tw)))
          (mutex-lock! mtx)
          (%tw-stop?-set! tw #t)
          (condition-variable-signal! cv)
          (mutex-unlock! mtx)
          (if thr (thread-join! thr))))))

(define (%sleep-park-cont! raw-k deadline)
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #!void)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%timer-schedule! sched deadline 'sleep fk)
    (%sched-switch-next! ctx)))

;; Non-blocking fiber sleep: parks only the calling fiber on the scheduler's
;; lazy min-heap timer wheel without blocking the carrier OS worker thread.
(define (fiber-sleep! seconds)
  (if (or (not (real? seconds)) (< seconds 0))
      (error "fiber-sleep!: expected non-negative real seconds" seconds))
  (let ((ctx (%carrier-wctx)))
    (cond
      ((= seconds 0)
       (if (%worker-ctx? ctx) (fiber-yield) (thread-yield!))
       #!void)
      ((%worker-ctx? ctx)
       (##continuation-capture %sleep-park-cont! (+ (real-time) seconds))
       #!void)
      (else
       (thread-sleep! seconds)
       #!void))))
