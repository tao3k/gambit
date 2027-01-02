(include "#.scm")

;;; Verify direct GVM-to-MIR code generation with per-procedure eligibility
;;; gating, same-module Shard-0 C fallback for inline C / FFI procedures, and
;;; differential execution equivalence against the C backend.

(define (string-contains-sub haystack needle)
  (let ((hlen (string-length haystack))
        (nlen (string-length needle)))
    (let loop ((i 0))
      (and (<= (+ i nlen) hlen)
           (or (string=? (substring haystack i (+ i nlen)) needle)
               (loop (+ i 1)))))))

(define (read-text-file path)
  (call-with-input-file path
    (lambda (p)
      (read-line p #f))))

(define (run-process-checked prog args)
  (let* ((p (open-process
             (list path: prog
                   arguments: args
                   stderr-redirection: #t)))
         (out (read-line p #f))
         (status (process-status p)))
    (close-port p)
    (if (not (= status 0))
        (error "subprocess failed" prog args status out))
    (or out "")))

(define (find-gsc-binary)
  (let* ((tree-gsc (path-expand "gsc/gsc" (path-expand "~~")))
         (rel-gsc  (path-expand "../gsc/gsc"))
         (inst-gsc (path-expand "~~bin/gsc")))
    (cond ((file-exists? tree-gsc) (path-normalize tree-gsc))
          ((file-exists? rel-gsc)  (path-normalize rel-gsc))
          ((file-exists? inst-gsc) (path-normalize inst-gsc))
          (else #f))))

(let ((gsc-bin (find-gsc-binary)))
  (test-assert (string? gsc-bin))
  (if gsc-bin
      (let* ((root-dir (path-strip-trailing-directory-separator
                        (path-directory
                         (path-strip-trailing-directory-separator
                          (path-directory gsc-bin)))))
             (gsc-rt-opt (string-append "-:~~bin=" (path-expand "bin" root-dir)
                                        ",~~lib=" (path-expand "lib" root-dir)
                                        ",~~include=" (path-expand "include" root-dir)))
             (tmpdir (path-expand
                      (string-append "gambit-direct-mir-test-"
                                     (number->string (##os-getpid)))
                      (path-normalize (current-directory))))
             (src-scm (path-expand "mir_diff_mod.scm" tmpdir))
             (src-c   (path-expand "mir_diff_mod.c" tmpdir))
             (src-mir (path-expand "mir_diff_mod.mir" tmpdir))
             (ora-exe (path-expand "mir_oracle_exe" tmpdir)))
        (dynamic-wind
          (lambda ()
            (create-directory tmpdir))
          (lambda ()
            (call-with-output-file src-scm
              (lambda (p)
                (display "(declare (standard-bindings) (extended-bindings) (block))\n" p)
                ;; Pure-GVM procedures: self-tail loop, non-tail recursion, closures,
                ;; pairs, vectors, rest args, checked fixnums, and unboxed flonums.
                (display "(define (fib-tail n a b)\n" p)
                (display "  (if (fx<= n 0) a (fib-tail (fx- n 1) b (fx+ a b))))\n" p)
                (display "(define (tree-sum d)\n" p)
                (display "  (if (fx<= d 0) (cons 1 2)\n" p)
                (display "      (let ((l (tree-sum (fx- d 1))) (r (tree-sum (fx- d 1))))\n" p)
                (display "        (cons (fx+ (car l) (cdr r)) (fx+ (cdr l) (car r))))))\n" p)
                (display "(define (make-adder k)\n" p)
                (display "  (lambda (x . extra)\n" p)
                (display "    (let loop ((lst extra) (acc (fx+ x k)))\n" p)
                (display "      (if (null? lst) acc (loop (cdr lst) (fx+ acc (car lst)))))))\n" p)
                (display "(define (flo-kernel n acc)\n" p)
                (display "  (if (fx<= n 0) (inexact->exact (flround (fl* acc 1000.0)))\n" p)
                (display "      (flo-kernel (fx- n 1) (fl+ (fl* acc 0.5) 1.25))))\n" p)
                ;; Core numeric, predicate, type, thread, and symkey ops.
                (display "(define (core-ops-kernel)\n" p)
                (display "  (let* ((a1 (##fxabs? -42))\n" p)
                (display "         (a2 (##fxabs? (##least-fixnum)))\n" p)
                (display "         (sq1 (##fxsquare? 1000000))\n" p)
                (display "         (sq2 (##fxsquare? (##fxarithmetic-shift-left 1 32)))\n" p)
                (display "         (fls (list (##fxlength 0) (##fxlength 1) (##fxlength -1)\n" p)
                (display "                    (##fxlength -2) (##fxlength 1024)\n" p)
                (display "                    (##fxlength (##greatest-fixnum))\n" p)
                (display "                    (##fxlength (##least-fixnum))\n" p)
                (display "                    (##fxbit-count 255) (##fxbit-count -1)\n" p)
                (display "                    (##fxif 15 240 170) (##fxbit-set? 3 8) (##fxbit-set? 2 8)))\n" p)
                (display "         (mods (list (##fxmodulo 7 3) (##fxmodulo -7 3)\n" p)
                (display "                     (##fxmodulo 7 -3) (##fxmodulo -7 -3)\n" p)
                (display "                     (##fxmodulo -6 3)))\n" p)
                (display "         (fint (list (##flinteger? 3.0) (##flinteger? 3.5)\n" p)
                (display "                     (##flinteger? +inf.0) (##flinteger? -inf.0)\n" p)
                (display "                     (##flinteger? +nan.0)\n" p)
                (display "                     (##flodd? 3.0) (##flodd? 4.0) (##fleven? 4.0) (##fleven? 3.5)\n" p)
                (display "                     (##flmin 3.5 -2.25) (##flmax 3.5 -2.25)\n" p)
                (display "                     (##flscalbn 1.5 3) (##flilogb 16.0)\n" p)
                (display "                     (inexact->exact (flround (fl* (##flsinh 1.0) 1000.0)))\n" p)
                (display "                     (inexact->exact (flround (fl* (##flcosh 1.0) 1000.0)))\n" p)
                (display "                     (inexact->exact (flround (fl* (##flexpm1 1.0) 1000.0)))\n" p)
                (display "                     (inexact->exact (flround (fl* (##fllog1p 1.0) 1000.0)))\n" p)
                (display "                     (##fl<= 1.73833895195875e-310 2.0e-310)\n" p)
                (display "                     (##fl<= 1.73833895195875e-310 1.0e-310)\n" p)
                (display "                     (##fl= (##fl* 4.9406564584124654e-324 2.0) 9.88131291682493e-324)))\n" p)
                (display "         (fex (list (##fixnum->flonum-exact? 0)\n" p)
                (display "                    (##fixnum->flonum-exact? (##fxarithmetic-shift-left 1 53))\n" p)
                (display "                    (##fixnum->flonum-exact? (##fx+ (##fxarithmetic-shift-left 1 53) 1))\n" p)
                (display "                    (##fixnum->flonum-exact? (##least-fixnum))\n" p)
                (display "                    (##fixnum->flonum-exact? (##greatest-fixnum))))\n" p)
                (display "         (z (##cpxnum-make 3 4))\n" p)
                (display "         (cpx (list (##real-part z) (##imag-part z)\n" p)
                (display "                    (##real-part 9) (##imag-part 9)\n" p)
                (display "                    (##complex? 1) (##complex? 1.5) (##complex? z) (##complex? 'a)\n" p)
                (display "                    (##number? 1) (##number? 'a)\n" p)
                (display "                    (##possibly-equal? (cons 1 2) (cons 3 4))\n" p)
                (display "                    (##possibly-equal? 1 2)))\n" p)
                (display "         (vs (##values 1 2))\n" p)
                (display "         (bx (##box 7))\n" p)
                (display "         (vp (list (##values? vs) (##values? bx) (##values? 5)\n" p)
                (display "                   (##possibly-eqv? 1 2) (##possibly-eqv? 1 'a)\n" p)
                (display "                   (##structure? (##current-thread))\n" p)
                (display "                   (##fx> (##max-char-code) 65535)))\n" p)
                (display "         (td (##structure-type (##current-thread)))\n" p)
                (display "         (tf (list (##symbol? (##type-id td)) (##symbol? (##type-name td))\n" p)
                (display "                   (##fixnum? (##type-flags td)) (##not (##eq? (##type-fields td) #f))\n" p)
                (display "                   (##string? (##symbol->string? 'hello))\n" p)
                (display "                   (##string? (##keyword->string? hello:)))))\n" p)
                (display "    (list a1 a2 sq1 sq2 fls mods fint fex cpx vp tf)))\n" p)
                ;; Homogeneous vectors & strings: ref/set/shrink/in-bounds/small-alloc/ctor.
                (display "(define (homovec-kernel)\n" p)
                (display "  (let* ((st (##make-string-small 4 #\\A))\n" p)
                (display "         (_ (##string-set! st 1 #\\z))\n" p)
                (display "         (_ (##string-shrink! st 3))\n" p)
                (display "         (st2 (##string #\\x #\\y))\n" p)
                (display "         (u8 (##make-u8vector-small 4 200))\n" p)
                (display "         (_ (##u8vector-set! u8 2 77))\n" p)
                (display "         (_ (##u8vector-shrink! u8 3))\n" p)
                (display "         (s8 (##s8vector -5 127 -128))\n" p)
                (display "         (s16 (##make-s16vector-small 3 -300))\n" p)
                (display "         (u16 (##u16vector 0 65535 1234))\n" p)
                (display "         (s32 (##make-s32vector-small 2 -70000))\n" p)
                (display "         (_ (##s32vector-set! s32 1 123456789))\n" p)
                (display "         (u32 (##u32vector 0 4294967295))\n" p)
                (display "         (s64 (##make-s64vector-small 2))\n" p)
                (display "         (_ (##s64vector-set!-fixnum s64 0 -987654))\n" p)
                (display "         (_ (##s64vector-set!-fixnum s64 1 123456))\n" p)
                (display "         (f32 (##make-f32vector-small 3 1.5))\n" p)
                (display "         (_ (##f32vector-set! f32 1 -2.25))\n" p)
                (display "         (f64 (##f64vector 2.5 -3.75 0.125))\n" p)
                (display "         (_ (##f64vector-set! f64 2 4.5))\n" p)
                (display "         (_ (##f64vector-shrink! f64 2))\n" p)
                (display "         (gv (##make-vector-small 4 9))\n" p)
                (display "         (_ (##vector-shrink! gv 2)))\n" p)
                (display "    (list st st2 (##string-ref st 1) (##string-in-bounds? st 2) (##string-in-bounds? st 3)\n" p)
                (display "          (##u8vector-length u8) (##u8vector-ref u8 0) (##u8vector-ref u8 2)\n" p)
                (display "          (##s8vector-ref s8 0) (##s8vector-ref s8 2)\n" p)
                (display "          (##s16vector-ref s16 1) (##u16vector-ref u16 1)\n" p)
                (display "          (##s32vector-ref s32 0) (##s32vector-ref s32 1)\n" p)
                (display "          (##u32vector-ref u32 1) (##u32vector-in-bounds? u32 1) (##u32vector-in-bounds? u32 2)\n" p)
                (display "          (##s64vector-ref-fixnum s64 0) (##s64vector-ref-fixnum s64 1)\n" p)
                (display "          (inexact->exact (fl* 4.0 (##f32vector-ref f32 1)))\n" p)
                (display "          (inexact->exact (fl* 4.0 (##f64vector-ref f64 1)))\n" p)
                (display "          (##f64vector-length f64) (##vector-length gv))))\n" p)
                ;; 64-bit Bignum suite: arithmetic, mul/div/quo/rem/test, bitwise, cat, copy, shrink.
                (display "(define (bignum-kernel)\n" p)
                (display "  (let* ((b1 (##fixnum->bignum -1))\n" p)
                (display "         (b2 (##fixnum->bignum 42))\n" p)
                (display "         (b3 (##fixnum->bignum 0))\n" p)
                (display "         (w (list (##bignum.adigit-width) (##bignum.mdigit-width) (##bignum.fdigit-width)\n" p)
                (display "                  (##bignum.adigit-length b1) (##bignum.mdigit-length b1) (##bignum.fdigit-length b1)))\n" p)
                (display "         (preds (list (##bignum.negative? b1) (##bignum.negative? b2)\n" p)
                (display "                      (##bignum.adigit-ones? b1 0) (##bignum.adigit-zero? b3 0)\n" p)
                (display "                      (##bignum.adigit-negative? b1 0) (##bignum.adigit-= b2 b2 0)\n" p)
                (display "                      (##bignum.adigit-< b2 b1 0) (##bignum.adigit-< b1 b2 0)))\n" p)
                (display "         (c-inc (##bignum.adigit-inc! b1 0))\n" p)
                (display "         (c-dec (##bignum.adigit-dec! b1 0))\n" p)
                (display "         (_ (##bignum.adigit-copy! b3 0 b2 0))\n" p)
                (display "         (c-add1 (##bignum.adigit-add! b3 0 b1 0 0))\n" p)
                (display "         (v-add1 (##bignum.mdigit-ref b3 0))\n" p)
                (display "         (c-sub1 (##bignum.adigit-sub! b3 0 b2 0 1))\n" p)
                (display "         (v-sub1 (##bignum.mdigit-ref b3 0))\n" p)
                (display "         (bm (##fixnum->bignum 0))\n" p)
                (display "         (_ (##bignum.mdigit-set! bm 0 100000))\n" p)
                (display "         (_ (##bignum.mdigit-set! bm 1 3))\n" p)
                (display "         (mc (##bignum.mdigit-mul! bm 0 b2 0 1000000000 7))\n" p)
                (display "         (m0 (##bignum.mdigit-ref bm 0))\n" p)
                (display "         (mq (##bignum.mdigit-quotient bm 1 1000))\n" p)
                (display "         (mr (##bignum.mdigit-remainder bm 1 1000 mq))\n" p)
                (display "         (mt1 (##bignum.mdigit-test? 5 1000 0 4999))\n" p)
                (display "         (mt2 (##bignum.mdigit-test? 5 1000 0 5000))\n" p)
                (display "         (dv (##fixnum->bignum 7))\n" p)
                (display "         (db (##bignum.mdigit-div! bm 0 dv 0 1000000000 -1))\n" p)
                (display "         (bm0 (##bignum.mdigit-ref bm 0))\n" p)
                (display "         (bx (##fixnum->bignum 15))\n" p)
                (display "         (by (##fixnum->bignum 6))\n" p)
                (display "         (_ (##bignum.adigit-bitwise-xor! bx 0 by 0))\n" p)
                (display "         (bx1 (##bignum.mdigit-ref bx 0))\n" p)
                (display "         (_ (##bignum.adigit-bitwise-not! bx 0))\n" p)
                (display "         (bx2 (##bignum.fdigit-ref bx 0))\n" p)
                (display "         (_ (##bignum.fdigit-set! bx 0 171))\n" p)
                (display "         (bx3 (##bignum.fdigit-ref bx 0))\n" p)
                (display "         (bc (##fixnum->bignum 0))\n" p)
                (display "         (_ (##bignum.adigit-cat! bc 0 b2 0 b1 0 8))\n" p)
                (display "         (bc0 (##bignum.mdigit-ref bc 0)))\n" p)
                (display "    (list w preds c-inc c-dec c-add1 v-add1 c-sub1 v-sub1\n" p)
                (display "          mc m0 mq mr mt1 mt2 db bm0 bx1 bx2 bx3 bc0)))\n" p)
                ;; Symkey hash-bucket switch dispatch (BEGIN_SWITCH_SYMKEY).
                (display "(define (symkey-switch x)\n" p)
                (display "  (case x\n" p)
                (display "    ((alpha) 1) ((beta) 2) ((gamma) 3) ((delta) 4)\n" p)
                (display "    ((epsilon) 5) ((zeta) 6) ((eta) 7) ((theta) 8)\n" p)
                (display "    ((iota) 9) ((kappa) 10) ((lambda) 11) ((mu) 12)\n" p)
                (display "    (else 0)))\n" p)
                ;; Register-aliasing stress test (dst aliases source register).
                (display "(define (alias-kernel x y)\n" p)
                (display "  (let ((a (##fx+? (##greatest-fixnum) 1))\n" p)
                (display "        (b (##fx-? (##least-fixnum) 1))\n" p)
                (display "        (c (##fx*? (##greatest-fixnum) 2))\n" p)
                (display "        (d (##fx-? (##least-fixnum)))\n" p)
                (display "        (e (##fxmax y x))\n" p)
                (display "        (f (##fxmin y x))\n" p)
                (display "        (g (##fxmodulo x y)))\n" p)
                (display "    (list a b c d e f g)))\n" p)
                ;; Static immutable scalar subtyped data (offloaded to MIR u64 data items).
                (display "(define (static-data-kernel)\n" p)
                (display "  (list '#u8(0 1 2 127 128 254 255 17 42 99)\n" p)
                (display "        '#s8(-128 -1 0 1 127 -42 19)\n" p)
                (display "        '#u16(0 1 255 65535 12345)\n" p)
                (display "        '#s16(-32768 -1 0 32767 -999)\n" p)
                (display "        '#u32(0 1 4294967295 305419896)\n" p)
                (display "        '#s32(-2147483648 -1 0 2147483647)\n" p)
                (display "        '#u64(0 1 18446744073709551615 81985529216486895)\n" p)
                (display "        '#s64(-9223372036854775808 -1 0 9223372036854775807)\n" p)
                (display "        '#f32(-1.5 0.0 3.25)\n" p)
                (display "        '#f64(-2.75 0.0 1.73833895195875e-310 3.141592653589793)\n" p)
                (display "        \"Direct-MIR static data!\"\n" p)
                (display "        1234567890123456789012345678901234567890\n" p)
                (display "        -9876543210987654321098765432109876543210))\n" p)
                ;; Mutual recursion exercising intra-cluster sibling calls & returns.
                (display "(define (even-rec? n) (if (##fx= n 0) #t (odd-rec? (##fx- n 1))))\n" p)
                (display "(define (odd-rec? n) (if (##fx= n 0) #f (even-rec? (##fx- n 1))))\n" p)
                ;; Inline C / FFI procedure in the SAME module -> must fall back to Shard 0 C.
                (display "(define (ffi-mix x)\n" p)
                (display "  (##c-code \"___RESULT = ___FIX(___INT(___ARG1) * 3 + 7);\" x))\n" p)
                (display "(define (run-all)\n" p)
                (display "  (let* ((f (make-adder 10))\n" p)
                (display "         (t (tree-sum 6))\n" p)
                (display "         (sw (list (symkey-switch 'alpha) (symkey-switch 'theta)\n" p)
                (display "                   (symkey-switch 'mu) (symkey-switch 'other) (symkey-switch 99)))\n" p)
                (display "         (v (vector (fib-tail 20 0 1) (car t) (cdr t) (f 5 6 7)\n" p)
                (display "                    (flo-kernel 40 2.0) (ffi-mix 11)\n" p)
                (display "                    (core-ops-kernel) (homovec-kernel) (bignum-kernel)\n" p)
                (display "                    sw (alias-kernel -7 3) (static-data-kernel)\n" p)
                (display "                    (list (even-rec? 100) (odd-rec? 100) (even-rec? 99) (odd-rec? 99)))))\n" p)
                (display "    v))\n" p)
                (display "(write (run-all))\n(newline)\n" p)))

            ;; 1. Compile with GAMBIT_DIRECT_MIR=1 under standard C11 / MIR host contract.
            (let ((mir-abi-ok?
                   (string=?
                    (run-process-checked
                     gsc-bin
                     (list gsc-rt-opt "-e"
                           "(display (if (c#**host-mir-abi-layout) \"YES\" \"NO\"))"))
                    "YES")))
              (dynamic-wind
                (lambda () (setenv "GAMBIT_DIRECT_MIR" "1"))
                (lambda ()
                  (run-process-checked
                   gsc-bin
                   (list gsc-rt-opt "-f" "-no-c-entries" "-c" "-o" src-c src-scm)))
                (lambda () (setenv "GAMBIT_DIRECT_MIR")))

              (test-assert (file-exists? src-c))
              (if (not mir-abi-ok?)
                  (begin
                    ;; Under generational GC / multi-VM hosts where MIR ABI layout
                    ;; is unavailable, Direct-MIR must fail closed cleanly to pure C.
                    (test-assert (not (file-exists? src-mir)))
                    (run-process-checked
                     gsc-bin
                     (list gsc-rt-opt "-f" "-exe" "-cc-options" "-U___SINGLE_HOST" "-o" ora-exe src-c))
                    (let ((c-oracle-out (run-process-checked ora-exe '("-:dq"))))
                      (test-assert (not (not (string-contains-sub c-oracle-out "#(6765 96 96 28 2500 40 "))))))
                  (begin
                    (test-assert (file-exists? src-mir))
                    (let ((c-txt (read-text-file src-c))
                          (mir-txt (read-text-file src-mir)))
                      ;; Linker metadata records direct-mir admission ratio.
                      (test-assert (not (not (string-contains-sub c-txt "direct-mir"))))
                      ;; Pure-GVM procedures are clustered into bounded MIR host functions
                      ;; and mapped via #define ___H_<proc> ___MIR{C,H}_... in Shard 0 C.
                      (test-assert (not (not (string-contains-sub mir-txt "MIRC_"))))
                      (test-assert (not (not (string-contains-sub c-txt "extern void ___MIRC_"))))
                      (test-assert (not (not (string-contains-sub c-txt "#define ___H_fib_2d_tail ___MIR"))))
                      (test-assert (not (not (string-contains-sub c-txt "#define ___H_tree_2d_sum ___MIR"))))
                      (test-assert (not (not (string-contains-sub c-txt "#define ___H_make_2d_adder ___MIR"))))
                      (test-assert (not (not (string-contains-sub c-txt "#define ___H_flo_2d_kernel ___MIR"))))
                      (test-assert (not (not (string-contains-sub c-txt "#define ___H_core_2d_ops_2d_kernel ___MIR"))))
                      (test-assert (not (not (string-contains-sub c-txt "#define ___H_homovec_2d_kernel ___MIR"))))
                      (test-assert (not (not (string-contains-sub c-txt "#define ___H_bignum_2d_kernel ___MIR"))))
                      (test-assert (not (not (string-contains-sub c-txt "#define ___H_symkey_2d_switch ___MIR"))))
                      (test-assert (not (not (string-contains-sub c-txt "#define ___H_alias_2d_kernel ___MIR"))))
                      (test-assert (not (not (string-contains-sub c-txt "#define ___H_static_2d_data_2d_kernel ___MIR"))))
                      (test-assert (not (not (string-contains-sub c-txt "#define ___H_even_2d_rec_3f_ ___MIR"))))
                      (test-assert (not (not (string-contains-sub c-txt "#define ___H_odd_2d_rec_3f_ ___MIR"))))
                      ;; Static scalar subtyped constants are offloaded to native MIR u64 data items.
                      (test-assert (not (not (string-contains-sub mir-txt "MIRX_"))))
                      (test-assert (not (not (string-contains-sub mir-txt ": u64 "))))
                      (test-assert (not (not (string-contains-sub c-txt "extern ___WORD ___MIRX_"))))
                      ;; Inline C procedure ffi-mix is gated out of .mir and stays in Shard 0 C.
                      (test-assert (not (string-contains-sub c-txt "#define ___H_ffi_2d_mix ___MIR")))
                      (test-assert (not (string-contains-sub mir-txt "ffi_2d_mix: func")))
                      (test-assert (not (not (string-contains-sub c-txt "___MIR_ANCHOR_"))))

                      ;; Differential Oracle check: compile and execute the pure-C oracle.
                      (run-process-checked
                       gsc-bin
                       (list gsc-rt-opt "-f" "-exe" "-cc-options" "-U___SINGLE_HOST" "-o" ora-exe src-c))
                      (let ((c-oracle-out (run-process-checked ora-exe '("-:dq"))))
                        (test-assert (not (not (string-contains-sub c-oracle-out "#(6765 96 96 28 2500 40 "))))

                        ;; If c2m is present in C2M_CC, assemble .mir -> .bmir AND when
                        ;; shared libgambit is built in root-dir/lib, run a live c2m JIT
                        ;; differential-oracle parity check against the pure-C output!
                        (let ((c2m-bin (getenv "C2M_CC" #f)))
                          (if (and c2m-bin (file-exists? c2m-bin))
                              (let ((bmir-out (path-expand "mir_diff_mod.mir.bmir" tmpdir))
                                    (c-bmir   (path-expand "mir_diff_mod.c.bmir" tmpdir))
                                    (lnk-c    (path-expand "mir_diff_mod_.c" tmpdir))
                                    (lnk-bmir (path-expand "mir_diff_mod_.c.bmir" tmpdir))
                                    (lib-dir  (path-expand "lib" root-dir))
                                    (inc-dir  (path-expand "include" root-dir)))
                                (run-process-checked c2m-bin (list "-c" src-mir "-o" bmir-out))
                                (test-assert (file-exists? bmir-out))
                                (if (or (file-exists? (path-expand "libgambit.dylib" lib-dir))
                                        (file-exists? (path-expand "libgambit.so" lib-dir)))
                                    (begin
                                      (run-process-checked
                                       gsc-bin
                                       (list gsc-rt-opt "-f" "-link" "-o" lnk-c src-c))
                                      (let ((compile-c2m
                                             (lambda (in-c out-bmir extra-defs)
                                               (if (and (string-contains-sub
                                                         (symbol->string (caddr (system-type)))
                                                         "darwin")
                                                        (file-exists? "/usr/bin/clang"))
                                                   (let ((pp-c (string-append out-bmir ".pp.c")))
                                                     (run-process-checked
                                                      "/bin/sh"
                                                      (list "-c"
                                                            (string-append
                                                             "/usr/bin/clang -E -P -fno-blocks -Wno-macro-redefined"
                                                             " -D__MIRC__ -D___DONT_TRUST_C_TCO"
                                                             " -D'__header_always_inline=static inline'"
                                                             " -D'__header_inline=static inline'"
                                                             " -D'__attribute__(x)=' -D'__asm(x)=' -D'__asm__(x)='"
                                                             " -D'__builtin_expect(x,y)=(x)'"
                                                             " -D'__builtin_bswap16(x)=(x)' -D'__builtin_bswap32(x)=(x)' -D'__builtin_bswap64(x)=(x)'"
                                                             " -D'__builtin_fabs(x)=fabs(x)' -D'__builtin_fabsf(x)=fabsf(x)' -D'__builtin_fabsl(x)=fabsl(x)'"
                                                             " -D'__builtin_inf()=(1.0/0.0)' -D'__builtin_inff()=(1.0f/0.0f)' -D'__builtin_infl()=(1.0L/0.0L)'"
                                                             " -D_Nullable= -D_Nonnull= -D_Null_unspecified="
                                                             " -D_Float16=short -D'__uint128_t=struct{unsigned long a,b;}'"
                                                             " " extra-defs
                                                             " -I'" inc-dir "' '" in-c "'"
                                                             " | sed 's/typedef __builtin_va_list/typedef char */g;"
                                                             " s/typedef __darwin_va_list va_list;//g;"
                                                             " s/^inline /static inline /g' > '" pp-c "'")))
                                                     (run-process-checked
                                                      c2m-bin
                                                      (list "-w" "-c" "-O2" pp-c "-o" out-bmir)))
                                                   (run-process-checked
                                                    c2m-bin
                                                    (append (list "-w" "-c" "-O2"
                                                                  "-D__GCC_HAVE_SYNC_COMPARE_AND_SWAP_8=1")
                                                            (if (string=? extra-defs "")
                                                                '()
                                                                (list extra-defs))
                                                            (list "-I" inc-dir in-c "-o" out-bmir)))))))
                                        (compile-c2m src-c c-bmir "-D___GAMBIT_DIRECT_MIR")
                                        (compile-c2m lnk-c lnk-bmir ""))
                                      (let ((mir-jit-out
                                             (run-process-checked
                                              c2m-bin
                                              (list (string-append "-L" lib-dir)
                                                    "-lgambit" "-O2"
                                                    c-bmir bmir-out lnk-bmir
                                                    "-eg" "-:dq"))))
                                        (test-equal c-oracle-out mir-jit-out)))))))))))))
          (lambda ()
            (delete-file-or-directory tmpdir #t))))))
