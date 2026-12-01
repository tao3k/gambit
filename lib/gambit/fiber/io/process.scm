;;;============================================================================

;;; File: "io/process.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Async Subprocess Execution (`posix_spawn` + `waitid(WNOWAIT)` + `fiber-fd-stream`)
;;;
;;; Spawns OS subprocesses safely in a multi-carrier SMP runtime without `fork()`:
;;;   - Uses `posix_spawn(3)` / `posix_spawnp(3)` with `FD_CLOEXEC` pipes so no
;;;     unrelated FDs leak into the child process.
;;;   - Wraps parent stdio ends in managed `fiber-fd-stream`s (`stdin`, `stdout`,
;;;     `stderr`), directly composable with `fiber-buf-reader`, `fiber-io-copy!`,
;;;     and `fiber-select`.
;;;   - Eliminates PID-reuse ABA on concurrent `fiber-process-kill!` vs exit:
;;;     the background reaper waits via `waitid(P_PID, pid, WEXITED | WNOWAIT)`
;;;     (keeping the zombie PID pinned in kernel), then acquires `proc->lock`,
;;;     transitions `state: RUNNING -> REAPED`, calls `waitpid(pid, WNOHANG)`
;;;     once, and releases the lock. `fiber-process-kill!` checks `state == RUNNING`
;;;     under `proc->lock` before calling `kill(2)`.

(define-type fiber-process
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000003E
  constructor: %make-fiber-process
  predicate: fiber-process?
  (pid       %fproc-pid)
  (stdin     %fproc-stdin)
  (stdout    %fproc-stdout)
  (stderr    %fproc-stderr)
  (lock      %fproc-lock)       ;; fxatom spinlock guarding state + kill vs reap
  (state     %fproc-state)      ;; fxatom: 0=RUNNING, 1=REAPED
  (wait-task %fproc-wait-task)) ;; fiber-task from fiber-spawn-blocking reaper

;; Pack a non-empty list or vector of strings into a NUL-separated u8vector.
(define (%io-pack-argv argv)
  (let* ((xs (cond
               ((vector? argv) (vector->list argv))
               ((list? argv) argv)
               (else (error "fiber-process-spawn: expected list or vector of strings" argv))))
         (argc (length xs)))
    (if (fx= argc 0)
        (error "fiber-process-spawn: argv must be non-empty" argv))
    (let* ((u8s (map (lambda (s)
                       (if (not (string? s))
                           (error "fiber-process-spawn: argv elements must be strings" s))
                       (string->utf8 s))
                     xs))
           (total (let lp ((ls u8s) (acc 0))
                    (if (null? ls)
                        acc
                        (lp (cdr ls) (fx+ acc (fx+ (u8vector-length (car ls)) 1))))))
           (buf (make-u8vector total 0)))
      (let lp ((ls u8s) (off 0))
        (if (pair? ls)
            (let* ((u (car ls))
                   (n (u8vector-length u)))
              (%io-c-u8-memmove! buf off u 0 n)
              (u8vector-set! buf (fx+ off n) 0)
              (lp (cdr ls) (fx+ off (fx+ n 1))))))
      (cons buf argc))))

(define (%io-resolve-signal sig)
  (cond
    ((fixnum? sig)
     (if (or (fx< sig 1) (fx> sig 64))
         (error "fiber-process-kill!: expected signal number 1..64" sig)
         sig))
    ((eq? sig 'term) 15)
    ((eq? sig 'kill) 9)
    ((eq? sig 'int) 2)
    ((eq? sig 'hup) 1)
    (else (error "fiber-process-kill!: expected signal fixnum or 'term/'kill/'int/'hup" sig))))

;; Spawn child process with async piped `stdin`/`stdout`/`stderr` (`fiber-fd-stream`).
;; Uses a kernel-event-driven exit watcher (`kqueue` EVFILT_PROC / `pidfd_open`)
;; integrated into the fiber I/O reactor (zero blocking syscalls, zero carrier stalls
;; even on `workers: 1`), plus locked `waitpid(WNOHANG)` reap for PID-reuse ABA immunity.
(define (fiber-process-spawn argv)
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (packed (%io-pack-argv argv))
         (out (make-s32vector 4 -1))
         (rc (%io-c-process-spawn (car packed) (cdr packed) out)))
    (if (fx< rc 0)
        (error "fiber-process-spawn: posix_spawn failed" argv (fx- 0 rc)))
    (let* ((pid (s32vector-ref out 0))
           (in-s (make-fiber-fd-stream (s32vector-ref out 1) 'write))
           (out-s (make-fiber-fd-stream (s32vector-ref out 2) 'read))
           (err-s (make-fiber-fd-stream (s32vector-ref out 3) 'read))
           (wfd (%io-c-process-watch-open pid))
           (lock (%make-fxatom 0))
           (state (%make-fxatom 0))
           (wtask (%new-fiber-task)))
      (if (fx>= wfd 0)
          (%io-prearm-fd-mask! sched wfd 1))
      (fiber-spawn
       (lambda ()
         (with-finally
          (lambda ()
            ;; Event-driven wait until child enters ZOMBIE (still unreaped!)
            ;; Once NOTE_EXIT fires on `wfd`, never re-park on the spent one-shot edge;
            ;; spin-yield briefly while XNU finishes exit1() -> SZOMB transition.
            (if (fx>= wfd 0)
                (let lp ((fired? #f))
                  (let ((seen-gen (%io-peek-gen-acq sched wfd #f))
                        (ex (%io-c-process-peek-exited pid)))
                    (if (fx= ex 0)
                        (if (or fired? (%io-c-process-watch-fired? wfd))
                            (begin
                              (fiber-sleep! 0.0005)
                              (lp #t))
                            (begin
                              (%io-wait-fd-edge! sched wfd #f seen-gen #f #f)
                              (lp #f))))))
                (if (fx= wfd -1)
                    (let lp ((delay 0.001))
                      (if (fx= (%io-c-process-peek-exited pid) 0)
                          (begin
                            (fiber-sleep! delay)
                            (lp (min 0.01 (* delay 2.0))))))))
            ;; Acquire proc->lock, mark REAPED, reap zombie ONCE via waitpid(WNOHANG)
            (%spin-lock! lock)
            (let ((code (if (fx= (%fxatom-load-rlx state) 0)
                            (begin
                              (%fxatom-set-seq! state 1)
                              (%io-c-process-reap-nohang pid))
                            0)))
              (%spin-unlock! lock)
              (%ftask-complete! wtask 1 code)))
          (lambda ()
            (if (fx>= wfd 0)
                (%io-close-fd! sched wfd))))))
      (%make-fiber-process pid in-s out-s err-s lock state wtask))))

(define (fiber-process-pid proc)
  (if (not (fiber-process? proc))
      (error "fiber-process-pid: expected fiber-process" proc))
  (%fproc-pid proc))

(define (fiber-process-stdin proc)
  (if (not (fiber-process? proc))
      (error "fiber-process-stdin: expected fiber-process" proc))
  (%fproc-stdin proc))

(define (fiber-process-stdout proc)
  (if (not (fiber-process? proc))
      (error "fiber-process-stdout: expected fiber-process" proc))
  (%fproc-stdout proc))

(define (fiber-process-stderr proc)
  (if (not (fiber-process? proc))
      (error "fiber-process-stderr: expected fiber-process" proc))
  (%fproc-stderr proc))

(define (fiber-process-exited? proc)
  (if (not (fiber-process? proc))
      (error "fiber-process-exited?: expected fiber-process" proc))
  (fiber-task-done? (%fproc-wait-task proc)))

(define (fiber-process-try-wait! proc #!optional (not-ready #f))
  (if (not (fiber-process? proc))
      (error "fiber-process-try-wait!: expected fiber-process" proc))
  (fiber-try-await (%fproc-wait-task proc) not-ready))

;; Await process exit without blocking any carrier thread.
;; Returns exit code >= 0 (or negative `-signal` if terminated by signal), or `timeout-val`.
(define (fiber-process-wait! proc #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-process? proc))
      (error "fiber-process-wait!: expected fiber-process" proc))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-process-wait!: expected non-negative real timeout or #f" timeout-secs))
  (if timeout-secs
      (fiber-await-timeout (%fproc-wait-task proc) timeout-secs timeout-val)
      (fiber-await (%fproc-wait-task proc))))

;; PID-reuse ABA-safe signal delivery: executes `kill(pid, sig)` ONLY while
;; holding `proc->lock` with `state == RUNNING` (before `waitpid` can reap `pid`).
;; Returns #t if signal was delivered, #f if process was already reaped.
(define (fiber-process-kill! proc #!optional (sig 'term))
  (if (not (fiber-process? proc))
      (error "fiber-process-kill!: expected fiber-process" proc))
  (let* ((signum (%io-resolve-signal sig))
         (lock (%fproc-lock proc))
         (state (%fproc-state proc))
         (sent? #f))
    (%spin-lock! lock)
    (if (fx= (%fxatom-load-rlx state) 0)
        (set! sent? (fx= (%io-c-process-kill! (%fproc-pid proc) signum) 0)))
    (%spin-unlock! lock)
    sent?))

;; Structured process scope: guarantees all 3 stdio `fiber-fd-stream`s are closed
;; and the child is terminated & reaped on scope exit (zero FD or zombie leaks).
(define (with-fiber-process argv proc)
  (if (not (procedure? proc))
      (error "with-fiber-process: expected procedure" proc))
  (let ((p (fiber-process-spawn argv)))
    (with-finally
     (lambda () (proc p))
     (lambda ()
       (fiber-fd-stream-close! (%fproc-stdin p))
       (fiber-fd-stream-close! (%fproc-stdout p))
       (fiber-fd-stream-close! (%fproc-stderr p))
       (if (not (fiber-process-exited? p))
           (begin
             (fiber-process-kill! p 'kill)
             (fiber-process-wait! p)))))))

;;;============================================================================
