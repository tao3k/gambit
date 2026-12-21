;;;----------------------------------------------------------------------------
;;
;; Freestanding Static-Arena C99 Backend Profile (`(declare (zero-gc-bare))`
;; and `(declare (zero-gc-bare-f32))`) & Acyclic Call-DAG / WC-Scratch Verifier.
;;
;; Emits standalone freestanding C99 translation units with:
;;   - Zero `#include "gambit.h"`, zero `libgambit.a`, zero `malloc` / `mmap`.
;;   - Inline overflow-safe static scratch arena (`zgc_bare_arena_t`, verified
;;     under CBMC PSO in `zero_gc_bare_metal_arena_pso.c`).
;;   - Acyclic Call-DAG enforcement rejecting unbounded recursion at compile time.
;;   - Compile-time exact `ZGC_MAX_SCRATCH_BYTES_<fn>` ceiling + `_Static_assert`.
;;   - Cortex-M4F `f32`-only enforcement under `(declare (zero-gc-bare-f32))`.
;;   - Clean direct C symbols (`___ZGC_FN_<cid>__<sig>` + `zgc_<cid>`).

(define *zero-gc-c99-bare-mode* #f)
(define *zero-gc-c99-bare-f32-mode* #f)
(define *zero-gc-c99-bare-reentrant-mode* #f)
(define *zero-gc-c99-call-edges* '())       ;; alist `(caller-str . (callee-str ...))`
(define *zero-gc-c99-extern-calls* '())     ;; alist `(caller-str . ((callee-str . sig) ...))`
(define *zero-gc-c99-local-scratch* '())    ;; alist `(fn-str . local-scratch-bytes)`
(define *zero-gc-c99-wc-scratch* '())       ;; alist `(fn-str . wc-scratch-bytes)`
(define *zero-gc-c99-local-stack* '())      ;; alist `(fn-str . local-stack-bytes)`
(define *zero-gc-c99-wc-stack* '())         ;; alist `(fn-str . wc-stack-bytes)`

(define (zero-gc-bare-reset!)
  (set! *zero-gc-c99-bare-mode* #f)
  (set! *zero-gc-c99-bare-f32-mode* #f)
  (set! *zero-gc-c99-bare-reentrant-mode* #f)
  (set! *zero-gc-c99-call-edges* '())
  (set! *zero-gc-c99-extern-calls* '())
  (set! *zero-gc-c99-local-scratch* '())
  (set! *zero-gc-c99-wc-scratch* '())
  (set! *zero-gc-c99-local-stack* '())
  (set! *zero-gc-c99-wc-stack* '()))

(define (zero-gc-bare-record-extern-call! caller-str callee-str sig)
  (let ((hit (assoc caller-str *zero-gc-c99-extern-calls*))
        (entry (cons callee-str sig)))
    (if hit
        (if (not (let loop ((l (cdr hit)))
                   (and (pair? l)
                        (or (and (string=? (caar l) callee-str)
                                 (zero-gc-c99-sig-equal? (cdar l) sig))
                            (loop (cdr l))))))
            (set-cdr! hit (cons entry (cdr hit))))
        (set! *zero-gc-c99-extern-calls*
              (cons (list caller-str entry) *zero-gc-c99-extern-calls*)))))

(define (zero-gc-bare-extern-calls-of fn-str)
  (let ((hit (assoc fn-str *zero-gc-c99-extern-calls*)))
    (if hit (reverse (cdr hit)) '())))

(define (zero-gc-bare-record-call! caller-str callee-str)
  (let ((hit (assoc caller-str *zero-gc-c99-call-edges*)))
    (if hit
        (if (not (zero-gc-str-member? callee-str (cdr hit)))
            (set-cdr! hit (cons callee-str (cdr hit))))
        (set! *zero-gc-c99-call-edges*
              (cons (list caller-str callee-str) *zero-gc-c99-call-edges*)))))

(define (zero-gc-bare-record-local-scratch! fn-str bytes)
  (let ((hit (assoc fn-str *zero-gc-c99-local-scratch*)))
    (if hit
        (if (> bytes (cdr hit))
            (set-cdr! hit bytes))
        (set! *zero-gc-c99-local-scratch*
              (cons (cons fn-str bytes) *zero-gc-c99-local-scratch*)))))

(define (zero-gc-bare-local-scratch-of fn-str)
  (let ((hit (assoc fn-str *zero-gc-c99-local-scratch*)))
    (if hit (cdr hit) 0)))

(define (zero-gc-bare-add-local-stack! fn-str bytes)
  (let ((aligned (zero-gc-c99-align8 bytes))
        (hit (assoc fn-str *zero-gc-c99-local-stack*)))
    (if hit
        (set-cdr! hit (+ (cdr hit) aligned))
        (set! *zero-gc-c99-local-stack*
              (cons (cons fn-str (+ 64 aligned)) *zero-gc-c99-local-stack*)))))

(define (zero-gc-bare-local-stack-of fn-str)
  (let ((hit (assoc fn-str *zero-gc-c99-local-stack*)))
    (if hit (cdr hit) 64)))

(define (zero-gc-bare-callees-of fn-str)
  (let ((hit (assoc fn-str *zero-gc-c99-call-edges*)))
    (if hit (cdr hit) '())))

;; 3-color DFS cycle detection + exact transitive `wcScratchBound` computation
;; matching `ZeroGcEscapeAndScratchSoundness.lean` and `ZeroGcBareMetalProfileSoundness.lean`.
(define (zero-gc-bare-verify-dag-and-wc-scratch! bare-mode?)
  (let ((color (make-table 'test: equal?))  ;; 0=white, 1=gray, 2=black
        (wc    (make-table 'test: equal?))
        (wcs   (make-table 'test: equal?)))
    (define (dfs fn-str)
      (let ((c (table-ref color fn-str 0)))
        (cond ((= c 1)
               (if bare-mode?
                   (compiler-user-error
                     #f
                     "zero-gc-bare forbids unbounded recursion cycle in Call-DAG:"
                     fn-str)
                   (cons 0 64)))
              ((= c 2)
               (cons (table-ref wc fn-str 0) (table-ref wcs fn-str 64)))
              (else
               (table-set! color fn-str 1)
               (let* ((local-b (zero-gc-bare-local-scratch-of fn-str))
                      (local-s (zero-gc-bare-local-stack-of fn-str))
                      (child-pair
                       (let loop ((cs (zero-gc-bare-callees-of fn-str)) (ms 0) (mk 0))
                         (if (null? cs)
                             (cons ms mk)
                             (let ((cb (dfs (car cs))))
                               (loop (cdr cs)
                                     (if (> (car cb) ms) (car cb) ms)
                                     (if (> (cdr cb) mk) (cdr cb) mk))))))
                      (total (+ local-b (car child-pair)))
                      (total-s (+ local-s (cdr child-pair))))
                 (table-set! color fn-str 2)
                 (table-set! wc fn-str total)
                 (table-set! wcs fn-str total-s)
                 (cons total total-s))))))
    (for-each
      (lambda (d)
        (let* ((nm (vector-ref d 0))
               (bounds (dfs nm)))
          (set! *zero-gc-c99-wc-scratch*
                (cons (cons nm (car bounds)) *zero-gc-c99-wc-scratch*))
          (set! *zero-gc-c99-wc-stack*
                (cons (cons nm (cdr bounds)) *zero-gc-c99-wc-stack*))))
      (reverse *zero-gc-c99-defs*))))

(define (zero-gc-bare-wc-scratch-of fn-str)
  (let ((hit (assoc fn-str *zero-gc-c99-wc-scratch*)))
    (if hit (cdr hit) 0)))

(define (zero-gc-bare-wc-stack-of fn-str)
  (let ((hit (assoc fn-str *zero-gc-c99-wc-stack*)))
    (if hit (cdr hit) 64)))

(define (zero-gc-c99-stack-witness-name name-str sig)
  (string-append "___ZGC_STACK_" (scheme-id->c-id name-str) "__" (zero-gc-sig-mangle sig)))

;; Copy the freestanding section of `include/_gambit/zero_gc_bare_arena.h.in`
;; (single source of truth; no C runtime duplicated in Scheme string literals).
(define (zero-gc-bare-emit-arena-runtime port)
  (display "#define ZGC_BARE_FREESTANDING 1\n" port)
  (if *zero-gc-c99-bare-reentrant-mode*
      (display "#define ZGC_BARE_REENTRANT 1\n" port))
  (display "#include <stdint.h>\n#include <stddef.h>\n#include <stdbool.h>\n#ifndef ZGC_BARE_NO_MATH_H\n#include <math.h>\n#endif\n\n" port)
  (let* ((hdr-path (path-expand "~~include/_gambit/zero_gc_bare_arena.h.in"))
         (alt-path (path-expand "~~include/_gambit/zero_gc_bare_arena.h"))
         (src-path (cond ((file-exists? hdr-path) hdr-path)
                         ((file-exists? alt-path) alt-path)
                         (else #f))))
    (if src-path
        (let ((in (open-input-file src-path)))
          (let loop ()
            (let ((line (read-line in)))
              (if (and (string? line)
                       (not (string=? line "/* ZGC_BARE_HOST_BRIDGE_SECTION */")))
                  (begin
                    (display line port)
                    (newline port)
                    (loop)))))
          (close-input-port in)
          (newline port))
        (display "#include \"_gambit/zero_gc_bare_arena.h.in\"\n\n" port))
    (let* ((ipc-path (path-expand "~~include/_gambit/zero_gc_bare_ipc.h.in"))
           (ipc-alt  (path-expand "~~include/_gambit/zero_gc_bare_ipc.h"))
           (ipc-src  (cond ((file-exists? ipc-path) ipc-path)
                           ((file-exists? ipc-alt) ipc-alt)
                           (else #f))))
      (if ipc-src
          (let ((in2 (open-input-file ipc-src)))
            (let loop2 ()
              (let ((line (read-line in2)))
                (if (string? line)
                    (begin
                      (display line port)
                      (newline port)
                      (loop2)))))
            (close-input-port in2)
            (newline port))
          (display "#include \"_gambit/zero_gc_bare_ipc.h.in\"\n\n" port)))))

(define (zero-gc-bare-header-filename c-filename)
  (let ((len (string-length c-filename)))
    (if (and (>= len 2) (string=? (substring c-filename (- len 2) len) ".c"))
        (string-append (substring c-filename 0 (- len 2)) ".h")
        (string-append c-filename ".h"))))

;; Emit companion standalone `.h` header for freestanding firmware / C++ integration.
(define (targ-dump-zero-gc-bare-header c-filename)
  (let* ((h-filename (zero-gc-bare-header-filename c-filename))
         (guard (string-append "ZGC_BARE_H_" (scheme-id->c-id h-filename)))
         (port (open-output-file h-filename)))
    (display "/* Generated companion header by Gambit gsc freestanding zero-gc-bare C99 backend. */\n" port)
    (display "#ifndef " port) (display guard port) (display "\n" port)
    (display "#define " port) (display guard port) (display "\n\n" port)
    (zero-gc-bare-emit-arena-runtime port)
    (for-each
      (lambda (hdr)
        (display "#include \"" port) (display hdr port) (display "\"\n" port))
      (reverse *zero-gc-c99-bare-imports*))
    (display "#ifdef __cplusplus\nextern \"C\" {\n#endif\n\n" port)
    (for-each
      (lambda (sd)
        (display (zero-gc-c99-struct-def-str (car sd) (cdr sd)) port))
      (zero-gc-c99-ordered-structs))
    (for-each
      (lambda (mty)
        (display (zero-gc-c99-mv-struct-def-str mty) port))
      (zero-gc-c99-collect-mv-ret-types))
    (for-each
      (lambda (cd)
        (if (vector-ref cd 6)
            (let ((ty (vector-ref cd 2))
                  (cn (vector-ref cd 3))
                  (ln (vector-ref cd 4)))
              (if ln
                  (let ((ect (zero-gc-c99-c-type (zero-gc-c99-vec-elem-type ty))))
                    (display "extern const " port) (display ect port) (display " " port)
                    (display cn port) (display "[" port) (display ln port) (display "];\n" port)
                    (display "#define " port) (display cn port) (display "_LEN " port)
                    (display ln port) (display "u\n" port))
                  (begin
                    (display "extern const " port) (display (zero-gc-c99-c-type ty) port)
                    (display " " port) (display cn port) (display ";\n" port))))))
      (reverse *zero-gc-c99-consts*))
    (for-each
      (lambda (d)
        (let* ((nm (vector-ref d 0))
               (sig (vector-ref d 1))
               (exp? (vector-ref d 3))
               (uses-arena? (vector-ref d 4))
               (disj-fs (if (>= (vector-length d) 6) (vector-ref d 5) '()))
               (cid (scheme-id->c-id nm))
               (fn (zero-gc-c99-fn-name nm sig))
               (wt (zero-gc-c99-witness-name nm sig))
               (wc-b (zero-gc-bare-wc-scratch-of nm))
               (wc-s (zero-gc-bare-wc-stack-of nm))
               (ptys (car sig))
               (rty (cdr sig))
               (pnames (let loop ((ts ptys) (i 0) (acc '()))
                         (if (null? ts) (reverse acc)
                             (loop (cdr ts) (+ i 1) (cons (string-append "p" (number->string i)) acc))))))
          (if exp?
              (begin
                (display "#define ZGC_MAX_SCRATCH_BYTES_" port)
                (display cid port) (display " " port) (display wc-b port) (display "u\n" port)
                (display "#define ZGC_MAX_STACK_BYTES_" port)
                (display cid port) (display " " port) (display wc-s port) (display "u\n" port)
                (display "extern " port)
                (display (zero-gc-c99-c-type rty) port) (display " " port)
                (display fn port) (display "(" port)
                (display (zero-gc-c99-format-proto-params-ex ptys disj-fs) port) (display ");\n" port)
                (if uses-arena?
                    (begin
                      (display "extern " port)
                      (display (zero-gc-c99-c-type rty) port) (display " " port)
                      (display fn port) (display "_arena(zgc_bare_arena_t *" port)
                      (if (pair? ptys)
                          (begin (display ", " port) (display (zero-gc-c99-format-proto-params-ex ptys disj-fs) port)))
                      (display ");\n" port)
                      (display "static inline ZGC_BARE_MAYBE_UNUSED " port)
                      (display (zero-gc-c99-c-type rty) port) (display " zgc_" port) (display cid port)
                      (display "_arena(zgc_bare_arena_t *arena" port)
                      (if (pair? ptys)
                          (begin (display ", " port) (display (zero-gc-c99-format-params-ex ptys pnames disj-fs) port)))
                      (display ") { " port)
                      (if (not (eq? rty 'void)) (display "return " port))
                      (display fn port) (display "_arena(arena" port)
                      (if (pair? ptys)
                          (begin (display ", " port) (display (zero-gc-c99-format-call-args ptys pnames) port)))
                      (display "); }\n" port)))
                (display "extern const int " port) (display wt port) (display ";\n" port)
                (display "extern const size_t " port) (display (zero-gc-c99-scratch-witness-name nm sig) port) (display ";\n" port)
                (display "extern const size_t " port) (display (zero-gc-c99-stack-witness-name nm sig) port) (display ";\n" port)
                (display "extern size_t zgc_total_scratch_" port) (display cid port) (display "(void);\n" port)
                (display "extern size_t zgc_total_stack_" port) (display cid port) (display "(void);\n" port)
                (display "static inline ZGC_BARE_MAYBE_UNUSED " port)
                (display (zero-gc-c99-c-type rty) port) (display " zgc_" port) (display cid port)
                (display "(" port) (display (zero-gc-c99-format-params-ex ptys pnames disj-fs) port) (display ") { " port)
                (if (not (eq? rty 'void)) (display "return " port))
                (display fn port) (display "(" port)
                (display (zero-gc-c99-format-call-args ptys pnames) port) (display "); }\n\n" port)))))
      (reverse *zero-gc-c99-defs*))
    (display "#ifdef __cplusplus\n}\n#endif\n#endif /* " port)
    (display guard port) (display " */\n" port)
    (close-output-port port)))

;; Emit a completely standalone freestanding C99 translation unit (ZERO gambit.h) + `.h` header.
(define (targ-dump-zero-gc-bare-unit filename)
  (targ-dump-zero-gc-bare-header filename)
  (let ((port (open-output-file filename)))
    (display "/* Generated by Gambit gsc freestanding zero-gc-bare C99 backend.\n" port)
    (display " * Zero gambit.h, zero libgambit.a, zero malloc/mmap, bounded static arena. */\n\n" port)
    (zero-gc-bare-emit-arena-runtime port)
    (for-each
      (lambda (hdr)
        (display "#include \"" port) (display hdr port) (display "\"\n" port))
      (reverse *zero-gc-c99-bare-imports*))
    (display "#ifdef __cplusplus\nextern \"C\" {\n#endif\n\n" port)
    (for-each
      (lambda (sd)
        (display (zero-gc-c99-struct-def-str (car sd) (cdr sd)) port))
      (zero-gc-c99-ordered-structs))
    (for-each
      (lambda (mty)
        (display (zero-gc-c99-mv-struct-def-str mty) port))
      (zero-gc-c99-collect-mv-ret-types))
    ;; 0c. Read-only Flash `.rodata` constants & LUT arrays (`zero-gc-const`)
    (for-each
      (lambda (cd)
        (display (vector-ref cd 5) port))
      (reverse *zero-gc-c99-consts*))

    ;; 1. Extern prototypes & signature-mangled witnesses
    (for-each
      (lambda (ext)
        (let* ((nm (car ext))
               (sig (cdr ext))
               (fn (zero-gc-c99-fn-name nm sig))
               (wt (zero-gc-c99-witness-name nm sig)))
          (display "extern " port)
          (display (zero-gc-c99-c-type (cdr sig)) port)
          (display " " port)
          (display fn port)
          (display "(" port)
          (display (zero-gc-c99-format-proto-params (car sig)) port)
          (display ");\n" port)
          (display "extern " port)
          (display (zero-gc-c99-c-type (cdr sig)) port)
          (display " " port)
          (display fn port)
          (display "_arena(zgc_bare_arena_t *" port)
          (if (pair? (car sig))
              (begin (display ", " port) (display (zero-gc-c99-format-proto-params (car sig)) port)))
          (display ");\n" port)
          (display "extern const int " port)
          (display wt port)
          (display ";\n" port)
          (display "extern const size_t " port)
          (display (zero-gc-c99-scratch-witness-name nm sig) port)
          (display ";\n" port)
          (display "extern const size_t " port)
          (display (zero-gc-c99-stack-witness-name nm sig) port)
          (display ";\n" port)))
      (reverse *zero-gc-c99-extern-sigs*))

    ;; 2. Compile-time WC-Scratch & WC-Stack bounds + forward prototypes
    (let ((stack-cap (or *zero-gc-c99-max-stack* 16384)))
      (for-each
        (lambda (d)
          (let* ((nm (vector-ref d 0))
                 (sig (vector-ref d 1))
                 (exp? (vector-ref d 3))
                 (uses-arena? (vector-ref d 4))
                 (disj-fs (if (>= (vector-length d) 6) (vector-ref d 5) '()))
                 (cid (scheme-id->c-id nm))
                 (fn (zero-gc-c99-fn-name nm sig))
                 (wc-b (zero-gc-bare-wc-scratch-of nm))
                 (wc-s (zero-gc-bare-wc-stack-of nm)))
            (display "#define ZGC_MAX_SCRATCH_BYTES_" port)
            (display cid port) (display " " port) (display wc-b port) (display "u\n" port)
            (display "_Static_assert(ZGC_MAX_SCRATCH_BYTES_" port)
            (display cid port)
            (display " <= 65536u, \"zero-gc-bare scratch bound exceeded\");\n" port)
            (display "#define ZGC_MAX_STACK_BYTES_" port)
            (display cid port) (display " " port) (display wc-s port) (display "u\n" port)
            (display "_Static_assert(ZGC_MAX_STACK_BYTES_" port)
            (display cid port)
            (display " <= " port) (display stack-cap port)
            (display "u, \"zero-gc-bare static stack bound exceeded\");\n" port)
            (for-each
              (lambda (ec)
                (let ((ecid (scheme-id->c-id (car ec))))
                  (display "#ifdef ZGC_MAX_STACK_BYTES_" port) (display ecid port) (display "\n" port)
                  (display "_Static_assert((ZGC_MAX_STACK_BYTES_" port) (display cid port)
                  (display " + ZGC_MAX_STACK_BYTES_" port) (display ecid port)
                  (display ") <= " port) (display stack-cap port)
                  (display "u, \"zero-gc-bare cross-module static stack bound exceeded\");\n" port)
                  (display "#endif\n" port)))
              (zero-gc-bare-extern-calls-of nm))
            (if uses-arena?
                (begin
                  (if (not exp?) (display "static " port))
                  (display (zero-gc-c99-c-type (cdr sig)) port)
                  (display " " port)
                  (display fn port)
                  (display "_arena(zgc_bare_arena_t *" port)
                  (if (pair? (car sig))
                      (begin (display ", " port) (display (zero-gc-c99-format-proto-params-ex (car sig) disj-fs) port)))
                  (display ");\n" port)))
            (if (not exp?) (display "static " port))
            (display (zero-gc-c99-c-type (cdr sig)) port)
            (display " " port)
            (display fn port)
            (display "(" port)
            (display (zero-gc-c99-format-proto-params-ex (car sig) disj-fs) port)
            (display ");\n" port)))
        (reverse *zero-gc-c99-defs*)))
    (display "\n" port)

    ;; 3. Function bodies, signature-mangled witnesses, and clean `zgc_<cid>` aliases
    (for-each
      (lambda (d)
        (let* ((nm (vector-ref d 0))
               (sig (vector-ref d 1))
               (code (vector-ref d 2))
               (exp? (vector-ref d 3))
               (wt (zero-gc-c99-witness-name nm sig)))
          (display code port)
          (if exp?
              (begin
                (display "const int " port)
                (display wt port)
                (display " = 1;\n" port)
                (display "const size_t " port)
                (display (zero-gc-c99-scratch-witness-name nm sig) port)
                (display " = " port)
                (display (zero-gc-bare-wc-scratch-of nm) port)
                (display "u;\n" port)
                (display "const size_t " port)
                (display (zero-gc-c99-stack-witness-name nm sig) port)
                (display " = " port)
                (display (zero-gc-bare-wc-stack-of nm) port)
                (display "u;\n" port)
                (let ((cid (scheme-id->c-id nm))
                      (exts (zero-gc-bare-extern-calls-of nm)))
                  (display "size_t zgc_total_scratch_" port) (display cid port) (display "(void) {\n" port)
                  (display "  size_t ext_max = 0u;\n" port)
                  (for-each
                    (lambda (ec)
                      (let ((ewt (zero-gc-c99-witness-name (car ec) (cdr ec)))
                            (esw (zero-gc-c99-scratch-witness-name (car ec) (cdr ec))))
                        (display "  (void)*(volatile const int *)&" port) (display ewt port) (display ";\n" port)
                        (display "  if (" port) (display esw port) (display " > ext_max) ext_max = " port)
                        (display esw port) (display ";\n" port)))
                    exts)
                  (display "  return (size_t)ZGC_MAX_SCRATCH_BYTES_" port) (display cid port)
                  (display " + ext_max;\n}\n" port)
                  (display "size_t zgc_total_stack_" port) (display cid port) (display "(void) {\n" port)
                  (display "  size_t ext_max = 0u;\n" port)
                  (for-each
                    (lambda (ec)
                      (let ((ewt (zero-gc-c99-witness-name (car ec) (cdr ec)))
                            (ekw (zero-gc-c99-stack-witness-name (car ec) (cdr ec))))
                        (display "  (void)*(volatile const int *)&" port) (display ewt port) (display ";\n" port)
                        (display "  if (" port) (display ekw port) (display " > ext_max) ext_max = " port)
                        (display ekw port) (display ";\n" port)))
                    exts)
                  (display "  return (size_t)ZGC_MAX_STACK_BYTES_" port) (display cid port)
                  (display " + ext_max;\n}\n\n" port))))))
      (reverse *zero-gc-c99-defs*))

    (display "#ifdef __cplusplus\n}\n#endif\n" port)
    (close-output-port port)))
