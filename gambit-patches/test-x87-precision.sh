#!/bin/sh
# Run from the root of a Gambit build. On x86-64 a compiled program must
# start with the x87 in extended precision (control word 0x37f): musl
# computes strtod and printf in long double.
set -eu

case "$(uname -m)" in
    x86_64|amd64) ;;
    *) echo "Skipping x87 precision test (x86-64 only)"; exit 0 ;;
esac

dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cat > "$dir/x87.scm" <<'SCM'
(c-declare "#include <stdlib.h>
static int x87_cw (void)
{ unsigned short cw; __asm__ __volatile__ (\"fnstcw %0\" : \"=m\" (cw)); return cw; }")
(define x87-cw (c-lambda () int "x87_cw"))
(define c-strtod (c-lambda (char-string) double "___return (strtod (___arg1, 0));"))
(let ((cw (x87-cw)) (x (c-strtod "0.1")))
  (if (and (= (bitwise-and cw #x300) #x300) (= x .1))
      (exit 0)
      (begin
        (display (list 'control-word (number->string cw 16) 'strtod-0.1 x))
        (newline)
        (exit 1))))
SCM
./gsc/gsc -:~~bin=bin,~~lib=lib,~~include=include -exe -o "$dir/x87" "$dir/x87.scm"
"$dir/x87"
