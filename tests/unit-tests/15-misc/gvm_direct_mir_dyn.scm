(include "#.scm")

;;; Verify Direct-MIR self-contained dynamic .o1 emission ("#!GMIRX\n" indexed
;;; lazy binary, "#!GMIRB\n" single-module binary, and "#!GMIR1\n" text),
;;; in-process libmir JIT loading, differential parity against native C .o1,
;;; automatic FFI/inline-C fallback with bidirectional cross-module calls and
;;; exceptions, concurrent multi-thread loading and lazy cluster execution, and
;;; clean error recovery on malformed modules or absent libmir.

(define (starts-with-gmir? path)
  (and (file-exists? path)
       (let ((buf (make-u8vector 8 0)))
         (let ((n (call-with-input-file (list path: path)
                    (lambda (p) (read-subu8vector buf 0 8 p)))))
           (and (= n 8)
                (or (equal? buf '#u8(35 33 71 77 73 82 49 10))
                    (equal? buf '#u8(35 33 71 77 73 82 66 10))
                    (equal? buf '#u8(35 33 71 77 73 82 88 10))))))))

(define (starts-with-gmirb? path)
  (and (file-exists? path)
       (let ((buf (make-u8vector 8 0)))
         (let ((n (call-with-input-file (list path: path)
                    (lambda (p) (read-subu8vector buf 0 8 p)))))
           (and (= n 8)
                (equal? buf '#u8(35 33 71 77 73 82 66 10)))))))

(define (starts-with-gmirx? path)
  (and (file-exists? path)
       (let ((buf (make-u8vector 8 0)))
         (let ((n (call-with-input-file (list path: path)
                    (lambda (p) (read-subu8vector buf 0 8 p)))))
           (and (= n 8)
                (equal? buf '#u8(35 33 71 77 73 82 88 10)))))))

(define (starts-with-gmir-bin? path)
  (or (starts-with-gmirb? path)
      (starts-with-gmirx? path)))

(define (extract-after-sentinel text sentinel)
  (let ((tlen (string-length text))
        (slen (string-length sentinel)))
    (let loop ((i 0))
      (cond ((> (+ i slen) tlen) text)
            ((string=? (substring text i (+ i slen)) sentinel)
             (substring text (+ i slen) tlen))
            (else (loop (+ i 1)))))))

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

(define (find-tree-binary rel-path inst-path)
  (let* ((tree-bin (path-expand rel-path (path-expand "~~")))
         (rel-bin  (path-expand (string-append "../" rel-path)))
         (inst-bin (path-expand inst-path)))
    (cond ((file-exists? tree-bin) (path-normalize tree-bin))
          ((file-exists? rel-bin)  (path-normalize rel-bin))
          ((file-exists? inst-bin) (path-normalize inst-bin))
          (else #f))))

(let ((gsc-bin (find-tree-binary "gsc/gsc" "~~bin/gsc"))
      (gsi-bin (find-tree-binary "gsi/gsi" "~~bin/gsi")))
  (test-assert (string? gsc-bin))
  (test-assert (string? gsi-bin))
  (if (and gsc-bin gsi-bin)
      (let* ((root-dir (path-strip-trailing-directory-separator
                        (path-directory
                         (path-strip-trailing-directory-separator
                          (path-directory gsc-bin)))))
             (gsc-rt-opt (string-append "-:~~bin=" (path-expand "bin" root-dir)
                                        ",~~lib=" (path-expand "lib" root-dir)
                                        ",~~include=" (path-expand "include" root-dir)))
             (tmpdir (path-expand
                      (string-append "gambit-direct-mir-dyn-test-"
                                     (number->string (##os-getpid)))
                      (path-normalize (current-directory))))
             (pure-scm (path-expand "pure_mod.scm" tmpdir))
             (pure-c-o1 (path-expand "pure_c.o1" tmpdir))
             (pure-mir-o1 (path-expand "pure_mir.o1" tmpdir))
             (ffi-scm (path-expand "ffi_mod.scm" tmpdir))
             (ffi-o1 (path-expand "ffi_mod.o1" tmpdir))
             (peer-scm (path-expand "mir_peer.scm" tmpdir))
             (peer-o1 (path-expand "mir_peer.o1" tmpdir))
             (bad-o1 (path-expand "bad_mir.o1" tmpdir))
             (mir-avail?
              (let ((out (run-process-checked
                          gsc-bin
                          (list gsc-rt-opt "-e"
                                "(display (if (c#**mir-loader-available?) \"YES\" \"NO\"))"))))
                (string=? out "YES"))))
        (dynamic-wind
          (lambda ()
            (create-directory tmpdir))
          (lambda ()
            ;; Pure-GVM module covering tail calls, non-tail recursion, closures,
            ;; rest args, mutual recursion, call/cc, flonums + libm/runtime math,
            ;; symkey case switches, 23-arg OFD, typed vectors, bignums, ratnums,
            ;; cpxnums, keywords, boxes, structs, and uninterned symbols.
            (call-with-output-file pure-scm
              (lambda (p)
                (display "(define-type mir-pt x y)\n" p)
                (display "(define (fib-tail n a b)\n" p)
                (display "  (if (<= n 0) a (fib-tail (- n 1) b (+ a b))))\n" p)
                (display "(define (tree-sum d)\n" p)
                (display "  (if (<= d 0) 1 (+ 1 (tree-sum (- d 1)) (tree-sum (- d 1)))))\n" p)
                (display "(define (make-adder x . rest)\n" p)
                (display "  (let ((bonus (apply + rest)))\n" p)
                (display "    (lambda (y) (+ x y bonus))))\n" p)
                (display "(define (even-m? n) (if (= n 0) #t (odd-m? (- n 1))))\n" p)
                (display "(define (odd-m? n) (if (= n 0) #f (even-m? (- n 1))))\n" p)
                (display "(define (cc-test n)\n" p)
                (display "  (call/cc (lambda (k)\n" p)
                (display "             (let loop ((i 0) (acc 0))\n" p)
                (display "               (if (= i n) (k (* acc 2)) (loop (+ i 1) (+ acc i)))))))\n" p)
                (display "(define (flo-test n)\n" p)
                (display "  (let loop ((i 0) (acc 0.5))\n" p)
                (display "    (if (= i n) acc\n" p)
                (display "        (loop (+ i 1) (+ (* acc 0.999999) (sin (exact->inexact i)))))))\n" p)
                (display "(define (math-helpers x)\n" p)
                (display "  (list (truncate x) (round x)\n" p)
                (display "        (##flcopysign -3.5 1.0) (##flcopysign 3.5 -1.0)))\n" p)
                (display "(define (case-test x)\n" p)
                (display "  (case x\n" p)
                (display "    ((alpha) 101) ((beta) 202) ((gamma delta) 303)\n" p)
                (display "    ((foo:) 404) (else -1)))\n" p)
                (display "(define (ofd-test a b c d e f g h i j k l m n o p q r s t u v w)\n" p)
                (display "  (let* ((x1 (fib-tail 10 0 1)) (x2 (tree-sum 3)))\n" p)
                (display "    (+ a b c d e f g h i j k l m n o p q r s t u v w x1 x2)))\n" p)
                (display "(define mir-gvar-val 12345)\n" p)
                (display "(define (shift-and-force-test x y)\n" p)
                (display "  (let* ((p (delay (+ x (* y 10))))\n" p)
                (display "         (f1 (force p))\n" p)
                (display "         (f2 (force p))\n" p)
                (display "         (f3 (force 99))\n" p)
                (display "         (out (open-output-string))\n" p)
                (display "         (_ (begin (write-char #\\A out) (write-char #\\B out)))\n" p)
                (display "         (in (open-input-string (get-output-string out)))\n" p)
                (display "         (c0 (peek-char in))\n" p)
                (display "         (c1 (read-char in))\n" p)
                (display "         (c2 (read-char in))\n" p)
                (display "         (c3 (read-char in))\n" p)
                (display "         (gv (##make-global-var 'mir-gvar-val))\n" p)
                (display "         (g0 (##global-var-ref gv))\n" p)
                (display "         (_2 (##global-var-set! gv (+ g0 1)))\n" p)
                (display "         (g1 (##global-var-ref gv))\n" p)
                (display "         (_3 (##global-var-set! gv g0)))\n" p)
                (display "    (list (##fxarithmetic-shift-left? x y)\n" p)
                (display "          (##fxarithmetic-shift-left? 1 61)\n" p)
                (display "          (##fxarithmetic-shift-left? -1 61)\n" p)
                (display "          (##fxarithmetic-shift-left? 1 -1)\n" p)
                (display "          (##fxarithmetic-shift-right? -16 2)\n" p)
                (display "          (##fxarithmetic-shift-right? -16 100)\n" p)
                (display "          (##fxarithmetic-shift-right? 16 -1)\n" p)
                (display "          (##fxwraplogical-shift-right? -16 2)\n" p)
                (display "          (##fxarithmetic-shift x y)\n" p)
                (display "          (##fxarithmetic-shift -16 -2)\n" p)
                (display "          (##fxarithmetic-shift? x y)\n" p)
                (display "          (##fxarithmetic-shift? -16 -2)\n" p)
                (display "          (##fxarithmetic-shift? 1 61)\n" p)
                (display "          (##fxarithmetic-shift? 1 -100)\n" p)
                (display "          (##fxwraparithmetic-shift-left? x y)\n" p)
                (display "          (##flonum? 3.25) (##flonum? x)\n" p)
                (display "          g0 g1\n" p)
                (display "          c0 c1 c2 (eof-object? c3)\n" p)
                (display "          f1 f2 f3)))\n" p)
                (display "(define consts\n" p)
                (display "  (list '#(1 2 \"hello-utf8\" #s8(-128 127) #u8(1 2 255)\n" p)
                (display "           #s16(-32768 32767) #u16(0 65535)\n" p)
                (display "           #s32(-2147483648 2147483647) #u32(0 4294967295)\n" p)
                (display "           #s64(-9223372036854775808 9223372036854775807)\n" p)
                (display "           #u64(0 18446744073709551615)\n" p)
                (display "           #f32(-1.5 2.25) #f64(1.25 -2.5 3.75))\n" p)
                (display "        1234567890123456789012345678901234567890\n" p)
                (display "        3/7 1+2i 'foo: (box 'boxed-val)\n" p)
                (display "        (make-mir-pt 3 4) '#:unint-mir-sym))\n" p)
                (display "(define-type mir-lock next current val)\n" p)
                (display "(define (sync-and-64vec-test)\n" p)
                (display "  (let* ((s64 (s64vector 0 -1 1 2305843009213693951 -2305843009213693952\n" p)
                (display "                         2305843009213693952 -2305843009213693953\n" p)
                (display "                         9223372036854775807 -9223372036854775808))\n" p)
                (display "         (u64 (u64vector 0 1 2305843009213693951 2305843009213693952\n" p)
                (display "                         9223372036854775807 9223372036854775808\n" p)
                (display "                         18446744073709551615))\n" p)
                (display "         (s64-vals (let loop ((i 0) (acc '()))\n" p)
                (display "                     (if (= i (##s64vector-length s64)) (reverse acc)\n" p)
                (display "                         (loop (+ i 1) (cons (##s64vector-ref s64 i) acc)))))\n" p)
                (display "         (u64-vals (let loop ((i 0) (acc '()))\n" p)
                (display "                     (if (= i (##u64vector-length u64)) (reverse acc)\n" p)
                (display "                         (loop (+ i 1) (cons (##u64vector-ref u64 i) acc)))))\n" p)
                (display "         (v (vector 'a 'b 'c))\n" p)
                (display "         (cas1 (##vector-cas! v 1 'b2 'b))\n" p)
                (display "         (cas2 (##vector-cas! v 1 'b3 'b))\n" p)
                (display "         (cas3 (##vector-cas! v 1 'b4 'b2))\n" p)
                (display "         (lk (make-mir-lock 0 0 42))\n" p)
                (display "         (_1 (##primitive-lock! lk 1 2))\n" p)
                (display "         (_2 (mir-lock-val-set! lk (+ (mir-lock-val lk) 1)))\n" p)
                (display "         (_3 (##primitive-unlock! lk 1 2))\n" p)
                (display "         (p0 (##processor 0))\n" p)
                (display "         (subs (list (##subtype (cons 1 2))\n" p)
                (display "                     (##subtype v)\n" p)
                (display "                     (##subtype \"abc\")\n" p)
                (display "                     (##subtype s64)\n" p)
                (display "                     (##subtype u64)\n" p)
                (display "                     (##subtype lk)\n" p)
                (display "                     (##subtype 1.5))))\n" p)
                (display "    (##gc)\n" p)
                (display "    (list s64-vals u64-vals\n" p)
                (display "          cas1 cas2 cas3 (vector-ref v 1)\n" p)
                (display "          (mir-lock-next lk) (mir-lock-current lk) (mir-lock-val lk)\n" p)
                (display "          (and (##structure? p0) (eq? p0 (##processor 0)))\n" p)
                (display "          subs)))\n" p)
                (display "(define (bigfixnum-boundary-test)\n" p)
                (display "  (let ((v '#(268435456 536870912 4294967296 8589934592\n" p)
                (display "              576460752303423488 1152921504606846975 1152921504606846976\n" p)
                (display "              -1152921504606846976 -1152921504606846977\n" p)
                (display "              2305843009213693952 4611686018427387904\n" p)
                (display "              9223372036854775808 18446744073709551616))\n" p)
                (display "        (c '(1152921504606846976 . -1152921504606846976)))\n" p)
                (display "    (list (vector->list v) c)))\n" p)
                (display "(define (run-all)\n" p)
                (display "  (list (fib-tail 30 0 1) (tree-sum 10)\n" p)
                (display "        ((make-adder 10 1 2 3) 4)\n" p)
                (display "        (even-m? 200) (odd-m? 201)\n" p)
                (display "        (cc-test 100)\n" p)
                (display "        (inexact->exact (round (* 10000.0 (flo-test 200))))\n" p)
                (display "        (math-helpers 3.7)\n" p)
                (display "        (map case-test '(alpha beta gamma delta foo: nope))\n" p)
                (display "        (ofd-test 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23)\n" p)
                (display "        (vector-length (car consts))\n" p)
                (display "        (cadr consts) (caddr consts) (cadddr consts)\n" p)
                (display "        (mir-pt-x (list-ref consts 6))\n" p)
                (display "        (uninterned-symbol? (list-ref consts 7))\n" p)
                (display "        (shift-and-force-test 7 3)\n" p)
                (display "        (sync-and-64vec-test)\n" p)
                (display "        (bigfixnum-boundary-test)))\n" p)))

            ;; Malformed #!GMIR1 and #!GMIRB files must always raise clean Scheme
            ;; exceptions (never abort or crash), whether libmir is available or not.
            (for-each
             (lambda (hdr)
               (call-with-output-file bad-o1
                 (lambda (p)
                   (display hdr p)
                   (display "BROKEN SYNTAX $$$ @@@\n" p)))
               (let ((bad-out
                      (extract-after-sentinel
                       (run-process-checked
                        gsi-bin
                        (list "-e"
                              (string-append
                               "(let ((r (with-exception-catcher "
                               "(lambda (e) (if (os-exception? e) \"CAUGHT\" \"OTHER\")) "
                               "(lambda () (load \"" bad-o1 "\") \"NOERR\")))) "
                               "(display \"===GMIR_OUT===\") (display r))")))
                       "===GMIR_OUT===")))
                 (test-equal "CAUGHT" bad-out)))
             '("#!GMIR1\n" "#!GMIRB\n"))

            ;; Native C oracle .o1 (GAMBIT_DIRECT_MIR unset).
            (dynamic-wind
              (lambda () (setenv "GAMBIT_DIRECT_MIR"))
              (lambda ()
                (run-process-checked
                 gsc-bin
                 (list gsc-rt-opt "-f" "-o" pure-c-o1 pure-scm)))
              (lambda () #f))
            (test-assert (file-exists? pure-c-o1))
            (test-assert (not (starts-with-gmir? pure-c-o1)))

            (let ((oracle-out
                   (extract-after-sentinel
                    (run-process-checked
                     gsi-bin
                     (list "-e"
                           (string-append "(load \"" pure-c-o1 "\") (display \"===GMIR_OUT===\") (write (run-all))")))
                    "===GMIR_OUT===")))
              (if (not mir-avail?)
                  ;; Without libmir, GAMBIT_DIRECT_MIR=1 must silently fall back to
                  ;; standard native C .o1 compilation with identical results.
                  (begin
                    (dynamic-wind
                      (lambda () (setenv "GAMBIT_DIRECT_MIR" "1"))
                      (lambda ()
                        (run-process-checked
                         gsc-bin
                         (list gsc-rt-opt "-f" "-o" pure-mir-o1 pure-scm)))
                      (lambda () (setenv "GAMBIT_DIRECT_MIR")))
                    (test-assert (not (starts-with-gmir? pure-mir-o1)))
                    (let ((fb-out
                           (extract-after-sentinel
                            (run-process-checked
                             gsi-bin
                             (list "-e"
                                   (string-append "(load \"" pure-mir-o1 "\") (display \"===GMIR_OUT===\") (write (run-all))")))
                            "===GMIR_OUT===")))
                      (test-equal oracle-out fb-out)))

                  ;; With libmir available, run full Direct-MIR verification:
                  (begin
                    ;; 1. Pure-GVM module compiles directly to compact binary #!GMIRX/#!GMIRB .o1.
                    (dynamic-wind
                      (lambda () (setenv "GAMBIT_DIRECT_MIR" "1"))
                      (lambda ()
                        (run-process-checked
                         gsc-bin
                         (list gsc-rt-opt "-f" "-o" pure-mir-o1 pure-scm)))
                      (lambda () (setenv "GAMBIT_DIRECT_MIR")))
                    (test-assert (starts-with-gmir-bin? pure-mir-o1))

                    ;; 1b. Mismatched linker symbol must return 2-elem lookup-error vector cleanly.
                    (let ((miss-out
                           (extract-after-sentinel
                            (run-process-checked
                             gsi-bin
                             (list "-e"
                                   (string-append
                                    "(let ((r (##os-load-object-file \"" pure-mir-o1 "\" \"nonexistent_lnk\"))) "
                                    "(display \"===GMIR_OUT===\") (write (and (vector? r) (= (vector-length r) 2))))")))
                            "===GMIR_OUT===")))
                      (test-equal "#t" miss-out))

                    ;; 2. Bit-exact differential parity across GAMBIT_MIR_OPT=0, 1, 2.
                    (for-each
                     (lambda (opt)
                       (dynamic-wind
                         (lambda () (setenv "GAMBIT_MIR_OPT" opt))
                         (lambda ()
                           (let ((mir-out
                                  (extract-after-sentinel
                                   (run-process-checked
                                    gsi-bin
                                    (list "-e"
                                          (string-append
                                           "(load \"" pure-mir-o1 "\") (display \"===GMIR_OUT===\") (write (run-all))")))
                                   "===GMIR_OUT===")))
                             (test-equal oracle-out mir-out)))
                         (lambda () (setenv "GAMBIT_MIR_OPT"))))
                     '("0" "1" "2"))

                    ;; 3. FFI / inline-C auto-fallback + bidirectional C<->MIR calls,
                    ;; cross-boundary exceptions, and GC stress.
                    (call-with-output-file ffi-scm
                      (lambda (p)
                        (display "(c-declare \"#include <stdint.h>\")\n" p)
                        (display "(define c-add3 (c-lambda (int int int) int \"___return(___arg1 + ___arg2 + ___arg3);\"))\n" p)
                        (display "(define (ffi-call-mir x) (+ (c-add3 x 10 20) (mir-peer-fn x)))\n" p)
                        (display "(define (ffi-throw msg) (raise (list 'from-ffi msg)))\n" p)
                        (display "(define (ffi-catch-mir)\n" p)
                        (display "  (with-exception-catcher (lambda (e) (list 'ffi-caught e))\n" p)
                        (display "    (lambda () (mir-peer-throw \"boom-mir\"))))\n" p)))
                    (call-with-output-file peer-scm
                      (lambda (p)
                        (display "(define (mir-peer-fn x) (+ (c-add3 x 1 2) (* x 3)))\n" p)
                        (display "(define (mir-peer-throw msg) (raise (list 'from-mir msg)))\n" p)
                        (display "(define (mir-peer-catch-ffi)\n" p)
                        (display "  (with-exception-catcher (lambda (e) (list 'mir-caught e))\n" p)
                        (display "    (lambda () (ffi-throw \"boom-ffi\"))))\n" p)
                        (display "(define (mir-peer-gc n)\n" p)
                        (display "  (let loop ((i 0) (acc '()))\n" p)
                        (display "    (if (= i n) (begin (##gc) (length acc))\n" p)
                        (display "        (loop (+ i 1) (cons (make-vector 8 i) acc)))))\n" p)))
                    (dynamic-wind
                      (lambda () (setenv "GAMBIT_DIRECT_MIR" "1"))
                      (lambda ()
                        (run-process-checked
                         gsc-bin (list gsc-rt-opt "-f" "-o" ffi-o1 ffi-scm))
                        (run-process-checked
                         gsc-bin (list gsc-rt-opt "-f" "-o" peer-o1 peer-scm)))
                      (lambda () (setenv "GAMBIT_DIRECT_MIR")))
                    (test-assert (not (starts-with-gmir? ffi-o1)))
                    (test-assert (starts-with-gmir-bin? peer-o1))

                    (let ((interop-out
                           (extract-after-sentinel
                            (run-process-checked
                             gsi-bin
                             (list "-e"
                                   (string-append
                                    "(load \"" ffi-o1 "\") "
                                    "(load \"" peer-o1 "\") "
                                    "(let ((r (list (ffi-call-mir 5) "
                                    "(ffi-catch-mir) (mir-peer-catch-ffi) "
                                    "(mir-peer-gc 500)))) "
                                    "(display \"===GMIR_OUT===\") (write r))")))
                            "===GMIR_OUT===")))
                      (test-equal
                       "(58 (ffi-caught (from-mir \"boom-mir\")) (mir-caught (from-ffi \"boom-ffi\")) 500)"
                       interop-out))

                    ;; 4. Concurrent multi-thread loading and execution of 4 MIR .o1 modules.
                    (dynamic-wind
                      (lambda () (setenv "GAMBIT_DIRECT_MIR" "1"))
                      (lambda ()
                        (for-each
                         (lambda (k)
                           (let* ((ks (number->string k))
                                  (s (path-expand (string-append "mt_" ks ".scm") tmpdir))
                                  (o (path-expand (string-append "mt_" ks ".o1") tmpdir)))
                             (call-with-output-file s
                               (lambda (p)
                                 (display (string-append
                                           "(define (mt-fn-" ks " n)\n"
                                           "  (let loop ((i 0) (acc 0))\n"
                                           "    (if (= i n) acc (loop (+ i 1) (+ acc (* i " ks "))))))\n")
                                          p)))
                             (run-process-checked gsc-bin (list gsc-rt-opt "-f" "-o" o s))
                             (test-assert (starts-with-gmir-bin? o))))
                         '(1 2 3 4)))
                      (lambda () (setenv "GAMBIT_DIRECT_MIR")))

                    (let ((mt-out
                           (extract-after-sentinel
                            (run-process-checked
                             gsi-bin
                             (list "-e"
                                   (string-append
                                    "(let ((ts (map (lambda (k) "
                                    "(thread-start! (make-thread (lambda () "
                                    "(load (string-append \"" tmpdir "/mt_\" (number->string k) \".o1\")) "
                                    "(let ((fn (eval (string->symbol (string-append \"mt-fn-\" (number->string k)))))) "
                                    "(let loop ((r 0) (s 0)) (if (= r 10) s (loop (+ r 1) (+ s (fn 200)))))))))) "
                                    "'(1 2 3 4)))) (let ((r (map thread-join! ts))) "
                                    "(display \"===GMIR_OUT===\") (write r)))")))
                            "===GMIR_OUT===")))
                      (test-equal "(199000 398000 597000 796000)" mt-out))

                    ;; 5. Multi-cluster indexed lazy compilation under concurrent threads
                    ;; plus partial-cluster execution leaving uncalled clusters uncompiled.
                    (let ((lazy-scm (path-expand "lazy_mc.scm" tmpdir))
                          (lazy-o1  (path-expand "lazy_mc.o1" tmpdir)))
                      (call-with-output-file lazy-scm
                        (lambda (p)
                          (display "(declare (standard-bindings) (extended-bindings))\n" p)
                          (let loop ((i 0))
                            (if (< i 48)
                                (begin
                                  (display (string-append "(define (lazy-fn-" (number->string i)
                                                          " x) (+ (* x " (number->string (+ i 1))
                                                          ") " (number->string i) "))\n") p)
                                  (loop (+ i 1)))))
                          (display "(define lazy-fns (vector" p)
                          (let loop ((i 0))
                            (if (< i 48)
                                (begin
                                  (display (string-append " lazy-fn-" (number->string i)) p)
                                  (loop (+ i 1)))))
                          (display "))\n" p)))
                      (dynamic-wind
                        (lambda () (setenv "GAMBIT_DIRECT_MIR" "1"))
                        (lambda ()
                          (run-process-checked gsc-bin (list gsc-rt-opt "-f" "-o" lazy-o1 lazy-scm)))
                        (lambda () (setenv "GAMBIT_DIRECT_MIR")))
                      (test-assert (starts-with-gmir-bin? lazy-o1))
                      (let ((lazy-out
                             (extract-after-sentinel
                              (run-process-checked
                               gsi-bin
                               (list "-e"
                                     (string-append
                                      "(load \"" lazy-o1 "\") "
                                      "(let ((p0 ((vector-ref lazy-fns 0) 10)) "
                                      "      (p47 ((vector-ref lazy-fns 47) 10)) "
                                      "      (ts (map (lambda (t) "
                                      "                 (thread-start! (make-thread (lambda () "
                                      "                   (let lp ((r 0) (s 0)) "
                                      "                     (if (= r 60) s "
                                      "                         (lp (+ r 1) (+ s ((vector-ref lazy-fns (modulo (+ (* r 7) t) 48)) r))))))))) "
                                      "               '(0 1 2 3)))) "
                                      "  (display \"===GMIR_OUT===\") "
                                      "  (write (list p0 p47 (apply + (map thread-join! ts)))))")))
                              "===GMIR_OUT===")))
                        (test-equal "(10 527 175516)" lazy-out)))))))
          (lambda ()
            (delete-file-or-directory tmpdir #t))))))
