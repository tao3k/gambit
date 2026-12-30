(include "#.scm")

;; SMP stress test for global permanent allocation, symbol/keyword interning,
;; global-variable slot publication, and atomic still-object refcounts.

(define (make-barrier n)
  (let ((mut (make-mutex))
        (cv (make-condition-variable))
        (waiting 0)
        (released #f))
    (lambda ()
      (mutex-lock! mut)
      (set! waiting (+ waiting 1))
      (if (= waiting n)
          (begin
            (set! released #t)
            (condition-variable-broadcast! cv))
          (let loop ()
            (if (not released)
                (begin
                  (mutex-unlock! mut cv)
                  (mutex-lock! mut)
                  (loop)))))
      (mutex-unlock! mut))))

;; 1. Concurrent string->symbol and string->keyword interning + table rehash
;;    + concurrent permanent psection allocation + concurrent GC.
(let* ((nthreads 8)
       (nshared 1200)
       (nunique 400)
       (barrier (make-barrier nthreads))
       (sym-vecs (make-vector nthreads #f))
       (kw-vecs (make-vector nthreads #f))
       (prefix "smp-intern-test-"))
  (let ((ts
         (let loop ((t 0) (acc '()))
           (if (< t nthreads)
               (loop
                (+ t 1)
                (cons
                 (thread-start!
                  (make-thread
                   (lambda ()
                     (barrier)
                     (let ((sv (make-vector nshared #f))
                           (kv (make-vector nshared #f))
                           (tstr (number->string t)))
                       (let iloop ((i 0))
                         (when (< i nshared)
                           (let ((s (string-append prefix (number->string i))))
                             (vector-set! sv i (string->symbol s))
                             (vector-set! kv i (string->keyword s)))
                           (when (and (= t 0) (= (modulo i 200) 0))
                             (##gc))
                           (iloop (+ i 1))))
                       (let uloop ((i 0))
                         (when (< i nunique)
                           (let ((u (string-append prefix "u-" tstr "-" (number->string i))))
                             (string->symbol u)
                             (string->keyword u))
                           (uloop (+ i 1))))
                       (vector-set! sym-vecs t sv)
                       (vector-set! kw-vecs t kv)))))
                 acc))
               acc))))
    (for-each thread-join! ts)
    (let ((sbase (vector-ref sym-vecs 0))
          (kbase (vector-ref kw-vecs 0))
          (bad 0))
      (let tloop ((t 1))
        (when (< t nthreads)
          (let ((sv (vector-ref sym-vecs t))
                (kv (vector-ref kw-vecs t)))
            (let iloop ((i 0))
              (when (< i nshared)
                (when (not (eq? (vector-ref sbase i) (vector-ref sv i)))
                  (set! bad (+ bad 1)))
                (when (not (eq? (vector-ref kbase i) (vector-ref kv i)))
                  (set! bad (+ bad 1)))
                (iloop (+ i 1)))))
          (tloop (+ t 1))))
      (test-equal 0 bad)
      (test-equal (string-append prefix "0") (symbol->string (vector-ref sbase 0)))
      (test-equal (string-append prefix "1199") (keyword->string (vector-ref kbase 1199))))))

;; 2. Concurrent ##make-global-var on shared and distinct symbols must never
;;    assign duplicate multi-VM global cell indices or corrupt glo_list.
(let* ((nthreads 8)
       (nglos 160)
       (barrier (make-barrier nthreads))
       (syms (let loop ((i 0) (v (make-vector nglos #f)))
               (if (< i nglos)
                   (begin
                     (vector-set! v i (string->symbol
                                       (string-append "smp-glo-var-" (number->string i))))
                     (loop (+ i 1) v))
                   v))))
  (let ((ts
         (let loop ((t 0) (acc '()))
           (if (< t nthreads)
               (loop
                (+ t 1)
                (cons
                 (thread-start!
                  (make-thread
                   (lambda ()
                     (barrier)
                     (let iloop ((i 0))
                       (when (< i nglos)
                         (let* ((idx (modulo (+ i (* t 17)) nglos))
                                (s (vector-ref syms idx)))
                           (##make-global-var s))
                         (iloop (+ i 1)))))))
                 acc))
               acc))))
    (for-each thread-join! ts)
    (let ((markers (make-vector nglos #f))
          (bad 0))
      (let iloop ((i 0))
        (when (< i nglos)
          (let ((m (cons 'glo-marker i)))
            (vector-set! markers i m)
            (##global-var-set! (vector-ref syms i) m))
          (iloop (+ i 1))))
      (let iloop ((i 0))
        (when (< i nglos)
          (let ((s (vector-ref syms i))
                (m (vector-ref markers i)))
            (when (not (eq? (##global-var-ref s) m))
              (set! bad (+ bad 1)))
            (when (and (< i 16)
                       (not (eq? (##object->global-var m #f) s)))
              (set! bad (+ bad 1))))
          (iloop (+ i 1))))
      (test-equal 0 bad))))

;; 3. Concurrent still-object refcount inc/dec must preserve exact zero balance
;;    so GC collects the still object and executes its will once unreferenced.
(define (run-still-refcount-race nthreads niters on-collect)
  (let ((barrier (make-barrier nthreads))
        (box (vector (##still-copy (u8vector 11 22 33 44 55 66 77 88)))))
    (make-will (vector-ref box 0) on-collect)
    (##still-obj-refcount-inc! (vector-ref box 0))
    (let ((ts
           (let loop ((t 0) (acc '()))
             (if (< t nthreads)
                 (loop
                  (+ t 1)
                  (cons
                   (thread-start!
                    (make-thread
                     (lambda ()
                       (barrier)
                       (let iloop ((i 0))
                         (when (< i niters)
                           (let ((obj (vector-ref box 0)))
                             (##still-obj-refcount-inc! obj)
                             (##still-obj-refcount-dec! obj))
                           (iloop (+ i 1))))
                       #f)))
                   acc))
                 acc))))
      (for-each thread-join! ts)
      (##still-obj-refcount-dec! (vector-ref box 0))
      (vector-set! box 0 #f)
      #t)))

(let ((collected #f))
  (run-still-refcount-race 8 4000 (lambda (obj) (set! collected #t)))
  (let gcloop ((i 0))
    (when (and (< i 25) (not collected))
      (for-each thread-join!
                (map (lambda (_)
                       (thread-start!
                        (make-thread (lambda () (make-vector 32 #f) #f))))
                     '(1 2 3 4 5 6 7 8)))
      (##gc)
      (thread-sleep! 0.01)
      (gcloop (+ i 1))))
  (test-equal #t collected))

;; 4. Concurrent ##symbol-table-foldl / ##global-var-table-foldl across forced
;;    symbol table growth/rehash must never drop pre-existing symbols or globals.
(let* ((sentinels
        (let loop ((i 0) (acc '()))
          (if (< i 32)
              (let ((s (string->symbol
                        (string-append "smp-fold-sentinel-" (number->string i)))))
                (##make-global-var s)
                (##global-var-set! s i)
                (loop (+ i 1) (cons s acc)))
              acc)))
       (done (vector #f))
       (growers
        (map (lambda (w)
               (thread-start!
                (make-thread
                 (lambda ()
                   (let loop ((i 0))
                     (when (and (not (##vector-ref-acquire done 0)) (< i 1500))
                       (string->symbol
                        (string-append "smp-fold-grow-"
                                       (number->string w) "-"
                                       (number->string i)))
                       (loop (+ i 1))))))))
             '(0 1 2 3)))
       (missed 0))
  (let loop ((r 0))
    (when (< r 12)
      (let ((seen-sym (make-table test: eq?))
            (seen-glo (make-table test: eq?)))
        (##symbol-table-foldl
         (lambda (acc sym)
           (table-set! seen-sym sym #t)
           acc)
         #f)
        (##global-var-table-foldl
         (lambda (acc sym)
           (table-set! seen-glo sym #t)
           acc)
         #f)
        (for-each
         (lambda (s)
           (when (or (not (table-ref seen-sym s #f))
                     (not (table-ref seen-glo s #f)))
             (set! missed (+ missed 1))))
         sentinels))
      (loop (+ r 1))))
  (##vector-cas! done 0 #t #f)
  (for-each thread-join! growers)
  (test-equal 0 missed))

;; 5. Concurrent ##make-jobs / ##add-job! / ##add-job-at-tail! /
;;    ##execute-jobs! / ##execute-and-clear-jobs! conservation under SMP.
(let* ((nthreads 6)
       (per-thread 80)
       (jobs (##make-jobs))
       (counter (vector 0))
       (barrier (make-barrier nthreads))
       (workers
        (let loop ((t 0) (acc '()))
          (if (< t nthreads)
              (loop
               (+ t 1)
               (cons
                (thread-start!
                 (make-thread
                  (lambda ()
                    (barrier)
                    (let iloop ((i 0))
                      (when (< i per-thread)
                        (let ((job (lambda () (##vector-inc! counter 0 1))))
                          (if (even? i)
                              (##add-job! jobs job)
                              (##add-job-at-tail! jobs job)))
                        (when (= (modulo i 13) 0)
                          (##execute-and-clear-jobs! jobs))
                        (iloop (+ i 1))))
                    'ok)))
                acc))
              acc))))
  (for-each (lambda (th) (test-equal 'ok (thread-join! th))) workers)
  (##execute-and-clear-jobs! jobs)
  (test-equal (* nthreads per-thread) (vector-ref counter 0))
  ;; Second drain must execute zero jobs
  (##execute-and-clear-jobs! jobs)
  (test-equal (* nthreads per-thread) (vector-ref counter 0)))
