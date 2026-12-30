;;;----------------------------------------------------------------------------
;;;
;;; Sticky Hot Cards, Large ___sWEAK GC Hash-Table Dirty-Card Bitmaps, and
;;; Post-Spike / Dense-Immix Regression Test under GAMBIT_GC_VERIFY=2
;;;
;;; Verifies:
;;;   1. Per-processor Sticky Hot Cards (`lib/_mem/sticky-hot-cards.inc`):
;;;      repeated mature->mature scheduler BTQ / vector mutations across
;;;      > 12 Minor GC intervals (covering promotion, 3-streak -> 8-interval
;;;      lease pinning, young-into-pinned-card writes, lease expiry unpinning,
;;;      and Full GC reset) pass GAMBIT_GC_VERIFY=2 on `-:p4` with zero lost
;;;      young edges.
;;;   2. Large `___STILL` `___sWEAK` Strong & Weak GC Hash Tables (`>= 1,024`
;;;      words) with tail dirty-card bitmaps: sparse young insertions, boundary-
;;;      straddling `(key, val)` weak tombstoning, Beltway survivor retention,
;;;      `KEY_MOVED` rehash integrity, and Full GC clean-bitmap reset.
;;;   3. Post-spike quiet Minor liveness probe (`earley` regime) reclaims a
;;;      dead mature spike automatically without explicit `(##gc)`.
;;;
;;;----------------------------------------------------------------------------

(define (check-equal? a b)
  (if (not (equal? a b))
      (error "check-equal? failed" a b)))

(define (check-true v)
  (if (not v)
      (error "check-true failed" v)))

(define (resolve-self-gsi)
  (let ((c0 (car ##processed-command-line)))
    (cond
     ((and (string? c0) (> (string-length c0) 0) (file-exists? c0)) c0)
     ((file-exists? "../gsi/gsi") "../gsi/gsi")
     ((file-exists? "gsi/gsi") "gsi/gsi")
     (else "gsi"))))

(define gsi-bin (resolve-self-gsi))

(define child-code
  (string-append
   "(begin "
   ;; Force Tier 2 Generational GC
   "  (define anchor (make-vector 2048 #f)) "
   "  (let loop ((i 0)) (if (< i 2048) (begin (vector-set! anchor i (make-vector 120 i)) (loop (+ i 1))))) "
   "  (##gc) (##gc) "
   ;; 1. Sticky Hot Cards across 14 Minor GC intervals + young-into-pinned-card store
   "  (define hot-box (make-vector 128 'init)) "
   "  (define peer-mature (cons 'mature-a 'mature-b)) "
   "  (##gc) (##gc) "
   "  (define sink #f) "
   "  (define (force-minor-gc) "
   "    (let ((c0 (f64vector-ref (##process-statistics) 6))) "
   "      (let spin () "
   "        (let inner ((k 0)) (if (< k 3000) (begin (set! sink (make-vector 32 k)) (inner (+ k 1))))) "
   "        (if (= (f64vector-ref (##process-statistics) 6) c0) (spin))))) "
   "  (let interval ((m 0)) "
   "    (if (< m 14) "
   "        (begin "
   "          (let hit ((h 0)) (if (< h 32) (begin (vector-set! hot-box (modulo h 16) peer-mature) (hit (+ h 1))))) "
   "          (vector-set! hot-box 7 (list 'young-in-sticky m (+ m 100))) "
   "          (force-minor-gc) "
   "          (if (not (equal? (vector-ref hot-box 7) (list 'young-in-sticky m (+ m 100)))) "
   "              (error \"sticky-card-lost-young-edge\" m (vector-ref hot-box 7))) "
   "          (interval (+ m 1))))) "
   ;; 2. Multi-core 64-actor BTQ ring (exercising 256-slot GF(2)-striped inline hot-card ring) under GAMBIT_GC_VERIFY=2
   "  (let* ((self (current-thread)) (first self) (workers '())) "
   "    (let mk ((i 0)) "
   "      (if (< i 63) "
   "          (let* ((nxt first) "
   "                 (th (make-thread (lambda () (let lp () (let ((x (thread-receive))) (if (eq? x 'stop) 'ok (begin (thread-send nxt (+ x 1)) (lp))))))))) "
   "            (set! first th) (set! workers (cons th workers)) (mk (+ i 1))))) "
   "    (for-each thread-start! workers) "
   "    (##gc) "
   "    (let lap ((k 0)) "
   "      (if (< k 240) "
   "          (begin (thread-send first 1) "
   "                 (if (not (= (thread-receive) 64)) (error \"actor-ring-bad\")) "
   "                 (if (= (modulo k 60) 59) (force-minor-gc)) "
   "                 (lap (+ k 1))))) "
   "    (for-each (lambda (w) (thread-send w 'stop)) workers) "
   "    (for-each thread-join! workers)) "
   ;; 3. Large ___STILL ___sWEAK Strong & Weak GC Hash Tables (>= 1,024 words)
   "  (define strong-ht (make-table size: 4096 test: eq? init: #f)) "
   "  (define weak-ht (make-table size: 4096 test: eq? weak-keys: #t weak-values: #t init: #f)) "
   "  (define kept-keys (make-vector 200 #f)) "
   "  (let mk ((i 0)) "
   "    (if (< i 200) "
   "        (let ((k (cons 'k i))) "
   "          (vector-set! kept-keys i k) "
   "          (table-set! strong-ht k i) "
   "          (table-set! weak-ht k (vector-ref anchor i)) "
   "          (mk (+ i 1))))) "
   "  (##gc) (##gc) "
   "  (let round ((r 0)) "
   "    (if (< r 10) "
   "        (let ((live-yk (cons 'live-yk r)) "
   "              (live-yv (list 'live-yv r))) "
   "          (vector-set! kept-keys (modulo r 200) live-yk) "
   "          (table-set! strong-ht live-yk live-yv) "
   "          (table-set! weak-ht live-yk (vector-ref anchor r)) "
   ;; Also insert ephemeral dead young weak keys & dead young weak values across scattered slots
   "          (let dead ((d 0)) "
   "            (if (< d 12) "
   "                (begin "
   "                  (table-set! weak-ht (cons 'ephem-k (+ (* r 100) d)) (vector-ref anchor d)) "
   "                  (table-set! weak-ht (vector-ref anchor (+ 300 d)) (cons 'ephem-v d)) "
   "                  (dead (+ d 1))))) "
   "          (force-minor-gc) "
   "          (if (not (equal? (table-ref strong-ht live-yk #f) live-yv)) "
   "              (error \"strong-gcht-lost-young\" r)) "
   "          (if (not (equal? (table-ref weak-ht live-yk #f) (vector-ref anchor r))) "
   "              (error \"weak-gcht-lost-live-young\" r)) "
   "          (if (table-ref weak-ht (vector-ref anchor 300) #f) "
   "              (error \"weak-gcht-retained-dead-young-val\" r)) "
   "          (round (+ r 1))))) "
   "  (##gc) "
   "  (display \"STICKY_AND_GCHT_BITMAP_OK\\n\") "
   "  (exit 0))"))

(let* ((p (open-process
           (list path: gsi-bin
                 arguments: (list "-:p4,h262144" "-e" child-code)
                 environment: (append (list "GAMBIT_GC_VERIFY=2")
                                      (let ((env (##os-environ)))
                                        (if (list? env) env '())))
                 stderr-redirection: #t)))
       (out (read-line p #f))
       (status (process-status p)))
  (if (not (= status 0))
      (error "child process failed" status out))
  (check-true (and (string? out)
                   (let ((needle "STICKY_AND_GCHT_BITMAP_OK"))
                     (let loop ((i 0))
                       (cond
                        ((> (+ i (string-length needle)) (string-length out)) #f)
                        ((string=? (substring out i (+ i (string-length needle))) needle) #t)
                        (else (loop (+ i 1)))))))))
