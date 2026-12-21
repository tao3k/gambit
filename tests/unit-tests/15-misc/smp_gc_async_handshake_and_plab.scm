(include "#.scm")

;;; Adversarial unit tests for:
;;;   1. Core-private zero-global-STW Mature PLAB promotion (cyclic graphs,
;;;      single-identity eq? coherence, and cross-generation card dirtying).
;;;   2. Asynchronous two-handshake Concurrent SATB Major GC (IM_SYNC1 ->
;;;      IM_SYNC2 -> CONCURRENT_MARK -> RM_SYNC1 -> RM_SYNC2 -> CONCURRENT_SWEEP)
;;;      under blocking-FFI park/unpark, deep-stack return-barrier, tight
;;;      non-allocating loops, and concurrent mature mutations.

(define (make-mature-tree depth val)
  (if (fx= depth 0)
      (vector val (fx+ val 1) (cons val (fx+ val 2)))
      (cons (make-mature-tree (fx- depth 1) val)
            (make-mature-tree (fx- depth 1) (fx+ val 1)))))

(define (verify-tree t depth val)
  (if (fx= depth 0)
      (and (vector? t)
           (fx= (vector-ref t 0) val)
           (fx= (vector-ref t 1) (fx+ val 1))
           (pair? (vector-ref t 2))
           (fx= (car (vector-ref t 2)) val)
           (fx= (cdr (vector-ref t 2)) (fx+ val 2)))
      (and (pair? t)
           (verify-tree (car t) (fx- depth 1) val)
           (verify-tree (cdr t) (fx- depth 1) (fx+ val 1)))))

;;; 1. Seed a mature ring (>10 MiB) so asynchronous Major GC cycles fire
;;;    repeatedly while worker threads allocate locally and mutate shared slots.
(define shared-ring (make-vector 128 #f))

(let loop ((i 0))
  (when (fx< i 128)
    (vector-set! shared-ring i (make-mature-tree 8 (fx* i 13)))
    (loop (fx+ i 1))))
(##gc)

;;; External young/survivor anchor stored inside PLAB-promoted cyclic nodes to
;;; exercise cross-generation card dirtying during core-private promotion.
(define external-young-box (vector (cons 'ext-a (cons 'ext-b 42))))

(define (shared-ring-ref slot)
  (##vector-cas! shared-ring slot #f #f))

(define (shared-ring-swap! slot new-val)
  (let loop ((cur (##vector-cas! shared-ring slot #f #f)))
    (let ((prev (##vector-cas! shared-ring slot new-val cur)))
      (if (eq? prev cur)
          cur
          (loop prev)))))

(define (local-plab-worker id)
  (let outer ((round 0))
    (when (fx< round 25)
      (let* ((ext (vector-ref external-young-box 0))
             (head (cons round ext)))
        (let inner ((k 0) (cur head))
          (if (fx< k 2500)
              (inner (fx+ k 1) (cons (vector id round k ext) cur))
              (begin
                (set-cdr! head cur)
                (test-eqv (and (pair? head) (eq? (cdr head) cur)) #t)
                (test-eqv (eq? (vector-ref (car cur) 3) ext) #t)))))
      (let* ((slot (modulo (fx+ id (fx* round 7)) 128))
             (old (shared-ring-swap! slot (make-mature-tree 8 (fx* slot 13)))))
        (test-eqv (verify-tree old 8 (fx* slot 13)) #t))
      (outer (fx+ round 1)))))

(define (park-unpark-worker id)
  (let loop ((r 0))
    (when (fx< r 30)
      (thread-sleep! 0.002)
      (let* ((slot (modulo (fx+ id (fx* r 11)) 128))
             (old (shared-ring-swap! slot (make-mature-tree 8 (fx* slot 13)))))
        (test-eqv (verify-tree old 8 (fx* slot 13)) #t)
        (test-eqv (verify-tree (shared-ring-ref slot) 8 (fx* slot 13)) #t))
      (loop (fx+ r 1)))))

(define (deep-stack-worker id)
  (define (dive n anchor)
    (if (fx= n 0)
        (let* ((slot (modulo id 128))
               (t (shared-ring-ref slot)))
          (test-eqv (verify-tree t 8 (fx* slot 13)) #t)
          (cons anchor t))
        (let ((res (dive (fx- n 1) (cons n anchor))))
          (test-eqv (pair? res) #t)
          res)))
  (let loop ((r 0))
    (when (fx< r 15)
      (let ((rval (dive 450 (vector id r))))
        (test-eqv (and (pair? rval) (pair? (car rval))) #t))
      (loop (fx+ r 1)))))

(define workers-done-box (vector #f))

(define (tight-loop-worker)
  (let loop ((i 0) (acc 0))
    (if (and (fx< i 3000000)
             (or (fx< i 400000)
                 (not (vector-ref workers-done-box 0))))
        (loop (fx+ i 1) (fx+ acc (fxand i 7)))
        (test-eqv (fx> acc 0) #t))))

(let ((gc-workers
       (list (make-thread (lambda () (local-plab-worker 1)))
             (make-thread (lambda () (local-plab-worker 2)))
             (make-thread (lambda () (park-unpark-worker 3)))
             (make-thread (lambda () (park-unpark-worker 4)))
             (make-thread (lambda () (deep-stack-worker 5)))))
      (tight-th (make-thread tight-loop-worker)))
  (thread-start! tight-th)
  (for-each thread-start! gc-workers)
  (for-each thread-join! gc-workers)
  (vector-set! workers-done-box 0 #t)
  (thread-join! tight-th))

;;; 2. Verify all mature ring entries and external-young anchor survived intact.
(##gc)
(let loop ((i 0))
  (when (fx< i 128)
    (test-eqv (verify-tree (vector-ref shared-ring i) 8 (fx* i 13)) #t)
    (loop (fx+ i 1))))
(let ((ext (vector-ref external-young-box 0)))
  (test-eqv (and (pair? ext)
                   (eq? (car ext) 'ext-a)
                   (pair? (cdr ext))
                   (eq? (cadr ext) 'ext-b)
                   (fx= (cddr ext) 42))
              #t))
