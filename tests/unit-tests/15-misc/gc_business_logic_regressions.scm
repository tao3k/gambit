(include "#.scm")

;; Regression test for GC business-logic and write-barrier fixes:
;; 1. Zero-GC enclave write-barrier trap on SET_GLO when the global slot
;;    previously holds an immediate (#f, 0, #!void) (violation code 5).
;; 2. Still-hints overflow recovery across Major still sweeps and subsequent
;;    Minor churn cycles without permanent sticky-latch degradation.
;; 3. Sustained live-heap growth and bounded-heap Survivor / Eden conservation.

(define *enclave-glo-false* #f)
(define *enclave-glo-zero* 0)
(define *enclave-glo-void* (void))

(define (enclave-escape-false! x)
  (let ((p (cons x (+ x 1))))
    (set! *enclave-glo-false* p)
    p))

(define (enclave-escape-zero! x)
  (let ((p (cons x (+ x 2))))
    (set! *enclave-glo-zero* p)
    p))

(define (enclave-escape-void! x)
  (let ((p (cons x (+ x 3))))
    (set! *enclave-glo-void* p)
    p))

(define (enclave-escape-imm! x)
  (set! *enclave-glo-false* (+ x 10))
  x)

(define (enclave-benign-scratch x)
  (let ((p (cons x (+ x 1))))
    (+ (car p) (cdr p))))

(define (enclave-id x) x)

(define (catch-zero-gc-violation thunk)
  (with-exception-catcher
    (lambda (e)
      (if (and (vector? e)
               (>= (vector-length e) 2)
               (eq? (vector-ref e 0) 'zero-gc-region-violation))
          (vector-ref e 1)
          -999))
    (lambda ()
      (thunk)
      0)))

(define (assert-zero-gc-wb-trap! thunk check-unchanged)
  ;; 5 = ___ZERO_GC_VIOLATION_WRITE_BARRIER
  (test-equal 5 (catch-zero-gc-violation thunk))
  (test-assert (check-unchanged)))

(define (test-zero-gc-set-glo-from-immediates)
  ;; Zero-GC enclaves require compiled procedures (violation 1 when interpreted).
  (when (= (catch-zero-gc-violation (lambda () (##with-zero-gc-region enclave-id 7))) 0)
    ;; Benign scratch-arena allocation returning an immediate succeeds.
    (test-equal 41 (##with-zero-gc-request-arena-export 32768 enclave-benign-scratch 20))

    ;; Every external SET_GLO from an immediate slot must trap with WRITE_BARRIER (5)
    ;; and leave the global untouched.
    (assert-zero-gc-wb-trap!
      (lambda () (##with-zero-gc-request-arena-export 32768 enclave-escape-false! 7))
      (lambda () (eq? *enclave-glo-false* #f)))

    (assert-zero-gc-wb-trap!
      (lambda () (##with-zero-gc-request-arena-export 32768 enclave-escape-zero! 8))
      (lambda () (eqv? *enclave-glo-zero* 0)))

    (assert-zero-gc-wb-trap!
      (lambda () (##with-zero-gc-request-arena-export 32768 enclave-escape-void! 9))
      (lambda () (eq? *enclave-glo-void* (void))))

    (assert-zero-gc-wb-trap!
      (lambda () (##with-zero-gc-region enclave-escape-imm! 10))
      (lambda () (eq? *enclave-glo-false* #f)))

    ;; Normal outside-enclave SET_GLO + GC remains unaffected.
    (enclave-escape-false! 99)
    (##gc)
    (test-equal '(99 . 100) *enclave-glo-false*)
    (set! *enclave-glo-false* #f)))

(define (test-still-hints-overflow-recovery)
  ;; Allocate 300 still vectors (exceeding GC_STILL_HINT_CAPACITY), dirty them
  ;; with young pointers, drop half to trigger Major still sweep, then churn.
  (let ((keep (make-vector 150 #f)))
    (let loop ((i 0))
      (when (< i 300)
        (let ((s (make-vector 2048 i)))
          (vector-set! s 0 (cons i (+ i 1)))
          (vector-set! s 1024 (list 'young i))
          (when (< i 150)
            (vector-set! keep i s)))
        (loop (+ i 1))))
    (##gc)
    (let cycle ((c 0))
      (when (< c 20)
        (let alloc ((j 0) (acc '()))
          (if (< j 5000)
              (alloc (+ j 1) (cons j acc))
              (vector-set! (vector-ref keep (modulo c 150)) 1 (car acc))))
        (when (= (modulo c 5) 0)
          (##gc))
        (cycle (+ c 1))))
    (let verify ((i 0))
      (when (< i 150)
        (let ((s (vector-ref keep i)))
          (test-equal (cons i (+ i 1)) (vector-ref s 0)))
        (verify (+ i 1))))))

(define (test-slow-drift-and-survivor-conservation)
  ;; Steadily grow live mature state (~9% per step) alongside ephemeral churn
  ;; to exercise anchored major_confirmed_live_words_ and Survivor reserves.
  (let ((buckets (make-vector 12 '())))
    (let step ((s 0) (n 4000))
      (when (< s 12)
        (let build ((i 0) (acc '()))
          (if (< i n)
              (build (+ i 1) (cons (cons s i) acc))
              (vector-set! buckets s acc)))
        ;; Ephemeral allocation burst to trigger Minor GCs.
        (let churn ((k 0) (sum 0))
          (if (< k 20000)
              (let ((p (cons k (+ k 1))))
                (churn (+ k 1) (+ sum (car p))))
              sum))
        (step (+ s 1) (+ n (quotient n 11)))))
    (##gc)
    (let verify ((s 0))
      (when (< s 12)
        (let ((b (vector-ref buckets s)))
          (test-assert (pair? b))
          (test-equal s (caar b)))
        (verify (+ s 1))))))

(test-zero-gc-set-glo-from-immediates)
(test-still-hints-overflow-recovery)
(test-slow-drift-and-survivor-conservation)
