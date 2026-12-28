#!/bin/sh
# Exercise acyclic centralized-trampoline C switch dispatch.
# Run from a Gambit build configured with --disable-trust-c-tco.
set -eu
root=$(pwd)
if ! grep -q '^#define ___DONT_TRUST_C_TCO ' "$root/include/config.h"; then
  echo "This test requires a build configured with --disable-trust-c-tco" >&2
  exit 1
fi
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"

compile() {
  "$root/gsc/gsc" -:~~bin="$root/bin",~~lib="$root/lib",~~include="$root/include" -f "$@"
}

cat > tco.scm <<'SCM'
(##meta-info cc-options "-D___NOT_USE_LABEL_VALUES")
(declare (standard-bindings) (extended-bindings))

(define (even-loop n acc)
  (if (##fxzero? n)
      acc
      (odd-loop (##fx- n 1) (##fx+ acc 1))))

(define (odd-loop n acc)
  (if (##fxzero? n)
      acc
      (even-loop (##fx- n 1) (##fx+ acc 1))))

(unless (##fx= (even-loop 1000000 0) 1000000)
  (error "bad centralized-trampoline result"))
(display "ok")
(newline)
SCM

for opt in default "-O0"; do
  if test "$opt" = default; then
    compile -exe -o tco tco.scm
  else
    compile -exe -cc-options "$opt" -o tco tco.scm
  fi
  result=$(ulimit -s 512 && ./tco -:dq)
  test "$result" = ok
  echo "acyclic-trampoline $opt ok"
done

compile -c tco.scm
cc=$("$root/bin/gambuild-C" C_COMPILER)
cflags=$("$root/bin/gambuild-C" FLAGS_OBJ)
defs=$("$root/bin/gambuild-C" DEFS_OBJ)
$cc $cflags $defs -E -I"$root/include" -D___NOT_USE_LABEL_VALUES tco.c > tco.i
if grep -q 'goto ___jump;' tco.i; then
  echo "unexpected cyclic goto ___jump back-edge under centralized trampoline" >&2
  exit 1
fi
