;;;============================================================================

;;; File: "io/copy.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Fused Unidirectional & Bidirectional Stream Copy
;;; (`fiber-io-copy!` & `fiber-io-copy-bidirectional!`)

;; Fused single-C-call FD-to-FD copy loop with dual-FD Dekker snapshots
;; and zero-loss/zero-duplication partial-write state across dst EAGAIN.
;; Uses register-only `%io-wait-fd-edge-fast!` on both read and write parks.
(define (%io-fd-copy-fused! sinfo dinfo buf buf-size dst)
  (let* ((sfd (vector-ref sinfo 0))
         (sched (vector-ref sinfo 1))
         (s-fdc (vector-ref sinfo 2))
         (s-hc (vector-ref sinfo 3))
         (s-park-c (if s-hc s-hc s-fdc))
         (dfd (vector-ref dinfo 0))
         (d-fdc (vector-ref dinfo 2))
         (d-hc (vector-ref dinfo 3))
         (d-park-c (if d-hc d-hc d-fdc))
         (state (make-s32vector 3 0))
         (ior0 (%sched-io sched)))
    (let lp ((tot 0) (pvec (if ior0 (%ior-ptr-vec ior0) #f)))
      (let ((rem (s32vector-ref state 1)))
        (cond
          ((and (fx= rem 0) (%io-raw-closed? s-fdc s-hc))
           tot)
          ((%io-raw-closed? d-fdc d-hc)
           (error "fiber-io-copy!: destination stream is closed" dst))
          (else
           (let* ((pvec (or pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f))))
                  (cur-ctx (%current-wctx))
                  (rc (%io-c-fd-copy-nb! pvec sfd dfd buf buf-size state cur-ctx))
                  (ntot (+ tot (s32vector-ref state 2))))
             (cond
               ((fx= rc 0) ntot)
               ((fx= rc 1) (lp ntot pvec))
               ((fx= rc -1)
                (let ((seen-gen (%wctx-picked-n cur-ctx)))
                  (%wctx-picked-n-set! cur-ctx #f)
                  (if (%io-wait-fd-edge-fast! (fxarithmetic-shift-left sfd 1) seen-gen s-park-c)
                      (lp ntot pvec)
                      ntot)))
               ((fx= rc -2)
                (let ((seen-gen (%wctx-picked-n cur-ctx)))
                  (%wctx-picked-n-set! cur-ctx #f)
                  (if (%io-wait-fd-edge-fast! (fxior (fxarithmetic-shift-left dfd 1) 1) seen-gen d-park-c)
                      (lp ntot pvec)
                      (error "fiber-io-copy!: destination stream is closed" dst))))
               ((fx<= rc -10000)
                (error "fiber-io-copy!: write failed" (fx- -10000 rc)))
               (else
                (if (%io-raw-closed? s-fdc s-hc)
                    ntot
                    (error "fiber-io-copy!: read failed" (fx- -10 rc))))))))))))

(define (fiber-io-copy! src dst #!optional (buf-size 65536))
  (if (or (not (fixnum? buf-size)) (fx< buf-size 1))
      (error "fiber-io-copy!: expected positive fixnum buf-size" buf-size))
  (let ((buf (make-u8vector buf-size 0))
        (sinfo (%io-raw-fd-info src))
        (dinfo (%io-raw-fd-info dst)))
    (if (and sinfo dinfo (eq? (vector-ref sinfo 1) (vector-ref dinfo 1)))
        (%io-fd-copy-fused! sinfo dinfo buf buf-size dst)
        (let lp ((tot 0))
          (let ((n (%io-any-read! src buf 0 buf-size #f #f)))
            (if (fx<= n 0)
                tot
                (begin
                  (%io-any-write-all! dst buf 0 n #f #f)
                  (lp (+ tot n)))))))))

;; Single-fiber dual-direction fused bidirectional copy engine (1:1 Tokio
;; CopyBidirectional architecture): zero nursery/spawn/join overhead and zero
;; cross-core FD cache-line contention, with register-only single-FD park and
;; 2-FD 4-state Dekker wait when both directions simultaneously block on EAGAIN.
(define (%io-fd-bidir-fused! a b ainfo binfo buf-size)
  (let* ((fda (vector-ref ainfo 0))
         (sched (vector-ref ainfo 1))
         (a-fdc (vector-ref ainfo 2))
         (a-hc (vector-ref ainfo 3))
         (a-park-c (if a-hc a-hc a-fdc))
         (fdb (vector-ref binfo 0))
         (b-fdc (vector-ref binfo 2))
         (b-hc (vector-ref binfo 3))
         (b-park-c (if b-hc b-hc b-fdc))
         (buf-ab (make-u8vector buf-size 0))
         (buf-ba (make-u8vector buf-size 0))
         (state (make-s32vector 12 0))
         (ior0 (%sched-io sched)))
    (let lp ((tot-ab 0) (tot-ba 0) (pvec (if ior0 (%ior-ptr-vec ior0) #f)))
      (let ((ab-rlen (s32vector-ref state 1))
            (ba-rlen (s32vector-ref state 3))
            (ab-done (s32vector-ref state 4))
            (ba-done (s32vector-ref state 5)))
        (if (and (fx= ab-done 0) (fx= ab-rlen 0) (%io-raw-closed? a-fdc a-hc))
            (begin
              (s32vector-set! state 4 2)
              (%io-any-shutdown-write! b)
              (set! ab-done 2)))
        (if (and (fx= ba-done 0) (fx= ba-rlen 0) (%io-raw-closed? b-fdc b-hc))
            (begin
              (s32vector-set! state 5 2)
              (%io-any-shutdown-write! a)
              (set! ba-done 2)))
        (cond
          ((and (fx= ab-done 2) (fx= ba-done 2))
           (values tot-ab tot-ba))
          ((and (fx> ab-rlen 0) (%io-raw-closed? b-fdc b-hc))
           (error "fiber-io-copy-bidirectional!: destination stream is closed" b))
          ((and (fx> ba-rlen 0) (%io-raw-closed? a-fdc a-hc))
           (error "fiber-io-copy-bidirectional!: destination stream is closed" a))
          (else
           (let* ((pvec (or pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f))))
                  (rc (%io-c-fd-bidir-step! pvec fda fdb buf-ab buf-ba buf-size state))
                  (nab (+ tot-ab (s32vector-ref state 6)))
                  (nba (+ tot-ba (s32vector-ref state 7))))
             (cond
               ((fx= rc 0) (values nab nba))
               ((fx= rc 1) (lp nab nba pvec))
               ((fx= rc 2)
                (%io-any-shutdown-write! b)
                (s32vector-set! state 4 2)
                (lp nab nba pvec))
               ((fx= rc 3)
                (%io-any-shutdown-write! a)
                (s32vector-set! state 5 2)
                (lp nab nba pvec))
               ((fx= rc 4)
                (let* ((fd-dir (s32vector-ref state 8))
                       (wfd (fxarithmetic-shift-right fd-dir 1))
                       (wwr (not (fx= (fxand fd-dir 1) 0)))
                       (wseen (s32vector-ref state 9))
                       (wcl (if (fx= wfd fda) a-park-c b-park-c)))
                  (if (%io-wait-fd-edge-fast! fd-dir wseen wcl)
                      (lp nab nba pvec)
                      (if wwr
                          (error "fiber-io-copy-bidirectional!: destination stream is closed"
                                 (if (fx= wfd fda) a b))
                          (begin
                            (if (fx= wfd fda)
                                (begin (s32vector-set! state 4 2) (%io-any-shutdown-write! b))
                                (begin (s32vector-set! state 5 2) (%io-any-shutdown-write! a)))
                            (lp nab nba pvec))))))
               ((fx= rc 5)
                (let* ((fd1-dir (s32vector-ref state 8))
                       (fd1 (fxarithmetic-shift-right fd1-dir 1))
                       (w1 (not (fx= (fxand fd1-dir 1) 0)))
                       (s1 (s32vector-ref state 9))
                       (cl1 (if (fx= fd1 fda) a-park-c b-park-c))
                       (fd2-dir (s32vector-ref state 10))
                       (fd2 (fxarithmetic-shift-right fd2-dir 1))
                       (w2 (not (fx= (fxand fd2-dir 1) 0)))
                       (s2 (s32vector-ref state 11))
                       (cl2 (if (fx= fd2 fda) a-park-c b-park-c)))
                  (%io-wait-2fd-edge! sched fd1 w1 s1 cl1 fd2 w2 s2 cl2)
                  (lp nab nba pvec)))
               ((fx<= rc -20000)
                (error "fiber-io-copy-bidirectional!: write failed" (fx- -20000 rc)))
               ((fx<= rc -10000)
                (error "fiber-io-copy-bidirectional!: write failed" (fx- -10000 rc)))
               ((fx<= rc -2000)
                (if (%io-raw-closed? b-fdc b-hc)
                    (begin (s32vector-set! state 5 2) (%io-any-shutdown-write! a) (lp nab nba pvec))
                    (error "fiber-io-copy-bidirectional!: read failed" (fx- -2000 rc))))
               (else
                (if (%io-raw-closed? a-fdc a-hc)
                    (begin (s32vector-set! state 4 2) (%io-any-shutdown-write! b) (lp nab nba pvec))
                    (error "fiber-io-copy-bidirectional!: read failed" (fx- -1000 rc))))))))))))

;; Full-duplex concurrent copy between two borrowed bidirectional streams `a` and `b`.
;; Propagates asymmetric EOF via `shutdown(..., 'write)` without closing either stream.
;; Uses single-fiber dual-direction fused C copy when both endpoints are raw FDs on the
;; same scheduler; falls back to two-fiber copy for custom/buffered stream wrappers.
;; Returns `(values a->b-bytes b->a-bytes)`.
(define (fiber-io-copy-bidirectional! a b #!optional (buf-size 65536))
  (if (or (not (fixnum? buf-size)) (fx< buf-size 1))
      (error "fiber-io-copy-bidirectional!: expected positive fixnum buf-size" buf-size))
  (let ((ainfo (%io-raw-fd-info a))
        (binfo (%io-raw-fd-info b)))
    (if (and ainfo binfo
             (eq? (vector-ref ainfo 1) (vector-ref binfo 1))
             (macro-if-c-compiled #t #f))
        (%io-fd-bidir-fused! a b ainfo binfo buf-size)
        (let ((n-ab 0)
              (n-ba 0))
          (with-nursery
           (lambda (nu)
             (fiber-spawn
              (lambda ()
                (set! n-ba (fiber-io-copy! b a buf-size))
                (%io-any-shutdown-write! a))
              nu)
             (set! n-ab (fiber-io-copy! a b buf-size))
             (%io-any-shutdown-write! b)))
          (values n-ab n-ba)))))

;;;============================================================================
