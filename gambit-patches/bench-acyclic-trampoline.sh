#!/bin/sh
# Measure compile time, peak RSS, object size, and cyclic back-edge absence
# for large multi-host modules under --disable-trust-c-tco with C switch
# dispatch (!___USE_LABEL_VALUES).
#
# Usage:
#   ./gambit-patches/bench-acyclic-trampoline.sh
set -eu

root=$(pwd)
if ! grep -q '^#define ___DONT_TRUST_C_TCO ' "$root/include/config.h"; then
  echo "Run from a Gambit build configured with --disable-trust-c-tco" >&2
  exit 1
fi
if test ! -x "$root/bin/gambuild-C"; then
  echo "Run from a built Gambit source root (missing bin/gambuild-C)" >&2
  exit 1
fi

dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"

uname_s=$(uname -s)
cc=$("$root/bin/gambuild-C" C_COMPILER)
cflags=$("$root/bin/gambuild-C" FLAGS_OBJ)
defs=$("$root/bin/gambuild-C" DEFS_OBJ)

time_obj() {
  label=$1
  out_obj=$2
  shift 2
  tlog="$dir/time_$label.log"
  if test "$uname_s" = Darwin; then
    /usr/bin/time -l "$@" >"$dir/out_$label.log" 2>"$tlog"
    bytes=$(wc -c < "$out_obj" | tr -d ' ')
    awk -v lbl="$label" -v bytes="$bytes" '
      / real / { real=$1; user=$3; sys=$5 }
      /maximum resident set size/ { rss = $1 / 1048576.0 }
      END { printf "%s\treal_s=%s\tuser_s=%s\tsys_s=%s\trss_mib=%.1f\tobj_bytes=%s\n", lbl, real, user, sys, rss, bytes }
    ' "$tlog"
  else
    /usr/bin/time -v "$@" >"$dir/out_$label.log" 2>"$tlog"
    bytes=$(wc -c < "$out_obj" | tr -d ' ')
    awk -F': ' -v lbl="$label" -v bytes="$bytes" '
      /Elapsed \(wall clock\) time/ { real=$2 }
      /User time \(seconds\)/ { user=$2 }
      /System time \(seconds\)/ { sys=$2 }
      /Maximum resident set size \(kbytes\)/ { rss = $2 / 1024.0 }
      END { printf "%s\treal=%s\tuser_s=%s\tsys_s=%s\trss_mib=%.1f\tobj_bytes=%s\n", lbl, real, user, sys, rss, bytes }
    ' "$tlog"
  fi
}

check_acyclic() {
  subdir=$1
  mod=$2
  src="$root/$subdir/$mod.c"
  $cc $cflags $defs -E -I"$root/include" -I"$root/$subdir" \
    -D___LIBRARY -D___PRIMAL -D___NOT_USE_LABEL_VALUES "$src" > "$dir/$mod.i"
  if grep -q 'goto ___jump;' "$dir/$mod.i"; then
    echo "unexpected cyclic goto ___jump back-edge in $subdir/$mod.c" >&2
    exit 1
  fi
  printf "ACYCLIC\t%s/%s.c\tgoto_jump=0\n" "$subdir" "$mod"
}

printf "CONFIG\tcc=%s\tmode=disable-trust-c-tco\n" "$cc"

for pair in "lib:_num" "gsc:_t-univ-2"; do
  subdir=${pair%%:*}
  mod=${pair#*:}
  if test ! -f "$root/$subdir/$mod.c"; then
    continue
  fi
  check_acyclic "$subdir" "$mod"
  time_obj "${subdir}_${mod}_default" "$dir/${mod}_default.o" \
    make -C "$root/$subdir" -W "${mod}.c" "${mod}.o" \
      BUILD_OBJ_OUTPUT_FILENAME_PARAM="$dir/${mod}_default.o" \
      DEFS_OBJ="-D___NOT_USE_LABEL_VALUES"
  time_obj "${subdir}_${mod}_O0" "$dir/${mod}_O0.o" \
    make -C "$root/$subdir" -W "${mod}.c" "${mod}.o" \
      BUILD_OBJ_OUTPUT_FILENAME_PARAM="$dir/${mod}_O0.o" \
      DEFS_OBJ="-O0 -D___NOT_USE_LABEL_VALUES"
done
