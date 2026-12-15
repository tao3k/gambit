;;----------------------------------------------------------------------------

(define (univ-defs fields methods classes inits all)
  (vector fields methods classes inits all))

(define (univ-defs-fields defs)  (vector-ref defs 0))
(define (univ-defs-methods defs) (vector-ref defs 1))
(define (univ-defs-classes defs) (vector-ref defs 2))
(define (univ-defs-inits defs)   (vector-ref defs 3))
(define (univ-defs-all defs)     (vector-ref defs 4))

(define (univ-make-empty-defs)
  (univ-defs '() '() '() '() '()))

(define (univ-add-field defs field)
  (univ-defs (cons field (univ-defs-fields defs))
             (univ-defs-methods defs)
             (univ-defs-classes defs)
             (univ-defs-inits defs)
             (cons field (univ-defs-all defs))))

(define (univ-add-method defs method)
  (univ-defs (univ-defs-fields defs)
             (cons method (univ-defs-methods defs))
             (univ-defs-classes defs)
             (univ-defs-inits defs)
             (cons method (univ-defs-all defs))))

(define (univ-add-class defs class)
  (univ-defs (univ-defs-fields defs)
             (univ-defs-methods defs)
             (cons class (univ-defs-classes defs))
             (univ-defs-inits defs)
             (cons class (univ-defs-all defs))))

(define (univ-add-init defs init)
  (univ-defs (univ-defs-fields defs)
             (univ-defs-methods defs)
             (univ-defs-classes defs)
             (cons init (univ-defs-inits defs))
             (cons init (univ-defs-all defs))))

(define (univ-defs-combine defs1 defs2)
  (univ-defs (append (univ-defs-fields defs2)
                     (univ-defs-fields defs1))
             (append (univ-defs-methods defs2)
                     (univ-defs-methods defs1))
             (append (univ-defs-classes defs2)
                     (univ-defs-classes defs1))
             (append (univ-defs-inits defs2)
                     (univ-defs-inits defs1))
             (append (univ-defs-all defs2)
                     (univ-defs-all defs1))))

(define (univ-defs-combine-list lst)
  (let loop ((lst lst) (defs (univ-make-empty-defs)))
    (if (pair? lst)
        (loop (cdr lst) (univ-defs-combine defs (car lst)))
        defs)))

(define (univ-emit-var-decl ctx var-descr)
  (case (target-name (ctx-target ctx))

    ((java go)
     (^decl
      (univ-field-type var-descr)
      (univ-field-name var-descr)))

    (else
     (univ-field-name var-descr))))

(define (univ-rts-type-alias ctx type-name)
  (case type-name
    ((absent)        'Absent)
    ((bignum)        'Bignum)
    ((boolean)       'Boolean)
    ((box)           'Box)
    ((char)          'Char)
    ((chr)           'Chr)
    ((closure)       'Closure)
    ((continuation)  'Continuation)
    ((cpxnum)        'Cpxnum)
    ((ctrlpt)        'ControlPoint)
    ((deleted)       'Deleted)
    ((entrypt)       'EntryPoint)
    ((eof)           'Eof)
    ((fixnum)        'Fixnum)
    ((flonum)        'Flonum)
    ((foreign)       'Foreign)
    ((frame)         'Frame)
    ((hashtable)     'HashTable)
    ((hashtable_base) 'HashTableBase)
    ((hashtable_weak_keys)        'HashTableWeakKeys)
    ((hashtable_weak_values)      'HashTableWeakValues)
    ((hashtable_weak_keys_values) 'HashTableWeakKeysValues)
    ((jumpable)      'Jumpable)
    ((key)           'Key)
    ((keyword)       'ScmKeyword) ;; add "Scm" to avoid possible clashes
    ((modlinkinfo)   'ModLinkInfo)
    ((null)          'Null)
    ((optional)      'Optional)
    ((pair)          'Pair)
    ((parententrypt) 'ParentEntryPoint)
    ((promise)       'ScmPromise) ;; add "Scm" to avoid possible clashes
    ((ratnum)        'Ratnum)
    ((rest)          'Rest)
    ((returnpt)      'ReturnPoint)
    ((scheme)        'Scheme)
    ((scmobj)        'ScmObj)
    ((string)        'ScmString) ;; add "Scm" to avoid possible clashes
    ((structure)     'Structure)
    ((symbol)        'ScmSymbol) ;; add "Scm" to avoid possible clashes
    ((u8vector)      'U8Vector)
    ((u16vector)     'U16Vector)
    ((u32vector)     'U32Vector)
    ((u64vector)     'U64Vector)
    ((s8vector)      'S8Vector)
    ((s16vector)     'S16Vector)
    ((s32vector)     'S32Vector)
    ((s64vector)     'S64Vector)
    ((f32vector)     'F32Vector)
    ((f64vector)     'F64Vector)
    ((unbound)       'Unbound)
    ((unused)        'Unused)
    ((values)        'Values)
    ((vector)        'Vector)
    ((void)          'Void)
    ((will)          'Will)
    (else            #f)))

(define (univ-emit-decl ctx type name)

  (define (decl type)
    (decl* type #t))

  (define (decl* type ptr?)

    (define (ptr type-name)
      (base (^ "*" type-name)))

    (define (base type-name)
      (if name
          (case (target-name (ctx-target ctx))
            ((java) (^ type-name " " name))
            ((go)   (^ name " " type-name))
            (else   (error "univ-emit-decl unhandled case")))
          type-name))

    (define (map-type type)
      (if (and (pair? type) (eq? (car type) 'array))
          (univ-array-constructor ctx (cadr type))
          (let ((x (univ-rts-type-alias ctx type)))
            ;;(pp (list 'xxxxxxxxxxxxxx x))
            (if x
                (begin
                  (univ-use-rtlib ctx type)
                  (let* ((type-name
                          (^rts-class-ref type))
                         (mapped-type
                          (case (target-name (ctx-target ctx))
                            ((go)
                             (let ((interface-types
                                    '(scmobj)))
                               (if (and ptr?
                                        (not (memq type interface-types)))
                                   (^ "*" type-name)
                                   type-name)))
                            (else
                             type-name))))
                    (if name
                        (tt"111"mapped-type)
                        (tt"222"mapped-type))))
                type))))

    (case (target-name (ctx-target ctx))

      ((js php python ruby)
       (if (and (pair? type) (eq? (car type) 'nonptr))
           (decl* (cadr type) #f)
           (if name
               name
               (case type
                 ((bigint) (base 'BigInt))
                 ((number) (base 'Number))
                 (else     (base (map-type type)))))))

      ((java)
       (cond ((and (pair? type) (eq? (car type) 'array))
              (^ (decl (cadr type)) "[]"))
             ((and (pair? type) (eq? (car type) 'dict))
              (base (^ "HashMap<"
                       (if (eq? (cadr type) 'int)
                           "Integer"
                           (^type (cadr type)))
                       ","
                       (^type (caddr type)) ">")))
             ((and (pair? type) (eq? (car type) 'generic))
              (base (^ (cadr type) "<" (univ-separated-list "," (map (lambda (x) (^type x)) (cddr type))) ">")))
             (else
              (case type
                ((frm)      (decl '(array scmobj)))
                ((noresult) (base 'void))
                ((int)      (base 'int))
                ((long)     (base 'long))
                ((chr)      (base 'char))
                ((u8)       (base 'byte))  ;;TODO: byte is signed (-128..127)
                ((u16)      (base 'short)) ;;TODO: short is signed
                ((u32)      (decl 'int))   ;;TODO: int is signed
                ((u64)      (decl 'scmobj));;TODO: long is signed
                ((s8)       (base 'byte))
                ((s16)      (base 'short))
                ((s32)      (decl 'int))
                ((s64)      (decl 'scmobj))
                ((f32)      (base 'float))
                ((f64)      (base 'double))
                ((bool)     (base 'boolean))
                ((unicode)  (base 'int)) ;; Unicode needs 21 bit wide integers
                ((bigdigit) (base 'short))
                ((str)      (base 'String))
                ((object)   (base 'Object))
                (else       (base (map-type type)))))))

      ((go)
       (cond ((and (pair? type) (eq? (car type) 'nonptr))
              (decl* (cadr type) #f))
             ((and (pair? type) (eq? (car type) 'array))
              (base (^ "[" (if (pair? (cddr type)) (caddr type) "") "]"
                       (^type (cadr type)))))
             ((and (pair? type) (eq? (car type) 'dict))
              (base (^ "map[" (^type (cadr type)) "]" (^type (caddr type)))))
             ((and (pair? type) (eq? (car type) 'fn))
              (univ-emit-fn-decl ctx #f (caddr type) (cadr type) #f))
             (else
              (case type
                ((frm)      (decl* '(array scmobj) #f))
                ((noresult) (^))
                ((int)      (base 'int))
                ((long)     (base 'int64))
                ((u8)       (base 'uint8))
                ((u16)      (base 'uint16))
                ((u32)      (base 'uint32))
                ((u64)      (base 'uint64))
                ((s8)       (base 'int8))
                ((s16)      (base 'int16))
                ((s32)      (base 'int32))
                ((s64)      (base 'int64))
                ((f32)      (base 'float32))
                ((f64)      (base 'float64))
                ((bool)     (base 'bool))
                ((unicode)  (base 'rune))
                ((bigdigit) (base 'uint16))
                ((str)      (base 'string))
                (else       (base (map-type type)))))))

      (else
       (compiler-internal-error
        "univ-emit-decl, unknown target"))))

  (if type
      (decl type)
      (or name "")))

(define (univ-emit-type ctx type)
  (univ-emit-decl ctx type #f))

(define (univ-emit-procedure-declaration
         ctx
         global?
         proc-type
         root-name
         params
         attribs
         body)
  (univ-emit-defs
   ctx
   global?
   (univ-jumpable-declaration-defs
    ctx
    global?
    root-name
    proc-type
    params
    attribs
    body)))

(define (univ-emit-defs ctx global? defs)

  (define (emit-method m)
    (univ-emit-function-declaration
     ctx
     global?
     (univ-method-name m)
     (univ-method-result-type m)
     (univ-method-params m)
     (univ-method-attribs m)
     (univ-method-body m)
     (univ-method-modifier m)
     #t))

  (define (emit-class c)
    (univ-emit-class-declaration
     ctx
     (univ-class-root-name c)
     (univ-class-properties c)
     (univ-class-extends c)
     (univ-class-class-fields c)
     (univ-class-instance-fields c)
     (univ-class-class-methods c)
     (univ-class-instance-methods c)
     (univ-class-class-classes c)
     (univ-class-constructor c)
     (univ-class-inits c)))

  (define (emit-field f)
    (let* ((public? (memq 'public (univ-field-properties f)))
           (name1 (univ-field-name f))
           (name2 (^prefix name1 public?))
           (name (if global? (^global-var name2) (^local-var name2))))
      (^
       (^var-declaration
        (univ-field-type f)
        name
        (univ-field-init f)
        global?)
       (if (eq? (univ-field-type f) 'jumpable)
           (univ-emit-function-attribs
            ctx
            name
            (univ-field-properties f))
           (^)))))

  (define (emit-init i)
    (let ((code (i ctx)))
      (if (eq? (target-name (ctx-target ctx)) 'go)
          (begin
            (univ-add-module-init ctx code)
            "")
          code)))

  (let loop ((lst
              (if (eq? (target-name (ctx-target ctx)) 'java)
                  (append (reverse (univ-defs-classes defs))
                          (reverse (univ-defs-methods defs))
                          (reverse (univ-defs-fields defs))
                          (reverse (univ-defs-inits defs)))
                  (reverse (univ-defs-all defs))))
             (code
              (^)))
    (if (pair? lst)
        (let ((x (car lst)))
          (loop (cdr lst)
                (^ code
                   (case (univ-def-kind x)
                     ((class)  (emit-class x))
                     ((method) (emit-method x))
                     ((field)  (emit-field x))
                     ((init)   (emit-init x)))
                   "\n")))
        code)))

(define (univ-capitalize code)

  (define (cap-string str)
    (string-append (string (char-upcase (string-ref str 0)))
                   (substring str 1 (string-length str))))

  (cond ((string? code)
         (cap-string code))
        ((symbol? code)
         (cap-string (symbol->string code)))
        ((and (pair? code) (eq? (car code) univ-bb-prefix))
         (cons univ-capitalized-bb-prefix (cdr code)))
        (else
         (error "cannot capitalize" code))))

(define (univ-jumpable-declaration-defs
         ctx
         global?
         root-name
         jumpable-type
         params
         attribs
         body)
  (case (univ-procedure-representation ctx)

    ((class)
     (let ((capitalized-root-name
            (tt"333"(^prefix-class (univ-capitalize root-name)))))
       (univ-add-field

        (univ-add-class
         (univ-make-empty-defs)
         (univ-class
          capitalized-root-name ;; root-name
          '()                   ;; properties
          (and jumpable-type (^rts-class-use jumpable-type)) ;; extends
          '()      ;; class-fields
          attribs  ;; instance-fields
          '()      ;; class-methods
          (list    ;; instance-methods
           (univ-method
            'jump
            '(public)
            'jumpable
            '()
            '()
            body))
          '()    ;; class-classes
          #f     ;; constructor
          '()))  ;; inits

        (univ-field
         root-name
         capitalized-root-name
         (^new* capitalized-root-name '())
         '()))))

    ((struct)
     (let* ((prefixed-root-name
             (^prefix root-name))
            (jump-meth
             (^ prefixed-root-name "_jump_")))
       (univ-add-init
        (univ-add-method
         (univ-add-field
          (univ-make-empty-defs)
          (univ-field
           root-name
           #f
           (univ-construct-nested
            ctx
            (univ-jumpable-inheritance ctx jumpable-type)
            (cons (univ-field 'jump '(fn () jumpable) (^null))
                  attribs))))
         (univ-method
          jump-meth
          '()
          'jumpable
          params
          '()
          body))
        (lambda (ctx)
          (^ (^assign
              (^field 'jump prefixed-root-name)
              jump-meth)
             (^assign
              (^field 'parent prefixed-root-name)
              (univ-force-init ctx (univ-field-init (list-ref attribs 1)))))))))

    (else
     (if (univ-mod-jumpable-is-field? ctx)

         (univ-add-field
          (univ-make-empty-defs)
          (univ-field
           root-name
           'jumpable
           (univ-emit-fn-decl ctx #f 'jumpable params body)
           attribs))

         (univ-add-method
          (univ-make-empty-defs)
          (univ-method
           (^prefix root-name) ;;;;;;;;;;;;;;;;;;;;(^mod-method (ctx-module-name ctx) root-name)
           '()
           'jumpable
           params
           attribs
           body))))))

(define (univ-force-init ctx init)
  (if (procedure? init)
      (init ctx)
      init))

(define (univ-jumpable-inheritance ctx jumpable-type)

  (define jumpable-structure      '(jumpable      jump))
  (define ctrlpt-structure        '(ctrlpt        id    parent))
  (define returnpt-structure      '(returnpt      fs    link))
  (define entrypt-structure       '(entrypt       nfree))
  (define parententrypt-structure '(parententrypt name  ctrlpts info prim))

  (case jumpable-type
    ((jumpable)
     (list jumpable-structure))
    ((ctrlpt)
     (list ctrlpt-structure
           jumpable-structure))
    ((returnpt)
     (list returnpt-structure
           ctrlpt-structure
           jumpable-structure))
    ((entrypt)
     (list entrypt-structure
           ctrlpt-structure
           jumpable-structure))
    ((parententrypt)
     (list parententrypt-structure
           entrypt-structure
           ctrlpt-structure
           jumpable-structure))
    (else
     (compiler-internal-error
      "univ-jumpable-inheritance, unknown jumpable type" jumpable-type))))

(define (univ-construct-nested ctx inheritance attribs)

  (define (construct jumpable-type super args)
    (let ((inits
           (map (lambda (f)
                  (if (memq (univ-field-name f) '(parent))
                      (^null)
                      (univ-force-init ctx (univ-field-init f))))
                args)))
      (^construct* (^rts-class-use jumpable-type)
                   (if super
                       (cons super inits)
                       inits))))

  (define (nest inh lst cont)
    (if (pair? inh)
        (nest (cdr inh)
              lst
              (lambda (super lst)
                (let ((structure (car inh)))
                  (let loop ((lst lst)
                             (fields (cdr structure))
                             (rev-args '()))
                    (if (pair? fields)
                        (if (pair? lst)
                            (loop (cdr lst)
                                  (cdr fields)
                                  (cons (car lst) rev-args))
                            (begin
                              (pp (list inheritance attribs))
                              (compiler-internal-error
                               "univ-construct-nested, missing attributes for"
                               inheritance)))
                        (let ((args (reverse rev-args)))
                          (cont (construct (car structure) super args)
                                lst)))))))
        (cont #f
              lst)))

  (nest inheritance
        attribs
        (lambda (super lst) super)))

(define (univ-jump-method-name ctx)
  (if (eq? (univ-procedure-representation ctx) 'host)
      '__invoke ;; for PHP when using repr-procedure = host
      'jump))

(define (univ-emit-function-attribs ctx name attribs)
  (case (target-name (ctx-target ctx))

    ((js python)
     (if (null? attribs)
         (^)
         (^ "\n"
            (map (lambda (attrib)
                   (let ((val (univ-force-init ctx (univ-field-init attrib))))
                     (^assign
                      (^field (univ-field-name attrib) name)
                      val)))
                 attribs))))

    ((php)
     (if (null? attribs)
         (^)
         (^ "static "
            (univ-separated-list
             ", "
             (map (lambda (attrib)
                    (let ((val (univ-force-init ctx (univ-field-init attrib))))
                      (^assign-expr
                       (^local-var (univ-field-rename ctx (univ-field-name attrib)))
                       val)))
                  attribs))
            "; ")))

    ((ruby)
     (if (null? attribs)
         (^)
         (^ "class << " name "; attr_accessor :" (univ-field-rename ctx (univ-field-name (car attribs)))
            (map (lambda (attrib)
                   (^ ", :" (univ-field-rename ctx (univ-field-name attrib))))
                 (cdr attribs))
            "; end\n"
            (map (lambda (attrib)
                   (let ((val (univ-force-init ctx (univ-field-init attrib))))
                     (^assign (^field (univ-field-name attrib) name)
                              val)))
                 attribs))))

    ((java)
     (^))

    ((go)
     (^ "~~~TODO3:univ-emit-function-attribs~~~"))

    (else
     (compiler-internal-error
      "univ-emit-function-attribs, unknown target"))))

(define (univ-use-ctrlpt-init? ctx)
  (and (eq? 'js (target-name (ctx-target ctx)))
       univ-js-define-globals-using-assignment
       (univ-compactness>=? ctx 6)))

(define (univ-emit-function-declaration
         ctx
         global?
         root-name
         result-type
         params
         attribs
         body
         modifier
         #!optional
         (prim? #f))
  (let* ((prn
          root-name)
         (name
          (if prim?
              prn
              (if global?
                  (^global-var prn)
                  (^local-var root-name)))))
    (case (target-name (ctx-target ctx))

      ((js go)
       (cond ((and (univ-use-ctrlpt-init? ctx)
                   (assoc (map univ-field-name attribs)
                          '(((id parent)
                             ctrlpt_init)
                            ((id parent fs link)
                             returnpt_init)
                            ((id parent nfree)
                             entrypt_init)
                            ((id parent nfree name ctrlpts info prim)
                             parententrypt_init))))
              =>
              (lambda (x)
                (let ((decl
                       (univ-emit-fn-decl ctx name result-type params body modifier 'expr))
                      (attrib-params
                       (map (lambda (f)
                              (univ-force-init ctx (univ-field-init f)))
                            (keep (lambda (f)
                                    (not (memq (univ-field-name f)
                                               '(id parent ctrlpts))))
                                  attribs))))
                  (^expr-statement
                   (apply univ-emit-call-prim
                          (cons ctx
                                (cons (^rts-method-use (cadr x))
                                      (cons decl attrib-params))))))))
             (else
              (let ((decl
                     (univ-emit-fn-decl ctx name result-type params body modifier global?)))
                (^ decl
                   (if (null? attribs)
                       (^ "\n")
                       (^ "\n"
                          (univ-emit-function-attribs ctx name attribs))))))))

      ((php)
       (let ((decl
              (^ (univ-emit-fn-decl
                  ctx
                  (and (or prim? (univ-php-pre53? ctx))
                       prn)
                  result-type
                  params
                  (and body
                       (^ (if (and (not prim?)
                                   (univ-php-pre53? ctx))
                              (^)
                              (univ-emit-function-attribs ctx name attribs))
                          body))
                  modifier
                  global?)
                 "\n")))
         (cond (prim?
                decl)
               ((univ-php-pre53? ctx)
                (^ decl
                   "\n"
                   (^assign name
                            (^ "create_function('"
                               (univ-separated-list
                                ","
                                (map (lambda (x)
                                       (^ (^local-var (univ-field-name x))
                                          (if (univ-field-init x) (^ "=" (^bool #f)) (^))))
                                     params))
                               "','"
                               (univ-emit-function-attribs ctx name attribs)
                               "return "
                               prn
                               "("
                               (univ-separated-list "," (map univ-field-name params))
                               ");')"))))
               (else
                (^assign name decl)))))

      ((python)
       (^ (univ-emit-fn-decl ctx name result-type params body modifier global?)
          (if (null? attribs)
              (^)
              (^ "\n"
                 (univ-emit-function-attribs ctx name attribs)))))

      ((ruby)
       (^ (if prim?

              (^ (univ-emit-fn-decl ctx name result-type params body modifier global?)
                 "\n")

              (let ((parameters
                     (univ-separated-list
                      ","
                      (map (lambda (x)
                             (^ (^local-var (univ-field-name x))
                                (if (univ-field-init x) (^ "=" (^bool #f)) (^))))
                           params))))
                (^assign
                 name
                 (univ-emit-fn-decl ctx #f result-type params body modifier))))

          (univ-emit-function-attribs ctx name attribs)))

      ((java);;TODO adapt to Java
       (^ (univ-emit-fn-decl ctx name result-type params body modifier global?)
          "\n"
          (univ-emit-function-attribs ctx name attribs)))

      (else
       (compiler-internal-error
        "univ-emit-function-declaration, unknown target")))))

(define (univ-emit-fn-decl
         ctx
         name
         result-type
         params
         body
         #!optional
         (modifier #f)
         (global? #f)
         (constructor-or-method? #f))
  (case (target-name (ctx-target ctx))

    ((js)
     (let* ((formals
             (univ-separated-list
              ","
              (map univ-field-name params)))
            (fn-name
             (and (or (not global?)
                      (not univ-js-define-globals-using-assignment))
                  name))
            (fn
             (^ (if (or fn-name
                        constructor-or-method?
                        (not (univ-compactness>=? ctx 1)))
                    (^ "function " (or fn-name "") "(" formals ") ")
                    (^ "(" formals ") => "))
                "{"
                (if body
                    (^indent body)
                    "")
                "}")))
       (if (or (not name) fn-name)
           fn
           (if (eq? global? 'expr)
               (^assign-expr name fn)
               (^var-declaration 'ctrlpt name fn global?)))))

    ((php)
     (let ((formals
            (univ-separated-list
             ","
             (map (lambda (x)
                    (^ (^local-var (univ-field-name x))
                       (if (univ-field-init x) (^ "=" (^bool #f)) (^))))
                  params))))
       (^ "function " (or name "") "(" formals ")"
          (if body
              (^ " {"
                 (^indent body)
                 "}")
              ";"))))

    ((python)
     (let ((formals
            (univ-separated-list
             ","
             (map (lambda (x)
                    (^ (^local-var (univ-field-name x))
                       (if (univ-field-init x) (^ "=" (^bool #f)) (^))))
                  params))))
       (^ "def " name "(" formals "):"
          (^indent
           (or body
               "\npass\n")))))

    ((ruby)
     (let ((formals
            (univ-separated-list
             ","
             (map (lambda (x)
                    (^ (^local-var (univ-field-name x))
                       (if (univ-field-init x) (^ "=" (^bool #f)) (^))))
                  params))))
       (if name

           (^ "def " name (if (null? params) (^) (^ "(" formals ")"))
              (if body
                  (^indent body)
                  "\n")
              "end")

           (^ "lambda {" (if (null? params) (^) (^ "|" formals "|"))
              (if body
                  (^indent body)
                  "")
              "}"))))

    ((java)
     (let ((formals
            (univ-separated-list
             ","
             (map (lambda (var-descr)
                    (univ-emit-var-decl ctx var-descr))
                  params))))
       (^ (if result-type (^ (^type result-type) " ") (^))
          (or name "") "(" formals ")"
          (if body
              (^ " {"
                 (^indent body)
                 "}")
              ";"))))

    ((go)
     (let ((formals
            (univ-separated-list
             ","
             (map (lambda (var-descr)
                    (univ-emit-var-decl ctx var-descr))
                  params))))
       (^ (if (eq? modifier 'virtual)
              ""
              (^ "func "
                 (if modifier
                     (^ (^parens (^ (^this) " " modifier)) " ")
                     "")))
          (or name "") "(" formals ")"
          (if (and result-type (not (eq? result-type 'noresult)))
              (^ " " (^type result-type))
              (^))
          (if body
              (^ " {"
                 (^indent body)
                 "}")
              (^)))))

    (else
     (compiler-internal-error
      "univ-emit-fn-decl, unknown target"))))

(define (univ-emit-fn-body ctx header gen-body)
  (and gen-body
       (univ-call-with-globals
        ctx
        gen-body
        (lambda (ctx body globals)
          (^ header globals body)))))

(define (univ-call-with-globals ctx gen cont)
  (with-new-resources-used
   ctx
   (lambda (ctx)

     (define (global-decl globals)
       (^ "global "
          (univ-separated-list
           ", "
           globals)))

     (let* ((result
             (gen ctx))
            (globals
             (if (eq? (univ-module-representation ctx) 'class)
                 '()
                 (let ((globals
                        (reverse (resource-set-stack (ctx-globals-used ctx)))))

                   #;
                   (begin
                     ;;TODO: remove
                     (define (used? x)
                       (or (resource-set-member? (ctx-resources-used-rd ctx) x)
                           (resource-set-member? (ctx-resources-used-wr ctx) x)))

                     (define (add! x)
                       (set! globals (cons x globals)))

                     (let loop ((num (- (univ-nb-gvm-regs ctx) 1)))
                       (if (>= num 0)
                           (begin
                             (if (used? num) (add! (gvm-state-reg ctx num)))
                             (loop (- num 1)))))

                     (if (used? 'sp)        (add! (gvm-state-sp ctx)))
                     (if (used? 'stack)     (add! (gvm-state-stack ctx)))
                     (if (used? 'peps)      (add! (gvm-state-peps ctx)))
                     (if (used? 'glo)       (add! (gvm-state-glo ctx)))
                     (if (used? 'nargs)     (add! (gvm-state-nargs ctx)))
                     (if (used? 'pollcount) (add! (gvm-state-pollcount ctx))))

                   globals))))
       (cont ctx
             result
             (if (null? globals)
                 (^)
                 (case (target-name (ctx-target ctx))
                   ((php)
                    (^ (global-decl globals) ";\n"))
                   ((python)
                    (^ (global-decl globals) "\n"))
                   (else
                    (^)))))))))

(define (univ-field-param ctx name)
  (if (eq? (target-name (ctx-target ctx)) 'java)
      (^ "_" name)
      name))

