;;;============================================================================
;;; File: "smp_srfi230_gc_barriers.scm"
;;;
;;; Verifies SRFI 230 atomic write barriers, SATB shading, and Zero-GC enclave
;;; write-isolation invariants:
;;;   1. Concurrent atomic-box-set!, atomic-box-swap!, atomic-box-CAS, and
;;;      atomic-pair-CAS writing freshly allocated young objects into mature
;;;      atomic containers while background threads force Minor GC and
;;;      Concurrent SATB Major GC (verified under GAMBIT_GC_VERIFY=2).
;;;   2. Every swapped-out object observed by any reader/swapper retains its
;;;      exact immutable payload (proving Yuasa SATB shading of oldval and
;;;      generational card-marking of newval with zero dangling pointers).
;;;   3. Fail-closed Zero-GC enclave isolation: atomic-box-set!, swap!, CAS,
;;;      and atomic-fxbox+/fetch! on external heap boxes inside
;;;      ##with-zero-gc-region trap BEFORE mutating external memory.
;;;============================================================================

(import (srfi 230))

(define (fail msg . args)
  (display "FAIL: ")
  (display msg)
  (for-each (lambda (x) (display " ") (write x)) args)
  (newline)
  (exit 1))

(define (make-tagged-payload id seq)
  (let ((v (make-vector 8 0)))
    (vector-set! v 0 'srfi230-payload)
    (vector-set! v 1 id)
    (vector-set! v 2 seq)
    (vector-set! v 3 (+ (* id 1000003) seq))
    (vector-set! v 4 (cons id seq))
    (vector-set! v 5 (vector id seq (+ id seq)))
    (vector-set! v 6 (- 999999 seq))
    (vector-set! v 7 'end-sentinel)
    v))

(define (verify-payload v context)
  (if (not (and (vector? v)
                (= (vector-length v) 8)
                (eq? (vector-ref v 0) 'srfi230-payload)
                (eq? (vector-ref v 7) 'end-sentinel)))
      (fail "corrupted payload header" context v))
  (let* ((id (vector-ref v 1))
         (seq (vector-ref v 2))
         (chk (vector-ref v 3))
         (pr (vector-ref v 4))
         (sub (vector-ref v 5))
         (inv (vector-ref v 6)))
    (if (not (and (fixnum? id)
                  (fixnum? seq)
                  (= chk (+ (* id 1000003) seq))
                  (pair? pr) (= (car pr) id) (= (cdr pr) seq)
                  (vector? sub) (= (vector-length sub) 3)
                  (= (vector-ref sub 0) id)
                  (= (vector-ref sub 1) seq)
                  (= (vector-ref sub 2) (+ id seq))
                  (= inv (- 999999 seq))))
        (fail "corrupted payload fields" context id seq chk pr sub inv))))

;;;----------------------------------------------------------------------------
;;; Phase 1: Promote atomic containers to mature generation, then hammer them
;;; concurrently with young allocations + SATB Major GC + Minor GC.
;;;----------------------------------------------------------------------------

(define num-boxes 16)
(define boxes (make-vector num-boxes #f))
(define pairs (make-vector 8 #f))
(define fx-counter (make-atomic-fxbox 0))
(define done-box (make-atomic-box #f))

(let loop ((i 0))
  (when (< i num-boxes)
    (vector-set! boxes i (make-atomic-box (make-tagged-payload 99 i)))
    (loop (+ i 1))))

(let loop ((i 0))
  (when (< i 8)
    (vector-set! pairs i
                 (make-atomic-pair (make-tagged-payload 88 i)
                                   (make-tagged-payload 77 i)))
    (loop (+ i 1))))

;; Force several GCs so boxes/pairs are promoted into mature/survivor space.
(let loop ((k 0))
  (when (< k 6)
    (let ((junk (make-vector 2048 k)))
      (vector-set! junk 0 k))
    (##gc)
    (loop (+ k 1))))

(define (make-worker wid iters)
  (make-thread
   (lambda ()
     (let loop ((n 0) (kept '()))
       (when (< n iters)
         (let* ((idx (modulo (+ n wid) num-boxes))
                (b (vector-ref boxes idx))
                (fresh (make-tagged-payload wid n))
                (mode (modulo n 4)))
           (cond
            ((= mode 0)
             ;; atomic-box-swap! exercises oldval SATB shading + newval WB
             (let ((old (atomic-box-swap! b fresh 'acquire-release)))
               (verify-payload old 'swap)
               (atomic-fxbox+/fetch! fx-counter 1 'relaxed)
               ;; Retain every 17th swapped-out oldval across future GCs
               (let ((kept2 (if (= (modulo n 17) 0)
                                (cons old (if (> (length kept) 64) (cdr kept) kept))
                                kept)))
                 (loop (+ n 1) kept2))))
            ((= mode 1)
             ;; atomic-box-compare-and-swap! exercises CAS oldval SATB + WB
             (let* ((cur (atomic-box-ref b 'acquire))
                    (prev (atomic-box-compare-and-swap! b cur fresh 'acquire-release)))
               (verify-payload cur 'cas-cur)
               (verify-payload prev 'cas-prev)
               (atomic-fxbox+/fetch! fx-counter 1 'relaxed)
               (loop (+ n 1) kept)))
            ((= mode 2)
             ;; atomic-box-set! exercises dynamic SATB exchange-capture + WB
             (atomic-box-set! b fresh 'release)
             (let ((seen (atomic-box-ref b 'acquire)))
               (verify-payload seen 'set-ref))
             (atomic-fxbox+/fetch! fx-counter 1 'relaxed)
             (loop (+ n 1) kept))
            (else
             ;; atomic-pair-compare-and-swap! exercises pair oldval SATB + WB
             (let* ((pidx (modulo (+ n wid) 8))
                    (ap (vector-ref pairs pidx))
                    (fresh2 (make-tagged-payload (+ wid 10) n)))
               (call-with-values
                 (lambda () (atomic-pair-ref ap 'acquire))
                 (lambda (a b2)
                   (verify-payload a 'pair-ref-a)
                   (verify-payload b2 'pair-ref-b)
                   (call-with-values
                     (lambda () (atomic-pair-compare-and-swap! ap a b2 fresh fresh2 'acquire-release))
                     (lambda (pa pb)
                       (verify-payload pa 'pair-cas-a)
                       (verify-payload pb 'pair-cas-b)))))
               (atomic-fxbox+/fetch! fx-counter 1 'relaxed)
               (loop (+ n 1) kept)))))
       ;; Verify all retained swapped-out payloads survived GCs intact
       (for-each (lambda (v) (verify-payload v 'retained-after-gc)) kept))))))

;; Background GC & allocation churner to overlap SATB Major + Minor GC with SRFI 230
(define churner
  (make-thread
   (lambda ()
     (let loop ((round 0))
       (when (not (atomic-box-ref done-box 'acquire))
         (let ((v (make-vector 1024 round)))
           (vector-set! v 0 (cons round 'churn)))
         (when (= (modulo round 40) 0)
           (##gc)
           (thread-sleep! 0.005))
         (thread-yield!)
         (loop (+ round 1)))))))

(define workers-count 4)
(define iters-per-worker 2500)
(define workers
  (let loop ((i 0) (acc '()))
    (if (= i workers-count)
        acc
        (loop (+ i 1) (cons (make-worker (+ i 1) iters-per-worker) acc)))))

(thread-start! churner)
(for-each thread-start! workers)
(for-each thread-join! workers)
(atomic-box-set! done-box #t 'release)
(thread-join! churner)

;; Final GC + full verification of all boxes, pairs, and fx-counter
(##gc)

(let ((expected-ops (* workers-count iters-per-worker))
      (actual-ops (atomic-fxbox-ref fx-counter 'sequentially-consistent)))
  (if (not (= actual-ops expected-ops))
      (fail "atomic-fxbox counter mismatch" expected-ops actual-ops)))

(let loop ((i 0))
  (when (< i num-boxes)
    (verify-payload (atomic-box-ref (vector-ref boxes i) 'sequentially-consistent) 'final-box)
    (loop (+ i 1))))

(let loop ((i 0))
  (when (< i 8)
    (call-with-values
      (lambda () (atomic-pair-ref (vector-ref pairs i) 'sequentially-consistent))
      (lambda (a b)
        (verify-payload a 'final-pair-a)
        (verify-payload b 'final-pair-b)))
    (loop (+ i 1))))

;;;----------------------------------------------------------------------------
;;; Phase 2: Fail-closed Zero-GC enclave guard on external SRFI 230 mutations
;;;----------------------------------------------------------------------------

(define ext-box (make-atomic-box 'orig-box))
(define ext-fx (make-atomic-fxbox 42))

(define (expect-enclave-trap name thunk)
  (let ((code -1)
        (expected (if (##interp-procedure? thunk) 1 5)))
    (with-exception-catcher
     (lambda (e)
       (if (and (vector? e)
                (>= (vector-length e) 2)
                (eq? (vector-ref e 0) 'zero-gc-region-violation))
           (set! code (vector-ref e 1))
           (set! code -999)))
     (lambda ()
       (##with-zero-gc-request-arena-export 32768 thunk)))
    (if (not (= code expected))
        (fail "expected zero-gc violation" expected "for" name 'got code))))

;; Inside a Zero-GC Request Arena, external SRFI 230 mutations must hit
;; ___SRFI230_PRE_WRITE -> WRITE_BARRIER (5) BEFORE mutating *slot.
(expect-enclave-trap 'atomic-box-set!
  (lambda () (atomic-box-set! ext-box 'mutated 'sequentially-consistent)))
(if (not (eq? (atomic-box-ref ext-box 'sequentially-consistent) 'orig-box))
    (fail "ext-box mutated before enclave trap on set!"))

(expect-enclave-trap 'atomic-box-swap!
  (lambda () (atomic-box-swap! ext-box 'mutated 'sequentially-consistent)))
(if (not (eq? (atomic-box-ref ext-box 'sequentially-consistent) 'orig-box))
    (fail "ext-box mutated before enclave trap on swap!"))

(expect-enclave-trap 'atomic-box-compare-and-swap!
  (lambda () (atomic-box-compare-and-swap! ext-box 'orig-box 'mutated 'sequentially-consistent)))
(if (not (eq? (atomic-box-ref ext-box 'sequentially-consistent) 'orig-box))
    (fail "ext-box mutated before enclave trap on cas!"))

(expect-enclave-trap 'atomic-fxbox+/fetch!
  (lambda () (atomic-fxbox+/fetch! ext-fx 1 'sequentially-consistent)))
(if (not (= (atomic-fxbox-ref ext-fx 'sequentially-consistent) 42))
    (fail "ext-fx mutated before enclave trap on fxbox+/fetch!"))

(println "SMP_SRFI230_GC_BARRIERS_OK")
