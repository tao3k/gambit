;;; rename-file replaces a file unless its third argument is #f, also while the
;;; file is open.

(include "#.scm")

(cond-expand
  ((compilation-target js python ruby php java)) ;; other file systems

  (else

   (define source "_rename_source")
   (define target "_rename_target")
   (define dir "_rename_dir")

   (define (error? thunk)
     (with-exception-catcher (lambda (e) #t) (lambda () (thunk) #f)))

   (write-file-string source "new")
   (write-file-string target "old")

   ;; not replaced with #f

   (test-equal #t (error? (lambda () (rename-file source target #f))))
   (test-equal "new" (read-file-string source))
   (test-equal "old" (read-file-string target))

   ;; replaced by default; a reader keeps the file that it opened

   (define port (open-input-file target))

   (rename-file source target)
   (test-equal #f (file-exists? source))
   (test-equal "new" (read-file-string target))
   (test-equal "old" (read-line port #f))

   ;; and again with #t, with both readers

   (define port2 (open-input-file target))

   (write-file-string source "newer")
   (rename-file source target #t)
   (test-equal "newer" (read-file-string target))
   (test-equal "new" (read-line port2 #f))
   (close-port port)
   (close-port port2)
   (test-equal "newer" (read-file-string target))

   ;; a file to a new name, to itself, and in another directory

   (rename-file target source #t)
   (rename-file source source #t)
   (test-equal "newer" (read-file-string source))
   (create-directory dir)
   (write-file-string (string-append dir "/f") "old")
   (rename-file source (string-append dir "/f") #t)
   (test-equal "newer" (read-file-string (string-append dir "/f")))

   ;; a directory isn't replaced with a file, and nothing is lost

   (write-file-string source "new")
   (test-equal #t (error? (lambda () (rename-file source dir #t))))
   (test-equal "new" (read-file-string source))
   (test-equal "newer" (read-file-string (string-append dir "/f")))

   ;; the source has to exist, and the target stays

   (delete-file source)
   (test-equal #t (error? (lambda () (rename-file source (string-append dir "/f") #t))))
   (test-equal "newer" (read-file-string (string-append dir "/f")))

   (delete-file (string-append dir "/f"))
   (write-file-string source "new")
   (test-equal #t (error? (lambda () (rename-file source dir #t)))) ;; also when empty
   (delete-file source)
   (delete-directory dir)))
