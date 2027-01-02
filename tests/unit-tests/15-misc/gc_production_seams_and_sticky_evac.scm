;;; Adversarial UP Generational GC production bug-hunting test:
;;;   1. Sticky hot-card lease survival across Minor GC rounds + young-RHS safety.
;;;   2. Mature continuation frame mutation (___GC_STORE_SLOT_ALWAYS) targeting
;;;      sparse evacuated mature sections across EVAC_TRACKED -> MINOR_EVAC.
;;;   3. 100%-dead mature section sweep with prior sticky dirty cards & tracked
;;;      evacuation cohorts followed by Immix multi-hole reuse.
;;;   4. Multi-step ##vector-shrink! across 64-word card boundaries combined
;;;      with eq? weak hash tables and will resurrection chains.

(define (assert-eq got expected label)
  (if (not (equal? got expected))
      (error "gc_production_seams_and_sticky_evac failure" label got expected)))

;; 1. Sticky hot-card cross-Minor pre-warming and young target retention.
(define *hot-vec* (make-vector 128 #f))
;; Promote *hot-vec* to Mature generation.
(##gc)

(let loop-round ((r 0))
  (if (< r 10)
      (begin
        ;; Hit card 0 >= 8 times with fresh young pairs so sticky lease activates,
        ;; then allocate 2 MiB of ephemeral churn to trigger a Minor GC without (##gc).
        (let hit ((k 0))
          (if (< k 12)
              (begin
                (vector-set! *hot-vec* (modulo k 16) (cons r (+ r k 1000)))
                (hit (+ k 1)))))
        (let churn ((n 60000) (acc 0))
          (if (> n 0)
              (let ((tmp (make-vector 8 n)))
                (churn (- n 1) (+ acc (vector-ref tmp 0))))))
        (let check ((k 0))
          (if (< k 12)
              (let ((p (vector-ref *hot-vec* k)))
                (assert-eq (car p) r 'sticky-hot-car)
                (assert-eq (cdr p) (+ r k 1000) 'sticky-hot-cdr)
                (check (+ k 1)))))
        (loop-round (+ r 1)))))

;; 2 & 3. Sparse Immix EVAC_TRACKED + continuation frame mutation + 100%-dead sticky section sweep.
(define *cont-box-vec* (make-vector 64 #f))
(define *sparse-keepers* (make-vector 32 #f))
(define *dead-sticky-secs* (make-vector 16 #f))
(##gc)

;; Build 20 sparse sections (~3% live) including captured heap continuation frames,
;; plus 12 dense sections with sticky-card writes that will die 100%.
(let build-sec ((s 0))
  (if (< s 20)
      (begin
        (let ((captured #f))
          ;; Deep recursion forces continuation frames onto heap/promoted sections.
          (letrec ((deep
                    (lambda (d)
                      (if (= d 0)
                          (call-with-current-continuation
                           (lambda (k)
                             (set! captured k)
                             100))
                          (+ 1 (deep (- d 1)))))))
            (let ((res (deep 40)))
              (vector-set! *sparse-keepers* s (cons captured res))))
          ;; Fill ~900 KiB of dead padding around the surviving continuation.
          (let pad ((i 0) (hold '()))
            (if (< i 2400)
                (pad (+ i 1) (cons (make-vector 40 i) hold))
                ;; Force promotion into Mature via Minor churn.
                (let churn ((n 50000))
                  (if (> n 0)
                      (begin (cons n n) (churn (- n 1))))))))
        (build-sec (+ s 1)))))

(let build-dead ((d 0))
  (if (< d 12)
      (let ((v (make-vector 200 #f)))
        (vector-set! *dead-sticky-secs* d v)
        ;; Promote v and heat its card across 4 Minor cycles so it becomes sticky-dirty.
        (let heat-round ((hr 0))
          (if (< hr 4)
              (begin
                (let h ((j 0))
                  (if (< j 8)
                      (begin
                        (vector-set! v j (cons hr j))
                        (h (+ j 1)))))
                (let churn ((n 45000))
                  (if (> n 0)
                      (begin (make-vector 6 n) (churn (- n 1)))))
                (heat-round (+ hr 1)))))
        (build-dead (+ d 1)))))

;; Drop all 12 sticky-dirty sections at once and drive Major Mark+Sweep + EVAC_TRACKED
;; via allocation churn (without explicit (##gc) full compaction).
(let clear-dead ((d 0))
  (if (< d 12)
      (begin
        (vector-set! *dead-sticky-secs* d #f)
        (clear-dead (+ d 1)))))

;; Mutate *cont-box-vec* (pre-heating its card in wb_card_cache_) AND thread-switch /
;; re-store captured continuations across 30 Minor/Major/Evac cycles.
(let drive ((wave 0))
  (if (< wave 24)
      (begin
        ;; Warm card 0 of *cont-box-vec* with a young pair, then store sparse mature continuations
        ;; and exercise thread yield (___THREAD_SAVE -> ___GC_STORE_SLOT_ALWAYS).
        (vector-set! *cont-box-vec* 0 (cons wave wave))
        (let ((idx (modulo wave 20)))
          (vector-set! *cont-box-vec* (+ 1 (modulo wave 15))
                       (car (vector-ref *sparse-keepers* idx))))
        (thread-yield!)
        (let churn ((n 55000))
          (if (> n 0)
              (begin (make-vector 8 wave) (churn (- n 1)))))
        (drive (+ wave 1)))))

;; Invoke every surviving sparse continuation once to prove zero dangling ___sFRAME pointers!
(let verify-conts ((s 0))
  (if (< s 20)
      (let* (( cell (vector-ref *sparse-keepers* s))
             (k (car cell))
             (val (cdr cell)))
        (if (= val 140)
            (k 200))
        (let (( cell2 (vector-ref *sparse-keepers* s)))
          (assert-eq (cdr cell2) 240 'evac-continuation-resume))
        (verify-conts (+ s 1)))))

;; 4. Multi-step ##vector-shrink! across cards + weak eq? hash table + will resurrection.
(define *weak-tab* (make-table 'weak-keys: #t 'test: eq?))
(define *resurrected* '())

(let shrink-and-will ((iter 0))
  (if (< iter 12)
      (let ((big (make-vector 260 #f))
            (victim (vector 'victim iter (cons iter (* iter 7)))))
        (let fill ((i 0))
          (if (< i 260)
              (begin
                (vector-set! big i (cons iter i))
                (fill (+ i 1)))))
        (table-set! *weak-tab* victim (+ iter 500))
        (make-will victim
                   (lambda (obj)
                     (set! *resurrected* (cons obj *resurrected*))))
        ;; Promote both big and victim.
        (let churn ((n 50000))
          (if (> n 0)
              (begin (make-vector 6 n) (churn (- n 1)))))
        ;; Multi-step shrink across card 2 -> card 0!
        (##vector-shrink! big 131)
        (vector-set! big 130 (cons 'mid iter))
        (##vector-shrink! big 11)
        (vector-set! big 10 (cons 'final iter))
        ;; Drop strong local reference to `victim` while `big` survives one more round.
        (set! victim #f)
        (let churn2 ((n 60000))
          (if (> n 0)
              (begin (make-vector 6 n) (churn2 (- n 1)))))
        (assert-eq (vector-length big) 11 'shrunk-len)
        (assert-eq (vector-ref big 10) (cons 'final iter) 'shrunk-tail-slot)
        (shrink-and-will (+ iter 1)))))

(##gc)
;; Force final will execution poll.
(thread-sleep! 0.001)
(if (< (length *resurrected*) 6)
    (error "Expected resurrected wills to execute" (length *resurrected*)))
(for-each
 (lambda (obj)
   (let ((id (vector-ref obj 1)))
     (assert-eq (vector-ref obj 2) (cons id (* id 7)) 'resurrected-child-intact)
     (assert-eq (table-ref *weak-tab* obj #f) (+ id 500) 'resurrected-weak-key-intact)))
 *resurrected*)
