;;;============================================================================
;;; File: "mir/emit-ctx.scm"
;;; Explicit per-procedure MIR emitter context and low-level emission helpers.
;;;============================================================================

;; Context vector layout (33 slots):
;;  0: layout          1: lpfx            2: ph-lbl0        3: l-fixed
;;  4: l-exit          5: self-reg        6: i64-locals-tbl 7: i64-locals-rev
;;  8: f64-locals-tbl  9: f64-locals-rev 10: f32-locals-tbl 11: f32-locals-rev
;; 12: insns-rev      13: tmp-counter    14: ftmp-counter   15: f32tmp-counter
;; 16: lbl-counter    17: need-lp?       18: need-cns?      19: need-sub?
;; 20: need-sym?      21: need-key?      22: dirty-hp?      23: dirty-fp?
;; 24: glo-addr-tbl   25: list-alloc-off 26: l-cdisp        27: cluster-fixed-tbl
;; 28: cluster-lbl-tbl 29: cluster-can-cdisp? 30: dirty-regs-vec
;; 31: glo-idx-tbl    32: need-glo?

(define (make-mir-ctx layout lpfx ph-lbl0 l-fixed l-exit self-reg
                      glo-addr-tbl l-cdisp cluster-fixed-tbl cluster-lbl-tbl
                      cluster-can-cdisp? nb-gvm-regs glo-idx-tbl)
  (vector layout lpfx ph-lbl0 l-fixed l-exit self-reg
          (make-table 'test: equal?) '()
          (make-table 'test: equal?) '()
          (make-table 'test: equal?) '()
          '() 0 0 0 0
          #f #f #f #f #f #f #f
          glo-addr-tbl 0
          l-cdisp cluster-fixed-tbl cluster-lbl-tbl cluster-can-cdisp?
          (make-vector nb-gvm-regs #f)
          glo-idx-tbl #f))

(define (mir-ctx-layout ctx)             (vector-ref ctx 0))
(define (mir-ctx-lpfx ctx)               (vector-ref ctx 1))
(define (mir-ctx-lpfx-set! c v)          (vector-set! c 1 v))
(define (mir-ctx-ph-lbl0 ctx)            (vector-ref ctx 2))
(define (mir-ctx-ph-lbl0-set! c v)       (vector-set! c 2 v))
(define (mir-ctx-l-fixed ctx)            (vector-ref ctx 3))
(define (mir-ctx-l-fixed-set! c v)       (vector-set! c 3 v))
(define (mir-ctx-l-exit ctx)             (vector-ref ctx 4))
(define (mir-ctx-self-reg ctx)           (vector-ref ctx 5))
(define (mir-ctx-i64-locals-tbl ctx)     (vector-ref ctx 6))
(define (mir-ctx-i64-locals-rev ctx)     (vector-ref ctx 7))
(define (mir-ctx-i64-locals-rev-set! c v)(vector-set! c 7 v))
(define (mir-ctx-f64-locals-tbl ctx)     (vector-ref ctx 8))
(define (mir-ctx-f64-locals-rev ctx)     (vector-ref ctx 9))
(define (mir-ctx-f64-locals-rev-set! c v)(vector-set! c 9 v))
(define (mir-ctx-f32-locals-tbl ctx)     (vector-ref ctx 10))
(define (mir-ctx-f32-locals-rev ctx)     (vector-ref ctx 11))
(define (mir-ctx-f32-locals-rev-set! c v)(vector-set! c 11 v))
(define (mir-ctx-insns-rev ctx)          (vector-ref ctx 12))
(define (mir-ctx-insns-rev-set! c v)     (vector-set! c 12 v))
(define (mir-ctx-tmp-counter ctx)        (vector-ref ctx 13))
(define (mir-ctx-tmp-counter-set! c v)   (vector-set! c 13 v))
(define (mir-ctx-ftmp-counter ctx)       (vector-ref ctx 14))
(define (mir-ctx-ftmp-counter-set! c v)  (vector-set! c 14 v))
(define (mir-ctx-f32tmp-counter ctx)     (vector-ref ctx 15))
(define (mir-ctx-f32tmp-counter-set! c v)(vector-set! c 15 v))
(define (mir-ctx-lbl-counter ctx)        (vector-ref ctx 16))
(define (mir-ctx-lbl-counter-set! c v)   (vector-set! c 16 v))
(define (mir-ctx-need-lp? ctx)           (vector-ref ctx 17))
(define (mir-ctx-need-lp?-set! c v)      (vector-set! c 17 v))
(define (mir-ctx-need-cns? ctx)          (vector-ref ctx 18))
(define (mir-ctx-need-cns?-set! c v)     (vector-set! c 18 v))
(define (mir-ctx-need-sub? ctx)          (vector-ref ctx 19))
(define (mir-ctx-need-sub?-set! c v)     (vector-set! c 19 v))
(define (mir-ctx-need-sym? ctx)          (vector-ref ctx 20))
(define (mir-ctx-need-sym?-set! c v)     (vector-set! c 20 v))
(define (mir-ctx-need-key? ctx)          (vector-ref ctx 21))
(define (mir-ctx-need-key?-set! c v)     (vector-set! c 21 v))
(define (mir-ctx-dirty-hp? ctx)          (vector-ref ctx 22))
(define (mir-ctx-dirty-hp?-set! c v)     (vector-set! c 22 v))
(define (mir-ctx-dirty-fp? ctx)          (vector-ref ctx 23))
(define (mir-ctx-dirty-fp?-set! c v)     (vector-set! c 23 v))
(define (mir-ctx-glo-addr-tbl ctx)       (vector-ref ctx 24))
(define (mir-ctx-list-alloc-off ctx)     (vector-ref ctx 25))
(define (mir-ctx-list-alloc-off-set! c v)(vector-set! c 25 v))
(define (mir-ctx-l-cdisp ctx)            (vector-ref ctx 26))
(define (mir-ctx-cluster-fixed-tbl ctx)  (vector-ref ctx 27))
(define (mir-ctx-cluster-lbl-tbl ctx)    (vector-ref ctx 28))
(define (mir-ctx-cluster-can-cdisp? ctx) (vector-ref ctx 29))
(define (mir-ctx-dirty-regs-vec ctx)     (vector-ref ctx 30))
(define (mir-ctx-glo-idx-tbl ctx)        (vector-ref ctx 31))
(define (mir-ctx-need-glo? ctx)          (vector-ref ctx 32))
(define (mir-ctx-need-glo?-set! c v)     (vector-set! c 32 v))

(define (mir-mark-reg-dirty! ctx k)
  (let ((dv (mir-ctx-dirty-regs-vec ctx)))
    (if (and (>= k 0) (< k (vector-length dv)))
        (vector-set! dv k #t))))

(define (mir-flush-list-alloc! ctx)
  (let ((off (mir-ctx-list-alloc-off ctx)))
    (if (> off 0)
        (begin
          (mir-ctx-list-alloc-off-set! ctx 0)
          (mir-emit-op! ctx "add" "v_hp" "v_hp" (number->string off))))))

(define (mir-touch-hp-rw! ctx)
  (mir-flush-list-alloc! ctx)
  (mir-reg-i64! ctx "v_hp")
  (mir-ctx-dirty-hp?-set! ctx #t))

(define (mir-touch-fp-rw! ctx)
  (mir-reg-i64! ctx "v_fp")
  (mir-ctx-dirty-fp?-set! ctx #t))

(define (mir-reset-temps! ctx)
  (mir-ctx-tmp-counter-set! ctx 0)
  (mir-ctx-ftmp-counter-set! ctx 0)
  (mir-ctx-f32tmp-counter-set! ctx 0))

(define (mir-glo-addr-reg ctx name-str)
  (let* ((gid (targ-mir-glo-c-id name-str))
         (cached (table-ref (mir-ctx-glo-addr-tbl ctx) gid #f)))
    (or cached
        (let ((ga (mir-fresh-t! ctx))
              (git (mir-ctx-glo-idx-tbl ctx)))
          (if git
              (let ((idx (table-ref git gid #f)))
                (mir-ctx-need-glo?-set! ctx #t)
                (mir-emit-op! ctx "mov" ga
                              (mir-mem-i64 "v_glo"
                                           (* idx (mir-abi-ws (mir-ctx-layout ctx))))))
              (mir-emit-op! ctx "mov" ga gid))
          ga))))

(define (mir-reg-i64! ctx name)
  (let ((tbl (mir-ctx-i64-locals-tbl ctx)))
    (if (not (table-ref tbl name #f))
        (begin
          (table-set! tbl name #t)
          (mir-ctx-i64-locals-rev-set! ctx
            (cons name (mir-ctx-i64-locals-rev ctx)))))
    name))

(define (mir-reg-f64! ctx name)
  (let ((tbl (mir-ctx-f64-locals-tbl ctx)))
    (if (not (table-ref tbl name #f))
        (begin
          (table-set! tbl name #t)
          (mir-ctx-f64-locals-rev-set! ctx
            (cons name (mir-ctx-f64-locals-rev ctx)))))
    name))

(define (mir-reg-f32! ctx name)
  (let ((tbl (mir-ctx-f32-locals-tbl ctx)))
    (if (not (table-ref tbl name #f))
        (begin
          (table-set! tbl name #t)
          (mir-ctx-f32-locals-rev-set! ctx
            (cons name (mir-ctx-f32-locals-rev ctx)))))
    name))

(define (mir-fresh-t! ctx)
  (let ((n (mir-ctx-tmp-counter ctx)))
    (mir-ctx-tmp-counter-set! ctx (+ n 1))
    (mir-reg-i64! ctx (string-append "t_" (number->string n)))))

(define (mir-fresh-ft! ctx)
  (let ((n (mir-ctx-ftmp-counter ctx)))
    (mir-ctx-ftmp-counter-set! ctx (+ n 1))
    (mir-reg-f64! ctx (string-append "ft_" (number->string n)))))

(define (mir-fresh-f32t! ctx)
  (let ((n (mir-ctx-f32tmp-counter ctx)))
    (mir-ctx-f32tmp-counter-set! ctx (+ n 1))
    (mir-reg-f32! ctx (string-append "sf_" (number->string n)))))

(define (mir-fresh-lbl! ctx)
  (let ((n (mir-ctx-lbl-counter ctx)))
    (mir-ctx-lbl-counter-set! ctx (+ n 1))
    (string-append (mir-ctx-lpfx ctx) "m" (number->string n))))

(define (mir-emit-op! ctx op . args)
  (mir-ctx-insns-rev-set! ctx (cons (cons op args) (mir-ctx-insns-rev ctx))))

(define (mir-emit-lbl-def! ctx l)
  (mir-ctx-insns-rev-set! ctx (cons (cons 'lbl l) (mir-ctx-insns-rev ctx))))

(define (mir-write-insn! port item)
  (if (eq? (car item) 'lbl)
      (begin
        (display (cdr item) port)
        (display ":\n" port))
      (begin
        (display "  " port)
        (display (car item) port)
        (let ((args (cdr item)))
          (if (pair? args)
              (begin
                (display " " port)
                (display (car args) port)
                (let loop ((l (cdr args)))
                  (if (pair? l)
                      (begin
                        (display ", " port)
                        (display (car l) port)
                        (loop (cdr l))))))))
        (newline port))))

(define (mir-mem-typed ty base off)
  (if (= off 0)
      (string-append ty ":(" base ")")
      (string-append ty ":" (number->string off) "(" base ")")))

(define (mir-mem-idx-typed ty base idx scale off)
  (let ((disp (if (= off 0) "" (number->string off))))
    (if (= scale 1)
        (string-append ty ":" disp "(" base ", " idx ")")
        (string-append ty ":" disp "(" base ", " idx ", " (number->string scale) ")"))))

(define (mir-mem-i64 base off) (mir-mem-typed "i64" base off))
(define (mir-mem-d base off)   (mir-mem-typed "d" base off))
(define (mir-mem-f base off)   (mir-mem-typed "f" base off))

(define (targ-mir-const-fixnum-int e)
  (and (pair? e)
       (string? (car e))
       (let ((h (car e))
             (args (cdr e)))
         (cond ((string=? h "FIX_0") 0)
               ((string=? h "FIX_1") 1)
               ((and (string=? h "FIX") (pair? args))
                (targ-mir-unwrap-int (car args)))
               (else #f)))))

(define (mir-gvm-reg-var ctx k)
  (mir-reg-i64! ctx (string-append "v_r" (number->string k))))

(define (mir-make-hd-bytes-str layout bytes-int subtype-int tag-int)
  (number->string
   (+ (* bytes-int (expt 2 (mir-abi-lf layout)))
      (* subtype-int (expt 2 (mir-abi-htb layout)))
      tag-int)))

(define (mir-make-hd-words-str layout words-int subtype-int)
  (mir-make-hd-bytes-str layout
                         (* words-int (mir-abi-ws layout))
                         subtype-int
                         (mir-abi-hd-movable0 layout)))

(define (mir-lbl-addr-into! ctx dst n-int)
  (mir-ctx-need-lp?-set! ctx #t)
  (let ((off (* (+ (mir-ctx-ph-lbl0 ctx) n-int)
                (mir-abi-label-bytes (mir-ctx-layout ctx)))))
    (if (= off 0)
        (mir-emit-op! ctx "mov" dst "v_lp")
        (mir-emit-op! ctx "add" dst "v_lp" (number->string off)))
    dst))

(define (mir-prc-addr-into! ctx idx-int dst)
  (mir-ctx-need-lp?-set! ctx #t)
  (let ((off (* idx-int (mir-abi-label-bytes (mir-ctx-layout ctx)))))
    (if (= off 0)
        (mir-emit-op! ctx "mov" dst "v_lp")
        (mir-emit-op! ctx "add" dst "v_lp" (number->string off)))
    dst))

(define (mir-imm-const-str layout e)
  (let ((tb (mir-abi-tb layout))
        (tb-fx (mir-abi-tb-fixnum layout)))
    (and (pair? e)
         (string? (car e))
         (let ((h (car e))
               (args (cdr e)))
           (cond ((string=? h "TRU") (number->string (mir-abi-imm-tru layout)))
                 ((string=? h "FAL") (number->string (mir-abi-imm-fal layout)))
                 ((string=? h "NUL") (number->string (mir-abi-imm-nul layout)))
                 ((string=? h "VOID")(number->string (mir-abi-imm-void layout)))
                 ((string=? h "EOF") (number->string (mir-abi-imm-eof layout)))
                 ((string=? h "ABSENT") (number->string (mir-abi-imm-absent layout)))
                 ((string=? h "UNUSED") (number->string (mir-abi-imm-unused layout)))
                 ((string=? h "DELETED")(number->string (mir-abi-imm-deleted layout)))
                 ((string=? h "UNB1")   (number->string (mir-abi-imm-unb1 layout)))
                 ((string=? h "UNB2")   (number->string (mir-abi-imm-unb2 layout)))
                 ((string=? h "OPTIONAL")(number->string (mir-abi-imm-optional layout)))
                 ((string=? h "KEYOBJ") (number->string (mir-abi-imm-keyobj layout)))
                 ((string=? h "REST")   (number->string (mir-abi-imm-rest layout)))
                 ((string=? h "MISSING")(number->string (mir-abi-imm-missing layout)))
                 ((string=? h "FIX_0")  "0")
                 ((string=? h "FIX_1")
                  (targ-mir-fixnum-literal 1 tb-fx))
                 ((string=? h "FIX")
                  (targ-mir-fixnum-literal
                   (targ-mir-unwrap-int (car args))
                   tb-fx))
                 ((string=? h "CHR")
                  (number->string
                   (+ (* (character->unicode (cdar args)) (expt 2 tb))
                      (mir-abi-t-special layout))))
                 (else #f))))))

(define (mir-store-loc! ctx loc val-opnd)
  (let* ((layout (mir-ctx-layout ctx))
         (ws (mir-abi-ws layout)))
    (cond ((and (pair? loc) (eq? (car loc) 'r))
           (mir-mark-reg-dirty! ctx (cdr loc))
           (mir-emit-op! ctx "mov" (mir-gvm-reg-var ctx (cdr loc)) val-opnd))
          ((targ-mir-wvar-name loc)
           =>
           (lambda (wv)
             (mir-emit-op! ctx "mov" (mir-reg-i64! ctx wv) val-opnd)))
          ((and (pair? loc) (equal? (car loc) "STK"))
           (mir-reg-i64! ctx "v_fp")
           (mir-emit-op! ctx "mov" (mir-mem-i64 "v_fp" (* (- (cadr loc)) ws)) val-opnd))
          ((and (pair? loc) (eq? (car loc) 'c-id-glo2))
           (let ((ga (mir-glo-addr-reg ctx (cdr loc))))
             (mir-emit-op! ctx "mov"
                           (mir-mem-i64 ga (mir-abi-glo-val layout))
                           val-opnd))))))

(define (mir-emit-nargs-arg! ctx na)
  (let ((layout (mir-ctx-layout ctx)))
    (if (and (pair? na) (equal? (car na) "SET_NARGS"))
        (mir-emit-op! ctx "mov"
                      (mir-mem-i64 "___ps" (mir-abi-ps-na layout))
                      (number->string (cadr na))))))

(define (mir-emit-jump-pc! ctx pc-opnd)
  (mir-reg-i64! ctx "v_pc")
  (mir-emit-op! ctx "mov" "v_pc" pc-opnd)
  (mir-emit-op! ctx "jmp" (mir-ctx-l-exit ctx)))

;; Route dynamic jumps (JUMPRET / JUMPGEN* / JUMPGLO*) through the cluster's
;; local dispatch hub when the cluster owns local targets, bypassing the C
;; trampoline on in-cluster calls and returns while keeping GVM registers hot.
(define (mir-emit-cluster-jump-pc! ctx pc-opnd)
  (if (mir-ctx-cluster-can-cdisp? ctx)
      (begin
        (mir-ctx-need-lp?-set! ctx #t)
        (mir-reg-i64! ctx "v_pc")
        (mir-reg-i64! ctx "v_idx")
        (mir-emit-op! ctx "mov" "v_pc" pc-opnd)
        (mir-emit-op! ctx "jmp" (mir-ctx-l-cdisp ctx)))
      (mir-emit-jump-pc! ctx pc-opnd)))

;; Compute memory operand for base + (INT(ri) << elem-shift) + off using
;; MIR's native scaled-index addressing when permissible, eliminating extra
;; shift/add instructions and temporary registers.
(define (mir-emit-fx-elem-mem ctx ty rb ri elem-shift off)
  (let* ((layout (mir-ctx-layout ctx))
         (tb-fx (mir-abi-tb-fixnum layout))
         (diff (- elem-shift tb-fx)))
    (cond ((and (>= diff 0) (<= diff 3))
           (mir-mem-idx-typed ty rb ri (expt 2 diff) off))
          ((> diff 3)
           (let ((ts (mir-fresh-t! ctx)))
             (mir-emit-op! ctx "lsh" ts ri (number->string diff))
             (mir-mem-idx-typed ty rb ts 1 off)))
          (else
           (let ((ts (mir-fresh-t! ctx)))
             (mir-emit-op! ctx "rsh" ts ri (number->string (- diff)))
             (mir-mem-idx-typed ty rb ts 1 off))))))

;; Fold constant fixnum indices straight into the memory displacement;
;; otherwise emit scaled-index addressing via mir-emit-fx-elem-mem.
(define (mir-emit-fx-elem-mem-expr ctx ty rb idx-expr elem-shift off)
  (let ((k (targ-mir-const-fixnum-int idx-expr)))
    (if k
        (mir-mem-typed ty rb (+ off (* k (expt 2 elem-shift))))
        (mir-emit-fx-elem-mem ctx ty rb (mir-eval-expr-reg ctx idx-expr) elem-shift off))))

;; Compute pointer tp = rb + (INT(ri) << elem-shift) using the minimal
;; shift count permitted by fixnum tag width tb-fx.
(define (mir-emit-fx-elem-ptr! ctx rb ri elem-shift)
  (let* ((layout (mir-ctx-layout ctx))
         (tb-fx (mir-abi-tb-fixnum layout))
         (tp (mir-fresh-t! ctx)))
    (cond ((= elem-shift tb-fx)
           (mir-emit-op! ctx "add" tp rb ri))
          ((> elem-shift tb-fx)
           (let ((ts (mir-fresh-t! ctx)))
             (mir-emit-op! ctx "lsh" ts ri (number->string (- elem-shift tb-fx)))
             (mir-emit-op! ctx "add" tp rb ts)))
          (else
           (let ((ts (mir-fresh-t! ctx)))
             (mir-emit-op! ctx "rsh" ts ri (number->string (- tb-fx elem-shift)))
             (mir-emit-op! ctx "add" tp rb ts))))
    tp))

;; Unbox an integer/char value for homogeneous vector/string stores.
(define (mir-emit-unbox-int! ctx rval vkind fix-only?)
  (let* ((layout (mir-ctx-layout ctx))
         (ws (mir-abi-ws layout))
         (tb (mir-abi-tb layout))
         (tb-fx (mir-abi-tb-fixnum layout))
         (fmask (mir-abi-fmask layout))
         (ref-body (mir-abi-ref-to-body layout))
         (dst (mir-fresh-t! ctx)))
    (cond ((eq? vkind 'char)
           (mir-emit-op! ctx "rsh" dst rval (number->string tb))
           dst)
          ((or fix-only? (eq? vkind 'fix))
           (mir-emit-op! ctx "rsh" dst rval (number->string tb-fx))
           dst)
          (else
           (let ((tt (mir-fresh-t! ctx))
                 (l-big (mir-fresh-lbl! ctx))
                 (l-done (mir-fresh-lbl! ctx)))
             (mir-emit-op! ctx "and" tt rval (number->string fmask))
             (mir-emit-op! ctx "bne" l-big tt (number->string (mir-abi-t-fixnum layout)))
             (mir-emit-op! ctx "rsh" dst rval (number->string tb-fx))
             (mir-emit-op! ctx "jmp" l-done)
             (mir-emit-lbl-def! ctx l-big)
             (mir-emit-op! ctx "mov"
                           dst
                           (mir-mem-i64 rval (- (* ref-body ws)
                                                (mir-abi-t-subtyped layout))))
             (mir-emit-lbl-def! ctx l-done)
             dst)))))

;; Endianness-aware fixnum index flip for 32-bit mdigits and 8-bit fdigits
;; inside 64-bit adigit bignums.
(define (mir-emit-big-flip-idx! ctx ri flip-const)
  (let ((layout (mir-ctx-layout ctx)))
    (if (= (mir-abi-big-endian layout) 0)
        ri
        (let ((tf (mir-fresh-t! ctx)))
          (mir-emit-op! ctx "xor"
                        tf
                        ri
                        (targ-mir-fixnum-literal flip-const
                                                 (mir-abi-tb-fixnum layout)))
          tf))))
