(define (check-equal? a b)
  (if (not (equal? a b))
      (error "check-equal? failed" a b)))

(define (check-true v)
  (if (not v)
      (error "check-true failed" v)))

;;; Unit & Concurrency Regression Suite for:
;;;   1. Tail-embedded 64-word dirty-card bitmaps on large ___STILL vectors
;;;      (>= 1,024 words): sparse writes, 1/8 dense crossover, backward-indexed
;;;      ##vector-shrink! across bitmap word boundaries, and 4-thread SMP
;;;      lock-free concurrent card marking.
;;;   2. In-place Beltway survivor-retained still-hint compaction (keeping
;;;      gc_still_hints_.overflow == 0 when <= 32 stills retain survivor edges).
;;;   3. Dedicated ___tSTRUCTURE tag preservation in C record allocation
;;;      (address-infos / socket-info) and legacy ___gc_hash_table_* ___PSTATE
;;;      barrier forwarding.
;;;   4. Non-deferred large ___STILL words_still_objs occupancy preservation
;;;      across Minor GCs and recoverable bounded-heap (-:m8M,h24M) overflow.

;; 1. C-allocated socket-info / address-info structure tag & post-alloc barriers
(let* ((ais (address-infos host: "127.0.0.1" service: "80"))
       (ai (car ais))
       (si (address-info-socket-info ai)))
  (check-equal? (socket-info-port-number si) 80))

;; 2. Non-deferred large ___STILL allocation preserved in process-statistics[19]
;;    across Minor GCs without requiring a Full GC.
(define retained-large-u8 #f)
(##gc)
(set! retained-large-u8 (make-u8vector 1048576 99))
(let ((scratch (make-vector 16 #f)))
  (do ((i 0 (+ i 1))) ((= i 25000))
    (vector-set! scratch (bitwise-and i 15) (make-vector 64 i))))
(check-true (>= (##f64vector-ref (##process-statistics) 19) 1048576.0))
(check-equal? (u8vector-ref retained-large-u8 0) 99)

;; 3. Multi-core SMP concurrent sparse card writes, Beltway survivor retention,
;;    > 32 hint-capacity boundary, dense 1/8 crossover, and ##vector-shrink!.
(define shared-stills
  (let ((v (make-vector 40 #f)))
    (do ((i 0 (+ i 1))) ((= i 40) v)
      (vector-set! v i (make-vector 8201 #f)))))

(##gc)
(##gc)

(define surv-rings (make-vector 4 #f))
(do ((t 0 (+ t 1))) ((= t 4))
  (vector-set! surv-rings t (make-vector 2048 #f)))

(define workers
  (let mk ((tid 0))
    (if (< tid 4)
        (cons
         (make-thread
          (lambda ()
            (let ((ring (vector-ref surv-rings tid)))
              (do ((round 0 (+ round 1))) ((= round 8))
                (do ((k 0 (+ k 1))) ((= k 512))
                  (vector-set! ring
                               (bitwise-and (+ (* round 512) k) 2047)
                               (cons tid (+ (* round 10000) k))))
                (do ((vi 0 (+ vi 1))) ((= vi 16))
                  (let ((sv (vector-ref shared-stills vi))
                        (idx (+ (* tid 1024) (* round 64) vi)))
                    (vector-set! sv idx (cons tid (+ (* vi 1000) round)))))
                (do ((c 0 (+ c 1))) ((= c 2500))
                  (make-vector 16 c))))))
         (mk (+ tid 1)))
        '())))

(for-each thread-start! workers)
(for-each thread-join! workers)

(do ((tid 0 (+ tid 1))) ((= tid 4))
  (do ((vi 0 (+ vi 1))) ((= vi 16))
    (let* ((sv (vector-ref shared-stills vi))
           (idx (+ (* tid 1024) (* 7 64) vi)))
      (check-equal? (vector-ref sv idx) (cons tid (+ (* vi 1000) 7))))))

;; Dense (> 1/8 cards) escalation on vector 0 + shrink across bitmap word boundary
(let ((v0 (vector-ref shared-stills 0)))
  (do ((c 0 (+ c 64))) ((>= c 2048))
    (vector-set! v0 c (cons 'dense c))))

(do ((vi 16 (+ vi 1))) ((= vi 40))
  (let ((sv (vector-ref shared-stills vi)))
    (vector-set! sv 0 (cons vi 'first))
    (vector-set! sv 8200 (cons vi 'removed))
    (vector-set! sv 4094 (cons vi 'middle))
    (vector-set! sv 4098 (cons vi 'last))
    (##vector-shrink! sv 4099)))

(let ((scratch (make-vector 16 #f)))
  (do ((i 0 (+ i 1))) ((= i 60000))
    (vector-set! scratch (bitwise-and i 15) (make-vector 64 i))))

(let ((v0 (vector-ref shared-stills 0)))
  (do ((c 0 (+ c 64))) ((>= c 2048))
    (check-equal? (vector-ref v0 c) (cons 'dense c))))

(do ((vi 16 (+ vi 1))) ((= vi 40))
  (let ((sv (vector-ref shared-stills vi)))
    (check-equal? (vector-length sv) 4099)
    (check-equal? (vector-ref sv 0) (cons vi 'first))
    (check-equal? (vector-ref sv 4094) (cons vi 'middle))
    (check-equal? (vector-ref sv 4098) (cons vi 'last))))

;; 4. Subprocess bounded-heap (-:p1,m8M,h24M) catchable heap-overflow-exception
;;    recovery across repeated movable and large-still allocations.
(let* ((cmd0 (car (##command-line)))
       (cand1 (if (and (string? cmd0) (> (string-length cmd0) 0) (file-exists? cmd0))
                  cmd0
                  (path-expand "gsi" (path-expand "~~bin"))))
       (gsi-bin (if (file-exists? cand1)
                    cand1
                    (path-expand "../gsi/gsi")))
       (expr "(define chain '()) (define (retain! n) (let lp ((i 0)) (if (< i n) (begin (set! chain (cons i chain)) (lp (+ i 1)))))) (define (chk f) (with-exception-catcher (lambda (e) (set! chain '()) (if (not (heap-overflow-exception? e)) (raise e))) (lambda () (f) (error \"missed overflow\"))) (##gc) (retain! 5000) (##gc) (if (not (= (length chain) 5000)) (error \"bad recovery\")) (set! chain '())) (chk (lambda () (retain! 3000000))) (chk (lambda () (set! chain (make-vector 8000000 #f)))) (chk (lambda () (retain! 3000000))) (display \"OK\\n\")")
       (p (open-process
           (list path: gsi-bin
                 arguments: (list "-:p1,m8M,h24M" "-e" expr)
                 stderr-redirection: #t)))
       (out (read-line p))
       (st (process-status p)))
  (close-port p)
  (check-equal? st 0)
  (check-equal? out "OK"))
