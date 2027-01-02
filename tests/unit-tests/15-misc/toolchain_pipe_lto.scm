(include "#.scm")

;;; Verify toolchain -pipe and LTO / ThinLTO compilation & linking support:
;;;   1. Configured gambuild-C compiles multi-module executables cleanly.
;;;   2. Ad-hoc per-invocation -cc-options/-ld-options LTO (-flto=thin or
;;;      -flto) bypasses non-LTO PCH and relocatable ld -r shard collapsing
;;;      cleanly so bitcode objects link and execute identically.

(define (run-process-status prog args)
  (let* ((p (open-process
             (list path: prog
                   arguments: args
                   stderr-redirection: #t)))
         (out (read-line p #f))
         (st (process-status p)))
    (close-port p)
    (cons st (or out ""))))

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
                       (string-append "gambit-pipe-lto-test-"
                                      (number->string (##os-getpid)))
                       (path-normalize (current-directory))))
             (m1-scm (path-expand "lto_m1.scm" tmp-dir))
             (m2-scm (path-expand "lto_m2.scm" tmp-dir))
             (m1-c   (path-expand "lto_m1.c" tmp-dir))
             (m2-c   (path-expand "lto_m2.c" tmp-dir))
             (m1-o   (path-expand "lto_m1.o" tmp-dir))
             (m2-o   (path-expand "lto_m2.o" tmp-dir))
             (lnk-c  (path-expand "lto_m2_.c" tmp-dir))
             (lnk-o  (path-expand "lto_m2_.o" tmp-dir))
             (exe    (path-expand "lto_app" tmp-dir)))
        (dynamic-wind
          (lambda ()
            (create-directory tmp-dir))
          (lambda ()
            (call-with-output-file m1-scm
              (lambda (p)
                (for-each
                 (lambda (f) (write f p) (newline p))
                 '((declare (standard-bindings) (extended-bindings))
                   (define (lto-step-a x) (fx+ (fx* x 3) 1))
                   (define (lto-step-b x) (fx- x 2))
                   (define (lto-chain n acc)
                     (if (fx<= n 0)
                         acc
                         (lto-chain (fx- n 1)
                                    (lto-step-b (lto-step-a acc)))))))))
            (call-with-output-file m2-scm
              (lambda (p)
                (for-each
                 (lambda (f) (write f p) (newline p))
                 '((declare (standard-bindings) (extended-bindings))
                   (display (lto-chain 6 2))
                   (newline)))))

            ;; Emit C with small shard weight to confirm -flto cleanly bypasses ld -r sharding.
            (let ((r1 (run-process-status gsc-bin (list gsc-rt-opt "-c" "-host-shard-weight" "32" "-o" m1-c m1-scm)))
                  (r2 (run-process-status gsc-bin (list gsc-rt-opt "-c" "-o" m2-c m2-scm)))
                  (rl (run-process-status gsc-bin (list gsc-rt-opt "-link" "-o" lnk-c m1-c m2-c))))
              (test-eqv 0 (car r1))
              (test-eqv 0 (car r2))
              (test-eqv 0 (car rl)))

            ;; Probe -flto=thin first, then -flto, falling back to default flags if toolchain lacks LTO.
            (let try-lto ((cands '("-flto=thin" "-flto" "")))
              (if (pair? cands)
                  (let* ((fl (car cands))
                         (cc-args (if (string=? fl "")
                                      '()
                                      (list "-cc-options" fl)))
                         (ld-args (if (string=? fl "")
                                      '()
                                      (list "-cc-options" fl "-ld-options" fl)))
                         (o1 (run-process-status gsc-bin (append (list gsc-rt-opt "-obj" "-o" m1-o) cc-args (list m1-c))))
                         (o2 (run-process-status gsc-bin (append (list gsc-rt-opt "-obj" "-o" m2-o) cc-args (list m2-c))))
                         (ol (run-process-status gsc-bin (append (list gsc-rt-opt "-obj" "-o" lnk-o) cc-args (list lnk-c)))))
                    (if (and (= (car o1) 0) (= (car o2) 0) (= (car ol) 0))
                        (let ((ex (run-process-status gsc-bin (append (list gsc-rt-opt "-exe" "-o" exe) ld-args (list m1-o m2-o lnk-o)))))
                          (if (= (car ex) 0)
                              (let ((run (run-process-status exe '())))
                                (test-eqv 0 (car run))
                                (test-equal "1094\n" (cdr run)))
                              (if (string=? fl "")
                                  (error "link failed" (cdr ex))
                                  (try-lto (cdr cands)))))
                        (if (string=? fl "")
                            (error "compile failed" (cdr o1) (cdr o2))
                            (try-lto (cdr cands)))))))

            ;; Verify direct compiler exec fast path for default unsharded obj & dyn
            ;; (.o1) builds and clean fallback under -verbose / -g.
            (let ((d-o1 (path-expand "lto_m1_fast.o1" tmp-dir))
                  (d-o  (path-expand "lto_m1_fast.o" tmp-dir))
                  (d-g  (path-expand "lto_m1_fast_g.o1" tmp-dir)))
              (let ((r-o (run-process-status gsc-bin (list gsc-rt-opt "-f" "-no-host-shards" "-obj" "-o" d-o m1-scm)))
                    (r-d (run-process-status gsc-bin (list gsc-rt-opt "-f" "-no-host-shards" "-o" d-o1 m1-scm)))
                    (r-g (run-process-status gsc-bin (list gsc-rt-opt "-f" "-no-host-shards" "-cc-options" "-g" "-o" d-g m1-scm))))
                (test-eqv 0 (car r-o))
                (test-eqv 0 (car r-d))
                (test-eqv 0 (car r-g))
                (test-assert (file-exists? d-o))
                (test-assert (file-exists? d-o1))
                (test-assert (file-exists? d-g))
                (load d-o1)
                (test-eqv 1094 (eval '(lto-chain 6 2)))))

            ;; Verify libc feature-test macros (both -D_GNU_SOURCE and split -D _GNU_SOURCE)
            ;; bypass Two-Stage PCH so system headers observe them before <features.h>.
            (let ((substr? (lambda (hay needle)
                             (let ((hlen (string-length hay))
                                   (nlen (string-length needle)))
                               (let lp ((i 0))
                                 (cond ((> (+ i nlen) hlen) #f)
                                       ((string=? (substring hay i (+ i nlen)) needle) #t)
                                       (else (lp (+ i 1)))))))))
              (let ((ftm-scm (path-expand "pch_ftm.scm" tmp-dir))
                    (ftm-o1a (path-expand "pch_ftm_a.o1" tmp-dir))
                    (ftm-o1b (path-expand "pch_ftm_b.o1" tmp-dir)))
                (call-with-output-file ftm-scm
                  (lambda (p)
                    (for-each
                     (lambda (f) (write f p) (newline p))
                     '((c-declare "
#ifndef _GNU_SOURCE
#error \"_GNU_SOURCE was not active before header inclusion\"
#endif
#if defined(__linux__) && defined(__GLIBC__)
#include <sys/socket.h>
static void *pch_ftm_accept4_ref(void) { return (void *)&accept4; }
#else
static void *pch_ftm_accept4_ref(void) { return (void *)0; }
#endif
")
                       (define pch-ftm-probe
                         (c-lambda () int "___return(pch_ftm_accept4_ref() != 0 ? 1 : 0);"))))))
                (let ((ra (run-process-status gsc-bin (list gsc-rt-opt "-f" "-verbose" "-cc-options" "-D_GNU_SOURCE" "-o" ftm-o1a ftm-scm)))
                      (rb (run-process-status gsc-bin (list gsc-rt-opt "-f" "-verbose" "-cc-options" "-D _GNU_SOURCE" "-o" ftm-o1b ftm-scm))))
                  (test-eqv 0 (car ra))
                  (test-eqv 0 (car rb))
                  (test-assert (not (substr? (cdr ra) "-include-pch")))
                  (test-assert (not (substr? (cdr ra) "gambit-dyn-pch.h")))
                  (test-assert (not (substr? (cdr rb) "-include-pch")))
                  (test-assert (not (substr? (cdr rb) "gambit-dyn-pch.h")))
                  (test-assert (file-exists? ftm-o1a))
                  (test-assert (file-exists? ftm-o1b))))

              ;; Verify FLAGS_DYN does not carry executable-only -rdynamic (which
              ;; triggers Clang -Wunused-command-line-argument on shared modules).
              (let* ((gambuild (path-expand "bin/gambuild-C" root-dir))
                     (fdyn (and (file-exists? gambuild)
                                (run-process-status gambuild '("FLAGS_DYN")))))
                (when (and fdyn (= 0 (car fdyn)))
                  (test-assert (not (substr? (cdr fdyn) "-rdynamic")))))))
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
