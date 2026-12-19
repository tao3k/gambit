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
(define *zero-gc-c99-call-edges* '())       ;; alist `(caller-str . (callee-str ...))`
(define *zero-gc-c99-local-scratch* '())    ;; alist `(fn-str . local-scratch-bytes)`
(define *zero-gc-c99-wc-scratch* '())       ;; alist `(fn-str . wc-scratch-bytes)`

(define (zero-gc-bare-reset!)
  (set! *zero-gc-c99-bare-mode* #f)
  (set! *zero-gc-c99-bare-f32-mode* #f)
  (set! *zero-gc-c99-call-edges* '())
  (set! *zero-gc-c99-local-scratch* '())
  (set! *zero-gc-c99-wc-scratch* '()))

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

(define (zero-gc-bare-callees-of fn-str)
  (let ((hit (assoc fn-str *zero-gc-c99-call-edges*)))
    (if hit (cdr hit) '())))

;; 3-color DFS cycle detection + exact transitive `wcScratchBound` computation
;; matching `ZeroGcEscapeAndScratchSoundness.lean` and `ZeroGcBareMetalProfileSoundness.lean`.
(define (zero-gc-bare-verify-dag-and-wc-scratch! bare-mode?)
  (let ((color (make-table 'test: equal?))  ;; 0=white, 1=gray, 2=black
        (wc    (make-table 'test: equal?)))
    (define (dfs fn-str)
      (let ((c (table-ref color fn-str 0)))
        (cond ((= c 1)
               (if bare-mode?
                   (compiler-user-error
                     #f
                     "zero-gc-bare forbids unbounded recursion cycle in Call-DAG:"
                     fn-str)
                   0))
              ((= c 2)
               (table-ref wc fn-str 0))
              (else
               (table-set! color fn-str 1)
               (let* ((local-b (zero-gc-bare-local-scratch-of fn-str))
                      (child-max
                       (let loop ((cs (zero-gc-bare-callees-of fn-str)) (m 0))
                         (if (null? cs)
                             m
                             (let ((cb (dfs (car cs))))
                               (loop (cdr cs) (if (> cb m) cb m))))))
                      (total (+ local-b child-max)))
                 (table-set! color fn-str 2)
                 (table-set! wc fn-str total)
                 total)))))
    (for-each
      (lambda (d)
        (let* ((nm (vector-ref d 0))
               (bound (dfs nm)))
          (set! *zero-gc-c99-wc-scratch*
                (cons (cons nm bound) *zero-gc-c99-wc-scratch*))))
      (reverse *zero-gc-c99-defs*))))

(define (zero-gc-bare-wc-scratch-of fn-str)
  (let ((hit (assoc fn-str *zero-gc-c99-wc-scratch*)))
    (if hit (cdr hit) 0)))

;; Copy the freestanding section of `include/_gambit/zero_gc_bare_arena.h.in`
;; (single source of truth; no C runtime duplicated in Scheme string literals).
(define (zero-gc-bare-emit-arena-runtime port)
  (display "#define ZGC_BARE_FREESTANDING 1\n" port)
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
        (display "#include \"_gambit/zero_gc_bare_arena.h.in\"\n\n" port))))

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
    (display "#ifdef __cplusplus\nextern \"C\" {\n#endif\n\n" port)
    (for-each
      (lambda (d)
        (let* ((nm (vector-ref d 0))
               (sig (vector-ref d 1))
               (exp? (vector-ref d 3))
               (cid (scheme-id->c-id nm))
               (fn (zero-gc-c99-fn-name nm sig))
               (wt (zero-gc-c99-witness-name nm sig))
               (wc-b (zero-gc-bare-wc-scratch-of nm))
               (ptys (car sig))
               (rty (cdr sig))
               (pnames (let loop ((ts ptys) (i 0) (acc '()))
                         (if (null? ts) (reverse acc)
                             (loop (cdr ts) (+ i 1) (cons (string-append "p" (number->string i)) acc))))))
          (if exp?
              (begin
                (display "#define ZGC_MAX_SCRATCH_BYTES_" port)
                (display cid port) (display " " port) (display wc-b port) (display "u\n" port)
                (display "extern " port)
                (display (zero-gc-c99-c-type rty) port) (display " " port)
                (display fn port) (display "(" port)
                (display (zero-gc-c99-format-proto-params ptys) port) (display ");\n" port)
                (display "extern const int " port) (display wt port) (display ";\n" port)
                (display "static inline ZGC_BARE_MAYBE_UNUSED " port)
                (display (zero-gc-c99-c-type rty) port) (display " zgc_" port) (display cid port)
                (display "(" port) (display (zero-gc-c99-format-params ptys pnames) port) (display ") { " port)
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
    (display "#ifdef __cplusplus\nextern \"C\" {\n#endif\n\n" port)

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
          (display "extern const int " port)
          (display wt port)
          (display ";\n" port)))
      (reverse *zero-gc-c99-extern-sigs*))

    ;; 2. Compile-time WC-Scratch bounds & forward prototypes
    (for-each
      (lambda (d)
        (let* ((nm (vector-ref d 0))
               (sig (vector-ref d 1))
               (exp? (vector-ref d 3))
               (cid (scheme-id->c-id nm))
               (fn (zero-gc-c99-fn-name nm sig))
               (wc-b (zero-gc-bare-wc-scratch-of nm)))
          (display "#define ZGC_MAX_SCRATCH_BYTES_" port)
          (display cid port)
          (display " " port)
          (display wc-b port)
          (display "u\n" port)
          (display "_Static_assert(ZGC_MAX_SCRATCH_BYTES_" port)
          (display cid port)
          (display " <= 65536u, \"zero-gc-bare scratch bound exceeded\");\n" port)
          (if (not exp?) (display "static " port))
          (display (zero-gc-c99-c-type (cdr sig)) port)
          (display " " port)
          (display fn port)
          (display "(" port)
          (display (zero-gc-c99-format-proto-params (car sig)) port)
          (display ");\n" port)))
      (reverse *zero-gc-c99-defs*))
    (display "\n" port)

    ;; 3. Function bodies, signature-mangled witnesses, and clean `zgc_<cid>` aliases
    (for-each
      (lambda (d)
        (let* ((nm (vector-ref d 0))
               (sig (vector-ref d 1))
               (code (vector-ref d 2))
               (exp? (vector-ref d 3))
               (wt (zero-gc-c99-witness-name nm sig)))
          (if (not exp?) (display "static " port))
          (display code port)
          (if exp?
              (begin
                (display "const int " port)
                (display wt port)
                (display " = 1;\n\n" port)))))
      (reverse *zero-gc-c99-defs*))

    (display "#ifdef __cplusplus\n}\n#endif\n" port)
    (close-output-port port)))
