(define (targ-unique-name proc)

  (define (version n)
    (string-append "_V" (number->string n) "_"))

  (let* ((name (proc-obj-name proc))
         (state (table-ref targ-unique-name-table name #f)))
    (if state
        (or (table-ref (vector-ref state 3) proc #f)
            (let* ((count (vector-ref state 0))
                   (count+1 (+ count 1))
                   (unique-name (cons (version count+1) name)))
              (vector-set! state 0 count+1)
              (if (= count+1 2)
                  (targ-cell-set! (vector-ref state 1) (version 1)))
              (vector-set! state 2 unique-name)
              (table-set! (vector-ref state 3) proc unique-name)
              unique-name))
        (let* ((conflicts (make-table 'test: eq?))
               (cell (targ-make-cell "")) ;; for now use empty version
               (unique-name (cons cell name))
               (state (vector 1 cell unique-name conflicts)))
           (table-set! targ-unique-name-table name state)
           (table-set! conflicts proc unique-name)
           unique-name))))

(define (targ-last-unique-name proc)
  (let* ((name (proc-obj-name proc))
         (state (table-ref targ-unique-name-table name #f)))
    (vector-ref state 2)))

(define (targ-get-ofd-count objs)
  (let ((n 0))
    (for-each
     (lambda (obj)
       (let* ((p (cdr obj))
              (info (car p)))
         (for-each
          (lambda (lbl)
            (let ((class (vector-ref lbl 2))
                  (info (vector-ref lbl 3)))
              (if (eq? class 'return)
                (let ((kind (vector-ref info 0))
                      (fs (vector-ref info 1)))
                  (if (targ-out-of-line-frame? kind fs)
                    (set! n (+ n 1)))))))
          (vector-ref info 1))))
     objs)
    n))

(define (targ-cell-val x)
  (if (and (pair? x) (eq? (car x) 'cell))
      (cdr x)
      x))

(define (targ-fixed-glbl-item? x)
  (and (pair? x)
       (eq? (car x) 'append)
       (pair? (cdr x))
       (let ((inner (cadr x)))
         (and (pair? inner)
              (equal? (car inner) "DEF_GLBL")
              (pair? (cdr inner))
              (let ((g (cadr inner)))
                (and (pair? g)
                     (eq? (car g) 'glbl)
                     (pair? (cdr g))
                     (equal? (targ-cell-val (cadr g)) "")))))))

(define (targ-unconditional-terminator? x)
  (and (pair? x)
       (let ((head (car x)))
         (cond ((eq? head 'seq)
                (let loop ((lst (cdr x)) (last #f))
                  (if (pair? lst)
                      (loop (cdr lst) (or (car lst) last))
                      (and last (targ-unconditional-terminator? last)))))
               ((string? head)
                (or (string=? head "GOTO")
                    (and (>= (string-length head) 4)
                         (string=? (substring head 0 4) "JUMP"))))
               (else
                #f)))))

(define (targ-item-has-jump? x)
  (and (pair? x)
       (let ((head (car x)))
         (cond ((eq? head 'seq)
                (let loop ((lst (cdr x)))
                  (and (pair? lst)
                       (or (targ-item-has-jump? (car lst))
                           (loop (cdr lst))))))
               ((string? head)
                (or (and (>= (string-length head) 4)
                         (string=? (substring head 0 4) "JUMP"))
                    (string=? head "WRONG_NARGS")
                    (string=? head "CFUN_OOL")))
               ((eq? head 'append)
                #t)
               (else
                #f)))))

(define (targ-extract-goto-targets x acc)
  (if (not (pair? x))
      acc
      (let ((head (car x)))
        (cond ((eq? head 'seq)
               (let loop ((lst (cdr x)) (a acc))
                 (if (pair? lst)
                     (loop (cdr lst) (targ-extract-goto-targets (car lst) a))
                     a)))
              ((string? head)
               (cond ((string=? head "GOTO")
                      (let ((n (targ-cell-val (cadr (cadr x)))))
                        (if (and (integer? n) (not (memv n acc)))
                            (cons n acc)
                            acc)))
                     ((or (string=? head "IF_GOTO")
                          (string=? head "SWITCH_CASE_GOTO")
                          (string=? head "SWITCH_FIXNUM_CASE_GOTO")
                          (string=? head "SWITCH_CHAR_CASE_GOTO")
                          (string=? head "SWITCH_SYMKEY_CASE_GOTO"))
                      (let ((n (targ-cell-val (cadr (caddr x)))))
                        (if (and (integer? n) (not (memv n acc)))
                            (cons n acc)
                            acc)))
                     (else
                      acc)))
              (else
               acc)))))

(define (targ-extract-lbl-refs x acc)
  (if (not (pair? x))
      acc
      (let ((head (car x)))
        (cond ((or (eq? head 'line) (eq? head 'append))
               acc)
              ((and (string? head)
                    (string=? head "LBL")
                    (pair? (cdr x))
                    (null? (cddr x)))
               (let ((n (targ-cell-val (cadr x))))
                 (if (and (integer? n) (not (memv n acc)))
                     (cons n acc)
                     acc)))
              (else
               (targ-extract-lbl-refs (cdr x)
                                      (targ-extract-lbl-refs head acc)))))))

;; Partition a split-entry procedure's code stream into direct switch-free hot
;; continuation functions plus at most one shared cold recovery function.
;;
;; Primary entries, nested subprocedures, and non-bypassed call return
;; continuations become direct preserve_none functions; internal poll/GC
;; resume labels (return-internal) fall straight through in-line inside hot
;; functions (preserving reducible single-entry loops and unboxed flonum
;; forwarding) while external recovery and bypassed inline-primitive fallback
;; returns route through ___C_COLD(host).
;;
;; Returns #f when procedure is not split-entry, or:
;;   #(blocks segs promoted-fns num->blk reach has-cold? hot-val-vec cold-reach)
(define (targ-proc-segments obj)
  (let* ((proc (car obj))
         (p (cdr obj))
         (info (car p))
         (val-lbls (vector-ref info 1)))
    (if (not (targ-split-entries? val-lbls))
        #f
        (let ((cached (and (> (vector-length info) 8)
                           (vector-ref info 8))))
          (or cached
              (let* ((unique-name (targ-unique-name proc))
                     (host (targ-c-id-host unique-name))
                     (arity (targ-fixed-arity proc))
                     (code (vector-ref info 0))
                     (code-len (vector-ref info 6))
                     (blocks-rev '())
                     (cur-kind #f)
                     (cur-num #f)
                     (cur-glbl #f)
                     (cur-fn #f)
                     (cur-mand? #f)
                     (cur-items-rev '())
                     (pending-rev '())
                     (max-num 0))

                (define (flush-block!)
                  (if cur-kind
                      (let* ((items (reverse cur-items-rev))
                             (last-item
                              (let loop ((lst cur-items-rev))
                                (if (pair? lst)
                                    (let ((it (car lst)))
                                      (if (and (pair? it) (eq? (car it) 'line))
                                          (loop (cdr lst))
                                          it))
                                    #f)))
                             (fallthrough?
                              (and (not (eq? cur-kind 'fixed-check))
                                   (or (not last-item)
                                       (not (targ-unconditional-terminator? last-item))))))
                        (set! blocks-rev
                              (cons (vector cur-kind
                                            cur-num
                                            cur-glbl
                                            cur-fn
                                            cur-mand?
                                            items
                                            fallthrough?)
                                    blocks-rev))
                        (set! cur-items-rev '()))))

                (define (open-block! kind num glbl fn mand?)
                  (flush-block!)
                  (if (and (integer? num) (> num max-num))
                      (set! max-num num))
                  (set! cur-kind kind)
                  (set! cur-num num)
                  (set! cur-glbl glbl)
                  (set! cur-fn fn)
                  (set! cur-mand? mand?)
                  (set! cur-items-rev pending-rev)
                  (set! pending-rev '()))

                (let scan ((i 0))
                  (if (< i code-len)
                      (let ((x (stretchable-vector-ref code i)))
                        (if x
                            (cond ((and (pair? x) (eq? (car x) 'label))
                                   (let ((lbl (cdr x)))
                                     (cond ((targ-lbl-val? lbl)
                                            (let* ((n (targ-cell-val (targ-lbl-num lbl)))
                                                   (g (targ-make-glbl n unique-name))
                                                   (lclass (vector-ref lbl 2))
                                                   (linfo (vector-ref lbl 3)))
                                              (cond ((= n 0)
                                                     (open-block! (if arity 'fixed-check 'entry-0)
                                                                  0 g host #t))
                                                    ((eq? lclass 'proc)
                                                     (open-block! 'subproc n g g #t))
                                                    ((and (eq? lclass 'return)
                                                          (eq? (vector-ref linfo 0) 'internal))
                                                     (open-block! 'ret-internal n g g #f))
                                                    (else
                                                     (open-block! 'ret-normal n g g #f)))))
                                           ((targ-lbl-goto? lbl)
                                            (let* ((n (targ-cell-val (targ-lbl-num lbl)))
                                                   (g (targ-make-glbl n unique-name)))
                                              (open-block! 'goto-lbl n g g #f))))))
                                  ((and arity (targ-fixed-glbl-item? x))
                                   (open-block! 'fixed-body
                                                #f
                                                (targ-make-glbl "" unique-name)
                                                (list "C_FIXED" host)
                                                #t))
                                  ((and (pair? x)
                                        (eq? (car x) 'line)
                                        (or (not cur-kind)
                                            (and (< (+ i 1) code-len)
                                                 (let ((nx (stretchable-vector-ref code (+ i 1))))
                                                   (and (pair? nx)
                                                        (eq? (car nx) 'label)
                                                        (let ((nl (cdr nx)))
                                                          (or (targ-lbl-val? nl)
                                                              (targ-lbl-goto? nl))))))))
                                   (set! pending-rev (cons x pending-rev)))
                                  (else
                                   (set! cur-items-rev (cons x cur-items-rev)))))
                        (scan (+ i 1)))))
                (flush-block!)

                (let* ((blocks (list->vector (reverse blocks-rev)))
                       (nb (vector-length blocks))
                       (num->blk (make-vector (+ max-num 1) #f))
                       (succs (make-vector nb '()))
                       (preds (make-vector nb '()))
                       (is-head (make-vector nb #f)))

                  (define (compute-hot-reach)
                    (let ((hr (make-vector nb #f)))
                      (let rloop ((r 0))
                        (if (< r nb)
                            (begin
                              (if (vector-ref is-head r)
                                  (begin
                                    (vector-set! hr r #t)
                                    (let dfs ((st (vector-ref succs r)))
                                      (if (pair? st)
                                          (let ((v (car st))
                                                (rest (cdr st)))
                                            (if (or (vector-ref is-head v)
                                                    (vector-ref hr v))
                                                (dfs rest)
                                                (begin
                                                  (vector-set! hr v #t)
                                                  (dfs (append (vector-ref succs v) rest)))))))))
                              (rloop (+ r 1)))))
                      hr))

                  (let idx-loop ((bi 0))
                    (if (< bi nb)
                        (let* ((b (vector-ref blocks bi))
                               (num (vector-ref b 1)))
                          (if (integer? num)
                              (vector-set! num->blk num bi))
                          (vector-set! is-head bi (vector-ref b 4))
                          (idx-loop (+ bi 1)))))

                  (let edge-loop ((bi 0))
                    (if (< bi nb)
                        (let* ((b (vector-ref blocks bi))
                               (items (vector-ref b 5))
                               (fall? (vector-ref b 6))
                               (tgt-nums
                                (let iloop ((lst items) (acc '()))
                                  (if (pair? lst)
                                      (iloop (cdr lst)
                                             (targ-extract-goto-targets (car lst) acc))
                                      acc)))
                               (s-list
                                (let tloop ((ns tgt-nums)
                                            (acc (if (and fall? (< (+ bi 1) nb))
                                                     (list (+ bi 1))
                                                     '())))
                                  (if (pair? ns)
                                      (let ((ti (vector-ref num->blk (car ns))))
                                        (tloop (cdr ns)
                                               (if (and ti (not (memv ti acc)))
                                                   (cons ti acc)
                                                   acc)))
                                      acc))))
                          (vector-set! succs bi s-list)
                          (for-each
                           (lambda (ti)
                             (vector-set! preds ti (cons bi (vector-ref preds ti))))
                           s-list)
                          (edge-loop (+ bi 1)))))

                  ;; Compute intra-procedural and call-return cycle membership via
                  ;; Tarjan SCC in O(V + E). A node is in a cycle iff its SCC has
                  ;; size > 1 or it has a self-edge.
                  (let ((call-succs (make-vector nb '())))
                    (define (compute-in-cycle adj)
                      (let ((in-cyc (make-vector nb #f))
                            (idx (make-vector nb -1))
                            (low (make-vector nb 0))
                            (on-st (make-vector nb #f))
                            (st '())
                            (cur-idx 0))
                        (define (strongconnect v)
                          (vector-set! idx v cur-idx)
                          (vector-set! low v cur-idx)
                          (set! cur-idx (+ cur-idx 1))
                          (set! st (cons v st))
                          (vector-set! on-st v #t)
                          (for-each
                           (lambda (w)
                             (if (= w v)
                                 (vector-set! in-cyc v #t))
                             (cond ((= (vector-ref idx w) -1)
                                    (strongconnect w)
                                    (if (< (vector-ref low w) (vector-ref low v))
                                        (vector-set! low v (vector-ref low w))))
                                   ((vector-ref on-st w)
                                    (if (< (vector-ref idx w) (vector-ref low v))
                                        (vector-set! low v (vector-ref idx w))))))
                           (vector-ref adj v))
                          (if (= (vector-ref low v) (vector-ref idx v))
                              (let pop ((comp '()))
                                (let ((w (car st)))
                                  (set! st (cdr st))
                                  (vector-set! on-st w #f)
                                  (let ((comp2 (cons w comp)))
                                    (if (= w v)
                                        (if (pair? (cdr comp2))
                                            (for-each (lambda (u) (vector-set! in-cyc u #t))
                                                      comp2))
                                        (pop comp2)))))))
                        (let loop ((v 0))
                          (if (< v nb)
                              (begin
                                (if (= (vector-ref idx v) -1)
                                    (strongconnect v))
                                (loop (+ v 1)))))
                        in-cyc))

                    (let cedge-loop ((bi 0))
                      (if (< bi nb)
                          (let* ((b (vector-ref blocks bi))
                                 (items (vector-ref b 5))
                                 (lbl-nums
                                  (let iloop ((lst items) (acc '()))
                                    (if (pair? lst)
                                        (iloop (cdr lst)
                                               (targ-extract-lbl-refs (car lst) acc))
                                        acc)))
                                 (cs
                                  (let tloop ((ns lbl-nums) (acc (vector-ref succs bi)))
                                    (if (pair? ns)
                                        (let ((ti (vector-ref num->blk (car ns))))
                                          (tloop (cdr ns)
                                                 (if (and ti (not (memv ti acc)))
                                                     (cons ti acc)
                                                     acc)))
                                        acc))))
                            (vector-set! call-succs bi cs)
                            (cedge-loop (+ bi 1)))))

                    (let ((in-cycle (compute-in-cycle succs))
                          (in-call-cycle (compute-in-cycle call-succs)))

                      ;; Promote intra-procedural DFS back-edge targets (loop headers)
                      ;; before return classification so every hot loop remains a
                      ;; reducible single-entry function and returns targeting a loop
                      ;; header do not falsely appear to enter a hot segment interior.
                      (let ((has-non-head-vl?
                             (let check-vl ((bi 0))
                               (and (< bi nb)
                                    (let ((k (vector-ref (vector-ref blocks bi) 0)))
                                      (or (and (memq k '(ret-internal ret-normal))
                                               (not (vector-ref is-head bi)))
                                          (check-vl (+ bi 1))))))))
                        (if has-non-head-vl?
                            (let ((color (make-vector nb 0)))
                              (define (dfs-loops u)
                                (vector-set! color u 1)
                                (for-each
                                 (lambda (v)
                                   (let ((c (vector-ref color v)))
                                     (cond ((= c 1)
                                            (vector-set! is-head v #t))
                                           ((= c 0)
                                            (dfs-loops v)))))
                                 (vector-ref succs u))
                                (vector-set! color u 2))
                              (let root-loop ((bi 0))
                                (if (< bi nb)
                                    (begin
                                      (if (= (vector-ref color bi) 0)
                                          (dfs-loops bi))
                                      (root-loop (+ bi 1))))))))

                      ;; Promote non-bypassed call return continuations (ret-normal)
                      ;; to direct preserve_none functions. Keep bypassed inline-
                      ;; primitive fallback returns in ___C_COLD when they merge
                      ;; into a hot segment interior (or an intra-procedural loop
                      ;; body), while always promoting call-loop returns whose
                      ;; continuation does not split any intra-procedural cycle.
                      (let classify-ret ((bi 0))
                        (if (< bi nb)
                            (let ((b (vector-ref blocks bi)))
                              (if (and (eq? (vector-ref b 0) 'ret-normal)
                                       (not (vector-ref is-head bi)))
                                  (let ((hr (compute-hot-reach)))
                                    (define (reaches-interior? pred?)
                                      (let ((visited (make-vector nb #f)))
                                        (define (walk u)
                                          (cond ((or (vector-ref visited u)
                                                     (and (not (= u bi))
                                                          (vector-ref is-head u)))
                                                 #f)
                                                ((and (not (= u bi)) (pred? u))
                                                 #t)
                                                (else
                                                 (vector-set! visited u #t)
                                                 (let sloop ((ss (vector-ref succs u)))
                                                   (and (pair? ss)
                                                        (or (walk (car ss))
                                                            (sloop (cdr ss))))))))
                                        (walk bi)))
                                    (if (or (not (reaches-interior?
                                                  (lambda (u) (vector-ref hr u))))
                                            (and (vector-ref in-call-cycle bi)
                                                 (not (reaches-interior?
                                                       (lambda (u) (vector-ref in-cycle u))))))
                                        (vector-set! is-head bi #t))))
                              (classify-ret (+ bi 1)))))))

                  (let converge ()
                    (let ((reach (make-vector nb #f)))
                      (let seed-loop ((r 0))
                        (if (< r nb)
                            (begin
                              (if (vector-ref is-head r)
                                  (begin
                                    (vector-set! reach r r)
                                    (let dfs ((stack (vector-ref succs r)))
                                      (if (pair? stack)
                                          (let ((v (car stack))
                                                (rest (cdr stack)))
                                            (if (vector-ref is-head v)
                                                (dfs rest)
                                                (let ((cur (vector-ref reach v)))
                                                  (cond ((not cur)
                                                         (vector-set! reach v r)
                                                         (dfs (append (vector-ref succs v) rest)))
                                                        ((or (eq? cur 'multi) (= cur r))
                                                         (dfs rest))
                                                        (else
                                                         (vector-set! reach v 'multi)
                                                         (dfs (append (vector-ref succs v) rest)))))))))))
                              (seed-loop (+ r 1)))))

                      (let ((promoted? #f))
                        (let check-loop ((v 0))
                          (if (< v nb)
                              (begin
                                (if (and (not (vector-ref is-head v))
                                         (eq? (vector-ref reach v) 'multi))
                                    (let pred-loop ((ps (vector-ref preds v)))
                                      (if (pair? ps)
                                          (let ((pr (vector-ref reach (car ps))))
                                            (if (integer? pr)
                                                (begin
                                                  (vector-set! is-head v #t)
                                                  (set! promoted? #t))
                                                (pred-loop (cdr ps)))))))
                                (check-loop (+ v 1)))))

                        (if promoted?
                            (converge)
                            (let ((seg-members-rev (make-vector nb '()))
                                  (segs-rev '())
                                  (promoted-fns-rev '())
                                  (hot-val-vec (make-vector (+ max-num 1) #f))
                                  (cold-reach (make-vector nb #f)))
                              (let assign-loop ((bi 0))
                                (if (< bi nb)
                                    (let ((owner (vector-ref reach bi)))
                                      (if (and (integer? owner)
                                               (not (= bi owner)))
                                          (vector-set! seg-members-rev
                                                       owner
                                                       (cons bi (vector-ref seg-members-rev owner))))
                                      (assign-loop (+ bi 1)))))
                              (let build-loop ((r 0))
                                (if (< r nb)
                                    (begin
                                      (if (vector-ref is-head r)
                                          (let* ((b (vector-ref blocks r))
                                                 (bkind (vector-ref b 0))
                                                 (bnum (vector-ref b 1)))
                                            (if (eq? bkind 'goto-lbl)
                                                (set! promoted-fns-rev
                                                      (cons (vector-ref b 3) promoted-fns-rev))
                                                (if (integer? bnum)
                                                    (vector-set! hot-val-vec bnum #t)))
                                            (set! segs-rev
                                                  (cons (vector r (cons r (reverse (vector-ref seg-members-rev r))))
                                                        segs-rev))))
                                      (build-loop (+ r 1)))))
                              (let* ((has-cold?
                                      (let cloop ((ls (cdr val-lbls)))
                                        (and (pair? ls)
                                             (let ((n (targ-cell-val (targ-lbl-num (car ls)))))
                                               (or (not (vector-ref hot-val-vec n))
                                                   (cloop (cdr ls))))))))
                                (if has-cold?
                                    (for-each
                                     (lambda (lbl)
                                       (let* ((n (targ-cell-val (targ-lbl-num lbl)))
                                              (bi (and (integer? n) (vector-ref num->blk n))))
                                         (if (and bi (not (vector-ref hot-val-vec n)))
                                             (let cdfs ((st (list bi)))
                                               (if (pair? st)
                                                   (let ((u (car st))
                                                         (rest (cdr st)))
                                                     (if (or (vector-ref is-head u)
                                                             (vector-ref cold-reach u))
                                                         (cdfs rest)
                                                         (begin
                                                           (vector-set! cold-reach u #t)
                                                           (cdfs (append (vector-ref succs u) rest))))))))))
                                     (cdr val-lbls)))
                                (let ((res (vector blocks
                                                   (reverse segs-rev)
                                                   (reverse promoted-fns-rev)
                                                   num->blk
                                                   reach
                                                   has-cold?
                                                   hot-val-vec
                                                   cold-reach)))
                                  (if (> (vector-length info) 8)
                                      (vector-set! info 8 res))
                                  res))))))))))))))

(define (targ-dump-cod obj)
  (let* ((proc (car obj))
         (p (cdr obj))
         (name (proc-obj-name proc))
         (unique-name (targ-unique-name proc))
         (host (targ-c-id-host unique-name))
         (arity (targ-fixed-arity proc))
         (info (car p))
         (code (vector-ref info 0))
         (rd-res (vector-ref info 2))
         (wr-res (vector-ref info 3))
         (max-stk-cache-vars (vector-ref info 5))
         (seg-plan (and targ-c-entries? (targ-proc-segments obj))))

    (define (def var val)
      (targ-define-prefix (list var))
      (targ-display " ")
      (targ-code val)
      (targ-line))

    (define (dump-linear-body)
      (stretchable-vector-for-each
        (lambda (x i)
          (if x
            (cond ((and (pair? x) (eq? (car x) 'label))
                   (let ((lbl (cdr x)))
                     (cond ((targ-lbl-val? lbl)
                            (targ-code*
                              (list "DEF_SLBL"
                                    (targ-lbl-num lbl)
                                    (targ-make-glbl (targ-lbl-num lbl)
                                                    unique-name))))
                           ((targ-lbl-goto? lbl)
                            (targ-code*
                              (list "DEF_GLBL"
                                    (targ-make-glbl (targ-lbl-num lbl)
                                                    unique-name)))))))
                  ((and (pair? x)
                        (eq? (car x) 'line))
                   (set! targ-source-line-number (cadr x))
                   (set! targ-source-filename (caddr x)))
                  ((and (pair? x)
                        (or (eq? (car x) 'append)
                            (eq? (car x) 'cell)))
                   (targ-code x))
                  (else
                   (targ-display "   ")
                   (targ-code* x)))))
        code))

    (def "PH_PROC" host)
    (def "PH_LBL0" (caddr p))

    (if seg-plan
        (let ((blocks (vector-ref seg-plan 0))
              (segs (vector-ref seg-plan 1))
              (num->blk (vector-ref seg-plan 3))
              (reach (vector-ref seg-plan 4))
              (has-cold? (vector-ref seg-plan 5))
              (cold-reach (vector-ref seg-plan 7)))

          (define (rewrite-item cur-seg x)
            (if (not (pair? x))
                x
                (let ((head (car x)))
                  (cond ((eq? head 'seq)
                         (cons 'seq
                               (map (lambda (sub) (rewrite-item cur-seg sub))
                                    (cdr x))))
                        ((string? head)
                         (cond ((string=? head "GOTO")
                                (let* ((glbl (cadr x))
                                       (ti (vector-ref num->blk (targ-cell-val (cadr glbl))))
                                       (dst-seg (and ti (vector-ref reach ti)))
                                       (dst-head? (and ti (eqv? dst-seg ti))))
                                  (if (if cur-seg
                                          (or (not dst-seg) (= dst-seg cur-seg))
                                          (not dst-head?))
                                      x
                                      (begin
                                        (if (not dst-head?)
                                            (compiler-internal-error
                                             "targ-dump-cod, cross-segment GOTO to non-header" ti))
                                        (list "GOTO_SEG"
                                              glbl
                                              (vector-ref (vector-ref blocks ti) 3))))))
                               ((or (string=? head "IF_GOTO")
                                    (string=? head "SWITCH_CASE_GOTO")
                                    (string=? head "SWITCH_FIXNUM_CASE_GOTO")
                                    (string=? head "SWITCH_CHAR_CASE_GOTO")
                                    (string=? head "SWITCH_SYMKEY_CASE_GOTO"))
                                (let* ((arg1 (cadr x))
                                       (glbl (caddr x))
                                       (ti (vector-ref num->blk (targ-cell-val (cadr glbl))))
                                       (dst-seg (and ti (vector-ref reach ti)))
                                       (dst-head? (and ti (eqv? dst-seg ti))))
                                  (if (if cur-seg
                                          (or (not dst-seg) (= dst-seg cur-seg))
                                          (not dst-head?))
                                      x
                                      (begin
                                        (if (not dst-head?)
                                            (compiler-internal-error
                                             "targ-dump-cod, cross-segment branch to non-header" ti))
                                        (list (string-append head "_SEG")
                                              arg1
                                              glbl
                                              (vector-ref (vector-ref blocks ti) 3))))))
                               (else
                                x)))
                        (else
                         x)))))

          (define (digits-suffix? s start)
            (let ((n (string-length s)))
              (and (< start n)
                   (let dloop ((i start))
                     (or (= i n)
                         (and (char>=? (string-ref s i) #\0)
                              (char<=? (string-ref s i) #\9)
                              (dloop (+ i 1))))))))

          (define (collect-item-locals x f64-tbl w-tbl f64-rev w-rev)
            (if (not (pair? x))
                (cons f64-rev w-rev)
                (let ((h (car x)))
                  (cond ((and (string? h) (null? (cdr x)))
                         (cond ((and (>= (string-length h) 5)
                                     (string=? (substring h 0 4) "F64V")
                                     (digits-suffix? h 4))
                                (if (table-ref f64-tbl h #f)
                                    (cons f64-rev w-rev)
                                    (begin
                                      (table-set! f64-tbl h #t)
                                      (cons (cons x f64-rev) w-rev))))
                               ((and (>= (string-length h) 2)
                                     (char=? (string-ref h 0) #\w)
                                     (digits-suffix? h 1))
                                (if (table-ref w-tbl h #f)
                                    (cons f64-rev w-rev)
                                    (begin
                                      (table-set! w-tbl h #t)
                                      (cons f64-rev (cons x w-rev)))))
                               (else
                                (cons f64-rev w-rev))))
                        ((and (pair? x) (eq? h 'line))
                         (cons f64-rev w-rev))
                        (else
                         (let* ((r1 (collect-item-locals h f64-tbl w-tbl f64-rev w-rev)))
                           (collect-item-locals (cdr x) f64-tbl w-tbl (car r1) (cdr r1))))))))

          (define (emit-seg-locals! block-indices)
            (let ((f64-tbl (make-table 'test: equal?))
                  (w-tbl (make-table 'test: equal?)))
              (let bloop ((bis block-indices) (f64-rev '()) (w-rev '()))
                (if (pair? bis)
                    (let iloop ((items (vector-ref (vector-ref blocks (car bis)) 5))
                                (fr f64-rev)
                                (wr w-rev))
                      (if (pair? items)
                          (let ((r (collect-item-locals (car items) f64-tbl w-tbl fr wr)))
                            (iloop (cdr items) (car r) (cdr r)))
                          (bloop (cdr bis) fr wr)))
                    (if (or (pair? f64-rev) (pair? w-rev))
                        (begin
                          (targ-display "   ")
                          (targ-display-prefixed "SEG_LOCAL")
                          (targ-display "(")
                          (let ((first? #t))
                            (for-each
                             (lambda (fvar)
                               (if (not first?) (targ-display " "))
                               (set! first? #f)
                               (targ-code (list "D_F64" fvar)))
                             (reverse f64-rev))
                            (for-each
                             (lambda (wvar)
                               (if (not first?) (targ-display " "))
                               (set! first? #f)
                               (targ-code (list "D_W" wvar)))
                             (reverse w-rev)))
                          (targ-display ")")
                          (targ-line)))))))

          (targ-emit-proc-resources rd-res wr-res max-stk-cache-vars #f #t)

          (if has-cold?
              (begin
                (targ-display "#ifndef ")
                (targ-display c-id-prefix)
                (targ-display-no-line-info "SINGLE_HOST")
                (targ-line)))

          (let seg-loop ((slst segs))
            (if (pair? slst)
                (let* ((seg (car slst))
                       (head-bi (vector-ref seg 0))
                       (members (vector-ref seg 1))
                       (head-b (vector-ref blocks head-bi))
                       (head-kind (vector-ref head-b 0))
                       (head-num (vector-ref head-b 1))
                       (head-fn (vector-ref head-b 3))
                       (nb-blocks (vector-length blocks)))
                  (case head-kind
                    ((fixed-check)
                     (targ-code* (list "BEGIN_C_FIXED_CHECK" host))
                     (emit-seg-locals! members)
                     (targ-code* (list "C_FIXED_CHECK_GUARD"
                                       host
                                       arity
                                       (targ-make-glbl "" unique-name))))
                    ((fixed-body)
                     (targ-code* (list "DEF_C_FIXED_BODY" host))
                     (emit-seg-locals! members))
                    ((entry-0 subproc ret-normal ret-internal)
                     (targ-code* (list "DEF_C_ENTRY" head-fn head-num))
                     (emit-seg-locals! members))
                    ((goto-lbl)
                     (targ-code* (list "DEF_C_SEG" head-fn))
                     (emit-seg-locals! members))
                    (else
                     (compiler-internal-error
                      "targ-dump-cod, unknown segment kind" head-kind)))

                  (let blk-loop ((mlst members))
                    (if (pair? mlst)
                        (let* ((bi (car mlst))
                               (next-emitted-bi (and (pair? (cdr mlst)) (cadr mlst)))
                               (b (vector-ref blocks bi))
                               (b-glbl (vector-ref b 2))
                               (b-items (vector-ref b 5))
                               (b-fall? (vector-ref b 6)))
                          (targ-code* (list "DEF_GLBL" b-glbl))
                          (for-each
                           (lambda (x)
                             (cond ((and (pair? x) (eq? (car x) 'line))
                                    (set! targ-source-line-number (cadr x))
                                    (set! targ-source-filename (caddr x)))
                                   ((and (pair? x)
                                         (or (eq? (car x) 'append)
                                             (eq? (car x) 'cell)))
                                    (targ-code x))
                                   (else
                                    (targ-display "   ")
                                    (targ-code* (rewrite-item head-bi x)))))
                           b-items)
                          (if (and b-fall?
                                   (< (+ bi 1) nb-blocks)
                                   (not (eq? head-kind 'fixed-check)))
                              (let* ((fall-bi (+ bi 1))
                                     (fall-b (vector-ref blocks fall-bi))
                                     (fall-seg (vector-ref reach fall-bi)))
                                (cond ((= fall-seg head-bi)
                                       (if (not (eqv? next-emitted-bi fall-bi))
                                           (begin
                                             (targ-display "   ")
                                             (targ-code* (list "GOTO" (vector-ref fall-b 2))))))
                                      (else
                                       (targ-display "   ")
                                       (targ-code* (list "GOTO_SEG"
                                                         (vector-ref fall-b 2)
                                                         (vector-ref fall-b 3)))))))
                          (blk-loop (cdr mlst)))))

                  (targ-track-source targ-line-number targ-filename)
                  (if (eq? head-kind 'fixed-check)
                      (targ-code* (list "END_C_FIXED_CHECK" host))
                      (targ-code* '("END_C_ENTRY")))
                  (targ-track-source #f #f)
                  (seg-loop (cdr slst)))))

          (if has-cold?
              (let ((nb-blocks (vector-length blocks)))
                (targ-display "#endif /* !")
                (targ-display-no-line-info c-id-prefix)
                (targ-display-no-line-info "SINGLE_HOST */")
                (targ-line)
                (if arity
                    (targ-code* (list "BEGIN_C_COLD_FIXED"
                                      host
                                      (targ-make-glbl "" unique-name)))
                    (targ-code* (list "BEGIN_C_COLD" host)))
                (emit-seg-locals!
                 (let clst ((bi 0) (acc '()))
                   (if (< bi nb-blocks)
                       (clst (+ bi 1)
                             (if (vector-ref cold-reach bi)
                                 (cons bi acc)
                                 acc))
                       (reverse acc))))
                (targ-code* '("BEGIN_C_COLD_SW"))
                (let cold-loop ((bi 0) (in-sh-guard? #f))
                  (if (< bi nb-blocks)
                      (let* ((b (vector-ref blocks bi))
                             (b-kind (vector-ref b 0))
                             (b-num (vector-ref b 1))
                             (b-glbl (vector-ref b 2))
                             (b-items (vector-ref b 5))
                             (b-fall? (vector-ref b 6))
                             (need-cold? (vector-ref cold-reach bi))
                             (now-guard? (not need-cold?)))
                        (if (and now-guard? (not in-sh-guard?))
                            (begin
                              (targ-display "#ifdef ")
                              (targ-display c-id-prefix)
                              (targ-display-no-line-info "SINGLE_HOST")
                              (targ-line)))
                        (if (and (not now-guard?) in-sh-guard?)
                            (begin
                              (targ-display "#endif /* ")
                              (targ-display-no-line-info c-id-prefix)
                              (targ-display-no-line-info "SINGLE_HOST */")
                              (targ-line)))
                        (if (memq b-kind '(fixed-check entry-0 subproc ret-normal ret-internal))
                            (targ-code* (list "DEF_SLBL" b-num b-glbl))
                            (targ-code* (list "DEF_GLBL" b-glbl)))
                        (for-each
                         (lambda (x)
                           (cond ((and (pair? x) (eq? (car x) 'line))
                                  (set! targ-source-line-number (cadr x))
                                  (set! targ-source-filename (caddr x)))
                                 ((and (pair? x)
                                       (or (eq? (car x) 'append)
                                           (eq? (car x) 'cell)))
                                  (targ-code x))
                                 (else
                                  (targ-display "   ")
                                  (targ-code* (rewrite-item #f x)))))
                         b-items)
                        (if (and need-cold?
                                 b-fall?
                                 (< (+ bi 1) nb-blocks)
                                 (eqv? (vector-ref reach (+ bi 1)) (+ bi 1)))
                            (let ((fall-b (vector-ref blocks (+ bi 1))))
                              (targ-display "   ")
                              (targ-code* (list "GOTO_SEG"
                                                (vector-ref fall-b 2)
                                                (vector-ref fall-b 3)))))
                        (cold-loop (+ bi 1) now-guard?))
                      (if in-sh-guard?
                          (begin
                            (targ-display "#endif /* ")
                            (targ-display-no-line-info c-id-prefix)
                            (targ-display-no-line-info "SINGLE_HOST */")
                            (targ-line)))))
                (targ-track-source targ-line-number targ-filename)
                (targ-code* '("END_C_COLD"))
                (targ-track-source #f #f)))

          (targ-line))

        (begin
          (targ-begin-cod rd-res wr-res
                          max-stk-cache-vars
                          "BEGIN_P_COD" #f
                          "BEGIN_P_HLBL" "DEF_P_HLBL_INTRO" "DEF_P_HLBL" "END_P_HLBL"
                          (list obj))

          (if arity
              (targ-code* (list "FIXED_ENTRY" (targ-make-glbl "" unique-name))))

          (targ-code* '("BEGIN_P_SW"))

          (dump-linear-body)

          (targ-track-source targ-line-number targ-filename)

          (targ-code* '("END_P_SW"))

          (targ-track-source #f #f)

          (targ-end-cod "END_P_COD")

          ;; Grouped entry above the split limit uses the PC to enter a single
          ;; shared body (called once, no duplication).
          (if targ-c-entries?
              (begin
                (targ-code* (list "DEF_C_GROUP" host))
                (if arity (targ-code* (list "DEF_C_GROUP_FIXED" host)))))

          (targ-line)))))

(define (targ-emit-proc-resources rd-res wr-res max-stk-cache-vars mod? . maybe-regs-only?)
  (let* ((regs-only? (and (pair? maybe-regs-only?) (car maybe-regs-only?)))
         (reg-limit (+ targ-nb-non-reg-res (targ-nb-gvm-regs)))
         (full-nb-res
          (max (stretchable-vector-length rd-res)
               (stretchable-vector-length wr-res)))
         (nb-res (if regs-only?
                     (min full-nb-res reg-limit)
                     full-nb-res)))

    (define (resource-set op1 op2 element?)
      (targ-define-prefix (cons op1 "ALL"))
      (set! targ-in-macro-definition? #t)
      (let loop ((i 0))
        (if (< i nb-res)
          (if (element? i)
            (begin
              (targ-code (targ-res-op i op2))
              (loop (+ i 1)))
            (loop (+ i 1)))))
      (if (and (not regs-only?)
               (or (eq? op2 'd-) (eq? op2 'v-)))
        (let loop-w ((k 0))
          (if (< k max-stk-cache-vars)
            (begin
              (targ-code (list 'append " " (list "D_W" (targ-stk-cache-var k))))
              (loop-w (+ k 1))))))
      (set! targ-in-macro-definition? #f)
      (targ-line))

    (define (resource-defs drw?)
      (resource-set
       (if drw? (if mod? 'md- 'pd-) (if mod? 'mv- 'pv-))
       (if drw? 'd- 'v-)
       (lambda (i) (or (stretchable-vector-ref rd-res i)
                       (stretchable-vector-ref wr-res i))))
      (resource-set
       (if drw? (if mod? 'mr- 'pr-) (if mod? 'mf- 'pf-))
       (if drw? 'r- 'f-)
       (lambda (i) (stretchable-vector-ref rd-res i)))
      (resource-set
       (if drw? (if mod? 'mw- 'pw-) (if mod? 'ms- 'ps-))
       (if drw? 'w- 's-)
       (lambda (i) (stretchable-vector-ref wr-res i))))

    (resource-defs #t)
    (resource-defs #f)))

(define (targ-begin-cod rd-res wr-res max-stk-cache-vars beg mod?
                        beg-hlbl def-hlbl-intro def-hlbl end-hlbl objs)
  (targ-emit-proc-resources rd-res wr-res max-stk-cache-vars mod?)
  (targ-code* (list beg))

  (targ-code* (list beg-hlbl))

  (for-each
   (lambda (obj)
     (let* ((proc (car obj))
            (p (cdr obj))
            (name (proc-obj-name proc))
            (unique-name (targ-unique-name proc))
            (info (car p))
            (val-lbls (vector-ref info 1)))
       ;; The INTRO label doubles as the fixed-arity entry.
       (if (targ-fixed-arity proc)
           (targ-code* (list def-hlbl (targ-make-glbl "" unique-name)))
             (targ-code* (list def-hlbl-intro)))
         (for-each
          (lambda (lbl)
            (targ-code* (list def-hlbl
                              (targ-make-glbl (targ-lbl-num lbl)
                                              unique-name))))
          val-lbls)))
     objs)

  (targ-code* (list end-hlbl)))

(define (targ-end-cod end)
  (targ-code* (list end)))

(define (targ-dump-mod objs c-inits sym-list key-list)

  (define (def-mod-prm-glo kind)
    (for-each
     (lambda (obj)
       (let* ((proc (car obj))
              (p (cdr obj))
              (name (proc-obj-name proc)))
         (targ-code* (list kind
                           (targ-use-glo (string->symbol name) #f)
                           (targ-c-id-glo name)
                           (caddr p)))))
     objs))

  (if (or (pair? *zero-gc-verified-exports*)
          (pair? *zero-gc-required-externs*))
      (begin
        (targ-display "#ifdef __cplusplus")
        (targ-line)
        (targ-display "extern \"C\" {")
        (targ-line)
        (targ-display "#endif")
        (targ-line)
        (for-each
         (lambda (ename)
           (targ-display "const int ___ZGC_VERIFIED_")
           (targ-display (scheme-id->c-id ename))
           (targ-display " = 1;")
           (targ-line))
         (reverse *zero-gc-verified-exports*))
        (for-each
         (lambda (xname)
           (if (not (zero-gc-str-member? xname *zero-gc-verified-exports*))
               (begin
                 (targ-display "extern const int ___ZGC_VERIFIED_")
                 (targ-display (scheme-id->c-id xname))
                 (targ-display ";")
                 (targ-line))))
         (reverse *zero-gc-required-externs*))
        (targ-display "#ifdef __cplusplus")
        (targ-line)
        (targ-display "}")
        (targ-line)
        (targ-display "#endif")
        (targ-line)
        (targ-line)))

  (targ-code* '("BEGIN_MOD_PRM"))

  (def-mod-prm-glo "DEF_MOD_PRM")

  (targ-code* '("END_MOD_PRM"))

  (targ-line)

  (targ-code* '("BEGIN_MOD_C_INIT"))

  (for-each
    (lambda (x)
      (targ-display x)
      (targ-line))
    c-inits)

  (for-each
    (lambda (xname)
      (if (not (zero-gc-str-member? xname *zero-gc-verified-exports*))
          (begin
            (targ-display "(void)*(volatile const int *)&___ZGC_VERIFIED_")
            (targ-display (scheme-id->c-id xname))
            (targ-display ";")
            (targ-line))))
    (reverse *zero-gc-required-externs*))

  (targ-dump-zero-gc-c99-inits)

  (targ-code* '("END_MOD_C_INIT"))

  (targ-line)

  (targ-code* '("BEGIN_MOD_GLO"))

  (def-mod-prm-glo "DEF_MOD_GLO")

  (targ-code* '("END_MOD_GLO"))

  (targ-line)

  (targ-code* '("BEGIN_MOD_SYM_KEY"))

  (for-each
    (lambda (s)
      (let ((name (symbol->string (car s))))
        (targ-code* (list "DEF_MOD_SYM"
                          (cdr s)
                          (targ-c-id-sym name)
                          (targ-c-string name)))))
    sym-list)

  (for-each
    (lambda (k)
      (let ((name (keyword-object->string (car k))))
        (targ-code* (list "DEF_MOD_KEY"
                          (cdr k)
                          (targ-c-id-key name)
                          (targ-c-string name)))))
    key-list)

  (targ-code* '("END_MOD_SYM_KEY")))

(define (targ-extract-primitives objs)
  (let loop ((objs objs) (prms '()))
    (if (pair? objs)
      (let ((obj (car objs)))
        (let ((proc (car obj)))
          (if (proc-obj-primitive? proc)
            (loop (cdr objs) (cons obj prms))
            (loop (cdr objs) prms))))
      (reverse prms))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define targ-linker-tag "LNK_")
(define targ-host-tag   "H_")
(define targ-gfixed-tag "GFM_")
(define targ-glo-tag    "G_")
(define targ-glo2-tag   "GLO_")
(define targ-prm2-tag   "PRM_")
(define targ-sym-tag    "S_")
(define targ-sym2-tag   "SYM_")
(define targ-key-tag    "K_")
(define targ-key2-tag   "KEY_")

(define targ-port #f)
(define targ-line-size #f)
(define targ-line-number #f)
(define targ-filename #f)
(define targ-current-line-number #f)
(define targ-current-filename #f)
(define targ-source-line-number #f)
(define targ-source-filename #f)
(define targ-in-macro-definition? #f)

(define (targ-code* x)
  (targ-code x)
  (targ-line))

(define (targ-code x)

  (define (one-head head args)
    (targ-display-prefixed head)
    (targ-code-args args))

  (define (two-heads head1 head2 args)
    (targ-display-prefixed head1)
    (targ-display head2)
    (targ-code-args args))

  (define (goto-lbl n name)
    (targ-display-prefixed "L")
    (targ-code n)
    (targ-display "_")
    (targ-display-c-id name))

  (if (pair? x)
    (let ((head (car x)) (tail (cdr x)))
      (case head
        ((c-long)      (targ-display-c-long      tail))
        ((c-long-long) (targ-display-c-long-long tail))
        ((c-unsigned-long) (targ-display-c-unsigned-long tail))
        ((c-hex-u32)   (targ-display-c-hex-u32   tail))
        ((c-hex)       (targ-display-c-hex       tail))
        ((c-char)      (targ-display-c-char      tail))
        ((c-string)    (targ-display-c-string    tail))
        ((c-id-linker) (targ-display-prefixed-c-id targ-linker-tag tail))
        ((c-id-host)   (targ-display-prefixed-c-id targ-host-tag   tail))
        ((c-id-gfixed) (targ-display-prefixed-c-id targ-gfixed-tag tail))
        ((c-id-glo)    (targ-display-prefixed-c-id targ-glo-tag    tail))
        ((c-id-glo2)   (targ-display-prefixed-c-id targ-glo2-tag   tail))
        ((c-id-prm2)   (targ-display-prefixed-c-id targ-prm2-tag   tail))
        ((c-id-sym)    (targ-display-prefixed-c-id targ-sym-tag    tail))
        ((c-id-sym2)   (targ-display-prefixed-c-id targ-sym2-tag   tail))
        ((c-id-key)    (targ-display-prefixed-c-id targ-key-tag    tail))
        ((c-id-key2)   (targ-display-prefixed-c-id targ-key2-tag   tail))
        ((sub-name)    (targ-display-prefixed "X") (targ-code tail))
        ((glbl)        (goto-lbl (car tail) (cadr tail)))
        ((d-)          (two-heads "D_"        tail '()))
        ((r-)          (two-heads "R_"        tail '()))
        ((w-)          (two-heads "W_"        tail '()))
        ((v-)          (two-heads "V_"        tail '()))
        ((f-)          (two-heads "F_"        tail '()))
        ((s-)          (two-heads "S_"        tail '()))
        ((md-)         (two-heads "MD_"       tail '()))
        ((mr-)         (two-heads "MR_"       tail '()))
        ((mw-)         (two-heads "MW_"       tail '()))
        ((mv-)         (two-heads "MV_"       tail '()))
        ((mf-)         (two-heads "MF_"       tail '()))
        ((ms-)         (two-heads "MS_"       tail '()))
        ((pd-)         (two-heads "PD_"       tail '()))
        ((pr-)         (two-heads "PR_"       tail '()))
        ((pw-)         (two-heads "PW_"       tail '()))
        ((pv-)         (two-heads "PV_"       tail '()))
        ((pf-)         (two-heads "PF_"       tail '()))
        ((ps-)         (two-heads "PS_"       tail '()))
        ((c-lbl-)      (two-heads "C_LBL_"    tail '()))
        ((c-obj-)      (two-heads "C_OBJ_"    tail '()))
        ((psr)         (two-heads "PSR"       tail '()))
        ((r)           (two-heads "R"         tail '()))
        ((set-r)       (two-heads "SET_R"     (car tail) (cdr tail)))
        ((vec)         (two-heads "VEC"       (car tail) (cdr tail)))
        ((s8vec)       (two-heads "S8VEC"     (car tail) (cdr tail)))
        ((u8vec)       (two-heads "U8VEC"     (car tail) (cdr tail)))
        ((s16vec)      (two-heads "S16VEC"    (car tail) (cdr tail)))
        ((u16vec)      (two-heads "U16VEC"    (car tail) (cdr tail)))
        ((s32vec)      (two-heads "S32VEC"    (car tail) (cdr tail)))
        ((u32vec)      (two-heads "U32VEC"    (car tail) (cdr tail)))
        ((s64vec)      (two-heads "S64VEC"    (car tail) (cdr tail)))
        ((u64vec)      (two-heads "U64VEC"    (car tail) (cdr tail)))
        ((f32vec)      (two-heads "F32VEC"    (car tail) (cdr tail)))
        ((f64vec)      (two-heads "F64VEC"    (car tail) (cdr tail)))
        ((str)         (two-heads "STR"       (car tail) (cdr tail)))
        ((nstr)        (two-heads "NSTR"      (car tail) (cdr tail)))
        ((big)         (two-heads "BIG"       (car tail) (cdr tail)))
        ((bigfix)      (two-heads "BIGFIX"    (car tail) (cdr tail)))
        ((gcmap)       (two-heads "GCMAP"     (car tail) (cdr tail)))
        ((seq)         (targ-code-seq tail))
        ((append)      (targ-code-append tail))
        ((cell)        (targ-code tail))
        ((prc)         (one-head "PRC" tail))
        (else          (one-head head tail))))
    (if x (targ-display x))))

(define (targ-code-args args)
  (targ-code-list
    args
    (lambda () (targ-display ","))
    (lambda () (targ-display "("))
    (lambda () (targ-display ")"))
    (lambda () (if (> targ-line-size 40)
                 (begin (targ-line) (set! targ-line-size 1))))))

(define (targ-code-seq args)
  (targ-code-list
    args
    (lambda () (targ-display " "))
    (lambda () 0)
    (lambda () 0)
    (lambda () 0)))

(define (targ-code-append args)
  (targ-code-list
    args
    (lambda () 0)
    (lambda () 0)
    (lambda () 0)
    (lambda () 0)))

(define (targ-code-list args sep prefix suffix line-break)
  (if (pair? args)
    (let ((arg (car args)))
      (if arg
        (begin
          (prefix)
          (line-break)
          (targ-code arg)
          (let loop ((args (cdr args)))
            (if (pair? args)
              (let ((arg (car args)))
                (if arg
                  (begin
                    (sep)
                    (line-break)
                    (targ-code arg)))
                (loop (cdr args)))))
          (suffix)
          (line-break))
        (targ-code-list (cdr args) sep prefix suffix line-break)))))

(define (targ-track-source line filename)
  (if (and line
           (not (and (= line targ-current-line-number)
                     (string=? filename targ-current-filename))))
    (set! targ-source-line-number (+ line 1))
    (set! targ-source-line-number line))
  (set! targ-source-filename filename))

(define (targ-display-no-line-info x)
  (display x targ-port)
  (if (eqv? x #\newline)
    (begin
      (set! targ-line-size 0)
      (set! targ-line-number (+ targ-line-number 1))
      (set! targ-current-line-number (+ targ-current-line-number 1)))
    (set! targ-line-size (+ targ-line-size 1))))

(define (targ-display x)
  (if (= targ-line-size 0)
    (if targ-source-filename
      (begin
        (cond ((not (string=? targ-source-filename targ-current-filename))
               (targ-display-no-line-info "#line ")
               (targ-display-no-line-info targ-source-line-number)
               (targ-display-no-line-info " ")
               (targ-display-no-line-info-c-string
                (path-strip-directory targ-source-filename))
               (targ-display-no-line-info #\newline))
              ((not (= targ-source-line-number targ-current-line-number))
               (targ-display-no-line-info "#line ")
               (targ-display-no-line-info targ-source-line-number)
               (targ-display-no-line-info #\newline)))
        (set! targ-current-line-number targ-source-line-number)
        (set! targ-current-filename targ-source-filename))))
  (targ-display-no-line-info x))

(define (targ-macro-definition name value)
  (set! targ-in-macro-definition? #t)
  (targ-display "#define ")
  (targ-code name)
  (if value
      (begin
        (targ-display " ")
        (targ-code value)))
  (set! targ-in-macro-definition? #f)
  (targ-line))

(define (targ-line)
  (if targ-in-macro-definition?
    (begin
      (targ-display " \\")
      (targ-display #\newline)
      (set! targ-line-size 1))
    (targ-display #\newline)))

(define (targ-make-cell x)
  (cons 'cell x))

(define (targ-cell-set! x y)
  (set-cdr! x y))

(define (targ-c-long n)
  (cons 'c-long n))

(define (targ-c-long-long n)
  (cons 'c-long-long n))

(define (targ-c-unsigned-long n)
  (cons 'c-unsigned-long n))

(define (targ-c-hex-u32 n)
  (cons 'c-hex-u32 n))

(define (targ-c-hex n)
  (cons 'c-hex n))

(define (targ-c-char c)
  (cons 'c-char c))

(define (targ-c-string str)
  (cons 'c-string str))

(define (targ-linker-id name)
  (targ-c-id-linker name))

(define (targ-c-id-linker name)
  (cons 'c-id-linker name))

(define (targ-c-id-host name)
  (cons 'c-id-host name))

(define (targ-c-id-gfixed mod-name proc-name)
  (cons 'c-id-gfixed
        (string-append (number->string (string-length mod-name))
                       ":"
                       mod-name
                       ":"
                       proc-name)))

(define (targ-c-id-glo name)
  (cons 'c-id-glo name))

(define (targ-c-id-glo2 name)
  (cons 'c-id-glo2 name))

(define (targ-c-id-prm2 name)
  (cons 'c-id-prm2 name))

(define (targ-c-id-sym name)
  (cons 'c-id-sym name))

(define (targ-c-id-sym2 name)
  (cons 'c-id-sym2 name))

(define (targ-c-id-key name)
  (cons 'c-id-key name))

(define (targ-c-id-key2 name)
  (cons 'c-id-key2 name))

(define (targ-sub-name n)
  (cons 'sub-name n))

(define (targ-display-prefixed str)
  (targ-display c-id-prefix) ; c-id-prefix is defined in "_parms.scm"
  (targ-display-no-line-info str))

(define (targ-display-c-long n)
  (targ-display n)
  (targ-display-no-line-info "L"))

(define (targ-display-c-long-long n)
  (targ-display n)
  (targ-display-no-line-info "LL"))

(define (targ-display-c-unsigned-long n)
  (targ-display n)
  (targ-display-no-line-info "UL"))

(define (targ-display-c-hex-u32 n)
  (targ-display-c-hex (targ-u32-to-s32 n)))

(define (targ-display-c-hex n)
  (targ-display (targ-s32->hex-string n))
  (targ-display-no-line-info "L"))

(define (targ-display-c-char c)
  (targ-display (character->unicode c))) ; can't assume type "char" is ASCII

(define (targ-display-c-string str)
  (targ-display #\")
  (targ-display-no-line-info-c-string-tail str))

(define (targ-display-no-line-info-c-string str)
  (targ-display-no-line-info #\")
  (targ-display-no-line-info-c-string-tail str))

(define (targ-display-no-line-info-c-string-tail str)
  (let loop ((i 0))
    (if (< i (string-length str))
      (let ((c (string-ref str i)))
        (cond ((char=? c (unicode->character 0))
               ; allow nul characters in strings
               (targ-display-no-line-info (unicode->character #xc0))
               (targ-display-no-line-info (unicode->character #x80)))
              ((or (char=? c #\\) (char=? c #\"))
               (targ-display-no-line-info #\\)
               (targ-display-no-line-info c))
              (else
               (targ-display-no-line-info-UTF-8 c)))
        (loop (+ i 1)))))
  (targ-display-no-line-info #\"))

(define (targ-display-no-line-info-UTF-8 c)

  (define (write-octal n)
    (targ-display-no-line-info (modulo n 8)))

  (define (write-byte byte)
    (if (and (>= byte 32) (<= byte 126))
      (targ-display-no-line-info (unicode->character byte))
      (begin
        (targ-display-no-line-info #\\)
        (write-octal (quotient byte 64))
        (write-octal (quotient byte 8))
        (write-octal byte))))

  (define (shift-right-6-bits x)
    (quotient x 64))

  (define (extract-low-6-bits x)
    (modulo x 64))

  (define (write-first-byte shift x)
    (write-byte (+ (- #xff (quotient #xff shift)) x)))

  (define (write-next-byte x)
    (write-byte (+ #x80 (extract-low-6-bits x))))

  (let ((x0 (character->unicode c)))
    (cond ((<= x0 #x7f)
           (write-byte x0))
          ((<= x0 #x7ff)
           (let* ((x1 (shift-right-6-bits x0)))
             (write-first-byte 4 x1)
             (write-next-byte x0)))
          ((<= x0 #xffff)
           (let* ((x1 (shift-right-6-bits x0))
                  (x2 (shift-right-6-bits x1)))
             (write-first-byte 8 x2)
             (write-next-byte x1)
             (write-next-byte x0)))
          ((<= x0 #x1fffff)
           (let* ((x1 (shift-right-6-bits x0))
                  (x2 (shift-right-6-bits x1))
                  (x3 (shift-right-6-bits x2)))
             (write-first-byte 16 x3)
             (write-next-byte x2)
             (write-next-byte x1)
             (write-next-byte x0)))
          ((<= x0 #x3ffffff)
           (let* ((x1 (shift-right-6-bits x0))
                  (x2 (shift-right-6-bits x1))
                  (x3 (shift-right-6-bits x2))
                  (x4 (shift-right-6-bits x3)))
             (write-first-byte 32 x4)
             (write-next-byte x3)
             (write-next-byte x2)
             (write-next-byte x1)
             (write-next-byte x0)))
          (else
           (let* ((x1 (shift-right-6-bits x0))
                  (x2 (shift-right-6-bits x1))
                  (x3 (shift-right-6-bits x2))
                  (x4 (shift-right-6-bits x3))
                  (x5 (shift-right-6-bits x4)))
             (write-first-byte 64 x5)
             (write-next-byte x4)
             (write-next-byte x3)
             (write-next-byte x2)
             (write-next-byte x1)
             (write-next-byte x0))))))

(define (targ-display-prefixed-c-id type name)
  (targ-display-prefixed type)
  (targ-display-c-id name))

(define (targ-display-c-id name)
  (if (pair? name)
      (begin
        (targ-code (car name))
        (targ-display-no-line-info (scheme-id->c-id (cdr name))))
      (targ-display-no-line-info (scheme-id->c-id name))))

;;;----------------------------------------------------------------------------
