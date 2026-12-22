(cond-expand
 (enable-sharp-dot

  (define (##read-sharp-dot re next start-pos)
    (if (not (macro-readtable-eval-allowed? (macro-readenv-readtable re)))
        (begin
          (##raise-datum-parsing-exception 'invalid-token re)
          (##read-datum-or-label-or-none-or-dot re)) ;; skip error
        (begin
          (macro-read-next-char-or-eof re) ;; skip char after #\#
          (let* ((expr
                  (##read-expr-from-port
                   (macro-readenv-port re)))
                 (val
                  (##eval expr)))
            (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
            (macro-readenv-wrap re val))))))

 (else))

(define-prim (##read-sharp-less re next start-pos)

  (define (eof)
    (##raise-datum-parsing-exception 'incomplete-form-eof-reached re))

  (define (invalid-token)
    (##raise-datum-parsing-exception 'invalid-token re))

  (macro-read-next-char-or-eof re) ;; skip char after #\#
  (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
  (if (macro-readtable-here-strings-allowed?
       (macro-readenv-readtable re))
      (let ((separator (macro-read-next-char-or-eof re)))
        (cond ((not (char? separator))
               (eof))
              ((char=? separator #\<)
               ;; Multiline SCSH here string of the form
               ;; #<<END
               ;; hello world
               ;; END
               (let ((tag
                      (##read-line (macro-readenv-port re) #\newline #t (##greatest-fixnum))))
                 (let loop ((lines-rev '()))
                   (let ((line
                          (##read-line (macro-readenv-port re) #\newline #t (##greatest-fixnum))))
                     (if (string? line)
                         (if (string=? line tag)
                             (let* ((str
                                     (##string-concatenate (##reverse lines-rev)))
                                    (len
                                     (string-length str)))
                               (if (< 0 len)
                                   (##string-shrink! str (- len 1)))
                               (macro-readenv-wrap re str))
                             (loop (cons line lines-rev)))
                         (eof))))))
              ((eq? (macro-readtable-here-strings-allowed?
                     (macro-readenv-readtable re))
                    #t)
               ;; Delimited here string of the form #<|foo|
               (let ((str
                      (##read-line (macro-readenv-port re) separator #t (##greatest-fixnum))))
                 (if (string? str)
                     (let ((len (string-length str)))
                       (if (and (< 0 len)
                                (char=? (string-ref str (- len 1)) separator))
                           (begin
                             (##string-shrink! str (- len 1))
                             (macro-readenv-wrap re str))
                           (eof)))
                     (eof))))
              ((invalid-token))))
      (invalid-token)))

(define (##read-sharp-digit re next start-pos)
  (let ((old-pos (macro-readenv-filepos re)))
    (macro-read-next-char-or-eof re) ;; skip char after #\#
    (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
    (let ((s (##build-decimal-integer re next 2)))
      (string-set! s 0 #\0)
      (let* ((n (string->number s 10))
             (c (macro-peek-next-char-or-eof re)))
        (cond ((or (and (not (eqv? c #\#))
                        (not (eqv? c #\=)))
                   (not (macro-readtable-sharing-allowed?
                         (macro-readenv-readtable re))))
               (##wrap-op1* re
                            start-pos
                            (macro-readtable-sharp-num-keyword
                             (macro-readenv-readtable re))
                            n))
              ((eqv? c #\#)
               (macro-read-next-char-or-eof re) ;; skip #\#
               (##label-marker-reference re n))
              (else
               (macro-read-next-char-or-eof re) ;; skip #\=
               (let ((obj (##read-datum-or-label re)))
                 (if (##label-marker? obj)
                     (begin
                       (##raise-datum-parsing-exception
                        'illegal-label-definition
                        re
                        n)
                       (##void))
                     (let ((uobj (macro-readenv-unwrap re obj)))
                       (##label-marker-define re n uobj)
                       obj)))))))))

(define (##wrap re pos datum)
  (let ((old-pos (macro-readenv-filepos re)))
    (macro-readenv-filepos-set! re pos)
    (let ((x (macro-readenv-wrap re datum)))
      (macro-readenv-filepos-set! re old-pos) ;; restore pos
      x)))

(define (##wrap-op re pos op args)
  (let loop ((lst args))
    (if (pair? lst)
        (let ((arg (car lst)))
          (if (##label-marker? arg)
              (##label-marker-fixup-handler-add!
               re
               arg
               (lambda (resolved-obj)
                 (set-car! lst resolved-obj))))
          (loop (cdr lst)))))
  (##wrap re pos (cons (##wrap re pos op) args)))

(define (##wrap-op0 re pos op)
  (##wrap-op re pos op '()))

(define (##wrap-op1 re pos op arg1)
  (##wrap-op re pos op (list arg1)))

(define (##wrap-op1* re pos op arg1)
  (##wrap-op re pos op (list (##wrap re pos arg1))))

(define (##wrap-op2 re pos op arg1 arg2)
  (##wrap-op re pos op (list arg1 arg2)))

(define (##wrap-op3 re pos op arg1 arg2 arg3)
  (##wrap-op re pos op (list arg1 arg2 arg3)))

(define (##wrap-op4 re pos op arg1 arg2 arg3 arg4)
  (##wrap-op re pos op (list arg1 arg2 arg3 arg4)))

(define (##read-sharp-other re next start-pos)
  (let ((old-pos (macro-readenv-filepos re)))
    (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
    (let* ((s
            (##build-delimited-string re #\# 1))
           (num
            (string->number s 10)))
      (if num

          (macro-readenv-wrap re num)

          (let ()

            (define (build-vect re kind)
              (let ((c (macro-read-next-char-or-eof re)))
                (if (eqv? c #\()
                    (macro-readenv-wrap re (##build-vector re kind start-pos #\)))
                    (begin
                      (##raise-datum-parsing-exception 'open-paren-expected re)
                      (macro-readenv-filepos-set! re old-pos) ;; restore pos
                      (##read-datum-or-label-or-none-or-dot re))))) ;; skip error

            (define (deserialize re implode)
              (let ((c (macro-read-next-char-or-eof re)))
                (if (eqv? c #\()
                    (let* ((old-wrapper (macro-readenv-wrapper re))
                           (old-unwrapper (macro-readenv-unwrapper re)))
                      (macro-readenv-wrapper-set! re (lambda (re x) x))
                      (macro-readenv-unwrapper-set! re (lambda (re x) x))
                      (let* ((fields
                              (##build-vector re 'deserialize start-pos #\)))
                             (obj
                              (implode re fields)))
                        (macro-readenv-wrapper-set! re old-wrapper)
                        (macro-readenv-unwrapper-set! re old-unwrapper)
                        (if obj
                            (macro-readenv-wrap re obj)
                            (begin
                              (##raise-datum-parsing-exception 'deserialization-error re)
                              (macro-readenv-filepos-set! re old-pos) ;; restore pos
                              (##read-datum-or-label-or-none-or-dot re))))) ;; skip error
                    (begin
                      (##raise-datum-parsing-exception 'open-paren-expected re)
                      (macro-readenv-filepos-set! re old-pos) ;; restore pos
                      (##read-datum-or-label-or-none-or-dot re))))) ;; skip error

            (cond ((or ;;(##read-string=? re s "#f")
                    (string-ci=? s "#F")
                    (and (macro-readtable-r7rs-compatible-read?
                          (macro-readenv-readtable re))
                         (string-ci=? s "#FALSE")))
                   (macro-readenv-wrap re (false-obj)))
                  ((or ;;(##read-string=? re s "#t")
                    (string-ci=? s "#T")
                    (and (macro-readtable-r7rs-compatible-read?
                          (macro-readenv-readtable re))
                         (string-ci=? s "#TRUE")))
                   (macro-readenv-wrap re #t))
                  ((##read-string=? re s "#u8")
                   (build-vect re 'u8vector))
                  ((macro-if-s8vector (##read-string=? re s "#s8") #f)
                   (build-vect re 's8vector))
                  ((macro-if-u16vector (##read-string=? re s "#u16") #f)
                   (build-vect re 'u16vector))
                  ((macro-if-s16vector (##read-string=? re s "#s16") #f)
                   (build-vect re 's16vector))
                  ((macro-if-u32vector (##read-string=? re s "#u32") #f)
                   (build-vect re 'u32vector))
                  ((macro-if-s32vector (##read-string=? re s "#s32") #f)
                   (build-vect re 's32vector))
                  ((macro-if-u64vector (##read-string=? re s "#u64") #f)
                   (build-vect re 'u64vector))
                  ((macro-if-s64vector (##read-string=? re s "#s64") #f)
                   (build-vect re 's64vector))
                  ((macro-if-f32vector (##read-string=? re s "#f32") #f)
                   (build-vect re 'f32vector))
                  ((##read-string=? re s "#f64")
                   (build-vect re 'f64vector))
                  ((##read-string=? re s "#structure")
                   (deserialize re ##implode-structure))
                  ((##read-string=? re s "#gc-hash-table")
                   (deserialize re ##implode-gc-hash-table))
                  ((##read-string=? re s "#frame")
                   (deserialize re ##implode-frame))
                  ((##read-string=? re s "#continuation")
                   (deserialize re ##implode-continuation))
                  ((##read-string=? re s "#procedure")
                   (deserialize re ##implode-procedure))
                  ((##read-string=? re s "#return")
                   (deserialize re ##implode-return))
                  ((##read-string=? re s "#promise")
                   (deserialize re ##implode-promise))
                  ((##read-string=? re s "#absent")
                   (##wrap re
                           start-pos
                           (macro-absent-obj)))
                  (else
                   (let ((sharp-seq-keyword
                          (macro-readtable-sharp-seq-keyword
                           (macro-readenv-readtable re))))
                     (if (and sharp-seq-keyword
                              (##read-string=? re s "#"))
                         (##wrap-op1* re
                                      start-pos
                                      sharp-seq-keyword
                                      0)
                         (begin
                           (##raise-datum-parsing-exception 'invalid-token re)
                           (macro-readenv-filepos-set! re old-pos) ;; restore pos
                           (##read-datum-or-label-or-none-or-dot re))))))))))) ;; skip error

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##read-whitespace re c)
  (macro-read-next-char-or-eof re) ;; skip whitespace character
  (##read-datum-or-label-or-none-or-dot re)) ;; read what follows whitespace

(define (##read-single-line-comment re c)
  (##skip-single-line-comment "" re) ;; skip comment
  (##read-datum-or-label-or-none-or-dot re)) ;; read what follows comment

(define (##read-escaped-string re c)
  (let ((start-pos (##readenv-current-filepos re)))
    (macro-read-next-char-or-eof re) ;; skip #\"
    (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
    (let ((str (##build-escaped-string-up-to re c)))
      (macro-readenv-wrap re str))))

(define (##read-quotation re c)
  (let* ((old-pos (macro-readenv-filepos re))
         (start-pos (##readenv-current-filepos re)))
    (macro-read-next-char-or-eof re) ;; skip #\' or #\` or #\,
    (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
    (let ((keyword
           (cond ((eqv? c #\,)
                  (let ((after-comma (macro-peek-next-char-or-eof re)))
                    (if (eqv? after-comma #\@)
                        (begin
                          (macro-read-next-char-or-eof re) ;; skip #\@
                          (macro-readtable-unquote-splicing-keyword
                           (macro-readenv-readtable re)))
                        (macro-readtable-unquote-keyword
                         (macro-readenv-readtable re)))))
                 ((eqv? c #\`)
                  (macro-readtable-quasiquote-keyword
                   (macro-readenv-readtable re)))
                 (else
                  (macro-readtable-quote-keyword
                   (macro-readenv-readtable re))))))
      (##build-read-macro re start-pos old-pos keyword))))

(define (##closing-parenthesis-for c)
  (cond ((char=? c #\[) #\])
        ((char=? c #\{) #\})
        ((char=? c #\<) #\>)
        (else           #\))))

(define (##read-vector-or-list re c)
  (if (macro-readtable-r6rs-compatible-read?
       (macro-readenv-readtable re))
      (##read-list re c)
      (##read-vector re c)))

(define (##read-list re c)
  (let ((start-pos (##readenv-current-filepos re)))
    (macro-read-next-char-or-eof re) ;; skip #\( or #\[ or #\{ or #\<
    (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
    (let* ((close (##closing-parenthesis-for c))
           (lst (##build-list re #t start-pos close)))

      (define (prefix keyword)
        (macro-readenv-wrap
         re
         (if (##procedure? keyword)
             (keyword re lst)
             (cons (macro-readenv-wrap re keyword) lst))))

      (cond ((and (char=? c #\[)
                  (macro-readtable-bracket-handler
                   (macro-readenv-readtable re)))
             =>
             prefix)
            ((and (char=? c #\{)
                  (macro-readtable-brace-handler
                   (macro-readenv-readtable re)))
             =>
             prefix)
            ((and (char=? c #\<)
                  (macro-readtable-angle-handler
                   (macro-readenv-readtable re)))
             =>
             prefix)
            ((macro-readtable-paren-handler
              (macro-readenv-readtable re))
             =>
             prefix)
            (else
             (macro-readenv-wrap re lst))))))

(define (##read-vector re c)
  (let ((start-pos (##readenv-current-filepos re)))
    (macro-read-next-char-or-eof re) ;; skip #\( or #\[ or #\{ or #\<
    (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
    (let* ((close (##closing-parenthesis-for c))
           (v (##build-vector re 'vector start-pos close)))
      (macro-readenv-wrap re v))))

(define (##read-other re c)
  (##read-list re c))

(define (##read-none re c)
  (##none-marker))

(define (##read-illegal re c)
  (let* ((old-pos (macro-readenv-filepos re))
         (start-pos (##readenv-current-filepos re)))
    (macro-read-next-char-or-eof re) ;; skip illegal character
    (macro-readenv-filepos-set! re start-pos) ;; set pos to illegal char
    (##raise-datum-parsing-exception 'illegal-character re c)
    (macro-readenv-filepos-set! re old-pos) ;; restore pos
    (##read-datum-or-label-or-none-or-dot re))) ;; skip error

(define (##read-dot re c)
  (let ((start-pos (##readenv-current-filepos re)))
    (macro-read-next-char-or-eof re) ;; skip #\.
    (let ((next (macro-peek-next-char-or-eof re)))
      (if (or (not (char? next))
              (##readtable-char-delimiter? (macro-readenv-readtable re) next))
          (##dot-marker)
          (begin
            (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
            (let ((obj (##build-delimited-number/keyword/symbol re c #t)))
              (macro-readenv-wrap re obj)))))))

(define (##read-number/keyword/symbol re c)
  (let ((start-pos (##readenv-current-filepos re)))
    (macro-read-next-char-or-eof re) ;; skip "c"
    (if (and (char=? c #\@)
             (eq? (macro-readenv-script-line re) #t) ;; script allowed?
             (eqv? start-pos 0) ;; at start of file
             (eqv? (macro-peek-next-char-or-eof re) #\;))
        (begin
          (macro-read-next-char-or-eof re) ;; skip #\;
          (##read-script-line re "")
          (##script-marker))
        (begin
          (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
          (let ((obj (##build-delimited-number/keyword/symbol re c #t)))
            (macro-readenv-wrap re obj))))))

(define (##read-assoc-string=? re x lst)
  (let loop ((lst lst))
    (if (pair? lst)
        (let ((couple (car lst)))
          (let ((y (car couple)))
            (if (##read-string=? re x y)
                couple
                (loop (cdr lst)))))
        #f)))

(define (##read-string=? re str1 str2)
  (let ((case-conversion?
         (macro-readenv-case-conversion? re)))
    (if case-conversion?
        (string-ci=? str1 str2)
        (string=? str1 str2))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; Scheme infix extension (SIX) parser.

(define (##read-six re c)
  (let ((start-pos (##readenv-current-filepos re)))
    (macro-read-next-char-or-eof re) ;; skip backslash
    (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
    (let ((datum
           (let ((autosemi? #t)
                 (allow-eof? #f))
             (##read-six-datum-or-eof re autosemi? allow-eof?))))
      (##wrap-op1 re
                  start-pos
                  'six.infix
                  datum))))

(define (##read-six-datum-or-eof re autosemi? allow-eof?)

  (##define-macro (define-six-token name . params)
    `(define ,name
       '#(,@params)))

  (##define-macro (define-six-op
                    name
                    precedence
                    associativity
                    . scheme-names)
    `(define-six-token ,name
       ,(+ (* precedence 2) (if (eq? associativity 'lr) 0 1))
       ,@scheme-names))

  (define (op? x)
    (and (vector? x)
         (< 1 (vector-length x))))

  (define (precedence op)
    (quotient (vector-ref op 0) 2))

  (define (left-to-right? op)
    (= (modulo (vector-ref op 0) 2) 0))

  (define (binary-or-ternary? op)
    (vector-ref op 1))

  (define (ternary? tok)
    (cond ((eq? tok op.?)
           |op.:|)
          (else
           #f)))

  (define (unary-prefix? op)
    (and (< 2 (vector-length op))
         (vector-ref op 2)))

  (define (unary-postfix? op)
    (and (< 3 (vector-length op))
         (vector-ref op 3)))

  (define-six-token |token.(|    -1)
  (define-six-token |token.)|    -2)
  (define-six-token |token.->|   -3)
  (define-six-token |token..|    -4)
  (define-six-token |token...|   -5)
  (define-six-token |token.;|    -6)
  (define-six-token |token.[|    -7)
  (define-six-token |token.\\|   -8)
  (define-six-token |token.]|    -9)
  (define-six-token |token.{|    -10)
  (define-six-token |token.}|    -11)
  (define-six-token |token.`|    -12)
  (define-six-token |token.#|    -13)
  (define-six-token |token.;-auto| -14)
  (define-six-token |token.=>|   -15)
  (define-six-token |token.?.|   -16)

  (define-six-op op.async  0  rl #f             six.asyncx       )
  (define-six-op op.!      2  rl six.x!y        six.!x           )
  (define-six-op op.**     2  rl six.x**y       six.**x          )
  (define-six-op op.++     2  rl #f             six.++x six.x++  )
  (define-six-op op.--     2  rl #f             six.--x six.x--  )
  (define-six-op op.~      2  rl #f             six.~x           )
  (define-six-op op.await  2  rl #f             six.awaitx       )
  (define-six-op op.typeof 2  rl #f             six.typeofx      )
  (define-six-op op.void   2  rl #f             six.voidx        )
  (define-six-op op.delete 2  rl #f             six.deletex      )
  (define-six-op op.%      3  lr six.x%y                         )
  (define-six-op op.*      3  lr six.x*y        six.*x           )
  (define-six-op op.@      3  lr six.x@y                         )
  (define-six-op op./      3  lr six.x/y                         )
  (define-six-op op.//     3  lr six.x//y                        )
  (define-six-op op.+      4  lr six.x+y        six.+x           )
  (define-six-op op.-      4  lr six.x-y        six.-x           )
  (define-six-op op.<<     5  lr six.x<<y                        )
  (define-six-op op.>>     5  lr six.x>>y                        )
  (define-six-op op.>>>    5  lr six.x>>>y                       )
  (define-six-op op.<      6  lr six.x<y                         )
  (define-six-op op.<=     6  lr six.x<=y                        )
  (define-six-op op.>      6  lr six.x>y                         )
  (define-six-op op.>=     6  lr six.x>=y                        )
  (define-six-op op.in     6  lr six.xiny                        )
  (define-six-op op.is     6  lr six.xisy                        )
  (define-six-op op.instanceof 6 lr six.xinstanceofy             )
  (define-six-op op.!=     7  lr six.x!=y                        )
  (define-six-op op.==     7  lr six.x==y                        )
  (define-six-op op.!==    7  lr six.x!==y                       )
  (define-six-op op.===    7  lr six.x===y                       )
  (define-six-op op.&      8  lr six.x&y        six.&x           )
  (define-six-op op.^      9  lr six.x^y                         )
  (define-six-op |op.\||   10 lr |six.x\|y|                      )
  (define-six-op op.&&     11 lr six.x&&y                        )
  (define-six-op |op.\|\|| 12 lr |six.x\|\|y|                    )
  (define-six-op op.??     12 lr six.x??y                        )
  (define-six-op op.not    13 rl #f             six.notx         )
  (define-six-op op.and    14 lr six.xandy                       )
  (define-six-op op.or     15 lr six.xory                        )
  (define-six-op op.?      16 rl six.x?y:z                       )
  (define-six-op |op.:|    17 rl six.x:y                         )
  (define-six-op op.%=     18 rl six.x%=y                        )
  (define-six-op op.&=     18 rl six.x&=y                        )
  (define-six-op op.**=    18 rl six.x**=y                       )
  (define-six-op op.*=     18 rl six.x*=y                        )
  (define-six-op op.@=     18 rl six.x@=y                        )
  (define-six-op op.+=     18 rl six.x+=y                        )
  (define-six-op op.-=     18 rl six.x-=y                        )
  (define-six-op op.//=    18 rl six.x//=y                       )
  (define-six-op op./=     18 rl six.x/=y                        )
  (define-six-op op.<<=    18 rl six.x<<=y                       )
  (define-six-op op.=      18 rl six.x=y                         )
  (define-six-op op.>>>=   18 rl six.x>>>=y                      )
  (define-six-op op.>>=    18 rl six.x>>=y                       )
  (define-six-op op.^=     18 rl six.x^=y                        )
  (define-six-op |op.\|=|  18 rl |six.x\|=y|                     )
  (define-six-op op.:=     19 rl six.x:=y                        )
  (define-six-op op.yield  20 rl #f             six.yieldx       )
  (define-six-op |op.,|    21 lr |six.x,y|  );;;;;;;;;;;;;;;;  |six.,x|         )
  (define-six-op op.:-     22 rl six.x:-y                        )

  (define max-precedence 22)

  (define (identifier-op? ident)
    (or (identifier-unary-op? ident)
        (identifier-binary-op? ident)))

  (define (identifier-unary-op? ident)
    (cond ((eq? ident 'not)    op.not)
          ((eq? ident 'async)  op.async)
          ((eq? ident 'await)  op.await)
          ((eq? ident 'yield)  op.yield)
          ((eq? ident 'typeof) op.typeof)
          ((eq? ident 'void)   op.void)
          ((eq? ident 'delete) op.delete)
          (else                #f)))

  (define (identifier-binary-op? ident)
    (cond ((eq? ident 'in)         op.in)
          ((eq? ident 'is)         op.is)
          ((eq? ident 'or)         op.or)
          ((eq? ident 'and)        op.and)
          ((eq? ident 'instanceof) op.instanceof)
          (else                    #f)))

  (define (decimal-digit? c)
    (and (not (char<? c #\0)) (not (char<? #\9 c))))

  (define (alphabetic? c)
    (or (and (not (char<? c #\a)) (not (char<? #\z c)))
        (and (not (char<? c #\A)) (not (char<? #\Z c)))))

  (define (identifier-starter? c)
    (or (char=? c #\_)
        (char=? c #\$)
        (alphabetic? c)))

  (define (eat-either re char1 char2)
    (let ((next (macro-peek-next-char-or-eof re)))
      (if (and (char? next)
               (or (char=? next char1)
                   (char=? next char2)))
          (begin
            (macro-read-next-char-or-eof re) ;; skip "next"
            #t)
          #f)))

  (define (parse-number re c1 c2)
    (let ((str
           (let loop ((i 2) (state (if (char=? c1 #\.) 1 0)))
             (let ((next (macro-peek-next-char-or-eof re)))
               (if (or (not (char? next))
                       (not (or (decimal-digit? next)
                                (and (= state 0)
                                     (char=? next #\.))
                                (and (< state 2)
                                     (or (char=? next #\e)
                                         (char=? next #\E)))
                                (and (= state 2)
                                     (or (char=? next #\+)
                                         (char=? next #\-))))))
                   (let ((str (make-string i c2)))
                     ;; handle C number suffixes
                     (let* ((suff-l (eat-either re #\l #\L))
                            (suff-u (and (= state 0)
                                         (eat-either re #\u #\U)))
                            (suff-l2 (and (not suff-l)
                                          suff-u
                                          (eat-either re #\l #\L)))
                            (suff-f (and (> state 0)
                                         (not suff-l)
                                         (not suff-u)
                                         (eat-either re #\f #\F))))
                       str))
                   (begin
                     (macro-read-next-char-or-eof re) ;; skip "next"
                     (let ((s
                            (loop (+ i 1)
                                  (if (or (= state 2)
                                          (not (decimal-digit? next)))
                                      (+ state 1)
                                      state))))
                       (string-set! s i next)
                       s)))))))
      (string-set! str 0 c1)
      (let ((last (string-ref str (- (string-length str) 1))))
        (if (or (char=? last #\.) (decimal-digit? last))
            (string->number str)
            (begin
              (invalid-infix-syntax-number re)
              (macro-inexact-+0))))))

  (define (parse-character re c)
    (let ((str
           (##build-escaped-string-up-to re c)))
      (if (= (string-length str) 1)
          (string-ref str 0)
          (begin
            (invalid-infix-syntax-character re)
            #\nul))))

  (define (parse-identifier re c)
    (let ((str
           (let loop ((i 1))
             (let ((next (macro-peek-next-char-or-eof re)))
               (if (or (not (char? next))
                       (not (or (identifier-starter? next)
                                (decimal-digit? next))))
                   (make-string i c)
                   (begin
                     (macro-read-next-char-or-eof re) ;; skip "next"
                     (let ((s (loop (+ i 1))))
                       (string-set! s i next)
                       s)))))))
      (string->symbol-object str)))

  ;; A token that was read with the one before it, as in "a?.5:b", which
  ;; is "a ? .5 : b": the number after "?" is read to tell it from "?.".
  (define pending-token #f)

  (define (parse-token re autosemi?)
    (let ((tok pending-token))
      (if tok
          (begin
            (set! pending-token #f)
            tok)
          (parse-token-starting-with re autosemi? (macro-peek-next-char-or-eof re)))))

  (define (parse-token-starting-with re autosemi? c)
    (cond ((not (char? c))
           (if autosemi?
               |token.;-auto|
               (##none-marker)))
          ((eq? (##readtable-char-handler (macro-readenv-readtable re) c)
                ##read-whitespace)
           (if autosemi?
               |token.;-auto|
               (begin
                 (macro-read-next-char-or-eof re) ;; skip whitespace character
                 (parse-token re autosemi?))))
          ((and autosemi?
                (or (char=? c #\})
                    (char=? c #\))
                    (char=? c #\])))
           |token.;-auto|)
          (else
           (let ((start-pos (##readenv-current-filepos re)))

             (macro-readenv-filepos-set! re start-pos) ;; restore pos
             (macro-read-next-char-or-eof re) ;; skip c

             (cond ((or (char=? c #\+)
                        (char=? c #\-)
                        (char=? c #\*)
                        (char=? c #\@)
                        (char=? c #\/)
                        (char=? c #\%)
                        (char=? c #\!)
                        (char=? c #\~)
                        (char=? c #\&)
                        (char=? c #\|)
                        (char=? c #\^)
                        (char=? c #\<)
                        (char=? c #\>)
                        (char=? c #\=)
                        (char=? c #\{)
                        (char=? c #\})
                        (char=? c #\()
                        (char=? c #\))
                        (char=? c #\[)
                        (char=? c #\])
                        (char=? c #\;)
                        (char=? c #\,)
                        (char=? c #\:)
                        (char=? c #\.)
                        (char=? c #\?)
                        (char=? c #\\)
                        (char=? c #\")
                        (char=? c #\')
                        (char=? c #\`)
                        (char=? c #\#)
                        (decimal-digit? c)
                        (identifier-starter? c))

                    (let ((next (macro-peek-next-char-or-eof re)))
                      (let ((x (if (char? next) next #\space)))

                        (define (token tok)
                          tok)

                        (define (token-skip-char tok)
                          (macro-read-next-char-or-eof re) ;; skip last
                          (token tok))

                        (cond ((char=? c #\+)
                               (cond ((char=? x #\+)
                                      (token-skip-char op.++))
                                     ((char=? x #\=)
                                      (token-skip-char op.+=))
                                     (else
                                      (token op.+))))
                              ((char=? c #\-)
                               (cond ((char=? x #\-)
                                      (token-skip-char op.--))
                                     ((char=? x #\=)
                                      (token-skip-char op.-=))
                                     ((char=? x #\>)
                                      (token-skip-char |token.->|))
                                     (else
                                      (token op.-))))
                              ((char=? c #\*)
                               (cond ((char=? x #\*)
                                      (macro-read-next-char-or-eof re);;skip #\*
                                      (if (eqv? (macro-peek-next-char-or-eof re)
                                                #\=)
                                          (token-skip-char op.**=)
                                          (token op.**)))
                                     ((char=? x #\=)
                                      (token-skip-char op.*=))
                                     (else
                                      (token op.*))))
                              ((char=? c #\/)
                               (cond ((char=? x #\*)
                                      (macro-read-next-char-or-eof re);;skip #\*
                                      (##skip-extended-comment re #\/ x x #\/)
                                      (parse-token re autosemi?))
                                     ((char=? x #\/)
                                      (macro-read-next-char-or-eof re);;skip #\/
                                      (if (eqv? (macro-peek-next-char-or-eof re)
                                                #\=)
                                          (token-skip-char op.//=)
                                          (token op.//)))
                                     ((char=? x #\=)
                                      (token-skip-char op./=))
                                     (else
                                      (token op./))))
                              ((char=? c #\%)
                               (cond ((char=? x #\=)
                                      (token-skip-char op.%=))
                                     (else
                                      (token op.%))))
                              ((char=? c #\@)
                               (cond ((char=? x #\=)
                                      (token-skip-char op.@=))
                                     (else
                                      (token op.@))))
                              ((char=? c #\!)
                               (cond ((char=? x #\=)
                                      (macro-read-next-char-or-eof re);;skip #\=
                                      (let ((next2
                                             (macro-peek-next-char-or-eof re)))
                                        (let ((x2 (if (char? next2)
                                                      next2
                                                      #\space)))
                                          (cond ((char=? x2 #\=)
                                                 (token-skip-char op.!==))
                                                (else
                                                 (token op.!=))))))
                                     (else
                                      (token op.!))))
                              ((char=? c #\~)
                               (token op.~))
                              ((char=? c #\&)
                               (cond ((char=? x #\&)
                                      (token-skip-char op.&&))
                                     ((char=? x #\=)
                                      (token-skip-char op.&=))
                                     (else
                                      (token op.&))))
                              ((char=? c #\|)
                               (cond ((char=? x #\|)
                                      (token-skip-char |op.\|\||))
                                     ((char=? x #\=)
                                      (token-skip-char |op.\|=|))
                                     (else
                                      (token |op.\||))))
                              ((char=? c #\^)
                               (cond ((char=? x #\=)
                                      (token-skip-char op.^=))
                                     (else
                                      (token op.^))))
                              ((char=? c #\<)
                               (cond ((char=? x #\<)
                                      (macro-read-next-char-or-eof re);;skip #\<
                                      (let ((next2
                                             (macro-peek-next-char-or-eof re)))
                                        (let ((x2 (if (char? next2)
                                                      next2
                                                      #\space)))
                                          (cond ((char=? x2 #\=)
                                                 (token-skip-char op.<<=))
                                                (else
                                                 (token op.<<))))))
                                     ((char=? x #\=)
                                      (token-skip-char op.<=))
                                     (else
                                      (token op.<))))
                              ((char=? c #\>)
                               (cond ((char=? x #\>)
                                      (macro-read-next-char-or-eof re);;skip #\>
                                      (let ((next2
                                             (macro-peek-next-char-or-eof re)))
                                        (let ((x2 (if (char? next2)
                                                      next2
                                                      #\space)))
                                          (cond ((char=? x2 #\>)
                                                 (macro-read-next-char-or-eof re);;skip #\>
                                                 (let ((next3
                                                        (macro-peek-next-char-or-eof re)))
                                                   (let ((x3 (if (char? next3)
                                                                 next3
                                                                 #\space)))
                                                     (cond ((char=? x3 #\=)
                                                            (token-skip-char op.>>>=))
                                                           (else
                                                            (token op.>>>))))))
                                                ((char=? x2 #\=)
                                                 (token-skip-char op.>>=))
                                                (else
                                                 (token op.>>))))))
                                     ((char=? x #\=)
                                      (token-skip-char op.>=))
                                     (else
                                      (token op.>))))
                              ((char=? c #\=)
                               (cond ((char=? x #\=)
                                      (macro-read-next-char-or-eof re);;skip #\=
                                      (let ((next2
                                             (macro-peek-next-char-or-eof re)))
                                        (let ((x2 (if (char? next2)
                                                      next2
                                                      #\space)))
                                          (cond ((char=? x2 #\=)
                                                 (token-skip-char op.===))
                                                (else
                                                 (token op.==))))))
                                     ((char=? x #\>)
                                      (token-skip-char |token.=>|))
                                     (else
                                      (token op.=))))
                              ((char=? c #\{)
                               (token |token.{|))
                              ((char=? c #\})
                               (token |token.}|))
                              ((char=? c #\()
                               (token |token.(|))
                              ((char=? c #\))
                               (token |token.)|))
                              ((char=? c #\[)
                               (token |token.[|))
                              ((char=? c #\])
                               (token |token.]|))
                              ((char=? c #\;)
                               (token |token.;|))
                              ((char=? c #\,)
                               (token |op.,|))
                              ((char=? c #\:)
                               (cond ((char=? x #\=)
                                      (token-skip-char op.:=))
                                     ((char=? x #\-)
                                      ;; In the C syntax "1?2:-3" is
                                      ;; parsed as "1 ? 2 : -3".  In
                                      ;; order to support the ":-"
                                      ;; operator cleanly, the source
                                      ;; code must have whitespace
                                      ;; between the ":" and "-",
                                      ;; otherwise it will be parsed as
                                      ;; "1 ? 2 :- 3" (which is a
                                      ;; syntax error).
                                      (token-skip-char op.:-))
                                     (else
                                      (token |op.:|))))
                              ((char=? c #\.)
                               (cond ((decimal-digit? x)
                                      (macro-read-next-char-or-eof re) ;; skip x
                                      (token (parse-number re c x)))
                                     ((char=? x #\.)
                                      (macro-read-next-char-or-eof re);;skip #\.
                                      (if (eqv? (macro-peek-next-char-or-eof re)
                                                #\.)
                                          (token-skip-char |token...|) ;; spread
                                          (token |token...|)))
                                     (else
                                      (token |token..|))))
                              ((char=? c #\?)
                               (cond ((char=? x #\?)
                                      (token-skip-char op.??))
                                     ((char=? x #\.)
                                      (macro-read-next-char-or-eof re);;skip #\.
                                      (let ((d (macro-peek-next-char-or-eof re)))
                                        (if (and (char? d) (decimal-digit? d))
                                            (begin
                                              ;; "?" then a number, not "?."
                                              (macro-read-next-char-or-eof re)
                                              (set! pending-token
                                                    (parse-number re #\. d))
                                              (token op.?))
                                            (token |token.?.|))))
                                     (else
                                      (token op.?))))
                              ((char=? c #\\)
                               (token |token.\\|))
                              ((or (char=? c #\") (char=? c #\'))
                               (token (##build-escaped-string-up-to re c)))
;;                              ((char=? c #\')
;;                               (token (parse-character re c)))
                              ((char=? c #\`)
                               (token |token.`|))
                              ((char=? c #\#)
                               (if (and (eq? (macro-readenv-script-line re) #t) ;; script allowed?
                                        (eqv? start-pos 0) ;; at start of file
                                        (char=? x #\!))
                                   (begin
                                     (macro-read-next-char-or-eof re);;skip #\!
                                     (##read-script-line re "")
                                     (##script-marker))
                                   (token |token.#|)))
                              ((decimal-digit? c)
                               (token (parse-number re #\0 c)))
                              (else
                               (token (parse-identifier re c)))))))

                   ((char=? c #\@)
                    (if (and (eq? (macro-readenv-script-line re) #t) ;; script allowed?
                             (eqv? start-pos 0) ;; at start of file
                             (eqv? (macro-peek-next-char-or-eof re) #\;))
                        (begin
                          (macro-read-next-char-or-eof re);;skip #\;
                          (##read-script-line re "")
                          (##script-marker))
                        (##none-marker)))

                   (else
                    (##none-marker)))))))

  (define (get-token re autosemi? maybe-tok)
    (or maybe-tok (parse-token re autosemi?)))

  (define (get-token-no-autosemi re maybe-tok)
    (get-token re #f maybe-tok))

  (define (expect re autosemi? maybe-tok expected)
    (let ((tok (get-token re autosemi? maybe-tok)))
      (if (or (eq? tok expected)
              (and (eq? tok |token.;-auto|)
                   (eq? expected |token.;|)))
          #f
          (begin
            (invalid-infix-syntax re)
            tok))))

  (define (expect-no-autosemi re maybe-tok expected)
    (expect re #f maybe-tok expected))

  (define (expect-and-get-token re autosemi? maybe-tok expected)
    (get-token re
               autosemi?
               (expect re autosemi? maybe-tok expected)))

  (define (read-arguments-tail re autosemi? maybe-tok cont)
    (let* ((autosemi? #f) ;; in (...) explicit semicolons are required
           (tok (get-token-no-autosemi re maybe-tok)))
      (if (eq? tok |token.)|)
          (cont re
                #f
                '())
          (let loop ((re re) (tok tok) (args '()))
            (cond ((expression-starter? re tok)
                   (read-expression
                    re
                    autosemi?
                    tok
                    max-precedence
                    'no-comma
                    (lambda (re maybe-tok expr)
                      (let ((new-args (cons expr args)))
                        (let ((tok (get-token re autosemi? maybe-tok)))
                          (cond ((eq? tok |op.,|)
                                 (loop re
                                       (get-token re autosemi? #f)
                                       new-args))
                                (else
                                 (cont re
                                       (expect re autosemi? tok |token.)|)
                                       (reverse new-args)))))))))
                  (else
                   (invalid-infix-syntax re)
                   (cont re
                         tok
                         (reverse args))))))))

  (define (read-list re autosemi? maybe-tok start-pos cont)
    (let loop ((re re) (maybe-tok maybe-tok) (first? #t) (cont cont))
      (let ((tok (get-token re autosemi? maybe-tok)))
        (cond ((expression-starter? re tok)
               (read-expression
                re
                autosemi?
                tok
                max-precedence
                'no-comma-and-no-bar
                (lambda (re maybe-tok expr1)
                  (let ((tok (get-token re autosemi? maybe-tok)))
                    (cond ((eq? tok |op.,|)
                           (loop re
                                 #f
                                 #f
                                 (lambda (re maybe-tok expr2)
                                   (cont re
                                         maybe-tok
                                         (##wrap-op2 re
                                                     start-pos
                                                     'six.list
                                                     expr1
                                                     expr2)))))
                          ((eq? tok |op.\||)
                           (read-expression
                            re
                            autosemi?
                            #f
                            max-precedence
                            #f
                            (lambda (re maybe-tok expr2)
                              (cont re
                                    (expect re autosemi? maybe-tok |token.]|)
                                    (##wrap-op2 re
                                                start-pos
                                                'six.cons
                                                expr1
                                                expr2)))))
                          (else
                           (cont re
                                 (expect re autosemi? tok |token.]|)
                                 (##wrap-op2 re
                                             start-pos
                                             'six.list
                                             expr1
                                             (##wrap-op0 re
                                                         start-pos
                                                         'six.null)))))))))
              (else
               (cont re
                     (expect re autosemi? tok |token.]|)
                     (##wrap-op0 re
                                 start-pos
                                 'six.null)))))))

  (define (expression-starter? re tok)
    ;; this function must be kept in sync with "read-expression"
    (or (eq? tok op.**)
        (eq? tok op.*)
        (eq? tok op.+)
        (eq? tok op.-)
        (eq? tok op.&)
        (eq? tok op.!)
        (eq? tok op.++)
        (eq? tok op.--)
        (eq? tok op.~)
        (eq? tok op./) ;; a regular expression
        (eq? tok op./=)
        (eq? tok |token...|) ;; a spread
        (primary-starter? re tok)))

  (define (primary-starter? re tok)
    (or (eq? tok |token.(|)
        (eq? tok |token.[|)
        (eq? tok |token.{|) ;; an object
        (eq? tok |token.\\|)
        (eq? tok |token.`|)
        (eq? tok |token.#|)
        (symbol? tok) ;; catches "not", "function", "await", etc tokens
        (string? tok)
        (char? tok)
        (complex? tok)
        (pair? tok)
        (six-type? re tok)))

  (define (read-imports re autosemi? start-pos tok cont)
    (let loop ((re re) (tok tok) (rev-imports '()))
      (read-expression
       re
       #t ;; autosemi? = #t will cause end of expression at space
       tok
       max-precedence
       'no-comma ;; comma is used to separate imports
       (lambda (re maybe-tok expr1)
         (let ((maybe-tok
                (get-token-unless-whitespace-to-eol re maybe-tok)))

           (define (next re maybe-tok rev-imports)
             (if (eq? maybe-tok |op.,|)
                 (loop re
                       #f
                       rev-imports)
                 (cont re
                       maybe-tok
                       (reverse rev-imports))))

           (if (eq? maybe-tok 'as)
               (read-expression
                re
                #t ;; autosemi? = #t will cause end of expression at space
                (get-token re #f #f)
                max-precedence
                'no-comma ;; comma is used to separate imports
                (lambda (re maybe-tok expr2)
                  (let ((maybe-tok
                         (get-token-unless-whitespace-to-eol re maybe-tok)))
                    (next re
                          maybe-tok
                          (cons (##wrap-op2 re
                                            start-pos
                                            'six.xasy
                                            expr1
                                            expr2)
                                rev-imports)))))
               (next re
                     maybe-tok
                     (cons expr1
                           rev-imports))))))))

  (define (read-expression re autosemi? maybe-tok level restriction cont)
    (let* ((tok
            (get-token-no-autosemi re maybe-tok))
           (start-pos
            (macro-readenv-filepos re)))

      (cond ((let ((op (or (and (op? tok) tok)
                           (identifier-unary-op? tok))))
               (and op
                    (= (precedence op) level)
                    (unary-prefix? op)))
             =>
             (lambda (scheme-name)
               (let ((tok2 (get-token-no-autosemi re #f)))
                 (if (and (or (eq? tok |op.!|)
                              (identifier-unary-op? tok))
                          (not (expression-starter? re tok2)))
                     (cont re
                           tok2
                           (if (eq? tok |op.!|)
                               (##wrap-op0 re
                                           start-pos
                                           'six.!)
                               (wrap-identifier re start-pos tok)))
                     (read-expression
                      re
                      autosemi?
                      tok2
                      level
                      restriction
                      (lambda (re maybe-tok expr)
                        (cont re
                              maybe-tok
                              (##wrap-op1 re
                                          start-pos
                                          scheme-name
                                          expr))))))))

            ((< 0 level)
             (read-expression
              re
              autosemi?
              tok
              (- level 1)
              restriction
              (lambda (re maybe-tok expr1)
                (let ((tok (get-token re autosemi? maybe-tok)))
                  (if (= level 1)
                      (let loop ((re re)
                                 (last-tok tok)
                                 (last-expr1 expr1))
                        (cond ((and (op? last-tok)
                                    (unary-postfix? last-tok))
                               =>
                               (lambda (scheme-name)
                                 (loop re
                                       (get-token re autosemi? #f)
                                       (##wrap-op1 re
                                                   start-pos
                                                   scheme-name
                                                   last-expr1))))
                              ((eq? last-tok |token.(|)
                               (read-arguments-tail
                                re
                                autosemi?
                                #f
                                (lambda (re maybe-tok args)
                                  (loop re
                                        (get-token re autosemi? maybe-tok)
                                        (##wrap-op re
                                                   start-pos
                                                   'six.call
                                                   (cons last-expr1
                                                         args))))))
                              ((eq? last-tok |token.[|)
                               (read-expression
                                re
                                (let ((autosemi? #f)) ;; semicolons required
                                  autosemi?)
                                #f
                                max-precedence
                                #f
                                (lambda (re maybe-tok expr2)
                                  (loop re
                                        (expect-and-get-token
                                         re
                                         autosemi?
                                         maybe-tok
                                         |token.]|)
                                        (##wrap-op2 re
                                                    start-pos
                                                    'six.index
                                                    last-expr1
                                                    expr2)))))
                              ((or (eq? last-tok |token.->|)
                                   (eq? last-tok |token..|))
                               (let ((next
                                      (macro-peek-next-char-or-eof re)))
                                 (if (or (not (eq? last-tok |token..|))
                                         (and (char? next)
                                              (or (identifier-starter? next)
                                                  (char=? next #\\))))
                                     (read-identifier-or-backslash
                                      re
                                      #f
                                      #t
                                      (lambda (re maybe-tok identifier)
                                        (loop re
                                              (get-token re autosemi? maybe-tok)
                                              (##wrap-op2 re
                                                          start-pos
                                                          (if (eq? last-tok
                                                                   |token.->|)
                                                              'six.arrow
                                                              'six.dot)
                                                          last-expr1
                                                          identifier))))
                                     (cont re
                                           last-tok
                                           last-expr1))))
                              ((eq? last-tok |token.?.|)
                               (read-optional-chain
                                re
                                autosemi?
                                start-pos
                                last-expr1
                                (lambda (re maybe-tok expr)
                                  (loop re
                                        (get-token re autosemi? maybe-tok)
                                        expr))))
                              ((eq? last-tok |token.=>|)
                               (read-arrow-function
                                re
                                autosemi?
                                start-pos
                                last-expr1
                                cont))
                              (else
                               (cont re
                                     last-tok
                                     last-expr1))))
                      (let ((tok2
                             (or (identifier-op? tok)
                                 tok)))
                        (cond ((and (op? tok2)
                                    (= level (precedence tok2))
                                    (not
                                     (cond ((eq? restriction 'no-comma)
                                            (eq? tok2 |op.,|))
                                           ((eq? restriction
                                                 'no-comma-and-no-bar)
                                            (or (eq? tok2 |op.,|)
                                                (eq? tok2 |op.\||)))
                                           ((eq? restriction 'no-colon)
                                            (eq? tok2 |op.:|))
                                           (else
                                            #f)))
                                    (binary-or-ternary? tok2))
                               =>
                               (lambda (scheme-name)
                                 (cond ((ternary? tok2)
                                        =>
                                        (lambda (end-tok)
                                          (read-expression
                                           re
                                           (let ((autosemi? #f)) ;; allow whitespace
                                             autosemi?)
                                           #f
                                           max-precedence
                                           'no-colon ;; assumes that end-tok = |op.:|
                                           (lambda (re maybe-tok expr2)
                                             (read-expression
                                              re
                                              autosemi?
                                              (expect-no-autosemi re maybe-tok end-tok)
                                              level
                                              restriction
                                              (lambda (re maybe-tok expr3)
                                                (cont re
                                                      maybe-tok
                                                      (##wrap-op3 re
                                                                  start-pos
                                                                  scheme-name
                                                                  expr1
                                                                  expr2
                                                                  expr3))))))))
                                       ((left-to-right? tok2)
                                        (let loop ((re re)
                                                   (last-scheme-name scheme-name)
                                                   (last-expr1 expr1))
                                          (read-expression
                                           re
                                           autosemi?
                                           #f
                                           (- level 1)
                                           restriction
                                           (lambda (re maybe-tok expr2)
                                             (let ((expr1
                                                    (##wrap-op2 re
                                                                start-pos
                                                                last-scheme-name
                                                                last-expr1
                                                                expr2)))
                                               (let ((tok (get-token re autosemi? maybe-tok)))
                                                 (cond ((and (op? tok)
                                                             (= level
                                                                (precedence tok))
                                                             (binary-or-ternary?
                                                              tok))
                                                        =>
                                                        (lambda (scheme-name)
                                                          (loop re
                                                                scheme-name
                                                                expr1)))
                                                       (else
                                                        (cont re
                                                              tok
                                                              expr1)))))))))
                                       (else
                                        (read-expression
                                         re
                                         autosemi?
                                         #f
                                         level
                                         restriction
                                         (lambda (re maybe-tok expr2)
                                           (cont re
                                                 maybe-tok
                                                 (##wrap-op2 re
                                                             start-pos
                                                             scheme-name
                                                             expr1
                                                             expr2))))))))
                              (else
                               (cont re
                                     tok
                                     expr1)))))))))

            ((eq? tok 'new)
             (read-identifier-or-backslash
              re
              #f
              #t
              (lambda (re maybe-tok identifier)
                (read-arguments-tail
                 re
                 autosemi?
                 (expect-no-autosemi re #f |token.(|)
                 (lambda (re maybe-tok args)
                   (cont re
                         maybe-tok
                         (##wrap-op re
                                    start-pos
                                    'six.new
                                    (cons identifier
                                          args))))))))

            ((or (eq? tok 'function) (six-type? re tok))
             (read-procedure
              re
              (expect-no-autosemi re #f |token.(|)
              start-pos
              (if (eq? tok 'function)
                  #f
                  tok)
              cont))

            ((pair? tok)
             ;; This special token represents two
             ;; consecutive tokens.  This trick is used
             ;; because the parser needs a lookahead of 2
             ;; tokens to distinguish definitions from
             ;; anonymous procedures, and to distinguish
             ;; label definitions from expressions.
             (if (cdr tok)
                 (let ((expr (car tok)))
                   (cont re
                         (cdr tok)
                         expr))
                 (let ((type (car tok)))
                   (read-procedure
                    re
                    #f
                    start-pos
                    (if (eq? type 'function)
                        #f
                        type)
                    cont))))

            ((or (string? tok)
                 (char? tok)
                 (complex? tok))
             (let ((literal (macro-readenv-wrap re tok)))
               (cont re
                     #f
                     (##wrap-op1 re
                                 start-pos
                                 'six.literal
                                 literal))))

            ((eq? tok |token.(|)
             (let* ((autosemi? #f) ;; in (...) explicit semicolons are required
                    (tok (get-token-no-autosemi re #f)))

               (define (check-closing re maybe-tok x)
                 (cont re
                       (expect re autosemi? maybe-tok |token.)|)
                       x))

               (cond
                 ((eq? tok |token.)|)
                  ;; the parameters of an arrow function without any
                  (cont re
                        #f
                        (##wrap-op0 re
                                    start-pos
                                    'six.params)))
                 ((eq? tok |token.{|)
                   (let ((start-pos (macro-readenv-filepos re)))
                     (read-object-or-compound-statement
                      re
                      start-pos
                      check-closing)))
                 (else
                   (read-expression
                    re
                    (let ((autosemi? #f)) ;; allow whitespace
                      autosemi?)
                    tok
                    max-precedence
                    #f
                    check-closing)))))

            ((eq? tok |token.[|)
             (read-list
              re
              (let ((autosemi? #f)) ;; in [...] explicit semicolons are required
                autosemi?)
              #f
              start-pos
              cont))

            ((eq? tok |token.`|)
             (if (eqv? ##six-escape-to-scheme #\`)
                 (read-backquote
                  re
                  start-pos
                  cont)
                 (read-template
                  re
                  start-pos
                  cont)))

            ((eq? tok |token.#|);;;;;;;;;;;;;;;;;;;;;
             (read-sharp
              re
              start-pos
              cont))

            ((eq? tok |token.{|)
             (read-object
              re
              #f
              start-pos
              cont))

            ((eq? tok |token...|)
             (read-expression
              re
              autosemi?
              #f
              max-precedence
              'no-comma
              (lambda (re maybe-tok expr)
                (cont re
                      maybe-tok
                      (##wrap-op1 re
                                  start-pos
                                  'six.spread
                                  expr)))))

            ((or (eq? tok op./) (eq? tok op./=))
             (read-regular-expression
              re
              start-pos
              (eq? tok op./=)
              cont))

            (else
             (read-identifier-or-backslash
              re
              tok
              #f
              cont)))))

  ;; JavaScript: after "?.", the rest of the optional chaining of expr:
  ;; a?.b, a?.[i] and f?.(x).
  (define (read-optional-chain re autosemi? start-pos expr cont)
    (let ((next (macro-peek-next-char-or-eof re)))
      (cond ((eqv? next #\()
             (macro-read-next-char-or-eof re) ;; skip "("
             (read-arguments-tail
              re
              autosemi?
              #f
              (lambda (re maybe-tok args)
                (cont re
                      maybe-tok
                      (##wrap-op re
                                 start-pos
                                 'six.optcall
                                 (cons expr args))))))
            ((eqv? next #\[)
             (macro-read-next-char-or-eof re) ;; skip "["
             (read-expression
              re
              #f ;; semicolons required
              #f
              max-precedence
              #f
              (lambda (re maybe-tok index)
                (cont re
                      (expect-no-autosemi re maybe-tok |token.]|)
                      (##wrap-op2 re
                                  start-pos
                                  'six.optindex
                                  expr
                                  index)))))
            (else
             (read-identifier-or-backslash
              re
              #f
              #t
              (lambda (re maybe-tok identifier)
                (cont re
                      maybe-tok
                      (##wrap-op2 re
                                  start-pos
                                  'six.optdot
                                  expr
                                  identifier))))))))

  ;; JavaScript: after "=>", the body of the arrow function of params, a
  ;; compound statement or an expression; params is an identifier, a
  ;; "," expression of them, (six.params) for "()", or (six.asyncx params).
  (define (read-arrow-function re autosemi? start-pos params cont)
    (let* ((x (##source-strip params))
           (async? (and (pair? x)
                        (eq? (##source-strip (car x)) 'six.asyncx)))
           (params (if async? (cadr x) params))
           (kind (if async? 'six.async-arrow-function 'six.arrow-function)))

      (define (done re maybe-tok body)
        (cont re
              maybe-tok
              (##wrap-op2 re
                          start-pos
                          kind
                          params
                          body)))

      (let ((tok (get-token-no-autosemi re #f))
            (body-pos (macro-readenv-filepos re)))
        (if (eq? tok |token.{|)
            (read-compound-statement
             re
             #f
             body-pos
             'six.compound
             done)
            (read-expression
             re
             autosemi?
             tok
             (- max-precedence 2) ;; not "," or ":-"
             #f
             done)))))

  (define (statement-keyword? tok)
    (memq tok '(if while do for switch break continue return goto case
                import from function new)))

  ;; After "(" and "{": an object, as in JavaScript, when the first entry
  ;; looks like one ("}", "...", "[", a string, a number, or an identifier
  ;; followed by ":", "," or "}"), else a compound statement.
  (define (read-object-or-compound-statement re start-pos cont)
    (let ((tok (get-token-no-autosemi re #f)))
      (cond ((or (eq? tok |token.}|)
                 (eq? tok |token...|)
                 (eq? tok |token.[|)
                 (string? tok)
                 (complex? tok))
             (read-object re tok start-pos cont))
            ((and (symbol? tok)
                  (not (statement-keyword? tok))
                  (not (identifier-op? tok))
                  (not (six-type? re tok)))
             (let* ((key-pos (macro-readenv-filepos re))
                    (key (wrap-identifier re key-pos tok))
                    (tok2 (get-token-no-autosemi re #f)))
               (if (or (eq? tok2 |op.:|)
                       (eq? tok2 |op.,|)
                       (eq? tok2 |token.}|))
                   (read-object-property re start-pos key-pos key #t tok2 '() cont)
                   (read-compound-statement
                    re
                    (cons key tok2) ;; special combined token
                    start-pos
                    'six.compound
                    cont))))
            (else
             (read-compound-statement
              re
              tok
              start-pos
              'six.compound
              cont)))))

  ;; JavaScript: after "{", an object: (six.object entry ...), where an
  ;; entry is (six.property key value), (six.computed-property key value)
  ;; or (six.spread expr).
  (define (read-object re maybe-tok start-pos cont)
    (read-object-entries re maybe-tok start-pos '() cont))

  (define (read-object-entries re maybe-tok start-pos rev-entries cont)
    (let ((tok (get-token-no-autosemi re maybe-tok))
          (entry-pos (macro-readenv-filepos re)))
      (cond ((eq? tok |token.}|)
             (cont re
                   #f
                   (##wrap-op re
                              start-pos
                              'six.object
                              (reverse rev-entries))))
            ((eq? tok |token...|)
             (read-expression
              re
              #f
              #f
              max-precedence
              'no-comma
              (lambda (re maybe-tok expr)
                (read-object-next
                 re
                 maybe-tok
                 start-pos
                 (cons (##wrap-op1 re entry-pos 'six.spread expr) rev-entries)
                 cont))))
            ((eq? tok |token.[|)
             (read-expression
              re
              #f
              #f
              max-precedence
              #f
              (lambda (re maybe-tok key)
                (expect-no-autosemi
                 re
                 (expect-no-autosemi re maybe-tok |token.]|)
                 |op.:|)
                (read-expression
                 re
                 #f
                 #f
                 max-precedence
                 'no-comma
                 (lambda (re maybe-tok value)
                   (read-object-next
                    re
                    maybe-tok
                    start-pos
                    (cons (##wrap-op2 re entry-pos 'six.computed-property key value)
                          rev-entries)
                    cont))))))
            ((symbol? tok)
             (read-object-property
              re start-pos entry-pos (wrap-identifier re entry-pos tok) #t #f
              rev-entries cont))
            ((or (string? tok) (complex? tok))
             (read-object-property
              re start-pos entry-pos
              (##wrap-op1 re entry-pos 'six.literal (macro-readenv-wrap re tok))
              #f #f rev-entries cont))
            (else
             (invalid-infix-syntax re)
             (cont re
                   tok
                   (##wrap-op0 re
                               start-pos
                               'error))))))

  ;; After the key of a property: ": value", or nothing for {a} as {a: a}.
  (define (read-object-property re start-pos entry-pos key shorthand? maybe-tok rev-entries cont)
    (let ((tok (get-token-no-autosemi re maybe-tok)))
      (cond ((eq? tok |op.:|)
             (read-expression
              re
              #f
              #f
              max-precedence
              'no-comma
              (lambda (re maybe-tok value)
                (read-object-next
                 re
                 maybe-tok
                 start-pos
                 (cons (##wrap-op2 re entry-pos 'six.property key value)
                       rev-entries)
                 cont))))
            ((and shorthand?
                  (or (eq? tok |op.,|) (eq? tok |token.}|)))
             (read-object-next
              re
              tok
              start-pos
              (cons (##wrap-op2 re entry-pos 'six.property key key)
                    rev-entries)
              cont))
            (else
             (invalid-infix-syntax re)
             (read-object-next re tok start-pos rev-entries cont)))))

  ;; After an entry: "," and more, or "}".
  (define (read-object-next re maybe-tok start-pos rev-entries cont)
    (let ((tok (get-token-no-autosemi re maybe-tok)))
      (if (eq? tok |op.,|)
          (read-object-entries re #f start-pos rev-entries cont)
          (cont re
                (expect-no-autosemi re tok |token.}|)
                (##wrap-op re
                           start-pos
                           'six.object
                           (reverse rev-entries))))))

  ;; JavaScript: after "/" (and "=" when it is the first character), a
  ;; regular expression: (six.regex source flags).
  (define (read-regular-expression re start-pos starts-with-equal? cont)
    (let loop ((rev-chars (if starts-with-equal? (list #\=) '()))
               (class? #f))
      (let ((c (macro-read-next-char-or-eof re)))
        (cond ((or (not (char? c)) (char=? c #\newline))
               (invalid-infix-syntax re)
               (cont re
                     #f
                     (##wrap-op0 re
                                 start-pos
                                 'error)))
              ((char=? c #\\)
               (let ((c2 (macro-read-next-char-or-eof re)))
                 (loop (if (char? c2)
                           (cons c2 (cons c rev-chars))
                           (cons c rev-chars))
                       class?)))
              ((and (char=? c #\/) (not class?))
               (let flags ((rev-flags '()))
                 (let ((f (macro-peek-next-char-or-eof re)))
                   (if (and (char? f) (alphabetic? f))
                       (begin
                         (macro-read-next-char-or-eof re) ;; skip f
                         (flags (cons f rev-flags)))
                       (cont re
                             #f
                             (##wrap-op2
                              re
                              start-pos
                              'six.regex
                              (macro-readenv-wrap re (##list->string (##reverse rev-chars)))
                              (macro-readenv-wrap re (##list->string (##reverse rev-flags)))))))))
              (else
               (loop (cons c rev-chars)
                     (cond ((char=? c #\[) #t)
                           ((char=? c #\]) #f)
                           (else class?))))))))

  (define (read-paren-expression re get-token-after-close-paren? maybe-tok cont)
    (let* ((autosemi? #f) ;; require semicolons from "(" to after ")"
           (tok (expect-and-get-token re autosemi? maybe-tok |token.(|)))

      (define (check-closing re maybe-tok x)
        (cont re
              (if get-token-after-close-paren?
                  (expect-and-get-token re autosemi? maybe-tok |token.)|)
                  (expect re autosemi? maybe-tok |token.)|))
              x))

      (let ((start-pos (macro-readenv-filepos re)))
        (if (or (eq? tok 'function) (six-type? re tok))
            (read-definition-or-expression-or-clause
             re
             autosemi?
             (if (eq? tok 'function)
                 #f
                 tok)
             start-pos
             #f
             #f
             check-closing)
            (read-expression-or-clause
             re
             autosemi?
             tok
             start-pos
             #f
             #f
             check-closing)))))

  (define (read-expression-or-clause
           re
           autosemi?
           maybe-tok
           start-pos
           restriction
           terminated?
           cont)
    (read-expression
     re
     autosemi?
     maybe-tok
     max-precedence
     restriction
     (if terminated?
         (lambda (re maybe-tok expr)
           (let ((tok
                  (get-token re autosemi? maybe-tok)))
             (if (eq? tok |token..|)
                 (cont re
                       #f
                       (##wrap-op1 re
                                   start-pos
                                   'six.clause
                                   expr))
                 (cont re
                       (expect re autosemi? tok |token.;|)
                       expr))))
         cont)))

  (define (read-definition-or-expression-or-clause
           re
           autosemi?
           type
           start-pos
           restriction
           terminated?
           cont)
    (let ((tok (get-token-no-autosemi re #f)))
      (if (eq? tok |token.(|)
          (read-expression-or-clause
           re
           autosemi?
           (cons type #f) ;; special combined token
           start-pos
           restriction
           terminated?
           cont)
          (read-identifier-or-backslash
           re
           tok
           #f
           (lambda (re maybe-tok identifier)
             (read-definition
              re
              autosemi?
              #f
              terminated?
              start-pos
              type
              identifier
              cont))))))

  (define (read-identifier-or-backslash re maybe-tok accept-type? cont)
    (let* ((tok
            (get-token-no-autosemi re maybe-tok))
           (start-pos
            (macro-readenv-filepos re)))
      (cond ((eq? tok |token.\\|)
             (read-backslash
              re
              start-pos
              cont))
            ((or (not (symbol? tok))
                 (and (not accept-type?)
                      (six-type? re tok)))
             (invalid-infix-syntax re)
             (cont re
                   tok
                   (##wrap-op0 re
                               start-pos
                               'error)))
            (else
             (cont re
                   #f
                   (wrap-identifier re start-pos tok))))))

  (define (wrap-identifier re start-pos tok)
    (let ((identifier (macro-readenv-wrap re tok)))
      (##wrap-op1 re
                  start-pos
                  'six.identifier
                  identifier)))

  (define (read-backslash re start-pos cont)
    (cont re
          #f
          (##read-datum-or-label re)))

  ;; JavaScript: a template literal up to the closing "`":
  ;; (six.template text expr text ... text). In the text, ${expr} is an
  ;; expression of SIX (so ${\datum} is one of Scheme), and the escapes
  ;; such as \` and \${ stay as they are for JavaScript.
  (define (read-template re start-pos cont)

    (define (text rev-chars)
      (macro-readenv-wrap re (##list->string (##reverse rev-chars))))

    (define (done rev-parts)
      (cont re
            #f
            (##wrap-op re
                       start-pos
                       'six.template
                       (##reverse rev-parts))))

    (let loop ((rev-chars '()) (rev-parts '()))
      (let ((c (macro-read-next-char-or-eof re)))
        (cond ((not (char? c))
               (invalid-infix-syntax re)
               (done (cons (text rev-chars) rev-parts)))
              ((char=? c #\`)
               (done (cons (text rev-chars) rev-parts)))
              ((char=? c #\\)
               (let ((c2 (macro-read-next-char-or-eof re)))
                 (if (char? c2)
                     (loop (cons c2 (cons c rev-chars)) rev-parts)
                     (loop (cons c rev-chars) rev-parts))))
              ((and (char=? c #\$)
                    (eqv? (macro-peek-next-char-or-eof re) #\{))
               (macro-read-next-char-or-eof re) ;; skip #\{
               (read-expression
                re
                #f ;; semicolons required
                #f
                max-precedence
                #f
                (lambda (re maybe-tok expr)
                  ;; the "}" is the last token: the text continues after it
                  (expect-no-autosemi re maybe-tok |token.}|)
                  (loop '()
                        (cons expr (cons (text rev-chars) rev-parts))))))
              (else
               (loop (cons c rev-chars) rev-parts))))))

  (define (read-backquote re start-pos cont)
    (cont re
          #f
          (##build-read-macro
           re
           start-pos
           start-pos
           (macro-readtable-quasiquote-keyword
            (macro-readenv-readtable re)))))

  (define (read-sharp re start-pos cont)
    (cont re
          #f
          (##read-sharp-aux re start-pos)))

  (define (statement-starter? re tok)
    ;; this function must be kept in sync with "read-statement"
    (or (eq? tok |token.{|)
        (eq? tok |token.;|)
        (eq? tok |token.;-auto|)
        (six-type? re tok)
        (expression-starter? re tok)))

  (define (get-token-unless-whitespace-to-eol re maybe-tok)
    (if (and (eq? maybe-tok |token.;-auto|)
             (not (whitespace-to-eol? re)))
        (get-token re #f #f)
        maybe-tok))

  (define (whitespace-to-eol? re)
    (let loop ()
      (let ((c (macro-peek-next-char-or-eof re)))
        (cond ((or (not (char? c)) (char=? c #\newline))
               #t)
              ((eq? (##readtable-char-handler (macro-readenv-readtable re) c)
                    ##read-whitespace)
               (macro-read-next-char-or-eof re) ;; skip whitespace character
               (loop))
              (else
               #f)))))

  (define (read-statement re autosemi? maybe-tok cont)
    (let* ((tok
            (get-token-no-autosemi re maybe-tok))
           (start-pos
            (macro-readenv-filepos re)))
      (cond ((eq? tok |token.{|)
             (read-compound-statement
              re
              #f
              start-pos
              'six.compound
              cont))
            ((eq? tok 'if)
             (read-paren-expression
              re
              #t ;; get token after close paren
              #f
              (lambda (re maybe-tok expr)
                (read-statement
                 re
                 autosemi?
                 maybe-tok
                 (lambda (re maybe-tok stat1)

                   (define (one-armed-if maybe-tok)
                     (cont re
                           maybe-tok
                           (##wrap-op2 re
                                       start-pos
                                       'six.if
                                       expr
                                       stat1)))

                   (if autosemi?
                       (one-armed-if maybe-tok)
                       (let ((tok
                              (get-token re autosemi? maybe-tok)))
                         (if (eq? tok 'else)
                             (read-statement
                              re
                              autosemi?
                              #f
                              (lambda (re maybe-tok stat2)
                                (cont re
                                      maybe-tok
                                      (##wrap-op3 re
                                                  start-pos
                                                  'six.if
                                                  expr
                                                  stat1
                                                  stat2))))
                             (one-armed-if tok)))))))))
            ((eq? tok 'while)
             (read-paren-expression
              re
              #t ;; get token after close paren
              #f
              (lambda (re maybe-tok expr)
                (read-statement
                 re
                 autosemi?
                 maybe-tok
                 (lambda (re maybe-tok stat)
                   (cont re
                         maybe-tok
                         (##wrap-op2 re
                                     start-pos
                                     'six.while
                                     expr
                                     stat)))))))
            ((eq? tok 'do)
             (read-statement
              re
              (let ((autosemi? #f)) ;; semicolons significant in do-while body
                autosemi?)
              (get-token-no-autosemi re #f)
              (lambda (re maybe-tok stat)
                (read-paren-expression
                 re
                 #f ;; don't get token after close paren
                 (expect-no-autosemi re maybe-tok 'while)
                 (lambda (re maybe-tok expr)
                   (cont re
                         (expect re autosemi? maybe-tok |token.;|)
                         (##wrap-op2 re
                                     start-pos
                                     'six.do-while
                                     stat
                                     expr)))))))
            ((eq? tok 'for)
             (let ((autosemi2? #f)) ;; require semicolons from "(" to after ")"

               (define (get-stat1 re autosemi? maybe-tok)
                 (read-statement
                  re
                  autosemi2?
                  (expect re autosemi2? maybe-tok |token.(|)
                  (lambda (re maybe-tok stat1)
                    (get-expr2 re
                               autosemi?
                               maybe-tok
                               stat1))))

               (define (get-expr2 re autosemi? maybe-tok stat1)
                 (let ((tok
                        (get-token re autosemi2? maybe-tok)))
                   (if (expression-starter? re tok)
                       (read-expression
                        re
                        autosemi2?
                        tok
                        max-precedence
                        #f
                        (lambda (re maybe-tok expr2)
                          (get-expr3 re
                                     autosemi?
                                     maybe-tok
                                     stat1
                                     expr2)))
                       (get-expr3 re
                                  autosemi?
                                  tok
                                  stat1
                                  (##wrap re start-pos #f)))))

               (define (get-expr3 re autosemi? maybe-tok stat1 expr2)
                 (let ((tok
                        (expect-and-get-token re autosemi2? maybe-tok |token.;|)))
                   (if (expression-starter? re tok)
                       (read-expression
                        re
                        autosemi2?
                        tok
                        max-precedence
                        #f
                        (lambda (re maybe-tok expr3)
                          (get-body re
                                    autosemi?
                                    maybe-tok
                                    stat1
                                    expr2
                                    expr3)))
                       (get-body re
                                 autosemi?
                                 tok
                                 stat1
                                 expr2
                                 (##wrap re start-pos #f)))))

               (define (get-body re autosemi? maybe-tok stat1 expr2 expr3)
                 (read-statement
                  re
                  autosemi? ;; use initial autosemi?
                  (expect-and-get-token re autosemi2? maybe-tok |token.)|)
                  (lambda (re maybe-tok stat)
                    (cont re
                          maybe-tok
                          (##wrap-op4 re
                                      start-pos
                                      'six.for
                                      stat1
                                      expr2
                                      expr3
                                      stat)))))

               (get-stat1 re
                          autosemi?
                          #f)))
            ((eq? tok 'switch)
             (read-paren-expression
              re
              #t ;; get token after close paren
              #f
              (lambda (re maybe-tok expr)
                (read-statement
                 re
                 autosemi?
                 maybe-tok
                 (lambda (re maybe-tok stat)
                   (cont re
                         maybe-tok
                         (##wrap-op2 re
                                     start-pos
                                     'six.switch
                                     expr
                                     stat)))))))
            ((eq? tok 'break)
             (cont re
                   (expect re autosemi? #f |token.;|)
                   (##wrap-op0 re
                               start-pos
                               'six.break)))
            ((eq? tok 'continue)
             (cont re
                   (expect re autosemi? #f |token.;|)
                   (##wrap-op0 re
                               start-pos
                               'six.continue)))
            ((eq? tok 'return)
             (let ((tok
                    (get-token-no-autosemi re #f)))
               (if (expression-starter? re tok)
                   (read-expression
                    re
                    autosemi?
                    tok
                    max-precedence
                    #f
                    (lambda (re maybe-tok expr)
                      (cont re
                            (expect re autosemi? maybe-tok |token.;|)
                            (##wrap-op1 re
                                        start-pos
                                        'six.return
                                        expr))))
                   (cont re
                         (expect re autosemi? tok |token.;|)
                         (##wrap-op0 re
                                     start-pos
                                     'six.return)))))
            ((eq? tok 'goto)
             (read-expression
              re
              autosemi?
              #f
              max-precedence
              #f
              (lambda (re maybe-tok expr)
                (cont re
                      (expect re autosemi? maybe-tok |token.;|)
                      (##wrap-op1 re
                                  start-pos
                                  'six.goto
                                  expr)))))
            ((eq? tok 'case)
             (read-expression
              re
              (let ((autosemi? #f)) ;; allow whitespace
                autosemi?)
              #f
              max-precedence
              'no-colon
              (lambda (re maybe-tok expr)
                (read-statement
                 re
                 autosemi?
                 (expect-no-autosemi re maybe-tok |op.:|)
                 (lambda (re maybe-tok stat)
                   (cont re
                         maybe-tok
                         (##wrap-op2 re
                                     start-pos
                                     'six.case
                                     expr
                                     stat)))))))
            ((eq? tok 'import)
             (read-imports re
                           autosemi?
                           start-pos
                           #f
                           (lambda (re maybe-tok imports)
                             (cont re
                                   (expect re autosemi? maybe-tok |token.;|)
                                   (##wrap-op re
                                              start-pos
                                              'six.import
                                              imports)))))
            ((eq? tok 'from)
             (read-expression
              re
              #t ;; autosemi? = #t will cause end of expression at space
              #f
              max-precedence
              'no-comma ;; forbid comma for consistency with import statement
              (lambda (re maybe-tok expr1)
                (let* ((maybe-tok
                        (get-token-unless-whitespace-to-eol re maybe-tok))
                       (tok2
                        (expect-and-get-token re #f maybe-tok 'import)))
                  (if (eq? tok2 op.*)
                      (cont re
                            (expect re autosemi? #f |token.;|)
                            (##wrap-op1 re
                                        start-pos
                                        'six.from-import-*
                                        expr1))
                      (read-imports re
                                    autosemi?
                                    start-pos
                                    tok2
                                    (lambda (re maybe-tok imports)
                                      (cont re
                                            (expect re autosemi? maybe-tok |token.;|)
                                            (##wrap-op re
                                                       start-pos
                                                       'six.from-import
                                                       (cons expr1 imports))))))))))
            ((or (eq? tok |token.;|) (eq? tok |token.;-auto|))
             (cont re
                   #f
                   (##wrap-op0 re
                               start-pos
                               'six.compound)))
            ((or (eq? tok 'function) (six-type? re tok))
             (read-definition-or-expression-or-clause
              re
              autosemi?
              (if (eq? tok 'function)
                  #f
                  tok)
              start-pos
              'no-colon
              #t
              cont))
            ((and (symbol? tok)
                  (not (eq? tok 'new)))
             (let* ((identifier
                     (macro-readenv-wrap re tok))
                    (tok
                     (get-token re autosemi? #f)))
               (if (eq? tok |op.:|)
                   (read-statement
                    re
                    autosemi?
                    #f
                    (lambda (re maybe-tok stat)
                      (cont re
                            maybe-tok
                            (##wrap-op2 re
                                        start-pos
                                        'six.label
                                        identifier
                                        stat))))
                   (read-expression-or-clause
                    re
                    autosemi?
                    (cons ;; special combined token
                     (##wrap-op1 re
                                 start-pos
                                 'six.identifier
                                 identifier)
                     tok)
                    start-pos
                    'no-colon
                    #t
                    cont))))
            (else
             (read-expression-or-clause
              re
              autosemi?
              tok
              start-pos
              'no-colon
              #t
              cont)))))

  (define (read-definition re autosemi? maybe-tok terminated? start-pos type identifier cont)

    (define (get-dimensions re autosemi? maybe-tok rev-dims)
      (let ((tok (get-token re autosemi? maybe-tok)))
        (cond ((eq? tok |token.[|)
               (read-expression
                re
                (let ((autosemi? #f)) ;; allow whitespace
                  autosemi?)
                #f
                max-precedence
                #f
                (lambda (re maybe-tok dim)
                  (get-dimensions re
                                  autosemi?
                                  (expect re autosemi? maybe-tok |token.]|)
                                  (cons dim rev-dims)))))
              ((eq? tok op.=)
               (read-expression
                re
                autosemi?
                #f
                max-precedence
                #f
                (lambda (re maybe-tok init)
                  (get-tail re
                            autosemi?
                            maybe-tok
                            rev-dims
                            init))))
              (else
               (get-tail re
                         autosemi?
                         tok
                         rev-dims
                         (##wrap re start-pos #f))))))

    (define (get-tail re autosemi? maybe-tok rev-dims init)
      (cont re
            (if terminated?
                (expect re autosemi? maybe-tok |token.;|)
                maybe-tok)
            (##wrap-op4 re
                        start-pos
                        'six.define-variable
                        identifier
                        type
                        (##wrap re start-pos (reverse rev-dims))
                        init)))

    (let ((tok (get-token re autosemi? maybe-tok)))
      (if (or (eq? tok |token.(|)
              (not type)) ;; type = #f for the syntax "function f(..."
          (read-procedure
           re
           (expect-no-autosemi re tok |token.(|)
           start-pos
           type
           (lambda (re maybe-tok proc)
             (cont re
                   maybe-tok
                   (##wrap-op2 re
                               start-pos
                               'six.define-procedure
                               identifier
                               proc))))
          (get-dimensions re
                          autosemi?
                          tok
                          '()))))

  (define (read-procedure re maybe-tok start-pos type cont)
    (let* ((tok
            (get-token-no-autosemi re maybe-tok))
           (params-start-pos
            (macro-readenv-filepos re)))

      (define (get-body re maybe-tok rev-params)
        (read-compound-statement
         re
         (expect-no-autosemi re maybe-tok |token.{|)
         start-pos
         'six.procedure-body
         (lambda (re maybe-tok stat)
           (cont re
                 maybe-tok
                 (##wrap-op3 re
                             start-pos
                             'six.procedure
                             type
                             (##wrap re params-start-pos (reverse rev-params))
                             stat)))))

      (define (end re tok rev-params)
        (get-body re
                  (expect-no-autosemi re tok |token.)|)
                  rev-params))

      (define (possibly-typed-argument tok rev-params)
        (let* ((type (and (six-type? re tok) tok))
               (tok (if type (get-token-no-autosemi re #f) tok)))
          (read-identifier-or-backslash
           re
           tok
           #f
           (lambda (re maybe-tok identifier)
             (let* ((new-rev-params
                     (cons (macro-readenv-wrap re (list identifier type))
                           rev-params))
                    (tok
                     (get-token-no-autosemi re maybe-tok)))
               (if (eq? tok |op.,|)
                   (possibly-typed-argument (get-token-no-autosemi re #f)
                                            new-rev-params)
                   (end re tok new-rev-params)))))))

      (if (eq? tok |token.)|)
          (end re tok '())
          (possibly-typed-argument tok '()))))

  (define (read-compound-statement re maybe-tok start-pos kind cont)
    (read-statements-tail
     re
     maybe-tok
     start-pos
     '()
     (lambda (re maybe-tok stats)
       (cont re
             maybe-tok
             (##wrap-op re
                        start-pos
                        kind
                        stats)))))

  (define (read-statements-tail re maybe-tok start-pos rev-stats cont)
    (let* ((autosemi? #f) ;; in {...} explicit semicolons are required
           (tok (get-token-no-autosemi re maybe-tok)))
      (if (statement-starter? re tok)
          (read-statement
           re
           autosemi?
           tok
           (lambda (re maybe-tok stat)
             (read-statements-tail
              re
              maybe-tok
              start-pos
              (cons stat rev-stats)
              cont)))
          (cont re
                (expect re autosemi? tok |token.}|)
                (reverse rev-stats)))))

  (define (invalid-infix-syntax re)
    (##raise-datum-parsing-exception
     'invalid-infix-syntax
     re))

  (define (invalid-infix-syntax-character re)
    (##raise-datum-parsing-exception
     'invalid-infix-syntax-character
     re))

  (define (invalid-infix-syntax-number re)
    (##raise-datum-parsing-exception
     'invalid-infix-syntax-number
     re))

  (define (six-type? re tok)
    ((macro-readtable-six-type? (macro-readenv-readtable re)) tok))

  #;
  (define (next-non-whitespace re)
    (let loop ()
      (let ((c (macro-peek-next-char-or-eof re)))
        (if (and (char? c)
                 (eq? (##readtable-char-handler (macro-readenv-readtable re) c)
                      ##read-whitespace))
            (begin
              (macro-read-next-char-or-eof re) ;; skip whitespace character
              (loop))
            c))))

  (let ((tok (get-token-no-autosemi re #f)))
    (cond ((and allow-eof?
                (eq? tok (##none-marker))
                (not (char? (macro-peek-next-char-or-eof re))))
           (macro-read-next-char-or-eof re) ;; make sure reader progresses
           #!eof) ;; end-of-file was reached so return end-of-file object
          ((eq? tok (##script-marker))
           tok)
          (else
           (read-statement
            re
            autosemi?
            tok
            (lambda (re maybe-tok expr)
              expr))))))

(define ##six-escape-to-scheme #\\)

(define-prim (##six-escape-to-scheme-set! x)
  (set! ##six-escape-to-scheme x))

