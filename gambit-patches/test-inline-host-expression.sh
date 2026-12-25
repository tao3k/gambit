#!/bin/sh
# Run from the root of a Gambit build. With -target js, the host code of an
# ##inline-host-expression whose value isn't used must be emitted as a
# statement, and an unused pure primitive must still emit nothing.
# If node is installed, also run the program.
set -eu
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
compile() {
    "$root/gsc/gsc" -:~~bin="$root/bin",~~lib="$root/lib",~~include="$root/include" -f -target js "$@"
}

cat > ihe.scm <<'SCM'
(declare (standard-bindings) (extended-bindings) (not safe))
(define (set-ihe! x)
  (##inline-host-expression "globalThis.__ihe = 42")
  (##fx+ x 314159)
  x)
(set-ihe! 1)
(display (##inline-host-expression "@host2scm@(globalThis.__ihe)"))
(newline)
SCM

compile -c ihe.scm
status=0
if ! grep -Fq 'globalThis.__ihe = 42' ihe.js; then
    echo "FAILED: the unused ##inline-host-expression was dropped"
    status=1
fi
if grep -q 314159 ihe.js; then
    echo "FAILED: the unused ##fx+ was emitted"
    status=1
fi

if command -v node > /dev/null; then
    compile -exe -o ihe-exe.js ihe.scm
    out=$(node ihe-exe.js)
    if [ "$out" != 42 ]; then
        echo "FAILED: node printed '$out' instead of 42"
        status=1
    fi
else
    echo "node not found, skipping the run"
fi

[ $status = 0 ] && echo "inline-host-expression tests passed"
exit $status
