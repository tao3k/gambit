#!/bin/sh
# Run from a Gambit build directory after `make bootstrap`.
# A raw device whose descriptor went back to the caller must not close it.
set -eu
gsc=${GSC:-./gsc/gsc}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cat > "$work/release.scm" <<'SCM'
(##include "~~lib/_gambit#.scm")
(c-declare #<<c-end
#include <fcntl.h>
#include <stdlib.h>
#include <unistd.h>

static int fds[2];
static int released_fd, kept_fd;

static void check_at_exit (void)
{
  if (fcntl (released_fd, F_GETFD) == -1)
    _exit (3);
  if (fcntl (kept_fd, F_GETFD) != -1)
    _exit (4);
}
c-end
)

(define open-pipe (c-lambda () int "___return(pipe (fds));"))
(define pipe-end (c-lambda (int) int "___return(fds[___arg1]);"))
(define fd-open? (c-lambda (int) bool "___return(fcntl (___arg1, F_GETFD) != -1);"))
(define close-fd (c-lambda (int) int "close"))
(define dup2-fd (c-lambda (int int) int "dup2"))
(define transfer (c-lambda (int int) bool #<<c-end
char c = 'x';
___return(write (___arg2, &c, 1) == 1 && read (___arg1, &c, 1) == 1 && c == 'x');
c-end
))

(define (new-pipe)
  (if (##fx= (open-pipe) 0)
      (cons (pipe-end 0) (pipe-end 1))
      (error "cannot make a pipe")))

;; Open a device for fd, give its descriptor back to us when release?,
;; and drop the device.
(define (drop-device fd direction release?)
  (let* ((flags (##make-psettings direction '() '()
                                  (lambda () (error "bad settings"))
                                  ##psettings->device-flags))
         (dev (##os-device-open-raw-from-fd fd flags)))
    (if (##fixnum? dev)
        (error "cannot open a raw device" dev))
    (if release?
        (let ((e (##os-device-release-fd! dev)))
          (if (##not (##eq? e 0))
              (error "##os-device-release-fd! failed" e))))
    #f))

(define (collect)
  (##gc)
  (##gc))

(define (check what ok)
  (if (##not ok)
      (begin
        (display "FAIL: ")
        (display what)
        (newline)
        (exit 1))))

(for-each
 (lambda (direction)
   ;; a device that keeps its descriptor closes it when it is collected
   (let ((p (new-pipe)))
     (drop-device (car p) direction #f)
     (collect)
     (check (list "collected device closes its fd" direction)
            (##not (fd-open? (car p))))
     (close-fd (cdr p)))

   ;; a released one leaves the open descriptor alone
   (let ((p (new-pipe)))
     (drop-device (car p) direction #t)
     (collect)
     (check (list "released fd stays open" direction) (fd-open? (car p)))
     (check (list "released fd transfers" direction)
            (transfer (car p) (cdr p)))
     (close-fd (car p))
     (close-fd (cdr p)))

   ;; and the descriptor that reuses its number: the other pipe is made
   ;; while both ends are open, so neither of its ends has that number
   (let* ((p (new-pipe))
          (q (new-pipe)))
     (drop-device (car p) direction #t)
     (close-fd (car p))
     (check (list "dup2 onto the released number" direction)
            (##fx= (dup2-fd (car q) (car p)) (car p)))
     (close-fd (car q))
     (close-fd (cdr p))
     (collect)
     (check (list "reused fd stays open" direction) (fd-open? (car p)))
     (check (list "reused fd transfers" direction)
            (transfer (car p) (cdr q)))
     (close-fd (car p))
     (close-fd (cdr q))))
 '(1 2 3))

;; The cleanup of the devices at exit closes the descriptor of a device
;; that is still reachable, but not one that was released.
(define kept-devices
  (map (lambda (release?)
         (let* ((p (new-pipe))
                (flags (##make-psettings 1 '() '()
                                         (lambda () (error "bad settings"))
                                         ##psettings->device-flags))
                (dev (##os-device-open-raw-from-fd (car p) flags)))
           (if release? (##os-device-release-fd! dev))
           (cons dev (car p))))
       '(#t #f)))

(check "the check at exit is registered"
       ((c-lambda (int int) bool #<<c-end
released_fd = ___arg1;
kept_fd = ___arg2;
___return(atexit (check_at_exit) == 0);
c-end
)
        (cdr (car kept-devices))
        (cdr (cadr kept-devices))))
SCM

"$gsc" -f -exe -o "$work/release" "$work/release.scm"
status=0
"$work/release" -:dq || status=$?
case $status in
  0) ;;
  3) echo "FAIL: the cleanup at exit closed a released fd"; exit 1 ;;
  4) echo "FAIL: the check at exit ran before the cleanup of the devices"; exit 1 ;;
  *) exit $status ;;
esac
