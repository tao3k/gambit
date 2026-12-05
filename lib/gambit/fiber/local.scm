;;;============================================================================

;;; File: "local.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Inherited Fiber-Local Structured Context & Implicit Cancellation Scopes
;;;
;;; Built directly atop SRFI-226 continuation marks and the scheduler's
;;; parallel dynamic-context propagation (`%tc-capture-parallel-ctx`):
;;;   - Zero cost when unused (0 bytes allocated on hot `fiber-spawn` path).
;;;   - Automatically survives fiber suspension, parking, and cross-core
;;;     work-stealing migration across all SMP workers.
;;;   - Automatically inherits immutable snapshots across `fiber-spawn`,
;;;     `fiber-async`, `fiber-join-all`, `fiber-race`, `fiber-map`, and
;;;     `fiber-join-set-spawn!` with complete shadow isolation between siblings.

;; Structured cancellation exception raised by `fiber-check-cancelled!` and
;; `fiber-await` on an aborted `fiber-task`.
(define-type fiber-cancelled-exception
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000034
  constructor: %make-fiber-cancelled-exception
  predicate: fiber-cancelled-exception?
  (reason fiber-cancelled-exception-reason))

(define (make-fiber-cancelled-exception #!optional (reason 'cancelled))
  (%make-fiber-cancelled-exception reason))

;; Typed fiber-local key with optional default value
(define-type fiber-local
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000035
  constructor: %make-fiber-local
  predicate: fiber-local?
  (default %flocal-default))

(define (make-fiber-local #!optional (default #f))
  (%make-fiber-local default))

;; Private mark key & sentinel (cannot collide with user keys or values)
(define %FLOCAL-MARK-KEY (list 'gambit-fiber-locals))
(define %FLOCAL-UNBOUND (list 'gambit-fiber-local-unbound))
(define %FCANCEL-LOCAL-KEY (%make-fiber-local #f))

(define (%flocal-scan-marks ms)
  (let loop ((fs ms))
    (if (null? fs)
        '()
        (let ((al (cdar fs)))
          (if (and (pair? al) (eq? (caar al) %FLOCAL-MARK-KEY))
              (cdar al)
              (let ((entry (and (pair? al) (assq %FLOCAL-MARK-KEY (cdr al)))))
                (if entry (cdr entry) (loop (cdr fs)))))))))

(define (%flocal-current-env)
  (let ((tc (%get-tc)))
    (if (not tc)
        '()
        (let ((ms (%tc-marks-fast tc)))
          (if (null? ms)
              '()
              (let ((mc (%tc-mc-fast tc)))
                (if (or (null? mc)
                        (and (eq? (%pf-kind-fast (car mc)) 'unwind-guard)
                             (null? (cdr mc))))
                    (%flocal-scan-marks ms)
                    (continuation-mark-set-first #f %FLOCAL-MARK-KEY '()))))))))

(define (%flocal-current-cancel-token-fast)
  (let ((env (%flocal-current-env)))
    (if (null? env)
        #f
        (let ((pair (assq %FCANCEL-LOCAL-KEY env)))
          (if pair (cdr pair) #f)))))

(define (fiber-local-ref key #!optional (default-override %FLOCAL-UNBOUND))
  (if (not (fiber-local? key))
      (error "fiber-local-ref: expected fiber-local" key))
  (let* ((env (%flocal-current-env))
         (pair (if (null? env) #f (assq key env))))
    (cond
      (pair (cdr pair))
      ((not (eq? default-override %FLOCAL-UNBOUND)) default-override)
      (else (%flocal-default key)))))

(define (with-fiber-local key val thunk)
  (if (not (fiber-local? key))
      (error "with-fiber-local: expected fiber-local" key))
  (if (not (procedure? thunk))
      (error "with-fiber-local: expected procedure" thunk))
  (let ((env (cons (cons key val) (%flocal-current-env))))
    (%call-with-continuation-mark %FLOCAL-MARK-KEY env thunk)))

;; Implicit inherited cancellation context helpers
(define (fiber-current-cancel-token)
  (%flocal-current-cancel-token-fast))

(define (fiber-cancelled?)
  (let ((tok (%flocal-current-cancel-token-fast)))
    (if (fiber-cancel-token? tok)
        (fiber-cancel-token-cancelled? tok)
        #f)))

(define (fiber-check-cancelled! #!optional (reason 'cancelled))
  (if (fiber-cancelled?)
      (raise (make-fiber-cancelled-exception reason)))
  #!void)

;; Creates a scoped `fiber-cancel-token` (automatically linked as a child of
;; `parent` when `parent` is a `fiber-cancel-token`), binds it as the active
;; fiber-local cancel token, and invokes `(proc tok)`.
(define (with-fiber-cancel-scope proc #!optional (parent %FLOCAL-UNBOUND))
  (if (not (procedure? proc))
      (error "with-fiber-cancel-scope: expected procedure" proc))
  (let* ((par (if (eq? parent %FLOCAL-UNBOUND)
                  (%flocal-current-cancel-token-fast)
                  parent))
         (tok (cond
                ((not par) (make-fiber-cancel-token))
                ((fiber-cancel-token? par) (fiber-cancel-token-child par))
                (else (error "with-fiber-cancel-scope: expected fiber-cancel-token or #f" par)))))
    (if (fiber-cancel-token? par)
        (with-finally
         (lambda ()
           (%call-with-continuation-mark
            %FLOCAL-MARK-KEY
            (cons (cons %FCANCEL-LOCAL-KEY tok) (%flocal-current-env))
            (lambda () (proc tok))))
         (lambda () (%fctok-detach-child! par tok)))
        (%call-with-continuation-mark
         %FLOCAL-MARK-KEY
         (cons (cons %FCANCEL-LOCAL-KEY tok) (%flocal-current-env))
         (lambda () (proc tok))))))

;; Interruptible sleep: returns #t if `seconds` elapsed normally, or #f
;; immediately when `tok` (defaults to `(fiber-current-cancel-token)`) cancels.
(define (fiber-sleep-cancelable! seconds #!optional (tok %FLOCAL-UNBOUND))
  (if (or (not (real? seconds)) (< seconds 0))
      (error "fiber-sleep-cancelable!: expected non-negative real seconds" seconds))
  (let ((ct (if (eq? tok %FLOCAL-UNBOUND)
                (fiber-current-cancel-token)
                tok)))
    (if (and ct (not (fiber-cancel-token? ct)))
        (error "fiber-sleep-cancelable!: expected fiber-cancel-token or #f" ct))
    (cond
      ((not ct)
       (fiber-sleep! seconds)
       #t)
      ((fiber-cancel-token-cancelled? ct) #f)
      ((= seconds 0)
       (fiber-yield)
       (not (fiber-cancel-token-cancelled? ct)))
      (else
       (fiber-select
         (biased:)
         (recv: ct (_) #f)
         (timeout: seconds #t))))))

;; Interruptible task await: awaits `task` or raises `fiber-cancelled-exception`
;; immediately when `tok` (defaults to `(fiber-current-cancel-token)`) cancels.
(define (fiber-await-cancelable task #!optional (tok %FLOCAL-UNBOUND))
  (if (not (fiber-task? task))
      (error "fiber-await-cancelable: expected fiber-task" task))
  (let ((ct (if (eq? tok %FLOCAL-UNBOUND)
                (fiber-current-cancel-token)
                tok)))
    (if (and ct (not (fiber-cancel-token? ct)))
        (error "fiber-await-cancelable: expected fiber-cancel-token or #f" ct))
    (cond
      ((not ct)
       (fiber-await task))
      ((fiber-cancel-token-cancelled? ct)
       (raise (make-fiber-cancelled-exception 'cancelled)))
      (else
       (fiber-select
         (biased:)
         (recv: ct (_) (raise (make-fiber-cancelled-exception 'cancelled)))
         (recv: task (v) v))))))

;;;============================================================================
