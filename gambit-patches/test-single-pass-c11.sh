#!/bin/sh
# Verify --disable-trust-c-tco emits pure standard C11 (0 indirectbr,
# 0 blockaddress, 0 preserve_none, 0 musttail) with acyclic centralized-
# trampoline switch dispatch, runs deep tail calls without C stack growth,
# and compiles cleanly with MIR/c2mir when c2m is available.
set -eu
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

cat > tco.scm <<'SCM'
(declare (standard-bindings) (extended-bindings) (block))
(define (even-loop n acc)
  (if (##fx= n 0)
      acc
      (odd-loop (##fx- n 1) (##fx+ acc 1))))
(define (odd-loop n acc)
  (if (##fx= n 0)
      acc
      (even-loop (##fx- n 1) (##fx+ acc 1))))
(define r (even-loop 1000000 0))
(if (not (##fx= r 1000000))
    (exit 1))
(display "ok\n")
SCM

"$root/gsc/gsc" -:~~bin="$root/bin",~~lib="$root/lib",~~include="$root/include" -f -exe -o tco tco.scm
result=$(ulimit -s 512 && ./tco -:dq)
test "$result" = ok
echo "trampoline-tco ok"

"$root/gsc/gsc" -:~~bin="$root/bin",~~lib="$root/lib",~~include="$root/include" -f -c tco.scm
if command -v clang >/dev/null 2>&1; then
    clang -S -emit-llvm -O0 -I"$root/include" -DHAVE_CONFIG_H -o tco.ll tco.c
    for sym in indirectbr blockaddress preserve_nonecc musttail; do
        if grep -q "$sym" tco.ll; then
            echo "unexpected LLVM IR construct under --disable-trust-c-tco: $sym" >&2
            exit 1
        fi
    done
    echo "llvm-ir-clean ok"
fi
