;; Multi-shot composable & non-composable closures (sole free variable: `cell`).
;; Bi-weak (`weak-keys: #t weak-values: #t`) breaks `cell -> sub-k -> box -> fn`
;; self-referential continuation cycles while `fn` strongly holds `cell`.
(define %interp-cont-table (##make-table test: ##eq? weak-keys: #t weak-values: #t))
(define %interp-cont-mutex (##make-mutex 'srfi226-interp-cont))

(define (%register-interp-cont! fn cell)
  (##mutex-lock! %interp-cont-mutex)
  (##table-set! %interp-cont-table fn cell)
  (##mutex-unlock! %interp-cont-mutex)
  fn)

(define (%lookup-interp-cont fn)
  (##mutex-lock! %interp-cont-mutex)
  (let ((c (##table-ref %interp-cont-table fn #f)))
    (##mutex-unlock! %interp-cont-mutex)
    c))

(define (%make-composable-closure cell)
  (let ((fn (lambda (#!optional (v1 %ABSENT) (v2 %ABSENT) (v3 %ABSENT) #!rest more)
              (%invoke-composable-cell cell v1 v2 v3 more))))
    (macro-if-c-compiled fn (if (##interp-procedure? fn) (%register-interp-cont! fn cell) fn))))

(define (%make-noncomp-closure cell)
  (let ((fn (lambda (#!optional (v1 %ABSENT) (v2 %ABSENT) (v3 %ABSENT) #!rest more)
              (%invoke-noncomp-cell cell v1 v2 v3 more))))
    (macro-if-c-compiled fn (if (##interp-procedure? fn) (%register-interp-cont! fn cell) fn))))

;; Zero-closure <=4-arg capture receivers for composable / non-composable capture
(define (%capture-composable-cont! sub-k proc cell-template)
  (let ((cell (%make-one-shot-cell-9
               %CONT-MULTISHOT-COW
               'composable
               sub-k
               (%osc-prefix-fast cell-template)
               (%osc-marks-fast cell-template)
               '()
               (%osc-handlers-fast cell-template)
               #f
               (%osc-denv-delta-fast cell-template))))
    (proc (let () (declare (inlining-limit 0)) (%make-composable-closure cell)))))

(define (%capture-composable-fast! sub-k proc)
  (let ((cell (%make-one-shot-cell-5 %CONT-MULTISHOT-COW 'composable sub-k #f #f)))
    (proc (let () (declare (inlining-limit 0)) (%make-composable-closure cell)))))

(define (%capture-raw-cont! sub-k proc cell-template)
  (let ((cell (%make-one-shot-cell-9
               %CONT-MULTISHOT-COW
               'raw
               sub-k
               (%osc-prefix-fast cell-template)
               (%osc-marks-fast cell-template)
               (%osc-barriers-fast cell-template)
               (%osc-handlers-fast cell-template)
               #f
               #f)))
    (proc (let () (declare (inlining-limit 0)) (%make-one-shot-closure cell)))))

(define (%capture-noncomp-cont! sub-k proc cell-template)
  (let ((cell (%make-one-shot-cell-9
               %CONT-MULTISHOT-COW
               'noncomp
               sub-k
               (%osc-prefix-fast cell-template)
               (%osc-marks-fast cell-template)
               (%osc-barriers-fast cell-template)
               (%osc-handlers-fast cell-template)
               (%osc-tag-fast cell-template)
               (%osc-denv-delta-fast cell-template))))
    (proc (let () (declare (inlining-limit 0)) (%make-noncomp-closure cell)))))

(define (call-with-composable-continuation proc
                                           #!optional
                                           (tag %default-prompt-tag))
  (if (not (procedure? proc))
      (error "call-with-composable-continuation: expected procedure" proc))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "call-with-composable-continuation: expected continuation-prompt-tag" tag))
  (let* ((st (%tc-fast))
         (mc (%st-mc st))
         (prefix '())
         (pframe #f))
    (if (and (pair? mc)
             (eq? (%pf-kind (car mc)) 'prompt)
             (eq? (%pf-tag (car mc)) tag))
        (set! pframe (car mc))
        (let ((found (%mc-find-tail-slow mc tag)))
          (if (not found)
              (%raise-continuation-violation tag))
          (set! prefix (car found))
          (set! pframe (cadr found))))
    (if (%barrier-between? (%st-barriers st) (%pf-barriers pframe))
        (%raise-continuation-violation tag))
    (%freeze-mc-frame-fast! pframe)
    (let* ((prompt-ek (%pf-escape-k pframe))
           (prompt-denv (and prompt-ek (##continuation? prompt-ek) (##continuation-denv prompt-ek)))
           (sub-delta (%mc-denv-relativize-fast (macro-thread-denv (macro-current-thread)) prompt-denv))
           (denv-delta (if (null? prefix)
                           sub-delta
                           (%mc-pack-denv-delta sub-delta
                                                (%mc-relativize-prefix-denv prefix prompt-denv))))
           (rel-prefix
            (if (pair? prefix)
                (%mc-relativize-prefix prefix
                                       (%pf-marks pframe)
                                       (%pf-barriers pframe)
                                       (%pf-handlers pframe))
                '()))
           (cap-marks (%list-prefix-until-fast (%st-marks st) (%pf-marks pframe)))
           (cap-handlers (%list-prefix-until-fast (%st-handlers st) (%pf-handlers pframe))))
      (if (and (null? rel-prefix) (null? cap-marks) (null? cap-handlers) (not denv-delta))
          (##continuation-capture %capture-composable-fast! proc)
          (let ((tmpl (%make-one-shot-cell-9 %CONT-MULTISHOT-COW 'composable #f
                                             rel-prefix cap-marks '() cap-handlers #f denv-delta)))
            (##continuation-capture %capture-composable-cont! proc tmpl))))))

(define (call-with-non-composable-continuation proc
                                               #!optional
                                               (tag %default-prompt-tag))
  (if (not (procedure? proc))
      (error "call-with-non-composable-continuation: expected procedure" proc))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "call-with-non-composable-continuation: expected continuation-prompt-tag" tag))
  (let* ((st (%tc-fast))
         (mc (%st-mc st))
         (prefix '())
         (pframe #f))
    (if (and (pair? mc)
             (eq? (%pf-kind (car mc)) 'prompt)
             (eq? (%pf-tag (car mc)) tag))
        (set! pframe (car mc))
        (let ((found (%mc-find-tail-slow mc tag)))
          (if (not found)
              (if (eq? tag %default-prompt-tag)
                  (begin
                    (if (pair? mc) (%freeze-mc-prefix! mc))
                    (set! pframe 'raw))
                  (%raise-continuation-violation tag))
              (begin
                (set! prefix (car found))
                (set! pframe (cadr found))))))
    (if (eq? pframe 'raw)
        (let ((tmpl (%make-one-shot-cell-9 %CONT-MULTISHOT-COW 'raw #f
                                           mc (%st-marks st) (%st-barriers st)
                                           (%st-handlers st) #f #f)))
          (##continuation-capture %capture-raw-cont! proc tmpl))
        (begin
          (%freeze-mc-frame-fast! pframe)
          (let* ((prompt-ek (%pf-escape-k pframe))
                 (prompt-denv (and prompt-ek (##continuation? prompt-ek) (##continuation-denv prompt-ek)))
                 (sub-delta (%mc-denv-relativize-fast (macro-thread-denv (macro-current-thread)) prompt-denv))
                 (denv-delta (if (null? prefix)
                                 sub-delta
                                 (%mc-pack-denv-delta sub-delta
                                                      (%mc-relativize-prefix-denv prefix prompt-denv))))
                 (rel-prefix
                  (if (pair? prefix)
                      (%mc-relativize-prefix prefix
                                             (%pf-marks pframe)
                                             (%pf-barriers pframe)
                                             (%pf-handlers pframe))
                      '()))
                 (cap-marks (%list-prefix-until-fast (%st-marks st) (%pf-marks pframe)))
                 (cap-barriers (%list-prefix-until-fast (%st-barriers st) (%pf-barriers pframe)))
                 (cap-handlers (%list-prefix-until-fast (%st-handlers st) (%pf-handlers pframe)))
                 (tmpl (%make-one-shot-cell-9 %CONT-MULTISHOT-COW 'noncomp #f
                                              rel-prefix cap-marks cap-barriers cap-handlers tag denv-delta)))
            (##continuation-capture %capture-noncomp-cont! proc tmpl))))))

;;;----------------------------------------------------------------------------
;;; Lock-Free Atomic One-Shot Continuations & Unforgeable Closure-Code Identity

(define (%invoke-one-shot-cell cell self v1 v2 v3 more)
  (let ((st0 (%osc-load-state cell)))
    (cond
      ((fx= st0 %CONT-ONE-SHOT-CONSUMED)
       (raise (make-consumed-continuation-error "one-shot continuation already consumed" self)))
      ((fx= st0 %CONT-MULTISHOT-COW)
       ;; Promoted multi-shot continuation: never clear shared cell slots!
       (let ((kind (%osc-kind-fast cell)))
         (cond
           ((eq? kind 'composable)
            (if (eq? v2 %ABSENT)
                (##continuation-capture %composable-replay-1! cell v1)
                (%invoke-composable-cell cell v1 v2 v3 more)))
           ((eq? kind 'noncomp)
            (%invoke-noncomp-cell cell v1 v2 v3 more))
           (else
            (%invoke-raw-cell cell v1 v2 v3 more)))))
      (else
       ;; Pre-validate barrier and target prompt BEFORE atomic consumption so a
       ;; rejected invocation never destructively consumes a live one-shot cell.
       (let ((kind (%osc-kind-fast cell))
             (fast-cst #f)
             (fast-win-idx -1)
             (fast-pframe #f)
             (fast-rest #f))
         (cond
           ((eq? kind 'noncomp)
            (let ((cst (%tc-fast))
                  (barriers (%osc-barriers-fast cell)))
              (if (and (pair? barriers) (%entering-barrier? barriers (%st-barriers cst)))
                  (%raise-continuation-violation #f))
              (let ((tag (%osc-tag-fast cell))
                    (sp (%st-win-sp cst)))
                (if (and (fx> sp 0)
                         (let* ((slots (%st-win-slots cst))
                                (b (fx* (fx- sp 1) 9)))
                           (and (eq? (##vector-ref slots b) 'prompt)
                                (eq? (##vector-ref slots (fx+ b 1)) tag))))
                    (begin
                      (set! fast-cst cst)
                      (set! fast-win-idx (fx- sp 1)))
                    (let ((mc (%st-mc cst)))
                      (if (and (pair? mc)
                               (eq? (%pf-kind (car mc)) 'prompt)
                               (eq? (%pf-tag (car mc)) tag))
                          (begin
                            (set! fast-cst cst)
                            (set! fast-pframe (car mc))
                            (set! fast-rest (cdr mc)))
                          (if (not (%mc-find-tail-slow mc tag))
                              (%raise-continuation-violation tag))))))))
           ((eq? kind 'raw)
            (let ((cst (%tc-current))
                  (barriers (%osc-barriers-fast cell)))
              (if (and (pair? barriers) (%entering-barrier? barriers (%st-barriers cst)))
                  (%raise-continuation-violation #f)))))
         (let ((prev (%osc-cas-state! cell %CONT-ONE-SHOT-LIVE %CONT-ONE-SHOT-CONSUMED)))
           (cond
             ((fx= prev %CONT-ONE-SHOT-LIVE)
              ;; Exclusive one-shot winner: extract locals and immediately clear cell
              ;; slots so retaining the consumed closure leaks zero stack frames/marks.
              (let ((sub-k (%osc-sub-k-fast cell))
                    (ext (%osc-ext-fast cell)))
                (if (not ext)
                    (begin
                      (%osc-clear-consumed! cell)
                      (cond
                        ((eq? kind 'composable)
                         (if (and (not (eq? v1 %ABSENT)) (eq? v2 %ABSENT))
                             (##continuation-capture %composable-oneshot-replay-1! sub-k v1)
                             (%invoke-composable-parts sub-k '() '() '() #f v1 v2 v3 more)))
                        ((eq? kind 'noncomp)
                         (let ((tag (%osc-tag-fast cell)))
                           (cond
                             ((and (fx>= fast-win-idx 0)
                                   (not (eq? v1 %ABSENT)) (eq? v2 %ABSENT))
                              (%commit-noncomp-oneshot-window-fast-1! fast-cst fast-win-idx sub-k tag v1))
                             ((and fast-pframe
                                   (not (eq? v1 %ABSENT)) (eq? v2 %ABSENT))
                              (%commit-noncomp-oneshot-fast-1! fast-cst fast-pframe fast-rest sub-k v1))
                             (else
                              (%invoke-noncomp-parts sub-k '() '() '() '() tag #f v1 v2 v3 more)))))
                        (else
                         (%invoke-raw-parts sub-k '() '() '() '() #t v1 v2 v3 more))))
                    (let ((prefix (##vector-ref ext 0))
                          (marks (##vector-ref ext 1))
                          (barriers (##vector-ref ext 2))
                          (handlers (##vector-ref ext 3))
                          (denv-delta (##vector-ref ext 4))
                          (tag (%osc-tag-fast cell)))
                      (%osc-clear-consumed! cell)
                      (cond
                        ((eq? kind 'composable)
                         (%invoke-composable-parts sub-k prefix marks handlers denv-delta v1 v2 v3 more))
                        ((eq? kind 'noncomp)
                         (%invoke-noncomp-parts sub-k prefix marks barriers handlers tag denv-delta v1 v2 v3 more))
                        (else
                         (%invoke-raw-parts sub-k prefix marks barriers handlers #t v1 v2 v3 more)))))))
             ((fx= prev %CONT-MULTISHOT-COW)
              ;; Promoted multi-shot continuation: never clear shared cell slots!
              (cond
                ((eq? kind 'composable)
                 (%invoke-composable-cell cell v1 v2 v3 more))
                ((eq? kind 'noncomp)
                 (%invoke-noncomp-cell cell v1 v2 v3 more))
                (else
                 (%invoke-raw-cell cell v1 v2 v3 more))))
             (else
              (raise (make-consumed-continuation-error "one-shot continuation already consumed" self))))))))))

(define (%make-one-shot-closure cell)
  (letrec ((self
            (lambda (#!optional (v1 %ABSENT) (v2 %ABSENT) (v3 %ABSENT) #!rest more)
              (%invoke-one-shot-cell cell self v1 v2 v3 more))))
    (macro-if-c-compiled self (if (##interp-procedure? self) (%register-interp-cont! self cell) self))))

(define (%init-one-shot-closure-code)
  (let ()
    (declare (inlining-limit 0))
    (##closure-code
     (%make-one-shot-closure
      (%make-one-shot-cell 0 'raw #f '() '() '() '() #f)))))

(define (%init-composable-closure-code)
  (let ()
    (declare (inlining-limit 0))
    (##closure-code
     (%make-composable-closure
      (%make-one-shot-cell 2 'composable #f '() '() '() '() #f)))))

(define (%init-noncomp-closure-code)
  (let ()
    (declare (inlining-limit 0))
    (##closure-code
     (%make-noncomp-closure
      (%make-one-shot-cell 2 'noncomp #f '() '() '() '() #f)))))

(define %one-shot-closure-code   (%init-one-shot-closure-code))
(define %composable-closure-code (%init-composable-closure-code))
(define %noncomp-closure-code    (%init-noncomp-closure-code))

(define (%extract-one-shot-cell obj)
  (macro-if-c-compiled
   (if (and (##closure? obj)
            (##eq? (##closure-code obj) %one-shot-closure-code))
       (let ((c (##closure-ref obj 1)))
         (if (%one-shot-cell? c)
             c
             (and (fx> (##closure-length obj) 2)
                  (let ((c2 (##closure-ref obj 2)))
                    (if (%one-shot-cell? c2) c2 #f)))))
       #f)
   (if (##interp-procedure? obj)
       (%lookup-interp-cont obj)
       (if (and (##closure? obj)
                (##eq? (##closure-code obj) %one-shot-closure-code))
           (let ((c (##closure-ref obj 1)))
             (if (%one-shot-cell? c)
                 c
                 (and (fx> (##closure-length obj) 2)
                      (let ((c2 (##closure-ref obj 2)))
                        (if (%one-shot-cell? c2) c2 #f)))))
           #f))))

;; O(1) lock-free cell extraction for ANY SRFI-226 continuation closure
;; (one-shot, composable, or non-composable) used by `continuation-marks`.
(define (%extract-any-cont-cell obj)
  (macro-if-c-compiled
   (if (##closure? obj)
       (let ((code (##closure-code obj)))
         (if (or (##eq? code %one-shot-closure-code)
                 (##eq? code %composable-closure-code)
                 (##eq? code %noncomp-closure-code))
             (let ((c (##closure-ref obj 1)))
               (if (%one-shot-cell? c)
                   c
                   (and (fx> (##closure-length obj) 2)
                        (let ((c2 (##closure-ref obj 2)))
                          (if (%one-shot-cell? c2) c2 #f)))))
             #f))
       #f)
   (if (##interp-procedure? obj)
       (%lookup-interp-cont obj)
       (if (##closure? obj)
           (let ((code (##closure-code obj)))
             (if (or (##eq? code %one-shot-closure-code)
                     (##eq? code %composable-closure-code)
                     (##eq? code %noncomp-closure-code))
                 (let ((c (##closure-ref obj 1)))
                   (if (%one-shot-cell? c)
                       c
                       (and (fx> (##closure-length obj) 2)
                            (let ((c2 (##closure-ref obj 2)))
                              (if (%one-shot-cell? c2) c2 #f)))))
                 #f))
           #f))))

(define (one-shot-continuation? obj)
  (if (%extract-one-shot-cell-fast obj) #t #f))

(define (one-shot-composable-continuation? obj)
  (let ((c (%extract-one-shot-cell-fast obj)))
    (and c (eq? (%osc-kind-fast c) 'composable))))

(define (one-shot-non-composable-continuation? obj)
  (let ((c (%extract-one-shot-cell-fast obj)))
    (and c (not (eq? (%osc-kind-fast c) 'composable)))))

(define (one-shot-continuation-state obj)
  (let ((c (%extract-one-shot-cell-fast obj)))
    (if (not c)
        #f
        (let ((st (%osc-load-state c)))
          (cond
            ((fx= st %CONT-ONE-SHOT-LIVE)     'live)
            ((fx= st %CONT-ONE-SHOT-CONSUMED) 'consumed)
            ((fx= st %CONT-MULTISHOT-COW)     'promoted)
            (else #f))))))

(define (one-shot-continuation-consumed? obj)
  (let ((c (%extract-one-shot-cell-fast obj)))
    (if c
        (fx= (%osc-load-state c) %CONT-ONE-SHOT-CONSUMED)
        #f)))

(define (one-shot-continuation-promoted? obj)
  (let ((c (%extract-one-shot-cell-fast obj)))
    (if c
        (fx= (%osc-load-state c) %CONT-MULTISHOT-COW)
        #f)))

(define (promote-one-shot-continuation! obj)
  (let ((c (%extract-one-shot-cell-fast obj)))
    (if (not c)
        (error "promote-one-shot-continuation!: not a one-shot continuation" obj)
        (let ((prev (%osc-cas-state! c %CONT-ONE-SHOT-LIVE %CONT-MULTISHOT-COW)))
          (cond
            ((fx= prev %CONT-ONE-SHOT-LIVE) #t)
            ((fx= prev %CONT-MULTISHOT-COW) #t)
            (else
             (raise (make-consumed-continuation-error
                     "cannot promote consumed one-shot continuation"
                     obj))))))))

;; Zero-closure <=4-arg capture receivers for one-shot continuations
(define (%capture-1cc-raw! sub-k proc cell-template)
  (let ((cell (%make-one-shot-cell-9
               %CONT-ONE-SHOT-LIVE
               'raw
               sub-k
               (%osc-prefix-fast cell-template)
               (%osc-marks-fast cell-template)
               (%osc-barriers-fast cell-template)
               (%osc-handlers-fast cell-template)
               #f
               #f)))
    (proc (let () (declare (inlining-limit 0)) (%make-one-shot-closure cell)))))

(define (%capture-1cc-noncomp! sub-k proc cell-template)
  (let ((cell (%make-one-shot-cell-9
               %CONT-ONE-SHOT-LIVE
               'noncomp
               sub-k
               (%osc-prefix-fast cell-template)
               (%osc-marks-fast cell-template)
               (%osc-barriers-fast cell-template)
               (%osc-handlers-fast cell-template)
               (%osc-tag-fast cell-template)
               (%osc-denv-delta-fast cell-template))))
    (proc (let () (declare (inlining-limit 0)) (%make-one-shot-closure cell)))))

(define (%capture-1cc-noncomp-fast! sub-k proc tag)
  (let ((cell (%make-one-shot-cell-5 %CONT-ONE-SHOT-LIVE 'noncomp sub-k tag #f)))
    (proc (let () (declare (inlining-limit 0)) (%make-one-shot-closure cell)))))

(define (%capture-1shot-comp-fast! sub-k proc)
  (let ((cell (%make-one-shot-cell-5 %CONT-ONE-SHOT-LIVE 'composable sub-k #f #f)))
    (proc (let () (declare (inlining-limit 0)) (%make-one-shot-closure cell)))))

(define (%capture-1shot-comp! sub-k proc cell-template)
  (let ((cell (%make-one-shot-cell-9
               %CONT-ONE-SHOT-LIVE
               'composable
               sub-k
               (%osc-prefix-fast cell-template)
               (%osc-marks-fast cell-template)
               '()
               (%osc-handlers-fast cell-template)
               #f
               (%osc-denv-delta-fast cell-template))))
    (proc (let () (declare (inlining-limit 0)) (%make-one-shot-closure cell)))))

(define (call/1cc proc #!optional (tag %default-prompt-tag))
  (if (not (procedure? proc))
      (error "call/1cc: expected procedure" proc))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "call/1cc: expected continuation-prompt-tag" tag))
  (let* ((st (%tc-fast))
         (sp (%st-win-sp st)))
    (if (and (fx> sp 0)
             (let* ((slots (%st-win-slots st))
                    (b (fx* (fx- sp 1) 9)))
               (and (eq? (##vector-ref slots b) 'prompt)
                    (eq? (##vector-ref slots (fx+ b 1)) tag))))
        ;; Zero-freeze shadow-window fast path: top prompt stays in `win-slots`
        ;; so both `sub-k` and enclosing `escape-k` can reclaim in-place LIFO.
        (let* ((slots (%st-win-slots st))
               (b (fx* (fx- sp 1) 9))
               (prompt-ek (##vector-ref slots (fx+ b 3)))
               (prompt-denv (and prompt-ek (##continuation? prompt-ek) (##continuation-denv prompt-ek)))
               (denv-delta (%mc-denv-relativize-fast (macro-thread-denv (macro-current-thread)) prompt-denv))
               (cap-marks (%list-prefix-until-fast (%st-marks st) (##vector-ref slots (fx+ b 4))))
               (cap-barriers (%list-prefix-until-fast (%st-barriers st) (##vector-ref slots (fx+ b 5))))
               (cap-handlers (%list-prefix-until-fast (%st-handlers st) (##vector-ref slots (fx+ b 6)))))
          (if (eq? (##vector-ref slots (fx+ b 2)) %DEFAULT-PROMPT-HANDLER)
              (##vector-set! slots (fx+ b 2) %FROZEN-DEFAULT-PROMPT-HANDLER))
          (if (and (null? cap-marks) (null? cap-barriers) (null? cap-handlers) (not denv-delta))
              (##continuation-capture %capture-1cc-noncomp-fast! proc tag)
              (let ((tmpl (%make-one-shot-cell-9 %CONT-ONE-SHOT-LIVE 'noncomp #f
                                                 '() cap-marks cap-barriers cap-handlers tag denv-delta)))
                (##continuation-capture %capture-1cc-noncomp! proc tmpl))))
        (let ((mc (%st-mc st)))
          (if (and (pair? mc)
                   (eq? (%pf-kind (car mc)) 'prompt)
                   (eq? (%pf-tag (car mc)) tag))
              (let* ((pframe (car mc))
                     (prompt-ek (%pf-escape-k pframe))
                     (prompt-denv (and prompt-ek (##continuation? prompt-ek) (##continuation-denv prompt-ek)))
                     (denv-delta (%mc-denv-relativize-fast (macro-thread-denv (macro-current-thread)) prompt-denv))
                     (cap-marks (%list-prefix-until-fast (%st-marks st) (%pf-marks pframe)))
                     (cap-barriers (%list-prefix-until-fast (%st-barriers st) (%pf-barriers pframe)))
                     (cap-handlers (%list-prefix-until-fast (%st-handlers st) (%pf-handlers pframe))))
                (%freeze-mc-frame-fast! pframe)
                (if (and (null? cap-marks) (null? cap-barriers) (null? cap-handlers) (not denv-delta))
                    (##continuation-capture %capture-1cc-noncomp-fast! proc tag)
                    (let ((tmpl (%make-one-shot-cell-9 %CONT-ONE-SHOT-LIVE 'noncomp #f
                                                       '() cap-marks cap-barriers cap-handlers tag denv-delta)))
                      (##continuation-capture %capture-1cc-noncomp! proc tmpl))))
              (let ((found (%mc-find-tail-slow mc tag)))
                (if found
                    (let* ((prefix (car found))
                           (pframe (cadr found)))
                      (%freeze-mc-frame-fast! pframe)
                      (let* ((prompt-ek (%pf-escape-k pframe))
                             (prompt-denv (and prompt-ek (##continuation? prompt-ek) (##continuation-denv prompt-ek)))
                             (sub-delta (%mc-denv-relativize-fast (macro-thread-denv (macro-current-thread)) prompt-denv))
                             (denv-delta (if (null? prefix)
                                             sub-delta
                                             (%mc-pack-denv-delta sub-delta
                                                                  (%mc-relativize-prefix-denv prefix prompt-denv))))
                             (rel-prefix
                              (if (pair? prefix)
                                  (%mc-relativize-prefix prefix
                                                         (%pf-marks pframe)
                                                         (%pf-barriers pframe)
                                                         (%pf-handlers pframe))
                                  '()))
                             (cap-marks (%list-prefix-until-fast (%st-marks st) (%pf-marks pframe)))
                             (cap-barriers (%list-prefix-until-fast (%st-barriers st) (%pf-barriers pframe)))
                             (cap-handlers (%list-prefix-until-fast (%st-handlers st) (%pf-handlers pframe)))
                             (tmpl (%make-one-shot-cell-9 %CONT-ONE-SHOT-LIVE 'noncomp #f
                                                          rel-prefix cap-marks cap-barriers cap-handlers tag denv-delta)))
                        (##continuation-capture %capture-1cc-noncomp! proc tmpl)))
                    (begin
                      (if (pair? mc) (%freeze-mc-prefix! mc))
                      (let ((tmpl (%make-one-shot-cell-9 %CONT-ONE-SHOT-LIVE 'raw #f
                                                         mc (%st-marks st) (%st-barriers st)
                                                         (%st-handlers st) #f #f)))
                        (##continuation-capture %capture-1cc-raw! proc tmpl))))))))))

(define (call-with-one-shot-non-composable-continuation proc
                                                        #!optional
                                                        (tag %default-prompt-tag))
  (if (not (procedure? proc))
      (error "call-with-one-shot-non-composable-continuation: expected procedure" proc))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "call-with-one-shot-non-composable-continuation: expected continuation-prompt-tag" tag))
  (if (not (eq? tag %default-prompt-tag))
      (let* ((st (%tc-fast))
             (sp (%st-win-sp st)))
        (if (not (and (fx> sp 0)
                      (let* ((slots (%st-win-slots st))
                             (b (fx* (fx- sp 1) 9)))
                        (and (eq? (##vector-ref slots b) 'prompt)
                             (eq? (##vector-ref slots (fx+ b 1)) tag)))))
            (let ((mc (%st-mc st)))
              (if (not (or (and (pair? mc)
                                (eq? (%pf-kind (car mc)) 'prompt)
                                (eq? (%pf-tag (car mc)) tag))
                           (%mc-find-tail-slow mc tag)))
                  (%raise-continuation-violation tag))))))
  (call/1cc proc tag))

(define (call-with-one-shot-composable-continuation proc
                                                    #!optional
                                                    (tag %default-prompt-tag))
  (if (not (procedure? proc))
      (error "call-with-one-shot-composable-continuation: expected procedure" proc))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "call-with-one-shot-composable-continuation: expected continuation-prompt-tag" tag))
  (let* ((st (%tc-fast))
         (sp (%st-win-sp st)))
    (if (and (fx> sp 0)
             (let* ((slots (%st-win-slots st))
                    (b (fx* (fx- sp 1) 9)))
               (and (eq? (##vector-ref slots b) 'prompt)
                    (eq? (##vector-ref slots (fx+ b 1)) tag))))
        ;; Zero-freeze shadow-window fast path: top prompt stays in `win-slots`
        ;; with zero pframe materialization or window freeze.
        (let* ((slots (%st-win-slots st))
               (b (fx* (fx- sp 1) 9)))
          (if (%barrier-between? (%st-barriers st) (##vector-ref slots (fx+ b 5)))
              (%raise-continuation-violation tag))
          (if (eq? (##vector-ref slots (fx+ b 2)) %DEFAULT-PROMPT-HANDLER)
              (##vector-set! slots (fx+ b 2) %FROZEN-DEFAULT-PROMPT-HANDLER))
          (let* ((prompt-ek (##vector-ref slots (fx+ b 3)))
                 (prompt-denv (and prompt-ek (##continuation? prompt-ek) (##continuation-denv prompt-ek)))
                 (denv-delta (%mc-denv-relativize-fast (macro-thread-denv (macro-current-thread)) prompt-denv))
                 (cap-marks (%list-prefix-until-fast (%st-marks st) (##vector-ref slots (fx+ b 4))))
                 (cap-handlers (%list-prefix-until-fast (%st-handlers st) (##vector-ref slots (fx+ b 6)))))
            (if (and (null? cap-marks) (null? cap-handlers) (not denv-delta))
                (##continuation-capture %capture-1shot-comp-fast! proc)
                (let ((tmpl (%make-one-shot-cell-9 %CONT-ONE-SHOT-LIVE 'composable #f
                                                   '() cap-marks '() cap-handlers #f denv-delta)))
                  (##continuation-capture %capture-1shot-comp! proc tmpl)))))
        (let ((mc (%st-mc st))
              (prefix '())
              (pframe #f))
          (if (and (pair? mc)
                   (eq? (%pf-kind (car mc)) 'prompt)
                   (eq? (%pf-tag (car mc)) tag))
              (set! pframe (car mc))
              (let ((found (%mc-find-tail-slow mc tag)))
                (if (not found)
                    (%raise-continuation-violation tag))
                (set! prefix (car found))
                (set! pframe (cadr found))))
          (if (%barrier-between? (%st-barriers st) (%pf-barriers pframe))
              (%raise-continuation-violation tag))
          (%freeze-mc-frame-fast! pframe)
          (let* ((prompt-ek (%pf-escape-k pframe))
                 (prompt-denv (and prompt-ek (##continuation? prompt-ek) (##continuation-denv prompt-ek)))
                 (sub-delta (%mc-denv-relativize-fast (macro-thread-denv (macro-current-thread)) prompt-denv))
                 (denv-delta (if (null? prefix)
                                 sub-delta
                                 (%mc-pack-denv-delta sub-delta
                                                      (%mc-relativize-prefix-denv prefix prompt-denv))))
                 (rel-prefix
                  (if (pair? prefix)
                      (%mc-relativize-prefix prefix
                                             (%pf-marks pframe)
                                             (%pf-barriers pframe)
                                             (%pf-handlers pframe))
                      '()))
                 (cap-marks (%list-prefix-until-fast (%st-marks st) (%pf-marks pframe)))
                 (cap-handlers (%list-prefix-until-fast (%st-handlers st) (%pf-handlers pframe))))
            (if (and (null? rel-prefix) (null? cap-marks) (null? cap-handlers) (not denv-delta))
                (##continuation-capture %capture-1shot-comp-fast! proc)
                (let ((tmpl (%make-one-shot-cell-9 %CONT-ONE-SHOT-LIVE 'composable #f
                                                   rel-prefix cap-marks '() cap-handlers #f denv-delta)))
                  (##continuation-capture %capture-1shot-comp! proc tmpl))))))))

