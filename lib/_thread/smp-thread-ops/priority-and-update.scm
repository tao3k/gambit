(define-prim (thread-base-priority thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-base-priority thread)
      (begin
        (macro-lock-thread! thread)
        (macro-check-initialized-thread thread (thread-base-priority thread)
          (let ((result (macro-thread-base-priority thread)))
            (macro-unlock-thread! thread)
            result))))))

;; The procedure thread-base-priority-set! changes the base priority
;; of the thread and reschedules the thread according to its new
;; effective priority.

(define-prim (thread-base-priority-set! thread base-priority)
  (##declare (not interrupts-enabled))
  (macro-force-vars (thread base-priority)
    (macro-check-thread thread 1 (thread-base-priority-set! thread base-priority)
      (macro-check-real base-priority 2 (thread-base-priority-set! thread base-priority)
        (begin
          ;; Conversion and all preparation can allocate or raise, before leases.
          (##thread-priority-validate! thread thread-base-priority-set! base-priority)
          (##thread-base-priority-set! thread (macro-real->inexact base-priority)))))))

(define-prim (##thread-base-priority-set! thread base-priority)
  (##declare (not interrupts-enabled))
  (##thread-priority-update! thread base-priority 0))

;; The procedure thread-priority-boot returns the priority boost of
;; the thread.

(define-prim (thread-priority-boost thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-priority-boost thread)
      (begin
        (macro-lock-thread! thread)
        (macro-check-initialized-thread thread (thread-priority-boost thread)
          (let ((result (macro-thread-priority-boost thread)))
            (macro-unlock-thread! thread)
            result))))))

;; The procedure thread-priority-boost-set! changes the priority boost
;; of the thread and reschedules the thread according to its new
;; effective priority.

(define-prim (thread-priority-boost-set! thread priority-boost)
  (##declare (not interrupts-enabled))
  (macro-force-vars (thread priority-boost)
    (macro-check-thread thread 1 (thread-priority-boost-set! thread priority-boost)
      (macro-check-real priority-boost 2 (thread-priority-boost-set! thread priority-boost)
        (let ((b (macro-real->inexact priority-boost)))
          (if (##flnegative? b)
              (##raise-range-exception 2 thread-priority-boost-set! thread priority-boost)
              (begin
                (##thread-priority-validate! thread thread-priority-boost-set! priority-boost)
                (##thread-priority-boost-set! thread b))))))))

(define-prim (##thread-priority-boost-set! thread priority-boost)
  (##declare (not interrupts-enabled))
  (##thread-priority-update! thread priority-boost 1))

;; Priority preparation is interruptible and owns no mutation lease. The two
;; queue entries precede the owned-mutex snapshot. This count is revalidated by
;; try!, never treated as a frozen view across allocation, GC or callbacks.
(define-prim (##thread-priority-capacity thread)
  (##declare (not interrupts-enabled) (not safe))
  (if (##not (macro-trylock-thread! thread))
      #f
      (let ((answer
             (if (macro-initialized-thread? thread)
                 (let loop ((q (macro-btq-deq-next thread)) (n 2))
                   (cond ((##eq? q thread) n)
                         ((##fx= n (##greatest-fixnum)) -2)
                         (else (loop (macro-btq-deq-next q) (##fx+ n 1)))))
                 -1)))
        (macro-unlock-thread! thread)
        answer)))

(define-prim (##thread-priority-validate! thread proc value)
  (##declare (not interrupts-enabled))
  (let loop ()
    (##service-interrupts!)
    (let ((n (##thread-priority-capacity thread)))
      (cond ((##not n) (loop))
            ((##fx= n -1) (##raise-uninitialized-thread-exception proc thread value))
            ((##fx= n -2) (##raise-heap-overflow-exception))
            (else (##void))))))

;; Discovery owns no shared mutation. The caller allocates its observation
;; before acquiring either lock, and classifies the rooted owner after release.
(define-prim (##thread-priority-observe! thread observation)
  (##declare (not interrupts-enabled) (not safe))
  (if (##not (macro-trylock-thread! thread))
      #f
      (if (##not (macro-initialized-thread? thread))
          (begin (macro-unlock-thread! thread) -1)
          (let ((btq (macro-thread-btq-container thread)))
            (if (and btq (##not (##eq? btq thread))
                     (##not (macro-trylock-btq! btq)))
                (begin (macro-unlock-thread! thread) #f)
                (let loop ((q (macro-btq-deq-next thread)) (n 2))
                  (if (and (##not (##eq? q thread))
                           (##not (##fx= n (##greatest-fixnum))))
                      (loop (macro-btq-deq-next q) (##fx+ n 1))
                      (let ((answer (if (##eq? q thread) n -2)))
                        (##vector-set! observation 0 answer)
                        (##vector-set! observation 1 (and btq (macro-btq-owner btq)))
                        (if (and btq (##not (##eq? btq thread))) (macro-unlock-btq! btq))
                        (macro-unlock-thread! thread)
                        answer))))))))

;; All graph discovery and allocation precede shared key publication. A finite
;; chain is represented once even when it contains a cycle. Successors preserve
;; the ordered scheduling-key closure. NaN payloads are preserved separately;
;; bottom and max make equality reflexive and cyclic propagation quiescent.
;; No arbitrary maximum chain length or polling inside mutation is introduced.
(define-prim (##thread-priority-plan thread value kind)
  (##declare (not interrupts-enabled))
  (let discover ((target thread) (nodes '()) (total 0))
    (##service-interrupts!)
    (let* ((observation (##make-vector 2 #f))
           (capacity (##thread-priority-observe! target observation)))
      (cond ((##not capacity) (discover target nodes total))
            ((##fx= capacity -1)
             (##raise-uninitialized-thread-exception
              (if (##fx= kind 1) thread-priority-boost-set! thread-base-priority-set!) target value))
            ((or (##fx= capacity -2)
                 (##fx> capacity (##fx- (##greatest-fixnum) total)))
             (##raise-heap-overflow-exception))
            (else
             (let* ((owner (##vector-ref observation 1))
                    (nodes (##cons (##vector target owner capacity) nodes))
                    (total (##fx+ total capacity)))
               (if (and (macro-thread? owner)
                        (let absent ((xs nodes))
                          (or (##null? xs)
                              (and (##not (##eq? owner (##vector-ref (##car xs) 0)))
                                   (absent (##cdr xs))))))
                   (discover owner nodes total)
                   (let* ((nodes (##reverse nodes))
                          (n (##length nodes))
                          (threads (##make-vector n #f))
                          (owners (##make-vector n #f))
                          (offsets (##make-vector (##fx+ n 1) 0))
                          (counts (##make-vector n 0))
                          (next (##make-vector n -1)))
                     (let fill ((xs nodes) (i 0) (offset 0))
                       (if (##pair? xs)
                           (let ((node (##car xs)))
                             (##vector-set! threads i (##vector-ref node 0))
                             (##vector-set! owners i (##vector-ref node 1))
                             (##vector-set! offsets i offset)
                             (fill (##cdr xs) (##fx+ i 1)
                                   (##fx+ offset (##vector-ref node 2))))
                           (##vector-set! offsets n offset)))
                     (let edges ((i 0))
                       (if (##fx< i n)
                           (begin
                             (if (##not (##eq? (##vector-ref threads i) (##vector-ref owners i)))
                                 (let find ((j 0))
                                   (if (##fx< j n)
                                       (if (##eq? (##vector-ref threads j) (##vector-ref owners i))
                                           (##vector-set! next i j)
                                           (find (##fx+ j 1))))))
                             (edges (##fx+ i 1)))))
                     (macro-make-priority-update
                      (##make-f64vector (##fx+ n 7) (macro-inexact-+0))
                      (##make-vector total #f) threads owners offsets counts next)))))))))

;; A queue may alias any planned thread or an earlier queue. The unified set
;; is acquired once, and only by trylock, so competing plans cannot deadlock by
;; waiting for a lock while retaining a partial set. Storage is already reserved.
(define-prim (##thread-priority-duplicate? work i)
  (##declare (not interrupts-enabled) (not safe))
  (let ((q (##vector-ref (macro-priority-update-queues work) i)))
    (or (##not q)
        (let threads ((j 0))
          (and (##fx< j (##vector-length (macro-priority-update-threads work)))
               (or (##eq? q (##vector-ref (macro-priority-update-threads work) j))
                   (threads (##fx+ j 1)))))
        (let queues ((j 0))
          (and (##fx< j i)
               (or (##eq? q (##vector-ref (macro-priority-update-queues work) j))
                   (queues (##fx+ j 1))))))))

(define-prim (##thread-priority-release! work threads queues answer)
  (##declare (not interrupts-enabled) (not safe))
  (let release-queues ((i (##fx- queues 1)))
    (if (##fx>= i 0)
        (begin
          (if (##not (##thread-priority-duplicate? work i))
              (macro-unlock-btq! (##vector-ref (macro-priority-update-queues work) i)))
          (release-queues (##fx- i 1)))))
  (let release-threads ((i (##fx- threads 1)))
    (if (##fx>= i 0)
        (begin (macro-unlock-thread! (##vector-ref (macro-priority-update-threads work) i))
               (release-threads (##fx- i 1)))))
  (let clear ((i (##fx- (##vector-length (macro-priority-update-queues work)) 1)))
    (if (##fx>= i 0)
        (begin (##vector-set! (macro-priority-update-queues work) i #f)
               (clear (##fx- i 1)))))
  ;; Retained continuations may keep the workspace alive. Retire the graph
  ;; before releasing its claim: snapshots are borrowed roots, not durable
  ;; ownership of every former mutex owner. A resumed attempt must replan.
  (let retire ((i (##fx- (##vector-length (macro-priority-update-threads work)) 1)))
    (if (##fx>= i 0)
        (begin
          (##vector-set! (macro-priority-update-threads work) i #f)
          (##vector-set! (macro-priority-update-owners work) i #f)
          (retire (##fx- i 1)))))
  (macro-unlock-priority-update! work)
  answer)

;; Membership is about frozen logical thread identity, not IEEE equality.
(define-prim (##thread-priority-member? work node)
  (##declare (not interrupts-enabled) (not safe))
  (let ((threads (macro-priority-update-threads work)))
    (let loop ((i 0))
      (and (##fx< i (##vector-length threads))
           (or (##eq? node (##vector-ref threads i))
               (loop (##fx+ i 1)))))))

;; In-order successor under the already-held queue lease. Sentinel parent
;; links are never followed beyond the containing queue. Every loop is a tail
;; loop over the existing tree; it creates no traversal stack or work object.
(define-prim (##thread-priority-successor node queue)
  (##declare (not interrupts-enabled) (not safe))
  (let ((right (macro-btq-right node)))
    (if (##not (##eq? right queue))
        (let descend ((node right))
          (let ((left (macro-btq-left node)))
            (if (##eq? left queue) node (descend left))))
        (let ascend ((node node) (parent (macro-btq-parent node)))
          (cond ((##eq? parent queue) queue)
                ((##eq? node (macro-btq-left parent)) parent)
                (else (ascend parent (macro-btq-parent parent))))))))

;; A planned waiter is an internal dependency, not an external constant of the
;; inheritance equation. Skip it instead of feeding its old inherited key back
;; into a cycle. The first external waiter is the maximum external queue key.
(define-prim (##thread-priority-external-head work queue)
  (##declare (not interrupts-enabled) (not safe))
  (let loop ((node (macro-btq-leftmost queue)))
    (cond ((##eq? node queue) #f)
          ((##thread-priority-member? work node)
           (loop (##thread-priority-successor node queue)))
          (else node))))

;; Compute the complete least closure before any shared key write. Each thread
;; has at most one owner edge: discovery therefore yields a simple prefix and
;; at most one cycle. Prefix keys are accumulated once. The cycle's least
;; solution is one join of its external constants and the incoming prefix key,
;; assigned once to every cycle member. No iterative convergence is required.
(define-prim (##thread-priority-prepare! work value kind)
  (##declare (not interrupts-enabled) (not safe))
  (let* ((threads (macro-priority-update-threads work))
         (queues (macro-priority-update-queues work))
         (offsets (macro-priority-update-offsets work))
         (scratch (macro-priority-update-floats work))
         (root (macro-thread-floats (##vector-ref threads 0)))
         (n (##vector-length threads)))
    (let copy ((i 0))
      (if (##fx< i 7)
          (begin (##f64vector-set! scratch i (##f64vector-ref root i))
                 (copy (##fx+ i 1)))))
    (cond ((##fx= kind 0)
           (if (##fl= (macro-base-priority scratch) (macro-boosted-priority scratch))
               (macro-boosted-priority-set! scratch value)
               (macro-boosted-priority-set! scratch (##fl+ value (macro-priority-boost scratch))))
           (macro-base-priority-set! scratch value))
          ((##fx= kind 1)
           (macro-priority-boost-set! scratch value)
           (if (##not (##fl= (macro-base-priority scratch) (macro-boosted-priority scratch)))
               (macro-boosted-priority-set! scratch (##fl+ (macro-base-priority scratch) value))))
          ((##fx= kind 2)
           (macro-quantum-used-set! scratch (macro-inexact-+0))
           (macro-boosted-priority-set! scratch (##fl+ (macro-base-priority scratch) (macro-priority-boost scratch))))
          ((##fx= kind 3)
           (macro-quantum-used-set! scratch (macro-inexact-+0))
           (macro-boosted-priority-set! scratch (macro-base-priority scratch))))
    (let constants ((i 0))
      (if (##fx< i n)
          (let ((key (##fx+ i 7))
                (offset (##vector-ref offsets i)))
            (if (##fx= i 0)
                (macro-priority-key-set! scratch key (macro-boosted-priority scratch))
                (macro-priority-key-set! scratch key
                 (macro-thread-boosted-priority (##vector-ref threads i))))
            (let maximum ((j (##fx+ offset 2)))
              (if (##fx< j (##fx+ offset (##vector-ref (macro-priority-update-counts work) i)))
                  (let ((head (##thread-priority-external-head work (##vector-ref queues j))))
                    (if (and head (##fl< (##f64vector-ref scratch key) (macro-thread-effective-priority head)))
                        (##f64vector-set! scratch key (macro-thread-effective-priority head)))
                    (maximum (##fx+ j 1)))))
            (constants (##fx+ i 1)))))
    (let* ((cycle (##vector-ref (macro-priority-update-next work) (##fx- n 1)))
           (end (if (##fx< cycle 0) n cycle)))
      (let prefix ((i 0))
        (if (##fx< i end)
            (begin
              (if (and (##fx> i 0)
                       (##fl< (##f64vector-ref scratch (##fx+ i 7))
                              (##f64vector-ref scratch (##fx+ i 6))))
                  (##f64vector-set! scratch (##fx+ i 7) (##f64vector-ref scratch (##fx+ i 6))))
              (prefix (##fx+ i 1)))))
      (if (##fx>= cycle 0)
          (begin
            (if (##fx> cycle 0)
                (##f64vector-set! scratch 6 (##f64vector-ref scratch (##fx+ cycle 6)))
                (##f64vector-set! scratch 6 -inf.0))
            (let maximum ((i cycle))
              (if (##fx< i n)
                  (begin
                    (if (##fl< (##f64vector-ref scratch 6) (##f64vector-ref scratch (##fx+ i 7)))
                        (##f64vector-set! scratch 6 (##f64vector-ref scratch (##fx+ i 7))))
                    (maximum (##fx+ i 1)))))
            (let assign ((i cycle))
              (if (##fx< i n)
                  (begin
                    (##f64vector-set! scratch (##fx+ i 7) (##f64vector-ref scratch 6))
                    (assign (##fx+ i 1))))))))))

;; Publish one already-solved key. Every owner is visited once, independent of
;; whether an IEEE public payload is self-equal or a cycle loses priority.
(define-prim (##thread-priority-apply! work index)
  (##declare (not interrupts-enabled) (not safe))
  (let* ((thread (##vector-ref (macro-priority-update-threads work) index))
         (queues (macro-priority-update-queues work))
         (offset (##vector-ref (macro-priority-update-offsets work) index))
         (floats (macro-thread-floats thread))
         (scratch (macro-priority-update-floats work))
         (changed? (##not (##fl= (macro-effective-priority floats)
                                (##f64vector-ref scratch (##fx+ index 7))))))
    (if (##fx= index 0)
        (begin
          (macro-base-priority-set! floats (macro-base-priority scratch))
          (macro-priority-boost-set! floats (macro-priority-boost scratch))
          (macro-quantum-used-set! floats (macro-quantum-used scratch))
          (macro-boosted-priority-set! floats (macro-boosted-priority scratch))))
    (macro-effective-priority-set! floats (##f64vector-ref scratch (##fx+ index 7)))
    (if changed?
        (begin
          (if (##vector-ref queues (##fx+ offset 1)) (##toq-reposition! thread))
          (if (##vector-ref queues offset) (##btq-reposition! thread))))))

;; Validate the entire source graph and reserve all physical mutation leases
;; before the first key store. Every failure releases without shared mutation.
(define-prim (##thread-priority-try! value kind work)
  (##declare (not interrupts-enabled) (not safe))
  (if (##not (macro-trylock-priority-update! work))
      #f
      (let* ((threads (macro-priority-update-threads work))
             (queues (macro-priority-update-queues work))
             (offsets (macro-priority-update-offsets work))
             (n (##vector-length threads))
             (size (##vector-length queues)))
        (if (##not (##vector-ref threads 0))
            (begin (macro-unlock-priority-update! work) #f)
            (let acquire-threads ((i 0))
          (cond ((##fx< i n)
                 (let ((thread (##vector-ref threads i)))
                   (if (macro-trylock-thread! thread)
                       (if (macro-initialized-thread? thread)
                           (acquire-threads (##fx+ i 1))
                           (##thread-priority-release! work (##fx+ i 1) 0 #f))
                       (##thread-priority-release! work i 0 #f))))
                (else
                 (let fill ((i 0))
                   (if (##fx< i n)
                       (let* ((thread (##vector-ref threads i))
                              (offset (##vector-ref offsets i))
                              (limit (##vector-ref offsets (##fx+ i 1))))
                         (##vector-set! queues offset (macro-thread-btq-container thread))
                         (##vector-set! queues (##fx+ offset 1) (macro-thread-toq-container thread))
                         (let owned ((q (macro-btq-deq-next thread)) (j (##fx+ offset 2)))
                           (cond ((##eq? q thread)
                                  (##vector-set! (macro-priority-update-counts work) i (##fx- j offset))
                                  (fill (##fx+ i 1)))
                                 ((##fx= j limit) (##thread-priority-release! work n 0 #f))
                                 (else (##vector-set! queues j q)
                                       (owned (macro-btq-deq-next q) (##fx+ j 1))))))
                       (let acquire-queues ((i 0))
                         (cond ((##fx< i size)
                                (if (or (##thread-priority-duplicate? work i)
                                        (macro-trylock-btq! (##vector-ref queues i)))
                                    (acquire-queues (##fx+ i 1))
                                    (##thread-priority-release! work n i #f)))
                               (else
                                (let validate ((i 0))
                                  (if (##fx< i n)
                                      (let ((btq (##vector-ref queues (##vector-ref offsets i))))
                                        (if (##eq? (and btq (macro-btq-owner btq))
                                                   (##vector-ref (macro-priority-update-owners work) i))
                                            (validate (##fx+ i 1))
                                            (##thread-priority-release! work n size #f)))
                                      (begin
                                        (##thread-priority-prepare! work value kind)
                                        (let commit ((i 0))
                                          (if (##fx< i n)
                                              (begin (##thread-priority-apply! work i)
                                                     (commit (##fx+ i 1)))
                                              (##thread-priority-release! work n size #t))))))))))))))))))

(define-prim (##thread-priority-update! thread value kind)
  (##declare (not interrupts-enabled))
  (let retry ()
    (let ((work (##thread-priority-plan thread value kind)))
      (##service-interrupts!)
      (if (##thread-priority-try! value kind work)
          (macro-thread-reschedule-if-needed!)
          (retry)))))

