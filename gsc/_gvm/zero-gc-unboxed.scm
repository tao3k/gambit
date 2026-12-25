;;;----------------------------------------------------------------------------
;;
;; Cross-basic-block unboxed `f64` dataflow analysis for `(declare (zero-gc))`
;; procedures.
;;
;; Inside `(declare (zero-gc))` regions, GC safepoints and continuation
;; captures are statically forbidden. Consequently, `reg` and `stk` locations
;; that are provably IEEE-754 `f64` across every incoming CFG edge of a
;; `simple` basic block can stay permanently unboxed in canonical C locals
;; (`___F64R<k>` / `___F64STK<k>`) across loop back-edges and `if`/`cond`
;; joins, eliminating `F64BOX` flushes at basic-block boundaries.

(define zero-gc-f64-result-prims
  '("##fl+" "##fl-" "##fl*" "##fl/"
    "##flabs" "##flmin" "##flmax"
    "##flfloor" "##flceiling" "##fltruncate" "##flround"
    "##flsqrt" "##flsquare" "##flhypot" "##flfma"
    "##flsin" "##flcos" "##fltan"
    "##flasin" "##flacos" "##flatan" "##flatan2"
    "##flexp" "##fllog" "##flexpt"
    "##fixnum->flonum" "##flcopy-sign" "##flcopysign"
    "##f64vector-ref" "##f32vector-ref"))

;; Unboxed 64-bit integer primitive metadata aligned with zero-gc-c99.scm.
(define zero-gc-s64-result-prims
  '("##fx+" "##fx-" "##fx*"
    "##fxand" "##fxior" "##fxxor" "##fxnot"
    "##fxarithmetic-shift" "##fxarithmetic-shift-left" "##fxarithmetic-shift-right"
    "##s64vector-ref-fixnum" "##u64vector-ref-fixnum"))

(define (zero-gc-f64-result-prim? prim-name)
  (zero-gc-str-member? prim-name zero-gc-f64-result-prims))

(define (zero-gc-loc-member? loc locs)
  (let loop ((l locs))
    (if (pair? l)
        (if (eqv? loc (car l))
            #t
            (loop (cdr l)))
        #f)))

(define (zero-gc-loc-add loc locs)
  (if (zero-gc-loc-member? loc locs)
      locs
      (cons loc locs)))

(define (zero-gc-loc-remove loc locs)
  (let loop ((l locs) (acc '()))
    (if (pair? l)
        (if (eqv? loc (car l))
            (loop (cdr l) acc)
            (loop (cdr l) (cons (car l) acc)))
        (reverse acc))))

(define (zero-gc-loc-intersect a b)
  (let loop ((l a) (acc '()))
    (if (pair? l)
        (if (zero-gc-loc-member? (car l) b)
            (loop (cdr l) (cons (car l) acc))
            (loop (cdr l) acc))
        (reverse acc))))

(define (zero-gc-loc-same-set? a b)
  (and (= (length a) (length b))
       (let loop ((l a))
         (if (pair? l)
             (if (zero-gc-loc-member? (car l) b)
                 (loop (cdr l))
                 #f)
             #t))))

(define (zero-gc-const-f64-opnd? opnd)
  (and opnd
       (obj? opnd)
       (let ((v (obj-val opnd)))
         (and (flonum? v)
              ;; Guard against NaN / -0.0 / Inf which C constants may avoid
              (##flfinite? v)
              (not (and (##fl= v 0.0)
                        (##fl< (##fl/ 1.0 v) 0.0)))))))

;; Returns `(local-only? . target-lbl-list)` for the branch instruction of `bb`.
(define (zero-gc-bb-local-succs bb)
  (let ((branch (bb-branch-instr bb)))
    (if (not branch)
        (cons #f '())
        (case (gvm-instr-type branch)
          ((ifjump)
           (cons #t (list (ifjump-true branch) (ifjump-false branch))))
          ((switch)
           (cons #t (cons (switch-default branch)
                          (map switch-case-lbl (switch-cases branch)))))
          ((jump)
           (let ((opnd (jump-opnd branch))
                 (nb-args (jump-nb-args branch)))
             (if (and (lbl? opnd) (not nb-args))
                 (cons #t (list (lbl-num opnd)))
                 (cons #f '()))))
          (else
           (cons #f '()))))))

(define (zero-gc-bb-live-entry-loc? bb loc)
  (let* ((frame (gvm-instr-frame (bb-label-instr bb)))
         (live (frame-live frame)))
    (cond ((reg? loc)
           (let ((n (reg-num loc))
                 (regs (frame-regs frame)))
             (and (< n (length regs))
                  (varset-member? (list-ref regs n) live))))
          ((stk? loc)
           (let* ((k (stk-num loc))
                  (slots (reverse (frame-slots frame))))
             (and (>= k 1)
                  (<= k (length slots))
                  (varset-member? (list-ref slots (- k 1)) live))))
          (else #f))))

(define (zero-gc-simulate-bb-f64 bb in-locs)
  (let loop ((ins (bb-non-branch-instrs bb))
             (cur in-locs))
    (if (pair? ins)
        (let ((instr (car ins)))
          (case (gvm-instr-type instr)
            ((apply)
             (let ((loc (apply-loc instr))
                   (prim-name (proc-obj-name (apply-prim instr))))
               (if (and loc (or (reg? loc) (stk? loc)))
                   (loop (cdr ins)
                         (if (zero-gc-f64-result-prim? prim-name)
                             (zero-gc-loc-add loc cur)
                             (zero-gc-loc-remove loc cur)))
                   (loop (cdr ins) cur))))
            ((copy)
             (let ((opnd (copy-opnd instr))
                   (loc (copy-loc instr)))
               (if (and loc (or (reg? loc) (stk? loc)))
                   (let ((is-f64?
                          (or (zero-gc-const-f64-opnd? opnd)
                              (and opnd
                                   (or (reg? opnd) (stk? opnd))
                                   (zero-gc-loc-member? opnd cur)))))
                     (loop (cdr ins)
                           (if is-f64?
                               (zero-gc-loc-add loc cur)
                               (zero-gc-loc-remove loc cur))))
                   (loop (cdr ins) cur))))
            (else
             (loop (cdr ins) cur))))
        cur)))

;; Computes cross-BB unboxed `f64` maps for a `(declare (zero-gc))` procedure.
;; Returns `#(in-table out-table carried-table)` keyed by BB label number,
;; or `#f` when no zero-gc basic blocks exist in `bbs`.
(define (zero-gc-analyze-cross-bb-f64 bbs)
  (let ((zgc-bbs '()))
    (bbs-for-each-bb
      (lambda (bb)
        (if (bb-zero-gc? bb)
            (set! zgc-bbs (cons bb zgc-bbs))))
      bbs)
    (if (null? zgc-bbs)
        #f
        (let ((preds-tbl (make-table 'test: eqv?))
              (in-tbl    (make-table 'test: eqv?))
              (out-tbl   (make-table 'test: eqv?))
              (all-locs  '()))
          ;; 1. Build predecessor edges among zero-gc BBs and collect candidate f64 locs.
          (for-each
            (lambda (bb)
              (let* ((lbl (bb-lbl-num bb))
                     (succ-info (zero-gc-bb-local-succs bb)))
                (if (car succ-info)
                    (for-each
                      (lambda (slbl)
                        (let ((sbb (lbl-num->bb slbl bbs)))
                          (if (and sbb (bb-zero-gc? sbb))
                              (table-set! preds-tbl slbl
                                          (cons bb (table-ref preds-tbl slbl '()))))))
                      (cdr succ-info)))
                (for-each
                  (lambda (instr)
                    (case (gvm-instr-type instr)
                      ((apply)
                       (let ((loc (apply-loc instr)))
                         (if (and loc (or (reg? loc) (stk? loc))
                                  (zero-gc-f64-result-prim? (proc-obj-name (apply-prim instr))))
                             (set! all-locs (zero-gc-loc-add loc all-locs)))))
                      ((copy)
                       (let ((loc (copy-loc instr)))
                         (if (and loc (or (reg? loc) (stk? loc)))
                             (set! all-locs (zero-gc-loc-add loc all-locs)))))))
                  (bb-non-branch-instrs bb))))
            zgc-bbs)

          ;; 2. Optimistic initialization: simple zero-gc BBs with preds start with all-locs;
          ;;    entry / return / predecessor-less BBs start empty.
          (for-each
            (lambda (bb)
              (let* ((lbl (bb-lbl-num bb))
                     (ltype (label-type (bb-label-instr bb)))
                     (preds (table-ref preds-tbl lbl '()))
                     (init-in (if (and (eq? ltype 'simple) (pair? preds))
                                  all-locs
                                  '())))
                (table-set! in-tbl lbl init-in)
                (table-set! out-tbl lbl (zero-gc-simulate-bb-f64 bb init-in))))
            zgc-bbs)

          ;; 3. Fixed-point iteration until all in/out sets stabilize.
          (let fixpoint ()
            (let ((changed? #f))
              (for-each
                (lambda (bb)
                  (let* ((lbl (bb-lbl-num bb))
                         (ltype (label-type (bb-label-instr bb)))
                         (preds (table-ref preds-tbl lbl '())))
                    (if (and (eq? ltype 'simple) (pair? preds))
                        (let* ((new-in
                                (let loop ((ps (cdr preds))
                                           (acc (table-ref out-tbl (bb-lbl-num (car preds)) '())))
                                  (if (pair? ps)
                                      (loop (cdr ps)
                                            (zero-gc-loc-intersect
                                              acc
                                              (table-ref out-tbl (bb-lbl-num (car ps)) '())))
                                      acc)))
                               (old-in (table-ref in-tbl lbl '())))
                          (if (not (zero-gc-loc-same-set? new-in old-in))
                              (begin
                                (set! changed? #t)
                                (table-set! in-tbl lbl new-in)
                                (table-set! out-tbl lbl (zero-gc-simulate-bb-f64 bb new-in))))))))
                zgc-bbs)
              (if changed? (fixpoint))))

          ;; 4. Compute per-BB carried-unboxed set: locs that can skip F64BOX at BB exit.
          (let ((carried-tbl (make-table 'test: eqv?)))
            (for-each
              (lambda (bb)
                (let* ((lbl (bb-lbl-num bb))
                       (succ-info (zero-gc-bb-local-succs bb))
                       (out-locs (table-ref out-tbl lbl '())))
                  (if (and (car succ-info) (pair? (cdr succ-info)))
                      (let ((carried
                             (let loop ((ls out-locs) (acc '()))
                               (if (pair? ls)
                                   (let* ((loc (car ls))
                                          (ok?
                                           (let check ((slbls (cdr succ-info)))
                                             (if (pair? slbls)
                                                 (let ((sbb (lbl-num->bb (car slbls) bbs)))
                                                   (if (and sbb
                                                            (or (not (zero-gc-bb-live-entry-loc? sbb loc))
                                                                (zero-gc-loc-member?
                                                                  loc
                                                                  (table-ref in-tbl (car slbls) '()))))
                                                       (check (cdr slbls))
                                                       #f))
                                                 #t))))
                                     (loop (cdr ls) (if ok? (cons loc acc) acc)))
                                   (reverse acc)))))
                        (table-set! carried-tbl lbl carried))
                      (table-set! carried-tbl lbl '()))))
              zgc-bbs)
            (vector in-tbl out-tbl carried-tbl))))))

(define (zero-gc-f64-in-locs analysis lbl)
  (if analysis
      (table-ref (vector-ref analysis 0) lbl '())
      '()))

(define (zero-gc-f64-out-locs analysis lbl)
  (if analysis
      (table-ref (vector-ref analysis 1) lbl '())
      '()))

(define (zero-gc-f64-carried-loc? analysis lbl loc)
  (and analysis
       (zero-gc-loc-member? loc (table-ref (vector-ref analysis 2) lbl '()))))
