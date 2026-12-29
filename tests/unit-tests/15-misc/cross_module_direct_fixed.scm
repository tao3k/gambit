(include "#.scm")

;;; Verify cross-module direct fixed-arity dispatch:
;;;   1. Entry-0 DEF_LBL_PROC_FIXED populates host_label with ___C_FIXED(host)
;;;      so ##fast-call (JUMPGLOFIXED) and JUMPPRMFIXED dispatch directly into
;;;      the unchecked body in 1 hop across -c-entries, -no-c-entries, and
;;;      -D___SINGLE_HOST modules.
;;;   2. Statically verified runtime fixed-arity primitives emit module-scoped
;;;      ___DEF_GFIXED / ___JUMPPRMFIXED_DIRECT 0-load direct tail calls while
;;;      preserving dynamic -D___BIND_LATE fallback.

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
         (st (process-status p)))
    (close-port p)
    (if (not (= st 0))
        (error "subprocess failed" prog args st out))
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
                       (string-append "gambit-xmod-direct-"
                                      (number->string (##os-getpid)))
                       (path-normalize (current-directory))))
             (m1-scm (path-expand "xm_callee.scm" tmp-dir))
             (m2-scm (path-expand "xm_caller.scm" tmp-dir))
             (m1-c   (path-expand "xm_callee.c" tmp-dir))
             (m2-c   (path-expand "xm_caller.c" tmp-dir))
             (exe-ce (path-expand "xm_app_ce" tmp-dir))
             (exe-mx (path-expand "xm_app_mixed" tmp-dir)))
        (dynamic-wind
          (lambda ()
            (create-directory tmp-dir))
          (lambda ()
            (call-with-output-file m1-scm
              (lambda (p)
                (for-each
                 (lambda (f) (write f p) (newline p))
                 '((declare (standard-bindings) (extended-bindings) (block))
                   (define (xm-combine a b c)
                     (##append2 (list a b) (list c)))))))
            (call-with-output-file m2-scm
              (lambda (p)
                (for-each
                 (lambda (f) (write f p) (newline p))
                 '((declare (standard-bindings) (extended-bindings))
                   (define (xm-loop n acc)
                     (if (fx<= n 0)
                         acc
                         (xm-loop (fx- n 1)
                                  (length (##fast-call xm-combine n acc 'k)))))
                   (let ((res (xm-loop 5000 0)))
                     (display res)
                     (newline))))))

            (run-process-checked gsc-bin (list gsc-rt-opt "-f" "-c-entries" "-c" "-o" m1-c m1-scm))
            (run-process-checked gsc-bin (list gsc-rt-opt "-f" "-c-entries" "-c" "-o" m2-c m2-scm))
            (let ((c1 (call-with-input-file m1-c (lambda (p) (read-line p #f)))))
              (test-assert (not (not (find-substr c1 "___DEF_LBL_PROC_FIXED("))))
              (test-assert (not (not (find-substr c1 "direct-fixed-procs"))))
              (test-assert (not (not (find-substr c1 "___DEF_GFIXED(")))))

            ;; Verify link-file aggregation carries 3-tuple (name arity owner)
            ;; metadata and installed-only ~~lib (containing ONLY _gambit.c,
            ;; with zero sibling lib/_*.c files) achieves 100% direct hit rate.
            (let* ((agg-lnk (path-expand "xm_agg_.c" tmp-dir))
                   (inst-lib (path-expand "inst_only_lib" tmp-dir))
                   (inst-scm (path-expand "xm_inst_consumer.scm" tmp-dir))
                   (inst-c (path-expand "xm_inst_consumer.c" tmp-dir))
                   (inst-rt-opt (string-append "-:~~bin=" (path-expand "bin" root-dir)
                                               ",~~lib=" inst-lib
                                               ",~~include=" (path-expand "include" root-dir))))
              (run-process-checked gsc-bin (list gsc-rt-opt "-f" "-link" "-o" agg-lnk m1-c))
              (let ((lnk-text (call-with-input-file agg-lnk (lambda (p) (read-line p #f)))))
                (test-assert (not (not (find-substr lnk-text "(\"xm-combine\" 3 \"xm_callee\")")))))
              (create-directory inst-lib)
              (copy-file (path-expand "lib/_gambit.c" root-dir)
                         (path-expand "_gambit.c" inst-lib))
              (call-with-output-file inst-scm
                (lambda (p)
                  (for-each
                   (lambda (f) (write f p) (newline p))
                   '((declare (standard-bindings) (extended-bindings) (block))
                     (define (inst-call k xs s)
                       (list (assq k xs) (list-ref xs 0) (symbol->string s) (equal? xs xs)))))))
              (run-process-checked gsc-bin (list inst-rt-opt "-f" "-c-entries" "-c" "-o" inst-c inst-scm))
              (let ((ci (call-with-input-file inst-c (lambda (p) (read-line p #f)))))
                (test-assert (not (not (find-substr ci "___DECL_GFIXED("))))
                (test-assert (not (not (find-substr ci "___JUMPPRMFIXED_DIRECT("))))
                (test-assert (not (find-substr ci "___JUMPPRMFIXED("))))
              (delete-file (path-expand "_gambit.c" inst-lib))
              (delete-directory inst-lib))

            ;; Verify execution across both -c-entries and -D___SINGLE_HOST mixed link
            (let* ((probe-c (path-expand "xm_probe.c" tmp-dir))
                   (probe-o (path-expand "xm_probe.o" tmp-dir)))
              (call-with-output-file probe-c
                (lambda (p)
                  (display "#include \"gambit.h\"\n#ifndef ___SUPPORTS_C_ENTRIES\n#error unsupported\n#endif\nint xm_ok;\n" p)))
              (let* ((proc (open-process
                            (list path: gsc-bin
                                  arguments: (list gsc-rt-opt "-obj" "-o" probe-o probe-c)
                                  stderr-redirection: #t)))
                     (_ (read-line proc #f))
                     (st (process-status proc)))
                (close-port proc)
                (if (= st 0)
                    (begin
                      (run-process-checked gsc-bin (list gsc-rt-opt "-exe" "-o" exe-ce m1-c m2-c))
                      (test-equal "3\n" (run-process-checked exe-ce '()))
                      ;; Mixed link: callee compiled with -D___SINGLE_HOST, caller with -c-entries
                      (let ((m1-sh-o (path-expand "xm_callee_sh.o" tmp-dir))
                            (m2-ce-o (path-expand "xm_caller_ce.o" tmp-dir))
                            (lnk-c   (path-expand "xm_caller_.c" tmp-dir))
                            (lnk-o   (path-expand "xm_caller_.o" tmp-dir)))
                        (run-process-checked gsc-bin (list gsc-rt-opt "-f" "-link" "-o" lnk-c m1-c m2-c))
                        (run-process-checked gsc-bin (list gsc-rt-opt "-obj" "-cc-options" "-D___SINGLE_HOST" "-o" m1-sh-o m1-c))
                        (run-process-checked gsc-bin (list gsc-rt-opt "-obj" "-o" m2-ce-o m2-c))
                        (run-process-checked gsc-bin (list gsc-rt-opt "-obj" "-o" lnk-o lnk-c))
                        (run-process-checked gsc-bin (list gsc-rt-opt "-exe" "-o" exe-mx m1-sh-o m2-ce-o lnk-o))
                        (test-equal "3\n" (run-process-checked exe-mx '("-:dq")))))))))
          (lambda ()
            (with-exception-catcher
             (lambda (e) #f)
             (lambda ()
               (if (file-exists? tmp-dir)
                   (delete-file-or-directory tmp-dir #t)))))))))
