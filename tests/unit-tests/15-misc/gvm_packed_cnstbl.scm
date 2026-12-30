(include "#.scm")

;;; Verify portable packed pair-table encoding (___BEGIN_CNS_PACKED / .bss
;;; ___cnstbl + .rodata ___U32 varint stream) across every reference tag:
;;;   - cons chains (next-cell shorthand) and non-sequential pair graphs
;;;   - interned symbols, keywords, subtyped constants (strings, vectors,
;;;     u8vectors, flonums, ratnums, cpxnums, bignums, uninterned symbols)
;;;   - fixnums (0, +/-1, 30-bit boundaries) and 64-bit bigfixnum boundaries
;;;   - ASCII and non-BMP Unicode characters
;;;   - special immediates (#f, #t, (), #!void, #!eof, #!optional, #!key, #!rest)
;;;   - dynamic (.o1) load, static (-exe) link, and small (<16 pairs) fallback.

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
        (substring text (+ pos (string-length sentinel)) (string-length text))
        (error "missing sentinel" sentinel text))))

(let ((gsc-bin (find-gsc-binary)))
  (if gsc-bin
      (let* ((root-dir (path-normalize
                        (path-expand ".." (path-directory gsc-bin))))
             (gsc-rt-opt (string-append "-:~~bin=" (path-expand "bin" root-dir)
                                        ",~~lib=" (path-expand "lib" root-dir)
                                        ",~~include=" (path-expand "include" root-dir)))
             (tmp-dir (create-temporary-directory
                       (path-expand "gambit_packed_cns_"
                                    (or (getenv "TMPDIR" #f) "/tmp"))))
             (packed-scm (path-expand "packed_mod.scm" tmp-dir))
             (packed-c   (path-expand "packed_mod.c" tmp-dir))
             (packed-o1  (path-expand "packed_mod.o1" tmp-dir))
             (packed-exe (path-expand "packed_mod.exe" tmp-dir))
             (small-scm  (path-expand "small_mod.scm" tmp-dir))
             (small-c    (path-expand "small_mod.c" tmp-dir)))
        (dynamic-wind
          (lambda () #f)
          (lambda ()
            ;; Rich literal payload exercising every cns_packed tag and special.
            (call-with-output-file packed-scm
              (lambda (p)
                (display "(define (packed-cns-payload)\n" p)
                (display "  (list\n" p)
                (display "    '(alpha beta gamma delta epsilon zeta eta theta)\n" p)
                (display "    '(k1: k2: k3: sym-a sym-b sym-c)\n" p)
                (display "    '(#f #t () #!void #!eof #!optional #!key #!rest)\n" p)
                (display "    '(0 1 -1 7 -8 15 -16 127 -128 2047 -2048 536870911 -536870912)\n" p)
                (display "    '(1073741824 -1073741825 2305843009213693951 -2305843009213693952)\n" p)
                (display "    '(123456789012345678901234567890 -98765432109876543210987654321)\n" p)
                (display "    '(3.5 -0.25 1/3 2+3i)\n" p)
                (display "    '(#\\nul #\\A #\\space #\\x03bb #\\x1f680)\n" p)
                (display "    '(\"hello\" #(1 2 3) #u8(10 20 30) ((nested . dot) . (tail-a tail-b)))\n" p)
                (display "    '((c0 . c1) (c2 . c3) (c4 . c5) (c6 . c7) (c8 . c9))))\n" p)
                (display "(define (packed-cns-check)\n" p)
                (display "  (let ((x (packed-cns-payload)))\n" p)
                (display "    (list\n" p)
                (display "      (equal? (list-ref x 0) '(alpha beta gamma delta epsilon zeta eta theta))\n" p)
                (display "      (equal? (list-ref x 1) '(k1: k2: k3: sym-a sym-b sym-c))\n" p)
                (display "      (equal? (map eq? (list-ref x 2) (list #f #t '() (void) #!eof #!optional #!key #!rest))\n" p)
                (display "              '(#t #t #t #t #t #t #t #t))\n" p)
                (display "      (equal? (list-ref x 3) '(0 1 -1 7 -8 15 -16 127 -128 2047 -2048 536870911 -536870912))\n" p)
                (display "      (equal? (list-ref x 4) (list (expt 2 30) (- -1 (expt 2 30)) (- (expt 2 61) 1) (- (expt 2 61))))\n" p)
                (display "      (equal? (list-ref x 5) '(123456789012345678901234567890 -98765432109876543210987654321))\n" p)
                (display "      (equal? (list-ref x 6) '(3.5 -0.25 1/3 2+3i))\n" p)
                (display "      (equal? (map char->integer (list-ref x 7)) '(0 65 32 955 128640))\n" p)
                (display "      (equal? (list-ref x 8) '(\"hello\" #(1 2 3) #u8(10 20 30) ((nested . dot) . (tail-a tail-b))))\n" p)
                (display "      (equal? (list-ref x 9) '((c0 . c1) (c2 . c3) (c4 . c5) (c6 . c7) (c8 . c9))))))\n" p)
                (display "(define (packed-cns-main)\n" p)
                (display "  (display \"===PACKED_CNS===\")\n" p)
                (display "  (write (packed-cns-check)))\n" p)))

            ;; Small module (<16 cons pairs) stays on standard ___BEGIN_CNS.
            (call-with-output-file small-scm
              (lambda (p)
                (display "(define (small-pairs) '(a b c))\n" p)))

            ;; 1. Verify C output structure for both packed and small modules.
            (run-process-checked
             gsc-bin (list gsc-rt-opt "-f" "-debug-source" "-c" "-o" packed-c packed-scm))
            (test-assert (file-contains-substring? packed-c "#define ___CNS_PACKED 1"))
            (test-assert (file-contains-substring? packed-c "___BEGIN_CNS_PACKED"))
            (test-assert (not (file-contains-substring? packed-c "___DEF_CNS(")))

            (run-process-checked
             gsc-bin (list gsc-rt-opt "-f" "-c" "-o" small-c small-scm))
            (test-assert (file-contains-substring? small-c "___BEGIN_CNS"))
            (test-assert (not (file-contains-substring? small-c "___BEGIN_CNS_PACKED")))

            ;; 2. Verify dynamic .o1 compile + load + execution (bypass Direct-MIR).
            (let ((saved-mir (getenv "GAMBIT_DIRECT_MIR" #f)))
              (dynamic-wind
                (lambda () (setenv "GAMBIT_DIRECT_MIR"))
                (lambda ()
                  (run-process-checked
                   gsc-bin (list gsc-rt-opt "-f" "-debug-source" "-o" packed-o1 packed-scm)))
                (lambda ()
                  (if saved-mir (setenv "GAMBIT_DIRECT_MIR" saved-mir)))))
            (load packed-o1)
            (test-equal '(#t #t #t #t #t #t #t #t #t #t)
                        ((eval 'packed-cns-check)))

            ;; 3. Verify static -exe link + execution.
            (let ((exe-scm (path-expand "packed_exe.scm" tmp-dir)))
              (call-with-output-file exe-scm
                (lambda (p)
                  (display (call-with-input-file packed-scm (lambda (in) (read-line in #f))) p)
                  (display "(packed-cns-main)\n" p)))
              (run-process-checked
               gsc-bin (list gsc-rt-opt "-f" "-debug-source" "-exe" "-o" packed-exe exe-scm))
              (let ((out (extract-after-sentinel
                          (run-process-checked packed-exe '())
                          "===PACKED_CNS===")))
                (test-equal "(#t #t #t #t #t #t #t #t #t #t)" out))))
          (lambda ()
            (delete-file-or-directory tmp-dir #t))))))
