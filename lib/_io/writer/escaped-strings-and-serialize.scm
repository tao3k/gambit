
(define-prim (##wr-escaped-string we s special-escape)
  (##wr-ch we special-escape)
  (let loop ((i 0) (j 0) (escape-digit-limit #f))
    (if (##fx< j (##string-length s))
        (let* ((c
                (##string-ref s j))
               (n
                (##char->integer c))
               (ctrl-char?
                (macro-ctrl-char? c))
               (x
                (cond ((or (##char=? c #\\)
                           (##char=? c special-escape))
                       c)
                      ((and ctrl-char?
                            (##assq-cdr c
                                        (macro-readtable-escaped-char-table
                                         (macro-writeenv-readtable we))))
                       =>
                       ##car)
                      (else
                       #f)))
               (j+1
                (##fx+ j 1)))
          (if (if ctrl-char?
                  (macro-readtable-escape-ctrl-chars?
                   (macro-writeenv-readtable we))
                  (or x
                      (macro-gt-max-unescaped-char? we c)
                      (and escape-digit-limit
                           (##fx< n 128)
                           (##not (##char=? c #\#)) ;; avoid treating "#" like "0"
                           (##fx< (##u8vector-ref ##char-to-digit-table n)
                                  escape-digit-limit))))
              (begin
                (##wr-substr we s i j)
                (##wr-ch we #\\)
                (cond (x
                       (##wr-ch we x)
                       (loop j+1 j+1 #f))
                      ((macro-readtable-r7rs-compatible-write?
                        (macro-writeenv-readtable we))
                       (##wr-ch we #\x)
                       (##wr-hex we n #f)
                       (##wr-ch we #\;)
                       (loop j+1 j+1 #f))
                      ((##fx< #xffff n)
                       (##wr-ch we #\U)
                       (##wr-hex we n 8)
                       (loop j+1 j+1 #f))
                      ((##fx< #xff n)
                       (##wr-ch we #\u)
                       (##wr-hex we n 4)
                       (loop j+1 j+1 #f))
                      #; ;; disable \x... escapes on output
                      (#t
                       (##wr-ch we #\x)
                       (##wr-hex we n #f)
                       (loop j+1 j+1 16))
                      (else
                       (##wr-oct we n #f)
                       (loop j+1 j+1 (if (##fx< n 32) 8 #f)))))
              (loop i j+1 #f)))
        (begin
          (##wr-substr we s i j)
          (##wr-ch we special-escape)))))

(define-prim (##reader->open-close we reader default)
  (let ((rt (macro-writeenv-readtable we)))
    (cond ((##eq? (##readtable-char-handler rt #\() reader) '("(" . ")"))
          ((##eq? (##readtable-char-handler rt #\[) reader) '("[" . "]"))
          ((##eq? (##readtable-char-handler rt #\{) reader) '("{" . "}"))
          ((##eq? (##readtable-char-handler rt #\<) reader) '("<" . ">"))
          (else                                             default))))

(define-prim (##head->open-close we head default)
  (let ((rt (macro-writeenv-readtable we)))
    (cond ((##eq? head (macro-readtable-paren-handler rt))   '("(" . ")"))
          ((##eq? head (macro-readtable-bracket-handler rt)) '("[" . "]"))
          ((##eq? head (macro-readtable-brace-handler rt))   '("{" . "}"))
          ((##eq? head (macro-readtable-angle-handler rt))   '("<" . ">"))
          (else                                              default))))

(define-prim (##wr-vector we obj)
  (let* ((std-open-close
          '("#(" . ")"))
         (open-close
          (if (macro-readtable-r6rs-compatible-write?
               (macro-writeenv-readtable we))
              std-open-close
              (##reader->open-close we ##read-vector-or-list std-open-close))))
    (##wr-vector-aux1 we obj (##vector-length obj) ##vector-ref open-close)))

(define-prim (##wr-vector-aux1 we obj len vect-ref open-close)
  (case (macro-writeenv-style we)
    ((mark)
     (if (##wr-mark-begin we obj)
         (begin
           (##wr-vector-aux2 we obj len vect-ref)
           (##wr-mark-end we obj))))
    ((print)
     (##wr-vector-aux2 we obj len vect-ref))
    (else
     (if (##wr-stamp we obj)
         (##wr-vector-aux3 we obj len vect-ref open-close)))))

(define-prim (##wr-vector-aux2 we obj len vect-ref)
  (let ((level
         (macro-writeenv-level we)))
    (if (##fx< level
               (macro-readtable-max-write-level
                (macro-writeenv-readtable we)))
        (begin
          (macro-writeenv-level-set! we (##fx+ level 1))
          (let loop ((i 0))
            (if (##fx< i len)
                (if (##fx< i
                           (macro-readtable-max-write-length
                            (macro-writeenv-readtable we)))
                    (begin
                      (##wr we (vect-ref obj i))
                      (loop (##fx+ i 1))))))
          (macro-writeenv-level-set! we level)))))

(define-prim (##wr-vector-aux3 we obj len vect-ref open-close)

  (define (wr-vect we obj len vect-ref open-close)

    (##wr-str we (##car open-close))

    (let ((level
           (macro-writeenv-level we)))
      (if (##not (##fx< level
                        (macro-readtable-max-write-level
                         (macro-writeenv-readtable we))))
          (##wr-str we "...")
          (let* ((close-parens
                  (macro-writeenv-close-parens we))
                 (new-close-parens
                  (##fx+ close-parens 1)))
            (macro-writeenv-level-set! we (##fx+ level 1))
            (let ((start-col
                   (##shifted-column we)))
              (let loop ((i 0))
                (if (##fx< 0 (macro-writeenv-limit we))
                    (if (##fx< i len)
                        (let ()
                          (if (##fx< 0 i)
                              (case (macro-writeenv-style we)
                                ((pretty-print) (##wr-indent we start-col))
                                (else           (##wr-ch we #\space))))
                          (if (##not (##fx< i
                                            (macro-readtable-max-write-length
                                             (macro-writeenv-readtable we))))
                              (##wr-str we "...")
                              (let ((elem
                                     (vect-ref obj i))
                                    (new-i
                                     (##fx+ i 1)))
                                (macro-writeenv-close-parens-set!
                                 we
                                 (if (##fx= new-i len)
                                     new-close-parens
                                     0))
                                (##wr we elem)
                                (loop new-i))))))))
            (macro-writeenv-level-set! we level)
            (macro-writeenv-close-parens-set! we close-parens))))

    (##wr-str we (##cdr open-close)))

  (if (case (macro-writeenv-style we)
        ((pretty-print)
         (##not (##wr-one-line-pretty-print
                 we
                 obj
                 (lambda (we obj)
                   (wr-vect we obj len vect-ref open-close)))))
        (else
         #t))
      (wr-vect we obj len vect-ref open-close)))

(define-prim (##wr-foreign we obj)
  (case (macro-writeenv-style we)
    ((mark)
     (##wr-mark we obj))
    (else
     (let* ((tags
             (##foreign-tags obj))
            (tag
             (if (##pair? tags) (##car tags) #f))
            (foreign-write-handler-table
             (macro-readtable-foreign-write-handler-table
              (macro-writeenv-readtable we)))
            (handler
             (and foreign-write-handler-table
                  (##table-ref foreign-write-handler-table tag))))
       (if handler
           (handler we obj)
           (##wr-sn* we
                     obj
                     (or tag 'foreign)
                     (lambda (we obj)
                       (##wr-str we " ")
                       (let ((addr (##foreign-address obj)))
                         (if (##number? addr)
                             (begin
                               (##wr-str we "0x")
                               (##wr-str we
                                         (##number->string
                                          (##foreign-address obj)
                                          16)))
                             (##wr-no-display we addr))))))))))

(define-prim (##readtable-foreign-write-handler-register! rt tag proc)
  (##declare (not interrupts-enabled))
  (let ((foreign-write-handler-table
         (or (macro-readtable-foreign-write-handler-table rt)
             (let ((t (##make-table-aux 0 #f #f #f ##eq?)))
               (macro-readtable-foreign-write-handler-table-set! rt t)
               (macro-readtable-foreign-write-handler-table rt)))))
    (if proc
        (##table-set! foreign-write-handler-table tag proc)
        (##table-set! foreign-write-handler-table tag))))

(define-prim (##explode-structure struct)
  (##declare (not interrupts-enabled))
  (let* ((len (##structure-length struct))
         (vect (##make-vector len (##structure-type struct))))
    (let loop ((i (##fx- len 1)))
      (if (##fx< 0 i)
          (begin
            (##vector-set!
             vect
             i
             (##unchecked-structure-ref struct i #f #f))
            (loop (##fx- i 1)))
          vect))))

(define-prim (##implode-structure re fields)
  (##declare (not interrupts-enabled))
  (let* ((len (##vector-length fields))
         (struct (##make-structure (##vector-ref fields 0) len)))
    (let loop ((i (##fx- len 1)))
      (if (##fx< 0 i)
          (begin
            (##unchecked-structure-set!
             struct
             (##vector-ref fields i)
             i
             #f
             #f)
            (loop (##fx- i 1)))
          struct))))

(define-prim (##explode-frame frame)
  (##declare (not interrupts-enabled))
  (let* ((len (##fx+ (##frame-fs frame) 1))
         (vect (##make-vector len)))
    (##vector-set! vect 0 (##frame-ret frame))
    (let loop ((i (##fx- len 1)))
      (if (##fx< 0 i)
          (begin
            (if (##frame-slot-live? frame i)
                (##vector-set!
                 vect
                 i
                 (##frame-ref frame i)))
            (loop (##fx- i 1)))
          vect))))

(define-prim (##implode-frame re fields)
  (##declare (not interrupts-enabled))
  (let* ((len (##vector-length fields))
         (frame (##make-frame (##vector-ref fields 0))))
    (let loop ((i (##fx- len 1)))
      (if (##fx< 0 i)
          (begin
            (##frame-set!
             frame
             i
             (##vector-ref fields i))
            (loop (##fx- i 1)))
          frame))))

(define-prim (##explode-continuation cont)
  (##vector (##continuation-frame cont)
            (##continuation-denv cont)))

(define-prim (##implode-continuation re fields)
  (##make-continuation (##vector-ref fields 0)
                       (##vector-ref fields 1)))

(define-prim (##explode-procedure proc)
  (cond ((##closure? proc)
         (##explode-closure proc))
        (else
         (##explode-subprocedure proc '()))))

(define-prim (##explode-closure closure)
  (let loop ((i (##fx- (##closure-length closure) 1))
             (lst '()))
    (if (##fx< i 1)
        (##explode-subprocedure (##closure-code closure) lst)
        (loop (##fx- i 1)
              (##cons (##closure-ref closure i) lst)))))

(define-prim (##explode-subprocedure subproc lst)
  (let ((parent-name
         (##subprocedure-parent-name subproc)))
    (if parent-name
        (##list->vector
         (##cons parent-name
                 (let ((id (##subprocedure-id subproc)))
                   (if (and (##fx= id 0) (##null? lst))
                       '()
                       (##cons id lst)))))
        '#())))

(define-prim (##implode-procedure re fields)
  (let ((x (##implode-procedure-or-return re fields)))
    (if (##procedure? x)
        x
        #f)))

(define-prim (##implode-procedure-or-return re fields)
  ;;;;; why bother with all these checks if they are incomplete?
  (let ((nb-fields (##vector-length fields)))
    (if (##fx= nb-fields 0)
        #f
        (let ((proc-identifier (##vector-ref fields 0)))
          (if (##symbol? proc-identifier)
              (let* ((var (##make-global-var proc-identifier))
                     (proc (##global-var-primitive-ref var)))
                (if (and (##procedure? proc)
                         (##not (##subprocedure? proc))
                         (##not (##closure? proc)))
                    (if (##fx= nb-fields 1)
                        proc
                        (let ((subproc-id (##vector-ref fields 1)))
                          (if (and (##fixnum? subproc-id)
                                   (##fx< 0 subproc-id))
                              (let ((subproc (##make-subprocedure proc subproc-id)))
                                (if subproc
                                    (let ((nb-closed
                                           (##subprocedure-nb-closed subproc)))
                                      (cond ((##fx= nb-closed -1)
                                             subproc)
                                            ((##fx= nb-closed
                                                    (##fx- nb-fields 2))
                                             (let ((c (##make-closure
                                                       subproc
                                                       nb-closed)))
                                               (let loop ((i nb-closed))
                                                 (if (##fx< i 1)
                                                     c
                                                     (let ((obj
                                                            (##vector-ref
                                                             fields
                                                             (##fx+ i 1))))
                                                       (if (##label-marker? obj)
                                                           (##label-marker-fixup-handler-add!
                                                            re
                                                            obj
                                                            (lambda (resolved-obj)
                                                              (##closure-set! c i resolved-obj)))
                                                           (##closure-set! c i obj))
                                                       (loop (##fx- i 1)))))))
                                            (else
                                             #f)))
                                    #f))
                              #f)))
                    #f))
              #f)))))

;;;;;;;;;;;;;;;;;; FIX THIS:
;;;;> '#0=#procedure(##make-default-entry-hook 2 #0#)
;;;;#0=#procedure(##make-default-entry-hook 2 #(#(source1) #0# (stdin) 262149))

(define-prim (##explode-return ret)
  (##explode-subprocedure ret '()))

(define-prim (##implode-return re fields)
  (let ((x (##implode-procedure-or-return re fields)))
    (if (##return? x)
        x
        #f)))

(define-prim (##wr-opaque we obj explode open-close type name)
  (if (##eq? (macro-readtable-sharing-allowed?
              (macro-writeenv-readtable we))
             'serialize)
      (##wr-serialize we obj explode open-close)
      (##wr-sn we obj type name)))

(define-prim (##wr-serialize we obj explode open-close)
  (case (macro-writeenv-style we)
    ((mark)
     (if (##wr-mark-begin we obj)
         (let ((vect (explode obj)))
           (##wr-vector-aux2
            we
            vect
            (##vector-length vect)
            ##vector-ref)
           (##wr-mark-end we obj))))
    (else
     (if (##wr-stamp we obj)
         (let ((vect (explode obj)))
           (##wr-vector-aux3
            we
            vect
            (##vector-length vect)
            ##vector-ref
            open-close))))))
