;;;----------------------------------------------------------------------------
;;
;; Dumping of objects

;; These routines write out the C code that represents the Scheme objects
;; contained in the compilation module.

;; The compiler unit plan is made only after semantic scanning has assigned
;; all control points and FrameSpecs. It owns physical host placement, not
;; Scheme control or root analysis. A procedure is the natural physical host
;; for Scheme-only code; no module-size threshold or compiler flag selects it.
;; Embedded C retains the configured layout until its host assumptions have
;; an explicit contract. Lists and FrameSpecs in this private plan are read-only.
;; The first admissible split is a return block with no local edges.
;; The preceding global jump terminates, and POLL names the next entry.
;; Only register moves may precede POLL in the moved block.
(define (targ-plan-return-host obj)
  (let* ((info (cadr obj))
         (code (keep (lambda (x) x) (stretchable-vector->list (vector-ref info 0)))))
    (define (operation x)
      (and (pair? x) (car x)))
    (define (return-label x)
      (and (eq? (operation x) 'label)
           (eq? (targ-lbl-val? (cdr x)) 'return)
           (not (targ-lbl-goto? (cdr x)))
           (cdr x)))
    (let loop ((rest code) (before '()))
      (if (and (pair? rest) (pair? (cdr rest)))
          (let ((label (return-label (car rest))))
            (or (and label
                     (pair? before)
                     (equal? (operation (car before)) "JUMPGLOSAFE")
                     (let scan ((tail (cdr rest)) (block (list (car rest))))
                       (and (pair? tail)
                            (let ((op (operation (car tail))))
                              (cond
                               ((and (eq? op 'set-r)
                                     (member (operation (caddar tail)) '(r "STK")))
                                (scan (cdr tail) (cons (car tail) block)))
                               ((and (equal? op "POLL")
                                     (pair? (cdr tail))
                                     (return-label (cadr tail))
                                     (eq? (cadar tail) (targ-lbl-num (cdadr tail))))
                                (vector label (reverse (cons (car tail) block))
                                        (append (reverse before) (cdr tail))
                                        (cdadr tail)))
                               (else #f))))))
                (loop (cdr rest) (cons (car rest) before))))
          #f))))

;; Automatic contiguous CFG host partitioning for oversized pure-Scheme
;; procedures (proved in CfgHostPartitionRefinement.lean, cfg_host_partition.qnt,
;; and compiled-host/cfg-host-partition/harness.c). Keeps every local glbl jump
;; and possible fallthrough inside one physical C host, pins canonical entry
;; (block 0 & block 1) and any 0-val-lbl dead components to host 0, and caps
;; per-host block count to collapse quadratic GCC SSA/RA memory & compile time.
;; Flag-driven & CFG-adaptive contiguous host partitioning for oversized
;; pure-Scheme procedures (proved in CfgHostPartitionRefinement.lean,
;; cfg_host_partition.qnt, and compiled-host/cfg-host-partition/harness.c).
;; Controlled via `-cfg-host-limit N` (C target semantics-preserving option) or
;; `(targ-cfg-host-limit)` alongside `(targ-auto-cfg-host-layout?)`:
;;   < 0 : adaptive (scales per-host block target from Gambit's -compactness,
;;         dominates largest indivisible component S_max, bounds hosts to
;;         O(sqrt(N)), and requires >= 25% quadratic SSA reduction 4*sum(B^2)<=3*N^2)
;;   = 0 : disabled for automatic partitioning (only splits when forced)
;;   > 0 : explicit per-host block target N (auto-triggers at >= 2*N blocks)
(define targ-cfg-host-limit (make-parameter -1))
(define targ-active-cfg-host-limit #f)

(define (targ-effective-cfg-host-limit)
  (let ((opt (if (fixnum? targ-active-cfg-host-limit)
                 targ-active-cfg-host-limit
                 (targ-cfg-host-limit))))
    (if (fixnum? opt) opt -1)))

(define (targ-adaptive-cfg-base-target limit)
  (if (> limit 0)
      limit
      (let* ((raw-c (targ-compactness))
             (c (if (fixnum? raw-c)
                    (max 0 (min 9 raw-c))
                    targ-default-compactness)))
        (- 448 (* c 32)))))

(define (targ-isqrt n)
  (if (< n 2)
      n
      (let loop ((x (quotient n 2)))
        (let ((nx (quotient (+ x (quotient n x)) 2)))
          (if (>= nx x) x (loop nx))))))
