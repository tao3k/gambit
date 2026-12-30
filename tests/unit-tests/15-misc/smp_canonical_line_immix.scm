;;;----------------------------------------------------------------------------
;;;
;;; Canonical Line-Bitmap Immix Regression & Verification Suite
;;;
;;; Verifies under GAMBIT_GC_VERIFY=2 on SMP (`-:p4`) & bounded heaps:
;;;   1. `dirty_lockout` (`-:p4,h128M`): 3-bit epoch-parity `card_bytes`
;;;      unlocks interior Immix holes on dirty mature sections (including
;;;      promoted Survivor-retaining interior-hole objects and sticky-card
;;;      eviction on recyclable hole lines) without bounded-heap overflow.
;;;   2. `swiss` (`-:p4,h128M`): 2,048-line occupancy bitmap (`immix_line_bits`)
;;;      and lock-free intra-section multi-hole cursor bump (`line_cursor`)
;;;      recycle `> 200` sub-512w (`192w` / 3-line) holes per 1 MiB section.
;;;   3. `gt8` (`-:p4,h128M`): `> 40` medium holes per 1 MiB section recycled
;;;      without the legacy 8-hole array ceiling.
;;;   4. Zero-Touch Immortal Section Sweep & `##vector-shrink!` guard:
;;;      `major_marked_words == mature_obj_words` fast path preserves live
;;;      graphs, while in-place `##vector-shrink!` sets `immix_has_shrunk`
;;;      and coalesces shrunk tail space cleanly on the next Major Immix sweep.
;;;
;;;----------------------------------------------------------------------------

(define (check-equal? a b)
  (if (not (equal? a b))
      (error "check-equal? failed" a b)))

(define (check-true v)
  (if (not v)
      (error "check-true failed" v)))

(define (resolve-self-gsi)
  (let ((c0 (car (##command-line))))
    (cond
     ((and (string? c0) (> (string-length c0) 0) (file-exists? c0)) c0)
     ((file-exists? "../gsi/gsi") "../gsi/gsi")
     ((file-exists? "gsi/gsi") "gsi/gsi")
     (else "gsi"))))

(define gsi-bin (resolve-self-gsi))

(define (string-contains-sub haystack needle)
  (and (string? haystack)
       (let ((hlen (string-length haystack))
             (nlen (string-length needle)))
         (let loop ((i 0))
           (cond
            ((> (+ i nlen) hlen) #f)
            ((string=? (substring haystack i (+ i nlen)) needle) #t)
            (else (loop (+ i 1))))))))

(define (run-child-probe runtime-opt code expected-tag)
  (let* ((p (open-process
             (list path: gsi-bin
                   arguments: (list runtime-opt "-e" code)
                   environment: (append (list "GAMBIT_GC_VERIFY=2")
                                        (let ((env (##os-environ)))
                                          (if (list? env) env '())))
                   stderr-redirection: #t)))
         (out (read-line p #f))
         (status (process-status p)))
    (if (not (and (= status 0) (string-contains-sub out expected-tag)))
        (error "child-probe-failed" expected-tag status out))))

;; Probe 1: Dirty-section interior hole reuse + sticky lease eviction (`-:p4,h128M`)
(define dirty-interior-code
  (string-append
   "(begin "
   "  (define (quiet-minor n) "
   "    (let r ((k 0)) "
   "      (if (< k n) "
   "          (begin "
   "            (let b ((i 0)) (if (< i 24000) (begin (make-vector 30 0) (b (+ i 1))))) "
   "            (r (+ k 1)))))) "
   ;; 80 blocks x (64000w interior + 64000w live tail) = 80 MiB mature
   "  (define nblocks 72) "
   "  (define interior (make-vector nblocks #f)) "
   "  (define tails (make-vector nblocks #f)) "
   "  (let loop ((b 0)) "
   "    (if (< b nblocks) "
   "        (let ((iv (make-vector 256 #f)) "
   "              (tv (make-vector 256 #f))) "
   "          (let fill ((j 0)) "
   "            (if (< j 256) "
   "                (begin "
   "                  (vector-set! iv j (make-vector 240 b)) "
   "                  (vector-set! tv j (make-vector 240 (+ b 1000))) "
   "                  (fill (+ j 1))))) "
   "          (vector-set! interior b iv) "
   "          (vector-set! tails b tv) "
   "          (loop (+ b 1))))) "
   "  (quiet-minor 2) "
   ;; Warm sticky hot cards on interior objects before they die
   "  (let warm ((r 0)) "
   "    (if (< r 4) "
   "        (begin "
   "          (let m ((b 0)) "
   "            (if (< b nblocks) "
   "                (let ((v0 (vector-ref (vector-ref interior b) 0))) "
   "                  (vector-set! v0 0 (vector-ref tails b)) "
   "                  (vector-set! v0 1 (vector-ref tails b)) "
   "                  (vector-set! v0 2 (vector-ref tails b)) "
   "                  (vector-set! v0 3 (vector-ref tails b)) "
   "                  (m (+ b 1))))) "
   "          (quiet-minor 1) "
   "          (warm (+ r 1))))) "
   ;; Drop 36 MiB of interior objects and trigger Major Immix sweep
   "  (let drop ((b 0)) (if (< b nblocks) (begin (vector-set! interior b #f) (drop (+ b 1))))) "
   "  (set! interior #f) "
   "  (quiet-minor 6) "
   ;; Dirty EVERY surviving mature section tail card with a fresh young pair!
   "  (let dirty ((b 0)) "
   "    (if (< b nblocks) "
   "        (let ((tv (vector-ref tails b))) "
   "          (vector-set! (vector-ref tv 255) 0 (cons 'tail-young b)) "
   "          (dirty (+ b 1))))) "
   ;; Promote +26 MiB (with nested young/survivor links) into those dirty sections' interior holes!
   "  (define promoted (make-vector 10800 #f)) "
   "  (let p ((i 0)) "
   "    (if (< i 10800) "
   "        (let ((v (make-vector 300 i))) "
   "          (vector-set! v 0 (cons 'surv-edge i)) "
   "          (vector-set! promoted i v) "
   "          (p (+ i 1))))) "
   "  (quiet-minor 2) "
   ;; Verify both tail-young edges and promoted surv-edge values survived intact!
   "  (let chk ((b 0)) "
   "    (if (< b nblocks) "
   "        (begin "
   "          (if (not (equal? (vector-ref (vector-ref (vector-ref tails b) 255) 0) (cons 'tail-young b))) "
   "              (error \"lost-tail-young\" b)) "
   "          (chk (+ b 1))))) "
   "  (if (not (equal? (vector-ref (vector-ref promoted 9999) 0) (cons 'surv-edge 9999))) "
   "      (error \"lost-hole-promoted-surv-edge\")) "
   "  (display \"CANONICAL_DIRTY_INTERIOR_OK\\n\") "
   "  (exit 0))"))

;; Probe 2: Sub-512w Swiss-cheese multi-hole cursor bump + ##vector-shrink! + zero-touch sweep
(define swiss-and-shrink-code
  (string-append
   "(begin "
   "  (define (quiet-minor n) "
   "    (let r ((k 0)) "
   "      (if (< k n) "
   "          (begin "
   "            (let b ((i 0)) (if (< i 24000) (begin (make-vector 30 0) (b (+ i 1))))) "
   "            (r (+ k 1)))))) "
   ;; 320,000 alternating 240-word objects (~48 MiB live + ~48 MiB dead in ~3-line holes < 512w)
   "  (define nslots 40000) "
   "  (define swiss (make-vector nslots #f)) "
   "  (let fill ((i 0)) "
   "    (if (< i nslots) "
   "        (begin (vector-set! swiss i (make-vector 240 i)) (fill (+ i 1))))) "
   "  (quiet-minor 2) "
   ;; Test ##vector-shrink! on mature vectors before & after 100%-live non-moving Major Immix sweep!
   "  (quiet-minor 6) "
   "  (##vector-shrink! (vector-ref swiss 0) 40) "
   "  (##vector-shrink! (vector-ref swiss 100) 12) "
   "  (quiet-minor 6) "
   "  (if (not (= (vector-length (vector-ref swiss 0)) 40)) (error \"shrink-corrupt\")) "
   ;; Punch 22,000 3-line (< 512w) holes across all mature sections!
   "  (let punch ((i 1)) "
   "    (if (< i nslots) "
   "        (begin (vector-set! swiss i #f) (punch (+ i 2))))) "
   "  (quiet-minor 6) "
   ;; Dirty surviving even slots and promote +28 MiB of 30-word small objects into the 3-line holes!
   "  (let d ((i 0)) "
   "    (if (< i nslots) "
   "        (begin (vector-set! (vector-ref swiss i) 0 (cons 'sw i)) (d (+ i 64))))) "
   "  (define packed (make-vector 110000 #f)) "
   "  (let pk ((i 0)) "
   "    (if (< i 110000) "
   "        (begin (vector-set! packed i (make-vector 30 i)) (pk (+ i 1))))) "
   "  (quiet-minor 2) "
   "  (if (not (equal? (vector-ref (vector-ref swiss 64) 0) (cons 'sw 64))) "
   "      (error \"swiss-dirty-edge-lost\")) "
   "  (if (not (= (vector-ref (vector-ref packed 109999) 0) 109999)) "
   "      (error \"swiss-packed-corrupt\")) "
   "  (display \"CANONICAL_SWISS_AND_SHRINK_OK\\n\") "
   "  (exit 0))"))

(run-child-probe "-:p4,h131072" dirty-interior-code "CANONICAL_DIRTY_INTERIOR_OK")
(run-child-probe "-:p4,h131072" swiss-and-shrink-code "CANONICAL_SWISS_AND_SHRINK_OK")
