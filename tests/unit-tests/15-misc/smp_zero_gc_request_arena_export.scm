(include "#.scm")

;; End-to-end test for Two-Phase Safe Scoped Request Arena Export (Path R3):
;;   1. Works in BOTH interpreted (gsi) via builtin ___PERM primitives and
;;      compiled (gsc) via compiled request handlers allocating temporary lists
;;      in the O(1) bump-reset hot_arena and exporting flat leaf u8vector/string.
;;   2. Non-leaf scratch escape (returning a pair allocated in hot_arena) is
;;      strictly rejected fail-closed with violation code 4 (ESCAPE).
;;   3. Concurrent sibling GC storm while exporting flat leaf results.

(declare (standard-bindings) (extended-bindings) (block))

(define (req-return-arg x) x)

(define (req-build-response n)
  (declare (not safe))
  (let loop ((i 0) (acc '()))
    (if (fx< i 32)
        (loop (fx+ i 1) (cons (fx+ n i) acc))
        (let ((out (make-u8vector 16 0)))
          (let fill ((j 0) (cur acc))
            (if (fx< j 16)
                (begin
                  (u8vector-set! out j (fxand (car cur) 255))
                  (fill (fx+ j 1) (cdr cur)))
                out))))))

(define (req-build-string n)
  (declare (not safe))
  (let ((s (make-string 8 #\a)))
    (string-set! s 0 (integer->char (fx+ 65 (fxand n 15))))
    s))

(define (req-bad-pair-escape n)
  (cons n (cons (fx+ n 1) '())))

(define (catch-violation thunk)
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

;; A. Works in BOTH gsi and gsc using permanent builtin allocators!
(let ((u (##with-zero-gc-request-arena-export 4096 ##make-u8vector 16 42)))
  (test-assert (u8vector? u))
  (test-equal (u8vector-length u) 16)
  (test-equal (u8vector-ref u 0) 42)
  (test-equal (u8vector-ref u 15) 42))

(let ((s (##with-zero-gc-request-arena-export 4096 ##make-string 8 #\Z)))
  (test-assert (string? s))
  (test-equal (string-length s) 8)
  (test-equal (string-ref s 0) #\Z))

;; Non-leaf pair escape MUST be rejected fail-closed with violation code 6 (ESCAPE)!
(test-eqv (catch-violation
           (lambda () (##with-zero-gc-request-arena-export 4096 ##cons 1 2)))
          6)

;; Strict ##with-zero-gc-scratch-region MUST still reject even u8vector escape!
(test-eqv (catch-violation
           (lambda () (##with-zero-gc-scratch-region 4096 ##make-u8vector 16 42)))
          6)

;; B. Compiled-kernel full microservice request-arena & SMP storm suite
(let ((is-compiled (= (catch-violation
                       (lambda () (##with-zero-gc-region req-return-arg 7)))
                      0)))
  (when is-compiled
    (let loop ((i 0))
      (when (fx< i 2000)
        (let ((u (##with-zero-gc-request-arena-export 4096 req-build-response i)))
          (test-assert (u8vector? u))
          (test-equal (u8vector-length u) 16)
          (test-equal (u8vector-ref u 0) (fxand (fx+ i 31) 255)))
        (let ((s (##with-zero-gc-request-arena-export 4096 req-build-string i)))
          (test-assert (string? s))
          (test-equal (string-length s) 8)
          (test-equal (string-ref s 0) (integer->char (fx+ 65 (fxand i 15)))))
        (loop (fx+ i 1))))

    (test-eqv (catch-violation
               (lambda () (##with-zero-gc-request-arena-export 4096 req-bad-pair-escape 7)))
              6)

    (let* ((stop (box #f))
           (worker
            (make-thread
             (lambda ()
               (let churn ((k 0))
                 (when (not (unbox stop))
                   (make-vector 256 k)
                   (if (fx= (fxand k 63) 0) (##gc))
                   (churn (fx+ k 1))))))))
      (thread-start! worker)
      (let loop ((i 0))
        (when (fx< i 500)
          (let ((u (##with-zero-gc-request-arena-export 4096 req-build-response i)))
            (test-assert (u8vector? u))
            (test-equal (u8vector-ref u 0) (fxand (fx+ i 31) 255)))
          (loop (fx+ i 1))))
      (set-box! stop #t)
      (thread-join! worker))))
