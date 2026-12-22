(include "#.scm")

;; SMP & Universal-Target stress test for:
;; 1. Lock-free ##vector-cas! CTE mutations (##cte-mutate-top-cte!,
;;    ##top-cte-add-macro!, ##top-cte-add-macro-no-dups!) with concurrent readers.
;; 2. Serialized ##trace / ##untrace / ##break / ##unbreak hook & list bijection.
;; 3. Serialized module-whitelist-add! & module-search-order-add! under SMP.

(define (run-barrier-threads thunks)
  (let* ((n (length thunks))
         (ready 0)
         (go? #f)
         (m (make-mutex 'barrier))
         (cv (make-condition-variable 'barrier)))
    (let ((threads
           (map (lambda (thunk)
                  (thread-start!
                   (make-thread
                    (lambda ()
                      (mutex-lock! m)
                      (set! ready (+ ready 1))
                      (if (= ready n)
                          (begin
                            (set! go? #t)
                            (condition-variable-broadcast! cv))
                          (let wait ()
                            (if (not go?)
                                (begin
                                  (mutex-unlock! m cv)
                                  (mutex-lock! m)
                                  (wait)))))
                      (mutex-unlock! m)
                      (thunk)))))
                thunks)))
      (for-each thread-join! threads))))

(define (test-cte-cas-concurrency nthreads per-thread)
  (let* ((cte (##make-top-cte))
         (done? (vector #f))
         (reader-ok? (vector #t))
         (writer-thunks
          (let loop ((t 0) (acc '()))
            (if (= t nthreads)
                acc
                (loop (+ t 1)
                      (cons
                       (lambda ()
                         (let iloop ((k 0))
                           (if (< k per-thread)
                               (let ((sym (string->symbol
                                           (string-append
                                            "smp-cte-m-"
                                            (number->string t)
                                            "-"
                                            (number->string k)))))
                                 (if (even? k)
                                     (##top-cte-add-macro-no-dups! cte sym k)
                                     (##top-cte-add-macro! cte sym k))
                                 (iloop (+ k 1))))))
                       acc)))))
         (reader
          (thread-start!
           (make-thread
            (lambda ()
              (let rloop ()
                (if (not (##vector-ref-acquire done? 0))
                    (begin
                      (let ((cloned (##top-cte-clone cte)))
                        (if (not (##cte-top? cloned))
                            (##vector-cas! reader-ok? 0 #f #t)))
                      (##cte-lookup (##cte-top-cte cte) 'smp-cte-m-0-0)
                      (thread-yield!)
                      (rloop)))))))))
    (run-barrier-threads writer-thunks)
    (##vector-cas! done? 0 #t #f)
    (thread-join! reader)
    (test-assert (##vector-ref-acquire reader-ok? 0))
    (let ((head (##cte-top-cte cte)))
      (let tloop ((t 0))
        (if (< t nthreads)
            (begin
              (let kloop ((k 0))
                (if (< k per-thread)
                    (let* ((sym (string->symbol
                                 (string-append
                                  "smp-cte-m-"
                                  (number->string t)
                                  "-"
                                  (number->string k))))
                           (res (##cte-lookup head sym)))
                      (test-equal 'macro (vector-ref res 0))
                      (test-equal k (vector-ref res 2))
                      (kloop (+ k 1)))))
              (tloop (+ t 1))))))))

(define (test-trace-break-concurrency nthreads iters)
  (let ((procs (let loop ((i 0) (acc '()))
                 (if (= i 4)
                     acc
                     (loop (+ i 1)
                           (cons (eval '(lambda (x) x)) acc))))))
    (run-barrier-threads
     (let loop ((t 0) (acc '()))
       (if (= t nthreads)
           acc
           (loop (+ t 1)
                 (cons
                  (lambda ()
                    (let iloop ((k 0))
                      (if (< k iters)
                          (let ((p (list-ref procs (modulo (+ t k) (length procs)))))
                            (if (even? t)
                                (begin (##trace p) (##untrace p) (##trace p))
                                (begin (##break p) (##unbreak p) (##break p)))
                            (iloop (+ k 1))))))
                  acc)))))
    (for-each
     (lambda (p)
       (let ((in-t (and (memq p (trace)) #t))
             (in-b (and (memq p (break)) #t))
             (hook (##interp-procedure-default-entry-hook p)))
         (test-assert in-t)
         (test-assert in-b)
         (test-assert (and hook #t))
         (let ((settings (##closure-ref hook 1)))
           (test-equal #t (vector-ref settings 0))
           (test-equal #t (vector-ref settings 1)))))
     procs)
    (for-each
     (lambda (p)
       (##untrace p)
       (##unbreak p)
       (test-assert (not (memq p (trace))))
       (test-assert (not (memq p (break))))
       (test-assert (not (##interp-procedure-default-entry-hook p))))
     procs)))

(define (test-module-config-concurrency nthreads per-thread)
  (let ((saved-wl (##get-module-whitelist))
        (saved-so (##get-module-search-order)))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (module-whitelist-reset!)
        (module-search-order-reset!)
        (run-barrier-threads
         (let loop ((t 0) (acc '()))
           (if (= t nthreads)
               acc
               (loop (+ t 1)
                     (cons
                      (lambda ()
                        (let iloop ((k 0))
                          (if (< k per-thread)
                              (let ((tag (string-append
                                          (number->string t)
                                          "-"
                                          (number->string k))))
                                (module-whitelist-add!
                                 (string-append "example.org/u" tag "/m" tag))
                                (module-search-order-add!
                                 (string-append "/smp-mod-dir-" tag))
                                (iloop (+ k 1))))))
                      acc)))))
        (let ((wl (##get-module-whitelist))
              (so (##get-module-search-order)))
          (test-equal (* nthreads per-thread) (length wl))
          (test-equal (* nthreads per-thread) (length so))))
      (lambda ()
        (##set-module-whitelist! saved-wl)
        (##set-module-search-order! saved-so)))))

;; 4. Exception safety on module-config-mutex:
;;    A caught synchronous UCS-2/NUL conversion exception in
;;    module-search-order-add! must always unlock ##module-config-mutex.
(define (test-module-config-exception-safety)
  (let ((saved-wl (##get-module-whitelist))
        (saved-so (##get-module-search-order)))
    (dynamic-wind
      (lambda () #f)
      (lambda ()
        (for-each
         (lambda (bad)
           (let ((res (with-exception-catcher
                        (lambda (e) 'caught)
                        (lambda ()
                          (module-search-order-add! bad)
                          'ok))))
             (test-equal 'caught res)
             (let ((w (thread-start!
                       (make-thread
                        (lambda ()
                          (module-whitelist-reset!)
                          'completed)))))
               (test-equal 'completed (thread-join! w 2.0 'timeout)))))
         (list (string (integer->char 0))
               (string (integer->char #x1f600)))))
      (lambda ()
        (##set-module-whitelist! saved-wl)
        (##set-module-search-order! saved-so)))))

(define procs
  (cond-expand
   (js 2)
   (else (max 2 (min 8 (##current-vm-processor-count))))))

(test-cte-cas-concurrency procs (cond-expand (js 8) (else 24)))
(test-trace-break-concurrency procs (cond-expand (js 10) (else 40)))
(cond-expand
 (js #f) ;; ##get-module-whitelist is C-runtime only in _univlib.scm
 (else
  (test-module-config-concurrency procs 16)
  (test-module-config-exception-safety)))
