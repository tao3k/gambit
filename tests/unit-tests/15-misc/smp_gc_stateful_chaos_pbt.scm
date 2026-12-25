(include "#.scm")

(declare (standard-bindings)
         (extended-bindings)
         (block))

;;; Stateful Shadow-Oracle GC Chaos Property-Based Test (PBT) & LeanPOO
;;; S-Expression Attack-Trace Runtime Dispatcher.
;;;
;;; Exercises randomized multi-seed action streams across 4 concurrent domains
;;; + 1 Zero-GC Enclave worker while verifying 100% graph/checksum isomorphism
;;; against an independent pure-integer Shadow Oracle (no heap references held
;;; by the oracle) and runtime C Heap Verifier (`GAMBIT_GC_VERIFY=1`).

(define (make-chaos-prng seed)
  (let ((s (fxand seed #x3fffffff)))
    (lambda (bound)
      (set! s (fxand (fxwrap+ (fxwrap* s 1103515245) 12345) #x3fffffff))
      (fxmodulo s bound))))

;; Pure-integer deterministic payload checksum (independent of object addresses)
(define (u8vec-crc u len)
  (let loop ((i 0) (acc 216613626))
    (if (fx< i len)
        (loop (fx+ i 1)
              (fxand (fxwrap* (fxxor acc (u8vector-ref u i)) 16777619) #x1fffffff))
        acc)))

(define (make-seeded-u8 len seed)
  (let ((u (make-u8vector len 0)))
    (let loop ((i 0))
      (when (fx< i len)
        (u8vector-set! u i (fxand (fxwrap+ (fxwrap* i 31) seed) 255))
        (loop (fx+ i 1))))
    u))

;; Compiled zero-gc enclave heartbeat kernel run concurrently during GC chaos
(declare (zero-gc-sig (chaos-enclave-step s64vec fixnum -> fixnum)))
(define (chaos-enclave-step buf n)
  (declare (zero-gc) (not safe))
  (let loop ((i 0) (acc 0))
    (if (##fx< i n)
        (let ((v (##s64vector-ref buf (##fxand i 7))))
          (##s64vector-set! buf (##fxand i 7) (##fx+ v 1))
          (loop (##fx+ i 1) (##fxwrap+ acc (##fxand v 15))))
        acc)))

(define (run-chaos-enclave! buf n)
  (if (##subprocedure? chaos-enclave-step)
      (##with-zero-gc-region (lambda () (chaos-enclave-step buf n)))
      (chaos-enclave-step buf n)))

;; ============================================================================
;; 1. Stateful Shadow-Oracle Chaos Runner (One Full Seeded Campaign)
;; ============================================================================

(define (run-stateful-chaos-seed seed n-steps)
  (let* ((n-slots 128)
         (slots (make-vector n-slots #f))
         ;; Independent Shadow Oracle (pure fixnums / symbols only!)
         ;; kind: 'vec | 'u8 | 'still-u8 | 'still-vec | 'pair
         (o-kind (make-vector n-slots #f))
         (o-len  (make-vector n-slots 0))
         (o-crc  (make-vector n-slots 0))
         (o-tag  (make-vector n-slots 0))
         ;; Immutable snapshot of target object's (kind . tag) at edge creation time
         (o-ekind (make-vector n-slots #f))
         (o-etag  (make-vector n-slots 0))
         ;; Weak-value resurrection oracle
         (w-tbl  (make-table test: eq? weak-values: #t))
         (w-pin  (make-vector 32 #f))
         (w-kept (make-vector 32 #f))
         (orig-procs (##current-vm-processor-count))
         (max-procs (min 4 (max 1 (##cpu-count))))
         (stop-bg (box #f))
         (bg-err (box #f))
         (enclave-buf (##still-copy (make-s64vector 8 0)))
         (viol0 (vector-ref (##zero-gc-region-stats) 2))
         (rng (make-chaos-prng seed))
         (history (make-vector n-steps #f)))

    ;; Helper to populate slot `idx` and record exact Shadow Oracle metadata
    (define (install-slot! idx kind len tag edge-idx)
      (cond
       ((eq? kind 'u8)
        (let ((u (make-seeded-u8 len tag)))
          (vector-set! slots idx u)
          (vector-set! o-kind idx 'u8)
          (vector-set! o-len idx len)
          (vector-set! o-crc idx (u8vec-crc u len))
          (vector-set! o-tag idx tag)
          (vector-set! o-ekind idx #f)
          (vector-set! o-etag idx 0)))
       ((eq? kind 'still-u8)
        ;; Leaf still u8vector (> 64 KiB for genuine still allocation or ##still-copy)
        (let ((u (##still-copy (make-seeded-u8 len tag))))
          (vector-set! slots idx u)
          (vector-set! o-kind idx 'still-u8)
          (vector-set! o-len idx len)
          (vector-set! o-crc idx (u8vec-crc u len))
          (vector-set! o-tag idx tag)
          (vector-set! o-ekind idx #f)
          (vector-set! o-etag idx 0)))
       ((eq? kind 'vec)
        (let ((v (make-vector len tag)))
          (when (and (fx>= edge-idx 0) (fx> len 2))
            (vector-set! v 0 tag)
            (vector-set! v 1 (vector-ref slots edge-idx)))
          (vector-set! slots idx v)
          (vector-set! o-kind idx 'vec)
          (vector-set! o-len idx len)
          (vector-set! o-crc idx (fxand (fxwrap* tag len) #x1fffffff))
          (vector-set! o-tag idx tag)
          (vector-set! o-ekind idx (if (and (fx>= edge-idx 0) (fx> len 2)) (vector-ref o-kind edge-idx) #f))
          (vector-set! o-etag idx (if (and (fx>= edge-idx 0) (fx> len 2)) (vector-ref o-tag edge-idx) 0))))
       ((eq? kind 'still-vec)
        ;; Pointer-bearing still vector
        (let ((v (##still-copy (make-vector len tag))))
          (when (and (fx>= edge-idx 0) (fx> len 2))
            (vector-set! v 0 tag)
            (vector-set! v 1 (vector-ref slots edge-idx)))
          (vector-set! slots idx v)
          (vector-set! o-kind idx 'still-vec)
          (vector-set! o-len idx len)
          (vector-set! o-crc idx (fxand (fxwrap* tag len) #x1fffffff))
          (vector-set! o-tag idx tag)
          (vector-set! o-ekind idx (if (and (fx>= edge-idx 0) (fx> len 2)) (vector-ref o-kind edge-idx) #f))
          (vector-set! o-etag idx (if (and (fx>= edge-idx 0) (fx> len 2)) (vector-ref o-tag edge-idx) 0))))
       ((eq? kind 'pair)
        (let ((p (cons tag (if (fx>= edge-idx 0) (vector-ref slots edge-idx) tag))))
          (vector-set! slots idx p)
          (vector-set! o-kind idx 'pair)
          (vector-set! o-len idx 2)
          (vector-set! o-crc idx tag)
          (vector-set! o-tag idx tag)
          (vector-set! o-ekind idx (if (fx>= edge-idx 0) (vector-ref o-kind edge-idx) #f))
          (vector-set! o-etag idx (if (fx>= edge-idx 0) (vector-ref o-tag edge-idx) 0))))))

    ;; Verify an edge target retains its exact immutable type & leading tag
    (define (edge-intact? target ekind etag)
      (cond
       ((not ekind) #t)
       ((or (eq? ekind 'u8) (eq? ekind 'still-u8))
        (and (u8vector? target)
             (fx> (u8vector-length target) 0)
             (fx= (u8vector-ref target 0) (fxand etag 255))))
       ((or (eq? ekind 'vec) (eq? ekind 'still-vec))
        (and (vector? target)
             (fx> (vector-length target) 0)
             (fx= (vector-ref target 0) etag)))
       ((eq? ekind 'pair)
        (and (pair? target) (fx= (car target) etag)))
       (else #t)))

    ;; Full Shadow Oracle isomorphism check
    (define (audit-oracle! step-label)
      (let loop ((i 0))
        (when (fx< i n-slots)
          (let ((k (vector-ref o-kind i))
                (obj (vector-ref slots i))
                (elen (vector-ref o-len i))
                (ecrc (vector-ref o-crc i))
                (etag (vector-ref o-tag i))
                (ekind (vector-ref o-ekind i))
                (eetag (vector-ref o-etag i)))
            (cond
             ((or (eq? k 'u8) (eq? k 'still-u8))
              (unless (and (u8vector? obj)
                           (fx= (u8vector-length obj) elen)
                           (fx= (u8vec-crc obj elen) ecrc))
                (display "CHAOS_ORACLE_MISMATCH seed=") (display seed)
                (display " step=") (display step-label)
                (display " slot=") (display i) (display " kind=") (display k) (newline)
                (test-assert #f)))
             ((or (eq? k 'vec) (eq? k 'still-vec))
              (unless (and (vector? obj)
                           (fx= (vector-length obj) elen)
                           (or (fx= elen 0) (fx= (vector-ref obj 0) etag))
                           (or (not ekind) (edge-intact? (vector-ref obj 1) ekind eetag)))
                (display "CHAOS_ORACLE_MISMATCH seed=") (display seed)
                (display " step=") (display step-label)
                (display " slot=") (display i) (display " kind=") (display k) (newline)
                (test-assert #f)))
             ((eq? k 'pair)
              (unless (and (pair? obj)
                           (fx= (car obj) etag)
                           (if ekind
                               (edge-intact? (cdr obj) ekind eetag)
                               (fx= (cdr obj) etag)))
                (display "CHAOS_ORACLE_MISMATCH seed=") (display seed)
                (display " step=") (display step-label)
                (display " slot=") (display i) (display " kind=pair") (newline)
                (test-assert #f)))))
          (loop (fx+ i 1)))))

    ;; Initialize all 128 slots across diverse object shapes & promote baseline
    (let init ((i 0))
      (when (fx< i n-slots)
        (let ((r (fxmodulo i 5)))
          (cond
           ((fx= r 0) (install-slot! i 'u8 (fx+ 16 (rng 256)) (fx+ i 1) -1))
           ((fx= r 1) (install-slot! i 'vec (fx+ 4 (rng 64)) (fx+ i 100) -1))
           ((fx= r 2) (install-slot! i 'still-u8 (fx+ 64 (rng 512)) (fx+ i 200) -1))
           ((fx= r 3) (install-slot! i 'still-vec (fx+ 8 (rng 64)) (fx+ i 300) -1))
           (else      (install-slot! i 'pair 2 (fx+ i 400) -1))))
        (init (fx+ i 1))))
    (let init-w ((k 0))
      (when (fx< k 32)
        (let ((wv (vector 'w-chaos seed k)))
          (vector-set! w-pin k wv)
          (table-set! w-tbl k wv))
        (init-w (fx+ k 1))))
    (##gc)
    ;; Drop even weak pins so they race with concurrent SATB remark
    (let drop-w ((k 0))
      (when (fx< k 32)
        (when (fx= (fxmodulo k 2) 0)
          (vector-set! w-pin k #f))
        (drop-w (fx+ k 1))))

    (let* ((bg-churn
            (thread-start!
             (make-thread
              (lambda ()
                (with-exception-catcher
                 (lambda (e) (set-box! bg-err e) (set-box! stop-bg #t))
                 (lambda ()
                   (let ((lrng (make-chaos-prng (fx+ seed 17))))
                     (let loop ((k 0))
                       (when (and (not (unbox stop-bg)) (fx< k 400))
                         ;; Alternate tiny nursery churn, medium vectors, and full-span Eden bursts
                         (let ((mode (lrng 3)))
                           (cond
                            ((fx= mode 0)
                             (let sub ((j 0))
                               (when (fx< j 64)
                                 (cons j (make-vector 8 j))
                                 (sub (fx+ j 1)))))
                            ((fx= mode 1)
                             (let ((v (make-vector (fx+ 256 (lrng 1024)) k)))
                               (vector-set! v 0 (cons k mode))))
                            (else
                             ;; Burst large allocations spanning multiple 1 MiB msections
                             (let ((tmp (make-vector 40 #f)))
                               (let fill ((j 0))
                                 (when (fx< j 40)
                                   (vector-set! tmp j (make-vector 2000 j))
                                   (fill (fx+ j 1))))))))
                         (loop (fx+ k 1)))))))))))
           (bg-enclave
            (thread-start!
             (make-thread
              (lambda ()
                (with-exception-catcher
                 (lambda (e) (set-box! bg-err e) (set-box! stop-bg #t))
                 (lambda ()
                   (let loop ((k 0))
                     (when (and (not (unbox stop-bg)) (fx< k 200))
                       (run-chaos-enclave! enclave-buf 64)
                       (thread-yield!)
                       (loop (fx+ k 1))))))))))
           (bg-cont-weak
            (thread-start!
             (make-thread
              (lambda ()
                (with-exception-catcher
                 (lambda (e) (set-box! bg-err e) (set-box! stop-bg #t))
                 (lambda ()
                   (let ((lrng (make-chaos-prng (fx+ seed 31))))
                     (let loop ((k 0))
                       (when (and (not (unbox stop-bg)) (fx< k 120))
                         ;; Capture & invoke continuation across deep frames
                         (let ((r (call/cc
                                   (lambda (esc)
                                     (let deep ((d 16))
                                       (if (fx= d 0)
                                           (esc (list 'cont k))
                                           (cons d (deep (fx- d 1)))))))))
                           (test-eqv k (cadr r)))
                         ;; Attempt weak resurrection right during concurrent SATB
                         (let* ((wi (fx* (lrng 16) 2))
                                (v (table-ref w-tbl wi #f)))
                           (when (and v (not (vector-ref w-kept wi)))
                             (vector-set! w-kept wi v)))
                         (thread-yield!)
                         (loop (fx+ k 1))))))))))))

      ;; Foreground state-machine driver executing `n-steps` randomized graph/GC actions
      (let step ((t 0))
        (when (fx< t n-steps)
          (let ((act (rng 10))
                (idx (rng n-slots)))
            (vector-set! history t act)
            (cond
             ;; 0: Allocate fresh tiny/medium vector linked to another live slot
             ((fx= act 0)
              (let ((tgt (rng n-slots)))
                (install-slot! idx 'vec (fx+ 4 (rng 96)) (fx+ t 1000) tgt)))
             ;; 1: Allocate fresh u8vector
             ((fx= act 1)
              (install-slot! idx 'u8 (fx+ 16 (rng 512)) (fx+ t 2000) -1))
             ;; 2: Allocate leaf still u8vector (tests young_still_has_ptrs_ == 0!)
             ((fx= act 2)
              (install-slot! idx 'still-u8 (fx+ 128 (rng 1024)) (fx+ t 3000) -1))
             ;; 3: Allocate pointer-bearing still vector linked to live slot
             ((fx= act 3)
              (let ((tgt (rng n-slots)))
                (install-slot! idx 'still-vec (fx+ 8 (rng 128)) (fx+ t 4000) tgt)))
             ;; 4: Cross-generational mutation (overwrite mature/still slot with young/still target)
             ((fx= act 4)
              (let ((k (vector-ref o-kind idx))
                    (obj (vector-ref slots idx))
                    (tgt (rng n-slots)))
                (when (and (or (eq? k 'vec) (eq? k 'still-vec))
                           (fx> (vector-ref o-len idx) 2))
                  (vector-set! obj 1 (vector-ref slots tgt))
                  (vector-set! o-ekind idx (vector-ref o-kind tgt))
                  (vector-set! o-etag idx (vector-ref o-tag tgt)))))
             ;; 5: In-place shrink of vector or u8vector (updating Shadow Oracle)
             ((fx= act 5)
              (let ((k (vector-ref o-kind idx))
                    (obj (vector-ref slots idx))
                    (cur-len (vector-ref o-len idx)))
                (cond
                 ((and (eq? k 'u8) (fx> cur-len 12))
                  (let ((new-len (fx+ 4 (rng (fx- cur-len 4)))))
                    (##u8vector-shrink! obj new-len)
                    (vector-set! o-len idx new-len)
                    (vector-set! o-crc idx (u8vec-crc obj new-len))))
                 ((and (eq? k 'vec) (fx> cur-len 6))
                  (let ((new-len (fx+ 3 (rng (fx- cur-len 3)))))
                    (##vector-shrink! obj new-len)
                    (vector-set! o-len idx new-len))))))
             ;; 6: Allocate fresh pair linked to random live slot
             ((fx= act 6)
              (let ((tgt (rng n-slots)))
                (install-slot! idx 'pair 2 (fx+ t 5000) tgt)))
             ;; 7: Explicit minor-inducing burst (no ##gc)
             ((fx= act 7)
              (let burst ((b 0))
                (when (fx< b 32)
                  (make-vector 256 b)
                  (burst (fx+ b 1)))))
             ;; 8: Online live processor count resize (##cvmr)
             ((fx= act 8)
              (when (fx> max-procs 1)
                (##cvmr (if (fx= (fxmodulo t 2) 0) 2 max-procs))))
             ;; 9: Mid-campaign Shadow Oracle audit + occasional Full GC
             (else
              (audit-oracle! t)
              (when (fx= (fxmodulo t 3) 0)
                (##gc)))))
          (step (fx+ t 1))))

      (set-box! stop-bg #t)
      (thread-join! bg-churn)
      (thread-join! bg-enclave)
      (thread-join! bg-cont-weak))

    (when (fx> max-procs 1)
      (##cvmr orig-procs))

    ;; Assert zero background errors & zero Zero-GC enclave violations
    (test-eqv #f (unbox bg-err))
    (test-eqv viol0 (vector-ref (##zero-gc-region-stats) 2))

    ;; Verify all resurrected weak values stayed intact
    (let chk-w ((k 0))
      (when (fx< k 32)
        (let ((kv (vector-ref w-kept k)))
          (when kv
            (test-assert (vector? kv))
            (test-eqv 'w-chaos (vector-ref kv 0))
            (test-eqv seed (vector-ref kv 1))
            (test-eqv k (vector-ref kv 2))))
        (chk-w (fx+ k 1))))

    ;; Final Shadow Oracle audit before & after explicit Full GC
    (audit-oracle! 'pre-final-gc)
    (##gc)
    (audit-oracle! 'post-final-gc)))

;; ============================================================================
;; 2. LeanPOO `(attack-trace ...)` S-Expression Runtime Dispatcher
;; ============================================================================

(define (dispatch-leanpoo-sexpr-trace! trace-sexpr)
  (let* ((actions-clause (assq 'actions (cdr trace-sexpr)))
         (acts (if actions-clause (cadr actions-clause) '()))
         (anchor (make-vector 64 #f))
         (stills (make-vector 16 #f))
         (ebuf (##still-copy (make-s64vector 8 0)))
         (v0 (vector-ref (##zero-gc-region-stats) 2)))
    (let loop ((xs acts) (step 0))
      (when (pair? xs)
        (let ((sym (car xs)))
          (cond
           ((memq sym '(assignStackBeforeQuarantine fullEdenBurst triggerMinor))
            ;; Force full-span Eden burst + minor GC
            (let fill ((i 0))
              (when (fx< i 32)
                (vector-set! anchor i (make-vector 2048 i))
                (fill (fx+ i 1)))))
           ((memq sym '(sweepStill sweepMatureStill doubleSweepStill))
            (let fill ((i 0))
              (when (fx< i 16)
                (vector-set! stills i (##still-copy (make-u8vector 1024 (fxand i 255))))
                (fill (fx+ i 1))))
            (##gc))
           ((memq sym '(enterEnclave enclaveTick))
            (run-chaos-enclave! ebuf 32))
           (else
            ;; Generic mutator + cross-gen store + GC step
            (vector-set! anchor (fxmodulo step 64) (cons sym (make-vector 32 step)))
            (when (fx= (fxmodulo step 3) 0) (##gc)))))
        (loop (cdr xs) (fx+ step 1))))
    (##gc)
    (test-eqv v0 (vector-ref (##zero-gc-region-stats) 2))))

;; ============================================================================
;; 3. Run Multi-Seed Chaos Campaigns + LeanPOO Trace Replay
;; ============================================================================

(let* ((env-seed (getenv "GAMBIT_CHAOS_SEED" #f))
       (seeds (if env-seed
                  (list (or (string->number env-seed) 101))
                  '(101 202 303))))
  (for-each (lambda (sd) (run-stateful-chaos-seed sd 240)) seeds))

;; Replay built-in canonical LeanPOO S-expression traces AND any external
;; exported traces directory if `GAMBIT_ATTACK_TRACES_DIR` is provided.
(for-each
 dispatch-leanpoo-sexpr-trace!
 '((attack-trace (probe "unified-full-eden-stack-clobber") (length 3)
                 (actions (fullEdenBurst assignStackBeforeQuarantine triggerMinor)))
   (attack-trace (probe "unified-double-sweep-still-uaf") (length 3)
                 (actions (sweepStill doubleSweepStill enterEnclave)))))

(let ((tdir (getenv "GAMBIT_ATTACK_TRACES_DIR" #f)))
  (when (and tdir (file-exists? tdir))
    (let loop ((fs (directory-files tdir)) (replayed 0))
      (when (and (pair? fs) (fx< replayed 12))
        (let ((fn (car fs)))
          (if (and (fx> (string-length fn) 4)
                   (string=? (substring fn (fx- (string-length fn) 4) (string-length fn)) ".scm"))
              (let ((sexpr (call-with-input-file (path-expand fn tdir) read)))
                (when (and (pair? sexpr) (eq? (car sexpr) 'attack-trace))
                  (dispatch-leanpoo-sexpr-trace! sexpr))
                (loop (cdr fs) (fx+ replayed 1)))
              (loop (cdr fs) replayed)))))))
