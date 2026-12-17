#!/bin/sh
# Exercise calls and returns between grouped and per-procedure hosts.
# Run from a Gambit tree built with the Gerbil configuration.
set -eu
root=$(pwd)
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"

cat > grouped.scm <<'SCM'
(##meta-info cc-options "-D___SINGLE_HOST")
(declare (extended-bindings))
(define (grouped n a b c d)
  (if (zero? n)
      (list a b c d)
      (##fast-call separate (- n 1) b c d a)))
SCM

cat > separate.scm <<'SCM'
(##meta-info cc-options "-U___SINGLE_HOST")
(declare (extended-bindings))
(define (separate n a b c d)
  (if (zero? n)
      (list a b c d)
      (##fast-call grouped (- n 1) b c d a)))
(define (check f)
  (unless (equal? (f 1000001 1 2 3 4) '(2 3 4 1))
    (error "bad result across hosts")))
(check grouped)
(check separate)
SCM

"$root/gsc/gsc" -:~~bin="$root/bin",~~lib="$root/lib",~~include="$root/include" \
  -f -exe -o check grouped.scm separate.scm
./check -:dq
