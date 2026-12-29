;;; Characters above #\uffff are one character in the arguments, the
;;; environment and the paths of all systems.

(include "#.scm")

(cond-expand
  ((compilation-target js python ruby php java)) ;; no processes there

  (else

   (define windows?
     (let ((x (getenv "SystemRoot" #f))) (and x #t)))

   ;; the characters are made here so that the encoding of this file has no role

   (define face (string (integer->char #x1f600)))
   (define last-one (string (integer->char #x10ffff)))
   (define euro (string (integer->char #x20ac)))
   (define mixed (string-append "a" face euro (string (integer->char #x20000)) "z"))

   (define (codes str) (map char->integer (string->list str)))

   (define script "_above_bmp.scm")

   (write-file-string
    script
    (string-append
     "#! gsi\n"
     "(define (codes str) (map char->integer (string->list str)))\n"
     "(write (list (map codes (cdr (command-line)))\n"
     "             (codes (getenv \"ABOVE_BMP\" \"\"))\n"
     "             (codes (path-expand \"~~above\"))\n"
     "             (map codes (##get-module-search-order))))\n"
     "(exit 0)"))

   ;; the process gets its arguments, its environment and an option of the
   ;; runtime system

   (define (run options env args)
     (let* ((port
             (open-process
              (list path: "../gsi/gsi"
                    arguments: (append options (list "-f" script) args)
                    environment: env)))
            (result (read port)))
       (close-port port)
       (process-status port)
       result))

   ;; on Unix the arguments are UTF-8 when LANG says so, and the environment
   ;; always has one character for each byte

   (define (environment value)
     (cons "LANG=C.UTF-8"
           (let loop ((lst (##os-environ)))
             (cond ((null? lst)
                    (if value (list (string-append "ABOVE_BMP=" value)) '()))
                   ((and (>= (string-length (car lst)) 5)
                         (string=? (substring (car lst) 0 5) "LANG="))
                    (loop (cdr lst)))
                   (else (cons (car lst) (loop (cdr lst))))))))

   (define value (if windows? mixed "x"))

   (define option (string-append "~~above=/" face "/"))

   (define (above-dir result) ;; without the slashes and the drive
     (let loop ((lst (caddr result)))
       (cond ((null? lst) '())
             ((> (car lst) 127) (cons (car lst) (loop (cdr lst))))
             (else (loop (cdr lst))))))

   ;; the lower 16 bits of the character in the second one are 0

   (define args
     (list face
           (string #\x (integer->char #x10000) #\y)
           euro
           last-one
           mixed))

   (define result
     (run (list (string-append "-:" option ",search=" face))
          (environment value)
          args))

   (test-equal (map codes args) (car result))
   (test-equal (codes value) (cadr result))
   (test-equal (codes face) (above-dir result))
   (test-equal #t (and (member (codes face) (cadddr result)) #t))

   (if windows?
       (test-equal (codes face)
                   (above-dir
                    (run '()
                         (cons (string-append "GAMBOPT=" option)
                               (environment value))
                         '()))))

   ;; the environment of this process

   (if windows?
       (begin
         (setenv "ABOVE_BMP" mixed)
         (test-equal (codes mixed) (codes (getenv "ABOVE_BMP" "")))
         (setenv mixed "1")
         (test-equal "1" (getenv mixed #f))
         (setenv mixed)
         (test-equal #f (getenv mixed #f))
         (setenv "ABOVE_BMP")))

   ;; files

   (define dir (string-append "_above" face))
   (define file1 (string-append face "1"))
   (define file2 (string-append mixed "2"))

   (define (in-dir name) (string-append dir "/" name))

   (create-directory dir)
   (write-file-string (in-dir file1) "contents")
   (test-equal (list (codes file1)) (map codes (directory-files dir)))
   (test-equal "contents" (read-file-string (in-dir (car (directory-files dir)))))
   (rename-file (in-dir file1) (in-dir file2))
   (test-equal #f (file-exists? (in-dir file1)))
   (test-equal (list (codes file2)) (map codes (directory-files dir)))
   (copy-file (in-dir file2) (in-dir file1))
   (test-equal 8 (file-size (in-dir file1)))
   (delete-file (in-dir file1))

   (parameterize ((current-directory dir))
     (test-equal "contents" (read-file-string file2))
     (test-equal (codes dir)
                 (codes (path-strip-directory
                         (path-strip-trailing-directory-separator (current-directory))))))

   (delete-file (in-dir file2))
   (delete-directory dir)

   ;; Windows accepts a surrogate without its pair, which is not a character

   (if windows?
       (let ((lone (##string #\a (##integer->char #xd83d) #\b)))
         (test-error os-exception? (setenv "ABOVE_BMP" lone))
         (test-error os-exception? (read-file-string lone))
         (test-error os-exception?
                     (open-process (list path: "../gsi/gsi" arguments: (list lone))))))

   (delete-file script)))
