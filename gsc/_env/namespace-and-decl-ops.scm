(define (env-namespace-lookup-both env name)
  (let loop ((lst (env-namespace-ref env)))
    (if (pair? lst)
        (let* ((x (car lst))
               (space (car x))
               (aliases (cdr x)))
          (if (null? aliases)
              (cons (make-full-name space name) x)
              (let ((a (assq name aliases)))
                (if a
                    (cons (make-full-name space (cdr a))
                          x)
                    (loop (cdr lst))))))
        #f)))


;; One index per macro-list object. The first binding in the list wins, matching
;; the previous left-to-right scan. A new list is a new binding generation, so
;; the index is not reused for a different list, parent, or namespace.
;; A generation that only conses onto an already indexed tail shares that tail
;; index. The new binding is an overlay and wins over the same name in the tail.
;; Long unindexed spines still build one table. Overlay chains flatten so a
;; lookup does not walk every generation.
(define macro-list-index (make-table 'test: eq? 'weak-keys: #t))
(define macro-index-miss (cons 'macro-index-miss '()))
(define macro-overlay-limit 32)

(define (macro-list-cached lst)
  (table-ref macro-list-index lst #f))

(define (macro-list-empty)
  (make-table 'test: eq?))

(define (macro-list-ref node name)
  (let loop ((node node))
    (cond ((table? node)
           (table-ref node name macro-index-miss))
          ((eq? (vector-ref node 1) name)
           (vector-ref node 2))
          (else
           (loop (vector-ref node 3))))))

(define (macro-list-flatten node)
  (let ((index (macro-list-empty)))
    (let loop ((node node))
      (cond ((table? node)
             (table-for-each
               (lambda (k v)
                 (if (eq? (table-ref index k macro-index-miss)
                          macro-index-miss)
                     (table-set! index k v)))
               node))
            (else
             (let ((name (vector-ref node 1)))
               (if (eq? (table-ref index name macro-index-miss)
                        macro-index-miss)
                   (table-set! index name (vector-ref node 2))))
             (loop (vector-ref node 3)))))
    index))

(define (macro-list-extend name value base)
  (let ((depth (if (table? base)
                   1
                   (+ 1 (vector-ref base 4)))))
    (if (> depth macro-overlay-limit)
        (let ((index (macro-list-flatten base)))
          (table-set! index name value)
          index)
        (vector 'macro-overlay name value base depth))))

(define (macro-list-prefix-length lst limit)
  (let loop ((lst lst) (n 0))
    (cond ((>= n limit) n)
          ((or (not (pair? lst)) (macro-list-cached lst)) n)
          (else (loop (cdr lst) (+ n 1))))))

(define (macro-list-suffix lst n)
  (if (= n 0)
      lst
      (macro-list-suffix (cdr lst) (- n 1))))

(define (macro-list-overlay-prefix lst base n)
  (if (= n 0)
      base
      (let ((rest (macro-list-overlay-prefix (cdr lst) base (- n 1))))
        (let ((head (car lst)))
          (macro-list-extend (car head) (cdr head) rest)))))

(define (macro-list-table macros)
  (or (table-ref macro-list-index macros #f)
      (let ((n (macro-list-prefix-length macros macro-overlay-limit)))
        (if (and (> n 0) (< n macro-overlay-limit))
            (let* ((suffix (macro-list-suffix macros n))
                   (base (or (macro-list-cached suffix)
                             (macro-list-empty)))
                   (index (macro-list-overlay-prefix macros base n)))
              (table-set! macro-list-index macros index)
              index)
            (let ((index (make-table 'test: eq?)))
              (let loop ((lst macros))
                (if (pair? lst)
                    (let ((name (caar lst)))
                      (if (eq? (table-ref index name macro-index-miss)
                               macro-index-miss)
                          (table-set! index name (cdar lst)))
                      (loop (cdr lst)))))
              (table-set! macro-list-index macros index)
              index)))))

(define (env-lookup env name stop-at-first-frame? proc)
  (define (search env name full?)
    (if full?
        (search* env name #t)
        (let ((full-name-and-ns (env-namespace-lookup-both env name)))
          (if full-name-and-ns
              (let ((full-name (car full-name-and-ns))
                    (ns (cdr full-name-and-ns))
                    (ext (env-externals-ref env)))
                (table-set! ext
                            full-name
                            ns)
                (search* env (car full-name-and-ns) #t))
              (search* env name #f)))))

  (define (search* env name full?)

    (define (search-macros macros)
      (let ((hit (macro-list-ref (macro-list-table macros) name)))
        (if (not (eq? hit macro-index-miss))
            (proc env name hit)
            (let ((var (env-frame-lookup-var env name))
                  (parent (env-parent-ref env)))
              (cond (var (proc env name var))
                    ((or stop-at-first-frame? (not parent)) (proc env name #f))
                    (else (search parent name full?)))))))

    (search-macros (env-macros-ref env)))

  (search env name (full-name? name)))

(define (namespace-valid? str)     ;; non-null name followed by a "#" at end
  (let ((len (string-length str))) ;; is valid as is the special prefix ""
    (or (= len 0)
        (and (>= len 2)
             (char=? (string-ref str (- len 1)) #\#)))))

