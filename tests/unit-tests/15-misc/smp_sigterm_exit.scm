;;; Verify that SIGTERM delivered to an SMP VM with idle worker processors
;;; exits cleanly with EX_SOFTWARE (70 -> waitpid status 17920) instead of
;;; crashing with SIGBUS/SIGSEGV when threadless processors lose ##exiting-box.

(include "#.scm")

(cond-expand
  ((compilation-target js python ruby php java))
  (else
   (if (and (file-exists? "../gsi/gsi")
            (not (equal? (getenv "OS" "") "Windows_NT")))
       (let ((gsi "../gsi/gsi")
             (expr "(begin (write 'ready) (newline) (force-output) (let loop () (thread-sleep! 0.05) (loop)))"))
         (let loop ((i 0))
           (if (< i 5)
               (let ((port
                      (open-process
                       (list path: gsi
                             arguments: (list "-:p4" "-f" "-e" expr)))))
                 (test-equal 'ready (read port))
                 ;; Allow sibling SMP worker processors to park in the idle scheduler.
                 (thread-sleep! 0.05)
                 (test-equal 0 (##os-device-process-signal (##port-device port) 15))
                 ;; Clean ##exit-abruptly exits with EX_SOFTWARE (70 -> 70 << 8 = 17920),
                 ;; never with a crash signal (SIGBUS/SIGSEGV/SIGABRT).
                 (test-equal 17920 (process-status port 30 'running))
                 (close-port port)
                 (loop (+ i 1)))))))))
