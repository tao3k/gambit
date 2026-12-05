(define (codegen-context-fixup-obj-register! cgc obj)
  (let ((objs (codegen-context-fixup-objs cgc)))
    (or (table-ref objs obj #f)
        (let ((len (table-length objs)))
          (table-set! objs obj len)
          len))))

(define (codegen-context-fixup-objs->vector cgc)
  (let* ((len (table-length (codegen-context-fixup-objs cgc)))
         (vect (make-vector len)))
    (for-each (lambda (kv)
                (vector-set! vect (cdr kv) (car kv)))
              (table->list (codegen-context-fixup-objs cgc)))
    vect))

(define (codegen-fixup-generic! cgc width gen-value #!optional (listing #f))
  (let ((lbl (asm-make-label cgc 'fixup)))
    (codegen-context-fixup-locs-add! cgc lbl width)
    (asm-label cgc lbl)
    (asm-at-assembly
     cgc
     (lambda (cgc self)
       (fxarithmetic-shift-right width 3))
     (lambda (cgc self)
       (asm-int-le cgc (gen-value cgc self) width)
       (if listing
           (asm-listing cgc (list "'" listing)))))))

(define (codegen-fixup-lbl! cgc lbl offset relative? width kind #!optional (label-name #f))
  (codegen-fixup-generic!
   cgc
   width
   (lambda (cgc self)
     (fx+ (if relative? 0 1)
          (fx+ (fx* 16 kind)
               (fx* 256
                    (fx- (fx+ (asm-label-pos lbl) offset)
                         self)))))
   (if label-name
       label-name
       #f)))
    ; (asm-label-name lbl))))

(define (codegen-fixup-lbl-late! cgc make-lbl relative? width kind #!optional (label-name #f))
  (codegen-fixup-generic!
   cgc
   width
   (lambda (cgc self)
     (let ((lbl (make-lbl)))
       (if lbl
           (fx+ (if relative? 0 1)
                (fx+ (fx* 16 kind)
                     (fx* 256
                          (fx- (asm-label-pos lbl)
                               self))))
           0)))
   label-name))

(define (codegen-fixup-obj-generic! cgc op obj width kind show-listing)
  (codegen-context-fixup-obj-register! cgc obj)
  (codegen-fixup-generic!
   cgc
   width
   (lambda (cgc self)
     (fx+ op
          (fx+ (fx* 16 kind)
               (fx* 256
                    (codegen-context-fixup-obj-register! cgc obj)))))
   (if show-listing (if (boolean? show-listing) "obj" show-listing) #f)))

(define (codegen-fixup-obj! cgc obj width kind #!optional (show-listing #t))
  (codegen-fixup-obj-generic! cgc 2 obj width kind show-listing))

(define (codegen-fixup-glo! cgc glo-name width kind #!optional (show-listing #t))
  (codegen-fixup-obj-generic! cgc 3 glo-name width kind show-listing))

(define (codegen-fixup-prm! cgc prm-name width kind #!optional (show-listing #t))
  (codegen-fixup-obj-generic! cgc 4 prm-name width kind show-listing))

(define (codegen-fixup-handler! cgc handler-name width kind)
  (codegen-fixup-generic!
   cgc
   width
   (lambda (cgc self)
     (fx+ 5
          (fx+ (fx* 16 kind)
               (fx* 256
                    (c#object-pos-in-list handler-name codegen-fixup-handlers)))))
   (symbol->string handler-name)))

(define codegen-fixup-handlers
  '(___lowlevel_exec))

;;;============================================================================
