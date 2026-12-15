(define (univ-objs-defs ctx)
  (let* ((objs-used (ctx-objs-used ctx))
         (stack (reverse (objs-used-stack objs-used)))
         (table (objs-used-table objs-used)))
    (let loop ((lst stack) (defs (univ-make-empty-defs)))
      (if (pair? lst)
          (loop (cdr lst)
                (let ((obj (car lst)))
                  (if (proc-obj? obj)
                      defs
                      (let ((state (table-ref table obj)))
                        (if (or (> (vector-ref state 0) 1) ;; use a variable?
                                (eq? (target-name (ctx-target ctx)) 'python)) ;; Python can't handle deep nestings
                            (let ((cst
                                   (vector-ref state 2))
                                  (val
                                   (car (vector-ref state 1))))
                              ;;(pp (list cst obj));;;;;;;;;;;;;;;
                              (set-car! (vector-ref state 1)
                                        (univ-emit-this-mod-field ctx cst #f))
                              (univ-add-field
                               defs
                               (univ-field
                                cst
                                (univ-obj-type obj)
                                val)))
                            defs)))))
          defs))))

(define (univ-obj-use ctx obj force-var? gen-expr)

  (define (use-cst cst)
    (if (eq? (univ-module-representation ctx) 'global)
        (use-global ctx (univ-emit-this-mod-field ctx cst #f))))

  (let* ((objs-used (ctx-objs-used ctx))
         (table (objs-used-table objs-used))
         (state (table-ref table obj #f)))
    (if state ;; don't add to table if obj was added before

        (begin
          (use-cst (vector-ref state 2))
          (vector-set! state 0 (+ (vector-ref state 0) 1)) ;; increment reference count
          (vector-ref state 1))

        (let* ((code
                (list #f))
               (cst
                (label->id ctx
                           univ-cst-prefix
                           (table-length table)
                           (if (not (eq? (univ-module-representation ctx) 'global))
                               ""
                               (ctx-module-name ctx))))
               (state
                (vector (if force-var? 2 1) code cst)))
          (use-cst cst)
          (table-set! table obj state)
          (set-car! code (gen-expr))
          (let ((stack (objs-used-stack objs-used)))
            (objs-used-stack-set! objs-used (cons obj stack)))
          code))))

(define (make-objs-used)
  (vector '()
          (make-table 'test: eq?)))

(define (objs-used-stack ou)        (vector-ref ou 0))
(define (objs-used-stack-set! ou x) (vector-set! ou 0 x))

(define (objs-used-table ou)        (vector-ref ou 1))
(define (objs-used-table-set! ou x) (vector-set! ou 1 x))

(define (univ-dump-procs global-ctx procs)

  (let ((proc-seen (queue-empty))
        (proc-left (queue-empty))
        (sharing-table (make-table)))

    (define (scan-obj obj)
      (if (and (proc-obj? obj)
               (proc-obj-code obj)
               (not (memq obj (queue->list proc-seen))))
          (begin
            (queue-put! proc-seen obj)
            (queue-put! proc-left obj))))

    (define (dump-proc p)

      (define (scan-bbs ctx bbs)
        (let* ((bb-done (make-stretchable-vector #f))
               (bb-todo (queue-empty))
               (ctrlpts (make-stretchable-vector #f))
               (ctrlpts-init (list #f))
               (debug-info-state (make-debug-info-state))
               (debug-info-init (list #f))
               (debug-info-ctrlpt-ids-rev '()))

          (define (todo-lbl-num! n)
            (queue-put! bb-todo (lbl-num->bb n bbs)))

          (define (scan-bb ctx bb)
            (if (stretchable-vector-ref bb-done (bb-lbl-num bb))
                (univ-make-empty-defs)
                (begin
                  (stretchable-vector-set! bb-done (bb-lbl-num bb) #t)
                  (scan-bb-all ctx bb))))

          (define (scan-bb-all ctx bb)
            (scan-gvm-label
             ctx
             (bb-label-instr bb)
             (lambda (ctx)
               (scan-bb-all-except-label ctx bb))))

          (define (scan-bb-all-except-label ctx bb)
            (let loop ((lst (bb-non-branch-instrs bb))
                       (rev-res '()))
              (if (pair? lst)
                  (loop (cdr lst)
                        (cons (scan-gvm-instr ctx (car lst))
                              rev-res))
                  (reverse
                   (cons (scan-gvm-instr ctx (bb-branch-instr bb))
                         rev-res)))))

          (define (scan-gvm-label ctx gvm-instr proc)

            (define (frame-info gvm-instr)
              (let* ((frame
                      (gvm-instr-frame gvm-instr))
                     (fs
                      (frame-size frame))
                     (vars
                      (reverse (frame-slots frame)))
                     (link
                      (pos-in-list ret-var vars)))
                (vector fs link)))

            (with-stack-base-offset
             ctx
             (- (frame-size (gvm-instr-frame gvm-instr)))
             (lambda (ctx)
               (let* ((id
                       (gvm-bb-use ctx (label-lbl-num gvm-instr) (ctx-ns ctx)))
                      (header
                       (case (label-type gvm-instr)

                         ((simple)
                          (^ "\n"))

                         ((entry)
                          (if (label-entry-rest? gvm-instr)
                              (^ (univ-emit-comment
                                  ctx
                                  (if (label-entry-closed? gvm-instr)
                                      "closure-entry-point (+rest)"
                                      "entry-point (+rest)"))
                                 "\n")
                              (^ (univ-emit-comment
                                  ctx
                                  (if (label-entry-closed? gvm-instr)
                                      "closure-entry-point"
                                      "entry-point"))
                                 "\n")))

                         ((return)
                          (^ (univ-emit-comment ctx "return-point")
                             "\n"))

                         ((task-entry)
                          (^ (univ-emit-comment ctx "task-entry-point")
                             "\n"))

                         ((task-return)
                          (^ (univ-emit-comment ctx "task-return-point")
                             "\n"))

                         (else
                          (compiler-internal-error
                           "scan-gvm-label, unknown label type"))))
                      (entry
                       (bbs-entry-lbl-num bbs))
                      (lbl-num
                       (label-lbl-num gvm-instr))
                      (parent?
                       (= lbl-num entry))
                      (jumpable-type
                       (case (label-type gvm-instr)
                         ((entry)  (if parent?
                                       'parententrypt
                                       'entrypt))
                         ((return) 'returnpt)
                         (else     'ctrlpt)))
                      (gen-body
                       (lambda (ctx)
                         (^ (if (let ((node
                                       (comment-get
                                        (gvm-instr-comment gvm-instr)
                                        'node)))
                                  (and node
                                       (node-env node)
                                       (debug? (node-env node))))
                                (^expr-statement
                                 (^call-prim
                                  (^rts-method-use 'println)
                                  (^ "\"*** entering " id "\"")))
                                "")

                            (case (label-type gvm-instr)

                              ((entry)
                               (univ-label-entry ctx
                                                 gvm-instr
                                                 jumpable-type
                                                 (univ-emit-mod-jumpable
                                                  ctx
                                                  (ctx-module-name ctx)
                                                  id
                                                  #f)))

                              (else
                               (^)))
                            (proc ctx))))
                      (ctrlpt-id
                       (stretchable-vector-length ctrlpts)))

                 (stretchable-vector-set!
                  ctrlpts
                  ctrlpt-id
                  (cons jumpable-type lbl-num))

                 (case (label-type gvm-instr)
                   ((entry return)
                    (let ((node
                           (comment-get
                            (gvm-instr-comment gvm-instr)
                            'node))
                          (frame
                           (gvm-instr-frame gvm-instr)))

                      (set! debug-info-ctrlpt-ids-rev
                        (cons ctrlpt-id
                              debug-info-ctrlpt-ids-rev))

                      (debug-info-add!
                       debug-info-state
                       node
                       (if (eq? (label-type gvm-instr) 'entry)
                           '()
                           (reverse (frame-slots frame)))
                       frame))))

                 (univ-jumpable-declaration-defs
                  ctx
                  #t ;; global?
                  id ;; name
                  jumpable-type ;; jumpable-type
                  '() ;; params
                  (append ;; attribs

                   (list
                    (univ-field 'id
                                'int
                                (^int ctrlpt-id)
                                '(inherited))
                    (univ-field 'parent
                                'parententrypt
                                (cond ((and parent?
                                            (univ-parent-entry-point-has-null-parent? ctx))
                                       (^null))
                                      ((and parent?
                                            (eq? (univ-procedure-representation ctx)
                                                 'class))
                                       (^this))
                                      (else
                                       (let ((the-ns (ctx-ns ctx)))
                                         (lambda (ctx2)
                                           (let ((ns (ctx-ns ctx2)))
                                             (ctx-ns-set! ctx2 the-ns)
                                             (let ((x (univ-ctrlpt-reference
                                                       ctx2
                                                       entry)))
                                               (ctx-ns-set! ctx2 ns)
                                               x))))))
                                '(inherited)))

                   (if (eq? jumpable-type 'ctrlpt)

                       '()

                       (if (eq? jumpable-type 'returnpt)

                           (let ((info (frame-info gvm-instr)))
                             (list
                              (univ-field 'fs
                                          'int
                                          (^int (vector-ref info 0))
                                          '(inherited))
                              (univ-field 'link
                                          'int
                                          (^int (+ (vector-ref info 1) 1))
                                          '(inherited))))

                           (append
                            (list
                             (univ-field
                              'nfree
                              'int
                              (if (label-entry-closed? gvm-instr)
                                  (let* ((frame (gvm-instr-frame gvm-instr))
                                         (nfree (length (frame-closed frame))))
                                    (^int nfree))
                                  (^int -1))
                              '(inherited)))
                            (if parent?
                                (list
                                 (univ-field 'name
                                             'symbol
                                             (lambda (ctx)
                                               (univ-prm-name
                                                ctx
                                                (proc-obj-name p)))
                                             '(inherited))
                                 (univ-field 'ctrlpts
                                             '(array ctrlpt)
                                             ctrlpts-init
                                             '(inherited))
                                 (univ-field 'info
                                             'scmobj
                                             debug-info-init
                                             '(inherited))
                                 (univ-field 'prim
                                             'bool
                                             (lambda (ctx)
                                               (^bool (proc-obj-primitive? p)))
                                             '(inherited)))
                                '())))))

                  (univ-emit-fn-body ctx header gen-body)))))) ;; body

          (define (unwind-stack? gvm-instr)
            (let ((node (comment-get (gvm-instr-comment gvm-instr) 'node)))
              (and node (not (intrs-enabled? (node-env node))) 'unwind)))

          (define (scan-gvm-instr ctx gvm-instr)

            ;; TODO: combine with scan-gvm-opnd
            (define (scan-opnd gvm-opnd)
              (cond ((not gvm-opnd))
                    ((lbl? gvm-opnd)
                     (todo-lbl-num! (lbl-num gvm-opnd)))
                    ((obj? gvm-opnd)
                     (scan-obj (obj-val gvm-opnd)))
                    ((clo? gvm-opnd)
                     (scan-opnd (clo-base gvm-opnd)))))

            ;;(write-gvm-instr gvm-instr ##stderr-port)(newline ##stderr-port);;;;;;;;;;;;;;;;;;

            ;; TODO: combine with scan-gvm-opnd
            (case (gvm-instr-type gvm-instr)

              ((apply)
               (for-each scan-opnd (apply-opnds gvm-instr))
               (if (apply-loc gvm-instr)
                   (scan-opnd (apply-loc gvm-instr))))

              ((copy)
               (scan-opnd (copy-opnd gvm-instr))
               (scan-opnd (copy-loc gvm-instr)))

              ((close)
               (for-each (lambda (parms)
                           (scan-opnd (closure-parms-loc parms))
                           (scan-opnd (make-lbl (closure-parms-lbl parms)))
                           (for-each scan-opnd (closure-parms-opnds parms)))
                         (close-parms gvm-instr)))

              ((ifjump)
               (for-each scan-opnd (ifjump-opnds gvm-instr)))

              ((switch)
               (scan-opnd (switch-opnd gvm-instr))
               (for-each (lambda (c) (scan-obj (switch-case-obj c)))
                         (switch-cases gvm-instr)))

              ((jump)
               (scan-opnd (jump-opnd gvm-instr))
               (if (jump-ret gvm-instr)
                   (todo-lbl-num! (jump-ret gvm-instr)))))

            (case (gvm-instr-type gvm-instr)

              ((apply)
               (let ((loc (apply-loc gvm-instr))
                     (prim (apply-prim gvm-instr))
                     (opnds (apply-opnds gvm-instr)))
                 (let ((proc (proc-obj-inline prim)))
                   (if (not proc)

                       (compiler-internal-error
                        "scan-gvm-instr, unknown 'prim'" prim)

                       (proc
                        ctx
                        (lambda (result)
                          (cond (loc ;; result is needed?
                                 (^setloc loc (or result (^void-obj))))
                                ;; if result is not needed, don't generate expression
                                ;;(result
                                ;; (^expr-statement result))
                                (else
                                 (^))))
                        opnds)))))

              ((copy)
               (let ((loc (copy-loc gvm-instr))
                     (opnd (copy-opnd gvm-instr)))
                 (if opnd
                     (begin
                       (scan-gvm-opnd ctx loc);;;;;;;;;;;;;;;; needed?
                       (scan-gvm-opnd ctx opnd)
                       (^setloc loc (^getopnd opnd)))
                     (^))))

              ((close)
               (let ()

                 (define (alloc lst rev-loc-names)
                   (if (pair? lst)

                       (let* ((parms (car lst))
                              (lbl (closure-parms-lbl parms))
                              (loc (closure-parms-loc parms))
                              (opnds (closure-parms-opnds parms)))
                         (univ-closure-alloc
                          ctx
                          lbl
                          (map (lambda (opnd)
                                 (cond ((assv opnd rev-loc-names) => cdr)
                                       ((memv opnd (map closure-parms-loc lst))
                                        (^null))
                                       (else
                                        (^getopnd opnd))))
                               opnds)
                          (lambda (name)
                            (alloc (cdr lst)
                                   (cons (cons loc name)
                                         rev-loc-names)))))

                       (init (close-parms gvm-instr) (reverse rev-loc-names))))

                 (define (init lst loc-names)
                   (if (pair? lst)

                       (let* ((parms (car lst))
                              (loc (closure-parms-loc parms))
                              (opnds (closure-parms-opnds parms))
                              (loc-name (assv loc loc-names)))
                         (let loop ((i 1) ;; 0
                                    (opnds opnds) ;; (cons (make-lbl lbl) opnds)
                                    (rev-code '()))
                           (if (pair? opnds)
                               (let ((opnd (car opnds)))
                                 (loop (+ i 1)
                                       (cdr opnds)
                                       (cons (if (and (assv opnd loc-names)
                                                      (memv opnd (map closure-parms-loc lst)))
                                                 (^setclo
                                                  (cdr loc-name)
                                                  i
                                                  (cdr (assv opnd loc-names)))
                                                 (^))
                                             rev-code)))
                               (^ (reverse rev-code)
                                  (init (cdr lst) loc-names)))))

                       (map
                        (lambda (loc-name)
                          (let* ((loc (car loc-name))
                                 (name (cdr loc-name)))
                            (^setloc loc name)))
                        loc-names)))

                 (alloc (close-parms gvm-instr) '())))

              ((ifjump)
               (let ((test (ifjump-test gvm-instr))
                     (opnds (ifjump-opnds gvm-instr))
                     (true (ifjump-true gvm-instr))
                     (false (ifjump-false gvm-instr))
                     (fs (frame-size (gvm-instr-frame gvm-instr)))
                     (poll? (or (ifjump-poll? gvm-instr)
                                (unwind-stack? gvm-instr))))

                 (let ((proc (proc-obj-test test)))
                   (if (not proc)

                       (compiler-internal-error
                        "scan-gvm-instr, unknown 'test'" test)

                       (proc
                        ctx
                        (lambda (result)
                          (cond ((eq? result #f)
                                 (jump-to-label ctx false fs poll?))
                                ((eq? result #t)
                                 (jump-to-label ctx true fs poll?))
                                (else
                                 (^if result
                                      (jump-to-label ctx true fs poll?)
                                      (jump-to-label ctx false fs poll?)))))
                        opnds)))))

              ((switch)
               ;; TODO
               ;; (switch-opnd gvm-instr)
               ;; (switch-cases gvm-instr)
               ;; (switch-poll? gvm-instr)
               ;; (switch-default gvm-instr)
               (univ-throw ctx "\"switch GVM instruction unimplemented\""))

              ((jump)
               ;; TODO
               ;; (jump-safe? gvm-instr)
               ;; test: (jump-poll? gvm-instr)

               (let ((nb-args (jump-nb-args gvm-instr))
                     (safe? (jump-safe? gvm-instr))
                     (opnd (jump-opnd gvm-instr))
                     (ret (jump-ret gvm-instr))
                     (fs (frame-size (gvm-instr-frame gvm-instr)))
                     (poll? (or (jump-poll? gvm-instr)
                                (unwind-stack? gvm-instr))))

                 (or (and (obj? opnd)
                          (proc-obj? (obj-val opnd))
                          nb-args
                          (let* ((proc (obj-val opnd))
                                 (jump-inliner (proc-obj-jump-inline proc)))
                            (and jump-inliner
                                 (jump-inliner ctx ret nb-args poll? safe? fs))))

                     (let ((setup-return-addr
                            (if ret
                                (^ (if (eqv? opnd return-addr-reg) ;; destination in location of ret addr?
                                       (let* ((spare-reg
                                               (make-reg (+ (targ-nb-arg-regs) 1)))
                                              (move-to-spare-reg
                                               (^setloc spare-reg
                                                        (^getopnd opnd))))
                                         (set! opnd spare-reg)
                                         move-to-spare-reg)
                                       (^))
                                   (^setloc return-addr-reg
                                            (^getopnd (make-lbl ret))))
                                (^))))

                       (^ setup-return-addr

                          (if nb-args
                              (^setnargs nb-args)
                              (^))

                          (or (and (lbl? opnd)
                                   (jump-to-label ctx (lbl-num opnd) fs poll?))

                              (with-stack-pointer-adjust
                               ctx
                               (+ fs
                                  (ctx-stack-base-offset ctx))
                               (lambda (ctx)
                                 (^return-poll
                                  (if (jump-safe? gvm-instr)
                                      (if (glo? opnd)
                                          (^call-prim
                                           (^rts-method-use 'check_procedure_glo)
                                           (scan-gvm-opnd ctx opnd)
                                           (^obj (glo-name opnd)))
                                          (^call-prim
                                           (^rts-method-use 'check_procedure)
                                           (scan-gvm-opnd ctx opnd)))
                                      (cond ((lbl? opnd)
                                             (todo-lbl-num! (lbl-num opnd))
                                             (gvm-lbl-use ctx opnd))
                                            ((and (obj? opnd)
                                                  (proc-obj? (obj-val opnd)))
                                             (^obj-proc-as 'jumpable
                                                           (obj-val opnd)))
                                            (else
                                             (^downupcast*
                                              (if nb-args 'entrypt 'returnpt)
                                              'jumpable
                                              (^getopnd opnd)))))
                                  poll?
                                  (and

                                   (univ-compactness>=? ctx 7)

                                   ;; avoid call optimization on globals
                                   ;; because some VMs, such as V8 and PyPy,
                                   ;; use a counterproductive speculative
                                   ;; optimization (which slows
                                   ;; down fib by an order of magnitude!)
                                   (not (reg? opnd))

                                   (case (target-name (ctx-target ctx))
                                     ((php)
                                      ;; avoid call optimization on PHP
                                      ;; because it generates syntactically
                                      ;; incorrect code (PHP grammar issue)
                                      #f)
                                     ((go)
                                      ;; avoid call optimization on go
                                      ;; because there is no speed advantage
                                      ;; to do it
                                      #f)
                                     (else
                                      #t))))))))))))

              (else
               (compiler-internal-error
                "scan-gvm-instr, unknown 'gvm-instr':"
                gvm-instr))))

          (define (jump-to-label ctx n jump-fs poll?)
            (with-stack-pointer-adjust
             ctx
             (+ jump-fs
                (ctx-stack-base-offset ctx))
             (lambda (ctx)

               (define (cont)
                 (cond ((and (not (univ-compactness>=? ctx 6))
                             (ctx-allow-jump-destination-inlining? ctx)
                             (let* ((bb (lbl-num->bb n bbs))
                                    (label-instr (bb-label-instr bb)))
                               (and (eq? (label-type label-instr) 'simple)
                                    (or (= (length (bb-precedents bb)) 1)
                                        (= (length (bb-non-branch-instrs bb)) 0))))) ;; very short destination bb?
                        (let* ((bb (lbl-num->bb n bbs))
                               (label-instr (bb-label-instr bb))
                               (label-fs (frame-size (gvm-instr-frame label-instr))))
                          (with-stack-base-offset
                           ctx
                           (- label-fs)
                           (lambda (ctx)
                             (with-allow-jump-destination-inlining?
                              ctx
                              (= (length (bb-precedents bb)) 1) ;; #f
                              (lambda (ctx)
                                (scan-bb-all-except-label ctx bb)))))))

                       (else
                        (^return-jump
                         (scan-gvm-opnd ctx (make-lbl n))))))

               (univ-emit-poll-or-continue ctx (scan-gvm-opnd ctx (make-lbl n)) poll? cont))))

          (define (scan-gvm-opnd ctx gvm-opnd)
            (if (lbl? gvm-opnd)
                (todo-lbl-num! (lbl-num gvm-opnd)))
            (^getopnd gvm-opnd));;;;;;;;;;;;;;;;;;;;;;;scan-gvm-loc ?

          (todo-lbl-num! (bbs-entry-lbl-num bbs))

          (let* ((bbs-defs
                  (let loop ((defs (univ-make-empty-defs)))
                    (if (queue-empty? bb-todo)
                        defs
                        (loop (univ-defs-combine
                               defs
                               (scan-bb ctx (queue-get! bb-todo)))))))
                 (init1
                  (let* ((lbl
                          (make-lbl (bbs-entry-lbl-num bbs)))
                         (entry-id
                          (gvm-lbl-use ctx lbl))
                         (ctrlpts-array
                          (^array-literal
                           (univ-ctrlpt-reference-type ctx)
                           (map (lambda (jt-n)
                                  (let* ((jumpable-type (car jt-n))
                                         (n (cdr jt-n)))
                                    (^upcast* jumpable-type
                                              'ctrlpt
                                              (univ-ctrlpt-reference ctx n))))
                                (stretchable-vector->list ctrlpts)))))
                    (if (eq? (univ-ctrlpt-reference-type ctx) 'str)

                        (begin
                          (set-car! ctrlpts-init ctrlpts-array)
                          (lambda (ctx) (^)))

                        (begin
                          (set-car! ctrlpts-init (^null))
                          (lambda (ctx)
                            (if (univ-use-ctrlpt-init? ctx)
                                (^)
                                (^ "\n"
                                   (univ-with-ctrlpt-attribs
                                    ctx
                                    #f
                                    entry-id
                                    (lambda ()
                                      (univ-set-ctrlpt-attrib
                                       ctx
                                       entry-id
                                       'ctrlpts
                                       ctrlpts-array))))))))))
                 (init2
                  (lambda (ctx)
                    (let ((name (string->symbol (proc-obj-name p))))
                      (if (univ-use-ctrlpt-init? ctx)
                          (begin
                            (if (proc-obj-primitive? p)
                                ;; global variable will be implicitly defined
                                ;; by parententrypt_init
                                (univ-glo-dependency ctx name 'wr))
                            (^))
                          (^ "\n"
                             ;; p is a parententrypt
                             (^setpeps name (^obj-proc-as 'parententrypt p))
                             (if (proc-obj-primitive? p)
                                 (^setglo name (^obj-proc-as 'scmobj p))
                                 (^))))))))

            (let* ((ctrlpt-ids
                    (list->vector (reverse debug-info-ctrlpt-ids-rev)))
                   (debug-info
                    (debug-info-generate
                     debug-info-state
                     (lambda (i) (vector-ref ctrlpt-ids i))
                     sharing-table)))
              (set-car! debug-info-init (^obj debug-info)))

            (univ-add-init (univ-add-init bbs-defs init1) init2))))

      (let ((ctx (make-ctx
                  (ctx-target global-ctx)
                  (ctx-semantics-changing-options global-ctx)
                  (ctx-semantics-preserving-options global-ctx)
                  (ctx-module-name global-ctx)
                  (ctx-rts-module-name global-ctx)
                  (ctx-ns-prefix global-ctx)
                  (ctx-ns-prefix-class global-ctx)
                  (scheme-id->c-id (proc-obj-name p))
                  (ctx-objs-used global-ctx)
                  (ctx-rtlib-features-used global-ctx)
                  (ctx-glo-used global-ctx)
                  (ctx-decls global-ctx)
                  (ctx-inits global-ctx)
                  (ctx-imports global-ctx)
                  (ctx-label-table global-ctx)
                  (ctx-label-ns global-ctx))))
        (let ((x (proc-obj-code p)))
          (if (bbs? x)
              (scan-bbs ctx x)
              (univ-make-empty-defs)))))

    (for-each scan-obj procs)

    (let loop ((defs (univ-make-empty-defs)))
      (if (queue-empty? proc-left)
          defs
          (loop (univ-defs-combine defs (dump-proc (queue-get! proc-left))))))))

