;;;----------------------------------------------------------------------------

;;;; Front-end of GAMBIT compiler

;;;----------------------------------------------------------------------------

;; sample use:
;;
;; (cf "tak" '((target C)) #f)    -- compile tak.scm to tak.c with C back-end
;; (cf "tak" '() #f)              -- compile tak.scm with default back-end
;; (cf "tak" '() "foo.c")         -- compile tak.scm to foo.c
;; (cf "tak" '((verbose)) #f)     -- produce compiler trace
;; (cf "tak" '((report)) #f)      -- show usage of global variables
;; (cf "tak" '((gvm)) #f)         -- write GVM code on 'tak.gvm'
;; (cf "tak" '((debug)) #f)       -- generate code with debugging info
;; (cf "tak" '((expansion)) #f)   -- show code after source-to-source transf.
;; (cf "tak" '((asm) (stats)) #f) -- various back-end options

(define cf #f)

(set! cf
  (lambda (input opts output-filename-gen)

    (with-exception-handling
     (lambda ()
       (let* ((t
               (assq 'target opts))
              (unhandled-opts
               (handle-options
                opts
                (target-options
                 (target-get
                  (if (and t (pair? (cdr t)))
                      (cadr t)
                      (default-target)))))))

         (set! warnings-requested? compiler-option-warnings)

         (let* ((info-port
                 (if compiler-option-verbose
                     (current-output-port)
                     #f))
                (result
                 (if (not (null? unhandled-opts))
                     (compiler-error
                      "Unhandled compiler options:" unhandled-opts)
                     (compile-program
                      input
                      (if t
                          opts
                          (cons (list 'target (default-target)) opts))
                      output-filename-gen
                      info-port))))

           result))))))

(define (handle-options opts target-specific-options)
  (reset-options)
  (let ((rev-unhandled-opts '()))

    (for-each
     (lambda (opt)
       (let ((handled?
              (and (pair? opt)
                   (case (car opt)
                     ((target)
                      #t) ;; target option handled previously
                     ((warnings)
                      (set! compiler-option-warnings           #t)
                      #t)
                     ((verbose)
                      (set! compiler-option-verbose            #t)
                      #t)
                     ((report)
                      (set! compiler-option-report             #t)
                      #t)
                     ((expansion)
                      (set! compiler-option-expansion          #t)
                      #t)
                     ((gvm)
                      (set! compiler-option-gvm                #t)
                      #t)
                     ((cfg)
                      (set! compiler-option-cfg                #t)
                      #t)
                     ((dg)
                      (set! compiler-option-dg                 #t)
                      #t)
                     ((debug)
                      (set! compiler-option-debug              #t)
                      #t)
                     ((debug-location)
                      (set! compiler-option-debug-location     #t)
                      #t)
                     ((debug-source)
                      (set! compiler-option-debug-source       #t)
                      #t)
                     ((debug-environments)
                      (set! compiler-option-debug-environments #t)
                      #t)
                     ((track-scheme)
                      (set! compiler-option-track-scheme       #t)
                      #t)
                     ((c dynamic exe obj link flat
                         check force keep-temp
                         o l module-ref linker-name prelude postlude
                         cc cc-options ld-options-prelude ld-options
                         pkg-config pkg-config-path asm sequence-number)
                      #t) ;; these options are innocuous
                     (else
                      ;; OK if the option is a target specific option
                      (assq (car opt) target-specific-options))))))

         (if (not handled?)
             (set! rev-unhandled-opts
                   (cons opt rev-unhandled-opts)))))
     opts)

    (if (or compiler-option-debug-location
            compiler-option-debug-source
            compiler-option-debug-environments)
        (set! compiler-option-debug #t)
        (begin
          (set! compiler-option-debug-location     #t)
          (set! compiler-option-debug-source       #t)
          (set! compiler-option-debug-environments #t)))

    (reverse rev-unhandled-opts)))

(define (reset-options)
  (set! compiler-option-warnings           #f)
  (set! compiler-option-verbose            #f)
  (set! compiler-option-report             #f)
  (set! compiler-option-expansion          #f)
  (set! compiler-option-gvm                #f)
  (set! compiler-option-cfg                #f)
  (set! compiler-option-dg                 #f)
  (set! compiler-option-debug              #f)
  (set! compiler-option-debug-location     #f)
  (set! compiler-option-debug-source       #f)
  (set! compiler-option-debug-environments #f)
  (set! compiler-option-track-scheme       #f))

(define compiler-option-warnings           #f)
(define compiler-option-verbose            #f)
(define compiler-option-report             #f)
(define compiler-option-expansion          #f)
(define compiler-option-gvm                #f)
(define compiler-option-cfg                #f)
(define compiler-option-dg                 #f)
(define compiler-option-debug              #f)
(define compiler-option-debug-location     #f)
(define compiler-option-debug-source       #f)
(define compiler-option-debug-environments #f)
(define compiler-option-track-scheme       #f)

(define ##compilation-options '())

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;;; The program compiler

(define wrap-program #f)
(set! wrap-program
  (lambda (program)
    program))

(define expand-source #f)
(set! expand-source
  (lambda (program)
    program))

(define (front-trace-phase name)
  (if (with-exception-catcher
        (lambda (e) #f)
        (lambda () (getenv "GAMBIT_GSC_TRACE_PHASES" #f)))
      (begin
        (display "phase ")
        (display name)
        (newline)
        (force-output))))

(define (compile-frontend-aux
         input
         opts
         output-filename-gen
         info-port
         inner)
  (let* ((output-filename
          (and output-filename-gen
               (output-filename-gen)))
         (root
             (if output-filename
                 (path-strip-extension output-filename)
                 (let ((filename
                        (if (source? input)
                            (source-path input)
                            input)))
                   (path-strip-directory (path-strip-extension filename)))))
         (output
          (if output-filename
              output-filename
              (string-append root (caar target.file-extensions))))
         (v1
          (begin
            (front-trace-phase "read-source")
            (if (source? input)
                (vector #f (sourcify-deep input input))
                (read-source input #f #t))))
         (script-line (vector-ref v1 0))
         (expr (vector-ref v1 1))
         (program
          (begin
            (front-trace-phase "expand")
            (expand-source (wrap-program expr))))
         (module-ref
          (cond ((assq 'module-ref opts) => cadr)
                (else
                 (string->symbol (path-strip-directory root))))))

    (call-with-values
     (lambda ()
       (**in-new-compilation-ctx
        (cadr (assq 'target opts))
        (lambda ()
          (if script-line
              (**compilation-meta-info-add! 'script-line script-line))
          (**compilation-module-ref-set! module-ref)
          (begin
            (front-trace-phase "parse")
            (parse-program
             program
             (make-global-environment)
             module-ref
             vector)))))
     (lambda (v2 comp-ctx)

       (if (null? (**macro-compilation-ctx-supply-modules comp-ctx))
           (**macro-compilation-ctx-supply-modules-set!
            comp-ctx
            (list module-ref)))

       (let* ((lst (vector-ref v2 0))
              (env (vector-ref v2 1))
              (c-intf (vector-ref v2 2))
              (parsed-program
               (begin
                 (front-trace-phase "normalize")
                 (normalize-program lst))))

         (let* ((externals (env-externals-ref env))
                (name->ref-alist (map (lambda (var) (cons
                                                (var-name var)
                                                (var-refs var)))
                                      (env-vars-ref env)))
                (definitions (keep (lambda (d)
                                     (eq? (vector-ref d 0) def-tag))
                                   lst))
                (defined-names (map var-name (map def-var definitions)))
                (used-names (map var-name (env-vars-ref env)))
                ;; the variable names that come from a (##namespace ("..."))
                ;; clause.
                (univ-names (keep (lambda (name)
                                      (let ((ns (table-ref externals name #f)))
                                        (and ns
                                             (null? (cdr ns)))))
                                    used-names))
                (undefined-names (lset-difference univ-names defined-names)))

           (define (map-filter f lst)
             (if (pair? lst)
                 (let ((val (f (car lst))))
                   (if val
                       (cons val (map-filter f (cdr lst)))
                       (map-filter f (cdr lst))))
                 lst))

           (let ((namespace-to-undefined-names
                  (let ((table (make-table)))
                    (let lp ((undefined-names undefined-names))
                      (if (pair? undefined-names)
                          (let* ((name (car undefined-names))
                                 (its-namespace (table-ref externals name #f)))
                            (table-set! table
                                        its-namespace
                                        (cons name (table-ref table its-namespace '())))
                            (lp (cdr undefined-names)))
                          table)))))
             (for-each
              (lambda (ns-and-names)
                (for-each
                 (lambda (name)
                   (let* ((name-and-refs (assoc name name->ref-alist)))
                     (if name-and-refs
                         (let ((refs (map-filter (lambda (x) (and (pair? x)
                                                             (car x)))
                                                 (vector->list (cdr name-and-refs)))))
                           (if (pair? refs)
                               (compiler-user-warning
                               (source-locat (node-source (car refs)))
                               (string-append
                                "\""
                                (symbol->string name)
                                "\""
                                " is not defined")))))))
                 (cdr ns-and-names)))
              (table->list namespace-to-undefined-names))))

         (inner parsed-program
                env
                root
                output
                c-intf
                comp-ctx))))))

(define (compile-frontend
         input
         opts
         output-filename-gen
         info-port
         inner)

  (define target-name (cadr (assq 'target opts)))

  (scheme-global-var-define!
   (scheme-global-var
    (string->canonical-symbol "##compilation-options"))
   opts)

  (env.begin!)
  (ptree.begin! info-port)
  (virtual.begin!)
  (target-select! target-name opts info-port)

  (let ((result-thunk
         (compile-frontend-aux
          input
          opts
          output-filename-gen
          info-port
          inner)))

    (target-unselect!)
    (virtual.end!)
    (ptree.end!)
    (env.end!)

    (and result-thunk
         (result-thunk))))

(define (compile-program
         input
         opts
         output-filename-gen
         info-port)

  (set! warnings-requested? compiler-option-warnings)

  (let ((result-thunk
         (with-exception-handling
          (lambda ()
            (compile-frontend
             input
             opts
             output-filename-gen
             info-port
             (lambda (parsed-program
                      env
                      root
                      output
                      c-intf
                      comp-ctx)

               (if compiler-option-expansion
                   (let ((port (current-output-port)))
                     (display "Expansion:" port)
                     (newline port)
                     (let loop ((l parsed-program))
                       (if (pair? l)
                           (let ((ptree (car l)))
                             (newline port)
                             (pp-expression (parse-tree->expression ptree) port)
                             (loop (cdr l)))))
                     (newline port)))

               (if compiler-option-dg
                   (set! dependency-graph (make-table 'test: eq?)))

               (let* ((meta-info
                       (**meta-info->alist
                        (**macro-compilation-ctx-meta-info comp-ctx)))
                      (supply-modules
                       (**macro-compilation-ctx-supply-modules comp-ctx))
                      (demand-modules
                       (**macro-compilation-ctx-demand-modules comp-ctx))
                      (module-procs
                       (compile-parsed-program (car (last-pair supply-modules))
                                               parsed-program
                                               env
                                               c-intf
                                               info-port))
                      (module-descr
                       ;; TODO: support type descriptor
                       (vector (list->vect supply-modules)
                               (list->vect demand-modules)
                               meta-info
                               1 ;; preload flag (linker may change this)
                               (car module-procs) ;; module main
                               #f ;; space for foreign pointer to ___module_struct
                               )))

                 (if compiler-option-report
                     (generate-report env))

                 (if compiler-option-gvm
                     (let ((gvm-port
                            (open-output-file (string-append root ".gvm"))))
                       (virtual.dump-gvm module-procs gvm-port)
                       (close-output-port gvm-port)))

                 (if compiler-option-cfg
                     (let ((cfg-port
                            (open-output-file (string-append root ".cfg"))))
                       (virtual.dump-cfg module-procs cfg-port)
                       (close-output-port cfg-port)))

                 (if compiler-option-dg
                     (let ((dg-port
                            (open-output-file (string-append root ".dg"))))
                       (virtual.dump-dg root dependency-graph dg-port)
                       (close-output-port dg-port)
                       (set! dependency-graph #f)))

                 (let ((result-thunk
                        (target.dump
                         module-procs
                         output
                         c-intf
                         module-descr
                         (or (cond ((assq 'linker-name opts) => cadr)
                                   (else #f))
                             (symbol->string
                              (vector-ref supply-modules
                                          (- (vector-length supply-modules)
                                             1)))))))

                   (if result-thunk
                       (dump-c-intf module-procs root c-intf))

                   result-thunk))))))))

    (if info-port
        (if result-thunk
            (begin
              (display "Compilation finished." info-port)
              (newline info-port))
            (begin
              (display "Compilation terminated abnormally." info-port)
              (newline info-port))))

    result-thunk))

(define (expand-program input . rest)
  (let ((opts #f)
        (loc-table #f))

    (if (pair? rest)
        (begin
          (set! opts (car rest))
          (if (pair? (cdr rest))
              (set! loc-table (car (cdr rest))))))

    (if (not opts)
        (set! opts (list (list 'target (c#default-target)))))

    (set! warnings-requested? compiler-option-warnings)

    (let ((result-thunk
           (with-exception-handling
            (lambda ()
              (compile-frontend
               input
               opts
               #f
               #f
               (lambda (parsed-program
                        env
                        root
                        output
                        c-intf
                        comp-ctx)
                 (let ((result
                        (map (lambda (x)
                               (parse-tree->expression x loc-table))
                             parsed-program)))
                   (lambda () result))))))))
      (and result-thunk
           (result-thunk)))))

(define (dump-c-intf module-procs root c-intf)
  (let ((decls (c-intf-decls c-intf))
        (procs (c-intf-procs c-intf))
        (inits (c-intf-inits c-intf)))

    (if (or (not (null? decls))
            (not (null? procs))
            (not (null? inits)))

      (let* ((module-name
              (proc-obj-name (car module-procs)))
             (filename
              (string-append root ".c"))
             (port
              (open-output-file filename)))

        (display "/* File: \"" port)
        (display filename port)
        (display "\", C-interface file produced by Gambit " port)
        (display (compiler-version-string) port)
        (display " */" port)
        (newline port)

        (display "#define " port)
        (display c-id-prefix port)
        (display "MODULE_NAME \"" port)
        (display module-name port)
        (display "\"" port)
        (newline port)

        (display "#define " port)
        (display c-id-prefix port)
        (display "MODULE_LINKER " port)
        (display c-id-prefix port)
        (display (scheme-id->c-id module-name) port)
        (newline port)

        (display "#define " port)
        (display c-id-prefix port)
        (display "VERSION " port)
        (display (compiler-version) port)
        (newline port)

        ;; ******************to be fixed

        (if (not (null? procs))
          (begin
            (display "#define " port)
            (display c-id-prefix port)
            (display "C_PRC_COUNT " port)
            (display (length procs) port)
            (newline port)))

        (display "#include \"gambit.h\"" port)
        (newline port)

        (display c-id-prefix port)
        (display "BEGIN_MODULE" port)
        (newline port)

        (for-each
          (lambda (x)
            (let ((scheme-name (c-proc-scheme-name x)))
              (display c-id-prefix port)
              (display "SUPPLY_PRM(" port)
              (display c-id-prefix port)
              (display "P_" port)
              (display (scheme-id->c-id scheme-name) port)
              (display ")" port)
              (newline port)))
          procs)

        (newline port)

        (for-each
          (lambda (x)
            (display (if (and (pair? x) (eq? (car x) 'c-procedure-host-decl))
                         (cdr x)
                         x)
                     port)
            (newline port))
          decls)

        (if (not (null? procs))
          (begin

            (for-each
              (lambda (x)
                (let ((scheme-name (c-proc-scheme-name x))
                      (c-name (c-proc-c-name x))
                      (arity (c-proc-arity x))
                      (body (c-proc-body x)))
                  (display c-id-prefix port)
                  (display "BEGIN_C_COD(" port)
                  (display c-name port)
                  (display "," port)
                  (display c-id-prefix port)
                  (display "P_" port)
                  (display (scheme-id->c-id scheme-name) port)
                  (display "," port)
                  (display arity port)
                  (display ")" port)
                  (newline port)

                  ;;???????????????????????????????????????????????
                  (display "#undef ___ARG1" port)
                  (newline port)
                  (display "#define ___ARG1 ___R1" port)
                  (newline port)
                  (display "#undef ___ARG2" port)
                  (newline port)
                  (display "#define ___ARG2 ___R2" port)
                  (newline port)
                  (display "#undef ___ARG3" port)
                  (newline port)
                  (display "#define ___ARG3 ___R3" port)
                  (newline port)
                  (display "#undef ___RESULT" port)
                  (newline port)
                  (display "#define ___RESULT ___R1" port)
                  (newline port)

                  (display body port)
                  (display c-id-prefix port)
                  (display "END_C_COD" port)
                  (newline port)))
              procs)

            (newline port)

            (display c-id-prefix port)
            (display "BEGIN_C_PRC" port)
            (newline port)

            (let loop ((i 0) (lst procs))
              (if (not (null? lst))
                (let* ((x (car lst))
                       (scheme-name (c-proc-scheme-name x))
                       (c-name (c-proc-c-name x))
                       (arity (c-proc-arity x)))
                  (if (= i 0)
                    (display " " port)
                    (display "," port))
                  (display c-id-prefix port)
                  (display "DEF_C_PRC(" port)
                  (display c-name port)
                  (display "," port)
                  (display c-id-prefix port)
                  (display "P_" port)
                  (display (scheme-id->c-id scheme-name) port)
                  (display "," port)
                  (display arity port)
                  (display ")" port)
                  (newline port)
                  (loop (+ i 1) (cdr lst)))))

            (display c-id-prefix port)
            (display "END_C_PRC" port)
            (newline port)))

        (newline port)

        (display c-id-prefix port)
        (display "BEGIN_PRM" port)
        (newline port)

        (for-each
          (lambda (x)
            (display x port)
            (newline port))
          inits)

        (display c-id-prefix port)
        (display "END_PRM" port)
        (newline port)

        (close-output-port port)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;;; Report generation

(define (generate-report env)
  (let ((vars (sort-variables (env-global-variables env))))

    (define (topmost-parent ptree)
      (let ((parent (node-parent ptree)))
        (if parent
            (topmost-parent parent)
            ptree)))

    (define (report title pred? vars wrote-something?)
      (if (pair? vars)
        (let ((var (car vars)))
          (if (pred? var)
            (begin
              (if (not wrote-something?)
                (begin
                  (display " ")
                  (display title)
                  (newline)))
              (let loop1 ((l (ptset->list (var-refs var))) (r? #f) (c? #f))
                (if (pair? l)
                  (let ((ptree (car l)))
                    (if (not (core? (node-env (topmost-parent ptree))))
                      (loop1 (cdr l) r? c?)
                      (let ((parent (node-parent ptree)))
                        (if (and parent
                                 (app? parent)
                                 (eq? ptree (app-oper parent)))
                          (loop1 (cdr l) r? #t)
                          (loop1 (cdr l) #t c?)))))
                  (let loop2 ((l (ptset->list (var-sets var))) (d? #f) (a? #f))
                    (if (pair? l)
                      (let ((ptree (car l)))
                        (if (not (core? (node-env (topmost-parent ptree))))
                            (loop2 (cdr l) d? a?)
                            (if (set? ptree)
                                (loop2 (cdr l) #t a?)
                                (loop2 (cdr l) d? #t))))
                      (begin
                        (display "  [")
                        (if d? (display "D") (display " "))
                        (if a? (display "A") (display " "))
                        (if r? (display "R") (display " "))
                        (if c? (display "C") (display " "))
                        (display "] ")
                        (display (var-name var)) (newline))))))
              (report title pred? (cdr vars) #t))
            (cons (car vars) (report title pred? (cdr vars) wrote-something?))))
        (begin
          (if wrote-something? (newline))
          '())))

    (define (classify var std?)
      (let ((proc (target.prim-info (var-name var))))
        (and proc
             (standard-procedure?
               proc
               std?
               (not std?)
               (scheme-dialect env)))))

    (display "Global variable usage:") (newline)
    (newline)

    (report "OTHERS"
            (lambda (var) #t)
            (report "EXTENDED"
                    (lambda (var) (classify var #f))
                    (report "STANDARD"
                            (lambda (var) (classify var #t))
                            vars
                            #f)
                    #f)
            #f)))

