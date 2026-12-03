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
(define targ-proc-fused-entry     #f)
(define targ-proc-exit-frame      #f)
;; This label comes from the GVM block, before emission inserts retry labels.
(define targ-proc-kernel-role-label #f)
(define targ-proc-kernel-roles      #f)

(define targ-proc-demand-lbl      #f)
(define targ-proc-demand-stack-end #f)
(define targ-proc-demand-plan #f)
(define targ-proc-heap-committed 0)
(define targ-proc-gate2-name #f)
(define targ-proc-line-sn #f)
(define targ-proc-line-live #f)
(define targ-proc-line-write #f)

(define (targ-loc-slot loc)
  (if (and loc (stk? loc)) (stk-num loc) 0))

(define (targ-instr-frame-slot instr)
  (let ((frame (gvm-instr-frame instr)))
    (if frame (frame-size frame) 0)))

(define (targ-instr-write-slot instr)
  (max (targ-instr-frame-slot instr)
       (case (gvm-instr-type instr)
         ((copy) (targ-loc-slot (copy-loc instr)))
         ((apply) (targ-loc-slot (apply-loc instr)))
         ((close)
          (let loop ((parms (close-parms instr)) (slot 0))
            (if (null? parms)
                slot
                (loop (cdr parms)
                      (max slot
                           (targ-loc-slot (closure-parms-loc (car parms))))))))
         (else 0))))

(define (targ-straight-line-accounts code)
  ;; code-slots-needed is the live demand after an instruction. Assigning
  ;; a destination stack slot lowers it, so it is not the high-water of
  ;; the writes still ahead in this straight line.
  (let loop ((l code) (live 0) (write 0) (start? #t))
    (if (or (null? l)
            (and (not start?)
                 (eq? (gvm-instr-type (code-gvm-instr (car l))) 'label)))
        (cons live write)
        (loop (cdr l)
              (max live (or (code-slots-needed (car l)) 0))
              (max write (targ-instr-write-slot (code-gvm-instr (car l))))
              #f))))

(define (targ-entry-roots-fit? frame)
  (or (not frame)
      (not targ-proc-demand-stack-end)
      (let loop ((i 1) (slots (reverse (frame-slots frame))))
        (cond ((not (pair? slots)) #t)
              ((and (frame-live? (car slots) frame)
                    (> i targ-proc-demand-stack-end))
               #f)
              (else (loop (+ i 1) (cdr slots)))))))

(define (make-write-group-plan instr frame fp code-idx stack-cell heap-cell stack heap reserved-end)
  (vector 'write-group-plan instr frame fp code-idx stack-cell heap-cell stack heap reserved-end 'open))
(define (wgp-fp plan)           (vector-ref plan 3))
(define (wgp-stack-cell plan)   (vector-ref plan 5))
(define (wgp-heap-cell plan)    (vector-ref plan 6))
(define (wgp-stack plan)        (vector-ref plan 7))
(define (wgp-heap plan)         (vector-ref plan 8))
(define (wgp-reserved-end plan) (vector-ref plan 9))
(define (wgp-phase plan)        (vector-ref plan 10))
(define (wgp-set-reserved-end! plan reserved-end)
  (if (and plan (eq? (wgp-phase plan) 'open))
      (vector-set! plan 9 (max (wgp-reserved-end plan) (or reserved-end 0)))))
(define (wgp-expand! plan stack heap reserved-end)
  (let ((next-stack (max stack (wgp-stack plan)))
        (next-heap (max heap (wgp-heap plan))))
    (set-car! (cdr (wgp-stack-cell plan)) (number->string next-stack))
    (set-car! (cdr (wgp-heap-cell plan)) (number->string next-heap))
    (vector-set! plan 7 next-stack)
    (vector-set! plan 8 next-heap)
    (wgp-set-reserved-end! plan reserved-end)))
(define (wgp-commit! plan)
  (vector-set! plan 10 'committed)
  (set-car! (cdr (wgp-stack-cell plan)) (number->string (wgp-stack plan)))
  (set-car! (cdr (wgp-heap-cell plan)) (number->string (wgp-heap plan))))

(define (targ-demand-covers? sn heap)
  (and targ-proc-demand-plan
       (eq? (wgp-phase targ-proc-demand-plan) 'open)
       targ-proc-demand-lbl
       targ-proc-demand-stack-end
       (targ-entry-roots-fit? targ-proc-entry-frame)
       (<= sn targ-proc-demand-stack-end)
       (<= heap (wgp-heap targ-proc-demand-plan))))
(define targ-proc-instr #f)
(define targ-label-reset-fr?      #t)
(define targ-demand-raw-spills?   #f)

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
  (targ-emit-label lbl 'return (targ-make-frame-spec 'normal fs link gc-map)))

(define (targ-emit-label-return-task lbl fs link gc-map label-descr)
  (targ-emit-label lbl 'return (targ-make-frame-spec 'task fs link gc-map)))

(define (targ-emit-label-return-internal lbl fs link gc-map label-descr)
  (targ-emit-label lbl 'return (targ-make-frame-spec 'internal fs link gc-map)))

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
  (set! targ-proc-heap-reserved (+ targ-proc-heap-reserved space))
  (if flo?
      (set! targ-proc-flo-reserved (+ targ-proc-flo-reserved space))))

(define (targ-heap-reserve-and-check space flo? sn)
  (targ-heap-reserve space flo?)
  (if (> (+ targ-proc-heap-reserved
            (* (targ-fp-cache-dirty-count) targ-flonum-space))
         targ-msection-fudge)
      (targ-update-fr-and-check-heap space sn)
      (targ-admit-write-group sn)))

(define (targ-update-fr-and-check-heap space sn)
  (targ-admit-write-group sn)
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

        (if heap (targ-need-heap))
        (if ssb (targ-need-ssb))
        (if poll (targ-rd-fp))

        (targ-emit (targ-adjust-stack sn))
        (targ-finish-write-group)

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
              (set! targ-proc-heap-committed 0)
              (set! targ-proc-flo-reserved 0)))
        (if ssb (set! targ-proc-ssb-reserved 0)))))

;; The label operand stays a cell. targ-code resolves it after numbers
;; are assigned. number->string on that cell is a type error.
(define (targ-demand-label-operand lbl)
  (list "LBL" (targ-ref-lbl-val lbl)))

(define (targ-note-group-site operation lbl)
  (targ-emit
   (list 'append operation "(___ps,"
         (targ-c-string targ-proc-gate2-name) ","
         (targ-ref-lbl-val lbl) ","
         (targ-demand-label-operand lbl) ",___fp);"
         #\newline)))

(define (targ-group-heap-words)
  (+ (max 0 (- (or targ-proc-heap-reserved 0)
               (or targ-proc-heap-committed 0)))
     (* (targ-fp-cache-dirty-count) targ-flonum-space)))

(define (targ-group-stack-words sn)
  (max 0 (- (if targ-proc-line-sn
                (max sn targ-proc-line-sn)
                sn)
            targ-proc-fp)))

(define (targ-commit-write-group lbl)
  (targ-emit
   (list 'append
         "___group_demand_commit(___ps,"
         (targ-demand-label-operand lbl)
         ",___demand_attempt);"
         #\newline)))

(define (targ-frame-slot-index var frame)
  (let loop ((i 1) (l (reverse (frame-slots frame))))
    (cond ((not (pair? l)) #f)
          ((eq? (car l) var) i)
          (else (loop (+ i 1) (cdr l))))))

(define (targ-frame-reg-index var frame)
  (let loop ((i 0) (l (frame-regs frame)))
    (cond ((not (pair? l)) #f)
          ((eq? (car l) var) i)
          (else (loop (+ i 1) (cdr l))))))

(define (targ-fp-cache-dirty? opnd)
  (and targ-fp-cache-enabled?
       (vector? targ-fp-cache)
       (let ((v (vector-ref targ-fp-cache 1)))
         (let loop ((i 0))
           (and (< i (vector-length v))
                (let ((x (vector-ref v i)))
                  (if (and x (vector-ref x 1) (eqv? (vector-ref x 0) opnd))
                      #t
                      (loop (+ i 1)))))))))

(define (targ-each-dirty-unboxed proc)
  (if (and targ-fp-cache-enabled? (vector? targ-fp-cache))
      (let ((v (vector-ref targ-fp-cache 1)))
        (let loop ((i 0))
          (if (< i (vector-length v))
              (let ((x (vector-ref v i)))
                (if (and x (vector-ref x 1))
                    (proc (vector-ref x 0) (vector-ref x 2)))
                (loop (+ i 1))))))))

(define (targ-unboxed-bits-expr loc stamp)
  (list 'append
        "___CAST(___WORD,___F64_TO_U64("
        (targ-unboxed-loc->code loc stamp)
        "))"))

(define (targ-spill-dirty-unboxed)
  (targ-each-dirty-unboxed
   (lambda (loc stamp)
     (cond ((reg? loc)
            (targ-emit
             (targ-loc-no-invalidate loc (targ-unboxed-bits-expr loc stamp))))
           ((stk? loc)
            (targ-rd-fp)
            (targ-emit
             (list "SET_STK"
                   (- (stk-num loc) targ-proc-fp)
                   (targ-unboxed-bits-expr loc stamp))))))))

(define (targ-reload-dirty-unboxed)
  (targ-each-dirty-unboxed
   (lambda (loc stamp)
     (let ((source
            (cond ((reg? loc)
                   (let ((n (reg-num loc)))
                     (targ-rd-reg n)
                     (cons 'r n)))
                  ((stk? loc)
                   (begin
                     (targ-rd-fp)
                     (list "STK" (- (stk-num loc) targ-proc-fp))))
                  (else #f))))
       (if source
           (targ-emit
            (list "SET_F64"
                  (targ-unboxed-loc->code loc stamp)
                  (list 'append "___F64_FROM_U64(___CAST(___U64," source "))"))))))))

(define (targ-scrub-dirty-unboxed)
  ;; Overwrite raw IEEE-754 bit spills with ___FAL immediately after
  ;; ___group_demand_enter succeeds so dead spilled registers/slots cannot
  ;; leak unboxed doubles into subsequent ___RETI GC root maps.
  (targ-each-dirty-unboxed
   (lambda (loc stamp)
     (cond ((reg? loc)
            (targ-emit
             (targ-loc-no-invalidate loc (targ-opnd (make-obj false-object)))))
           ((stk? loc)
            (targ-rd-fp)
            (targ-emit
             (list "SET_STK"
                   (- (stk-num loc) targ-proc-fp)
                   (targ-opnd (make-obj false-object)))))))))

(define (targ-finish-write-group)
  (if targ-proc-demand-lbl
      (let ((plan targ-proc-demand-plan))
        (if plan
            (begin
              (wgp-commit! plan)
              (set! targ-proc-heap-committed (wgp-reserved-end plan))))
        (targ-commit-write-group targ-proc-demand-lbl)
        (set! targ-proc-demand-lbl #f)
        (set! targ-proc-demand-stack-end #f)
        (set! targ-proc-demand-plan #f))))

(define (targ-entry-frame-live-depth frame)
  (let loop ((vars (reverse (frame-slots frame))) (slot 1) (depth 0))
    (if (pair? vars)
        (loop (cdr vars) (+ slot 1)
              (if (or (eq? (car vars) ret-var)
                      (frame-live? (car vars) frame))
                  slot
                  depth))
        depth)))

(define (targ-publish-backed-entry-frame)
  (if (and targ-proc-entry-frame targ-proc-demand-stack-end)
      (let ((fs (targ-entry-frame-live-depth targ-proc-entry-frame)))
        (if (> fs targ-proc-fp)
            (if (and targ-proc-demand-lbl
                     (<= fs targ-proc-demand-stack-end))
                ;; The preceding write group already owns these slots.
                ;; Publish the live prefix, including a stacked RA, before
                ;; retiring that grant. Dead logical tail slots need no read.
                (targ-emit (targ-adjust-stack fs))
                (compiler-internal-error
                  "targ-publish-backed-entry-frame, unbacked entry frame"
                  targ-proc-fp fs (frame-size targ-proc-entry-frame)
                  targ-proc-demand-stack-end
                  targ-proc-unique-name
                  (map (lambda (var)
                         (list (eq? var ret-var)
                               (and (frame-live? var targ-proc-entry-frame)
                                    #t)))
                       (reverse (frame-slots targ-proc-entry-frame)))))))))

(define (targ-return-slot frame)
  (let loop ((vars (reverse (frame-slots frame))) (slot 1))
    (cond ((not (pair? vars)) #f)
          ((eq? (car vars) ret-var) slot)
          (else (loop (cdr vars) (+ slot 1))))))

(define (targ-return-is-active? frame)
  (and frame
       (or (memq ret-var (frame-regs frame))
           (let ((slot (targ-return-slot frame)))
             (and slot (<= slot targ-proc-fp))))))

(define (targ-entry-live-words)
  (if targ-proc-entry-frame
      (max 0 (- (targ-entry-frame-live-depth targ-proc-entry-frame)
                targ-proc-fp))
      0))

(define targ-admitting? #f)

(define (targ-expand-pending-write-group stack heap)
  (let ((plan targ-proc-demand-plan))
    ;; The enter line keeps mutable stack and heap cells and is printed
    ;; after the whole group. Later allocations in the same uncommitted
    ;; group must grow those cells. The generator replaces entry-frame on
    ;; every instruction, so the grant stays the fp and live-root coverage
    ;; captured when the group opened.
    (and plan targ-proc-demand-lbl
         (eq? (wgp-phase plan) 'open)
         (= targ-proc-fp (wgp-fp plan))
         (targ-entry-roots-fit? targ-proc-entry-frame)
         (begin
           (wgp-expand! plan stack heap (or targ-proc-heap-reserved 0))
           (set! targ-proc-demand-stack-end (+ targ-proc-fp (wgp-stack plan)))
           #t))))

(define (targ-admit-write-group sn)
  (if targ-admitting?
      #f
      (begin
        (targ-publish-backed-entry-frame)
        (let ((stack (max (targ-group-stack-words sn)
                          (targ-entry-live-words)))
              (heap (targ-group-heap-words))
              (saved-raw-spills? targ-demand-raw-spills?)
              (saved-reset-fr? targ-label-reset-fr?))
          (if (targ-demand-covers? (+ targ-proc-fp stack) heap)
              (begin
                (wgp-set-reserved-end! targ-proc-demand-plan (or targ-proc-heap-reserved 0))
                #f)
              (if (targ-expand-pending-write-group stack heap)
                  #f
                  (begin
                    (targ-finish-write-group)
                    (let ((fresh-heap (targ-group-heap-words)))
                      (if (and targ-proc-entry-frame
                               (or (> stack 0) (> fresh-heap 0)))
                          (dynamic-wind
                            (lambda () (set! targ-admitting? #t))
                            (lambda ()
                              (let ((pre (targ-new-lbl)))
                                ;; Admission reads both cursors and may reload them after GC,
                                ;; including groups that only need additional stack slots.
                                (targ-need-heap)
                                (targ-wr-fp)
                                (targ-note-group-site "___GATE2_OPEN" pre)
                                (targ-spill-dirty-unboxed)
                                (set! targ-demand-raw-spills? #t)
                                (set! targ-label-reset-fr? #f)
                                (targ-gen-label-return* pre 'return-demand)
                                (set! targ-demand-raw-spills? #f)
                                (set! targ-label-reset-fr? #t)
                                (targ-reload-dirty-unboxed)
                                (targ-note-group-site "___GATE2_ENTER" pre)
                                (let ((stack-cell (list 'append (number->string stack)))
                                      (heap-cell (list 'append (number->string fresh-heap))))
                                  (targ-emit
                                   (list 'append
                                         "if(!___group_demand_enter(___ps,&___hp,&___fp,"
                                         stack-cell
                                         ","
                                         heap-cell
                                         ","
                                         (targ-demand-label-operand pre)
                                         ",&___demand_attempt)){___ps->temp1="
                                         (targ-demand-label-operand pre)
                                         ";___JUMPEXTPRM(___NOTHING,___ps->handler_stack_limit);}"
                                         #\newline))
                                  (targ-scrub-dirty-unboxed)
                                  (set! targ-proc-demand-lbl pre)
                                  (set! targ-proc-demand-stack-end (+ targ-proc-fp stack))
                                  (set! targ-proc-demand-plan
                                    (make-write-group-plan
                                      targ-proc-instr targ-proc-entry-frame targ-proc-fp
                                      targ-proc-code-length stack-cell heap-cell
                                      stack fresh-heap (or targ-proc-heap-reserved 0))))))
                            (lambda ()
                              (set! targ-demand-raw-spills? saved-raw-spills?)
                              (set! targ-label-reset-fr? saved-reset-fr?)
                              (set! targ-admitting? #f))))))))))))

(define (targ-start-bb fs)
  (targ-finish-write-group)
  (set! targ-proc-heap-reserved 0)
  (set! targ-proc-heap-committed 0)
  (set! targ-proc-flo-reserved 0)
  (set! targ-proc-ssb-reserved 0)
  (set! targ-proc-fp fs))

(define (targ-begin-fr) ; start of a floating point region
  (targ-fp-cache-init))

(define (targ-update-fr frame)
  (targ-publish-backed-entry-frame)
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
          (if (live? (car l))
            (targ-fp-cache-write-if-dirty (make-stk i)))
          (loop1 (+ i 1) (cdr l)))
        (let loop2 ((i 0) (l (frame-regs frame)))
          (if (pair? l)
            (begin
              (if (live? (car l))
                (targ-fp-cache-write-if-dirty (make-reg i)))
              (loop2 (+ i 1) (cdr l)))))))))

;; Management of resources

(define targ-nb-non-reg-res 2)

(define (targ-res-op i op)
  (let ((x (if (< i targ-nb-non-reg-res)
             (cons op (vector-ref '#("HEAP" "FP") i))
             (let ((j (- i targ-nb-non-reg-res)))
               (if (< j (targ-nb-gvm-regs))
                 (cons op (string-append "R" (number->string j)))
                 (if (eq? op 'd-)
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
    (if targ-use-fresh-fp-vars?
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

