;;;----------------------------------------------------------------------------
;;
;; Back end for C language (part 2)
;; -----------------------

(define *targ-trace-emit* 'uninitialized)

(define (targ-trace-emit-enabled?)
  (if (eq? *targ-trace-emit* 'uninitialized)
      (let ((v (##getenv "GAMBIT_GSC_TRACE_EMIT" #f)))
        (set! *targ-trace-emit* (and (string? v) (> (string-length v) 0) (not (string=? v "0"))))))
  *targ-trace-emit*)

(define (targ-scan-procedure obj c-decls-queue)
  (let* ((proc (car obj))
         (p (cdr obj)))

    (if (targ-trace-emit-enabled?)
      (begin
        (display ";; emit-proc ")
        (write (string->canonical-symbol (proc-obj-name proc)))
        (newline)
        (force-output)))

    (if targ-info-port
      (begin
        (display "  #<" targ-info-port)
        (if (proc-obj-primitive? proc)
          (display "primitive " targ-info-port)
          (display "procedure " targ-info-port))
        (write (string->canonical-symbol (proc-obj-name proc)) targ-info-port)
        (display ">" targ-info-port)))

    (set! targ-proc-unique-name        (targ-unique-name proc))
    (let ((name (proc-obj-name proc)))
      (set! targ-proc-gate2-name
            (cond ((string? name) name)
                  ((symbol? name) (symbol->string name))
                  (else ""))))
    (set! targ-proc-code               (make-stretchable-vector #f))
    (set! targ-proc-code-length        0)
    (set! targ-proc-rd-res             (make-stretchable-vector #f))
    (set! targ-proc-wr-res             (make-stretchable-vector #f))
    (set! targ-proc-lbl-tbl            (queue-empty))
    (set! targ-proc-lbl-tbl-ord        (queue-empty))
    (set! targ-proc-kernel-role-label #f)
    (set! targ-proc-kernel-roles      '())
    (set! targ-debug-info-state        (make-debug-info-state))
    (set! targ-proc-entry-frame        #f)
    (set! targ-proc-exit-frame         #f)
    (set! targ-proc-demand-lbl         #f)
    (set! targ-proc-demand-stack-end   #f)
    (set! targ-proc-demand-plan        #f)
    (set! targ-proc-heap-committed     0)
    (set! targ-proc-instr              #f)

    (if (proc-obj-primitive? proc)
        (targ-use-obj (string->symbol (proc-obj-name proc))))

;;    (targ-repr-begin-proc!)

    (let ((x (proc-obj-code proc)))
      (if (bbs? x)
        (targ-scan-scheme-procedure x c-decls-queue)
        (targ-scan-c-procedure x c-decls-queue)))

;;    (targ-repr-end-proc!)

    (targ-cell-set! (caddr p) (+ targ-lbl-alloc 1))

    ; Assign label numbers sequentially, starting with "value" labels
    ; and then "goto" labels

    (let ((ord-lbls (queue->list targ-proc-lbl-tbl-ord)))
      (let loop2 ((l ord-lbls) (i 0) (val-lbls '()))
        (if (pair? l)
          (let ((x (car l)))
            (if (targ-lbl-val? x)
              (begin
                (targ-cell-set! (targ-lbl-num x) i)
                (loop2 (cdr l) (+ i 1) (cons x val-lbls)))
              (loop2 (cdr l) i val-lbls)))
          (let ((info (debug-info-generate targ-debug-info-state
                                           (lambda (i) i)
                                           targ-sharing-table)))
            (targ-use-obj info)
            (set! targ-lbl-alloc (+ targ-lbl-alloc (+ i 1)))
            (set-car! p
              (vector targ-proc-code
                      (reverse val-lbls)
                      targ-proc-rd-res
                      targ-proc-wr-res
                      info
                      (reverse targ-proc-kernel-roles)))
            (let loop3 ((l ord-lbls) (i i))
              (if (pair? l)
                (let ((x (car l)))
                  (if (and (targ-lbl-goto? x)
                           (not (targ-lbl-val? x)))
                    (begin
                      (targ-cell-set! (targ-lbl-num x) i)
                      (loop3 (cdr l) (+ i 1)))
                    (loop3 (cdr l) i)))))))))

    (if targ-info-port
      (newline targ-info-port))

    (if (targ-trace-emit-enabled?)
      (begin
        (display ";; emit-proc-done ")
        (write (string->canonical-symbol (proc-obj-name proc)))
        (newline)
        (force-output)))

    ))

(define (targ-scan-procedure-end!)
  (set! targ-proc-unique-name        #f)
  (set! targ-proc-code               #f)
  (set! targ-proc-code-length        #f)
  (set! targ-proc-entry-lbl          #f)
  (set! targ-proc-lbl-counter        #f)
  (set! targ-proc-rd-res             #f)
  (set! targ-proc-wr-res             #f)
  (set! targ-proc-lbl-tbl            #f)
  (set! targ-proc-lbl-tbl-ord        #f)
  (set! targ-proc-fp                 #f)
  (set! targ-proc-heap-reserved      #f)
  (set! targ-proc-flo-reserved       #f)
  (set! targ-proc-ssb-reserved       #f)
  (set! targ-debug-info-state        #f)
  (set! targ-proc-instr              #f)
  (set! targ-proc-instr-node         #f)
  (set! targ-proc-entry-frame        #f)
  (set! targ-proc-fused-entry        #f)
  (set! targ-proc-exit-frame         #f)
  (set! targ-proc-kernel-role-label  #f)
  (set! targ-proc-kernel-roles       #f)
  (set! targ-proc-demand-lbl         #f)
  (set! targ-proc-demand-stack-end   #f)
  (set! targ-proc-demand-plan        #f)
  (set! targ-proc-heap-committed     0)
  (set! targ-proc-gate2-name         #f)
  (set! targ-proc-line-sn            #f)
  (set! targ-proc-line-live          #f)
  (set! targ-proc-line-write         #f)
  #f)

(define (targ-scan-scheme-procedure bbs c-decls-queue)

  (set! targ-proc-fused-entry #f)
  (set! targ-proc-line-sn #f)
  (set! targ-proc-line-live #f)
  (set! targ-proc-line-write #f)
  (set! targ-proc-entry-lbl   (bbs-entry-lbl-num bbs))
  (set! targ-proc-lbl-counter (make-counter (bbs-next-lbl-num bbs)))

  (let loop ((prev-bb #f)
             (prev-gvm-instr #f)
             (l (bbs->code-list bbs)))
    (if (not (null? l))
      (let ((pres-bb (code-bb (car l)))
            (pres-gvm-instr (code-gvm-instr (car l)))
            (pres-slots-needed (code-slots-needed (car l)))
            (next-gvm-instr (if (null? (cdr l))
                              #f
                              (code-gvm-instr (cadr l)))))

        ;; One straight-line group, from this label through the
        ;; instruction before the next label. Live demand and the write
        ;; footprint are computed once here; later instructions keep them.
        (if (eq? (gvm-instr-type pres-gvm-instr) 'label)
            (let ((accounts (targ-straight-line-accounts l)))
              (set! targ-proc-line-live (car accounts))
              (set! targ-proc-line-write (cdr accounts))
              (set! targ-proc-line-sn
                    (max (car accounts) (cdr accounts)))))
        (targ-gen-gvm-instr prev-gvm-instr
                            pres-gvm-instr
                            next-gvm-instr
                            pres-slots-needed)

        (loop pres-bb pres-gvm-instr (cdr l))))))

(define (targ-scan-c-procedure c-proc c-decls-queue)

  (define (ps-opnd opnd)
    (cond ((reg? opnd)
           (let ((n (reg-num opnd)))
             (cons 'psr n)))
          (else ; must be stack slot
           (list "PSSTK" (- (stk-num opnd) targ-proc-fp)))))

  (let* ((arity (c-proc-arity c-proc))
         (pc (targ-label-info arity #f))
         (pc-map (pcontext-map pc))
         (pc-fs (pcontext-fs pc))
         (ret (cdr (assq 'return pc-map)))
         (fs (+ arity 1))
         (lbl 2))

    (set! targ-proc-line-sn #f)
    (set! targ-proc-line-live #f)
    (set! targ-proc-line-write #f)
    (set! targ-proc-entry-lbl 1)
    ;; Labels 1 and 2 are the C entry and its return. Demand retries must
    ;; not reuse them.
    (set! targ-proc-lbl-counter (make-counter 3))

    (targ-start-bb pc-fs)

    (let* ((make-empty-vars
            (letrec ((mk (lambda (n)
                           (if (> n 0)
                               (cons empty-var (mk (- n 1)))
                               '()))))
              mk))
           (nth-cell
            (letrec ((nc (lambda (lst idx)
                           (if (= idx 0) lst (nc (cdr lst) (- idx 1))))))
              nc))
           (nb-regs (targ-nb-gvm-regs))
           (slots-list (make-empty-vars pc-fs))
           (regs-list (make-empty-vars nb-regs))
           (live-vars '()))
      (for-each
       (lambda (couple)
         (let* ((name (car couple))
                (loc (cdr couple))
                (var (cond ((eq? name 'return) ret-var)
                           ((eq? name 'closure-env) closure-env-var)
                           (else (make-temp-var 'c-parm)))))
           (set! live-vars (cons var live-vars))
           (cond ((reg? loc)
                  (set-car! (nth-cell regs-list (reg-num loc)) var))
                 ((stk? loc)
                  (set-car! (nth-cell slots-list (- pc-fs (stk-num loc))) var))
                 (else
                  (compiler-internal-error
                    "targ-scan-c-procedure, invalid pcontext location")))))
       pc-map)
      (let ((c-entry-frame
             (make-frame pc-fs slots-list regs-list '() (list->varset live-vars))))
        (set! targ-proc-entry-frame c-entry-frame)
        (set! targ-proc-exit-frame c-entry-frame)))
    (targ-begin-fr)
    (targ-pop-pcontext pc)

    (targ-emit-label-entry targ-proc-entry-lbl arity #f)
    (targ-ref-lbl-goto targ-proc-entry-lbl)

    (targ-emit (list "IF_NARGS_EQ" arity '("NOTHING")))
    (targ-emit (list "WRONG_NARGS"
                     (targ-ref-lbl-val targ-proc-entry-lbl)
                     arity 0 0))
    (targ-emit (list 'append
                     (list "DEF_GLBL"
                           (targ-make-glbl "" targ-proc-unique-name))
                     #\newline))

;;    (targ-repr-begin-block! 'entry targ-proc-entry-lbl)

    ; Admit the whole C frame before the first store or positive adjustment.
    (targ-admit-write-group
      (targ-align-frame (+ fs targ-frame-reserve)))

    ; move arguments from registers to stack frame

    (let loop1 ((i 1))
      (if (and (<= i arity) (<= i (targ-nb-arg-regs)))
        (begin
          (targ-emit
            (targ-loc (make-stk (+ pc-fs i)) (targ-opnd (make-reg i))))
          (loop1 (+ i 1)))))

    ; store return address at top of stack frame

    (targ-emit
      (targ-loc (make-stk fs) (targ-opnd ret)))

;(targ-emit (targ-loc (make-stk (+ fs 1)) (targ-opnd (make-obj 1234567))));*********************
;(targ-emit (targ-loc (make-stk (+ fs 2)) (targ-opnd (make-obj 1234567))))
;(targ-emit (targ-loc (make-stk (+ fs 3)) (targ-opnd (make-obj 1234567))))
;(targ-emit (targ-loc (make-stk (+ fs 4)) (targ-opnd (make-obj 1234567))))

    ; setup new return address

    (targ-emit
      (targ-loc ret (targ-opnd (make-lbl lbl))))

    (targ-emit
      (targ-adjust-stack (targ-align-frame (+ fs targ-frame-reserve))))
    (targ-finish-write-group)

    (let ((code (list 'opaque-c (c-proc-body c-proc))))
      (if targ-inline-c-proc? ;; should C code be inlined?

          ;; put C code inline with compiled Scheme code
          (begin
            (targ-emit
             (list 'append
                   "#define " c-id-prefix "CFUN_SELECT(inl,ool)inl"
                   #\newline))
            (targ-emit code)
            (targ-emit
             (list 'append
                   "#undef " c-id-prefix "CFUN_SELECT"
                   #\newline)))

          ;; put C code in its own C function (this avoids issues with
          ;; setjmp interfering with C TCO)
          (let ((c-name (c-proc-c-name c-proc)))
            (queue-put! c-decls-queue
                        (list 'c-function-decl
                              "#define " c-id-prefix "CFUN_SELECT(inl,ool)ool"
                              #\newline
                              code
                              "#undef " c-id-prefix "CFUN_SELECT"
                              #\newline))
            (targ-emit
             (list "CFUN_OOL" c-name)))))

    (targ-emit
      (list "JUMPRET"
            (targ-opnd return-addr-reg)))

;;    (targ-repr-exit-block! #f)

;;    (targ-repr-end-block!)

    (targ-emit-label-return lbl fs (- fs 1) (targ-build-gc-map-all-live fs) #f)

;;    (targ-repr-begin-block! 'return lbl)

    (targ-emit (targ-adjust-stack 0))

;;    (targ-repr-exit-block! #f)

    (targ-emit
      (list "JUMPRET"
            (targ-opnd (make-stk fs))))

;;    (targ-repr-end-block!)
))

(define targ-inline-c-proc? #f)

