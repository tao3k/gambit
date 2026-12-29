#!/bin/sh
# Run from a configured build after make core. The first argument can point
# at a different checkout built with the same experimental collector.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "${1:-$here/..}" && pwd)
if ! grep -q '^#define ___GENERATIONAL_GC 1$' "$root/include/gambit.h"; then
  echo "This test needs a build with --enable-generational-gc" >&2
  exit 1
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/gambit-up-gc.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"
cp "$here/generational-gc.scm" stores.scm
cfg="-:~~bin=$root/bin,~~lib=$root/lib,~~include=$root/include"
export GAMBIT_GC_VERIFY=2
sh "$here/test-nursery.sh" "$root"
# Check the confirmed still count on the very first sweep after a large
# object dies. A second collection would mask a one-round accounting lag.
for limits in m8M m8M,h96M; do
  "$root/gsi/gsi" "$cfg,$limits" -f -e '
    (define holder (make-u8vector 4194304 65))
    (##gc)
    (if (not (= (u8vector-ref holder 0) 65)) (error "lost live vector"))
    (set! holder #f)
    (##gc)'
done

${CC:-cc} -I"$root/include" -I"$here/../lib" "$here/generational-barrier.c" -o barrier
./barrier

run() {
  name=$1
  shift
  if ! GAMBIT_GC_TRACE=1 "$@" 2>"$name.trace"; then
    tail -30 "$name.trace" >&2
    exit 1
  fi
  awk -v mode="$name" '
    /^gc full / { full++ }
    /^gc minor / { minor++ }
    END {
      printf "%s ran %d minor and %d full collections\n", mode, minor, full
      if (minor < 2 || full < 2) exit 1
    }' "$name.trace"
}

run scheduler "$root/gsi/gsi" "$cfg,m8M,n1M" -f "$here/generational-scheduler.scm"
run scheduler-capped "$root/gsi/gsi" "$cfg,m8M,h96M" -f "$here/generational-scheduler.scm"
# Exercise the scheduler-only macro directly, including a slot on a
# different page from the still structure's header.
cp "$here/generational-scheduler-slot.scm" slot.scm
"$root/gsc/gsc" "$cfg" -f -exe -cc-options '-D___GC_SCHEDULER' -o slot slot.scm
run scheduler-slot ./slot -:m8M,n1M,h96M
run interpreted "$root/gsi/gsi" "$cfg,m8M,h48M" -f stores.scm
"$root/gsc/gsc" "$cfg" -f -exe -o stores stores.scm
run automatic ./stores
run native ./stores -:m8M,h48M
"$root/gsc/gsc" "$cfg" -f -dynamic stores.scm
run dynamic "$root/gsi/gsi" "$cfg,m8M,h48M" -f stores.o1

# A broken reserve can collect forever without letting the handler run.
cp "$here/generational-gc-overflow.scm" overflow.scm
"$root/gsc/gsc" "$cfg" -f -exe -o overflow overflow.scm
(ulimit -t 30; "$root/gsi/gsi" "$cfg,m8M,h24M" -f overflow.scm)
(ulimit -t 30; ./overflow -:m8M,h24M)
