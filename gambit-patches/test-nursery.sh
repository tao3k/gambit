#!/bin/sh
# Run with either collector. The legacy runtime parses but ignores the size.
set -eu
root=$(CDPATH= cd -- "${1:-$(dirname "$0")/..}" && pwd)
cfg="-:~~bin=$root/bin,~~lib=$root/lib,~~include=$root/include"
gsi=$root/gsi/gsi
unset GAMBOPT GAMBIT_GC_PAUSE_US

for bad in n nursery= n-1 n1B nursery=xyz n4294967296K; do
  if "$gsi" "$cfg,$bad" -f -e '(exit)' 2>/dev/null; then
    echo "accepted invalid nursery size $bad" >&2
    exit 1
  fi
done
"$gsi" "$cfg,n4M,nursery=8192K" -f -e '(exit)'
grep -q '^#define ___GENERATIONAL_GC 1$' "$root/include/gambit.h" || exit 0

# Force a contraction, then observe the heap after the first automatic GC.
# Slots 6 and 15 hold the collection count and last post-GC heap size.
heap() {
  "$gsi" "$cfg,$1" -f -e '
    (define (stat i) (f64vector-ref (##process-statistics) i))
    (##gc)
    (let ((count (stat 6)))
      (let loop ((i 0))
        (cond ((> (stat 6) count) (display (inexact->exact (stat 15))) (newline))
              ((> i 100000) (error "no automatic collection"))
              (else (loop (+ 1 (vector-ref (make-vector 256 i) 0)))))))'
}

# Each section reserves half its space for copying. Avoid exact sizes,
# which depend on alignment, word size and the interpreter's live data.
test "$(heap m8M)" -ge $((16 * 1024 * 1024))
test "$(heap m8M,n0)" -lt $((16 * 1024 * 1024))
test "$(heap m8M,n32M)" -ge $((64 * 1024 * 1024))
test "$(heap nursery=32768K,m8M)" -ge $((64 * 1024 * 1024))
test "$(heap m8M,n32M,n0)" -lt $((64 * 1024 * 1024))
test "$(heap m8M,h24M,n32M)" -le $((24 * 1024 * 1024))
test "$(heap m8M,l25,n32M)" -lt $((64 * 1024 * 1024))
test "$(GAMBIT_GC_PAUSE_US=1000 heap m8M,n32M)" -lt $((64 * 1024 * 1024))
