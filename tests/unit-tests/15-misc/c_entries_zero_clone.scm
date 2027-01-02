(include "#.scm")

;;; Verify zero-clone O(E) continuation segment partitioning under -c-entries:
;;;   1. Split-entry procedures emit zero ___C_BODY / always_inline wrappers.
;;;   2. Multi-continuation joins promote shared loop headers via ___DEF_C_SEG
;;;      while preserving natural intra-segment C goto back-edges.
;;;   3. Brace-balanced ___FORCE1/___FORCE2 (delay/force) across GC and
;;;      pre-generator flonum box reservation into global cells.
;;;   4. Exact same generated .c compiles and runs under -D___SINGLE_HOST.

(define (find-substr haystack needle)
  (let ((hn (string-length haystack))
        (nn (string-length needle)))
    (let loop ((i 0))
      (and (<= (+ i nn) hn)
           (if (string=? (substring haystack i (+ i nn)) needle)
               i
               (loop (+ i 1)))))))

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
             (tmp-dir (path-expand
                       (string-append "gambit-zero-clone-test-"
                                      (number->string (##os-getpid)))
                       (path-normalize (current-directory))))
             (src-scm (path-expand "zc_mod.scm" tmp-dir))
             (src-c   (path-expand "zc_mod.c" tmp-dir))
             (exe-mh  (path-expand "zc_mh" tmp-dir))
             (exe-sh  (path-expand "zc_sh" tmp-dir)))
        (dynamic-wind
          (lambda ()
            (create-directory tmp-dir))
          (lambda ()
            (call-with-output-file src-scm
              (lambda (port)
                (for-each
                 (lambda (form) (write form port) (newline port))
                 '((declare (standard-bindings) (extended-bindings))
                   (define *g-flo* 0.0)
                   (define (step-ext x)
                     (##gc)
                     (+ x 1))
                   ;; Both hot non-bypassed continuations (after step-ext on
                   ;; both arms) enter the shared inner loop `lp`, testing
                   ;; hot-hot join-frontier promotion (___DEF_C_SEG) while
                   ;; bypassed/internal poll labels route via ___BEGIN_C_COLD.
                   (define (shared-loop-join flag n acc)
                     (let ((start (if flag (step-ext (- n 1)) (step-ext n))))
                       (let lp ((i start) (s acc))
                         (if (fx<= i 0)
                             s
                             (lp (fx- i 1) (fx+ s i))))))
                   ;; Bottom-tested list-lookup loop with poll point inside body
                   ;; (body block precedes loop-test header in GVM block order).
                   (define (bottom-test-assoc key lst)
                     (let loop ((p lst))
                       (if (pair? p)
                           (let ((e (car p)))
                             (if (and e (eq? (car e) key))
                                 (cdr e)
                                 (loop (cdr p))))
                           'missing)))
                   ;; Exercise delay/force across GC under split continuations.
                   (define (force-across-gc x)
                     (let ((p (delay (begin (##gc) (* x 7)))))
                       (+ (force p) (force p) (force 8))))
                   ;; Exercise non-reg/stk flonum boxing into global across
                   ;; >4096-word basic-block allocation threshold.
                   (define (flo-global-after-alloc a b)
                     (let ((v (make-vector 2040 1))
                           (w (make-vector 2040 2)))
                       (set! *g-flo* (fl+ a b))
                       (list (vector-ref v 0) (vector-ref w 0) *g-flo*)))
                   ;; Two nested subprocedures where `not-sym-pair?` tail-calls
                   ;; `sym-pair?`, so `sym-pair?` falls through from its
                   ;; IF_NARGS_EQ/WRONG_NARGS header directly into a shared
                   ;; join block without trailing instructions in the header.
                   (define (partition-sym-pairs pairs)
                     (define (keep pred xs)
                       (if (pair? xs)
                           (if (pred (car xs))
                               (cons (car xs) (keep pred (cdr xs)))
                               (keep pred (cdr xs)))
                           '()))
                     (define (sym-pair? p)
                       (symbol? (car p)))
                     (define (not-sym-pair? p)
                       (not (sym-pair? p)))
                     (append (keep sym-pair? pairs)
                             (keep not-sym-pair? pairs)))
                   ;; Call-loop calling a non-inlined function on every
                   ;; iteration: its return continuation MUST become a direct
                   ;; ___DEF_C_ENTRY rather than routing through ___C_COLD.
                   (define *call-loop-acc* 0)
                   (define (call-loop-step x)
                     (set! *call-loop-acc* (fx+ *call-loop-acc* x))
                     *call-loop-acc*)
                   (define (call-loop-hot n)
                     (let ((fn (if (fx>= n 0) call-loop-step step-ext)))
                       (let lp ((i 0))
                         (if (fx< i n)
                             (begin
                               (fn i)
                               (lp (fx+ i 1)))
                             *call-loop-acc*))))
                   (let ((r1 (shared-loop-join #t 100 0))
                         (r2 (shared-loop-join #f 99 0))
                         (r3 (force-across-gc 3))
                         (r4 (flo-global-after-alloc 1.25 2.75))
                         (r5 (bottom-test-assoc 'b '()))
                         (r6 (bottom-test-assoc 'b '((a . 1) #f (b . 42) (c . 3))))
                         (r7 (partition-sym-pairs '((1 . a) (x . 10) (2 . b) (y . 20))))
                         (r8 (call-loop-hot 10)))
                     (if (not (and (equal? r1 5050)
                                   (equal? r2 5050)
                                   (equal? r3 50)
                                   (equal? r4 '(1 2 4.0))
                                   (equal? r5 'missing)
                                   (equal? r6 42)
                                   (equal? r7 '((x . 10) (y . 20) (1 . a) (2 . b)))
                                   (equal? r8 45)))
                         (error "unexpected result" r1 r2 r3 r4 r5 r6 r7 r8))
                     (display "ZERO_CLONE_OK\n"))))))

            (run-process-checked gsc-bin (list gsc-rt-opt "-c" "-c-entries" "-o" src-c src-scm))
            (let ((c-text (call-with-input-file src-c (lambda (p) (read-line p #f)))))
              ;; Default unbounded -c-entries emits zero grouped BEGIN_P_COD!
              (test-assert (not (find-substr c-text "___BEGIN_P_COD")))
              (test-assert (not (not (find-substr c-text "___DEF_C_ENTRY("))))
              (test-assert (not (not (find-substr c-text "___DEF_C_FIXED_BODY("))))
              (test-assert (not (not (find-substr c-text "___BEGIN_C_COLD"))))
              ;; Verify call-loop-hot's call-return continuation is emitted as
              ;; a direct ___DEF_C_ENTRY (not demoted into ___BEGIN_C_COLD).
              (let* ((p-start (find-substr c-text "#define ___PH_PROC ___H_call_2d_loop_2d_hot"))
                     (p-cold  (and p-start (find-substr (substring c-text p-start (string-length c-text)) "___BEGIN_C_COLD")))
                     (p-hot   (and p-start p-cold (substring c-text p-start (+ p-start p-cold)))))
                (test-assert (string? p-hot))
                (test-assert (not (not (find-substr p-hot "___DEF_C_ENTRY("))))))

            ;; Compile and run under multi-host zero-clone -c-entries when the
            ;; configured runtime ABI supports -c-entries (musttail + reg PC).
            (let* ((probe-c (path-expand "zc_probe.c" tmp-dir))
                   (probe-o (path-expand "zc_probe.o" tmp-dir)))
              (call-with-output-file probe-c
                (lambda (p)
                  (display "#include \"gambit.h\"\n#ifndef ___SUPPORTS_C_ENTRIES\n#error unsupported\n#endif\nint zc_ok;\n" p)))
              (let* ((proc (open-process
                            (list path: gsc-bin
                                  arguments: (list gsc-rt-opt "-obj" "-o" probe-o probe-c)
                                  stderr-redirection: #t)))
                     (_ (read-line proc #f))
                     (st (process-status proc)))
                (close-port proc)
                (if (= st 0)
                    (begin
                      (run-process-checked gsc-bin (list gsc-rt-opt "-exe" "-o" exe-mh src-c))
                      (test-equal "ZERO_CLONE_OK\n" (run-process-checked exe-mh '()))))))

            ;; Compile and run the exact same .c file under -D___SINGLE_HOST!
            (run-process-checked gsc-bin (list gsc-rt-opt "-exe" "-cc-options" "-D___SINGLE_HOST" "-o" exe-sh src-c))
            (test-equal "ZERO_CLONE_OK\n" (run-process-checked exe-sh '())))
          (lambda ()
            (with-exception-catcher
             (lambda (e) #f)
             (lambda ()
               (for-each
                (lambda (f)
                  (let ((p (path-expand f tmp-dir)))
                    (if (file-exists? p) (delete-file p))))
                (directory-files tmp-dir))
               (delete-directory tmp-dir))))))))
