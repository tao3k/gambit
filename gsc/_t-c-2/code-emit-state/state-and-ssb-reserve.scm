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
