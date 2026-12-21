(include "#.scm")

;;; Unit & stress test for:
;;;   1. Cross-basic-block unboxed `f64` loop-carried accumulators and branch joins
;;;      inside `(declare (zero-gc))` with zero `F64BOX` and zero `___POLL`.
;;;   2. `zero-gc-sig` direct native C99 unboxed ABI (`f64`, `s64`, `u64`,
;;;      typed slices) with signature-mangled link witnesses (`___ZGC_VERIFIED_*`).
;;;   3. SROA stack aggregates (`##f64vector`, `##make-f64vector`) and lexical
;;;      `##with-zero-gc-frame` scratch regions plus STW-decoupled enclave execution.

(declare (standard-bindings) (extended-bindings) (block) (not safe))
(declare
  (zero-gc-const
    (zgc-lut-f32 f32vec)
    (zgc-gain-f32 f32))
  (zero-gc-disjoint
    (zgc-abi-disjoint-fir dst src))
  (zero-gc-struct
    (zgc-imu (ax f64) (ay f64) (az f64) (dt f64))
    (zgc-v3 (x f64) (y f64) (z f64))
    (zgc-pose-st (pos (struct zgc-v3)) (cov (array f64 4)) (seq s64)))
  (zero-gc-sig
    (zgc-abi-pid-step f64 f64 f64 f64 -> f64)
    (zgc-abi-s64-mix s64 s64 -> s64)
    (zgc-abi-sroa-dot3 f64 f64 f64 f64 f64 f64 -> f64)
    (zgc-abi-scratch-sum f64 -> f64)
    (zgc-abi-atan2-fma f64 f64 f64 -> f64)
    (zgc-abi-shift-hash s64 s64 -> s64)
    (zgc-abi-pid-vec fixnum f64vec f64vec f64vec -> fixnum)
    (zgc-abi-tuple-sroa f64 f64 f64 -> f64)
    (zgc-abi-struct-sroa s64 f64 f64 -> f64)
    (zgc-abi-nested-type-sroa f64 f64 f64 f64 -> f64)
    (zgc-abi-values-sroa f64 f64 -> f64)
    (zgc-abi-control-chain f64 f64 f64 -> f64)
    (zgc-abi-quat-mv f64 f64 f64 f64 -> (values f64 f64 f64))
    (zgc-abi-vec3-dot f64vec f64vec -> f64)
    (zgc-abi-mv-subslice-kin f64vec f64vec -> fixnum)
    (zgc-abi-imu-scale! (struct-ref zgc-imu) f64 -> void)
    (zgc-abi-imu-step (struct zgc-imu) f64 -> (struct zgc-imu))
    (zgc-abi-direct-ipc-loop fixnum u8vec u8vec s64vec u8vec s64 f64vec f64vec -> fixnum)
    (zgc-abi-safe-bounds-probe f64vec fixnum -> f64)
    (zgc-abi-fsm-switch fixnum f64 -> f64)
    (zgc-abi-v3-bump! (struct-ref zgc-v3) f64 -> void)
    (zgc-abi-struct-ipc-loop fixnum u8vec u8vec s64vec f64vec -> fixnum)
    (zgc-abi-const-lut-sum (const f32vec) fixnum -> f32)
    (zgc-abi-disjoint-fir f32vec (const f32vec) -> f32)
    (zgc-abi-narrow-wire u8vec u16vec s16vec u32vec s32vec -> s64))
  (zero-gc-export
    zgc-lut-f32
    zgc-gain-f32
    zgc-abi-pid-step
    zgc-abi-s64-mix
    zgc-abi-sroa-dot3
    zgc-abi-scratch-sum
    zgc-abi-atan2-fma
    zgc-abi-shift-hash
    zgc-abi-pid-vec
    zgc-abi-tuple-sroa
    zgc-abi-struct-sroa
    zgc-abi-nested-type-sroa
    zgc-abi-values-sroa
    zgc-abi-control-chain
    zgc-abi-quat-mv
    zgc-abi-mv-subslice-kin
    zgc-abi-direct-ipc-loop
    zgc-abi-safe-bounds-probe
    zgc-abi-fsm-switch
    zgc-abi-struct-ipc-loop
    zgc-abi-const-lut-sum
    zgc-abi-disjoint-fir
    zgc-abi-narrow-wire))

(define zgc-lut-f32 '#f32(0.5 1.5 2.5 3.5))
(define zgc-gain-f32 2.0)

(define-type zgc-vec2 id: zgc-vec2-id unprintable: macros: x y)
(define-type zgc-pose id: zgc-pose-id unprintable: macros: pos vel)

(define (zgc-pid-loop-kernel n setpt meas out)
  (declare (zero-gc))
  (let loop ((i 0) (integ 0.0) (prev-err 0.0) (acc 0.0))
    (if (##fx< i n)
        (let* ((err (##fl- (##f64vector-ref setpt 0) (##f64vector-ref meas i)))
               (ni (##fl+ integ (##fl* err 0.0001)))
               (dv (##fl* (##fl- err prev-err) 10000.0))
               (u (##fl+ (##fl* 2.5 err) (##fl+ (##fl* 0.5 ni) (##fl* 0.02 dv))))
               (clamped (if (##fl> u 10.0) 10.0 (if (##fl< u -10.0) -10.0 u))))
          (##f64vector-set! out i clamped)
          (loop (##fx+ i 1) ni err (##fl+ acc clamped)))
        (begin
          (##f64vector-set! out n acc)
          n))))

(define (zgc-abi-pid-step err integ prev-err dt)
  (declare (zero-gc))
  (let* ((ni (##fl+ integ (##fl* err dt)))
         (dv (##fl/ (##fl- err prev-err) dt))
         (u (##fl+ (##fl* 2.5 err) (##fl+ (##fl* 0.5 ni) (##fl* 0.02 dv)))))
    (if (##fl> u 10.0) 10.0 (if (##fl< u -10.0) -10.0 u))))

(define (zgc-abi-s64-mix a b)
  (declare (zero-gc))
  (##fx+ (##fx* a 3) (##fx- b 1)))

(define (zgc-abi-sroa-dot3 ax ay az bx by bz)
  (declare (zero-gc))
  (let ((va (##f64vector ax ay az))
        (vb (##f64vector bx by bz)))
    (##fl+ (##fl* (##f64vector-ref va 0) (##f64vector-ref vb 0))
           (##fl+ (##fl* (##f64vector-ref va 1) (##f64vector-ref vb 1))
                  (##fl* (##f64vector-ref va 2) (##f64vector-ref vb 2))))))

(define (zgc-abi-scratch-sum scale)
  (declare (zero-gc))
  (##with-zero-gc-frame
    (lambda ()
      (let ((buf (##make-f64vector 128 0.0)))
        (let loop ((i 0) (acc 0.0))
          (if (##fx< i 128)
              (let ((v (##fl* scale (##fixnum->flonum i))))
                (##f64vector-set! buf i v)
                (loop (##fx+ i 1) (##fl+ acc (##f64vector-ref buf i))))
              acc))))))

(define (zgc-abi-atan2-fma y x bias)
  (declare (zero-gc))
  (##flfma (##flatan2 y x) 2.0 (##flcopysign bias y)))

(define (zgc-abi-shift-hash a b)
  (declare (zero-gc))
  (##fxxor (##fxarithmetic-shift-left a 5) (##fxarithmetic-shift-right b 2)))

(define (zgc-abi-tuple-sroa x y z)
  (declare (zero-gc))
  (let ((v (##vector x y z)))
    (##vector-set! v 0 (##fl+ (##vector-ref v 0) (##vector-ref v 1)))
    (##fl+ (##vector-ref v 0) (##fl* 2.0 (##vector-ref v 2)))))

(define (zgc-abi-struct-sroa ts pos vel)
  (declare (zero-gc))
  ;; Heterogeneous non-escaping record (s64 timestamp + f64 pos + f64 vel + bool ok) -> pure scalar SROA
  (let ((st (##structure #f ts pos vel (##fx> ts 0))))
    (##unchecked-structure-set! st (##fl+ (##unchecked-structure-ref st 2 #f #f)
                                          (##fl* 0.01 (##unchecked-structure-ref st 3 #f #f)))
                                2 #f #f)
    (if (##unchecked-structure-ref st 4 #f #f)
        (##fl+ (##unchecked-structure-ref st 2 #f #f)
               (##fixnum->flonum (##unchecked-structure-ref st 1 #f #f)))
        0.0)))

(define (zgc-abi-nested-type-sroa px py vx vy)
  (declare (zero-gc))
  ;; Nested idiomatic `define-type` (`macros:`) SROA + compile-time predicate folding
  (let* ((p (make-zgc-vec2 px py))
         (v (make-zgc-vec2 vx vy))
         (st (make-zgc-pose p v)))
    (zgc-vec2-x-set! (zgc-pose-pos st) (##fl+ (zgc-vec2-x (zgc-pose-pos st)) (zgc-vec2-x (zgc-pose-vel st))))
    (if (and (zgc-pose? st) (zgc-vec2? (zgc-pose-pos st)))
        (##fl+ (zgc-vec2-x (zgc-pose-pos st)) (zgc-vec2-y (zgc-pose-vel st)))
        0.0)))

(define (zgc-abi-values-sroa a b)
  (declare (zero-gc))
  ;; Multi-value zero-alloc scalar lowering (no ___sBOXVALUES)
  (##call-with-values
    (lambda () (##values (##fl+ a b) (##fl- a b)))
    (lambda (sum diff)
      (##flfma sum diff 1.0))))

(define (zgc-abi-pid-vec n setpt meas out)
  (declare (zero-gc))
  (let loop ((i 0) (integ 0.0) (prev-err 0.0) (acc 0.0))
    (if (##fx< i n)
        (let* ((err (##fl- (##f64vector-ref setpt 0) (##f64vector-ref meas i)))
               (ni (##flfma err 0.0001 integ))
               (dv (##fl* (##fl- err prev-err) 10000.0))
               (u (##flfma 2.5 err (##flfma 0.5 ni (##fl* 0.02 dv))))
               (clamped (if (##fl> u 10.0) 10.0 (if (##fl< u -10.0) -10.0 u))))
          (##f64vector-set! out i clamped)
          (loop (##fx+ i 1) ni err (##fl+ acc clamped)))
        (begin
          (##f64vector-set! out n acc)
          n))))

(define (zgc-abi-control-chain err integ dt)
  (declare (zero-gc))
  (let ((u (zgc-abi-pid-step err integ 0.0 dt))
        (d (zgc-abi-sroa-dot3 1.0 2.0 3.0 4.0 5.0 6.0))
        (s (zgc-abi-scratch-sum 0.25)))
    (##fl+ u (##fl+ d s))))

;; Cross-function multi-value register struct return + freestanding asin/acos/hypot
(define (zgc-abi-quat-mv w x y z)
  (declare (zero-gc))
  (let* ((n (##flhypot (##flhypot w x) (##flhypot y z)))
         (inv (if (##fl> n 0.0) (##fl/ 1.0 n) 1.0))
         (nw (##fl* w inv)) (nx (##fl* x inv))
         (ny (##fl* y inv)) (nz (##fl* z inv))
         (sp (##fl* 2.0 (##fl- (##fl* nw ny) (##fl* nz nx))))
         (cp (if (##fl> sp 1.0) 1.0 (if (##fl< sp -1.0) -1.0 sp))))
    (if (##fl>= nw 0.0)
        (values (##flatan (##fl* 2.0 (##fl+ (##fl* nw nx) (##fl* ny nz)))
                          (##fl- 1.0 (##fl* 2.0 (##fl+ (##fl* nx nx) (##fl* ny ny)))))
                (##flasin cp)
                (##flacos (if (##fl> nw 1.0) 1.0 nw)))
        (values 0.0 0.0 0.0))))

(define (zgc-abi-vec3-dot a b)
  (declare (zero-gc))
  (##fl+ (##fl* (##f64vector-ref a 0) (##f64vector-ref b 0))
         (##fl+ (##fl* (##f64vector-ref a 1) (##f64vector-ref b 1))
                (##fl* (##f64vector-ref a 2) (##f64vector-ref b 2)))))

;; Zero-copy subslice views + bounds-checked fail-closed clamp + MV consumer
(define (zgc-abi-mv-subslice-kin state out4)
  (declare (zero-gc))
  (let ((v0 (##zero-gc-subslice state 0 3))
        (v1 (##zero-gc-subslice state 3 3))
        (oob (##zero-gc-subslice state 5 4)))
    (let ((d (zgc-abi-vec3-dot v0 v1)))
      (call-with-values
        (lambda ()
          (zgc-abi-quat-mv (##f64vector-ref state 0)
                           (##f64vector-ref state 1)
                           (##f64vector-ref state 2)
                           (##f64vector-ref state 3)))
        (lambda (r p y)
          (##f64vector-set! out4 0 r)
          (##f64vector-set! out4 1 p)
          (##f64vector-set! out4 2 y)
          (##f64vector-set! out4 3 d)
          (if (##fx= (##f64vector-length oob) 0) 1 0))))))

;; Stack Value Struct helpers (by-pointer in-place mutation & by-value register return)
(define (zgc-abi-imu-scale! st gain)
  (declare (zero-gc))
  (##zero-gc-struct-set! st 'ax (##fl* (##zero-gc-struct-ref st 'ax) gain))
  (##zero-gc-struct-set! st 'ay (##fl* (##zero-gc-struct-ref st 'ay) gain))
  (##zero-gc-struct-set! st 'az (##fl* (##zero-gc-struct-ref st 'az) gain)))

(define (zgc-abi-imu-step st bias)
  (declare (zero-gc))
  (##zero-gc-struct-make 'zgc-imu
                         (##fl+ (##zero-gc-struct-ref st 'ax) bias)
                         (##fl+ (##zero-gc-struct-ref st 'ay) bias)
                         (##fl+ (##zero-gc-struct-ref st 'az) bias)
                         (##zero-gc-struct-ref st 'dt)))

;; End-to-end 0-GVM-crossing Direct-IPC closed loop:
;;   Ring push/pop -> Stack Value Struct (addr + val) -> Slab gain -> Broadcast publish/read -> monotonic-ns
(define (zgc-abi-direct-ipc-loop n ring bcast cursor slab handle tx rx)
  (declare (zero-gc))
  (let ((t0 (##zero-gc-monotonic-ns)))
    (##zero-gc-c99-slab-f64-set! slab handle 0 2.0)
    (let loop ((i 0) (ok 0) (acc 0.0))
      (if (##fx< i n)
          (let ((s (##zero-gc-struct-make 'zgc-imu 1.0 2.0 3.0 0.0001)))
            (let ((gain (##zero-gc-c99-slab-f64-ref slab handle 0)))
              (zgc-abi-imu-scale! (##zero-gc-struct-addr s) gain)
              (let ((s2 (zgc-abi-imu-step s 0.5)))
                (##f64vector-set! tx 0 (##zero-gc-struct-ref s2 'ax))
                (##f64vector-set! tx 1 (##zero-gc-struct-ref s2 'ay))
                (##f64vector-set! tx 2 (##zero-gc-struct-ref s2 'az))
                (##f64vector-set! tx 3 (##zero-gc-struct-ref s2 'dt))
                (let ((p1 (##zero-gc-c99-ring-try-push-f64! ring tx 0))
                      (p2 (##zero-gc-c99-ring-try-pop-f64! ring rx 0))
                      (p3 (##zero-gc-c99-bcast-publish-f64! bcast rx 0))
                      (p4 (##zero-gc-c99-bcast-try-read-f64! bcast cursor tx 0)))
                  (##zero-gc-cpu-relax)
                  (let ((v (##fl+ (##f64vector-ref tx 0)
                                  (##fl+ (##f64vector-ref tx 1) (##f64vector-ref tx 2)))))
                    (loop (##fx+ i 1)
                          (if (and p1 p2 p3 p4) (##fx+ ok 1) ok)
                          (##fl+ acc v)))))))
          (let ((t1 (##zero-gc-monotonic-ns)))
            (##f64vector-set! rx 0 acc)
            (##f64vector-set! rx 1 (if (##fx>= t1 t0) 1.0 0.0))
            ok)))))

;; Safe-by-default bounds checking + static loop-range elimination:
;; The loop `0 <= i < n` elides bounds checks statically; `idx` checks fail-closed!
(define (zgc-abi-safe-bounds-probe v idx)
  (declare (zero-gc) (safe))
  (let ((n (##f64vector-length v)))
    (let loop ((i 0) (acc 0.0))
      (if (##fx< i n)
          (loop (##fx+ i 1) (##fl+ acc (##f64vector-ref v i)))
          (begin
            ;; Out-of-bounds store must be a fail-closed no-op; OOB read returns 0.0
            (##f64vector-set! v idx 999.0)
            (##fl+ acc (##f64vector-ref v idx)))))))

;; Local mutable `set!` + R7RS integer `case` compiled to C99 `switch` jump table
(define (zgc-abi-fsm-switch mode x)
  (declare (zero-gc))
  (let ((acc 1.0))
    (case mode
      ((0)   (set! acc (##fl+ x 10.0)))
      ((1 2) (set! acc (##fl* x 3.0)))
      ((3)   (set! acc (##fl- x 5.0)))
      (else  (set! acc 42.0)))
    acc))

(define (zgc-abi-v3-bump! v dx)
  (declare (zero-gc))
  (##zero-gc-struct-set! v 'x (##fl+ (##zero-gc-struct-ref v 'x) dx)))

;; Composable nested struct + inline array + Direct-IPC zero-copy struct Ring & Broadcast
(define (zgc-abi-struct-ipc-loop n ring bcast cursor out)
  (declare (zero-gc) (safe))
  (let loop ((i 0) (ok 0) (acc 0.0))
    (if (##fx< i n)
        (let* ((v0 (##zero-gc-struct-make 'zgc-v3 1.0 2.0 3.0))
               (p0 (##zero-gc-struct-make 'zgc-pose-st v0 0.5 i))
               (rx (##zero-gc-struct-make 'zgc-pose-st v0 0.0 0))
               (bx (##zero-gc-struct-make 'zgc-pose-st v0 0.0 0)))
          (zgc-abi-v3-bump! (##zero-gc-struct-field-addr p0 'pos) 0.25)
          (##zero-gc-struct-array-set! p0 'cov 2 4.0)
          (let ((p1 (##zero-gc-c99-ring-try-push-struct! ring p0))
                (p2 (##zero-gc-c99-ring-try-pop-struct! ring (##zero-gc-struct-addr rx)))
                (p3 (##zero-gc-c99-bcast-publish-struct! bcast rx))
                (p4 (##zero-gc-c99-bcast-try-read-struct! bcast cursor (##zero-gc-struct-addr bx))))
            (let* ((rp (##zero-gc-struct-ref bx 'pos))
                   (val (##fl+ (##zero-gc-struct-ref rp 'x)
                               (##fl+ (##zero-gc-struct-array-ref bx 'cov 2)
                                      (##zero-gc-struct-array-ref bx 'cov 0)))))
              (loop (##fx+ i 1)
                    (if (and p1 p2 p3 p4) (##fx+ ok 1) ok)
                    (##fl+ acc val)))))
        (begin
          (##f64vector-set! out 0 acc)
          ok))))

;; Immutable `.rodata` Flash LUT + `(const f32vec)` read-only slice helper
(define (zgc-abi-const-lut-sum tbl n)
  (declare (zero-gc) (safe))
  (let loop ((i 0) (acc 0.0))
    (if (##fx< i n)
        (loop (##fx+ i 1) (##fl+ acc (##f32vector-ref tbl i)))
        acc)))

;; Disjoint `ZGC_RESTRICT` slices + `.rodata` scalar/array LUT lookup
(define (zgc-abi-disjoint-fir dst src)
  (declare (zero-gc) (safe))
  (let ((n (##f32vector-length dst))
        (lut-sum (zgc-abi-const-lut-sum zgc-lut-f32 (##f32vector-length zgc-lut-f32))))
    (let loop ((i 0) (acc 0.0))
      (if (##fx< i n)
          (let ((v (##fl* (##f32vector-ref src i) zgc-gain-f32)))
            (##f32vector-set! dst i v)
            (loop (##fx+ i 1) (##fl+ acc v)))
          (##fl+ acc lut-sum)))))

;; Narrow integer slices (`u16vec`/`s16vec`/`u32vec`/`s32vec`) + zero-copy LE/BE wire codecs
(define (zgc-abi-narrow-wire pkt u16s s16s u32s s32s)
  (declare (zero-gc) (safe))
  (##u16vector-set! u16s 0 4660)
  (##s16vector-set! s16s 0 -1234)
  (##u32vector-set! u32s 0 305419896)
  (##s32vector-set! s32s 0 -100000)
  (##zero-gc-u8-set-u16-be! pkt 0 (##u16vector-ref u16s 0))
  (##zero-gc-u8-set-u32-le! pkt 2 (##u32vector-ref u32s 0))
  (##zero-gc-u8-set-u64-be! pkt 6 72623859790382856)
  (##zero-gc-u8-set-f32-le! pkt 14 3.5)
  (##zero-gc-u8-set-f64-le! pkt 18 12.25)
  ;; Fail-closed OOB wire write/read beyond packet tail
  (##zero-gc-u8-set-u32-le! pkt 28 999999)
  (let ((r16 (##zero-gc-u8-ref-u16-be pkt 0))
        (r32 (##zero-gc-u8-ref-u32-le pkt 2))
        (r64 (##zero-gc-u8-ref-u64-be pkt 6))
        (rf32 (##zero-gc-u8-ref-f32-le pkt 14))
        (rf64 (##zero-gc-u8-ref-f64-le pkt 18))
        (roob (##zero-gc-u8-ref-u32-le pkt 28))
        (sv (##s16vector-ref s16s 0))
        (iv (##s32vector-ref s32s 0)))
    (if (and (##fx= r16 4660)
             (##fx= r32 305419896)
             (##fx= r64 72623859790382856)
             (##fl= rf32 3.5)
             (##fl= rf64 12.25)
             (##fx= roob 0)
             (##fx= sv -1234)
             (##fx= iv -100000))
        1
        0)))

(define (zgc-run-all)
  (let* ((is-compiled (not (##interp-procedure? zgc-pid-loop-kernel)))
         (n 1000)
         (setpt (##still-copy (make-f64vector 1 1.0)))
         (meas  (##still-copy (make-f64vector n 0.25)))
         (out   (##still-copy (make-f64vector (+ n 1) 0.0))))
    ;; Verify algebraic semantics of zero-gc-sig helpers in both gsi and gsc
    (test-equal (zgc-abi-s64-mix 10 5) 34)
    (test-equal (zgc-abi-sroa-dot3 1.0 2.0 3.0 4.0 5.0 6.0) 32.0)
    (test-equal (zgc-abi-shift-hash 17 64) 560)
    (let ((u (zgc-abi-pid-step 0.5 0.1 0.25 0.01)))
      (test-equal (and (> u 1.7) (< u 1.9)) #t))
    (if is-compiled
        (begin
          (test-equal (zgc-abi-scratch-sum 0.25) 2032.0)
          (let ((ang (zgc-abi-atan2-fma 1.0 1.0 -0.5)))
            (test-equal (and (> ang 2.07) (< ang 2.08)) #t))
          ;; Fixed-size scalar tuple SROA (`##vector`) verified zero-alloc
          (let ((ts (zgc-abi-tuple-sroa 1.5 2.5 3.0)))
            (test-equal (and (> ts 9.99) (< ts 10.01)) #t))
          ;; Heterogeneous `##structure` SROA (s64 + f64 + f64 + bool) verified zero-alloc
          (let ((sr (zgc-abi-struct-sroa 10 2.0 50.0)))
            (test-equal (and (> sr 12.49) (< sr 12.51)) #t))
          ;; Nested idiomatic `define-type` (`macros:`) SROA + predicate folding
          (let ((nr (zgc-abi-nested-type-sroa 1.0 2.0 3.0 4.0)))
            (test-equal (and (> nr 7.99) (< nr 8.01)) #t))
          ;; Multi-value `##values`/`##call-with-values` verified zero-alloc
          (let ((vr (zgc-abi-values-sroa 5.0 3.0)))
            (test-equal (and (> vr 16.99) (< vr 17.01)) #t))
          ;; Cross-function multi-value struct return + zero-copy subslice + asin/acos/hypot in enclave
          (let* ((st6 (##still-copy (f64vector 0.85 0.25 -0.35 0.30 1.5 -2.0)))
                 (o4  (##still-copy (make-f64vector 4 0.0)))
                 (ok  (##with-zero-gc-region zgc-abi-mv-subslice-kin st6 o4)))
            (test-equal ok 1)
            (let ((d (f64vector-ref o4 3)))
              (test-equal (and (> d 1.32) (< d 1.34)) #t)))
          ;; 0-GVM-crossing Direct-IPC Ring + Broadcast + Slab + Stack Value Structs inside Enclave
          (let* ((ring (##make-zero-gc-ring 16 32))
                 (bcast (##make-zero-gc-broadcast 16 32))
                 (cur (##make-zero-gc-broadcast-cursor))
                 (slab (##make-zero-gc-slab 8 32))
                 (h (##zero-gc-slab-alloc! slab 1))
                 (tx (##still-copy (make-f64vector 4 0.0)))
                 (rx (##still-copy (make-f64vector 4 0.0))))
            (let ((ok (##with-zero-gc-region
                        zgc-abi-direct-ipc-loop 256 ring bcast cur slab h tx rx)))
              (test-equal ok 256)
              ;; Each iter: (1*2+0.5) + (2*2+0.5) + (3*2+0.5) = 2.5 + 4.5 + 6.5 = 13.5; 256 * 13.5 = 3456.0
              (let ((acc (f64vector-ref rx 0)))
                (test-equal (and (> acc 3455.9) (< acc 3456.1)) #t))
              (test-equal (f64vector-ref rx 1) 1.0)
              (test-equal (s64vector-ref cur 0) 256)
              (test-equal (s64vector-ref cur 1) 0))
            (##zero-gc-slab-release! slab h))
          ;; Safe-by-default bounds checking (in-bounds vs fail-closed OOB) + `set!` + `switch/case`
          (let ((sv (##still-copy (f64vector 1.0 2.0 3.0 4.0))))
            ;; OOB read (idx=99 or idx=-1) fails closed returning 0.0 without corrupting sv
            (test-equal (zgc-abi-safe-bounds-probe sv 99) 0.0)
            (test-equal (zgc-abi-safe-bounds-probe sv -1) 0.0)
            (test-equal (f64vector-ref sv 0) 1.0)
            ;; In-bounds (idx=2): sum=10.0, sets sv[2]=999.0, returns 10.0+999.0=1009.0
            (test-equal (zgc-abi-safe-bounds-probe sv 2) 1009.0))
          (test-equal (zgc-abi-fsm-switch 0 5.0) 15.0)
          (test-equal (zgc-abi-fsm-switch 1 5.0) 15.0)
          (test-equal (zgc-abi-fsm-switch 2 5.0) 15.0)
          (test-equal (zgc-abi-fsm-switch 3 9.0) 4.0)
          (test-equal (zgc-abi-fsm-switch 99 5.0) 42.0)
          ;; Composable nested struct + inline array + Direct-IPC zero-copy struct Ring/Broadcast
          ;; sizeof(zgc-pose-st) = 24 (pos) + 32 (cov[4]) + 8 (seq) = 64 bytes
          (let* ((sring (##make-zero-gc-ring 16 64))
                 (sbcast (##make-zero-gc-broadcast 16 64))
                 (scur (##make-zero-gc-broadcast-cursor))
                 (sout (##still-copy (make-f64vector 2 0.0))))
            (let ((ok (##with-zero-gc-region
                        zgc-abi-struct-ipc-loop 128 sring sbcast scur sout)))
              (test-equal ok 128)
              ;; Each iter: pos.x=(1.0+0.25)=1.25 + cov[2]=4.0 + cov[0]=0.5 = 5.75; 128 * 5.75 = 736.0
              (let ((acc (f64vector-ref sout 0)))
                (test-equal (and (> acc 735.9) (< acc 736.1)) #t))
              (test-equal (s64vector-ref scur 0) 128)
              (test-equal (s64vector-ref scur 1) 0)))
          ;; `.rodata` Flash LUT + `(const f32vec)` + `zero-gc-disjoint` (`ZGC_RESTRICT`)
          (let* ((dst (##still-copy (make-f32vector 4 0.0)))
                 (src (##still-copy (f32vector 1.0 2.0 3.0 4.0)))
                 (res (zgc-abi-disjoint-fir dst src)))
            ;; dst gets 2*(1+2+3+4)=20.0, lut sum = 0.5+1.5+2.5+3.5 = 8.0 -> total 28.0
            (test-equal (and (> res 27.99) (< res 28.01)) #t)
            (test-equal (f32vector-ref dst 3) 8.0))
          ;; Narrow slices (`u16vec`/`s16vec`/`u32vec`/`s32vec`) + LE/BE zero-copy wire codecs
          (let* ((pkt  (##still-copy (make-u8vector 30 0)))
                 (u16s (##still-copy (make-u16vector 4 0)))
                 (s16s (##still-copy (make-s16vector 4 0)))
                 (u32s (##still-copy (make-u32vector 4 0)))
                 (s32s (##still-copy (make-s32vector 4 0)))
                 (ok   (##with-zero-gc-region zgc-abi-narrow-wire pkt u16s s16s u32s s32s)))
            (test-equal ok 1)
            ;; Verify big-endian bytes of 0x1234 at pkt[0..1] and little-endian 0x12345678 at pkt[2..5]
            (test-equal (u8vector-ref pkt 0) #x12)
            (test-equal (u8vector-ref pkt 1) #x34)
            (test-equal (u8vector-ref pkt 2) #x78)
            (test-equal (u8vector-ref pkt 5) #x12))
          ;; Direct enclave call into native C99 zero-gc-sig via built-in c-lambda bridge
          (let ((r (##with-zero-gc-region zgc-abi-pid-vec n setpt meas out)))
            (test-equal r n)
            (let ((acc (f64vector-ref out n)))
              (test-equal (and (> acc 1901.0) (< acc 1902.0)) #t)))
          ;; Movable slice passed into enclave MUST trap with violation code 2
          (let* ((mov (make-f64vector 16 0.25))
                 (code (with-exception-catcher
                         (lambda (e)
                           (and (vector? e)
                                (eq? (vector-ref e 0) 'zero-gc-region-violation)
                                (vector-ref e 1)))
                         (lambda () (##with-zero-gc-region zgc-abi-pid-vec 16 setpt mov out) 0))))
            (test-equal code 2))))
    (if is-compiled
        ;; Execute inside STW-decoupled Zero-GC enclave while background cores churn GC
        (let* ((stop? (vector #f))
               (storm
                (let loop ((k 0) (ts '()))
                  (if (fx< k 2)
                      (loop (fx+ k 1)
                            (cons (thread-start!
                                    (make-thread
                                      (lambda ()
                                        (let spin ((r 0))
                                          (if (not (vector-ref stop? 0))
                                              (begin
                                                (let ((v (make-vector 256 r)))
                                                  (vector-set! v 0 (cons r k)))
                                                (if (fx= (fxand r 127) 0)
                                                    (thread-yield!))
                                                (spin (fx+ r 1))))))))
                                  ts))
                      ts))))
          (let loop ((round 0))
            (when (fx< round 10)
              (let ((res (##with-zero-gc-region zgc-pid-loop-kernel n setpt meas out)))
                (test-equal res n)
                (let ((acc (f64vector-ref out n)))
                  (test-equal (and (> acc 1901.0) (< acc 1902.0)) #t)))
              (loop (fx+ round 1))))
          (vector-set! stop? 0 #t)
          (for-each thread-join! storm)
          ;; Expect exactly 1 total enclave violation: the intentional seam8 movable-vector trap above
          (let ((st (##zero-gc-region-stats)))
            (test-equal (vector-ref st 1) 1)))
        ;; Interpreted fallback verifies exact numerical output
        (let ((res (zgc-pid-loop-kernel n setpt meas out)))
          (test-equal res n)
          (let ((acc (f64vector-ref out n)))
            (test-equal (and (> acc 1901.0) (< acc 1902.0)) #t))))))

(zgc-run-all)
