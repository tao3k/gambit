(include "#.scm")

;; Regression tests for ARM64 & x86-64 direct native .o backend fixes
;; (module stays 100% eligible for genuine native .o emission on both arches):
;; - #N1: Cross-domain Int<->F64 live FP scratch (d0/xmm0) watermark isolation
;; - #N2: ARM64 F64VECTORSET left-to-right evaluation order & live FP isolation
;; - #N5: x86-64 3-arg mutable store frame depth & global-dest overflow store
;;        caller-scratch preservation

(declare (standard-bindings) (extended-bindings) (not safe))

(define *native-glo-a* 0)
(define *native-glo-b* 0)

;; #N1: Nested F64 -> Int -> F64 expressions (F64TOFIX, F64VECTORREF, F64ODDP,
;; F64INTEGERP, F64BOX inside outer F64ADD/F64SUB/F64MUL).
(define (test-f64-cross-domain-nesting a b fv)
  (let* ((r1 (##fl+ a (##fixnum->flonum (##flonum->fixnum b))))
         (r2 (##fl+ (##fl* a 2.0)
                    (##f64vector-ref fv (##flonum->fixnum (##fl+ b 0.0)))))
         (r3 (##fl+ a
                    (##fl+ (if (##flodd? b) 10.5 20.5)
                           (if (##flinteger? (##fl+ b 0.5)) 100.0 1.25))))
         (r4 (##fl- (##fl+ a b)
                    (##fl/ (##f64vector-ref fv (##fx+ (##flonum->fixnum b) 1))
                           (##fixnum->flonum (##fx+ (##flonum->fixnum a) 1))))))
    (list r1 r2 r3 r4)))

;; #N2: F64VECTORSET with nested index & value expressions and side-effect ordering.
(define (test-f64vectorset-order fv a b)
  (let ((idx-cell (##box 1)))
    (##f64vector-set!
      fv
      (let ((k (##unbox idx-cell)))
        (##set-box! idx-cell (##fx+ k 1))
        (##fx+ k (##flonum->fixnum (##fl+ a 0.0))))
      (##fl+ (##fl* a b) (##fixnum->flonum (##unbox idx-cell))))
    (list (##unbox idx-cell) (##f64vector-ref fv 3))))

;; #N5: 3-arg mutable stores with nested quotient/remainder/shift/f64 expressions
;; and overflow-checked global assignments inside nested expressions.
(define (test-3arg-stores-and-glo-ovf v u fv a b c)
  (##vector-set! v (##fx+ 1 0) (##fx+ (##fxquotient a b) (##fxremainder c b)))
  (##u8vector-set! u (##fx+ 1 1) (##fxmodulo (##fx+ (##fxquotient a b) c) 251))
  (##f64vector-set! fv (##fx+ 2 0)
                    (##fl+ (##f64vector-ref fv 0)
                           (##flsqrt (##fixnum->flonum (##fx+ (##fxquotient a b) 9)))))
  (let ((x (+ a b)))
    (set! *native-glo-a* (+ x c))
    (let ((q (##fxquotient *native-glo-a* b)))
      (set! *native-glo-b* (##fx+ q
                                  (if (> (+ a c) 10)
                                      (begin (set! *native-glo-a* (+ a 1)) *native-glo-a*)
                                      0)))))
  (list (##vector-ref v 1)
        (##u8vector-ref u 2)
        (##f64vector-ref fv 2)
        *native-glo-a*
        *native-glo-b*))

(let ((fv (list->f64vector '(1.5 2.5 3.5 4.5 5.5 6.5 7.5 8.5 9.5 10.5)))
      (mv (make-vector 4 0))
      (mu (make-u8vector 4 0)))
  (test-equal (list 6.25 11.0 15.0 4.875)
              (test-f64-cross-domain-nesting 3.25 3.0 fv))
  (test-equal (list 2 10.0)
              (test-f64vectorset-order (list->f64vector '(0.0 0.0 0.0 0.0 0.0)) 2.0 4.0))
  (test-equal (list 8 20 5.5 22 34)
              (test-3arg-stores-and-glo-ovf mv mu (list->f64vector '(1.5 2.5 0.0)) 21 3 13)))

;; Phase 4 #N4-2: Deep nested F64 parity (F64ODDP / F64EVENP) while F64V1 is live!
(define (test-f64-parity-preserves-f64v1 a b c d e f)
  (let ((saved (##fl+ a 100.0)))
    (let ((r (##fl+ a
                    (##fl+ b
                           (##fl+ c
                                  (if (##flodd? (##fl+ d 1.0)) 10.0 20.0))))))
      (##fl+ saved (##fl+ r (##fl+ e (if (##fleven? f) 1.0 2.0)))))))

(test-equal 122.0 (test-f64-parity-preserves-f64v1 1.0 2.0 3.0 2.0 4.0 6.0))
(test-equal 133.0 (test-f64-parity-preserves-f64v1 1.0 2.0 3.0 1.0 4.0 5.0))

;; Phase 5 #N5-1: XCONS evaluation order and nested BOOLEAN alongside live w0..w4 regs.
(define (test-xcons-and-boolean-w-regs a b c d e f)
  (let* ((w0 (##fx+ a b))
         (w1 (##fx+ c d))
         (w2 (##fx+ e f))
         (p  (##cons (##fx+ w0 1) (##fx+ (##fx+ w1 w2) 2)))
         (b1 (and (##fixnum? w0) (##not (##eq? w1 w2))))
         (b2 (and (##pair? p) (##fx= (##car p) (##fx+ a (##fx+ b 1))))))
    (list w0 w1 w2 (##car p) (##cdr p) b1 b2)))

(test-equal (list 3 7 11 4 20 #t #t)
            (test-xcons-and-boolean-w-regs 1 2 3 4 5 6))

;; Discarded (force p) emits FORCE1 + FORCE2 without FORCE3. On x86-64, FORCE2
;; stores ___ps->temp2 into the procedure's [rsp + temp] frame slot, so
;; x64-scan-proc-frame must allocate a frame even when FORCE2 has zero arguments
;; and no other frame slots are used; otherwise FORCE2 overwrites the caller's
;; saved return address at [rsp] (crashing glibc _Unwind_ForcedUnwind on
;; pthread_exit during SMP VM shrink).
(define *force-discarded-ticks* 0)

(define (test-discarded-force p)
  (force p)
  *force-discarded-ticks*)

(let* ((p1 (delay (begin (set! *force-discarded-ticks*
                               (##fx+ *force-discarded-ticks* 1))
                         (##void))))
       (p2 (delay (begin (set! *force-discarded-ticks*
                               (##fx+ *force-discarded-ticks* 10))
                         (##void)))))
  (test-equal 1 (test-discarded-force p1))
  (test-equal 1 (test-discarded-force p1))
  (let ((orig-n (##current-vm-processor-count)))
    (if (##fx>= orig-n 2)
        (begin
          (##thread-migrate-to! 0)
          (##current-vm-resize ##startup-processor! (##fx+ orig-n 1))
          (let ((th (thread-start!
                     (make-thread
                      (lambda ()
                        (##thread-migrate-to! orig-n)
                        (test-discarded-force p2))))))
            (test-equal 11 (thread-join! th)))
          (let shrink ((t 0))
            (if (and (##fx< t 20)
                     (##not (##fx= (##current-vm-processor-count) orig-n)))
                (begin
                  (##thread-migrate-to! 0)
                  (##current-vm-resize ##startup-processor! orig-n)
                  (if (##not (##fx= (##current-vm-processor-count) orig-n))
                      (begin
                        (thread-sleep! 0.01)
                        (shrink (##fx+ t 1))))))))
        (test-equal 11 (test-discarded-force p2)))))

;; Native u32vector ops (length / in-bounds? / ref / set!) and late-bound
;; global + heap write barriers under dynamic .o1 native codegen.
(define *dyn-glo-box* '())

(define (test-u32vector-and-glo-barriers n)
  (let ((v (make-u32vector n 0))
        (h (make-vector 8 #f)))
    (let lp ((i 0) (acc 0))
      (if (##fx< i (##u32vector-length v))
          (let ((val (##fx+ #x70000000 (##fx* i 3))))
            (##u32vector-set! v i val)
            (set! *dyn-glo-box* (cons (vector i val) *dyn-glo-box*))
            (##vector-set! h (##fxand i 7) *dyn-glo-box*)
            (if (##fx= (##fxand i 63) 0) (##gc))
            (lp (##fx+ i 1) (+ acc (##u32vector-ref v i))))
          (vector (##u32vector-length v)
                  (u32vector-ref v (##fx- n 1))
                  acc
                  (length *dyn-glo-box*)
                  (##pair? (##vector-ref h 0)))))))

(let ((res (test-u32vector-and-glo-barriers 128)))
  (test-equal 128 (##vector-ref res 0))
  (test-equal (+ #x70000000 (* 127 3)) (##vector-ref res 1))
  (test-equal (+ (* 128 #x70000000) (* 3 (quotient (* 127 128) 2))) (##vector-ref res 2))
  (test-equal 128 (##vector-ref res 3))
  (test-equal #t (##vector-ref res 4)))

;; Dynamic .o1 indirect ___local_gstate->___round call and canonical 64-bit
;; ___REF_BIGFIX encoding inside quoted ratnum/list/vector constants.
(define (test-flround-and-bigfixnum-constants x)
  (let* ((r1 (##flround x))
         (r2 (##flround (##fl+ x 1.0)))
         (r3 (##flround (##fl- 0.0 x))))
    (vector r1 r2 r3
            1/1000000000
            1700000000001/1000
            '(1000000000 -1000000000)
            '#(1000000000 -1000000000))))

(let ((res (test-flround-and-bigfixnum-constants 2.5)))
  (test-equal 2.0 (##vector-ref res 0))
  (test-equal 4.0 (##vector-ref res 1))
  (test-equal -2.0 (##vector-ref res 2))
  (test-equal (##/ 1 1000000000) (##vector-ref res 3))
  (test-equal #t (##fixnum? (##ratnum-denominator (##vector-ref res 3))))
  (test-equal (##/ 1700000000001 1000) (##vector-ref res 4))
  (test-equal #t (##fixnum? (##ratnum-numerator (##vector-ref res 4))))
  (test-equal (list 1000000000 -1000000000) (##vector-ref res 5))
  (test-equal #t (##fixnum? (##car (##vector-ref res 5))))
  (test-equal #t (##fixnum? (##cadr (##vector-ref res 5))))
  (test-equal (vector 1000000000 -1000000000) (##vector-ref res 6))
  (test-equal #t (##fixnum? (##vector-ref (##vector-ref res 6) 0))))

;; Native lowering of CHARINPUTPORTPCACHED / CHAROUTPUTPORTPCACHED and
;; PEEKCHAR*/READCHAR*/WRITECHAR* port I/O speculative checks.
(define (test-native-char-port-io s)
  (let ((in  (open-input-string s))
        (out (open-output-string)))
    (let ((in-ok?  (and (input-port? in)  (not (output-port? in))))
          (out-ok? (and (output-port? out) (not (input-port? out))))
          (bad-in? (input-port? 42)))
      (let lp ()
        (let ((pk (peek-char in)))
          (if (not (eof-object? pk))
              (let ((ch (read-char in)))
                (if (not (char=? pk ch))
                    (error "peek/read mismatch" pk ch))
                (write-char ch out)
                (lp)))))
      (vector in-ok? out-ok? bad-in? (get-output-string out)))))

(let ((r (test-native-char-port-io "hello\nworld! 123")))
  (test-equal #t (vector-ref r 0))
  (test-equal #t (vector-ref r 1))
  (test-equal #f (vector-ref r 2))
  (test-equal "hello\nworld! 123" (vector-ref r 3)))

;; Direct intra-module JUMPINTHOST calls across optional, rest, and keyword
;; procedures (with and without spill frames), plus 0-arg checked entries.
(define (test-jumpinthost-zero) 17)
(define (test-jumpinthost-opt a #!optional (b 10) (c 20))
  (+ a b c))
(define (test-jumpinthost-rest a . xs)
  (let lp ((ys xs) (acc a))
    (if (null? ys) acc (lp (cdr ys) (+ acc (car ys))))))
(define (test-jumpinthost-key a #!key (k 5) (m 3))
  (+ a (* k m)))

(define (test-native-direct-jumpinthost n)
  (let lp ((i 0) (acc 0))
    (if (< i n)
        (let* ((z  (test-jumpinthost-zero))
               (o1 (test-jumpinthost-opt i))
               (o2 (test-jumpinthost-opt i 2))
               (o3 (test-jumpinthost-opt i 2 3))
               (r1 (test-jumpinthost-rest i 1 2 3))
               (k1 (test-jumpinthost-key i))
               (k2 (test-jumpinthost-key i k: 7 m: 4)))
          (lp (+ i 1) (+ acc z o1 o2 o3 r1 k1 k2)))
        acc)))

(test-equal
  (let lp ((i 0) (acc 0))
    (if (< i 200)
        (lp (+ i 1) (+ acc 17 (+ i 30) (+ i 22) (+ i 5) (+ i 6) (+ i 15) (+ i 28)))
        acc))
  (test-native-direct-jumpinthost 200))
