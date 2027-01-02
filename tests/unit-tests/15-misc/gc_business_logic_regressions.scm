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

;; Real Bug #R4-1: Zero-GC enclave trap on external GC hash table with KEY_MOVED
;; must fail closed BEFORE setting GCHASHTABLE_FLAG_REHASHING (256) or CURSOR_UNIT,
;; so the outer VM never permanently livelocks on subsequent table-ref / table-set!.
(define *enclave-ext-gcht* #f)
(define *enclave-ext-gcht-key* #f)

(define (enclave-gcht-ref-ext dummy)
  (##gc-hash-table-ref *enclave-ext-gcht* *enclave-ext-gcht-key*))

(define (enclave-gcht-set-ext! dummy)
  (##gc-hash-table-set! *enclave-ext-gcht* *enclave-ext-gcht-key* 777))

(define (test-zero-gc-enclave-gcht-no-lock-leak)
  (when (= (catch-zero-gc-violation (lambda () (##with-zero-gc-region enclave-id 7))) 0)
    (let* ((tbl (make-table test: eq?))
           (k1  (cons 111 222))
           (k2  (cons 333 444)))
      (table-set! tbl k1 999)
      (table-set! tbl k2 888)
      (let ((gcht (##unchecked-structure-ref tbl 5 #f #f)))
        (test-assert (##gc-hash-table? gcht))
        (set! *enclave-ext-gcht* gcht)
        (set! *enclave-ext-gcht-key* k1)
        ;; Promote/move movable keys so KEY_MOVED is armed on gcht.
        (##gc)
        ;; 1. Zero-GC enclave ref must trap with code 5 without leaking REHASHING!
        (test-equal 5 (catch-zero-gc-violation
                        (lambda () (##with-zero-gc-region enclave-gcht-ref-ext 0))))
        ;; Outer VM lookup must succeed immediately (no permanent livelock!).
        (test-equal 999 (table-ref tbl k1))
        (test-equal 888 (table-ref tbl k2))
        ;; 2. Trigger another key move, then test Zero-GC enclave set! trap too.
        (let ((k3 (cons 555 666)))
          (table-set! tbl k3 1234)
          (set! *enclave-ext-gcht-key* k3)
          (##gc)
          (test-equal 5 (catch-zero-gc-violation
                          (lambda () (##with-zero-gc-region enclave-gcht-set-ext! 0))))
          (test-equal 1234 (table-ref tbl k3))
          (table-set! tbl k3 4321)
          (test-equal 4321 (table-ref tbl k3)))
        (set! *enclave-ext-gcht* #f)
        (set! *enclave-ext-gcht-key* #f)
        (##gc)))))

;; Real Bugs #R4-2 & #R4-3: Concurrent GC hash table ref/set/rehash under SMP + GC.
;; Exercises cursor pinning vs exclusive in-situ rehash (#R4-2) and concurrent
;; ##gc-hash-table-rehash reading ht_src while another thread triggers in-situ
;; rehash (#R4-3) for both mem-allocated keys and fixnum keys (no tag-flip crash).
(define (test-concurrent-gcht-rehash-and-cursors)
  (let* ((tbl-ptr (make-table test: eq?))
         (tbl-fix (make-table test: eq?))
         (n-keys  64)
         (pkeys   (make-vector n-keys #f)))
    (let init ((i 0))
      (when (< i n-keys)
        (let ((k (cons i (* i 3))))
          (vector-set! pkeys i k)
          (table-set! tbl-ptr k (+ i 1000))
          (table-set! tbl-fix i (+ i 2000)))
        (init (+ i 1))))
    (let ((gcht-ptr (##unchecked-structure-ref tbl-ptr 5 #f #f))
          (gcht-fix (##unchecked-structure-ref tbl-fix 3 #f #f))
          (stop?    #f)
          (ok-vec   (make-vector 4 #f)))
      (test-assert (##gc-hash-table? gcht-ptr))
      (test-assert (##gc-hash-table? gcht-fix))
      (let* ((gc-th
               (make-thread
                 (lambda ()
                   (let lp ((r 0))
                     (when (not stop?)
                       (##gc)
                       (thread-yield!)
                       (lp (+ r 1)))))))
             ;; Reader + table-for-each cursor-pinning thread: pins cursor_count (+512)
             ;; while concurrently reading after GC moves keys (#R4-2)
             (reader-th
               (make-thread
                 (lambda ()
                   (let lp ((r 0))
                     (when (< r 120)
                       (let ((i (modulo r n-keys)))
                         (let ((v (##gc-hash-table-ref gcht-ptr (vector-ref pkeys i))))
                           (test-equal (+ i 1000) v)))
                       (when (= (modulo r 8) 0)
                         (let ((seen 0))
                           (##gc-hash-table-for-each
                             (lambda (k v)
                               (test-assert (pair? k))
                               (set! seen (+ seen 1)))
                             gcht-ptr)
                           (test-equal n-keys seen)))
                       (lp (+ r 1))))
                   (vector-set! ok-vec 0 #t))))
             ;; Writer thread: updates non-colliding key values while readers pin cursors (#R4-2)
             (writer-th
               (make-thread
                 (lambda ()
                   (let lp ((r 0))
                     (when (< r 120)
                       (let* ((k (cons (+ 10000 r) r)))
                         ;; Updates trigger gc_hash_table_rehash_exclusive_ps wait on cursor_count
                         (##gc-hash-table-set! gcht-ptr (vector-ref pkeys (modulo r n-keys))
                                               (+ (modulo r n-keys) 1000))
                         (##gc-hash-table-set! gcht-fix (modulo r n-keys)
                                               (+ (modulo r n-keys) 2000))
                         (if (pair? k) #t #f))
                       (lp (+ r 1))))
                   (vector-set! ok-vec 1 #t))))
             ;; Rehash-copy threads: copy gcht-ptr & gcht-fix concurrently into fresh tables (#R4-3)
             (rehash-ptr-th
               (make-thread
                 (lambda ()
                   (let lp ((r 0))
                     (when (< r 60)
                       (let ((dst (##gc-hash-table-rehash!
                                    gcht-ptr
                                    (##gc-hash-table-allocate 128 16 '#f64(0.0 0.5 0.75)))))
                         (let ((i (modulo r n-keys)))
                           (test-equal (+ i 1000)
                                       (##gc-hash-table-ref dst (vector-ref pkeys i)))))
                       (lp (+ r 1))))
                   (vector-set! ok-vec 2 #t))))
             (rehash-fix-th
               (make-thread
                 (lambda ()
                   (let lp ((r 0))
                     (when (< r 60)
                       (let ((dst (##gc-hash-table-rehash!
                                    gcht-fix
                                    (##gc-hash-table-allocate 128 0 '#f64(0.0 0.5 0.75)))))
                         (let ((i (modulo r n-keys)))
                           (test-equal (+ i 2000) (##gc-hash-table-ref dst i))))
                       (lp (+ r 1))))
                   (vector-set! ok-vec 3 #t)))))
        (thread-start! gc-th)
        (thread-start! reader-th)
        (thread-start! writer-th)
        (thread-start! rehash-ptr-th)
        (thread-start! rehash-fix-th)
        (thread-join! reader-th)
        (thread-join! writer-th)
        (thread-join! rehash-ptr-th)
        (thread-join! rehash-fix-th)
        (set! stop? #t)
        (thread-join! gc-th)
        (test-assert (vector-ref ok-vec 0))
        (test-assert (vector-ref ok-vec 1))
        (test-assert (vector-ref ok-vec 2))
        (test-assert (vector-ref ok-vec 3))
        (##gc)))))

;; 7. Re-entrant table-for-each + table-set! after GC key relocation:
;;    Must neither deadlock on the caller's own pinned cursor nor scramble
;;    slots via mid-iteration in-situ rehash (every key visited exactly once).
(define (test-reentrant-table-for-each-mutation-after-gc)
  (let* ((t (make-table test: eq?))
         (keys (let loop ((i 0) (acc '()))
                 (if (= i 64)
                     acc
                     (let ((k (cons 'reent i)))
                       (table-set! t k i)
                       (loop (+ i 1) (cons k acc)))))))
    (##gc)
    (let ((visited 0))
      (table-for-each
       (lambda (k v)
         (set! visited (+ visited 1))
         (table-set! t k (+ v 1000)))
       t)
      (test-equal visited 64))
    (for-each
     (lambda (k)
       (test-equal (table-ref t k #f) (+ (cdr k) 1000)))
     keys)))

;; 8. Compiler inliner side-effect preservation (#C5-1):
;;    ##gc-hash-table-set!, ##gc-hash-table-rehash!, ##primitive-trylock!,
;;    and production ##serial-number-raw-delete! must never be dead-code-eliminated
;;    when called in effect position.
(define (p5-effect-gcht-set! ht k v)
  (##gc-hash-table-set! ht k v)
  (##void))

(define (p5-effect-gcht-rehash! src dst)
  (##gc-hash-table-rehash! src dst)
  (##void))

(define (p5-effect-trylock! s)
  (##primitive-trylock! s 1 2)
  (##void))

(define (test-inliner-side-effects-and-serial-delete)
  ;; Production ##serial-number-raw-delete! in lib/_system.c
  (let* ((obj (vector 'p5-serial-obj))
         (sn (##object->serial-number obj)))
    (test-assert (fixnum? sn))
    (##serial-number-raw-delete! ##object-to-serial-number-table obj)
    (##serial-number-raw-delete! ##serial-number-to-object-table sn)
    (test-equal #f (##table-ref ##object-to-serial-number-table obj #f))
    (test-equal #f (##table-ref ##serial-number-to-object-table sn #f)))
  ;; Effect-position ##gc-hash-table-set! and ##gc-hash-table-rehash!
  (let ((ht (##gc-hash-table-allocate 16 16 '#f64(0.0 0.45 0.90)))
        (dst (##gc-hash-table-allocate 32 16 '#f64(0.0 0.45 0.90)))
        (k1 (vector 'p5-key)))
    (p5-effect-gcht-set! ht k1 4242)
    (test-equal 4242 (##gc-hash-table-ref ht k1))
    (p5-effect-gcht-rehash! ht dst)
    (test-equal 1 (##gc-hash-table-field-ref dst 2))
    (test-equal 4242 (##gc-hash-table-ref dst k1)))
  ;; Effect-position ##primitive-trylock! (ticketlock on structure: slot 1 = next, slot 2 = current).
  ;; Under UP builds (___SINGLE_THREADED_VMS), primitive ticketlocks are no-ops;
  ;; verify effect-position preservation whenever SMP ticketlocks are active.
  (let ((probe (##structure #f 0 0)))
    (##primitive-lock! probe 1 2)
    (let ((smp-ticketlock? (= 1 (##unchecked-structure-ref probe 1 #f #f))))
      (##primitive-unlock! probe 1 2)
      (let ((lk (##structure #f 0 0)))
        (p5-effect-trylock! lk)
        (if smp-ticketlock?
            (begin
              (test-equal 1 (##unchecked-structure-ref lk 1 #f #f))
              (test-equal 0 (##unchecked-structure-ref lk 2 #f #f))
              (##primitive-unlock! lk 1 2)
              (test-equal 1 (##unchecked-structure-ref lk 2 #f #f)))
            (begin
              (test-equal 0 (##unchecked-structure-ref lk 1 #f #f))
              (test-equal 0 (##unchecked-structure-ref lk 2 #f #f))))))))

;; 9. Zero-GC enclave ___SUBTYPESET confinement (#R5-2):
;;    Mutating the subtype header of an external pinned leaf ___STILL u8vector
;;    inside Zero-GC enclave must trap (code 5) and preserve the original leaf
;;    subtype, while local scratch-arena subtype transitions remain legal.
(define (enclave-subtype-set-ext! u8)
  (##subtype-set! u8 5)
  1)

(define (enclave-subtype-set-local! n)
  (let ((v (##vector n (+ n 1))))
    (##subtype-set! v 5)
    (let ((st (##subtype v)))
      (##subtype-set! v 0)
      st)))

(define (test-zero-gc-enclave-subtype-set-isolation)
  (when (= (catch-zero-gc-violation (lambda () (##with-zero-gc-region enclave-id 7))) 0)
    (let ((leaf-u8 (make-u8vector 65536 #x55)))
      (let ((orig-st (##subtype leaf-u8)))
        (assert-zero-gc-wb-trap!
          (lambda () (##with-zero-gc-region enclave-subtype-set-ext! leaf-u8))
          (lambda () (and (= (##subtype leaf-u8) orig-st)
                          (u8vector? leaf-u8)
                          (= (u8vector-ref leaf-u8 0) #x55))))
        ;; Local arena subtype-set! on scratch object succeeds cleanly.
        (test-equal 5
                    (##with-zero-gc-request-arena-export 32768 enclave-subtype-set-local! 7))
        (##gc)))))

;; 10. Local nursery GC SCHEME_INDEX KEY_MOVED preservation (#R5-3):
;;     Zero-STW local nursery collection must NOT set KEY_MOVED (bit 4) on a
;;     SCHEME_INDEX | MEM_ALLOC_KEYS (144) GC hash table when copying young keys.
(define (test-local-nursery-scheme-index-preserves-key-moved)
  (let ((anchor (let mk ((i 0) (acc '()))
                  (if (= i 4000) acc (mk (+ i 1) (cons (make-vector 64 i) acc)))))
        (ok #f))
    ;; Ensure generational tier is active before spawning worker.
    (let warm ((i 0) (x #f))
      (if (< i 60000) (warm (+ i 1) (make-vector 32 i)) x))
    (let ((th (make-thread
                (lambda ()
                  (let lp ((r 0))
                    (when (< r 4)
                      (let* ((ht (##gc-hash-table-make 144 1 0 7 16))
                             (k  (##vector 'p5-local-key)))
                        (##gc-hash-table-field-set! ht 5 k)
                        (##gc-hash-table-field-set! ht 6 'p5-local-val)
                        (let churn ((i 0) (acc 0))
                          (when (< i 120000)
                            (let ((p (##cons i 1)))
                              (test-equal 0 (##fxand (##gc-hash-table-field-ref ht 1) 4))
                              (churn (##fx+ i 1) (##fx+ acc (##car p)))))))
                      (lp (+ r 1))))
                  (set! ok #t)))))
      (thread-start! th)
      (thread-join! th)
      (test-assert ok)
      (test-equal 4000 (length anchor)))))

(test-zero-gc-set-glo-from-immediates)
(test-still-hints-overflow-recovery)
(test-slow-drift-and-survivor-conservation)
(test-zero-gc-enclave-shrink-isolation)
(test-concurrent-subvector-move-satb)
(test-zero-gc-enclave-gcht-no-lock-leak)
(test-concurrent-gcht-rehash-and-cursors)
(test-reentrant-table-for-each-mutation-after-gc)
(test-inliner-side-effects-and-serial-delete)
(test-zero-gc-enclave-subtype-set-isolation)
(test-local-nursery-scheme-index-preserves-key-moved)
