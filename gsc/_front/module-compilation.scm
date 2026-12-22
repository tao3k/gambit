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

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (compile-parsed-program module-ref program env c-intf info-port)
  (let* ((main-proc-name
          (string-append (symbol->string module-ref) "#"))
         (main-proc
          (make-proc-obj
           main-proc-name ;; name
           #f     ;; c-name
           #t     ;; primitive?
           #f     ;; code
           '(0)   ;; call-pat
           #t     ;; side-effects?
           '()    ;; strict-pat
           0      ;; lift-pat
           '(#f)  ;; type
           #f))   ;; standard
         (main-bbs
          (make-bbs))
         (const-procs
          '()))

    (if dependency-graph
        (table-set! dependency-graph
                    (string->symbol main-proc-name)
                    (vector (varset-empty) (varset-empty))))

    (if info-port
        (display "Compiling:" info-port))

    (set! trace-indentation 0)

    (set! *proc* main-proc)
    (set! *bbs* main-bbs)
    (set! *global-env* env)

    (set! definition-table (make-table 'test: eq?))
    (set! live-definition-queue '())
    (set! proc-queue '())
    (set! known-procs '())
    (set! all-procs '())

    (restore-context
     (make-context 0 '() (list ret-var) '() (entry-poll) #f))

    (zero-gc-c99-compile-program! program)

    (for-each
     (lambda (ptree)
       (if (def? ptree)
           (begin

             (table-set! definition-table ptree (make-definition))

             (let* ((var (def-var ptree))
                    (def-rhs (def-val ptree))
                    (exp-req? (or (zero-gc-export? (node-env ptree) (var-name var))
                                  (and (prc? def-rhs)
                                       (zero-gc-export? (node-env def-rhs) (var-name var)))))
                    (val (global-single-def var)))
               (if (and exp-req?
                        (not (zero-gc-c99-const-lookup (var-name var)))
                        (not (and (prc? def-rhs) (zero-gc? (node-env def-rhs)))))
                   (compiler-user-error
                     (node-source ptree)
                     "zero-gc-export requires procedure to be declared (zero-gc):"
                     (symbol->string (var-name var))))
               (if (and val (prc? val))
                   (let ((proc (prc-proc-obj-get val))
                         (zgc? (zero-gc? (node-env val))))
                     (proc-obj-name-set!
                      proc
                      (symbol->string (var-name var)))
                     (proc-obj-c-name-set!
                      proc
                      (prc-c-name val))
                     (proc-obj-primitive?-set!
                      proc
                      #t)
                     (proc-obj-call-pat-set!
                      proc
                      (call-pattern val))
                     (proc-obj-zero-gc?-set!
                      proc
                      zgc?)
                     (proc-obj-zero-gc-export?-set!
                      proc
                      (and zgc? exp-req?))
                     (proc-obj-zero-gc-sig-set!
                      proc
                      (and zgc?
                           (or (zero-gc-sig (node-env ptree) (var-name var))
                               (zero-gc-sig (node-env val) (var-name var)))))
                     (add-constant-var var (make-obj proc))
                     (set! all-procs (cons proc all-procs))
                     (set! const-procs (cons proc const-procs))))))))
     program)

    (let loop1 ((lst (c-intf-procs c-intf)))
      (if (pair? lst)

          (let* ((x (car lst))
                 (name (c-proc-scheme-name x))
                 (arity (c-proc-arity x))
                 (sym (string->canonical-symbol name))
                 (var (env-lookup-global-var *global-env* sym))
                 (pat (make-pattern arity 0 0 #f))
                 (proc
                  (make-proc-obj
                   name    ;; name
                   #f      ;; c-name
                   #t      ;; primitive?
                   x       ;; code
                   pat     ;; call-pat
                   #t      ;; side-effects?
                   '()     ;; strict-pat
                   0       ;; lift-pat
                   '(#f)   ;; type
                   #f)))   ;; standard
            (add-constant-var var (make-obj proc))
            (set-car! lst proc)
            (set! all-procs (cons proc all-procs))
            (set! const-procs (cons proc const-procs))
            (loop1 (cdr lst)))))

    (let* ((entry-lbl
            (bbs-new-lbl! *bbs*))
           (body-lbl
            (bbs-new-lbl! *bbs*))
           (frame
            (current-frame ret-var-set))
           (ptree1
            (car program)))

      (bbs-entry-lbl-num-set! *bbs* entry-lbl)

      (set! *bb* (make-bb
                  (emit-label!
                   (make-label-entry
                    entry-lbl
                    0
                    '()
                    #f
                    #f
                    #f
                    frame
                    (node->comment ptree1)))
                  *bbs*))

      (emit-instr!
       (make-jump (make-lbl body-lbl)
                  #f
                  #f
                  #f
                  #f
                  frame
                  (node->comment ptree1)))

      (set! entry-bb *bb*)

      (set! *bb* (make-bb
                  (emit-label!
                   (make-label-simple body-lbl frame (node->comment ptree1)))
                  *bbs*))

      (let loop2 ((lst program))
        (let ((ptree (car lst)))
          (if (def? ptree)
              (gen-definition ptree info-port)
              (gen-node ptree
                        ret-var-set
                        (if (pair? (cdr lst))
                            (make-reason-side)
                            (make-reason-tail))))
          (if (pair? (cdr lst))
              (loop2 (cdr lst))
              (if (def? ptree)
                  (gen-return ptree
                              ret-var-set
                              (make-reason-tail)
                              (make-obj void-object))))))

      (let loop3 ()
        (if (pair? proc-queue)
            (let ((proc-info (car proc-queue)))
              (set! proc-queue (cdr proc-queue))
              (gen-proc proc-info info-port)
              (trace-unindent info-port)
              (loop3))
            (if (pair? live-definition-queue)
                (let ((live-def (car live-definition-queue)))
                  (set! live-definition-queue (cdr live-definition-queue))
                  (if (not (eq? (definition-reached? live-def) 'cancel))
                      ((definition-generate live-def)))
                  (loop3)))))

      (if info-port
          (begin
            (newline info-port)
            (newline info-port)))

      (proc-obj-code-set! main-proc *bbs*)

      (let ((procs-to-purify
             (cons main-proc
                   (reverse
                    (keep proc-obj-code all-procs)))))

        (set! *bb* '())
        (set! *bbs* '())
        (set! *proc* '())
        (set! *global-env* '())

        (set! definition-table '())
        (set! live-definition-queue '())
        (set! proc-queue '())
        (set! known-procs '())
        (set! all-procs '())

        (clear-context)

        (zero-gc-verify-procs!
         (purify-procs procs-to-purify))))))

(define *bb* '())
(define *bbs* '())
(define *proc* '())
(define *global-env* '())

(define dependency-graph #f)
(define definition-table '())
(define live-definition-queue '())
(define proc-queue '())
(define known-procs '())
(define all-procs '())

(define trace-indentation '())

(define (trace-indent info-port)
  (set! trace-indentation (+ trace-indentation 1))
  (if info-port
    (begin
      (newline info-port)
      (let loop ((i trace-indentation))
        (if (> i 0)
          (begin (display "  " info-port) (loop (- i 1))))))))

(define (trace-unindent info-port)
  (set! trace-indentation (- trace-indentation 1)))

(define (emit-label! gvm-instr)

  (case (label-type gvm-instr)

    ((entry)
     (for-each (lambda (obj) (emit-obj! (obj-val obj) #f))
               (label-entry-opts gvm-instr))
     (let ((keys (label-entry-keys gvm-instr)))
       (and keys
            (for-each (lambda (x) (emit-obj! (obj-val (cdr x)) #f))
                      keys)))))

  gvm-instr)

(define (emit-instr! gvm-instr)

  (define (non-branch)
    (bb-put-non-branch! *bb* gvm-instr))

  (define (branch)
    (bb-put-branch! *bb* gvm-instr))

  (case (gvm-instr-type gvm-instr)

    ((apply)
     (emit-opnds! (apply-opnds gvm-instr))
     (emit-opnd! (apply-loc gvm-instr) #f)
     (non-branch))

    ((copy)
     (emit-opnd! (copy-opnd gvm-instr) #f)
     (emit-opnd! (copy-loc gvm-instr) #f)
     (non-branch))

    ((close)
     (for-each (lambda (parms)
                 (emit-opnd! (closure-parms-loc parms) #f)
                 (emit-opnds! (closure-parms-opnds parms)))
               (close-parms gvm-instr))
     (non-branch))

    ((ifjump)
     (emit-opnds! (ifjump-opnds gvm-instr))
     (branch))

    ((switch)
     (emit-opnd! (switch-opnd gvm-instr) #f)
     (for-each (lambda (c) (emit-obj! (switch-case-obj c) #f))
               (switch-cases gvm-instr))
     (branch))

    ((jump)
     (emit-opnd! (jump-opnd gvm-instr) #t)
     (branch))))

(define (emit-opnds! opnds)
  (for-each (lambda (opnd) (emit-opnd! opnd #f)) opnds))

(define (emit-opnd! opnd jump?)
  (cond ((not opnd))
        ((obj? opnd)
         (emit-obj! (obj-val opnd) jump?))
        ((clo? opnd)
         (emit-opnd! (clo-base opnd) #f))
        ((glo? opnd)
         (reach-global-var! (glo-name opnd) jump?))))

(define (emit-obj! obj jump?)
  (if (proc-obj? obj)
      (reach-global-var! (string->symbol (proc-obj-name obj)) jump?)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (make-definition)
  (vector #f #f))

(define (definition-reached? def)               (vector-ref def 0))
(define (definition-reached?-set! def reached?) (vector-set! def 0 reached?))
(define (definition-generate def)               (vector-ref def 1))
(define (definition-generate-set! def generate) (vector-set! def 1 generate))

(define (reach-definition! ptree)
  (if (def? ptree)
      (let ((def (table-ref definition-table ptree #f)))
        (if (and def ;; def = #f when definition is "not core"
                 (not (definition-reached? def)))
            (begin
              (definition-reached?-set! def #t)
              (set! live-definition-queue
                    (cons def live-definition-queue)))))))

(define (reach-global-var! name jump?)
  (let ((var (env-lookup-global-var *global-env* name)))
    (register-dependency var jump?)
    (for-each reach-definition! (ptset->list (var-sets var)))))

(define (register-dependency var jump?)
  (if dependency-graph
      (let* ((referrer (string->symbol (proc-obj-name *proc*)))
             (deps (table-ref dependency-graph referrer)))
        (if jump?
            (vector-set! deps 0 (varset-adjoin (vector-ref deps 0) var))
            (vector-set! deps 1 (varset-adjoin (vector-ref deps 1) var))))))

(define (gen-definition ptree info-port)

  (define (gen update)
    (let ((var (def-var ptree))
          (val (def-val ptree)))

      (if dependency-graph
          (table-set! dependency-graph
                      (var-name var)
                      (vector (varset-empty) (varset-empty))))

      (if (not (prc? val))

          (let* ((dst (make-glo (var-name var)))
                 (src (gen-node val
                                ret-var-set
                                (make-reason-need dst))))

            (put-copy src dst #f ret-var-set (node->comment val))

            (update))

          (let* ((p-proc-queue  proc-queue)
                 (p-known-procs known-procs)
                 (p-proc        *proc*)
                 (p-bbs         *bbs*)
                 (p-bb          *bb*)
                 (p-context     (current-context))
                 (var-is-const
                  (var-constant var))
                 (proc
                  (if var-is-const
                      (obj-val var-is-const)
                      (let ((proc (prc-proc-obj-get val))
                            (zgc? (zero-gc? (node-env val))))
                        (proc-obj-name-set!
                         proc
                         (symbol->string (var-name var)))
                        (proc-obj-c-name-set!
                         proc
                         (prc-c-name val))
                        (proc-obj-primitive?-set!
                         proc
                         #f)
                        (proc-obj-call-pat-set!
                         proc
                         (call-pattern val))
                        (proc-obj-zero-gc?-set!
                         proc
                         zgc?)
                        (proc-obj-zero-gc-export?-set!
                         proc
                         zgc?)
                        (proc-obj-zero-gc-sig-set!
                         proc
                         (and zgc?
                              (or (zero-gc-sig (node-env ptree) (var-name var))
                                  (zero-gc-sig (node-env val) (var-name var)))))
                        (set! all-procs (cons proc all-procs))
                        proc)))
                 (bbs
                  (make-bbs)))

            (let ((zgc-sig (proc-obj-zero-gc-sig proc)))
              (if (and zgc-sig
                       (not *zero-gc-c99-bare-mode*)
                       (not (and (pair? (cdr zgc-sig))
                                 (memq (car (cdr zgc-sig)) '(values struct))))
                       (not (let loop ((ps (car zgc-sig)))
                              (and (pair? ps)
                                   (or (and (pair? (car ps))
                                            (memq (car (car ps)) '(struct struct-ref struct-slice)))
                                       (loop (cdr ps)))))))
                  (proc-obj-code-set!
                   proc
                   (zero-gc-c99-make-c-proc
                    (proc-obj-name proc)
                    (zero-gc-c99-fn-name (proc-obj-name proc) zgc-sig)
                    zgc-sig))
                  (begin
                    (set! *proc* proc)
                    (set! *bbs* bbs)
                    (set! proc-queue '())
                    (set! known-procs '())

                    (let* ((proc-info (schedule-gen-proc val #f))
                           (entry-lbl-num (proc-info-lbl1 proc-info)))

                      (define (do-body)
                        (let loop ()
                          (if (pair? proc-queue)
                              (let ((proc-info (car proc-queue)))
                                (set! proc-queue (cdr proc-queue))
                                (gen-proc proc-info info-port)
                                (trace-unindent info-port)
                                (loop))))
                        (trace-unindent info-port))

                      (bbs-entry-lbl-num-set! *bbs* entry-lbl-num)

                      (if (constant-var? var)
                          (let-constant-var var (make-lbl entry-lbl-num)
                                            (lambda ()
                                              (add-known-proc proc-info)
                                              (do-body)))
                          (do-body))

                      (proc-obj-code-set! proc *bbs*)))))

              (set! proc-queue p-proc-queue)
              (set! known-procs p-known-procs)
              (set! *proc* p-proc)
              (set! *bbs* p-bbs)
              (set! *bb* p-bb)
              (restore-context p-context)

              (if (not var-is-const)
                  (begin

                    (put-copy (make-obj proc)
                              (make-glo (var-name var))
                              #f
                              ret-var-set
                              (node->comment val))

                    (update)))))))

  (define (delayed-gen def)
    (let* ((p-proc
            *proc*)
           (p-bbs
            *bbs*)
           (p-bb
            *bb*)
           (p-context
            (current-context))
           (next-lbl
            (bbs-new-lbl! *bbs*))
           (frame
            (current-frame ret-var-set)))

      (define (jump-to-next-lbl)
        (let ((val (def-val ptree)))

          (merge-contexts-and-seal-bb
           p-context
           ret-var-set
           val
           'internal
           (node->comment val))

          (emit-instr!
           (make-jump (make-lbl next-lbl)
                      #f
                      #f
                      #f
                      #f
                      frame
                      (node->comment val)))))

      (define (generate)

        (set! *proc* p-proc)
        (set! *bbs* p-bbs)
        (set! *bb* p-bb)
        (restore-context p-context)

        (gen jump-to-next-lbl))

    (jump-to-next-lbl)

    (set! *bb* (make-bb
                (emit-label!
                 (make-label-simple next-lbl frame (node->comment ptree)))
                *bbs*))

    (definition-generate-set! def generate)))

  (let ((def (table-ref definition-table ptree)))
    (if (and (optimize-dead-definitions?
              (var-name (def-var ptree))
              (node-env ptree))
             (not (let ((val (def-val ptree)))
                    (and (prc? val)
                         (zero-gc? (node-env val))))))

        (delayed-gen def) ;; delay generation of this definition

        (begin
          (definition-reached?-set! def 'cancel) ;; cancel delayed generation
          (gen (lambda () #f)))))) ;; generate now

(define (call-pattern node)
  (let ((nb-parms (length (prc-parms node)))
        (nb-opts (length (prc-opts node)))
        (nb-keys (length (or (prc-keys node) '())))
        (rest? (prc-rest? node)))
    (make-pattern nb-parms nb-opts nb-keys rest?)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; Runtime context manipulation (i.e. where the variables are, what registers
;; are in use, etc.)

;; runtime context description: nb-slots = number of slots presently
;; allocated for the current frame on the stack, slots = list of
;; variables associated with each slot (topmost slot first), regs =
;; list of variables contained in each register, closed = list of
;; variables which are closed with respect to the current procedure,
;; poll = what is the maximum number of GVM instructions that can be
;; executed before the next poll instruction and has there been a poll
;; instruction executed since entry to this procedure, entry-bb = the
;; entry basic block for the procedure containing this context (must
;; have a label of type PROC).

(define (make-context nb-slots slots regs closed poll entry-bb)
  (vector nb-slots slots regs closed poll entry-bb))

(define (context-nb-slots x)        (vector-ref x 0))
(define (context-slots x)           (vector-ref x 1))
(define (context-regs x)            (vector-ref x 2))
(define (context-closed x)          (vector-ref x 3))
(define (context-poll x)            (vector-ref x 4))
(define (context-entry-bb x)        (vector-ref x 5))
(define (context-entry-bb-set! x y) (vector-set! x 5 y))

(define nb-slots  '())
(define slots     '())
(define regs      '())
(define closed    '())
(define poll      '())
(define entry-bb  '())

(define (restore-context context)
  (set! nb-slots   (context-nb-slots context))
  (set! slots      (context-slots context))
  (set! regs       (context-regs context))
  (set! closed     (context-closed context))
  (set! poll       (context-poll context))
  (set! entry-bb   (context-entry-bb context)))

(define (clear-context)
  (restore-context (make-context '() '() '() '() '() '())))

(define (current-context)
  (make-context nb-slots slots regs closed poll entry-bb))

(define (current-frame live)
  (make-frame nb-slots slots regs closed live))

(define (context->frame context live)
  (make-frame (context-nb-slots context)
              (context-slots context)
              (context-regs context)
              (context-closed context)
              live))

(define (make-poll since-entry? delta)
  (cons since-entry?  ;; a path to here since the entry-point has a poll?
        delta))       ;; upper bound on number of instructions since last poll

(define (poll-since-entry? x) (car x))
(define (poll-delta x) (cdr x))

(define (entry-poll)
  (make-poll #f (- poll-period poll-head)))

(define (return-poll poll where)
  (let ((delta (poll-delta poll)))
    (make-poll (poll-since-entry? poll)
               (if (eq? where 'internal) ;; return point of call to primitive
                   delta
                   (+ poll-head (max delta poll-tail))))))

(define (poll-merge poll other-poll)
  (make-poll
    (or (poll-since-entry? poll)
        (poll-since-entry? other-poll))
    (max (poll-delta poll)
         (poll-delta other-poll))))

