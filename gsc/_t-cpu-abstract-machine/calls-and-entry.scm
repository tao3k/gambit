(define (am-default-check-nargs cgc fun-label fs arg-count optional-args-values rest? place-label-fun)
  (define error-label (make-unique-label cgc "narg-error" #f))

  ;; Error handler
  (let ((temp1-field (get-processor-state-field cgc 'temp1))
        (narg-field (get-processor-state-field cgc 'nargs))
        (error-handler (get-processor-state-field cgc 'handler_wrong_nargs))
        (rest-handler (get-processor-state-field cgc 'handler_get_rest)))
    (am-lbl cgc error-label)
    (am-mov cgc (car temp1-field) fun-label (cdr temp1-field))
    (am-jmp cgc (car error-handler))

    ;; Label struct before and label
    (place-label-fun fun-label)

    (if (not rest?)
      ;; Without rest argument
      (am-compare-jump cgc
        (mk-test condition-not-equal (car narg-field) (int-opnd arg-count))
        error-label #f
        (cdr narg-field))

      ;; With rest argument
      (let ((call-handler-lbl (make-unique-label cgc "call-rest-handler" #f))
            (return-from-handler-lbl (make-unique-label cgc "return-from-rest-handler" #f))
            (continue-lbl (make-unique-label cgc "continue" #f))
            (rest-arg (get-nth-arg cgc fs arg-count arg-count))
            (width (get-word-width cgc))
            (fp (get-frame-pointer cgc)))

        (am-compare-jump cgc
          (mk-test condition-not-equal (car narg-field) (int-opnd (- arg-count 1)))
          call-handler-lbl #f
          (cdr narg-field))
        ;; Case with 0 element
        (am-mov cgc rest-arg (obj-opnd '()) (get-word-width-bits cgc))
        (am-sub cgc fp fp (int-opnd width)) ;; Adjusts the frame pointer
        (am-jmp cgc continue-lbl)

        (am-lbl cgc call-handler-lbl)

        ;; Jump to return-from-handler-lbl if nargs < 0
        (am-compare-jump cgc
          (mk-test (condition-lesser #f #t) (car narg-field) (int-opnd 0))
          return-from-handler-lbl #f
          (cdr narg-field))

        ;; Jump to rest handler here
        (am-mov cgc (car temp1-field) fun-label (cdr temp1-field))
        (am-jmp cgc (car rest-handler))

        ;; Jump to continue after restoring flags
        (am-lbl cgc return-from-handler-lbl)
        (am-mov cgc (car narg-field) (int-opnd 0) (cdr narg-field))

        (am-lbl cgc continue-lbl)))))

(define bump-allocator-fudge-size 128)
(define check-heap? #t)
(define (am-default-allocate-memory load-mem-opnd-address)
  (lambda (cgc dest-reg bytes offset frame)
    (define (check-heap-limit)
      (if check-heap?
        (let* ((heap-limit (car (get-processor-state-field cgc 'heap-limit)))
              (temp1 (get-processor-state-field cgc 'temp1))
              (return-lbl1 (make-unique-label cgc "call-gc"))
              (return-lbl2 (make-unique-label cgc "return-from-gc"))
              (return-lbl3 (make-unique-label cgc "resume-execution")))
          ;; Reset bytes allocated count
          (codegen-context-memory-allocated-set! cgc 0)

          ;; Not "or equal", because we can't exceed the fudge
          (am-compare-jump cgc
            (mk-test (condition-greater #f #f) (get-heap-pointer cgc) heap-limit)
            return-lbl1 #f)

          (am-lbl cgc return-lbl3)

          ;; Add internal return point after unconditional jump
          (add-delayed-action cgc 'heap-limit-check delayed-local-never-execute
            (lambda ()
              ;; Jump to handler
              (am-lbl cgc return-lbl1)
              (am-mov cgc (car temp1) return-lbl2 (cdr temp1))
              (call-handler cgc 'handler_heap_limit frame return-lbl2)
              (am-jmp cgc return-lbl3))))))

    (let* ((bytes-allocated (+ (codegen-context-memory-allocated cgc) bytes))
           (hp (get-heap-pointer cgc)))

      (codegen-context-memory-allocated-set! cgc bytes-allocated)

      (load-mem-opnd-address cgc dest-reg hp offset)
      (am-add cgc hp hp (int-opnd bytes))

      (if (>= bytes-allocated bump-allocator-fudge-size)
        (check-heap-limit)
        ;; Add delayed action to make sure the heap limit is tested before an
        ;; unconditional jump.
        (add-delayed-action-unique cgc 'heap-limit-check delayed-local-always-execute
          (lambda ()
            (if (> (codegen-context-memory-allocated cgc) 0)
              (check-heap-limit))))))))

(define (am-default-place-extra-data cgc) #f) ; XXX

;;------------------------------------------------------------------------------
;;----------------------------------- Utils ------------------------------------
;;------------------------------------------------------------------------------

;;  Utils: Jumps and calls with return

;; Must set arguments before calling this function
(define (jump-with-return-point cgc location return-lbl frame internal?)
  (let* ((proc (codegen-context-current-proc cgc))
         (struct-position (codegen-context-label-struct-position cgc)))

    (am-jmp cgc location)

    ;; Return point
    (set-proc-label-index cgc proc return-lbl struct-position)
    (put-return-point-label cgc return-lbl frame internal?)))

(define (call-handler cgc sym frame return-loc)
  (let* ((handler-loc (car (get-processor-state-field cgc sym))))
    (jump-with-return-point cgc handler-loc return-loc frame #t)))

;;  Utils: Function call arguments

;; Count starts at 1
;; Todo: Optimize. This is not very efficient...
(define (get-nth-arg cgc start-fs total nth)
  (define (get-frames count)
    (map (lambda (i) (frame cgc start-fs i)) (iota count 1)))

  (define (get-registers count)
    (map (lambda (i) (get-register cgc i)) (iota count 1)))

  (let* ((target (codegen-context-target cgc))
         (narg-in-regs (target-nb-arg-regs target))
         (narg-in-frames (- total narg-in-regs))
         (frames (get-frames narg-in-frames))
         (regs (get-registers narg-in-regs))
         (arg-opnds (append frames regs)))
    (list-ref arg-opnds (- nth 1))))

(define (get-args-opnds cgc start-fs total)
  (map
    (lambda (n) (get-nth-arg cgc start-fs total n))
    (iota total 1)))

;; ***** Utils - Abstract machine definition helper

;; Get appropriate am-db, am-dw, am-dd, am-dq
(define (make-am-data am-db am-dw am-dd am-dq)
  (lambda (cgc width data)
    (let ((fun
            (case width
              ((8)  am-db)
              ((16) am-dw)
              ((32) am-dd)
              ((64) am-dq)
              (else (compiler-internal-error "am-data - Unknown width: " width)))))
      (if (list? data)
        (for-each (lambda (datum) (fun cgc datum)) data)
        (fun cgc data)))))

;;------------------------------------------------------------------------------
;;------------------------------ Delayed actions -------------------------------
;;------------------------------------------------------------------------------

;; Sometimes, we may want to place code in the program without it being in
;; the current execution path. For example, some error handlers are only
;; called in extraordinary circumstances and don't need to be spacially local
;; to the code it's called by. Ideally, we would want to place that error handler
;; out of any direct code path so we never have to skip over it, thus saving a
;; jump instruction and increasing instruction density. Another use is to add
;; data. Take for example ARM's move instruction. It can only load some
;; immediates -- the values that can't must be loaded from memory. Thus, we need
;; a way to make sure those immediates exist somewhere in memory.

;; Other times, we need to execute some code, but it can wait right before
;; exiting the current basic block. For example, heap overflow must be regularly
;; tested and the fudge often allows us to wait until the end of the basic block.
;; This is a necessary optimization as testing the heap after each allocation is
;; very expensive.

;; Delayed actions are a solution to those problems. They give us the option of
;; placing code in the future at point at different points of the code.
;; Depending on the situation, we may want:
;;    Code that gets executed at the end of basic block
;;      Useful for polling
;;    Code that is out of the current execution path, but spacially close.
;;      Useful for error handlers/internal return points used only by basic block.
;;    Code that's "somewhere"
;;      Useful when having code used by many different part of the code
;; We may add more in the future when necessary.

;; Under the hood, they're just thunks that get executed either:
;;  At the end of a basic block before the unconditional jump
;;  At the end of a basic block after the unconditional jump
;;  After the last basic block (Near the non-inlined primitives)

(define delayed-local-always-execute 'local-always)
(define delayed-local-never-execute  'local-never)
(define delayed-global               'global-never)

(define (delayed-action identifier condition thunk)
  (list identifier condition thunk))

(define delayed-action-identifier car)
(define delayed-action-condition  cadr)
(define delayed-action-thunk      caddr)

(define (add-delayed-action cgc identifier condition thunk)
  (let ((actions (codegen-context-delayed-actions cgc))
        (action (delayed-action identifier condition thunk)))
    (codegen-context-delayed-actions-set! cgc (cons action actions))))

(define (add-delayed-action-unique cgc identifier condition thunk)
  (let ((actions (codegen-context-delayed-actions cgc))
        (action (delayed-action #f condition thunk)))
    (if (not (delayed-action-exist? cgc identifier))
      (codegen-context-delayed-actions-set! cgc (cons action actions)))))

(define (remove-delayed-action cgc identifier)
  (let ((actions (codegen-context-delayed-actions cgc))
        (exist? (delayed-action-exist? cgc identifier)))
    (codegen-context-delayed-actions-set! cgc
      (filter
        (lambda (action) (equal? identifier (delayed-action-identifier action)))
        actions))
    exist?))

(define (delayed-action-exist? cgc identifier)
  (let ((actions (codegen-context-delayed-actions cgc)))
    (member identifier (map delayed-action-identifier actions))))

(define (get-delayed-actions cgc condition)
  (filter
    (lambda (action) (equal? condition (delayed-action-condition action)))
    (codegen-context-delayed-actions cgc)))

(define (get-other-delayed-actions cgc condition)
  (filter
    (lambda (action) (not (equal? condition (delayed-action-condition action))))
    (codegen-context-delayed-actions cgc)))

(define (execute-delayed-actions cgc condition)
  (let ((actions (reverse (get-delayed-actions cgc condition))))
    (codegen-context-delayed-actions-set! cgc
      (get-other-delayed-actions cgc condition))
    (for-each
      (lambda (action)
        ((delayed-action-thunk action)))
      actions)
    ;; Some delayed actions may have added more delayed actions.
    ;; Execute these actions immediately if their condition == condition
    (if (not (null? actions))
      (execute-delayed-actions cgc condition))))

;;------------------------------------------------------------------------------
