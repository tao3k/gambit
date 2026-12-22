#!/bin/sh
# Run from a single-threaded Gambit build on Linux.
set -eu

if ! test -r /proc/self/status || ! command -v taskset >/dev/null; then
    echo "Skipping CPU affinity test (requires Linux and taskset)"
    exit 0
fi

# The shell's parent is gsi. Read both masks before the shell exits.
check_affinity() {
    actual=$(taskset -c "$1" ./gsi/gsi -f -e '
      (exit (shell-command
        "grep -h ^Cpus_allowed_list: /proc/$PPID/status /proc/self/status"))' |
        awk '{print $2}')
    if [ "$actual" != "$(printf '%s\n%s' "$1" "$1")" ]; then
        printf 'Expected %s for gsi and its child, got\n%s\n' "$1" "$actual" >&2
        failed=1
    fi
}

failed=0
allowed=$(awk '/^Cpus_allowed_list:/ {print $2}' /proc/self/status)
check_affinity "$allowed"
# A child must also keep a restriction imposed by the launcher.
check_affinity "${allowed%%[,-]*}"
exit "$failed"
