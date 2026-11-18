;;; A native child has an observable exit status even when it owns no ports.
(c-declare "
#include <unistd.h>
#include <signal.h>
typedef ___SCMOBJ (*fork_proc)(void (*)(void *), void *);
static void child (void *context) {
  int code = *(int*)context;
  if (code < 0) for (;;) pause ();
  _exit (code);
}")

(define fork-child
  (c-lambda ((pointer void) int) scheme-object
    "___result = ((fork_proc)___arg1) (child, &___arg2);
     if (!___FIXNUMP(___result)) ___EXT(___release_scmobj)(___result);"))

(define (kill-child dev)
  (##os-device-process-signal dev ((c-lambda () int "___result = SIGKILL;"))))

(define (check-child code expected)
  (let* ((dev (fork-child (##os-device-process-fork-function) code))
         (event (##make-io-condvar-for-event dev)))
    (if (< code 0) (kill-child dev))
    (let wait ()
      (let ((status (##os-device-process-status dev)))
        (cond ((not status) (##wait-for-io! event #t) (wait))
              ((not (= status expected)) (error "unexpected child status" status))
              ((not (= (kill-child dev) 0)) (error "signal after exit failed")))))
    (foreign-release! dev)))

(check-child 23 (* 23 256))
(check-child -1 ((c-lambda () int "___result = SIGKILL;")))
