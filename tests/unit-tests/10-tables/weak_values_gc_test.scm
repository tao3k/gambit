(include "#.scm")

;; Regression test for ##table-access when GC reclaims a weak-values entry
;; during a non-eq? test callback (table-ref must not leak ___UNUSED/#<unknown>,
;; table-set! update must not be dropped, and table-set! delete must not
;; underflow table-length).

(define (make-gc-equal-table)
  (make-table test: (lambda (a b) (##gc) (equal? a b))
              hash: equal?-hash
              weak-values: #t))

;; 1. table-ref returns default instead of ___UNUSED (#<unknown>)
(let ((ht (make-gc-equal-table))
      (k (list 'x 'y)))
  (table-set! ht k (vector 123))
  (test-equal 'miss (table-ref ht (list 'x 'y) 'miss))
  (test-equal 0 (table-length ht)))

;; 2. table-set! update after GC reclamation during test inserts cleanly
(let ((ht (make-gc-equal-table))
      (k (list 'x 'y))
      (pinned (vector 'new-val)))
  (table-set! ht k (vector 123))
  (table-set! ht (list 'x 'y) pinned)
  (test-equal 1 (table-length ht))
  (test-eq pinned (table-ref ht (list 'x 'y) 'miss)))

;; 3. table-set! delete after GC reclamation during test does not underflow count
(let* ((ht (make-gc-equal-table))
       (k (list 'x 'y))
       (live-vals (let loop ((i 0) (acc '()))
                    (if (< i 12)
                        (let ((v (vector i)))
                          (table-set! ht (list 'live i) v)
                          (loop (+ i 1) (cons v acc)))
                        acc))))
  (table-set! ht k (vector 999))
  (table-set! ht (list 'x 'y))
  (test-equal 12 (table-length ht))
  ;; Keep live-vals rooted across the delete and length check.
  (test-equal 12 (length live-vals)))

;; 4. Re-entrant resize inside test restarts against the current gcht
(let* ((ht #f)
       (resized? #f)
       (k (list 'target))
       (pinned (vector 'ok)))
  (set! ht
        (make-table
         test: (lambda (a b)
                 (if (not resized?)
                     (begin
                       (set! resized? #t)
                       (let loop ((i 0))
                         (if (< i 64)
                             (begin
                               (table-set! ht (list 'extra i) i)
                               (loop (+ i 1)))))))
                 (equal? a b))
         hash: equal?-hash))
  (table-set! ht k pinned)
  (test-eq pinned (table-ref ht (list 'target) 'miss)))
