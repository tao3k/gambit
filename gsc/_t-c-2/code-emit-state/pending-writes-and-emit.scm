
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

