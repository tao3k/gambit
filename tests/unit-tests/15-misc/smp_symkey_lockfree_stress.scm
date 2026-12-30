;;; SMP stress & DRF-0 test for seqlock-guarded lock-free symbol/keyword lookup
;;; under concurrent multi-core hot hits, confirmed misses, predicate checks,
;;; and continuous fresh interns forcing multiple table resizes.

(define (assert-eq! label a b)
  (if (not (eq? a b))
      (error (string-append "assert-eq! failed: " label) a b)))

(define (assert-equal! label a b)
  (if (not (equal? a b))
      (error (string-append "assert-equal! failed: " label) a b)))

(define (assert-true! label v)
  (if (not v)
      (error (string-append "assert-true! failed: " label) v)))

;; Pre-intern a hot working set of symbols and keywords across many buckets.
(define hot-count 256)
(define hot-sym-names
  (let ((v (make-vector hot-count)))
    (let lp ((i 0))
      (if (< i hot-count)
          (begin
            (vector-set! v i (string-append "lf-hot-sym-" (number->string i)))
            (lp (+ i 1)))
          v))))

(define hot-key-names
  (let ((v (make-vector hot-count)))
    (let lp ((i 0))
      (if (< i hot-count)
          (begin
            (vector-set! v i (string-append "lf-hot-key-" (number->string i)))
            (lp (+ i 1)))
          v))))

(define hot-syms
  (let ((v (make-vector hot-count)))
    (let lp ((i 0))
      (if (< i hot-count)
          (begin
            (vector-set! v i (string->symbol (vector-ref hot-sym-names i)))
            (lp (+ i 1)))
          v))))

(define hot-keys
  (let ((v (make-vector hot-count)))
    (let lp ((i 0))
      (if (< i hot-count)
          (begin
            (vector-set! v i (string->keyword (vector-ref hot-key-names i)))
            (lp (+ i 1)))
          v))))

;; Names guaranteed never to be interned (exercises lock-free confirmed miss path).
(define miss-names
  (vector "lf-never-interned-alpha-0"
          "lf-never-interned-beta-1"
          "lf-never-interned-gamma-2"
          "lf-never-interned-delta-3"))

(define fresh-per-writer 2500)
(define reader-iters 15000)

(define (make-writer-thread wid shared-race-count)
  (make-thread
   (lambda ()
     (let ((prefix-sym (string-append "lf-w" (number->string wid) "-sym-"))
           (prefix-key (string-append "lf-w" (number->string wid) "-key-")))
       ;; Phase 1: Interleave shared-name races (all writers race to intern
       ;; the same fresh names) and unique fresh interns to trigger multiple
       ;; symbol_table & keyword_table resizes concurrently with readers.
       (let lp ((i 0))
         (if (< i fresh-per-writer)
             (let* ((s-name (string-append prefix-sym (number->string i)))
                    (k-name (string-append prefix-key (number->string i)))
                    (s1 (string->symbol s-name))
                    (s2 (##find-interned-symbol s-name))
                    (k1 (string->keyword k-name))
                    (k2 (##find-interned-keyword k-name)))
               (assert-eq! "writer-sym-eq" s1 s2)
               (assert-eq! "writer-key-eq" k1 k2)
               (assert-equal! "writer-sym-str" (symbol->string s1) s-name)
               (assert-equal! "writer-key-str" (keyword->string k1) k-name)
               (assert-true! "writer-sym-interned" (##symbol-interned? s1))
               (assert-true! "writer-key-interned" (##keyword-interned? k1))
               (if (< i shared-race-count)
                   (let* ((rs-name (string-append "lf-shared-sym-" (number->string i)))
                          (rk-name (string-append "lf-shared-key-" (number->string i)))
                          (rs (string->symbol rs-name))
                          (rk (string->keyword rk-name)))
                     (assert-eq! "shared-sym-find" rs (##find-interned-symbol rs-name))
                     (assert-eq! "shared-key-find" rk (##find-interned-keyword rk-name))))
               (lp (+ i 1)))
             'writer-ok))))))

(define (make-reader-thread rid)
  (make-thread
   (lambda ()
     (let lp ((i 0))
       (if (< i reader-iters)
           (let* ((idx (modulo (+ i (* rid 31)) hot-count))
                  (sn (vector-ref hot-sym-names idx))
                  (kn (vector-ref hot-key-names idx))
                  (es (vector-ref hot-syms idx))
                  (ek (vector-ref hot-keys idx))
                  (gs1 (string->symbol sn))
                  (gs2 (##find-interned-symbol sn))
                  (gk1 (string->keyword kn))
                  (gk2 (##find-interned-keyword kn)))
             (assert-eq! "reader-sym-make" gs1 es)
             (assert-eq! "reader-sym-find" gs2 es)
             (assert-eq! "reader-key-make" gk1 ek)
             (assert-eq! "reader-key-find" gk2 ek)
             (assert-true! "reader-sym-interned" (##symbol-interned? es))
             (assert-true! "reader-key-interned" (##keyword-interned? ek))
             (if (= (modulo i 16) 0)
                 (let ((mn (vector-ref miss-names (modulo i 4))))
                   (assert-eq! "reader-sym-miss" (##find-interned-symbol mn) #f)
                   (assert-eq! "reader-key-miss" (##find-interned-keyword mn) #f)))
             (lp (+ i 1)))
           'reader-ok)))))

(define writers
  (list (make-writer-thread 0 400)
        (make-writer-thread 1 400)))

(define readers
  (list (make-reader-thread 0)
        (make-reader-thread 1)
        (make-reader-thread 2)
        (make-reader-thread 3)))

(for-each thread-start! (append writers readers))
(for-each (lambda (t) (assert-true! "thread-result" (memq (thread-join! t) '(writer-ok reader-ok))))
          (append writers readers))

;; Verify every shared-race symbol/keyword has exact singleton identity.
(let lp ((i 0))
  (if (< i 400)
      (let* ((rs-name (string-append "lf-shared-sym-" (number->string i)))
             (rk-name (string-append "lf-shared-key-" (number->string i)))
             (s1 (##find-interned-symbol rs-name))
             (s2 (string->symbol rs-name))
             (k1 (##find-interned-keyword rk-name))
             (k2 (string->keyword rk-name)))
        (assert-true! "final-shared-sym-found" (symbol? s1))
        (assert-eq! "final-shared-sym-eq" s1 s2)
        (assert-true! "final-shared-key-found" (keyword? k1))
        (assert-eq! "final-shared-key-eq" k1 k2)
        (lp (+ i 1)))))

;; Trigger a full GC check to ensure permanent tables & strings are intact.
(##gc)

;; Phase 2: Lazy mature uninterned symbol/keyword CAS materialization
;; (`___gc_slot_cas_barrier` in `##symbol->string` / `##keyword->string`) &
;; bulk `subvector-move!` / `##subvalues-move!` range write barrier
;; (`___GC_WRITE_BARRIER_RANGE`) across concurrent SMP local-nursery & Minor/Full GCs.
(define lazy-count 1024)
(define lazy-syms (make-vector lazy-count #f))
(define lazy-keys (make-vector lazy-count #f))
(define mature-dst-vec (make-vector lazy-count #f))
(define mature-dst-vals (##make-values lazy-count #f))

(let lp ((i 0))
  (if (< i lazy-count)
      (begin
        (vector-set! lazy-syms i (##make-uninterned-symbol (+ 50000 i) (+ 100 i)))
        (vector-set! lazy-keys i (##make-uninterned-keyword (+ 70000 i) (+ 200 i)))
        (lp (+ i 1)))))

;; Promote lazy uninterned symbols/keywords and destination containers into Mature space.
(##gc)
(##gc)

(define (make-lazy-materializer-thread tid)
  (make-thread
   (lambda ()
     (let lp ((step 0))
       (if (< step lazy-count)
           (let* ((idx (modulo (+ step (* tid 257)) lazy-count))
                  (sym (vector-ref lazy-syms idx))
                  (key (vector-ref lazy-keys idx))
                  (expected-s (string-append "g" (number->string (+ 50000 idx))))
                  (expected-k (string-append "g" (number->string (+ 70000 idx))))
                  (got-s (symbol->string sym))
                  (got-k (keyword->string key)))
             (assert-equal! "lazy-uninterned-sym-str" got-s expected-s)
             (assert-equal! "lazy-uninterned-key-str" got-k expected-k)
             ;; Bulk copy freshly allocated young strings into mature vector/values slices
             ;; while allocating transient young churn to trigger local-nursery & Minor GCs.
             (if (= tid 0)
                 (let ((src-v (vector (string-append "mv-" (number->string idx))))
                       (src-vals (##values (string-append "val-" (number->string idx)) 'pad)))
                   (subvector-move! src-v 0 1 mature-dst-vec idx)
                   (##subvalues-move! src-vals 0 1 mature-dst-vals idx)))
             (if (= (modulo step 32) 0)
                 (let churn ((k 0) (acc '()))
                   (if (< k 512)
                       (churn (+ k 1) (cons (make-string 32 #\x) acc))
                       (assert-true! "churn-nonempty" (pair? acc)))))
             (lp (+ step 1)))
           'lazy-ok)))))

(define lazy-threads
  (list (make-lazy-materializer-thread 0)
        (make-lazy-materializer-thread 1)
        (make-lazy-materializer-thread 2)
        (make-lazy-materializer-thread 3)))

(for-each thread-start! lazy-threads)
(for-each (lambda (t) (assert-eq! "lazy-thread-join" (thread-join! t) 'lazy-ok))
          lazy-threads)

;; Force Full GC (`FULL_COMPACT`) scanning every mature uninterned symbol/keyword name
;; and every bulk-moved mature vector/values slot.
(##gc)

(let lp ((i 0))
  (if (< i lazy-count)
      (begin
        (assert-equal! "post-gc-lazy-sym"
                       (symbol->string (vector-ref lazy-syms i))
                       (string-append "g" (number->string (+ 50000 i))))
        (assert-equal! "post-gc-lazy-key"
                       (keyword->string (vector-ref lazy-keys i))
                       (string-append "g" (number->string (+ 70000 i))))
        (assert-equal! "post-gc-subvect-move"
                       (vector-ref mature-dst-vec i)
                       (string-append "mv-" (number->string i)))
        (assert-equal! "post-gc-subvalues-move"
                       (##values-ref mature-dst-vals i)
                       (string-append "val-" (number->string i)))
        (lp (+ i 1)))))

(display "SMP_SYMKEY_LOCKFREE_STRESS_OK\n")
