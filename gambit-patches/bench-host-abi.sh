#!/bin/sh
# Measure lib/_num.o compile time / peak RSS and four multi-host runtime
# workloads on a built Gambit tree (comparing before/after builds with
# identical configure flags and entry limits).
#
# Usage:
#   ./gambit-patches/bench-host-abi.sh [runs]
#
# Environment variables:
#   RUNS=3               Runtime repetitions (overridden by $1)
#   BENCH_QUICK=0        Set to 1 for a quick checksum smoke run
#   BENCH_SINGLE_HOST=0  Set to 1 to also time forced -D___SINGLE_HOST _num.o
set -eu

root=$(pwd)
runs=${1:-${RUNS:-3}}
quick=${BENCH_QUICK:-0}
bench_sh=${BENCH_SINGLE_HOST:-0}

if test ! -x "$root/gsc/gsc" || test ! -x "$root/bin/gambuild-C"; then
  echo "Run from a built Gambit source root (missing gsc/gsc or bin/gambuild-C)" >&2
  exit 1
fi

dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"

uname_s=$(uname -s)
cc=$("$root/bin/gambuild-C" C_COMPILER)
cflags=$("$root/bin/gambuild-C" FLAGS_OBJ)
defs=$("$root/bin/gambuild-C" DEFS_OBJ)

time_cmd() {
  label=$1
  shift
  tlog="$dir/time_$label.log"
  if test "$uname_s" = Darwin; then
    /usr/bin/time -l "$@" >"$dir/out_$label.log" 2>"$tlog"
    awk -v lbl="$label" '
      / real / { real=$1; user=$3; sys=$5 }
      /maximum resident set size/ { rss = $1 / 1048576.0 }
      END { printf "%s\treal_s=%s\tuser_s=%s\tsys_s=%s\trss_mib=%.1f\n", lbl, real, user, sys, rss }
    ' "$tlog"
  else
    /usr/bin/time -v "$@" >"$dir/out_$label.log" 2>"$tlog"
    awk -F': ' -v lbl="$label" '
      /Elapsed \(wall clock\) time/ { real=$2 }
      /User time \(seconds\)/ { user=$2 }
      /System time \(seconds\)/ { sys=$2 }
      /Maximum resident set size \(kbytes\)/ { rss = $2 / 1024.0 }
      END { printf "%s\treal=%s\tuser_s=%s\tsys_s=%s\trss_mib=%.1f\n", lbl, real, user, sys, rss }
    ' "$tlog"
  fi
}

probe_macro() {
  cat > "$dir/probe.c" <<EOF
#include "gambit.h"
#ifdef ___USE_LABEL_VALUES
PROBE_LABEL_VALUES 1
#else
PROBE_LABEL_VALUES 0
#endif
PROBE_PARAMS_IN_REGS ___HOST_PROC_PARAMS_IN_REGS
EOF
  $cc $cflags $defs -I"$root/include" -E "$dir/probe.c" 2>/dev/null | \
    sed -n 's/^PROBE_//p'
}

conf_pn=$(sed -n "s/^CONF_PRESERVE_NONE='*\([^']*\)'*/\1/p" "$root/config.log" | tail -n 1)
conf_guard=$(sed -n "s/^CONF_HOST_ABI_GUARD='*\([^']*\)'*/\1/p" "$root/config.log" | tail -n 1)
conf_ce=$(sed -n "s/^CONF_C_ENTRY_LIMIT='*\([^']*\)'*/\1/p" "$root/config.log" | tail -n 1)
printf "CONFIG\tcc=%s\tCONF_PRESERVE_NONE=%s\tCONF_C_ENTRY_LIMIT=%s\tCONF_HOST_ABI_GUARD=%s\n" \
  "$cc" "${conf_pn:-unknown}" "${conf_ce:-unknown}" "${conf_guard:-none}"
probe_macro | awk '{printf "MACRO\t%s=%s\n", $1, $2}'

# 1. Clean lib/_num.o compile time & peak RSS using lib/makefile flags
if test -f "$root/lib/_num.c"; then
  time_cmd "compile_lib_num_o" \
    make -C "$root/lib" -W _num.c _num.o BUILD_OBJ_OUTPUT_FILENAME_PARAM="$dir/_num.o"
  if test "$bench_sh" = 1; then
    time_cmd "compile_lib_num_o_single_host" \
      make -C "$root/lib" -W _num.c _num.o \
        BUILD_OBJ_OUTPUT_FILENAME_PARAM="$dir/_num_sh.o" \
        DEFS_OBJ="-D___SINGLE_HOST -D___SINGLE_HOST_LIMIT=0"
  fi
fi

# 2. Multi-host runtime benchmark suite (4 orthogonal workloads + checksums)
cat > workload.scm <<'SCM'
(declare (standard-bindings) (extended-bindings) (block))

(define (opaque fn)
  (let ((cell (vector fn)))
    (vector-ref cell 0)))

;; 1. Indirect 4-way cross-procedure tail-call ring (4 live args in R1..R4)
(define dispatch-ring (make-vector 4 #f))

(define (ring-0 n a b c)
  (if (fx<= n 0)
      (fxwrap+ a (fxwrap+ b c))
      ((vector-ref dispatch-ring 1)
       (fx- n 1) (fx+ a 1) (fxwrap+ b 3) (fxxor c 5))))

(define (ring-1 n a b c)
  (if (fx<= n 0)
      (fxwrap+ a (fxwrap+ b c))
      ((vector-ref dispatch-ring 2)
       (fx- n 1) (fx+ a 2) (fxwrap- b 1) (fxxor c a))))

(define (ring-2 n a b c)
  (if (fx<= n 0)
      (fxwrap+ a (fxwrap+ b c))
      ((vector-ref dispatch-ring 3)
       (fx- n 1) (fx- a 1) (fxwrap+ b c) (fxwrap+ c 7))))

(define (ring-3 n a b c)
  (if (fx<= n 0)
      (fxwrap+ a (fxwrap+ b c))
      ((vector-ref dispatch-ring 0)
       (fx- n 1) (fx+ a 2) (fxwrap- b 2) (fxxor c b))))

(vector-set! dispatch-ring 0 (opaque ring-0))
(vector-set! dispatch-ring 1 (opaque ring-1))
(vector-set! dispatch-ring 2 (opaque ring-2))
(vector-set! dispatch-ring 3 (opaque ring-3))

;; 2. Non-tail frame push/pop & return continuation dispatch (Gabriel tak)
(define tak-fn #f)
(define (tak x y z)
  (if (not (fx< y x))
      z
      (tak-fn (tak-fn (fx- x 1) y z)
              (tak-fn (fx- y 1) z x)
              (tak-fn (fx- z 1) x y))))
(set! tak-fn (opaque tak))

;; 3. Allocation + GC nursery/heap traversal
(define (make-tree d)
  (if (fx<= d 0)
      (cons 1 1)
      (let ((d1 (fx- d 1)))
        (cons (make-tree d1) (make-tree d1)))))

(define (check-tree t)
  (if (fixnum? (car t))
      (fx+ (car t) (cdr t))
      (fx+ (check-tree (car t)) (check-tree (cdr t)))))

(define (run-tree-churn rounds depth)
  (let loop ((i 0) (acc 0))
    (if (fx>= i rounds)
        acc
        (loop (fx+ i 1) (fx+ acc (check-tree (make-tree depth)))))))

;; 4. Mixed unboxed flonum + fixnum loop
(define (run-flonum-mixed iters)
  (let loop ((i 1) (acc 1.5))
    (if (fx> i iters)
        acc
        (let* ((x (fl+ (fl* acc 0.999999) 0.0000015))
               (y (fl* (fl+ x 1.0) 0.5)))
          (loop (fx+ i 1) (fl+ y (fl* x 0.5)))))))

(define (format-ms-hundredths h)
  (let ((whole (quotient h 100))
        (frac (remainder h 100)))
    (string-append (number->string whole)
                   "."
                   (if (< frac 10) "0" "")
                   (number->string frac))))

(define (run-case name expected thunk)
  (##gc)
  (let* ((t0 (real-time))
         (c0 (cpu-time))
         (actual (thunk))
         (c1 (cpu-time))
         (t1 (real-time))
         (real-h (inexact->exact (flround (fl* (fl- t1 t0) 100000.0))))
         (cpu-h (inexact->exact (flround (fl* (fl- c1 c0) 100000.0)))))
    (if (not (equal? actual expected))
        (begin
          (display "CHECKSUM MISMATCH in ")
          (display name)
          (display ": expected ")
          (display expected)
          (display ", got ")
          (display actual)
          (newline)
          (exit 1)))
    (display name)
    (display "\treal_ms=")
    (display (format-ms-hundredths real-h))
    (display "\tcpu_ms=")
    (display (format-ms-hundredths cpu-h))
    (display "\tchecksum=")
    (display actual)
    (newline)))

(define quick-mode
  (and (pair? (cdr (command-line)))
       (string=? (cadr (command-line)) "quick")))

(if quick-mode
    (begin
      (run-case "tail-dispatch-400k"
                (if (> (##fixnum-width) 32) 373707533705596030 #t)
                (lambda ()
                  (let ((v ((vector-ref dispatch-ring 0) 400000 0 7 13)))
                    (if (> (##fixnum-width) 32) v (fixnum? v)))))
      (run-case "tak-24-16-8x2"
                18
                (lambda () (+ (tak-fn 24 16 8) (tak-fn 24 16 8))))
      (run-case "tree-alloc-d12x8"
                65536
                (lambda () (run-tree-churn 8 12)))
      (run-case "flonum-mixed-200k"
                90636164
                (lambda ()
                  (inexact->exact (flround (fl* (run-flonum-mixed 200000) 1000.0))))))
    (begin
      (run-case "tail-dispatch-40M"
                (if (> (##fixnum-width) 32) 41696873778777470 #t)
                (lambda ()
                  (let ((v ((vector-ref dispatch-ring 0) 40000000 0 7 13)))
                    (if (> (##fixnum-width) 32) v (fixnum? v)))))
      (run-case "tak-30-20-10x15"
                165
                (lambda ()
                  (let loop ((i 0) (acc 0))
                    (if (fx>= i 15)
                        acc
                        (loop (fx+ i 1) (fx+ acc (tak-fn 30 20 10)))))))
      (run-case "tree-alloc-d14x80"
                2621440
                (lambda () (run-tree-churn 80 14)))
      (run-case "flonum-mixed-20M"
                500001499
                (lambda ()
                  (inexact->exact (flround (fl* (run-flonum-mixed 20000000) 1000.0)))))))
SCM

"$root/gsc/gsc" -:~~bin="$root/bin",~~lib="$root/lib",~~include="$root/include" \
  -f -exe -cc-options "-O2" -o workload workload.scm

i=1
while test "$i" -le "$runs"; do
  echo "RUN	$i"
  if test "$quick" = 1; then
    ./workload -:dq quick
  else
    ./workload -:dq
  fi
  i=$((i + 1))
done
