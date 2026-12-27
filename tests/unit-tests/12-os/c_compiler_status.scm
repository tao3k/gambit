;;; gsc must fail when the C compiler or the linker does.

(include "#.scm")

(cond-expand
  ((compilation-target js python ruby php java)) ;; no processes there

  (else

   (define (delete name)
     (if (file-exists? name) (delete-file name)))

   ;; The build scripts and gambit.h of the gsi that runs this test.

   (define options
     (string-append "-:~~bin=" (path-expand "~~bin")
                    ",~~lib=" (path-expand "~~lib")
                    ",~~include=" (path-expand "~~include")))

   (define (gsc . args)
     (let ((port
            (open-process
             (list path: "../gsc/gsc"
                   arguments: (cons options (cons "-f" args))
                   stderr-redirection: #t))))
       (read-line port #f)
       (let ((status (process-status port)))
         (close-port port)
         status)))

   (define (compile source . args)
     (write-file-string "_ccstatus.scm" source)
     (let ((status (apply gsc (append args '("_ccstatus.scm")))))
       (for-each delete
                 '("_ccstatus.scm" "_ccstatus.c" "_ccstatus_.c"
                   "_ccstatus.o1" "_ccstatus.o" "_ccstatus.obj"))
       status))

   (define good "(define (_ccstatus-f x) x)")
   (define bad "(c-declare \"#error this must not compile\")")

   (test-equal 0 (compile good "-o" "_ccstatus.o1"))
   (test-assert (not (= 0 (compile bad "-o" "_ccstatus.o1"))))
   (test-assert (not (= 0 (compile bad "-obj"))))
   (test-assert (not (= 0 (compile bad "-exe" "-o" "_ccstatus.exe"))))))
