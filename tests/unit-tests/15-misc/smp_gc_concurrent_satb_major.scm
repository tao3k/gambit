(include "#.scm")

;;; Adversarial unit tests for Concurrent Yuasa SATB Major GC.
;;; Deliberately avoids calling (##gc) before assertions so Concurrent SATB
;;; Initial-Mark, cooperative mark slices, 4-barrier STW Remark, weak-table
;;; atomic clearing before sweep, and non-moving Immix sweep are genuinely
;;; exercised and kill real-code mutants (dropping SATB or weak-table clear).

(define (churn-nursery! rounds)
  (let loop ((i 0) (acc 0))
    (if (fx< i rounds)
        (let ((v (make-vector 64 i)))
          (loop (fx+ i 1) (fx+ acc (vector-ref v 0))))
        acc)))

;; Allocate `n-blocks` mature-promoted blocks across Minor GCs so
;; nb_msections_mature_ climbs steadily past major_trigger_mature_sections_
;; (triggering Concurrent SATB Initial Mark -> Concurrent Mark -> Remark -> Sweep).
(define (push-mature-pressure! n-blocks block-words)
  (let ((holder (make-vector n-blocks #f)))
    (let loop ((i 0))
      (when (fx< i n-blocks)
        (vector-set! holder i (make-vector block-words i))
        (when (fx= (fxmodulo i 20) 0)
          (churn-nursery! 300))
        (loop (fx+ i 1))))
    (vector-length holder)))

;;; 1. Establish a small mature baseline via one initial (##gc) so
;;;    major_trigger_mature_sections_ == 8, then verify:
;;;    (a) Weak hash table dead mature entries are cleared strictly by
;;;        Concurrent SATB STW Remark (WITHOUT calling (##gc)!);
;;;    (b) A weak value resurrected mid-cycle via table-ref survives intact;
;;;    (c) A dead mature will testator fires via STW Remark (WITHOUT (##gc)!);
;;;    (d) Classic Yuasa SATB pointer transfer from a deep unvisited mature
;;;        chain into an already-black root container survives Remark + Sweep.
(let* ((black-dest (make-vector 2000 #f))
       (deep-src-head #f)
       (wv-tbl (make-table test: eq? weak-values: #t))
       (wk-tbl (make-table test: eq? weak-keys: #t))
       (dead-k-box (box (list 'dead-weak-key 101)))
       (dead-v-box (box (list 'dead-weak-val 202)))
       (interleaved (make-vector 400 #f))
       (resurrected-vec (make-vector 200 #f))
       (resurrected-seen (make-vector 200 #f))
       ;; Already-black mature holders for mature-still dirty-mark-bit &
       ;; post-snapshot young-still black-allocation tests during CONCURRENT_MARK.
       (still-holder (make-vector 4 #f))
       (will-t-box (box (list 'mature-will-target 404)))
       (will-fired (box 0)))

  ;; Store a pre-snapshot mature pointer-bearing still inside `still-holder[0]`
  ;; (only reachable via already-black `still-holder`, NOT a stack root!).
  (vector-set! still-holder 0 (make-vector 4000 'pre-still))

  ;; Populate weak tables & mature will on the initial baseline.
  ;; Store live pins at even slots and weak values at odd slots of a single
  ;; flat vector so baseline (##gc) copies them strictly alternating in mature
  ;; memory: [live-pin 0] [resurrect-me 0] [live-pin 1] [resurrect-me 1] ...
  ;; Any unsaved weak value is therefore a 1-object isolated dead run whose
  ;; header word is overwritten in-place with a leaf u8vector filler by sweep!
  (table-set! wv-tbl 'dead-v (unbox dead-v-box))
  (let init-res ((k 0))
    (when (fx< k 200)
      (let ((pin (vector 'live-pin k))
            (obj (vector 'resurrect-me k)))
        (vector-set! interleaved (fx* k 2) pin)
        (vector-set! interleaved (fx+ (fx* k 2) 1) obj)
        (table-set! wv-tbl k obj))
      (init-res (fx+ k 1))))
  (table-set! wk-tbl (unbox dead-k-box) 'dead-k-val)
  (make-will (unbox will-t-box)
             (lambda (obj)
               (set-box! will-fired (fx+ (unbox will-fired) 1))))

  ;; Build a deep mature chain of 25000 nodes so concurrent marking (256-obj
  ;; slices) stays in CONCURRENT_MARK across our mutation window while
  ;; black-dest is already scanned BLACK.
  (set! deep-src-head
        (let build ((i 0) (tail #f))
          (if (fx= i 25000)
              tail
              (let ((node (vector 'chain-node i
                                  (if (fx< i 2000)
                                      (vector 'satb-payload i (cons i (fx* i 7)))
                                      #f)
                                  tail)))
                (build (fx+ i 1) node)))))

  ;; Keep a direct mature pointer to the far white tail (nodes 0..1999) via
  ;; a deep-linked tail anchor so mutator can reach nodes 0..1999 in O(1)
  ;; before the marker walks all 23000 prefix nodes!
  (let* ((white-tail-box (box #f)))
    (let walk ((n deep-src-head) (k 0))
      (when (vector? n)
        (if (fx= k 23000)
            (set-box! white-tail-box n)
            (walk (vector-ref n 3) (fx+ k 1)))))

    ;; Single baseline Full GC: promotes black-dest, deep-src-head, tables, will.
    (##gc)

    ;; Now sever white-tail-box AFTER promoting so nodes 0..1999 are ONLY
    ;; reachable at the far end of the 25000-node chain from deep-src-head,
    ;; while capturing a temporary local handle ONLY during the active cycle!
    ;; Even stronger: store resurrected weak value directly into black-dest[0]
    ;; (an already-black mature container, NOT a root box!).
    (let ((tail-cursor (unbox white-tail-box)))
      (set-box! white-tail-box #f)

      ;; Drop strong references to dead weak entries & will testator.
      (set-box! dead-k-box #f)
      (set-box! dead-v-box #f)
      (set-box! will-t-box #f)

      ;; Clear ONLY odd slots of `interleaved` so keys 0..199 are ONLY reachable
      ;; via weak-value table wv-tbl while staying physically sandwiched between
      ;; live even-slot pins in mature memory!
      (let clear-res ((k 0))
        (when (fx< k 200)
          (vector-set! interleaved (fx+ (fx* k 2) 1) #f)
          (clear-res (fx+ k 1))))

      (let* ((keep-pressure (make-vector 2200 #f))
             (cur-node tail-cursor)
             (transferred 0))
        (let loop ((i 0))
          (when (fx< i 2200)
            (vector-set! keep-pressure i (make-vector 600 i))
            (when (fx= (fxmodulo i 12) 0)
              (churn-nursery! 350))

            ;; Probe weak-table resurrection at 200 fine-grained checkpoints
            ;; (every 10 iterations across i = 10..2000), storing directly into
            ;; already-black mature `resurrected-vec` so checkpoints landing
            ;; inside CONCURRENT_MARK strictly require the weak-read SATB barrier!
            (when (and (fx> i 0) (fx<= i 2000) (fx= (fxmodulo i 10) 0))
              (let* ((k (fx- (fxquotient i 10) 1))
                     (r (table-ref wv-tbl k #f)))
                (when r
                  (vector-set! resurrected-vec k r)
                  (vector-set! resurrected-seen k #t)))
              ;; Dirty pre-snapshot mature still with a young pair during active
              ;; CONCURRENT_MARK (verifies gc_still_mark_dirty preserves
              ;; ___STILL_MAJOR_MARK_BIT), and allocate a post-snapshot young
              ;; still into already-black still-holder[1] (verifies black-alloc).
              (let ((ms (vector-ref still-holder 0)))
                (vector-set! ms (fxmodulo i 4000) (cons 'still-dirty i)))
              (when (fx= i 260)
                (vector-set! still-holder 1 (make-u8vector 65536 173))))

            (when (and (fx>= i 550) (fx< transferred 2000) (vector? cur-node))
              (let step ((k 0))
                (when (and (fx< k 3) (vector? cur-node))
                  (let ((payload (vector-ref cur-node 2)))
                    (vector-set! black-dest transferred payload)
                    (vector-set! cur-node 2 #f)
                    (set! cur-node (vector-ref cur-node 3))
                    (set! transferred (fx+ transferred 1)))
                  (step (fx+ k 1)))))

            (when (fx= i 1500)
              (let drop ((j 0))
                (when (fx< j 700)
                  (vector-set! keep-pressure j #f)
                  (drop (fx+ j 1)))))

            (loop (fx+ i 1))))

        (let finish ()
          (when (and (fx< transferred 2000) (vector? cur-node))
            (let ((payload (vector-ref cur-node 2)))
              (vector-set! black-dest transferred payload)
              (vector-set! cur-node 2 #f)
              (set! cur-node (vector-ref cur-node 3))
              (set! transferred (fx+ transferred 1)))
            (finish)))

        ;; Allocate enough ephemeral young garbage to cross the widened
        ;; high-survival nursery stride and drive Concurrent SATB Remark
        ;; to completion even on p1 (still with zero explicit (##gc)).
        (churn-nursery! 60000)
        (test-eqv 2200 (vector-length keep-pressure)))))

  ;; STRICT ASSERTIONS BEFORE ANY (##gc):
  ;; 1. Every single transferred payload in black-dest MUST be intact (not
  ;;    swept into a leaf u8vector filler!).
  (let verify ((i 0))
    (when (fx< i 2000)
      (let ((p (vector-ref black-dest i))
            (orig (fx- 1999 i)))
        (test-assert (vector? p))
        (test-eqv 'satb-payload (vector-ref p 0))
        (test-eqv orig (vector-ref p 1))
        (test-equal (cons orig (fx* orig 7)) (vector-ref p 2)))
      (verify (fx+ i 1))))

  ;; 2. Dead weak entries MUST have been cleared by Concurrent SATB STW Remark.
  (test-eqv #f (table-ref wv-tbl 'dead-v #f))
  (test-eqv 0 (table-length wk-tbl))

  ;; 3. Every weak value observed non-#f during the ramp (moved from weak table
  ;;    into already-black mature resurrected-vec) MUST remain completely intact
  ;;    AND still present in wv-tbl after Remark + Sweep (if SATB weak-read
  ;;    barrier is omitted, Remark treats resurrected objects as dead, evicts
  ;;    them from wv-tbl, and sweeps them into dead fillers!).
  (let ((any-resurrected 0))
    (let check-res ((k 0))
      (when (fx< k 200)
        (when (vector-ref resurrected-seen k)
          (set! any-resurrected (fx+ any-resurrected 1))
          (let ((v (vector-ref resurrected-vec k)))
            (test-assert (vector? v))
            (test-eqv 'resurrect-me (vector-ref v 0))
            (test-eqv k (vector-ref v 1))
            (test-assert (eq? v (table-ref wv-tbl k #f)))))
        (check-res (fx+ k 1))))
    (test-assert (fx>= any-resurrected 1)))

  ;; 4. Mature still dirtied during CONCURRENT_MARK & post-snapshot young still
  ;;    promoted into already-black still-holder MUST both survive Remark sweep!
  (let ((ms (vector-ref still-holder 0))
        (ns (vector-ref still-holder 1)))
    (test-assert (vector? ms))
    (test-eqv 4000 (vector-length ms))
    (test-equal '(still-dirty . 2000) (vector-ref ms 2000))
    (test-assert (u8vector? ns))
    (test-eqv 65536 (u8vector-length ns))
    (test-eqv 173 (u8vector-ref ns 0))
    (test-eqv 173 (u8vector-ref ns 65535)))

  ;; 5. Mature will MUST have fired via STW Remark; even pins stayed alive.
  (test-eqv 400 (vector-length interleaved))
  (thread-yield!)
  (test-assert (fx>= (unbox will-fired) 1)))

;;; 2. Concurrent multi-thread SATB mutation + mature in-place vector-shrink!
(let* ((n-vecs 400)
       (vecs (make-vector n-vecs #f))
       (saved-tails (make-vector n-vecs #f)))
  (let loop ((i 0))
    (when (fx< i n-vecs)
      (let ((v (make-vector 256 i)))
        (vector-set! v 200 (list 'tail-obj i (fx+ i 11)))
        (vector-set! vecs i v))
      (loop (fx+ i 1))))
  (##gc)

  (let* ((n-workers 4)
         (slice (fxquotient n-vecs n-workers))
         (workers
          (let loop ((w 0) (acc '()))
            (if (fx= w n-workers)
                acc
                (let ((lo (fx* w slice))
                      (hi (fx* (fx+ w 1) slice)))
                  (loop (fx+ w 1)
                        (cons
                         (thread-start!
                          (make-thread
                           (lambda ()
                             (let i-loop ((i lo))
                               (when (fx< i hi)
                                 (let* ((v (vector-ref vecs i))
                                        (tail-obj (vector-ref v 200)))
                                   (vector-set! saved-tails i tail-obj)
                                   (##vector-shrink! v 16)
                                   (when (fx= (fxmodulo i 10) 0)
                                     (churn-nursery! 250)))
                                 (i-loop (fx+ i 1)))))))
                         acc)))))))
    ;; Concurrently push mature pressure from main thread to drive SATB cycles.
    (push-mature-pressure! 900 500)
    (for-each thread-join! workers))

  (churn-nursery! 3000)

  (let loop ((i 0))
    (when (fx< i n-vecs)
      (test-eqv 16 (vector-length (vector-ref vecs i)))
      (test-equal (list 'tail-obj i (fx+ i 11)) (vector-ref saved-tails i))
      (loop (fx+ i 1)))))

;;; 3. Parallel Beltway Survivor multi-chunk stealing (surv_msection gc_role
;;;    release/acquire) + >=160 KiB mature pointer-bearing ___STILL dirty-hint
;;;    invalidation across concurrent sweep + subsequent Minor GC!
(let* ((n-stills 16)
       (still-len 20480) ; 160 KiB > glibc 128 KiB M_MMAP_THRESHOLD
       (stills (make-vector n-stills #f))
       (keep-still (make-vector still-len #f)))
  (let mk ((i 0))
    (when (fx< i n-stills)
      (vector-set! stills i (make-vector still-len #f))
      (mk (fx+ i 1))))
  ;; Promote stills + keep-still into mature still_objs_
  (##gc)

  ;; Dirty every mature still vector with fresh young pairs (populating
  ;; gc_still_hints_.entries[] and wb_hot_still_obj_), then release the
  ;; 16 transient mature stills while retaining keep-still[0].
  (vector-set! keep-still 0 (cons 'keep-anchor 777))
  (let dirty ((i 0))
    (when (fx< i n-stills)
      (let ((sv (vector-ref stills i)))
        (vector-set! sv 0 (cons 'transient-dirty i))
        (vector-set! stills i #f))
      (dirty (fx+ i 1))))

  ;; Run 4 parallel threads building medium-lived sliding windows (exercising
  ;; multi-chunk Beltway Survivor copying & cross-processor chunk stealing in
  ;; scan_complete_heap_chunk / scan_movable_objs_to_scan) while pushing mature
  ;; pressure to drive Concurrent SATB Major Mark + Sweep + subsequent Minor GCs.
  (let ((workers
         (let loop ((w 0) (acc '()))
           (if (fx= w 4)
               acc
               (loop (fx+ w 1)
                     (cons
                      (thread-start!
                       (make-thread
                        (lambda ()
                          (let ((window (make-vector 512 #f)))
                            (let step ((k 0))
                              (when (fx< k 1200)
                                (vector-set! window
                                             (fxand k 511)
                                             (vector 'surv-chunk w k (cons w k)))
                                (step (fx+ k 1))))
                            (test-assert (vector? (vector-ref window 0)))))))
                      acc))))))
    (push-mature-pressure! 700 500)
    (for-each thread-join! workers))

  ;; Force follow-up Minor GCs so scan_dirty_mature_stills runs after mature
  ;; still sweep without dereferencing any freed >=160 KiB still vector.
  (churn-nursery! 40000)
  (test-equal '(keep-anchor . 777) (vector-ref keep-still 0)))
