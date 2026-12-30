(include "#.scm")

;;; Verify GVM weight-balanced multi-host sharding and relocatable single-.o
;;; encapsulation:
;;;   1. Two distinct sharded modules defining identically named internal
;;;      procedures, symbols, keywords, pairs, and subtyped objects link into
;;;      one executable with zero duplicate-symbol collisions.
;;;   2. Procedures touching C FFI (c-lambda, c-define, ##c-code) are pinned to
;;;      Shard 0 alongside c-declare so mutable static C state and non-static C
;;;      globals inside c-declare remain coherent and single-definition.
;;;   3. Cross-shard mutual tail calls (100,001 hops), closures, keywords,
;;;      flonums, and GC allocations produce exact results across shards.
;;;   4. Single-TU compilation without -D___GAMBIT_SHARD and -D___SINGLE_HOST
;;;      override remain self-contained on the same generated C output.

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

(define (write-sharded-module-source path mod-tag base-val export-hop export-run)
  (call-with-output-file path
    (lambda (p)
      (display "(declare (block) (standard-bindings) (extended-bindings) (not inline))\n" p)
      (display "(c-declare \"static long shard_c_state = " p)
      (display base-val p)
      (display "; long shard_c_pub_" p)
      (display mod-tag p)
      (display " = " p)
      (display base-val p)
      (display ";\")\n" p)
      (display "(define c-bump! (c-lambda (long) long \"shard_c_state += ___arg1; ___result = shard_c_state;\"))\n" p)
      (display "(define (c-read-inline delta)\n" p)
      (display "  (##c-code \"___RESULT = ___FIX(shard_c_state + ___INT(___ARG1));\" delta))\n" p)
      ;; Identically named internal helper across both modules to test hidden->local symbol hygiene.
      (display "(define (shared-internal-name x #!key (k 'alpha))\n" p)
      (display "  (list x k '(1 2 3) #(10 20 30) 3.5))\n" p)
      ;; Emit 12 pure GVM procedures so -host-shard-weight 64 partitions into >= 3 shards.
      ;; Include ##gc-hash-table-set! / ##gc-hash-table-ref (which lower to ___EXT(...)
      ;; through ___local_gstate in dynamic .o1 modules) in a late pure procedure so that
      ;; non-zero shards exercise shared ___SHARD_DATA ___local_gstate.
      (let loop ((i 0))
        (if (< i 12)
            (begin
              (display "(define (pure-step-" p)
              (display i p)
              (display " n acc)\n" p)
              (display "  (let* ((v (shared-internal-name n k: 'beta))\n" p)
              (display "         (next (+ acc (car v) (vector-ref (list-ref v 3) 1))))\n" p)
              (display "    (if (<= n 0) next (" p)
              (if (= i 11)
                  (display "pure-step-0 (- n 1) next" p)
                  (begin
                    (display "pure-step-" p)
                    (display (+ i 1) p)
                    (display " (- n 1) next" p)))
              (display "))))\n" p)
              (loop (+ i 1)))))
      (display "(define (gcht-shard-ext-check k val)\n" p)
      (display "  (let ((t (make-table test: eq?)))\n" p)
      (display "    (table-set! t k val)\n" p)
      (display "    (let ((gcht (##unchecked-structure-ref t 5 #f #f)))\n" p)
      (display "      (##gc-hash-table-ref gcht k))))\n" p)
      ;; Mutual 100,001-hop tail loop spanning procedures in distinct shards.
      (display "(define (ping-a n acc) (if (fx= n 0) acc (pong-b (fx- n 1) (fx+ acc 1))))\n" p)
      (display "(define (pong-b n acc) (if (fx= n 0) acc (" p)
      (display export-hop p)
      (display " (fx- n 1) (fx+ acc 2))))\n" p)
      (display "(define (" p)
      (display export-hop p)
      (display " n acc) (if (fx= n 0) acc (ping-a (fx- n 1) (fx+ acc 3))))\n" p)
      (display "(define (" p)
      (display export-run p)
      (display ")\n" p)
      (display "  (let* ((s1 (c-bump! 5))\n" p)
      (display "         (s2 (c-read-inline 7))\n" p)
      (display "         (p  (pure-step-0 15 0))\n" p)
      (display "         (g  (gcht-shard-ext-check (cons 'k 1) (+ s1 s2)))\n" p)
      (display "         (t  (ping-a 100001 0)))\n" p)
      (display "    (list s1 s2 p t g)))\n" p))))

(let ((gsc-bin (find-gsc-binary)))
  (if (and gsc-bin
           (not (equal? (caddr (system-type)) 'mingw32))
           (not (equal? (caddr (system-type)) 'cygwin)))
      (let* ((root-dir (path-normalize ".."))
             (gsc-rt-opt (string-append "-:=" root-dir))
             (tmpdir (path-expand
                      (string-append "gambit_shard_ut_"
                                     (number->string
                                      (inexact->exact
                                       (floor (* (time->seconds (current-time)) 1000)))))
                      "/tmp")))
        (create-directory tmpdir)
        (let ((mod-a-scm (path-expand "mod_a.scm" tmpdir))
              (mod-b-scm (path-expand "mod_b.scm" tmpdir))
              (main-scm  (path-expand "main_ut.scm" tmpdir))
              (mod-a-c   (path-expand "mod_a.c" tmpdir))
              (mod-b-c   (path-expand "mod_b.c" tmpdir))
              (main-c    (path-expand "main_ut.c" tmpdir))
              (link-c    (path-expand "main_ut_.c" tmpdir))
              (mod-a-o   (path-expand "mod_a.o" tmpdir))
              (mod-b-o   (path-expand "mod_b.o" tmpdir))
              (main-o    (path-expand "main_ut.o" tmpdir))
              (link-o    (path-expand "main_ut_.o" tmpdir))
              (exe-path  (path-expand "shard_ut_exe" tmpdir))
              (single-o  (path-expand "mod_a_single.o" tmpdir)))
          (write-sharded-module-source mod-a-scm "a" 100 "hop-a" "run-mod-a")
          (write-sharded-module-source mod-b-scm "b" 200 "hop-b" "run-mod-b")
          (call-with-output-file main-scm
            (lambda (p)
              (display "(let ((ra (run-mod-a)) (rb (run-mod-b)))\n" p)
              (display "  (if (not (and (equal? ra '(105 112 440 200001 217))\n" p)
              (display "                (equal? rb '(205 212 440 200001 417))))\n" p)
              (display "      (error \"unexpected sharded execution result\" ra rb))\n" p)
              (display "  (println \"SHARD_UT_OK\"))\n" p)))

          ;; 1. Emit sharded C with explicit small shard weight budget (64 statements).
          (run-process-checked gsc-bin (list gsc-rt-opt "-f" "-c" "-host-shard-weight" "64" "-o" mod-a-c mod-a-scm))
          (run-process-checked gsc-bin (list gsc-rt-opt "-f" "-c" "-host-shard-weight" "64" "-o" mod-b-c mod-b-scm))
          (run-process-checked gsc-bin (list gsc-rt-opt "-f" "-c" "-o" main-c main-scm))

          (test-assert (file-contains-substring? mod-a-c "host-shards"))
          (test-assert (file-contains-substring? mod-a-c "GAMBIT_SHARD == 1"))
          (test-assert (file-contains-substring? mod-b-c "GAMBIT_SHARD == 1"))
          ;; Ensure ___GCHASHTABLEREF (___EXT via ___local_gstate) actually landed in a non-zero shard.
          (let* ((txt (call-with-input-file mod-a-c (lambda (p) (read-line p #f))))
                 (pos-s1 (string-index-substring txt "GAMBIT_SHARD == 1"))
                 (pos-ht (string-index-substring txt "___GCHASHTABLEREF")))
            (test-assert (and pos-s1 pos-ht (> pos-ht pos-s1))))

          ;; 2. Verify -no-host-shards omits all shard guards cleanly.
          (let ((unsharded-c (path-expand "mod_a_unsharded.c" tmpdir)))
            (run-process-checked gsc-bin (list gsc-rt-opt "-f" "-c" "-no-host-shards" "-o" unsharded-c mod-a-scm))
            (test-assert (not (file-contains-substring? unsharded-c "GAMBIT_SHARD"))))

          ;; 3. Compile sharded .c -> single .o via gambuild-C, link both modules, and run.
          (run-process-checked gsc-bin (list gsc-rt-opt "-f" "-link" "-o" link-c mod-a-c mod-b-c main-c))
          (run-process-checked gsc-bin (list gsc-rt-opt "-obj" "-o" mod-a-o mod-a-c))
          (run-process-checked gsc-bin (list gsc-rt-opt "-obj" "-o" mod-b-o mod-b-c))
          (run-process-checked gsc-bin (list gsc-rt-opt "-obj" "-o" main-o main-c))
          (run-process-checked gsc-bin (list gsc-rt-opt "-obj" "-o" link-o link-c))
          (test-assert (file-exists? mod-a-o))
          (test-assert (file-exists? mod-b-o))
          (run-process-checked gsc-bin (list gsc-rt-opt "-exe" "-o" exe-path mod-a-o mod-b-o main-o link-o))
          (let ((out (run-process-checked exe-path '("-:dq"))))
            (test-equal "SHARD_UT_OK\n" out))

          ;; 4. Verify the exact same sharded .c compiles cleanly under -D___SINGLE_HOST override.
          (run-process-checked gsc-bin (list gsc-rt-opt "-obj" "-cc-options" "-D___SINGLE_HOST" "-o" single-o mod-a-c))
          (test-assert (file-exists? single-o))

          ;; 5. Differential oracle: verify hybrid Shard-0 + fast-path (-O0) pure-GVM shard
          ;;    routing merges into a single .o with identical results.
          (let ((hybrid-a-o (path-expand "mod_a_hybrid.o" tmpdir))
                (hybrid-exe (path-expand "shard_ut_hybrid_exe" tmpdir)))
            (setenv "GAMBUILD_PURE_SHARD_CFLAGS" "-O0")
            (run-process-checked gsc-bin (list gsc-rt-opt "-obj" "-o" hybrid-a-o mod-a-c))
            (setenv "GAMBUILD_PURE_SHARD_CFLAGS")
            (test-assert (file-exists? hybrid-a-o))
            (run-process-checked gsc-bin (list gsc-rt-opt "-exe" "-o" hybrid-exe hybrid-a-o mod-b-o main-o link-o))
            (test-equal "SHARD_UT_OK\n" (run-process-checked hybrid-exe '("-:dq"))))

          ;; 6. Verify dyn (.o1) two-phase PCH (default and -g) and dyn host sharding
          ;;    produce loadable, executable dynamic modules cleanly.
          (let ((dyn-o1   (path-expand "mod_a_dyn.o1" tmpdir))
                (dyn-g-o1 (path-expand "mod_b_dyn_g.o1" tmpdir)))
            (run-process-checked gsc-bin (list gsc-rt-opt "-f" "-o" dyn-o1 "-host-shard-weight" "64" mod-a-scm))
            (test-assert (file-exists? dyn-o1))
            (run-process-checked gsc-bin (list gsc-rt-opt "-f" "-cc-options" "-g" "-o" dyn-g-o1 "-host-shard-weight" "64" mod-b-scm))
            (test-assert (file-exists? dyn-g-o1))
            (let ((v1 (load dyn-o1)))
              (test-assert (string? v1))
              (test-equal '(105 112 440 200001 217) (eval '(run-mod-a))))
            (let ((v2 (load dyn-g-o1)))
              (test-assert (string? v2))
              (test-equal '(205 212 440 200001 417) (eval '(run-mod-b)))))
          ;; Clean up temporary directory.
          (delete-file-or-directory tmpdir #t)))
      (test-eqv 42 (+ 20 22))))
