;;; Adversarial SMP x Generational GC Concurrency Hazard & Chaos Stress Suite
;;; Exercises all concurrent SATB, Immix sweep, GCHT rehash, still-object,
;;; subtype-set, evac-tracking, and Gerbil-POO DAG mutation seams under -:p4
;;; and GAMBIT_GC_VERIFY=2 with deterministic PRNG seeding.

(define (assert-ok cond label info)
  (if (not cond)
      (error "smp_gc_concurrency_hazard_chaos failure" label info)))

(define (make-lcg seed)
  (let ((state (bitwise-and seed #x3fffffff)))
    (lambda (bound)
      (set! state (bitwise-and (+ (* state 1103515245) 12345) #x3fffffff))
      (modulo state bound))))

;; ---------------------------------------------------------------------------
;; 1. Surviving-Prefix Preservation on Concurrent ##vector-shrink!
;;    (attacks major_scan_slot + major_hs_trace_slot premature abort on
;;     ___PERM symbols / ___STILL entries inside [0 .. new_len))
;; ---------------------------------------------------------------------------
(define (test-concurrent-shrink-surviving-prefix)
  (let* ((num-vecs 240)
         (vecs (make-vector num-vecs #f))
         (syms (vector 'perm-s0 'perm-s1 'perm-s2 'perm-s3
                       'perm-s4 'perm-s5 'perm-s6 'perm-s7))
         (still-anchor (make-u8vector 8192 77))
         (done #f)
         (err-box (vector #f)))
    ;; Populate mature vectors:
    ;;   [0..7]   = ___PERM symbols (gc_radix_lookup_msection == 0)
    ;;   [8..11]  = ___STILL u8vector (gc_radix_lookup_msection == 0)
    ;;   [12..63] = unique live movable pairs reachable ONLY via vecs[i]
    ;;   [64..127]= droppable tail
    (let init ((i 0))
      (when (< i num-vecs)
        (let ((v (make-vector 128 #f)))
          (let fill ((j 0))
            (when (< j 128)
              (cond
               ((< j 8)  (vector-set! v j (vector-ref syms j)))
               ((< j 12) (vector-set! v j still-anchor))
               ((< j 64) (vector-set! v j (cons (+ (* i 1000) j) (vector 'live i j))))
               (else     (vector-set! v j (cons 'tail (+ i j)))))
              (fill (+ j 1))))
          (vector-set! vecs i v))
        (init (+ i 1))))
    ;; Promote baseline into mature Immix sections.
    (##gc)
    ;; Spawn 3 allocation/GC churn threads (driving concurrent SATB cycles +
    ;; idle cooperative marking) while mutator shrinks vectors concurrently.
    (let ((churners
           (map (lambda (wid)
                  (thread-start!
                   (make-thread
                    (lambda ()
                      (let loop ((r 0))
                        (when (and (not done) (< r 40))
                          (let ((tmp (make-vector 64 #f)))
                            (let k ((idx 0))
                              (when (< idx 64)
                                (vector-set! tmp idx (cons wid (+ r idx)))
                                (k (+ idx 1)))))
                          ;; Brief periodic sleep exercises ___gc_idle_cooperative_step.
                          (when (= (modulo r 13) 0)
                            (thread-sleep! 0.0005))
                          (loop (+ r 1))))))))
                '(0 1 2)))
          (shrinker
           (thread-start!
            (make-thread
             (lambda ()
               (let loop ((i 0))
                 (when (< i num-vecs)
                   (let ((v (vector-ref vecs i)))
                     ;; Shrink across multiple steps while concurrent mark & sweep run.
                     (##vector-shrink! v 96)
                     (##vector-shrink! v 64))
                   (when (= (modulo i 24) 0)
                     (let churn ((c 0))
                       (when (< c 6000)
                         (cons c i)
                         (churn (+ c 1)))))
                   (loop (+ i 1)))))))))
      (thread-join! shrinker)
      (set! done #t)
      (for-each thread-join! churners))
    ;; Force multiple full/major cycles so any unmarked surviving prefix slot
    ;; would be swept and overwritten.
    (let force-sweep ((k 0))
      (when (< k 3)
        (let alloc ((n 0))
          (when (< n 25000)
            (make-vector 6 (+ k n))
            (alloc (+ n 1))))
        (##gc)
        (force-sweep (+ k 1))))
    ;; Verify every surviving prefix slot [0..63] across all 240 vectors.
    (let verify ((i 0))
      (when (< i num-vecs)
        (let ((v (vector-ref vecs i)))
          (assert-ok (= (vector-length v) 64) 'shrink-len (list i (vector-length v)))
          (let chk ((j 0))
            (when (< j 64)
              (let ((slot (vector-ref v j)))
                (cond
                 ((< j 8)
                  (assert-ok (eq? slot (vector-ref syms j)) 'shrink-sym (list i j slot)))
                 ((< j 12)
                  (assert-ok (and (u8vector? slot) (= (u8vector-ref slot 0) 77))
                             'shrink-still (list i j)))
                 (else
                  (assert-ok (and (pair? slot)
                                  (= (car slot) (+ (* i 1000) j))
                                  (vector? (cdr slot))
                                  (eq? (vector-ref (cdr slot) 0) 'live)
                                  (= (vector-ref (cdr slot) 1) i)
                                  (= (vector-ref (cdr slot) 2) j))
                             'shrink-prefix-live (list i j slot)))))
              (chk (+ j 1)))))
        (verify (+ i 1))))
    (assert-ok (not (vector-ref err-box 0)) 'shrink-err (vector-ref err-box 0))))

;; ---------------------------------------------------------------------------
;; 2. Concurrent ##vector-shrink! vs Zero-STW CONCURRENT_SWEEP + Neighbor Integrity
;;    (attacks immix_sweep_shrink_gate linear walk & card_starts preservation)
;; ---------------------------------------------------------------------------
(define (test-concurrent-shrink-vs-sweep)
  (let* ((pairs-n 320)
         (shrinks (make-vector pairs-n #f))
         (neighbors (make-vector pairs-n #f))
         (garbage (make-vector pairs-n #f)))
    ;; Pack shrinkable vectors, live neighbor sentinels, and droppable garbage
    ;; interleaved inside the SAME mature Immix sections so CONCURRENT_SWEEP
    ;; runs Case 3 (Line-Bitmap Jump Sweep + card_starts rebuild) on them.
    (let init ((i 0))
      (when (< i pairs-n)
        (let ((s (make-vector 96 i))
              (n (vector 'neighbor i (cons i (* i 7)) (make-vector 4 i)))
              (g (make-vector 80 'dead)))
          (vector-set! shrinks i s)
          (vector-set! neighbors i n)
          (vector-set! garbage i g))
        (init (+ i 1))))
    (##gc)
    ;; Drop half of the garbage so those sections are partially dead (Case 3 sweep).
    (let drop ((i 0))
      (when (< i pairs-n)
        (vector-set! garbage i #f)
        (drop (+ i 1))))
    (let ((t-shrink
           (thread-start!
            (make-thread
             (lambda ()
               (let loop ((i 0))
                 (when (< i pairs-n)
                   (##vector-shrink! (vector-ref shrinks i) 16)
                   (when (= (modulo i 16) 0)
                     (let c ((k 0)) (when (< k 4000) (cons k i) (c (+ k 1)))))
                   (loop (+ i 1))))))))
          (t-sweep
           (map (lambda (wid)
                  (thread-start!
                   (make-thread
                    (lambda ()
                      (let loop ((r 0))
                        (when (< r 35)
                          (let ((v (make-vector 128 wid)))
                            (vector-set! v 0 (cons wid r)))
                          (loop (+ r 1))))))))
                '(0 1 2))))
      (thread-join! t-shrink)
      (for-each thread-join! t-sweep))
    (##gc)
    ;; Every neighboring sentinel vector must remain 100% uncorrupted.
    (let chk ((i 0))
      (when (< i pairs-n)
        (let ((s (vector-ref shrinks i))
              (n (vector-ref neighbors i)))
          (assert-ok (= (vector-length s) 16) 'sweep-shrink-len i)
          (assert-ok (= (vector-ref s 15) i) 'sweep-shrink-val i)
          (assert-ok (and (vector? n)
                          (= (vector-length n) 4)
                          (eq? (vector-ref n 0) 'neighbor)
                          (= (vector-ref n 1) i)
                          (equal? (vector-ref n 2) (cons i (* i 7)))
                          (= (vector-ref (vector-ref n 3) 3) i))
                     'sweep-neighbor-intact (list i n)))
        (chk (+ i 1))))))

;; ---------------------------------------------------------------------------
;; 3. Concurrent GCHT In-Situ Rehash vs major_scan_obj + Weak-Key Reclamation
;;    (attacks CURSOR_UNIT exclusion + WEAK_KEYS SATB over-marking)
;; ---------------------------------------------------------------------------
(define (test-concurrent-gcht-rehash-and-weak)
  (let* ((strong-tbl (make-table 'test: eq?))
         (weak-tbl (make-table 'weak-keys: #t 'test: eq?))
         (n-keys 1200)
         (strong-keys (make-vector n-keys #f))
         (tbl-mx (make-mutex))
         (err (vector #f)))
    ;; Insert movable object keys into both strong and weak tables.
    (let fill ((i 0))
      (when (< i n-keys)
        (let ((sk (vector 'sk i (cons i (+ i 1))))
              (wk (vector 'wk i)))
          (vector-set! strong-keys i sk)
          (table-set! strong-tbl sk (vector 'sv i (* i 3)))
          (table-set! weak-tbl wk (vector 'wv i)))
        (fill (+ i 1))))
    ;; Minor/Major promotion triggers KEY_MOVED on both tables.
    (let churn0 ((k 0))
      (when (< k 40000) (cons k k) (churn0 (+ k 1))))
    ;; 4 threads concurrently hammer table-ref (triggering in-situ rehash!),
    ;; table-set!, table-for-each (cursor pin), and allocation (concurrent SATB!).
    (let ((workers
           (map (lambda (wid)
                  (thread-start!
                   (make-thread
                    (lambda ()
                      (let ((rnd (make-lcg (+ 101 (* wid 997)))))
                        (let iter ((step 0))
                          (when (< step 120)
                            (let ((idx (rnd n-keys)))
                              (let ((sk (vector-ref strong-keys idx)))
                                (mutex-lock! tbl-mx)
                                (let ((v (table-ref strong-tbl sk #f)))
                                  (if (not (and (vector? v)
                                                (eq? (vector-ref v 0) 'sv)
                                                (= (vector-ref v 1) idx)))
                                      (vector-set! err 0 (list 'gcht-miss wid step idx v))))
                                (when (= (modulo step 17) 0)
                                  (table-set! strong-tbl sk (vector 'sv idx (* idx 3))))
                                (when (= (modulo step 29) 0)
                                  (let ((cnt 0))
                                    (table-for-each (lambda (k v) (set! cnt (+ cnt 1))) strong-tbl)
                                    (if (not (= cnt n-keys))
                                        (vector-set! err 0 (list 'gcht-count wid cnt)))))
                                (mutex-unlock! tbl-mx)))
                            (let alloc ((a 0))
                              (when (< a 1500)
                                (cons wid (+ step a))
                                (alloc (+ a 1))))
                            (iter (+ step 1)))))))))
                '(0 1 2 3))))
      (for-each thread-join! workers))
    (assert-ok (not (vector-ref err 0)) 'gcht-concurrent-err (vector-ref err 0))
    ;; Force full GC and confirm dropped weak keys were actually reclaimed!
    (##gc)
    (##gc)
    (assert-ok (< (table-length weak-tbl) 64)
               'weak-tbl-reclaimed
               (table-length weak-tbl))
    (assert-ok (= (table-length strong-tbl) n-keys)
               'strong-tbl-intact
               (table-length strong-tbl))))

;; ---------------------------------------------------------------------------
;; 4. Cross-Thread Mature Still Mutations + Concurrent Still Sweep ABA Guard
;;    + Non-STW IM_SYNC1 STILL_MARK CAS + ##subtype-set! Concurrency
;; ---------------------------------------------------------------------------
(define (test-still-cas-aba-and-subtypeset)
  (let* ((n-stills 24)
         (stills (make-vector n-stills #f))
         (sub-targets (make-vector 64 #f))
         (err (vector #f)))
    ;; Allocate 24 mature still vectors (each > 1024 words = 8 KiB still bitmap eligible)
    ;; and 64 mature vectors for ##subtype-set! transitions.
    (let init ((i 0))
      (when (< i n-stills)
        (vector-set! stills i (make-vector 1500 #f))
        (init (+ i 1))))
    (let init2 ((i 0))
      (when (< i 64)
        (let ((v (make-vector 12 #f)))
          (let f ((j 0))
            (when (< j 12)
              (vector-set! v j (cons 'sub (+ (* i 100) j)))
              (f (+ j 1))))
          (vector-set! sub-targets i v))
        (init2 (+ i 1))))
    (##gc)
    ;; 4 threads concurrently:
    ;;  - write fresh young pairs into shared mature still vectors (cross-thread
    ;;    wb_hot_still_obj_ + gc_still_mark_dirty_range CAS vs IM_SYNC1 CAS)
    ;;  - allocate & drop same-size transient still vectors (stressing malloc ABA)
    ;;  - run ##subtype-set! on mature vectors (vector <-> structure) under SATB
    (let ((workers
           (map (lambda (wid)
                  (thread-start!
                   (make-thread
                    (lambda ()
                      (let iter ((r 0))
                        (when (< r 30)
                          (let ((s (vector-ref stills (modulo (+ r wid) n-stills)))
                                (slot (+ (* wid 300) (modulo (* r 13) 250))))
                            (vector-set! s slot (cons (+ (* wid 10000) r) (vector 'ys wid r))))
                          ;; Transient still vector of identical size to exercise malloc reuse.
                          (let ((tmp-s (make-vector 1500 r)))
                            (vector-set! tmp-s 0 (cons 'ephem r)))
                          ;; Mature ##subtype-set! (0 = vector, 4 = structure -> back to 0).
                          (let* ((ti (+ (* wid 16) (modulo r 16)))
                                 (sv (vector-ref sub-targets ti)))
                            (##subtype-set! sv 4)
                            (##subtype-set! sv 0))
                          (iter (+ r 1))))))))
                '(0 1 2 3))))
      (for-each thread-join! workers))
    (##gc)
    ;; Verify every mature still slot written in the final wave survived intact.
    (let check-sub ((i 0))
      (when (< i 64)
        (let ((sv (vector-ref sub-targets i)))
          (assert-ok (vector? sv) 'subtypeset-restored (list i sv))
          (assert-ok (equal? (vector-ref sv 11) (cons 'sub (+ (* i 100) 11)))
                     'subtypeset-slot-intact (list i (vector-ref sv 11))))
        (check-sub (+ i 1))))
    (let check-stills ((i 0))
      (when (< i n-stills)
        (let ((s (vector-ref stills i)))
          (let chk-slot ((k 0))
            (when (< k 1500)
              (let ((v (vector-ref s k)))
                (when v
                  (assert-ok (and (pair? v)
                                  (vector? (cdr v))
                                  (eq? (vector-ref (cdr v) 0) 'ys))
                             'still-young-ref-intact (list i k v))))
              (chk-slot (+ k 1)))))
        (check-stills (+ i 1))))
    (assert-ok (not (vector-ref err 0)) 'still-err (vector-ref err 0))))

;; ---------------------------------------------------------------------------
;; 5. Gerbil-POO Graph-Node Topology Churn Chaos (Idle Coop + Bounded-Heap Stress)
;; ---------------------------------------------------------------------------
(define (test-poo-graph-topology-chaos)
  (let* ((n-nodes 24000)
         (nodes (make-vector n-nodes #f))
         (edge-tbl (make-table 'test: eq?))
         (mx (make-mutex))
         (err (vector #f)))
    ;; Build 24,000 graph nodes with eq? table index + mutable adjacency pairs.
    (let build ((i 0))
      (when (< i n-nodes)
        (let ((nd (vector 'node i (cons i '()) (make-vector 3 i))))
          (vector-set! nodes i nd)
          (table-set! edge-tbl nd (list i (modulo (+ i 1) n-nodes))))
        (build (+ i 1))))
    (##gc)
    ;; 4 threads perform incremental topology invalidation + re-indexing with
    ;; randomized idle parks (triggering ___gc_idle_cooperative_step alongside
    ;; local_nursery_must_yield_for_major).
    (let ((workers
           (map (lambda (wid)
                  (thread-start!
                   (make-thread
                    (lambda ()
                      (let ((rnd (make-lcg (+ 777 (* wid 131)))))
                        (let step ((s 0))
                          (when (< s 400)
                            (let* ((idx (+ (* wid 6000) (rnd 6000)))
                                   (nd (vector-ref nodes idx))
                                   (new-edges (list idx (modulo (+ idx s 1) n-nodes)
                                                    (cons 'gen s))))
                              (vector-set! nd 2 (cons idx new-edges))
                              (vector-set! (vector-ref nd 3) 2 (+ idx s))
                              (when (= (modulo s 5) 0)
                                (mutex-lock! mx)
                                (table-set! edge-tbl nd new-edges)
                                (let ((got (table-ref edge-tbl nd #f)))
                                  (if (not (and (pair? got) (= (car got) idx)))
                                      (vector-set! err 0 (list 'topo-tbl wid s idx got))))
                                (mutex-unlock! mx))
                              (when (= (modulo s 97) 0)
                                (thread-sleep! 0.0005)))
                            (step (+ s 1)))))))))
                '(0 1 2 3))))
      (for-each thread-join! workers))
    (assert-ok (not (vector-ref err 0)) 'topo-err (vector-ref err 0))
    ;; Full graph integrity pass: zero slots overwritten with '() or bogus values!
    (let verify ((i 0))
      (when (< i n-nodes)
        (let ((nd (vector-ref nodes i)))
          (assert-ok (and (vector? nd)
                          (eq? (vector-ref nd 0) 'node)
                          (= (vector-ref nd 1) i)
                          (pair? (vector-ref nd 2))
                          (= (car (vector-ref nd 2)) i)
                          (vector? (vector-ref nd 3))
                          (= (vector-ref (vector-ref nd 3) 0) i))
                     'topo-node-intact (list i nd)))
        (verify (+ i 1))))
    (assert-ok (= (table-length edge-tbl) n-nodes)
               'topo-table-len
               (table-length edge-tbl))))

(test-concurrent-shrink-surviving-prefix)
(test-concurrent-shrink-vs-sweep)
(test-concurrent-gcht-rehash-and-weak)
(test-still-cas-aba-and-subtypeset)
(test-poo-graph-topology-chaos)
