
(define (targ-link-aux
          extension?
          filename
          name
          supply-modules
          demand-modules
          all-mods-and-flags
          old-mods-and-flags
          new-mods-and-flags
          old-sym-rsrc
          old-key-rsrc
          old-glo-rsrc
          sym-rsrc
          key-rsrc
          glo-rsrc
          linkfile-meta-info
          warnings?)

  (if warnings?
      (begin
        (targ-validate-rsrc glo-rsrc)
        (targ-validate-modules supply-modules demand-modules)))

  (let* ((old-sym-glo-rsrc
          (targ-union-rsrc old-sym-rsrc old-glo-rsrc))
         (new-sym-glo-rsrc
           (targ-difference-rsrc
             (targ-union-rsrc sym-rsrc glo-rsrc)
             old-sym-glo-rsrc))
         (new-key-rsrc
           (targ-difference-rsrc
             key-rsrc
             old-key-rsrc)))

    (targ-start-dump
     filename
     name
     supply-modules
     demand-modules
     all-mods-and-flags
     sym-rsrc
     key-rsrc
     glo-rsrc
     linkfile-meta-info)

    (targ-dump-module-info
     name
     name
     #t
     extension?
     linkfile-meta-info)

    (targ-display "#include \"gambit.h\"")
    (targ-line)

    (targ-dump-linkfile old-mods-and-flags new-mods-and-flags)
    (targ-dump-sym-key-glo-link
      old-sym-glo-rsrc
      old-key-rsrc
      new-sym-glo-rsrc
      new-key-rsrc)
    (targ-end-dump)))

(define (targ-dump-linkfile old-mods-and-flags new-mods-and-flags)
  (targ-dump-section "BEGIN_OLD_LNK" "END_OLD_LNK" #f old-mods-and-flags
    (lambda (i x)
      (targ-code* (list "DEF_OLD_LNK" (targ-linker-id (car x))))))
  (targ-dump-section "BEGIN_NEW_LNK" "END_NEW_LNK" #f new-mods-and-flags
    (lambda (i x)
      (targ-code* (list "DEF_NEW_LNK" (targ-linker-id (car x))))))
  (targ-dump-section "BEGIN_LNK" "END_LNK" #t (append old-mods-and-flags new-mods-and-flags)
    (lambda (i x)
      (targ-code* (list (if (cond ((assq 'preload (cdr x)) => cdr)
                                  (else #t))
                            "DEF_LNK"
                            "DEF_LNK_NOPRELOAD")
                        (targ-linker-id (car x)))))))

(define (targ-start-dump
         filename
         name
         supply-modules
         demand-modules
         mods-and-flags
         sym-rsrc
         key-rsrc
         glo-rsrc
         meta-info)

  (set! targ-port (open-output-file-preserving-case filename))
  (set! targ-line-size 0)
  (set! targ-line-number 1)
  (set! targ-filename filename)
  (set! targ-current-line-number 1)
  (set! targ-current-filename filename)
  (set! targ-source-line-number #f)
  (set! targ-source-filename #f)
  (set! targ-in-macro-definition? #f)

  (targ-display targ-generated-c-file-first-line)
  (targ-line)

  (targ-display "; File: ")
  (targ-display-c-string (path-strip-directory filename))
  (targ-display ", produced by Gambit ")
  (targ-display (compiler-version-string))
  (targ-line)

  (targ-display "(")
  (targ-line)

  (targ-display (compiler-version))
  (targ-line)

  (write-returning-len-without-read-macros (list (target-name targ-target))
                                           targ-port)
  (targ-line)

  (write-returning-len-without-read-macros name
                                           targ-port)
  (targ-line)

  (write-returning-len-without-read-macros supply-modules
                                           targ-port)
  (targ-line)

  (write-returning-len-without-read-macros demand-modules
                                           targ-port)
  (targ-line)

  (write-returning-len-without-read-macros mods-and-flags
                                           targ-port)
  (targ-line)

  (targ-write-rsrc-names 'symbols
                         sym-rsrc)

  (targ-write-rsrc-names 'keywords
                         key-rsrc)

  (targ-write-rsrc-names 'globals-s-d
                         (keep targ-rsrc-supplied-and-demanded? glo-rsrc))

  (targ-write-rsrc-names 'globals-s-nd
                         (keep targ-rsrc-supplied-and-not-demanded? glo-rsrc))

  (targ-write-rsrc-names 'globals-ns
                         (keep targ-rsrc-not-supplied? glo-rsrc))

  (targ-display "( ")
  (targ-write-escaped 'meta-info)
  (targ-line)
  (let loop1 ((lst meta-info))
    (if (pair? lst)
        (let* ((key-attribs (car lst))
               (key (car key-attribs))
               (attribs (cdr key-attribs)))
          (targ-display "(")
          (write-returning-len-without-read-macros key targ-port)
          (if (not (or (pair? attribs) (null? attribs)))
              (begin
                (targ-display " .")
                (set! attribs (list attribs))))
          (targ-line)
          (let loop2 ((attribs attribs))
            (if (pair? attribs)
                (let ((attrib (car attribs)))
                  (targ-display " ")
                  (targ-write-escaped key)
                  (write-returning-len-without-read-macros attrib targ-port)
                  (targ-line)
                  (loop2 (cdr attribs)))))
          (targ-display ")")
          (targ-line)
          (loop1 (cdr lst)))))
  (targ-display ") ")
  (targ-write-escaped 'meta-info)
  (targ-line)

  (targ-display ")")
  (targ-line)

  (targ-display "#else")
  (targ-line))

(define (targ-end-dump)
  (targ-line)
  (targ-display "#endif")
  (targ-line)
  (close-output-port targ-port)
  (set! targ-port #f)
  (set! targ-filename #f)
  (set! targ-current-filename #f)
  (set! targ-source-filename #f))

(define (targ-sort lst ->string)
  (sort-list
    lst
    (lambda (x y)
      (string<? (->string (car x)) (->string (car y))))))

(define (targ-write-rsrc-names marker lst)
  (targ-display "( ")
  (targ-write-escaped marker)
  (targ-line)
  (for-each
    (lambda (r)
      (let ((name (targ-rsrc-name r)))
        (write-returning-len-without-read-macros name targ-port)
        (targ-line)))
    lst)
  (targ-display ") ")
  (targ-write-escaped marker)
  (targ-line))

(define (targ-write-escaped obj)
  ;; writes obj so that it can't be part of valid C code (even in a
  ;; C string or mutliline C comment)
  (targ-display "#|*/\"*/\"")
  (write-returning-len-without-read-macros obj targ-port)
  (targ-display "|#"))

