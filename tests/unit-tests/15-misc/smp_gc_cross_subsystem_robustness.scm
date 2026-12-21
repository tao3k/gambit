;; Cross-subsystem GC & VM-resize adversarial robustness test:
;;   1. Bug-A: Young movable & young still weak hash tables created and populated
;;      with mature targets mid-concurrent-SATB (targeting Zero-STW Remark Skip).
;;   2. Bug-B: Parallel STW on-demand splicing with aggressive live-set ramp
;;      forcing ___msections header reallocation alongside Immix hole promotion.
;;   3. Bug-C: Mature still objects allocated and promoted across Minor GCs
;;      during CONCURRENT_MARK, then dropped and reclaimed cleanly (verifying
;;      still_major_bits_clean_ never leaks dead stills or trips VERIFY=2).
;;   4. Bug-D + Bug-E: Online ##cvmr grow/shrink (4->1->4->2->6->1->4) fired
;;      concurrently inside active CONCURRENT_MARK / CONCURRENT_SWEEP with live
;;      Beltway Survivor objects, mature stills, weak tables, and wills.

(include "#.scm")

(define (make-mature-payload tag)
  (let ((v (make-vector 200 tag)))
    (vector-set! v 0 (cons tag (make-u8vector 64 (modulo tag 251))))
    v))

;; ---------------------------------------------------------------------------
;; Test 1: Bug-A — Fresh young movable & young-still weak tables during async
;;         concurrent SATB cycles (must never dangle after sweep).
;; ---------------------------------------------------------------------------
(define (test-young-weak-tables-under-concurrent-major)
  (let ((mature-anchor (make-vector 2500 #f)))
    ;; Build a mature heap large enough to trigger concurrent SATB cycles.
    (let loop ((i 0))
      (when (< i 2500)
        (vector-set! mature-anchor i (make-mature-payload i))
        (loop (+ i 1))))
    ;; Repeatedly create fresh young weak-key & weak-value tables AND large
    ;; still weak tables pointing at mature objects that are then dropped,
    ;; while mutator threads churn young memory to drive IM_SYNC/MARK/RM_SYNC/SWEEP.
    (let ((done-m (make-mutex))
          (done #f)
          (weak-holders (make-vector 24 #f)))
      (let ((is-done? (lambda ()
                        (mutex-lock! done-m)
                        (let ((r done))
                          (mutex-unlock! done-m)
                          r)))
            (set-done! (lambda ()
                         (mutex-lock! done-m)
                         (set! done #t)
                         (mutex-unlock! done-m))))
        (let ((churner
               (thread-start!
                (make-thread
                 (lambda ()
                   (let loop ((n 0))
                     (when (not (is-done?))
                       (let ((tmp (make-vector 64 n)))
                         (vector-set! tmp 0 (cons n tmp)))
                       (when (= (modulo n 500) 0) (thread-yield!))
                       (loop (+ n 1)))))))))
          (let outer ((round 0))
            (when (< round 12)
              (let ((wt-k (make-table test: eq? weak-keys: #t))
                    (wt-v (make-table test: eq? weak-values: #t))
                    (wt-big (make-table test: eq? weak-keys: #t size: 1200)))
                (let fill ((j 0))
                  (when (< j 64)
                    (let* ((idx (modulo (+ (* round 64) j) 2500))
                           (obj (vector-ref mature-anchor idx)))
                      (when obj
                        (table-set! wt-k obj j)
                        (table-set! wt-v j obj)
                        (table-set! wt-big obj j)
                        ;; Drop half of the mature targets so concurrent sweep reclaims them.
                        (when (= (modulo j 2) 0)
                          (vector-set! mature-anchor idx #f))))
                    (fill (+ j 1))))
                (vector-set! weak-holders (modulo round 24) (list wt-k wt-v wt-big))
                ;; Verify all surviving entries remain structurally valid Scheme objects.
                (table-for-each
                 (lambda (k v)
                   (test-assert (vector? k))
                   (test-assert (fixnum? v)))
                 wt-k)
                (table-for-each
                 (lambda (k v)
                   (test-assert (fixnum? k))
                   (test-assert (vector? v)))
                 wt-v)
                (table-for-each
                 (lambda (k v)
                   (test-assert (vector? k))
                   (test-assert (fixnum? v)))
                 wt-big))
              (thread-yield!)
              (outer (+ round 1))))
          (set-done!)
          (thread-join! churner))))))

;; ---------------------------------------------------------------------------
;; Test 2: Bug-B — Parallel STW on-demand splicing + ___msections reallocation
;;         combined with Immix holes & multi-core allocation ramp.
;; ---------------------------------------------------------------------------
(define (test-parallel-ondemand-splice-ramp)
  (let ((holders (make-vector 4 #f)))
    (let ((threads
           (let mk ((t 0) (acc '()))
             (if (= t 4)
                 acc
                 (mk (+ t 1)
                     (cons
                      (thread-start!
                       (make-thread
                        (lambda ()
                          (let ((v (make-vector 3000 #f)))
                            (let loop ((i 0))
                              (when (< i 3000)
                                (let ((chunk (make-vector 40 (+ t i))))
                                  (vector-set! chunk 0 (cons t i))
                                  (vector-set! v i chunk))
                                (when (= (modulo i 3) 0)
                                  (vector-set! v (quotient i 3) #f))
                                (loop (+ i 1))))
                            (vector-set! holders t v)))))
                      acc))))))
      (for-each thread-join! threads))
    ;; Verify every surviving slot is intact after parallel splice + Immix hole reuse.
    (let check-t ((t 0))
      (when (< t 4)
        (let ((v (vector-ref holders t)))
          (let check-i ((i 1000))
            (when (< i 3000)
              (let ((c (vector-ref v i)))
                (when c
                  (test-assert (= (car (vector-ref c 0)) t))
                  (test-assert (= (cdr (vector-ref c 0)) i))))
              (check-i (+ i 1)))))
        (check-t (+ t 1))))))

;; ---------------------------------------------------------------------------
;; Test 3: Bug-C — Mature still objects promoted across Minor GCs mid-Major
;;         must clear ___STILL_MAJOR_MARK_BIT cleanly and trigger wills on drop.
;; ---------------------------------------------------------------------------
(define (test-still-major-bits-clean-across-minor-and-major)
  (let* ((fired-m (make-mutex))
         (fired 0)
         ;; Define action outside `(let ((sv ...)) ...)` so interpreted gsi
         ;; closures never capture `sv` and pin the testator alive!
         (on-fire (lambda (x)
                    (mutex-lock! fired-m)
                    (set! fired (+ fired 1))
                    (mutex-unlock! fired-m)))
         (still-ring (make-vector 80 #f))
         (wills '()))
    (let loop ((i 0))
      (when (< i 80)
        ;; 4096-element vector exceeds still threshold -> allocated as ___STILL.
        (let ((sv (make-vector 4096 i)))
          (vector-set! sv 0 (cons 'still i))
          (vector-set! still-ring i sv)
          (set! wills (cons (make-will sv on-fire) wills)))
        ;; Interleave young churn to trigger Minor GCs while mature stills exist.
        (let churn ((c 0))
          (when (< c 600)
            (make-vector 16 c)
            (churn (+ c 1))))
        (loop (+ i 1))))
    ;; Drop all 80 mature stills and drive GC rounds; VERIFY=2 asserts
    ;; still_major_bits_clean_ == 1 => zero stale ___STILL_MAJOR_MARK_BITs.
    (vector-fill! still-ring #f)
    (let gc-loop ((k 0))
      (when (< k 4)
        (##gc)
        (thread-sleep! 0.01)
        (let churn ((c 0))
          (when (< c 2000)
            (make-vector 24 c)
            (churn (+ c 1))))
        (gc-loop (+ k 1))))
    (let wait ((w 0))
      (mutex-lock! fired-m)
      (let ((cur fired))
        (mutex-unlock! fired-m)
        (when (and (= cur 0) (< w 20))
          (thread-sleep! 0.01)
          (wait (+ w 1)))))
    (mutex-lock! fired-m)
    (let ((final-fired fired))
      (mutex-unlock! fired-m)
      (test-assert (> final-fired 0)))))

;; ---------------------------------------------------------------------------
;; Test 4: Bug-D + Bug-E — Online ##cvmr 4->1->4->2->6->1->4 mid-concurrent-Major
;;         with Beltway Survivor objects, mature stills pointing into Survivor,
;;         and weak tables.
;; ---------------------------------------------------------------------------
(define (test-vm-resize-mid-major-and-shrink-remset)
  (let ((still-to-surv (make-vector 2500 #f))
        (seq '(4 1 4 2 6 1 4)))
    (for-each
     (lambda (target-n)
       ;; Populate Survivor + mature still -> young/Survivor edges on multiple cores.
       (let ((workers
              (let mk ((k 0) (acc '()))
                (if (= k 3)
                    acc
                    (mk (+ k 1)
                        (cons
                         (thread-start!
                          (make-thread
                           (lambda ()
                             (let loop ((i 0))
                               (when (< i 400)
                                 (let ((fresh (cons k i))
                                       (idx (modulo (+ (* k 400) i) 2500)))
                                   (vector-set! still-to-surv idx fresh))
                                 (loop (+ i 1)))))))
                         acc))))))
         (for-each thread-join! workers))
       ;; Resize VM online (may land mid-CONCURRENT_MARK / CONCURRENT_SWEEP).
       (##cvmr target-n)
       ;; Trigger Minor GC right after shrink/grow to validate transferred remset
       ;; (local_young_escaped_, still_surv_retained_, still_bloom_lo_/hi_).
       (let churn ((c 0))
         (when (< c 4000)
           (make-vector 20 c)
           (churn (+ c 1))))
       ;; Verify every still->young/Survivor slot survived intact!
       (let chk ((i 0))
         (when (< i 1200)
           (let ((p (vector-ref still-to-surv i)))
             (when p
               (test-assert (pair? p))
               (test-assert (fixnum? (car p)))
               (test-assert (fixnum? (cdr p)))))
           (chk (+ i 1)))))
     seq)))

(test-young-weak-tables-under-concurrent-major)
(test-parallel-ondemand-splice-ramp)
(test-still-major-bits-clean-across-minor-and-major)
(test-vm-resize-mid-major-and-shrink-remset)
