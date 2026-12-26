#!/bin/sh
# Run from the root of a Gambit build, after `make _gambit.js`. A program
# compiled with -target js must force the output of stdout and stderr when it
# ends without calling exit, like a program compiled to C.
# `make ut-js` can't check this: it adds a call to ##exit to each test.
set -eu
if ! command -v node > /dev/null; then
    echo "node not found, skipping the test"
    exit 0
fi
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
status=0

# check NAME EXIT-CODE STDOUT STDERR: run the program read from stdin with its
# output going to files, and then with stdout going to a pipe
check() {
    cat > "$1.scm"
    "$root/gsc/gsc" -:~~bin="$root/bin",~~lib="$root/lib",~~include="$root/include" \
        -f -target js -exe -o "$1.js" "$1.scm"
    code=0
    node "$1.js" > out 2> err < /dev/null || code=$?
    printf %s "$3" > out.ok
    printf %s "$4" > err.ok
    if [ $code != "$2" ] || ! cmp out.ok out || ! cmp err.ok err; then
        echo "FAILED: $1, exit code $code"
        status=1
    fi
    node "$1.js" 2> /dev/null < /dev/null | cat > out
    if ! cmp out.ok out; then
        echo "FAILED: $1, with a pipe"
        status=1
    fi
}

check end 0 "one
two" "three" <<'SCM'
(display "one\n")
(display "two")
(display "three" (current-error-port))
SCM

check exit 3 "two" "three" <<'SCM'
(display "two")
(display "three" (current-error-port))
(exit 3)
SCM

# more than the buffer of a port and of a pipe
check large 0 "$(printf '%0200000d' 0)END" "" <<'SCM'
(display (make-string 200000 #\0))
(display "END")
SCM

[ $status = 0 ] && echo "end of program tests passed"
exit $status
