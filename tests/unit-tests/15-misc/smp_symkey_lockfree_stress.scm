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

(display "SMP_SYMKEY_LOCKFREE_STRESS_OK\n")
