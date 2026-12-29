;;;----------------------------------------------------------------------------
;;
;; Back end for C language (part 2)
;; -----------------------

(define (targ-scan-procedure obj c-decls-queue)
  (let* ((proc (car obj))
         (p (cdr obj)))

    (if targ-info-port
      (begin
        (display "  #<" targ-info-port)
        (if (proc-obj-primitive? proc)
          (display "primitive " targ-info-port)
          (display "procedure " targ-info-port))
        (write (string->canonical-symbol (proc-obj-name proc)) targ-info-port)
        (display ">" targ-info-port)))

    (set! targ-proc-unique-name        (targ-unique-name proc))
    (set! targ-proc-code               (make-stretchable-vector #f))
    (set! targ-proc-code-length        0)
    (set! targ-proc-rd-res             (make-stretchable-vector #f))
    (set! targ-proc-wr-res             (make-stretchable-vector #f))
    (set! targ-proc-lbl-tbl            (queue-empty))
    (set! targ-proc-lbl-tbl-ord        (queue-empty))
    (set! targ-debug-info-state        (make-debug-info-state))
    (set! targ-proc-zero-gc?           (proc-obj-zero-gc? proc))
    (set! targ-proc-cur-bb-zero-gc?    targ-proc-zero-gc?)
    (set! targ-proc-cur-bb-lbl         #f)
    (set! targ-proc-zero-gc-allocated? #f)
    (set! targ-proc-zgc-f64-analysis   #f)
    (set! targ-proc-max-stk-cache-vars 0)
    (set! targ-proc-uses-c-code?       (not (not (proc-obj-c-name proc))))
    (set! targ-bb-stk-uses             #f)
    (set! targ-stk-cache               #f)
    (set! targ-stk-cache-active?       #f)

    (if (proc-obj-primitive? proc)
        (targ-use-obj (string->symbol (proc-obj-name proc))))

;;    (targ-repr-begin-proc!)

    (let ((x (proc-obj-code proc)))
      (if (bbs? x)
        (targ-scan-scheme-procedure x c-decls-queue)
        (targ-scan-c-procedure x c-decls-queue)))

    (if (and targ-proc-zero-gc-allocated?
             (not (proc-obj-zero-gc-sig proc)))
        (compiler-user-error
          #f
          "zero-gc procedure allocates on the GC heap (e.g. boxed flonum or object allocation):"
          (proc-obj-name proc)))

    (if (and targ-proc-zero-gc?
             (proc-obj-zero-gc-export? proc))
        (zero-gc-record-verified-export! (proc-obj-name proc)))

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
                      targ-proc-max-stk-cache-vars
                      targ-proc-code-length
                      targ-proc-uses-c-code?
                      #f))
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

    ))

(define (targ-scan-scheme-procedure bbs c-decls-queue)

  (let ((zgc-analysis (zero-gc-analyze-cross-bb-f64 bbs)))
    (set! targ-proc-zgc-f64-analysis zgc-analysis)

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

          (if (not (eq? pres-bb prev-bb))
            (targ-scan-bb-stk-uses l pres-bb))

          (set! targ-proc-cur-bb-zero-gc?
                (or targ-proc-zero-gc? (bb-zero-gc? pres-bb)))
          (set! targ-proc-cur-bb-lbl (bb-lbl-num pres-bb))

          (targ-gen-gvm-instr prev-gvm-instr
                              pres-gvm-instr
                              next-gvm-instr
                              pres-slots-needed)

          (loop pres-bb pres-gvm-instr (cdr l)))))

    (set! targ-proc-zgc-f64-analysis #f)
    (set! targ-proc-cur-bb-lbl #f)))

(define (targ-scan-c-procedure c-proc c-decls-queue)

  (define (ps-opnd opnd)
    (cond ((reg? opnd)
           (let ((n (reg-num opnd)))
             (cons 'psr n)))
          (else ; must be stack slot
           (list "PSSTK" (- (stk-num opnd) targ-proc-fp)))))

  (set! targ-proc-uses-c-code? #t)

  (let* ((arity (c-proc-arity c-proc))
         (pc (targ-label-info arity #f))
         (pc-map (pcontext-map pc))
         (pc-fs (pcontext-fs pc))
         (ret (cdr (assq 'return pc-map)))
         (fs (+ arity 1))
         (lbl 2))

    (set! targ-proc-entry-lbl 1)

    (targ-start-bb pc-fs)

    (set! targ-proc-entry-frame targ-proc-exit-frame);********** for targ-update-fr but probably not needed since it can't be called from here!
    (targ-begin-fr) ; ************* not needed either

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

    (let ((code (list 'append (c-proc-body c-proc))))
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
                        (list 'append
                              "#define " c-id-prefix "CFUN_SELECT(inl,ool)ool"
                              #\newline
                              code
                              "#undef " c-id-prefix "CFUN_SELECT"
                              #\newline))
            (targ-emit
             (list "CFUN_OOL" c-name)))))

    (targ-wr-reg (reg-num (target-proc-result targ-target))) ;; writes result register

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

;;;----------------------------------------------------------------------------

;; Information attached to a procedure

(define targ-proc-unique-name     #f) ; procedure's unique name
(define targ-proc-code            #f) ; code of the procedure
(define targ-proc-code-length     #f) ; length of code of the procedure
(define targ-proc-entry-lbl       #f) ; entry label
(define targ-proc-lbl-counter     #f) ; label counter
(define targ-proc-rd-res          #f) ; set of resources read from
(define targ-proc-wr-res          #f) ; set of resources written to
(define targ-proc-lbl-tbl         #f) ; table of all labels
(define targ-proc-lbl-tbl-ord     #f) ; table of all labels ordered by def time
(define targ-proc-fp              #f) ; frame pointer
(define targ-proc-heap-reserved   #f) ; heap space reserved (total)
(define targ-proc-flo-reserved    #f) ; heap space reserved (for flonums)
(define targ-proc-ssb-reserved    #f) ; SSB space reserved

(define targ-debug-info-state     #f) ; debug information accumulator

(define targ-proc-instr-node      #f)
(define targ-proc-entry-frame     #f)
(define targ-proc-exit-frame      #f)
(define targ-proc-zero-gc?          #f)
(define targ-proc-cur-bb-zero-gc?   #f)
(define targ-proc-cur-bb-lbl        #f)
(define targ-proc-zero-gc-allocated? #f)
(define targ-proc-zgc-f64-analysis  #f)
(define targ-bb-fresh-young-locs    '())

;; Basic-block fresh-young allocation tracking for initializing-store
;; write-barrier elision (sound: cleared on every BB start, safepoint,
;; closure capture, global/non-fresh escape, and terminator).

(define (targ-fresh-young-clear!)
  (set! targ-bb-fresh-young-locs '()))

(define (targ-fresh-young-loc? loc)
  (and (or (reg? loc) (stk? loc))
       (let loop ((l targ-bb-fresh-young-locs))
         (and (pair? l)
              (or (equal? (car l) loc)
                  (loop (cdr l)))))))

(define (targ-fresh-young-kill! loc)
  (if (pair? targ-bb-fresh-young-locs)
      (set! targ-bb-fresh-young-locs
        (let loop ((l targ-bb-fresh-young-locs) (acc '()))
          (cond ((null? l) (reverse acc))
                ((equal? (car l) loc) (loop (cdr l) acc))
                (else (loop (cdr l) (cons (car l) acc))))))))

(define (targ-fresh-young-add! loc)
  (if (and (or (reg? loc) (stk? loc))
           (not (targ-fresh-young-loc? loc)))
      (set! targ-bb-fresh-young-locs (cons loc targ-bb-fresh-young-locs))))

(define (targ-fresh-young-ctor-prim? pname)
  (and (member pname
               '("##cons" "##xcons" "##quasi-cons"
                 "##list" "##quasi-list"
                 "##box"
                 "##vector" "##quasi-vector" "##make-vector-small"
                 "##structure"))
       #t))

(define (targ-fresh-young-mutator-macro? name)
  (and (member name
               '("SETCAR" "SETCDR" "SETBOX" "VECTORSET" "UNCHECKEDSTRUCTURESET"))
       #t))

(define (targ-fresh-young-mutator-prim? pname)
  (and (member pname
               '("##set-car!" "##set-cdr!" "##set-box!"
                 "##vector-set!" "##unchecked-structure-set!"))
       #t))
(define targ-proc-max-stk-cache-vars 0)
(define targ-proc-uses-c-code?    #f)
(define targ-bb-stk-uses          #f)
(define targ-stk-cache            #f)
(define targ-stk-cache-active?    #f)

(define (targ-scan-bb-stk-uses code-list bb)
  (let ((uses (make-stretchable-vector 0)))

    (define (bump-read! x)
      (cond ((not x)
             #f)
            ((stk? x)
             (let ((slot (stk-num x)))
               (stretchable-vector-set!
                uses
                slot
                (+ (stretchable-vector-ref uses slot) 1))))
            ((clo? x)
             (bump-read! (clo-base x)))))

    (define (bump-loc! x)
      (if (and x (clo? x))
        (bump-read! (clo-base x))))

    (define (bump-read-list! lst)
      (if (pair? lst)
        (begin
          (bump-read! (car lst))
          (bump-read-list! (cdr lst)))))

    (let loop ((ptr code-list))
      (if (and (pair? ptr) (eq? (code-bb (car ptr)) bb))
        (let ((instr (code-gvm-instr (car ptr))))
          (case (gvm-instr-type instr)
            ((apply)
             (bump-read-list! (apply-opnds instr))
             (bump-loc! (apply-loc instr)))
            ((copy)
             (bump-read! (copy-opnd instr))
             (bump-loc! (copy-loc instr)))
            ((close)
             (for-each
              (lambda (parm)
                (bump-loc! (closure-parms-loc parm))
                (bump-read-list! (closure-parms-opnds parm)))
              (close-parms instr)))
            ((ifjump)
             (bump-read-list! (ifjump-opnds instr)))
            ((switch)
             (bump-read! (switch-opnd instr)))
            ((jump)
             (bump-read! (jump-opnd instr))))
          (loop (cdr ptr)))))

    (set! targ-bb-stk-uses uses)))

;; Emit a piece of code

(define (targ-emit code)
  (stretchable-vector-set! targ-proc-code targ-proc-code-length code)
  (set! targ-proc-code-length (+ targ-proc-code-length 1)))

;; Emit a label

(define (targ-emit-label-simp lbl)
  (targ-emit-label lbl #f #f))

(define (targ-emit-label-entry lbl nb-parms label-descr)
  (targ-emit-label lbl 'proc (vector nb-parms -1)))

(define (targ-emit-label-subproc lbl nb-parms nb-closed label-descr)
  (targ-emit-label lbl 'proc (vector nb-parms nb-closed)))

(define (targ-emit-label-return lbl fs link gc-map label-descr)
  (targ-emit-label lbl 'return (vector 'normal fs link gc-map)))

(define (targ-emit-label-return-task lbl fs link gc-map label-descr)
  (targ-emit-label lbl 'return (vector 'task fs link gc-map)))

(define (targ-emit-label-return-internal lbl fs link gc-map label-descr)
  (targ-emit-label lbl 'return (vector 'internal fs link gc-map)))

;; Add a label to the code stream

(define (targ-emit-label lbl class info)
  (let ((x (targ-get-lbl lbl)))
    (targ-emit (cons 'label x))
    (targ-add-label x class info)))

(define (targ-add-label lbl-struct class info)
  (vector-set! lbl-struct 2 class)
  (vector-set! lbl-struct 3 info)
  (queue-put! targ-proc-lbl-tbl-ord lbl-struct))

;; Add label "n" to label table and return label object

(define (targ-get-lbl n)
  (let ((x (assq n (queue->list targ-proc-lbl-tbl))))
    (if x
      (cdr x)
      (let ((y (vector (targ-make-cell #f) ; eventual label number (set later)
                       #f                  ; used as a "goto" label?
                       #f                  ; class (not #f if "value" label)
                       #f)))               ; extra info if "value" label
        (queue-put! targ-proc-lbl-tbl (cons n y))
        y))))

(define (targ-lbl-num lbl-struct)
  (vector-ref lbl-struct 0))

;; Mark a label as referenced for "value" and return eventual label number

(define (targ-ref-lbl-val n)
  (let ((x (targ-get-lbl n)))
    (targ-lbl-num x)))

(define (targ-lbl-val? lbl-struct)
  (vector-ref lbl-struct 2))

;; Mark a label as target for "goto" and return eventual label number

(define (targ-ref-lbl-goto n)
  (let ((x (targ-get-lbl n)))
    (vector-set! x 1 #t)
    (targ-make-glbl (targ-lbl-num x) targ-proc-unique-name)))

(define (targ-lbl-goto? lbl-struct)
  (vector-ref lbl-struct 1))

(define (targ-make-glbl n name)
  (list 'glbl n name))

;; To generate new, unique labels

(define (targ-new-lbl)
  (targ-proc-lbl-counter))

(define (targ-heap-reserve space flo?)
  (if (and targ-proc-cur-bb-zero-gc? (> space 0))
      (set! targ-proc-zero-gc-allocated? #t))
  (set! targ-proc-heap-reserved (+ targ-proc-heap-reserved space))
  (if flo?
      (set! targ-proc-flo-reserved (+ targ-proc-flo-reserved space))))

(define (targ-heap-reserve-and-check space flo? sn)
  (targ-heap-reserve space flo?)
  (if (and (or (not targ-proc-cur-bb-zero-gc?)
               (> targ-proc-heap-reserved 0))
           (> (+ targ-proc-heap-reserved
                 (* (targ-fp-cache-size) targ-flonum-space))
              targ-msection-fudge))
    (targ-update-fr-and-check-heap space sn)))

(define (targ-update-fr-and-check-heap space sn)
  (targ-update-fr targ-proc-entry-frame)
  (let ((flo-space
         (and (> targ-proc-flo-reserved 0)
              (= targ-proc-flo-reserved targ-proc-heap-reserved))))
    (targ-check-conditions space flo-space #f #f sn)))

(define (targ-ssb-reserve space)
  (set! targ-proc-ssb-reserved (+ targ-proc-ssb-reserved space)))

(define (targ-ssb-reserve-and-check space sn)
  (targ-ssb-reserve space)
  (if (> targ-proc-ssb-reserved
         targ-ssb-preallocated)
      (targ-check-conditions #f #f 0 #f sn)))

(define targ-ssb-preallocated 0) ;; number of SSB entries that are free upon
                                 ;; entry to a basic-block

(define targ-combine-checks? #f) ;;TODO: remove when transition to combined checks

(define (targ-check-conditions heap flo ssb poll sn)
  (if (or heap ssb poll)
      (let ((lbl (targ-new-lbl)))
        (targ-fresh-young-clear!)

        (if heap (targ-need-heap))
        (if ssb (targ-need-ssb))
        (if poll (targ-rd-fp))

        (targ-emit (targ-adjust-stack sn))

;;        (targ-repr-exit-block! lbl)

        (targ-emit
         (append (list (string-append
                        (if targ-combine-checks? ;;TODO: remove when transition to combined checks
                            "CHECK"
                            (if poll "POLL" "CHECK"))
                        (if heap "_HEAP" "")
                        (if (and heap (eqv? heap flo)) "_FLO" "")
                        (if ssb "_SSB" "")
                        (if (and poll targ-combine-checks?) "_POLL" "") ;;TODO: change when transition to combined checks
                        )
                       (targ-ref-lbl-val lbl))
                 (if heap (list (+ targ-msection-fudge heap)) '()) ;; TODO: why addition of targ-msection-fudge?
                 (if ssb (list ssb) '())))

;;        (targ-repr-end-block!)

        (targ-gen-label-return* lbl 'return-internal)

        (if heap
            (begin
              (set! targ-proc-heap-reserved 0)
              (set! targ-proc-flo-reserved 0)))
        (if ssb (set! targ-proc-ssb-reserved 0)))))

(define (targ-start-bb fs)
  (set! targ-proc-heap-reserved 0)
  (set! targ-proc-flo-reserved 0)
  (set! targ-proc-ssb-reserved 0)
  (set! targ-proc-fp fs)
  (targ-fresh-young-clear!)
  (targ-stk-cache-disable!))

(define (targ-begin-fr) ; start of a floating point and clean-copy stack region
  (targ-fp-cache-init)
  (targ-stk-cache-init!))

(define (targ-begin-fr-simple lbl)
  (targ-fp-cache-init)
  (targ-stk-cache-init!)
  (if (and targ-proc-zgc-f64-analysis targ-proc-cur-bb-zero-gc?)
      (for-each
        (lambda (loc)
          (targ-fp-cache-enter loc #t))
        (zero-gc-f64-in-locs targ-proc-zgc-f64-analysis lbl))))

(define (targ-update-fr frame)
  (let* ((live
          (frame-live frame))
         (any-closed-live?
          (varset-intersects?
            live
            (list->varset (frame-closed frame)))))

    (define (live? var)
      (or (varset-member? var live)
          (and (eq? var closure-env-var) any-closed-live?)))

    (let loop1 ((i 1) (l (reverse (frame-slots frame))))
      (if (pair? l)
        (begin
          (let ((loc (make-stk i)))
            (if (and (live? (car l))
                     (not (and targ-proc-cur-bb-zero-gc?
                               targ-proc-cur-bb-lbl
                               (zero-gc-f64-carried-loc?
                                 targ-proc-zgc-f64-analysis
                                 targ-proc-cur-bb-lbl
                                 loc))))
                (targ-fp-cache-write-if-dirty loc)))
          (loop1 (+ i 1) (cdr l)))
        (let loop2 ((i 0) (l (frame-regs frame)))
          (if (pair? l)
            (begin
              (let ((loc (make-reg i)))
                (if (and (live? (car l))
                         (not (and targ-proc-cur-bb-zero-gc?
                                   targ-proc-cur-bb-lbl
                                   (zero-gc-f64-carried-loc?
                                     targ-proc-zgc-f64-analysis
                                     targ-proc-cur-bb-lbl
                                     loc))))
                    (targ-fp-cache-write-if-dirty loc)))
              (loop2 (+ i 1) (cdr l)))))))))

;; Management of resources

(define targ-nb-non-reg-res 2)

(define (targ-res-op i op)
  (let ((x (if (< i targ-nb-non-reg-res)
             (cons op (vector-ref '#("HEAP" "FP") i))
             (let ((j (- i targ-nb-non-reg-res)))
               (if (< j (targ-nb-gvm-regs))
                 (cons op (string-append "R" (number->string j)))
                 (if (or (eq? op 'd-) (eq? op 'v-))
                   (let ((k (- j (targ-nb-gvm-regs))))
                     (list "D_F64"
                           (targ-unboxed-index->code k)))
                   #f))))))
    (and x (list 'append " " x))))

(define (targ-unboxed-loc->index loc)
  (cond ((reg? loc)
         (reg-num loc))
        ((stk? loc)
         (+ (- (stk-num loc) 1) (targ-nb-gvm-regs)))
        (else
         (compiler-internal-error
           "targ-unboxed-loc->index, invalid 'loc'" loc))))

(define targ-use-fresh-fp-vars? #f)
(set! targ-use-fresh-fp-vars? #t)

(define (targ-unboxed-index->code i)
  (targ-need-unboxed i)
  (cond (targ-use-fresh-fp-vars?
         (list (string-append
                "F64V"
                (number->string i))))
        ((< i (targ-nb-gvm-regs))
         (list (string-append
                "F64R"
                (number->string i))))
        (else
         (list (string-append
                "F64STK"
                (number->string (+ (- i (targ-nb-gvm-regs)) 1)))))))

(define (targ-unboxed-loc->code loc stamp)
  (targ-unboxed-index->code
    (if (and targ-use-fresh-fp-vars? (not targ-proc-zgc-f64-analysis))
      stamp
      (targ-unboxed-loc->index loc))))

(define (targ-rd-res i)
  (stretchable-vector-set! targ-module-rd-res i #t)
  (stretchable-vector-set! targ-proc-rd-res i #t))

(define (targ-wr-res i)
  (targ-rd-res i)
  (stretchable-vector-set! targ-module-wr-res i #t)
  (stretchable-vector-set! targ-proc-wr-res i #t))

(define (targ-need-heap)
  (targ-wr-res 0))

(define (targ-need-ssb)
  (targ-wr-res 0));;;;;;;;;;;;;;;;;;;;;;;;;;;;TODO: FIX

(define (targ-rd-fp)
  (targ-rd-res 1))

(define (targ-wr-fp)
  (targ-wr-res 1))

(define (targ-rd-reg n)
  (targ-rd-res (+ n targ-nb-non-reg-res)))

(define (targ-wr-reg n)
  (targ-wr-res (+ n targ-nb-non-reg-res)))

(define (targ-need-unboxed n)
  (targ-wr-res
    (+ n (+ targ-nb-non-reg-res (targ-nb-gvm-regs)))))

(define (targ-use-all-res)
  (targ-stk-cache-disable!)
  (let loop ((i (- (+ targ-nb-non-reg-res (targ-nb-gvm-regs)) 1)))
    (if (>= i 0)
      (begin
        (targ-wr-res i)
        (loop (- i 1))))))

(define (targ-pop-pcontext pc)
  (for-each
   (lambda (x)
     (let ((opnd (cdr x)))
       (cond ((reg? opnd)
              (let ((n (reg-num opnd)))
                (targ-rd-reg n)))
             ((stk? opnd)
              (targ-rd-fp)
              (targ-wr-fp))
             (else
              (compiler-internal-error
               "targ-pop-pcontext, unknown 'opnd'" opnd)))))
   (pcontext-map pc)))

(define (targ-push-pcontext pc)
  (for-each
   (lambda (x)
     (let ((opnd (cdr x)))
       (cond ((reg? opnd)
              (let ((n (reg-num opnd)))
                (targ-wr-reg n)))
             ((stk? opnd)
              (targ-rd-fp)
              (targ-wr-fp))
             (else
              (compiler-internal-error
               "targ-push-pcontext, unknown 'opnd'" opnd)))))
   (pcontext-map pc)))

