#!/bin/sh
# POSIX, single processor. Run with the select or poll scheduler.
# Share a single empty pipe so this test also works with a low fd limit.
set -eu
gsi=${GSI:-./gsi/gsi}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkfifo "$work/fifo"
# Keep the writer open to prevent EOF until we deliberately write a byte.
FIFO="$work/fifo" "$gsi" -f -e '
  (define n 10000)
  (define input (##os-device-open-raw-from-fd 3 16))
  (define main (current-thread))
  (define writing? #f)
  (define (reader)
    (let ((cv (##make-io-condvar-for-reading input)))
      (thread-send main (quote started))
      (##wait-for-io! cv #t)
      writing?))
  (define threads
    (let loop ((i 0) (ts (quote ())))
      (if (= i n) ts
          (loop (+ i 1) (cons (thread-start! (make-thread reader)) ts)))))
  (do ((i 0 (+ i 1))) ((= i n)) (thread-receive))
  (thread-sleep! 0.1)
  (set! writing? #t)
  (call-with-output-file (getenv "FIFO") (lambda (p) (display "x" p)))
  (let ((limit (seconds->time (+ 5 (time->seconds (current-time))))))
    (for-each
     (lambda (t)
       (unless (thread-join! t limit #f)
         (display "waiter woke early or failed to wake after the write\n")
         (exit 1)))
     threads))' 3<>"$work/fifo"
