;;;----------------------------------------------------------------------------

(define-prim&proc (module-whitelist-reset!)
  (##set-module-whitelist! '()))

(define-prim&proc (module-whitelist-add! source)
  (let ((modref (##parse-module-ref source #t)))
    (if (and modref (macro-modref-host modref))
        (let ((module-whitelist (##get-module-whitelist))
              (modref-str (##modref->string modref)))
          (if (##not (##member modref-str module-whitelist))
              (##set-module-whitelist!
               (##cons modref-str module-whitelist)))
          (##void))
        (error "hosted module reference expected but got" source))))

(define-prim&proc (module-search-order-reset!)
  (##set-module-search-order! '()))

(define-primitive (module-search-order-add! dir)
  (##set-module-search-order! (##cons dir (##get-module-search-order))))

(define-procedure (module-search-order-add! (dir string))
  (##module-search-order-add! dir))

(define-prim (##module-search-directory? str)
  (let ((len (##string-length str)))
    (and (##fx>= len 1)
         (or (##char=? (##string-ref str (##fx- len 1)) #\.)
             (##string=? (##path-strip-directory str) "")))))

;;;----------------------------------------------------------------------------

(define-prim (##modref->string modref #!optional (namespace? #f))
  (let* ((host
          (macro-modref-host modref))
         (tag
          (macro-modref-tag modref))
         (rpath
          (macro-modref-rpath modref))
         (parts
          (##append (if host (##reverse host) '())
                    (##reverse
                     (if tag
                         (##cons (##string-append (##car rpath) "@" tag)
                                 (##cdr rpath))
                         rpath))))
         (name
          (##string-concatenate parts
                                (##string ##module-path-sep))))
    (if namespace?
        (##string-append name "#")
        name)))

(define-primitive (modref->path modref full? tag?)

  ;;TODO: deprecated (use ##path-join instead)
  (define (join parts dir)
    (if (pair? parts)
      (join (cdr parts)
            (if (string? dir) ;; Avoid trailing '/'
              (path-expand dir (car parts))
              (car parts)))
      dir))

  (let ((host (macro-modref-host modref))
        (tag (macro-modref-tag modref))
        (rpath (macro-modref-rpath modref)))
    (let ((module-name (##last rpath))
          (rest (##butlast rpath)))
      ;; rpath contains at least one element.
      (if full?
        (join host
              (join
                (if (not tag?)
                    (list module-name)
                    (list (string-append "@" (or tag "")) module-name))
                (join rest #f)))
        ;; ignore the rest of rpath.
        (join host
              (if (not tag?)
                  module-name
                  (path-expand
                    (string-append "@" (or tag ""))
                    module-name)))))))

(define (##modref-hosted? modref)
  (##pair? (macro-modref-host modref)))

(define (##modref-force-not-hosted modref)
  (let ((host (macro-modref-host modref))
        (tag (macro-modref-tag modref))
        (rpath (macro-modref-rpath modref)))
    (macro-make-modref
     #f
     tag
     (##append rpath (or host '())))))

(define-prim (##modref->namespace modref)
  (##modref->string modref #t))

(define-prim (##make-module-var modref sym)
  (##make-global-var
   (##string->symbol
    (##string-append (##modref->namespace modref)
                     (##symbol->string sym)))))

(define (##module-var-ref modref sym)
  (##global-var-ref (##make-module-var modref sym)))

(define (##module-var-set! modref sym val)
  (##global-var-set! (##make-module-var modref sym) val))

;;;----------------------------------------------------------------------------

(define ##module-path-sep #\/)

(define-prim (##parse-module-ref
              str-or-src
              #!optional
              (allow-empty-path? #f))
  (let ((x (##parse-module-ref-possibly-relative str-or-src allow-empty-path?)))
    (and x
         (##fx= (##car x) 0)
         (##cdr x))))

(define-prim (##parse-module-ref-possibly-relative
              str-or-src
              #!optional
              (allow-empty-path? #f))

  (define (valid-module-ref-part? x)
    (or (##symbol? x)
        (and (macro-exact-int? x) (##not (##negative? x)))))

  (define (module-ref-part->string x)
    (if (##symbol? x)
        (##symbol->string x)
        (##number->string x)))

  (define (reverse-split-at-module-path-sep str tail)
    (and tail
         (##string-split-at-char-reversed str ##module-path-sep tail)))

  (define (reverse-split-path lst tail)
    (let loop ((lst lst) (rev-parts tail))
      (if (##pair? lst)
          (let ((x (##source-strip (##car lst)))
                (rest (##cdr lst)))
            (and (valid-module-ref-part? x)
                 (let ((str (module-ref-part->string x)))
                   (and (##fx>= (##string-length str) 1)
                        (if (##char=? (##string-ref str 0) #\@)
                            (if (or (##pair? rest) (##not (##pair? rev-parts)))
                                #f
                                (##cons (##string-append (##car rev-parts) str)
                                        (##cdr rev-parts)))
                            (loop rest
                                  (reverse-split-at-module-path-sep
                                   str
                                   rev-parts)))))))
          (if (##null? lst)
              rev-parts
              #f))))

  (define (valid-component? str context)
    (let ((len (##string-length str)))
      (and (##fx>= len 1) ;; component must not be empty
           (or (##not (##eq? context 'host))
               ;; a host name component must not start or end with "-"
               (##not (or (##char=? (##string-ref str 0) #\-)
                          (##char=? (##string-ref str (##fx- len 1)) #\-))))
           ;; a component must not start or end with "."
           (##not (or (##char=? (##string-ref str 0) #\.)
                      (##char=? (##string-ref str (##fx- len 1)) #\.)))
           (let loop ((i (##fx- len 1)))
             (if (##fx< i 0)
                 #t
                 (let ((c (##string-ref str i)))
                   ;; otherwise a-z, A-Z, 0-9 and "-" are allowed
                   (and (or (and (##char>=? c #\a) (##char<=? c #\z))
                            (and (##char>=? c #\A) (##char<=? c #\Z))
                            (and (##char>=? c #\0) (##char<=? c #\9))
                            (##char=? c #\-)
                            (and (##not (##eq? context 'host))
                                 (or
                                  ;; except in host name, allow "_" and
                                  (##char=? c #\_)
                                  ;; in tag, allow "."
                                  (and (##eq? context 'tag)
                                       (##char=? c #\.)
                                       ;; must not be followed by "."
                                       (##not (##char=? (##string-ref str (##fx+ i 1)) #\.))))))
                        (loop (##fx- i 1)))))))))

  (define (valid-components? lst context)
    (if (##pair? lst)
        (let ((head (##car lst))
              (rest (##cdr lst)))
          (and (valid-component? head context)
               (valid-components? rest context)))
        #t))

  (define (valid-host-name? str) ;; syntax: component.component[.component]*
    (let ((x (##string-split-at-char-reversed  str #\.)))
      (and (##pair? (##cdr x)) ;; must have at least one "."
           (valid-components? x 'host)))) ;; and valid host components

  (define (parse-rest-with-tag nb-dots tag rev-parts)

    (define (done host)
      (and (or (##pair? rev-parts)
               allow-empty-path?)
           (##cons nb-dots
                   (macro-make-modref host
                                      tag
                                      rev-parts))))

    (if (##pair? rev-parts)
        (let loop ((prev2 #f) (prev1 #f) (curr rev-parts))
          (let ((part (##car curr))
                (next (##cdr curr)))
            (if (##pair? next)
                (and (valid-component? part 'path)
                     (loop prev1 curr next))
                (if (and (##fx= nb-dots 0) ;; hosted module?
                         (valid-host-name? part))
                    (and prev1
                         (begin
                           (if prev2
                               (##set-cdr! prev2 '()) ;; terminate path
                               (set! rev-parts '()))
                           (done prev1)))
                    (and (valid-component? part 'path)
                         (done #f))))))
        (done #f)))

  (define (parse-rest nb-dots rev-parts)
    (if (##pair? rev-parts)
        (let* ((head (##car rev-parts))
               (x (##string-split-at-char-reversed  head #\@))
               (len (##length x)))
          (cond ((##fx> len 2) ;; improper syntax to have more than one "@"
                 #f)
                ((##fx= len 2) ;; one "@", check for valid tag
                 (let ((tag (##car x)))
                   (and (valid-component? tag 'tag)
                        (parse-rest-with-tag nb-dots
                                             tag
                                             (let ((name (##cadr x))
                                                   (tail (##cdr rev-parts)))
                                               (if (##string=? name "")
                                                   tail
                                                   (##cons name tail)))))))
                (else
                 (parse-rest-with-tag nb-dots
                                      #f
                                      rev-parts))))
        (parse-rest-with-tag nb-dots
                             #f
                             rev-parts)))

  (define (parse-head-rest head-str rest)
    (let ((len-head-str (##string-length head-str)))
      (let loop ((nb-dots 0))
        (if (##fx< nb-dots len-head-str)
            (if (##char=? (##string-ref head-str nb-dots) #\.)
                (loop (##fx+ nb-dots 1))
                (parse-rest
                 nb-dots
                 (reverse-split-path
                  rest
                  (reverse-split-at-module-path-sep
                   (##substring head-str nb-dots len-head-str)
                   '()))))
            (parse-rest
             nb-dots
             (reverse-split-path
              rest
              '()))))))

  (define (parse head rest)
    (and (valid-module-ref-part? head)
         (let ((head-str (module-ref-part->string head)))
           (parse-head-rest head-str rest))))

  (if (##string? str-or-src)
      (parse-head-rest str-or-src '())
      (let ((code (##source-strip str-or-src)))
        (if (##pair? code)
            (parse (##source-strip (##car code))
                   (##cdr code))
            (parse code
                   '())))))

