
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
