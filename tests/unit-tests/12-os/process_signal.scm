;;; ##os-device-process-signal returns 0 or a negated errno.

(include "#.scm")

(cond-expand
  ((compilation-target js python ruby php java)) ;; no processes there

  (else

   (define script "_procsignal.scm")

   (define (start seconds)
     (let ((port
            (open-process
             (list path: "../gsi/gsi"
                   arguments: (list "-f" script (number->string seconds))))))
       (test-equal 'ready (read port))
       port))

   (define (signal port signo)
     (##os-device-process-signal (##port-device port) signo))

   (write-file-string
    script
    "#! gsi
     (write 'ready) (newline) (force-output)
     (thread-sleep! (string->number (cadr (command-line)))) (exit 3)")

   ;; 0 only checks the process, and a bad signal doesn't end it

   (let ((port (start 60)))
     (test-equal 0 (signal port 0))
     (test-assert (< (signal port 9999) 0))
     (test-equal 'running (process-status port .5 'running))

     ;; SIGKILL, with the status that waitpid gives

     (test-equal 0 (signal port 9))
     (test-equal 9 (process-status port 30 'running))

     ;; it has ended, which isn't an error

     (test-equal 0 (signal port 0))
     (test-equal 0 (signal port 9))
     (test-equal 9 (process-status port))
     (close-port port))

   ;; SIGTERM, more than once

   (let ((port (start 60)))
     (test-equal 0 (signal port 15))
     (test-equal 0 (signal port 15))
     (test-assert (not (memv (process-status port 30 'running)
                             '(running 0 768))))
     (close-port port))

   ;; the exit code of a process that ends by itself

   (let ((port (start 0)))
     (test-equal 768 (process-status port 30 'running))
     (test-equal 0 (signal port 9))
     (test-equal 768 (process-status port))
     (close-port port))

   (delete-file script)))
