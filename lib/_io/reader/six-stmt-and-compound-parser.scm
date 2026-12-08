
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
        (primary-starter? re tok)))

  (define (primary-starter? re tok)
    (or (eq? tok |token.(|)
        (eq? tok |token.[|)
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

               (if (eq? tok |token.{|)
                   (let ((start-pos (macro-readenv-filepos re)))
                     (read-compound-statement
                      re
                      #f
                      start-pos
                      'six.compound
                      check-closing))
                   (read-expression
                    re
                    (let ((autosemi? #f)) ;; allow whitespace
                      autosemi?)
                    tok
                    max-precedence
                    #f
                    check-closing))))

            ((eq? tok |token.[|)
             (read-list
              re
              (let ((autosemi? #f)) ;; in [...] explicit semicolons are required
                autosemi?)
              #f
              start-pos
              cont))

            ((eq? tok |token.`|)
             (read-backquote
              re
              start-pos
              cont))

            ((eq? tok |token.#|);;;;;;;;;;;;;;;;;;;;;
             (read-sharp
              re
              start-pos
              cont))

            (else
             (read-identifier-or-backslash
              re
              tok
              #f
              cont)))))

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

  (define (read-backquote re start-pos cont)
    (cont re
          #f
          (##build-read-macro
           re
           start-pos
           start-pos
           (macro-readtable-quasiquote-keyword
            (macro-readenv-readtable re)))))
