(univ-define-prim "##make-s32vector" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 #!optional (arg2 #f))
     (return
      (^call-prim
       (^rts-method-use 'make_s32vector)
       (^fixnum-unbox arg1)
       (^cast* 's32
               (^s32-unbox
                (or arg2
                    (^fixnum-box (^int 0))))))))))

(univ-define-prim "##s32vector-length" #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return
      (^fixnum-box
       (^s32vector-length arg))))))

(univ-define-prim "##s32vector-ref" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^s32-box
       (^s32vector-ref arg1
                       (^fixnum-unbox arg2)))))))

(univ-define-prim "##s32vector-set!" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2 arg3)
     (^ (^s32vector-set! arg1
                         (^fixnum-unbox arg2)
                         (^cast* 's32
                                 (^s32-unbox arg3)))
        (return arg1)))))

(univ-define-prim "##s32vector-shrink!" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (^ (^s32vector-shrink! arg1
                           (^fixnum-unbox arg2))
        (return arg1)))))

(univ-define-prim-bool "##s64vector?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (return (^s64vector? arg1)))))

(univ-define-prim "##s64vector" #t
  (make-translated-operand-generator
   (lambda (ctx return . args)
     (return
      (^s64vector-box
       (^array-literal
        's64
        (map (lambda (arg)
               (^cast* 's64
                       (^s64-unbox arg)))
             args)))))))

(univ-define-prim "##make-s64vector" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 #!optional (arg2 #f))
     (return
      (^call-prim
       (^rts-method-use 'make_s64vector)
       (^fixnum-unbox arg1)
       (^cast* 's64
               (^s64-unbox
                (or arg2
                    (^fixnum-box (^int 0))))))))))

(univ-define-prim "##s64vector-length" #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return
      (^fixnum-box
       (^s64vector-length arg))))))

(univ-define-prim "##s64vector-ref" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^s64-box
       (^s64vector-ref arg1
                       (^fixnum-unbox arg2)))))))

(univ-define-prim "##s64vector-set!" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2 arg3)
     (^ (^s64vector-set! arg1
                         (^fixnum-unbox arg2)
                         (^cast* 's64
                                 (^s64-unbox arg3)))
        (return arg1)))))

(univ-define-prim "##s64vector-shrink!" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (^ (^s64vector-shrink! arg1
                           (^fixnum-unbox arg2))
        (return arg1)))))

(univ-define-prim-bool "##f32vector?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (return (^f32vector? arg1)))))

(univ-define-prim "##f32vector" #t
  (make-translated-operand-generator
   (lambda (ctx return . args)
     (return
      (^f32vector-box
       (^array-literal
        'f32
        (map (lambda (arg)
               (^cast* 'f32
                       (^flonum-unbox arg)))
             args)))))))

(univ-define-prim "##make-f32vector" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 #!optional (arg2 #f))
     (return
      (^call-prim
       (^rts-method-use 'make_f32vector)
       (^fixnum-unbox arg1)
       (^cast* 'f32
               (if arg2
                   (^flonum-unbox arg2)
                   (^float targ-inexact-+0))))))))

(univ-define-prim "##f32vector-length" #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return
      (^fixnum-box
       (^f32vector-length arg))))))

(univ-define-prim "##f32vector-ref" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^flonum-box
       (^f32vector-ref arg1
                       (^fixnum-unbox arg2)))))))

(univ-define-prim "##f32vector-set!" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2 arg3)
     (^ (^f32vector-set! arg1
                         (^fixnum-unbox arg2)
                         (^cast* 'f32
                                 (^flonum-unbox arg3)))
        (return arg1)))))

(univ-define-prim "##f32vector-shrink!" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (^ (^f32vector-shrink! arg1
                            (^fixnum-unbox arg2))
        (return arg1)))))

(univ-define-prim-bool "##f64vector?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (return (^f64vector? arg1)))))

(univ-define-prim "##f64vector" #t
  (make-translated-operand-generator
   (lambda (ctx return . args)
     (return
      (^f64vector-box
       (^array-literal
        'f64
        (map (lambda (arg)
               (^cast* 'f64
                       (^flonum-unbox arg)))
             args)))))))

(univ-define-prim "##make-f64vector" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 #!optional (arg2 #f))
     (return
      (^call-prim
       (^rts-method-use 'make_f64vector)
       (^fixnum-unbox arg1)
       (if arg2
           (^flonum-unbox arg2)
           (^float targ-inexact-+0)))))))

(univ-define-prim "##f64vector-length" #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return
      (^fixnum-box
       (^f64vector-length arg))))))

(univ-define-prim "##f64vector-ref" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^flonum-box
       (^f64vector-ref arg1
                       (^fixnum-unbox arg2)))))))

(univ-define-prim "##f64vector-set!" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2 arg3)
     (^ (^f64vector-set! arg1
                         (^fixnum-unbox arg2)
                         (^flonum-unbox arg3))
        (return arg1)))))

(univ-define-prim "##f64vector-shrink!" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (^ (^f64vector-shrink! arg1
                            (^fixnum-unbox arg2))
        (return arg1)))))

(univ-define-prim-bool "##string?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (return (^string? arg1)))))

(univ-define-prim "##string" #f
  (make-translated-operand-generator
   (lambda (ctx return . args)
     (return
      (^string-box
       (^array-literal 'unicode (map (lambda (x) (^char-unbox x)) args)))))))

(univ-define-prim "##make-string" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 #!optional (arg2 #f))
     (return
      (^call-prim
       (^rts-method-use 'make_string)
       (^fixnum-unbox arg1)
       (if arg2
           (^char-unbox arg2)
           (^chr-fromint 0)))))))

(univ-define-prim "##string-length" #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return
      (^fixnum-box
       (^string-length arg))))))

(univ-define-prim "##string-ref" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^char-box
       (^string-ref (^string-unbox arg1)
                    (^fixnum-unbox arg2)))))))

(univ-define-prim "##string-set!" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2 arg3)
     (^ (^string-set! (^string-unbox arg1)
                      (^fixnum-unbox arg2)
                      (^char-unbox arg3))
        (return arg1)))))

(univ-define-prim "##string-shrink!" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (^ (^string-shrink! arg1
                         (^fixnum-unbox arg2))
        (return arg1)))))

(univ-define-prim-bool "##structure?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (return (^structure? arg1)))))

(univ-define-prim-bool "##structure-direct-instance-of?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return (^&& (^structure? arg1)
                  (^eq? (^structure-ref (^structure-ref arg1 0) 1)
                        (^cast*-scmobj arg2)))))))

(univ-define-prim-bool "##structure-instance-of?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return (^call-prim
              (^rts-method-use 'structure_instance_of)
              (^cast*-scmobj arg1)
              (^cast*-scmobj arg2))))))

(univ-define-prim "##structure-type" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (return (^structure-ref arg1 0)))))

(univ-define-prim "##structure-type-set!" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (^ (^structure-set! arg1 0 arg2)
        (return arg1)))))

(univ-define-prim "##make-structure" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^call-prim
       (^rts-method-use 'make_structure)
       arg1
       (^fixnum-unbox arg2))))))

(univ-define-prim "##structure-length" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (return
      (^fixnum-box (^array-length (^structure-unbox arg1)))))))

(univ-define-prim "##structure" #t
  (make-translated-operand-generator
   (lambda (ctx return . args)
     (return (^structure-box (^array-literal 'scmobj args))))))

;;TODO: ("##structure-ref"                (4)   #f ()    0    (#f)    extended)
;;TODO: ("##structure-set!"               (5)   #t ()    0    (#f)    extended)
;;TODO: ("##direct-structure-ref"         (4)   #f ()    0    (#f)    extended)
;;TODO: ("##direct-structure-set!"        (5)   #t ()    0    (#f)    extended)

(univ-define-prim "##unchecked-structure-ref" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2 arg3 arg4)
     (return (^structure-ref arg1
                             (^fixnum-unbox arg2))))))

(univ-define-prim "##unchecked-structure-set!" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2 arg3 arg4 arg5)
     (^ (^structure-set! arg1
                         (^fixnum-unbox arg3)
                         arg2)
        (return arg1)))))

(univ-define-prim "##unchecked-structure-cas!" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2 arg3 arg4 arg5 arg6)
     (let ((tmp (^local-var (univ-gensym ctx 'tmp))))
       (^ (^var-declaration
           'scmobj
           tmp
           (^structure-ref arg1
                           (^fixnum-unbox arg4)))
          (^if (^eq? tmp arg3)
               (^structure-set! arg1
                                (^fixnum-unbox arg4)
                                arg2))
          (return tmp))))))

;;TODO: ("##type-id"                      (1)   #f ()    0    #f      extended)
;;TODO: ("##type-name"                    (1)   #f ()    0    #f      extended)
;;TODO: ("##type-flags"                   (1)   #f ()    0    #f      extended)
;;TODO: ("##type-super"                   (1)   #f ()    0    #f      extended)
;;TODO: ("##type-fields"                  (1)   #f ()    0    #f      extended)

;; Tables

(univ-define-prim "##univ-table-make-hashtable" #f
  (make-translated-operand-generator
   (lambda (ctx return weak-keys weak-values)
     (let ((weak-keys (^boolean-unbox weak-keys))
           (weak-values (^boolean-unbox weak-values)))
       (case (target-name (ctx-target ctx))
         ((python ruby)
          (return (^if-expr 'scmobj
                            (^and weak-keys weak-values)
                            (^new* (^rts-class-use 'hashtable_weak_keys_values) '())
                            (^if-expr 'scmobj
                                      weak-keys
                                      (^new* (^rts-class-use 'hashtable_weak_keys) '())
                                      (^if-expr 'scmobj
                                                weak-values
                                                (^new* (^rts-class-use 'hashtable_weak_values) '())
                                                (^new* (^rts-class-use 'hashtable) '()))))))
         ((js)
          ;; Note : WeakMap in javascript is a Map object with weak-keys.
          ;; However, a WeakMap's keys are not enumerable, which makes functions
          ;; such as table-for-each and table->list impossible to implement
          (return (^new* 'Map '())))
         ((php)
          (return (^new* (^rts-class-use 'hashtable) '())))
         ((java)
          (return (^call-member (^new* (^rts-class-use 'hashtable) '()) 'init weak-keys weak-values)))
         ((go)
          (^ "~~~TODO4:univ-table-make-hashtable~~~"))
         (else
          (compiler-internal-error
           "##univ-table-make-hashtable, unknown target")))))))

(univ-define-prim "##univ-table-key-exists?" #f
  (make-translated-operand-generator
   (lambda (ctx return dict key)
     (return
      (^boolean-box
       (case (target-name (ctx-target ctx))
         ((python ruby)
          (^dict-key-exists? dict key))
         ((js php java)
          (^call-member dict 'has key))
         ((go)
          (^ "~~~TODO4:univ-table-key-exists?~~~"))
         (else
          (compiler-internal-error
           "##univ-table-key-exists?, unknown target"))))))))

(univ-define-prim "##univ-table-keys" #f
  (make-translated-operand-generator
   (lambda (ctx return dict)
     (return
       (case (target-name (ctx-target ctx))
         ((python ruby php java)
          (^call-member dict 'keys_list))
         ((js)
          ;; TODO : IE and old browsers compatibility
          (^call-prim
           (^rts-method-use 'hostarray2list)
           (^call-member 'Array 'from
                         (^call-member dict 'keys))))
         ((go)
          (^ "~~~TODO4:univ-table-keys~~~"))
         (else
          (compiler-internal-error
           "##univ-table-keys, unknown target")))))))

(univ-define-prim "##univ-table-ref" #f
  (make-translated-operand-generator
   (lambda (ctx return dict key)
     (return
      (case (target-name (ctx-target ctx))
        ((python ruby)
         (^dict-get 'scmobj dict key))
        ((js php java)
         (^call-member dict 'get key))
        ((go)
         (^ "~~~TODO4:univ-table-ref~~~"))
        (else
         (compiler-internal-error
          "##univ-table-ref, unknown target")))))))

(univ-define-prim "##univ-table-set!" #f
  (make-translated-operand-generator
   (lambda (ctx return dict key val)
     (^
      (case (target-name (ctx-target ctx))
        ((python ruby)
         (^dict-set 'scmobj dict key val))
        ((js php java)
         (^expr-statement
          (^call-member dict 'set key val)))
        ((go)
         (^ "~~~TODO4:univ-table-set!~~~"))
        (else
         (compiler-internal-error
          "##univ-table-set!, unknown target")))
      (return (^void))))))

(univ-define-prim "##univ-table-delete" #f
  (make-translated-operand-generator
   (lambda (ctx return dict key)
     (^
      (case (target-name (ctx-target ctx))
        ((python ruby)
         (^dict-delete dict key))
        ((js php java)
         (^expr-statement
          (^call-member dict 'delete key)))
         ((go)
          (^ "~~~TODO4:univ-table-delete~~~"))
        (else
         (compiler-internal-error
          "##univ-table-delete, unknown target")))
      (return (^void))))))

(univ-define-prim "##univ-table-length" #f
  (make-translated-operand-generator
   (lambda (ctx return dict)
     (return
      (^fixnum-box
       (case (target-name (ctx-target ctx))
         ((python ruby)
          (^dict-length dict))
         ((js)
          (^member dict 'size))
         ((php java)
          (^call-member dict 'size))
         ((go)
          (^ "~~~TODO4:univ-table-length~~~"))
         (else
          (compiler-internal-error
           "##univ-table-length, unknown target"))))))))

(univ-define-prim-bool "##symbol?" #t
  (make-translated-operand-generator
   (lambda (ctx return obj)
     (return (^symbol? obj)))))

(univ-define-prim "##string->symbol" #f
  (make-translated-operand-generator
   (lambda (ctx return name)
     (return (^symbol-box (^string->str name))))))

(univ-define-prim "##make-uninterned-symbol" #f
  (make-translated-operand-generator
   (lambda (ctx return name hash)
     (return (^symbol-box-uninterned (^string->str name) name hash)))))

(univ-define-prim "##symbol-name" #f
  (make-translated-operand-generator
   (lambda (ctx return sym)
     ;;;;FIXME for host representation
     (return (^field 'name (^cast* 'symbol sym))))))

(univ-define-prim "##symbol-name-set!" #f
  (make-translated-operand-generator
   (lambda (ctx return sym name)
     (^ (^assign (^field 'name (^cast* 'symbol sym)) name)
        (return sym)))))

(univ-define-prim "##symbol-hash" #f
  (make-translated-operand-generator
   (lambda (ctx return sym)
     ;;;;FIXME for host representation
     (return (^field 'hash (^cast* 'symbol sym))))))

(univ-define-prim "##symbol-hash-set!" #f
  (make-translated-operand-generator
   (lambda (ctx return sym hash)
     (^ (^assign (^field 'hash (^cast* 'symbol sym)) hash)
        (return sym)))))

(univ-define-prim "##symbol-interned?" #f
  (make-translated-operand-generator
   (lambda (ctx return sym)
     (return (^field 'interned (^cast* 'symbol sym))))));;;;FIXME for host representation

(univ-define-prim "##symbol->string?" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (let ((tmp (^local-var (univ-gensym ctx 'tmp))))
       (^ (^var-declaration 'scmobj tmp (^field 'name (^cast* 'symbol arg1)))
          (return (^if-expr 'scmobj (^fixnum? tmp) (^obj #f) tmp)))))))

(univ-define-prim-bool "##keyword?" #t
  (make-translated-operand-generator
   (lambda (ctx return obj)
     (return (^keyword? obj)))))

(univ-define-prim "##string->keyword" #f
  (make-translated-operand-generator
   (lambda (ctx return name)
     (return (^keyword-box (^string->str name))))))

(univ-define-prim "##make-uninterned-keyword" #f
  (make-translated-operand-generator
   (lambda (ctx return name hash)
     (return (^keyword-box-uninterned (^string->str name) name hash)))))

(univ-define-prim "##keyword-name" #f
  (make-translated-operand-generator
   (lambda (ctx return key)
     ;;;;FIXME for host representation
     (return (^field 'name (^cast* 'keyword key))))))

(univ-define-prim "##keyword-name-set!" #f
  (make-translated-operand-generator
   (lambda (ctx return key name)
     (^ (^assign (^field 'name (^cast* 'keyword key)) name)
        (return key)))))

(univ-define-prim "##keyword-hash" #f
  (make-translated-operand-generator
   (lambda (ctx return key)
     ;;;;FIXME for host representation
     (return (^field 'hash (^cast* 'keyword key))))))

(univ-define-prim "##keyword-hash-set!" #f
  (make-translated-operand-generator
   (lambda (ctx return key hash)
     (^ (^assign (^field 'hash (^cast* 'keyword key)) hash)
        (return key)))))

(univ-define-prim "##keyword-interned?" #f
  (make-translated-operand-generator
   (lambda (ctx return key)
     (return (^field 'interned (^cast* 'keyword key))))));;;;FIXME for host representation

(univ-define-prim "##keyword->string?" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (let ((tmp (^local-var (univ-gensym ctx 'tmp))))
       (^ (^var-declaration 'scmobj tmp (^field 'name (^cast* 'keyword arg1)))
          (return (^if-expr 'scmobj (^fixnum? tmp) (^obj #f) tmp)))))))

(univ-define-prim-bool "##closure?" #t
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (return (^closure? arg1)))))

(univ-define-prim "##make-closure" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^call-prim
       (^rts-method-use 'make_closure)
       (^cast* 'ctrlpt arg1)
       (^fixnum-unbox arg2))))))

(univ-define-prim "##closure-length" #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^fixnum-box (^closure-length arg))))))

(univ-define-prim "##closure-code" #f
  (make-translated-operand-generator
   (lambda (ctx return arg)
     (return (^closure-code arg)))))

(univ-define-prim "##closure-ref" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return (^closure-ref arg1
                           (^fixnum-unbox arg2))))))

(univ-define-prim "##closure-set!" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2 arg3)
     (^ (^closure-set! arg1
                       (^fixnum-unbox arg2)
                       arg3)
        (return arg1)))))

(univ-define-prim "##make-subprocedure" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1 arg2)
     (return
      (^call-prim
       (^rts-method-use 'make_subprocedure)
       (^cast* 'parententrypt arg1)
       (^fixnum-unbox arg2))))))

(univ-define-prim "##subprocedure-id" #f
  (make-translated-operand-generator
   (lambda (ctx return arg1)
     (univ-call-with-ctrlpt-attrib
      ctx
      arg1
      'ctrlpt
      'id
      (lambda (result)
        (return (^fixnum-box result)))))))

