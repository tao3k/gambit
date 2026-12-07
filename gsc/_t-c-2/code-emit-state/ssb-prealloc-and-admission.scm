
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
