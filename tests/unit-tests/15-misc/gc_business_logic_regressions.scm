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

;; Real Bug #R1: Zero-GC enclave shrink isolation (leaf, same-word, and pointer
;; external targets must trap with code 5 without mutating length; hot_arena
;; local shrinks must succeed cleanly without touching vmstate radix tables).
(define *enclave-ext-u8-big* #f)
(define *enclave-ext-u8-small* #f)
(define *enclave-ext-u8-still* #f)
(define *enclave-ext-str* #f)
(define *enclave-ext-vec* #f)

(define (enclave-shrink-ext-u8-big! n)
  (##u8vector-shrink! *enclave-ext-u8-big* n)
  (##u8vector-length *enclave-ext-u8-big*))

(define (enclave-shrink-ext-u8-small! n)
  (##u8vector-shrink! *enclave-ext-u8-small* n)
  (##u8vector-length *enclave-ext-u8-small*))

(define (enclave-shrink-ext-u8-still! n)
  (##u8vector-shrink! *enclave-ext-u8-still* n)
  (##u8vector-length *enclave-ext-u8-still*))

(define (enclave-shrink-ext-str! n)
  (##string-shrink! *enclave-ext-str* n)
  (##string-length *enclave-ext-str*))

(define (enclave-shrink-ext-vec! n)
  (##vector-shrink! *enclave-ext-vec* n)
  (##vector-length *enclave-ext-vec*))

(define (enclave-local-arena-shrinks seed)
  (let ((u1 (##make-u8vector 32 seed))
        (u2 (##make-u8vector 7 (+ seed 1)))
        (v1 (##make-vector 16 seed)))
    (##u8vector-shrink! u1 8)
    (##u8vector-shrink! u2 3)
    (##vector-shrink! v1 4)
    (+ (##u8vector-length u1)
       (##u8vector-length u2)
       (##vector-length v1)
       (##u8vector-ref u1 7)
       (##u8vector-ref u2 2)
       (##vector-ref v1 3))))

(define (test-zero-gc-enclave-shrink-isolation)
  (when (= (catch-zero-gc-violation (lambda () (##with-zero-gc-region enclave-id 7))) 0)
    (set! *enclave-ext-u8-big*   (make-u8vector 32 42))
    (set! *enclave-ext-u8-small* (make-u8vector 7 99))
    (set! *enclave-ext-u8-still* (make-u8vector 8192 77))
    (set! *enclave-ext-str*      (make-string 16 #\A))
    (set! *enclave-ext-vec*      (make-vector 16 'ok))
    ;; Promote external objects so they live outside the enclave hot_arena.
    (##gc)

    ;; 1. External multi-word leaf u8vector shrink must trap (code 5) & preserve length.
    (assert-zero-gc-wb-trap!
      (lambda () (##with-zero-gc-request-arena-export 32768 enclave-shrink-ext-u8-big! 8))
      (lambda () (and (= (u8vector-length *enclave-ext-u8-big*) 32)
                      (= (u8vector-ref *enclave-ext-u8-big* 31) 42))))

    ;; 2. External same-word leaf u8vector shrink (7B -> 3B) must trap (code 5) & preserve length.
    (assert-zero-gc-wb-trap!
      (lambda () (##with-zero-gc-request-arena-export 32768 enclave-shrink-ext-u8-small! 3))
      (lambda () (and (= (u8vector-length *enclave-ext-u8-small*) 7)
                      (= (u8vector-ref *enclave-ext-u8-small* 6) 99))))

    ;; 3. External ___STILL leaf u8vector shrink (8192B -> 64B) must trap (code 5) & preserve length.
    (assert-zero-gc-wb-trap!
      (lambda () (##with-zero-gc-request-arena-export 32768 enclave-shrink-ext-u8-still! 64))
      (lambda () (and (= (u8vector-length *enclave-ext-u8-still*) 8192)
                      (= (u8vector-ref *enclave-ext-u8-still* 8191) 77))))

    ;; 4. External string shrink must trap (code 5) & preserve length.
    (assert-zero-gc-wb-trap!
      (lambda () (##with-zero-gc-request-arena-export 32768 enclave-shrink-ext-str! 4))
      (lambda () (and (= (string-length *enclave-ext-str*) 16)
                      (char=? (string-ref *enclave-ext-str* 15) #\A))))

    ;; 5. External pointer vector shrink must trap (code 5) & preserve length.
    (assert-zero-gc-wb-trap!
      (lambda () (##with-zero-gc-request-arena-export 32768 enclave-shrink-ext-vec! 4))
      (lambda () (and (= (vector-length *enclave-ext-vec*) 16)
                      (eq? (vector-ref *enclave-ext-vec* 15) 'ok))))

    ;; 6. Hot-arena local shrinks (multi-word leaf, same-word leaf, pointer vector)
    ;;    must succeed without false traps or vmstate corruption.
    (test-equal (+ 8 3 4 10 11 10)
                (##with-zero-gc-request-arena-export 65536 enclave-local-arena-shrinks 10))
    (set! *enclave-ext-u8-big* #f)
    (set! *enclave-ext-u8-small* #f)
    (set! *enclave-ext-u8-still* #f)
    (set! *enclave-ext-str* #f)
    (set! *enclave-ext-vec* #f)
    (##gc)))

;; Real Bug #R2: ___GC_MOVE_SLOTS (##subvector-move!) under concurrent SATB
;; Major GC (exercises both Yuasa deletion on dst and Steele insertion on src
;; when satb_active_ > 1 during IM_SYNC1/IM_SYNC2).
(define (test-concurrent-subvector-move-satb)
  (let* ((n-workers 3)
         (dst-vecs (make-vector n-workers #f))
         (done (make-vector n-workers #f)))
    (let init ((w 0))
      (when (< w n-workers)
        (vector-set! dst-vecs w (make-vector 64 #f))
        (init (+ w 1))))
    ;; Promote destination vectors into mature space.
    (##gc)
    (let* ((gc-stop? #f)
           (gc-thread
             (make-thread
               (lambda ()
                 (let loop ((k 0))
                   (when (not gc-stop?)
                     (##gc)
                     (thread-yield!)
                     (loop (+ k 1)))))))
           (workers
             (let mk ((w 0) (acc '()))
               (if (< w n-workers)
                   (mk (+ w 1)
                       (cons
                         (make-thread
                           (lambda ()
                             (let ((dst (vector-ref dst-vecs w)))
                               (let round ((r 0))
                                 (when (< r 200)
                                   ;; Fresh white/young source vector with newly allocated pairs
                                   (let ((src (make-vector 64 #f)))
                                     (let fill ((i 0))
                                       (when (< i 64)
                                         (vector-set! src i (cons (+ (* w 10000) (* r 100) i)
                                                                  (list r i)))
                                         (fill (+ i 1))))
                                     (##subvector-move! src 0 64 dst 0)
                                     ;; Clear src immediately so dst is the sole reference
                                     (vector-fill! src #f))
                                   (round (+ r 1))))
                               (vector-set! done w #t))))
                         acc))
                   acc))))
      (thread-start! gc-thread)
      (for-each thread-start! workers)
      (for-each thread-join! workers)
      (set! gc-stop? #t)
      (thread-join! gc-thread)
      ;; Force final Major GC and verify every element in every mature dst vector survived intact.
      (##gc)
      (let check-w ((w 0))
        (when (< w n-workers)
          (test-assert (vector-ref done w))
          (let ((dst (vector-ref dst-vecs w)))
            (let check-i ((i 0))
              (when (< i 64)
                (let ((p (vector-ref dst i)))
                  (test-assert (pair? p))
                  (test-equal (+ (* w 10000) (* 199 100) i) (car p))
                  (test-equal (list 199 i) (cdr p)))
                (check-i (+ i 1)))))
          (check-w (+ w 1)))))))

(test-zero-gc-set-glo-from-immediates)
(test-still-hints-overflow-recovery)
(test-slow-drift-and-survivor-conservation)
(test-zero-gc-enclave-shrink-isolation)
(test-concurrent-subvector-move-satb)
