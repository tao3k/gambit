(include "#.scm")

;;; Verify portable packed subtyped-object encoding (___BEGIN_SUB_PACKED /
;;; .bss ___subtbl + ___subtbl_pool + .rodata ___U32 stream) across:
;;;   - vectors (empty, 2-element, length >= 15), structures (define-type),
;;;     boxes, strings (empty, short, length >= 15, non-BMP Unicode),
;;;     ratnums, cpxnums, and interleaved unpacked literals (u8vector,
;;;     flonum, bignum, 64-bit bigfixnum boundaries)
;;;   - dynamic (.o1) load, static (-exe) link, and small (<16) fallback.

(define (find-gsc-binary)
  (let* ((inst-gsc (path-expand "~~bin/gsc"))
         (tree-gsc (path-expand "../gsc/gsc")))
    (cond ((file-exists? tree-gsc) tree-gsc)
          ((file-exists? inst-gsc) inst-gsc)
          (else #f))))

(define (string-index-substring content needle)
  (let ((n (if (string? content) (string-length content) 0))
        (m (string-length needle)))
    (let loop ((i 0))
      (and (<= (+ i m) n)
           (if (let check ((j 0))
                 (or (= j m)
                     (and (char=? (string-ref content (+ i j))
                                  (string-ref needle j))
                          (check (+ j 1)))))
               i
               (loop (+ i 1)))))))

(define (file-contains-substring? path needle)
  (and (string-index-substring
        (call-with-input-file path (lambda (p) (read-line p #f)))
        needle)
       #t))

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

(define (extract-after-sentinel text sentinel)
  (let ((pos (string-index-substring text sentinel)))
    (if pos
        (let* ((start (+ pos (string-length sentinel)))
               (rest (substring text start (string-length text)))
               (nl (string-index-substring rest "\n")))
          (if nl (substring rest 0 nl) rest))
        text)))

(let ((gsc-bin (find-gsc-binary)))
  (if gsc-bin
      (let* ((root-dir (path-normalize ".."))
             (gsc-rt-opt (string-append
                          "-:~~bin=" (path-expand "bin" root-dir)
                          ",~~lib=" (path-expand "lib" root-dir)
                          ",~~include=" (path-expand "include" root-dir)))
             (tmp-base (or (getenv "TMPDIR" #f) "/tmp"))
             (tmp-dir (path-expand
                       (string-append "gambit-packed-subtbl-"
                                      (number->string (##os-getpid)))
                       tmp-base))
             (packed-scm (path-expand "packed_sub.scm" tmp-dir))
             (packed-c   (path-expand "packed_sub.c" tmp-dir))
             (packed-o1  (path-expand "packed_sub.o1" tmp-dir))
             (packed-exe (path-expand "packed_sub_exe" tmp-dir))
             (small-scm  (path-expand "small_sub.scm" tmp-dir))
             (small-c    (path-expand "small_sub.c" tmp-dir)))
        (if (file-exists? tmp-dir)
            (delete-file-or-directory tmp-dir #t))
        (create-directory tmp-dir)
        (dynamic-wind
          (lambda () #f)
          (lambda ()
            ;; Packed module (>= 16 packable subtyped objects + interleaved
            ;; unpacked u8vector, flonum, bignum, and bigfixnum boundaries).
            (call-with-output-file packed-scm
              (lambda (p)
                (display "(define-type packed-pt x y)\n" p)
                (display "(define (packed-sub-data)\n" p)
                (display "  (list\n" p)
                (display "    '#() '#(1 2) '#(3 4) '#(5 6) '#(7 8)\n" p)
                (display "    '#u8(10 20 30 40 50)\n" p)
                (display "    '#(\"\" \"short\" \"0123456789abcdef_long_string_len_35\" \"\x3b1;\x3b2;\x3b3;-\x3bb;-\x1f680;\")\n" p)
                (display "    3.141592653589793\n" p)
                (display "    '#(a b c d e f g h i j k l m n o p q r)\n" p)
                (display "    1234567890123456789012345678901234567890\n" p)
                (display "    '#(3/7 -11/13 1+2i -3.5+4.25i)\n" p)
                (display "    (quote #&42)\n" p)
                (display "    '#(-2305843009213693952 2305843009213693951)\n" p)
                (display "    '#(k0 k1) '#(k2 k3) '#(k4 k5) '#(k6 k7)\n" p)
                (display "    '#(k8 k9) '#(k10 k11) '#(k12 k13) '#(k14 k15)\n" p)
                (display "    '#(k16 k17) '#(k18 k19) '#(k20 k21) '#(k22 k23)\n" p)
                (display "    (list \"s1\" \"s2\" \"s3\" \"s4\" \"s5\" \"s6\")))\n" p)
                (display "(define (packed-sub-check)\n" p)
                (display "  (let ((d (packed-sub-data))\n" p)
                (display "        (pt (make-packed-pt 7 9)))\n" p)
                (display "    (list\n" p)
                (display "      (equal? (list-ref d 0) '#())\n" p)
                (display "      (equal? (list-ref d 1) '#(1 2))\n" p)
                (display "      (equal? (list-ref d 5) '#u8(10 20 30 40 50))\n" p)
                (display "      (equal? (list-ref d 6) '#(\"\" \"short\" \"0123456789abcdef_long_string_len_35\" \"\x3b1;\x3b2;\x3b3;-\x3bb;-\x1f680;\"))\n" p)
                (display "      (= (list-ref d 7) 3.141592653589793)\n" p)
                (display "      (and (= (vector-length (list-ref d 8)) 18) (eq? (vector-ref (list-ref d 8) 17) 'r))\n" p)
                (display "      (= (list-ref d 9) 1234567890123456789012345678901234567890)\n" p)
                (display "      (equal? (list-ref d 10) '#(3/7 -11/13 1+2i -3.5+4.25i))\n" p)
                (display "      (and (box? (list-ref d 11)) (= (unbox (list-ref d 11)) 42))\n" p)
                (display "      (equal? (list-ref d 12) '#(-2305843009213693952 2305843009213693951))\n" p)
                (display "      (equal? (list-ref d 25) '(\"s1\" \"s2\" \"s3\" \"s4\" \"s5\" \"s6\"))\n" p)
                (display "      (and (packed-pt? pt) (= (packed-pt-x pt) 7) (= (packed-pt-y pt) 9)))))\n" p)
                (display "(define (packed-sub-main)\n" p)
                (display "  (display \"===PACKED_SUB===\")\n" p)
                (display "  (write (packed-sub-check)))\n" p)))

            ;; Small module (< 16 subtyped objects) stays on classic ___BEGIN_SUB.
            (call-with-output-file small-scm
              (lambda (p)
                (display "(define (small-sub) '#(\"a\" \"b\" #(1 2)))\n" p)))

            ;; 1. Verify C output structure.
            (run-process-checked
             gsc-bin (list gsc-rt-opt "-f" "-c" "-o" packed-c packed-scm))
            (test-assert (file-contains-substring? packed-c "#define ___SUB_PACKED 1"))
            (test-assert (file-contains-substring? packed-c "___BEGIN_SUB_PACKED"))
            (test-assert (file-contains-substring? packed-c "___BEGIN_SUB_UNPACKED"))
            (test-assert (not (file-contains-substring? packed-c "___DEF_SUB_VEC(")))
            (test-assert (not (file-contains-substring? packed-c "___DEF_SUB_STR(")))

            (run-process-checked
             gsc-bin (list gsc-rt-opt "-f" "-c" "-o" small-c small-scm))
            (test-assert (file-contains-substring? small-c "___BEGIN_SUB"))
            (test-assert (not (file-contains-substring? small-c "___BEGIN_SUB_PACKED")))

            ;; 2. Verify dynamic .o1 compile + load + execution (bypass Direct-MIR).
            (let ((saved-mir (getenv "GAMBIT_DIRECT_MIR" #f)))
              (dynamic-wind
                (lambda () (setenv "GAMBIT_DIRECT_MIR"))
                (lambda ()
                  (run-process-checked
                   gsc-bin (list gsc-rt-opt "-f" "-o" packed-o1 packed-scm)))
                (lambda ()
                  (if saved-mir (setenv "GAMBIT_DIRECT_MIR" saved-mir)))))
            (load packed-o1)
            (test-equal '(#t #t #t #t #t #t #t #t #t #t #t #t)
                        ((eval 'packed-sub-check)))

            ;; 3. Verify static -exe link + execution.
            (let ((exe-scm (path-expand "packed_sub_exe.scm" tmp-dir)))
              (call-with-output-file exe-scm
                (lambda (p)
                  (display (call-with-input-file packed-scm (lambda (in) (read-line in #f))) p)
                  (display "(packed-sub-main)\n" p)))
              (run-process-checked
               gsc-bin (list gsc-rt-opt "-f" "-exe" "-o" packed-exe exe-scm))
              (let ((out (extract-after-sentinel
                          (run-process-checked packed-exe '())
                          "===PACKED_SUB===")))
                (test-equal "(#t #t #t #t #t #t #t #t #t #t #t #t)" out))))
          (lambda ()
            (delete-file-or-directory tmp-dir #t))))))
