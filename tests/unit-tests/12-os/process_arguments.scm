;;; A process gets its arguments unchanged.

(include "#.scm")

(cond-expand
  ((compilation-target js python ruby php java)) ;; no processes there

  (else

   (define script "_procargs.scm")

   (define (pass . args)
     (let* ((port
             (open-process
              (list path: "../gsi/gsi"
                    arguments: (cons "-f" (cons script args)))))
            (result (read port)))
       (close-port port)
       (process-status port)
       result))

   (define-macro (test-args . args)
     `(test-equal '(,@args) (pass ,@args)))

   ;; #! makes it a script, which gets the arguments

   (write-file-string script "#! gsi\n(write (cdr (command-line))) (exit 0)")

   (test-args)
   (test-args "a" "b")
   (test-args "")
   (test-args "" "a" "" "" "b" "")
   (test-args " " "a b" " a" "a ")
   (test-args "\t" "a\tb" "a\nb")
   (test-args "\"" "\"a b\"" "a\"b" "\"\"")
   (test-args "\\" "a\\" "a b\\" "a b\\\\" "\\\\a\\b c\\")
   (test-args "\\\"" "a\\\\\"b" "a\\b\\\\c")
   (test-args "%PATH%" "^&|<>" "'a b'")

   (delete-file script)))
