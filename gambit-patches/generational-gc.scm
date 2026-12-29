;;; Keep young objects alive only through previously collected containers.
;;; Exercise both the interpreter primitives and the generated store macros.
(declare (standard-bindings) (extended-bindings))

(define-type cell value)

;; Numeric addresses exercise the runtime's C allocation of both record
;; types, including the dedicated structure tag in Gerbil builds.
(let* ((ai (car (address-infos host: "127.0.0.1" service: "80")))
       (si (address-info-socket-info ai)))
  (if (not (= 80 (socket-info-port-number si)))
      (error "bad C-allocated socket record")))

(define old-pair (cons #f #f))
(define old-box (box #f))
(define old-cell (make-cell #f))
(define old-table (make-table test: eq?))
(define old-vector (make-vector 32 #f))
(define old-large (make-vector 4096 #f))
(define scratch (make-vector 16 #f))
(define captured
  (let ((x #f))
    (cons (lambda (v) (set! x v)) (lambda () x))))

;; Capture a non-tail call. Once it returns, this continuation is never
;; resumed. The interpreter and native code use different frame layouts.
(define (capture x)
  (let ((k (continuation-capture (lambda (k) k))))
    (cons k x)))
(define saved (car (capture (list 'marker))))
(define slot
  (let loop ((i 1))
    (cond ((> i (##continuation-fs saved)) (error "no live frame slot"))
          ((and (not (= i (##continuation-link saved)))
                (##continuation-slot-live? saved i))
           i)
          (else (loop (+ i 1))))))

;; C helpers without a local processor state must be able to use normal
;; setters. The owner expression must run once, even on a barrier miss.
(cond-expand
 ((compilation-target C)
  (c-declare #<<c
static int store_field (___SCMOBJ v, ___SCMOBJ x)
{
  int owners = 0;
  ___FIELD_SET(VECTOR,(owners++,v),1024,x);
  return owners;
}
c
)
  ;; Exercise the C entry points that have no processor argument.
  (define legacy-table (##gc-hash-table-allocate 512 0 '#f64(.2 .5 .8)))
  (define legacy-set!
    (c-lambda (scheme-object scheme-object scheme-object) scheme-object
      "___result = ___EXT(___gc_hash_table_set)(___arg1, ___arg2, ___arg3);"))
  (define legacy-ref
    (c-lambda (scheme-object scheme-object) scheme-object
      "___result = ___EXT(___gc_hash_table_ref)(___arg1, ___arg2);"))
  (define store-field! (c-lambda (scheme-object scheme-object) int "store_field")))
 (else
  (define (store-field! v x) (vector-set! v 1024 x) 1)))

(define (populate! n)
  (if (not (= 1 (store-field! old-large (cons n 'field))))
      (error "field setter evaluated its owner more than once"))
  (cond-expand
   ((compilation-target C) (legacy-set! legacy-table 42 (cons n 'legacy)))
   (else (void)))
  (##continuation-set! saved slot (cons n 'frame))
  (set-car! old-pair (cons n 'car))
  (set-cdr! old-pair (cons n 'cdr))
  (set-box! old-box (cons n 'box))
  (cell-value-set! old-cell (cons n 'cell))
  ((car captured) (cons n 'closure))
  (table-set! old-table 'key (cons n 'table))
  (let ((old (vector-ref old-vector 0)))
    (if (not (eq? old (##vector-cas! old-vector 0 (cons n 'cas) old)))
        (error "successful CAS returned the wrong value"))
    (##vector-cas! old-vector 0 'wrong old))
  (let ((v (make-vector 256 #f)))
    (do ((i 0 (+ i 1))) ((= i 256))
      (vector-set! v i (cons n i)))
    (subvector-move! v 0 256 old-large 126)))

(define (verify n)
  (let ((check (lambda (p tag)
                 (if (not (and (pair? p) (eqv? (car p) n) (eq? (cdr p) tag)))
                     (error "lost an old-to-young reference" n tag)))))
    (check (vector-ref old-large 1024) 'field)
    (cond-expand
     ((compilation-target C) (check (legacy-ref legacy-table 42) 'legacy))
     (else (void)))
    (check (##continuation-ref saved slot) 'frame)
    (check (car old-pair) 'car)
    (check (cdr old-pair) 'cdr)
    (check (unbox old-box) 'box)
    (check (cell-value old-cell) 'cell)
    (check ((cdr captured)) 'closure)
    (check (table-ref old-table 'key) 'table)
    (check (vector-ref old-vector 0) 'cas)
    (do ((i 0 (+ i 1))) ((= i 256))
      (check (vector-ref old-large (+ 126 i)) i))))

;; A large allocation is charged immediately. A minor collection must
;; count it even if no full collection has seen the object yet.
(define retained #f)
(##gc)
(set! retained (make-u8vector 1048576 99))
(do ((n 0 (+ n 1))) ((= n 16))
  (populate! n)
  ;; Allocate enough to cross the nursery repeatedly, without requesting
  ;; a full collection or retaining a second reference to the test values.
  (do ((i 0 (+ i 1))) ((= i 20000))
    (vector-set! scratch (bitwise-and i 15) (make-vector 64 i)))
  (verify n)
  (if (or (< (##f64vector-ref (##process-statistics) 19) 1048576)
          (not (= 99 (u8vector-ref retained 0))))
      (error "missing live still allocation" n)))
(##gc)
(verify 15)
;; Cross both the 32-entry still hint limit and the bitmap word boundary.
;; A shrink must discard the tail without losing preceding dirty cards.
(define stills (make-vector 40))
(do ((i 0 (+ i 1))) ((= i 40))
  (vector-set! stills i (make-vector 8201 #f)))
(##gc)
(do ((i 0 (+ i 1))) ((= i 40))
  (let ((v (vector-ref stills i)))
    (vector-set! v 0 (cons i 'first))
    (vector-set! v 8200 (cons i 'removed))
    (vector-set! v 4094 (cons i 'middle))
    (vector-set! v 4098 (cons i 'last))
    (##vector-shrink! v 4099)))
(do ((i 0 (+ i 1))) ((= i 100000))
  (vector-set! scratch (bitwise-and i 15) (make-vector 64 i)))
(do ((i 0 (+ i 1))) ((= i 40))
  (let ((v (vector-ref stills i)))
    (if (not (and (equal? (vector-ref v 0) (cons i 'first))
                  (equal? (vector-ref v 4094) (cons i 'middle))
                  (equal? (vector-ref v 4098) (cons i 'last))))
        (error "lost still vector edge after shrink" i))))
(display "generational GC stores passed\n")
