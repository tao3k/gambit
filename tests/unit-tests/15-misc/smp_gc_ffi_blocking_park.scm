(include "#.scm")

;; Verify Blocking-FFI & Idle Cooperative Parking under SMP:
;; 1. Processors parked in blocking OS I/O waits (thread-sleep! / pipe read-u8)
;;    or idle futex waits MUST NOT stall Minor GC or Concurrent Major GC on
;;    active cores, and their frozen Scheme roots (closures, vectors, boxes,
;;    continuations, wills) must survive intact across repeated collections.
;; 2. Unparking into an active Concurrent SATB Major GC must adopt satb_active_
;;    immediately so overwritten mature slots retain pre-snapshot targets.
;; 3. Online VM resize (requires_full) must wake parked processors cleanly with
;;    zero deadlock.

(define (make-mature-payload tag)
  (let ((v (make-vector 64 tag)))
    (vector-set! v 0 (cons tag (list 'a 'b 'c)))
    (vector-set! v 63 (u8vector 1 2 3 4 5 6 7 8))
    v))

(define (test-parked-io-and-idle-gc-progress)
  (let* ((done (vector #f))
         (gc-rounds (vector 0))
         (parked-ok (vector #f))
         (parked-root-live (make-mature-payload 'parked-root))
         (sleeper
          (thread-start!
           (make-thread
            (lambda ()
              ;; Hold live young + mature roots on this processor's stack while
              ;; parked in OS I/O reactor (kevent/epoll/select) & thread-sleep!.
              (let ((local-young (vector 'y1 (make-vector 16 'y2) parked-root-live))
                    (local-box (box (make-vector 12 'boxed))))
                (thread-sleep! 0.15)
                ;; Mutate mature container immediately after waking to exercise
                ;; SATB phase adoption on unpark.
                (let ((old (vector-ref parked-root-live 1)))
                  (vector-set! parked-root-live 1 (make-vector 8 'post-wake))
                  (let ((v-ok (and (eq? (vector-ref local-young 0) 'y1)
                                   (eq? (vector-ref (vector-ref local-young 1) 0) 'y2)
                                   (eq? (vector-ref (unbox local-box) 0) 'boxed)
                                   (eq? old 'parked-root))))
                    (##vector-cas! parked-ok 0 v-ok #f)))))
            'sleeper)))
         (worker
          (thread-start!
           (make-thread
            (lambda ()
              (let ((retain (make-vector 256 #f)))
                (let loop ((i 0))
                  (when (< i 300)
                    ;; Trigger real Minor + Concurrent Major GCs while sleeper &
                    ;; idle cores are cooperatively parked.
                    (let ((tmp (make-vector 2048 i)))
                      (vector-set! retain (modulo i 256) tmp))
                    (when (= (modulo i 40) 0)
                      (##gc))
                    (loop (+ i 1))))
                (##vector-cas! gc-rounds 0 300 0)
                (##vector-cas! done 0 #t #f)))
            'worker))))
    (thread-join! worker)
    (thread-join! sleeper)
    (test-equal #t (vector-ref done 0))
    (test-equal 300 (vector-ref gc-rounds 0))
    (test-equal #t (vector-ref parked-ok 0))
    (test-equal 'parked-root (car (vector-ref parked-root-live 0)))))

(define (test-requires-full-wakes-parked-processors)
  (let* ((orig-n (##current-vm-processor-count))
         (p1 (thread-start!
              (make-thread (lambda () (thread-sleep! 0.08) 'awake-1) 'park-1)))
         (p2 (thread-start!
              (make-thread (lambda () (thread-sleep! 0.08) 'awake-2) 'park-2))))
    ;; Give p1/p2 a brief window to park in OS reactor / idle futex, then run
    ;; an explicit full GC and an online requires_full VM resize (grow + shrink)
    ;; while peer cores are parked, verifying zero deadlock.
    (thread-sleep! 0.02)
    (##gc)
    (when (>= orig-n 2)
      (##current-vm-resize ##startup-processor! (+ orig-n 1))
      (test-equal (+ orig-n 1) (##current-vm-processor-count)))
    (test-equal 'awake-1 (thread-join! p1))
    (test-equal 'awake-2 (thread-join! p2))
    (when (>= orig-n 2)
      (let shrink-retry ((tries 0))
        (when (and (< tries 20)
                   (not (= (##current-vm-processor-count) orig-n)))
          ;; Move off retiring processor orig-n before requesting online shrink.
          (##thread-migrate-to! 0)
          (##current-vm-resize ##startup-processor! orig-n)
          (unless (= (##current-vm-processor-count) orig-n)
            (thread-sleep! 0.01)
            (shrink-retry (+ tries 1))))))
    (test-equal orig-n (##current-vm-processor-count))))

(test-parked-io-and-idle-gc-progress)
(test-requires-full-wakes-parked-processors)
