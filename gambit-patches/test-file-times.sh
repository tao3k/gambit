#!/bin/sh
# Run from a Gambit build on a filesystem with subsecond timestamps.
set -eu
gsi=${GSI:-./gsi/gsi}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
FILE="$work/file" "$gsi" -f -e '
  (define path (getenv "FILE"))
  (write-file-string path "same size")
  (define (check-times atime mtime)
    (file-last-access-and-modification-times-set!
     path (seconds->time atime) (seconds->time mtime))
    (let ((info (file-info path)))
      (unless (and (= atime (time->seconds (file-info-last-access-time info)))
                   (= mtime (time->seconds (file-info-last-modification-time info)))
                   (= mtime (time->seconds (file-last-modification-time path))))
        (display "file-info lost the fractional part of a timestamp\n")
        (exit 1))))
  (check-times 1700000000.25 1700000000.5)
  (check-times 1700000000.5 1700000000.75)'
