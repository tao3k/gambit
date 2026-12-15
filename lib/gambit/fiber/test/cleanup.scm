;;;============================================================================
;;; 13. Continuation-Safe Resource Cleanup (with-finally vs dynamic-wind across
;;;     fiber-yield, channel park/resume, algebraic effects, nursery abort)
;;;     + Heterogeneous Performance-Core Detection (fiber-performance-core-count)

(define-effect cleanup-step-eff)

;; 13a. with-finally across repeated fiber-yield + channel park/resume + multiple values
(let ((cleanup-count (make-atomic-fxbox 0))
      (mv-ok (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (let ((ch (make-fiber-channel 4)))
       (with-nursery
        (lambda (n)
          (let loop ((i 0))
            (if (fx< i 100)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (call-with-values
                      (lambda ()
                        (with-finally
                         (lambda ()
                           (fiber-yield)
                           (fiber-send! ch i)
                           (fiber-yield)
                           (values i (fx+ i 1)))
                         (lambda ()
                           (atomic-fxbox+/fetch! cleanup-count 1))))
                      (lambda (a b)
                        (if (and (fx= a i) (fx= b (fx+ i 1)))
                            (atomic-fxbox+/fetch! mv-ok 1)))))
                   n)
                  (loop (fx+ i 1)))))
          (fiber-spawn
           (lambda ()
             (let rloop ((k 0))
               (if (fx< k 100)
                   (begin (fiber-recv! ch) (rloop (fx+ k 1))))))
           n))))))
  (test-equal 100 (atomic-fxbox-ref cleanup-count))
  (test-equal 100 (atomic-fxbox-ref mv-ok)))

;; 13b. with-finally across non-tail algebraic effect perform/resume + fiber-yield
;;      MUST fire cleanup strictly once (no double-release on delimited continuation capture!)
(let ((wf-runs (make-atomic-fxbox 0))
      (res #f))
  (set! res
    (run-fibers
     (lambda ()
       (with-handler
         ((cleanup-step-eff (k x)
            (fiber-yield)
            (resume k (fx+ x 10))))
         (with-finally
          (lambda ()
            (let* ((a (perform cleanup-step-eff 1))
                   (_ (fiber-yield))
                   (b (perform cleanup-step-eff a)))
              b))
          (lambda ()
            (atomic-fxbox+/fetch! wf-runs 1)))))))
  (test-equal 21 res)
  (test-equal 1 (atomic-fxbox-ref wf-runs)))

;; 13c. with-finally on exception raise inside nursery child MUST run cleanup
;;      strictly once BEFORE with-nursery propagates the exception
(let ((wf-abort (make-atomic-fxbox 0))
      (caught #f))
  (with-exception-catcher
   (lambda (e) (set! caught e))
   (lambda ()
     (run-fibers
      (lambda ()
        (with-nursery
         (lambda (n)
           (fiber-spawn
            (lambda ()
              (with-finally
               (lambda ()
                 (fiber-yield)
                 (fiber-yield)
                 (raise 'wf-boom))
               (lambda ()
                 (atomic-fxbox+/fetch! wf-abort 1))))
            n)))))))
  (test-equal 'wf-boom caught)
  (test-equal 1 (atomic-fxbox-ref wf-abort)))

;; 13d. dynamic-wind across fiber-yield and channel park/resume MUST run after
;;      strictly once (no-winding fiber scheduler never double-triggers after)
(let ((dw-after (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (let ((c1 (make-fiber-channel 1))
           (c2 (make-fiber-channel 1)))
       (with-nursery
        (lambda (n)
          (fiber-spawn
           (lambda ()
             (dynamic-wind
               (lambda () #!void)
               (lambda ()
                 (let loop ((i 0))
                   (if (fx< i 20)
                       (begin
                         (fiber-yield)
                         (let ((v (fiber-recv! c1)))
                           (fiber-send! c2 (fx+ v 1)))
                         (loop (fx+ i 1))))))
               (lambda ()
                 (atomic-fxbox+/fetch! dw-after 1))))
           n)
          (fiber-spawn
           (lambda ()
             (let loop ((i 0))
               (if (fx< i 20)
                   (begin
                     (fiber-send! c1 i)
                     (fiber-recv! c2)
                     (loop (fx+ i 1))))))
           n))))))
  (test-equal 1 (atomic-fxbox-ref dw-after)))

;; 13e. fiber-performance-core-count returns a valid positive P-core count
(let ((pcores (fiber-performance-core-count)))
  (test-assert (and (fixnum? pcores)
                    (fx>= pcores 1)
                    (fx<= pcores (##current-vm-processor-count))))
  (test-equal pcores
    (run-fibers (lambda () (fiber-worker-count)) workers: pcores)))

;;;============================================================================
;;; Structured-Concurrency Nursery & with-finally Coherency Across Non-Local
;;; Control Escapes (abort-current-continuation, call/1cc, effect suspend/resume)

(let ()
  ;; 1. with-nursery escaped via abort-current-continuation MUST cancel children,
  ;;    join all children BEFORE the outer prompt handler runs, and seal nursery closed.
  (let ((pt (make-continuation-prompt-tag 'nursery-abort-pt))
        (leaked-n #f)
        (child-saw-cancel #f)
        (child-done #f)
        (handler-saw-done #f)
        (post-spawn-rejected #f))
    (let ((res
           (run-fibers
            (lambda ()
              (let ((r (call-with-continuation-prompt
                        (lambda ()
                          (with-nursery
                           (lambda (n)
                             (set! leaked-n n)
                             (fiber-spawn
                              (lambda ()
                                (fiber-yield)
                                (fiber-yield)
                                (set! child-saw-cancel (nursery-cancelled? n))
                                (set! child-done #t))
                              n)
                             (abort-current-continuation pt 'aborted-nursery))))
                        pt
                        (lambda (v)
                          (set! handler-saw-done child-done)
                          v))))
                (set! post-spawn-rejected
                  (with-exception-catcher
                   (lambda (e) #t)
                   (lambda () (fiber-spawn (lambda () #!void) leaked-n) #f)))
                r))
            workers: (max 2 (min 4 (##current-vm-processor-count))))))
      (test-equal 'aborted-nursery res)
      (test-equal #t child-done)
      (test-equal #t handler-saw-done)
      (test-equal #t child-saw-cancel)
      (test-equal #t (nursery-cancelled? leaked-n))
      (test-equal #t post-spawn-rejected)))

  ;; 2. with-nursery escaped via call/1cc cancels, joins, and seals closed.
  (let ((pt (make-continuation-prompt-tag 'nursery-1cc-pt))
        (leaked-n #f)
        (child-done #f)
        (child-saw-cancel #f))
    (let ((res
           (run-fibers
            (lambda ()
              (call-with-continuation-prompt
               (lambda ()
                 (call/1cc
                  (lambda (exit)
                    (with-nursery
                     (lambda (n)
                       (set! leaked-n n)
                       (fiber-spawn
                        (lambda ()
                          (fiber-yield)
                          (set! child-saw-cancel (nursery-cancelled? n))
                          (set! child-done #t))
                        n)
                       (exit 'exited-1cc))))
                  pt))
               pt))
            workers: (max 2 (min 4 (##current-vm-processor-count))))))
      (test-equal 'exited-1cc res)
      (test-equal #t child-done)
      (test-equal #t child-saw-cancel)
      (test-equal #t (nursery-cancelled? leaked-n))))

  ;; 3. Nested with-nursery escaped via outer abort tears down inner then outer.
  (let ((pt (make-continuation-prompt-tag 'nested-nursery-abort))
        (order '())
        (order-mut (make-atomic-fxbox 0))
        (inner-done #f)
        (outer-done #f))
    (let ((res
           (run-fibers
            (lambda ()
              (call-with-continuation-prompt
               (lambda ()
                 (with-nursery
                  (lambda (n-out)
                    (fiber-spawn
                     (lambda ()
                       (fiber-yield)
                       (fiber-yield)
                       (set! outer-done #t))
                     n-out)
                    (with-nursery
                     (lambda (n-in)
                       (fiber-spawn
                        (lambda ()
                          (fiber-yield)
                          (set! inner-done #t))
                        n-in)
                       (abort-current-continuation pt 'nested-abort))))))
               pt
               (lambda (v)
                 (set! order (list inner-done outer-done))
                 v)))
            workers: (max 2 (min 4 (##current-vm-processor-count))))))
      (test-equal 'nested-abort res)
      (test-equal '(#t #t) order)))

  ;; 4. Outer suspending algebraic effect perform/resume inside with-nursery keeps
  ;;    the nursery live and joins cleanly on exit (and still unwinds on later abort).
  (let ((e-ask (make-effect 'nursery-ask))
        (pt (make-continuation-prompt-tag 'nursery-eff-abort))
        (child-done #f))
    (let ((res
           (run-fibers
            (lambda ()
              (with-handler ((e-ask (k v) (resume k (fx+ v 10))))
                (with-nursery
                 (lambda (n)
                   (fiber-spawn
                    (lambda ()
                      (fiber-yield)
                      (set! child-done #t))
                    n)
                   (let ((x (perform e-ask 32)))
                     ;; Nursery must still be live after resume!
                     (test-equal #f (nursery-cancelled? n))
                     (fiber-spawn (lambda () (fiber-yield)) n)
                     x)))))
            workers: (max 2 (min 4 (##current-vm-processor-count))))))
      (test-equal 42 res)
      (test-equal #t child-done))
    ;; perform/resume followed by abort still cancels and joins!
    (let ((ab-done #f))
      (let ((res2
             (run-fibers
              (lambda ()
                (call-with-continuation-prompt
                 (lambda ()
                   (with-handler ((e-ask (k v) (resume k (fx+ v 1))))
                     (with-nursery
                      (lambda (n)
                        (fiber-spawn (lambda () (fiber-yield) (set! ab-done #t)) n)
                        (let ((x (perform e-ask 5)))
                          (abort-current-continuation pt x))))))
                 pt
                 (lambda (v) (list v ab-done))))
              workers: (max 2 (min 4 (##current-vm-processor-count))))))
        (test-equal '(6 #t) res2))))

  ;; 5. with-finally executes strictly once on abort-current-continuation & call/1cc,
  ;;    and zero times during fiber-yield or algebraic effect perform/resume suspension.
  (let ((pt (make-continuation-prompt-tag 'finally-abort-pt))
        (e-susp (make-effect 'finally-susp))
        (c1 0)
        (c2 0)
        (c3 0)
        (saw-mid #f))
    (test-equal 'ab1
      (call-with-continuation-prompt
       (lambda ()
         (with-finally
          (lambda () (abort-current-continuation pt 'ab1))
          (lambda () (set! c1 (fx+ c1 1)))))
       pt
       (lambda (v) v)))
    (test-equal 1 c1)

    (test-equal 'esc2
      (call-with-continuation-prompt
       (lambda ()
         (call/1cc
          (lambda (exit)
            (with-finally
             (lambda () (exit 'esc2))
             (lambda () (set! c2 (fx+ c2 1)))))
          pt))
       pt))
    (test-equal 1 c2)

    (test-equal 99
      (run-fibers
       (lambda ()
         (with-handler ((e-susp (k v)
                          (set! saw-mid c3)
                          (resume k (fx+ v 1))))
           (with-finally
            (lambda ()
              (fiber-yield)
              (let ((x (perform e-susp 98)))
                (fiber-yield)
                x))
            (lambda () (set! c3 (fx+ c3 1))))))
       workers: (max 2 (min 4 (##current-vm-processor-count)))))
    (test-equal 0 saw-mid)
    (test-equal 1 c3))

  ;; 6. Adaptive-P SMP torture: concurrent nursery aborts + with-finally aborts +
  ;;    buffered channel close/rx-fast race with ##gc.
  (let* ((p (max 2 (min 8 (##current-vm-processor-count))))
         (rounds 20)
         (ok (make-atomic-fxbox 0)))
    (run-fibers
     (lambda ()
       (with-nursery
        (lambda (top)
          (let tloop ((t 0))
            (if (fx< t p)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ((pt (make-continuation-prompt-tag 'smp-n-pt)))
                       (let rloop ((r 0) (good #t))
                         (if (fx< r rounds)
                             (let ((cdone #f)
                                   (fcount 0)
                                   (ch (make-fiber-channel 2)))
                               (let ((res
                                      (call-with-continuation-prompt
                                       (lambda ()
                                         (with-finally
                                          (lambda ()
                                            (with-nursery
                                             (lambda (n)
                                               (fiber-spawn
                                                (lambda ()
                                                  (fiber-yield)
                                                  (set! cdone #t))
                                                n)
                                               (fiber-spawn
                                                (lambda ()
                                                  (fiber-recv! ch))
                                                n)
                                               (fiber-spawn
                                                (lambda ()
                                                  (fiber-channel-close! ch))
                                                n)
                                               (abort-current-continuation pt r))))
                                          (lambda () (set! fcount (fx+ fcount 1)))))
                                       pt
                                       (lambda (v) (list v cdone fcount)))))
                                 (if (and (fx= t 0) (fx= (fxand r 7) 7)) (##gc))
                                 (rloop (fx+ r 1)
                                        (and good (equal? res (list r #t 1))))))
                             (if good (atomic-fxbox+/fetch! ok 1))))))
                   top)
                  (tloop (fx+ t 1))))))))
     workers: p)
    (test-equal p (atomic-fxbox-ref ok))))
