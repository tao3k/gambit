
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

  (define-six-op op.async  0  rl #f             six.asyncx       )
  (define-six-op op.!      2  rl six.x!y        six.!x           )
  (define-six-op op.**     2  rl six.x**y       six.**x          )
  (define-six-op op.++     2  rl #f             six.++x six.x++  )
  (define-six-op op.--     2  rl #f             six.--x six.x--  )
  (define-six-op op.~      2  rl #f             six.~x           )
  (define-six-op op.await  2  rl #f             six.awaitx       )
  (define-six-op op.typeof 2  rl #f             six.typeofx      )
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

  (define (parse-token re autosemi?)
    (parse-token-starting-with re autosemi? (macro-peek-next-char-or-eof re)))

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
                                      (token-skip-char |token...|))
                                     (else
                                      (token |token..|))))
                              ((char=? c #\?)
                               (token op.?))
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
