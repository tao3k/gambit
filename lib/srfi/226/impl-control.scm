;;;============================================================================

;;; File: "impl-control.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Official SRFI 226 Higher-Level Control Features:
;;;   - Parameters & Parameterizations (stored as continuation marks)
;;;   - Exceptions (`with-exception-handler`, `exception-handler-stack`,
;;;     `current-exception-handler`, `raise`, `raise-continuable`)
;;;   - Initial Continuations (`call-in-initial-continuation`)
;;;   - Promises (`make-promise`, `promise?`, `force`, `%make-delayed-promise`)
;;;   - SRFI 226 `dynamic-wind` & `call-with-current-continuation` / `call/cc`

;;;----------------------------------------------------------------------------
;;; Mark-Walking Helper Across All Enclosing Prompts (SRFI 226 PR #14)

;; Walk the current continuation's marks from innermost to outermost, crossing
;; prompt boundaries (unlike `continuation-mark-set-first` which stops at a
;; prompt tag), returning the first value bound to `key`, or `default`.
(define (%current-continuation-mark-ref key default)
  (let* ((st (%tc-fast))
         (v (%mark-win-find-first st key)))
    (if (not (eq? v %ABSENT))
        v
        (let ((v2 (%marks-find-first-in-list (%st-mark-tail st) key)))
          (if (not (eq? v2 %ABSENT))
              v2
              ;; Walk shadow prompt window from top to bottom
              (let ((slots (%st-win-slots st)))
                (let wlp ((i (fx- (%st-win-sp st) 1)))
                  (if (fx>= i 0)
                      (let* ((b (fx* i 9))
                             (m (##vector-ref slots (fx+ b 4)))
                             (vm (%marks-find-first-in-list m key)))
                        (if (not (eq? vm %ABSENT))
                            vm
                            (wlp (fx- i 1))))
                      ;; Walk spilled metacontinuation tail
                      (let mlp ((mc (%st-mc-tail st)))
                        (if (null? mc)
                            default
                            (let ((vm (%marks-find-first-in-list (%pf-marks (car mc)) key)))
                              (if (not (eq? vm %ABSENT))
                                  vm
                                  (mlp (cdr mc))))))))))))))

(define (%marks-find-first-in-list ms key)
  (let loop ((xs ms))
    (if (null? xs)
        %ABSENT
        (let ((al (cdar xs)))
          (if (and (pair? al) (eq? (caar al) key))
              (cdar al)
              (let ((e (and (pair? al) (assq key (cdr al)))))
                (if e
                    (cdr e)
                    (loop (cdr xs)))))))))

;;;----------------------------------------------------------------------------
;;; Parameters & Parameterizations (SRFI 226 §5.8)

(define-type parameterization
  id: 8B1F3A70-9C24-4D6B-A5E1-226200000001
  opaque:
  constructor: %make-parameterization
  predicate: parameterization?
  (cells %parameterization-cells))

(define %empty-parameterization (%make-parameterization '()))

(define-type %parameter-key
  id: 8B1F3A70-9C24-4D6B-A5E1-226200000002
  opaque:
  constructor: %make-parameter-key
  predicate: %parameter-key?)

(define-type %parameter-info
  id: 8B1F3A70-9C24-4D6B-A5E1-226200000003
  opaque:
  constructor: %make-parameter-info
  predicate: %parameter-info?
  (converter %parameter-info-converter)
  (key %parameter-info-key)
  (thread-local? %parameter-info-thread-local?))

(define %parameterization-mark-key
  (make-continuation-mark-key 'parameterization))

;; Bi-weak eq-table mapping parameter procedures -> `%parameter-info` (SMP-safe).
;; `proc` closes over `info` so `info` stays live for `proc`'s lifetime while
;; breaking any `info -> converter -> proc` self-referential converter cycle.
(define %parameter-info-table (##make-table test: ##eq? weak-keys: #t weak-values: #t))
(define %parameter-table-mutex (##make-mutex 'srfi226-param-table))

(define (%register-parameter! proc info)
  (##mutex-lock! %parameter-table-mutex)
  (##table-set! %parameter-info-table proc info)
  (##mutex-unlock! %parameter-table-mutex)
  proc)

(define (%lookup-parameter-info proc)
  (##mutex-lock! %parameter-table-mutex)
  (let ((info (##table-ref %parameter-info-table proc #f)))
    (##mutex-unlock! %parameter-table-mutex)
    info))

(define (parameter? obj)
  (and (procedure? obj)
       (if (%lookup-parameter-info obj) #t #f)))

(define (current-parameterization)
  (%current-continuation-mark-ref %parameterization-mark-key %empty-parameterization))

(define (%parameterization-extend ps key+val-list)
  (%make-parameterization (append key+val-list (%parameterization-cells ps))))

(define (%parameterization-ref ps key)
  (##assq key (%parameterization-cells ps)))

(define (call-with-parameterization ps thunk)
  (if (not (parameterization? ps))
      (error "call-with-parameterization: expected parameterization" ps))
  (if (not (procedure? thunk))
      (error "call-with-parameterization: expected procedure" thunk))
  (%call-with-continuation-mark %parameterization-mark-key ps thunk))

(define (%parameter-key+value param init)
  (let ((info (and (procedure? param) (%lookup-parameter-info param))))
    (if (not info)
        (error "parameterize: expected parameter" param))
    (let ((val ((%parameter-info-converter info) init)))
      (cons (%parameter-info-key info)
            (if (%parameter-info-thread-local? info)
                (make-thread-local val #t)
                val)))))

(define (make-parameter init #!optional (converter values))
  (if (not (procedure? converter))
      (error "make-parameter: expected procedure" converter))
  (let* ((key (%make-parameter-key))
         (val (converter init))
         (info (%make-parameter-info converter key #f))
         (proc
          (lambda (#!optional (new-val %ABSENT))
            (let ((cell (%parameterization-ref (current-parameterization) (%parameter-info-key info))))
              (if (eq? new-val %ABSENT)
                  (if cell (cdr cell) val)
                  (let ((cv (converter new-val)))
                    (if cell
                        (set-cdr! cell cv)
                        (set! val cv))
                    (##void)))))))
    (%register-parameter! proc info)))

(define (make-thread-parameter init #!optional (converter values))
  (if (not (procedure? converter))
      (error "make-thread-parameter: expected procedure" converter))
  (let* ((key (%make-parameter-key))
         (tl (make-thread-local (converter init) #t))
         (info (%make-parameter-info converter key #t))
         (proc
          (lambda (#!optional (new-val %ABSENT))
            (let ((cell (%parameterization-ref (current-parameterization) (%parameter-info-key info))))
              (if (eq? new-val %ABSENT)
                  (if cell (tlref (cdr cell)) (tlref tl))
                  (let ((cv (converter new-val)))
                    (if cell
                        (tlset! (cdr cell) cv)
                        (tlset! tl cv))
                    (##void)))))))
    (%register-parameter! proc info)))

;;;----------------------------------------------------------------------------
;;; Exceptions (SRFI 226 §5.12)

(define %handler-stack-mark-key
  (make-continuation-mark-key 'exception-handler-stack))

(define (%default-initial-exception-handler exc)
  (##raise exc))

(define %initial-handler-stack (list %default-initial-exception-handler))

(define (exception-handler-stack)
  (%current-continuation-mark-ref %handler-stack-mark-key %initial-handler-stack))

(define (current-exception-handler)
  (car (exception-handler-stack)))

(define (%call-with-exception-handler-stack stack thunk)
  (%call-with-continuation-mark %handler-stack-mark-key stack thunk))

(define (with-exception-handler handler thunk)
  (if (not (procedure? handler))
      (error "with-exception-handler: expected procedure" handler))
  (if (not (procedure? thunk))
      (error "with-exception-handler: expected procedure" thunk))
  (%call-with-continuation-mark
   %handler-stack-mark-key
   (cons handler (exception-handler-stack))
   thunk))

(define (raise obj)
  (let ((hs (exception-handler-stack)))
    (if (null? hs)
        (##raise obj)
        (let ((h (car hs))
              (rest (cdr hs)))
          (%call-with-exception-handler-stack
           rest
           (lambda ()
             (h obj)
             (raise (%make-non-continuable-violation obj))))))))

(define (raise-continuable obj)
  (let ((hs (exception-handler-stack)))
    (if (null? hs)
        (##raise obj)
        (let ((h (car hs))
              (rest (cdr hs)))
          (%call-with-exception-handler-stack
           rest
           (lambda () (h obj)))))))

;;;----------------------------------------------------------------------------
;;; SRFI 226 `call-with-current-continuation`, `call/cc`, and `dynamic-wind`

(define (call-with-current-continuation proc)
  (call-with-non-composable-continuation proc %default-prompt-tag))

(define call/cc call-with-current-continuation)

(define (dynamic-wind before thunk after)
  (if (not (procedure? before))
      (error "dynamic-wind: expected procedure" before))
  (if (not (procedure? thunk))
      (error "dynamic-wind: expected procedure" thunk))
  (if (not (procedure? after))
      (error "dynamic-wind: expected procedure" after))
  (let ((ps (current-parameterization))
        (hs (exception-handler-stack)))
    (##dynamic-wind
     (lambda ()
       (%call-with-continuation-mark
        %parameterization-mark-key ps
        (lambda ()
          (%call-with-exception-handler-stack hs before))))
     thunk
     (lambda ()
       (%call-with-continuation-mark
        %parameterization-mark-key ps
        (lambda ()
          (%call-with-exception-handler-stack hs after)))))))

;;;----------------------------------------------------------------------------
;;; Initial Continuations (SRFI 226 §5.10)

;; Run `thunk` in a fresh initial continuation:
;; - Clean prompt stack containing a fresh `default-continuation-prompt-tag`
;; - Empty continuation marks & barriers
;; - Inherits caller's `current-parameterization` (installed at the fresh base)
;; - Uncaught exceptions abort and re-raise wrapped in `&uncaught-exception`
(define %initial-cont-abort-tag
  (make-continuation-prompt-tag 'initial-continuation))

(define (call-in-initial-continuation thunk)
  (if (not (procedure? thunk))
      (error "call-in-initial-continuation: expected procedure" thunk))
  (let* ((ps (current-parameterization))
         (cur-thr (##current-thread))
         (saved-tc (macro-thread-control-state cur-thr))
         (fresh-tc (%make-tc-state '() '() '() '() #f #f #f #f #f #f #f #f
                                   (make-vector 144 #f) 0 (%tc-current-satb-epoch)
                                   (make-vector 48 #f) 0
                                   (and (%tc-state? saved-tc) (%st-srfi-thread saved-tc))))
         (result-thunk #f))
    (##dynamic-wind
     (lambda ()
       (macro-thread-control-state-set! cur-thr fresh-tc))
     (lambda ()
       (set! result-thunk
         (call-with-continuation-prompt
          (lambda ()
            (%call-with-continuation-mark
             %parameterization-mark-key ps
             (lambda ()
               (%call-with-exception-handler-stack
                (list
                 (lambda (exc)
                   (abort-current-continuation
                    %initial-cont-abort-tag
                    (lambda ()
                      (lambda ()
                        (raise-continuable (make-uncaught-exception-condition exc)))))))
                (lambda ()
                  (call-with-continuation-prompt
                   (lambda ()
                     (call-with-values
                         thunk
                       (lambda vals
                         (lambda () (apply values vals)))))
                   %default-prompt-tag
                   (lambda (abort-thunk)
                     (call-with-values
                         (lambda ()
                           (call-with-continuation-prompt
                            abort-thunk
                            %default-prompt-tag))
                       (lambda vals
                         (lambda () (apply values vals)))))))))))
          %initial-cont-abort-tag
          (lambda (abort-thunk) (abort-thunk)))))
     (lambda ()
       (macro-thread-control-state-set! cur-thr saved-tc)))
    (result-thunk)))

;;;----------------------------------------------------------------------------
;;; Promises (SRFI 226 §5.11)

(define %force-mark-key (make-continuation-mark-key 'force))

(define-type %promise-content
  id: 8B1F3A70-9C24-4D6B-A5E1-226200000010
  constructor: %make-promise-content
  (done? %pc-done? %pc-done?-set!)
  (thunk %pc-thunk %pc-thunk-set!))

(define-type promise
  id: 8B1F3A70-9C24-4D6B-A5E1-226200000011
  opaque:
  constructor: %make-promise-obj
  predicate: promise?
  (content %promise-content %promise-content-set!)
  (mutex   %promise-mutex))

(define (%make-delayed-promise ps thunk)
  (%make-promise-obj
   (%make-promise-content
    #f
    (lambda ()
      (call-with-parameterization ps thunk)))
   (##make-mutex 'srfi226-promise)))

(define (make-promise . vals)
  (%make-promise-obj
   (%make-promise-content #t (lambda () (apply values vals)))
   (##make-mutex 'srfi226-promise)))

(define (force p)
  (if (not (promise? p))
      (error "force: expected promise" p))
  (let loop ()
    (let ((c (%promise-content p)))
      (if (%pc-done? c)
          ((%pc-thunk c))
          (call-with-immediate-continuation-mark
           %force-mark-key
           (lambda (k-iter)
             (if k-iter
                 (k-iter p)
                 (let* ((next-p #f)
                        (res-thunk
                         (call-with-current-continuation
                          (lambda (guard-k)
                            (with-exception-handler
                             (lambda (exc)
                               (call-in-continuation
                                guard-k
                                (lambda ()
                                  (lambda () (raise-continuable exc)))))
                             (lambda ()
                               (call-with-values
                                   (lambda ()
                                     (call-in-initial-continuation
                                      (lambda ()
                                        (%call-with-continuation-mark
                                         %force-mark-key
                                         (lambda (q) (set! next-p q))
                                         (%pc-thunk (%promise-content p))))))
                                 (lambda vals
                                   (lambda () (apply values vals)))))))))
                        (mtx (%promise-mutex p)))
                   (##mutex-lock! mtx)
                   (let ((cur (%promise-content p)))
                     (cond
                       ((%pc-done? cur)
                        (let ((th (%pc-thunk cur)))
                          (##mutex-unlock! mtx)
                          (th)))
                       (next-p
                        (let ((nc (%promise-content next-p)))
                          (%pc-thunk-set! cur (%pc-thunk nc))
                          (%pc-done?-set! cur (%pc-done? nc))
                          (%promise-content-set! next-p cur)
                          (##mutex-unlock! mtx)
                          (loop)))
                       (else
                        (%pc-done?-set! cur #t)
                        (%pc-thunk-set! cur res-thunk)
                        (##mutex-unlock! mtx)
                        (res-thunk))))))))))))

;;;============================================================================
