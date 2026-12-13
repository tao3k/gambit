;;;============================================================================

;;; File: "io/copy.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Fused Unidirectional & Bidirectional Stream Copy
;;; (`fiber-io-copy!` & `fiber-io-copy-bidirectional!`)

;; Compact state-packed unidirectional copy loop (`cctx` + `tot` live across
;; parks -> zero out-of-line continuation frame descriptors).
;; `cctx` layout (14 slots, allocated once per `fiber-io-copy!` call):
;;   0: sfd       1: sched     2: s-fdc     3: s-hc      4: s-park-c
;;   5: dfd       6: d-fdc     7: d-hc      8: d-park-c  9: buf
;;  10: buf-size 11: state    12: dst      13: pvec (cached ptr-vec or #f)
(define (%io-fd-copy-loop! cctx tot)
  (let* ((state (vector-ref cctx 11))
         (rem (s32vector-ref state 1)))
    (cond
      ((and (fx= rem 0) (%io-raw-closed? (vector-ref cctx 2) (vector-ref cctx 3)))
       tot)
      ((%io-raw-closed? (vector-ref cctx 6) (vector-ref cctx 7))
       (error "fiber-io-copy!: destination stream is closed" (vector-ref cctx 12)))
      (else
       (let* ((pvec (or (vector-ref cctx 13)
                        (let ((i2 (%sched-io (vector-ref cctx 1))))
                          (if i2
                              (let ((pv (%ior-ptr-vec i2)))
                                (vector-set! cctx 13 pv)
                                pv)
                              #f))))
              (cur-ctx (%current-wctx))
              (rc (%io-c-fd-copy-nb!
                   pvec
                   (vector-ref cctx 0)
                   (vector-ref cctx 5)
                   (vector-ref cctx 9)
                   (vector-ref cctx 10)
                   state
                   cur-ctx))
              (ntot (+ tot (s32vector-ref state 2))))
         (cond
           ((fx= rc 0) ntot)
           ((fx= rc 1) (%io-fd-copy-loop! cctx ntot))
           ((fx= rc -1)
            (let ((seen-gen (%wctx-picked-n cur-ctx)))
              (%wctx-picked-n-set! cur-ctx #f)
              (if (%io-wait-fd-edge-fast!
                   (fxarithmetic-shift-left (vector-ref cctx 0) 1)
                   seen-gen
                   (vector-ref cctx 4))
                  (%io-fd-copy-loop! cctx ntot)
                  ntot)))
           ((fx= rc -2)
            (let ((seen-gen (%wctx-picked-n cur-ctx)))
              (%wctx-picked-n-set! cur-ctx #f)
              (if (%io-wait-fd-edge-fast!
                   (fxior (fxarithmetic-shift-left (vector-ref cctx 5) 1) 1)
                   seen-gen
                   (vector-ref cctx 8))
                  (%io-fd-copy-loop! cctx ntot)
                  (error "fiber-io-copy!: destination stream is closed"
                         (vector-ref cctx 12)))))
           ((fx<= rc -10000)
            (error "fiber-io-copy!: write failed" (fx- -10000 rc)))
           (else
            (if (%io-raw-closed? (vector-ref cctx 2) (vector-ref cctx 3))
                ntot
                (error "fiber-io-copy!: read failed" (fx- -10 rc))))))))))

;; Fused single-C-call FD-to-FD copy with dual-FD Dekker snapshots and
;; zero-loss/zero-duplication partial-write state across dst EAGAIN.
(define (%io-fd-copy-fused! sinfo dinfo buf buf-size dst)
  (let* ((sched (vector-ref sinfo 1))
         (s-fdc (vector-ref sinfo 2))
         (s-hc (vector-ref sinfo 3))
         (d-fdc (vector-ref dinfo 2))
         (d-hc (vector-ref dinfo 3))
         (ior0 (%sched-io sched))
         (cctx (vector
                (vector-ref sinfo 0)
                sched
                s-fdc
                s-hc
                (if s-hc s-hc s-fdc)
                (vector-ref dinfo 0)
                d-fdc
                d-hc
                (if d-hc d-hc d-fdc)
                buf
                buf-size
                (make-s32vector 3 0)
                dst
                (if ior0 (%ior-ptr-vec ior0) #f))))
    (%io-fd-copy-loop! cctx 0)))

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

;; State-packed single-fiber dual-direction fused bidirectional copy helpers.
;; `bctx` layout (17 slots, allocated once per `fiber-io-copy-bidirectional!` call):
;;   0: a         1: b         2: fda       3: fdb       4: sched
;;   5: a-fdc     6: a-hc      7: a-park-c  8: b-fdc     9: b-hc
;;  10: b-park-c 11: buf-ab   12: buf-ba   13: buf-size 14: state (s32vector 12)
;;  15: pvec     16: w2info (reusable 11-slot 2-FD wait descriptor)
(define (%io-fd-bidir-wait1! bctx)
  (let* ((state (vector-ref bctx 14))
         (fd-dir (s32vector-ref state 8))
         (wfd (fxarithmetic-shift-right fd-dir 1))
         (wcl (if (fx= wfd (vector-ref bctx 2))
                  (vector-ref bctx 7)
                  (vector-ref bctx 10))))
    (if (%io-wait-fd-edge-fast! fd-dir (s32vector-ref state 9) wcl)
        #t
        (let* ((st (vector-ref bctx 14))
               (fdir (s32vector-ref st 8))
               (fd (fxarithmetic-shift-right fdir 1)))
          (if (not (fx= (fxand fdir 1) 0))
              (error "fiber-io-copy-bidirectional!: destination stream is closed"
                     (if (fx= fd (vector-ref bctx 2))
                         (vector-ref bctx 0)
                         (vector-ref bctx 1)))
              (if (fx= fd (vector-ref bctx 2))
                  (begin
                    (s32vector-set! st 4 2)
                    (%io-any-shutdown-write! (vector-ref bctx 1)))
                  (begin
                    (s32vector-set! st 5 2)
                    (%io-any-shutdown-write! (vector-ref bctx 0)))))))))

(define (%io-fd-bidir-err! bctx rc)
  (cond
    ((fx= rc -30001)
     (error "fiber-io-copy-bidirectional!: destination stream is closed" (vector-ref bctx 1)))
    ((fx= rc -30002)
     (error "fiber-io-copy-bidirectional!: destination stream is closed" (vector-ref bctx 0)))
    ((fx<= rc -20000)
     (error "fiber-io-copy-bidirectional!: write failed" (fx- -20000 rc)))
    ((fx<= rc -10000)
     (error "fiber-io-copy-bidirectional!: write failed" (fx- -10000 rc)))
    ((fx<= rc -2000)
     (if (%io-raw-closed? (vector-ref bctx 8) (vector-ref bctx 9))
         (begin
           (s32vector-set! (vector-ref bctx 14) 5 2)
           (%io-any-shutdown-write! (vector-ref bctx 0)))
         (error "fiber-io-copy-bidirectional!: read failed" (fx- -2000 rc))))
    (else
     (if (%io-raw-closed? (vector-ref bctx 5) (vector-ref bctx 6))
         (begin
           (s32vector-set! (vector-ref bctx 14) 4 2)
           (%io-any-shutdown-write! (vector-ref bctx 1)))
         (error "fiber-io-copy-bidirectional!: read failed" (fx- -1000 rc))))))

;; Hot bidirectional copy loop: single 2-arg C step (with fused closed precheck
;; and C-side w2info fill on rc==5), keeping only `(bctx tot-ab tot-ba)` live
;; across all single-FD and 2-FD parks -> zero out-of-line continuation frames.
(define (%io-fd-bidir-loop! bctx tot-ab tot-ba)
  (let* ((pvec (or (vector-ref bctx 15)
                   (let ((i2 (%sched-io (vector-ref bctx 4))))
                     (if i2
                         (let ((pv (%ior-ptr-vec i2)))
                           (vector-set! bctx 15 pv)
                           pv)
                         #f))))
         (rc (%io-c-fd-bidir-step-ctx! pvec bctx))
         (state (vector-ref bctx 14))
         (nab (+ tot-ab (s32vector-ref state 6)))
         (nba (+ tot-ba (s32vector-ref state 7))))
    (cond
      ((fx= rc 0) (values nab nba))
      ((fx= rc 1) (%io-fd-bidir-loop! bctx nab nba))
      ((fx= rc 4)
       (%io-fd-bidir-wait1! bctx)
       (%io-fd-bidir-loop! bctx nab nba))
      ((fx= rc 5)
       (%io-wait-2fd-edge-info! (vector-ref bctx 16))
       (%io-fd-bidir-loop! bctx nab nba))
      ((fx= rc 2)
       (%io-any-shutdown-write! (vector-ref bctx 1))
       (s32vector-set! (vector-ref bctx 14) 4 2)
       (%io-fd-bidir-loop! bctx nab nba))
      ((fx= rc 3)
       (%io-any-shutdown-write! (vector-ref bctx 0))
       (s32vector-set! (vector-ref bctx 14) 5 2)
       (%io-fd-bidir-loop! bctx nab nba))
      (else
       (%io-fd-bidir-err! bctx rc)
       (%io-fd-bidir-loop! bctx nab nba)))))

;; Single-fiber dual-direction fused bidirectional copy engine (1:1 Tokio
;; CopyBidirectional architecture): zero nursery/spawn/join overhead and zero
;; cross-core FD cache-line contention, with state-packed zero-OFD hot loop,
;; register-only single-FD park, and reusable-descriptor 2-FD 4-state Dekker wait.
(define (%io-fd-bidir-fused! a b ainfo binfo buf-size)
  (let* ((sched (vector-ref ainfo 1))
         (a-fdc (vector-ref ainfo 2))
         (a-hc (vector-ref ainfo 3))
         (b-fdc (vector-ref binfo 2))
         (b-hc (vector-ref binfo 3))
         (ior0 (%sched-io sched))
         (w2info (vector 0 #f -1 #f 0 #f -1 #f #f #f sched))
         (bctx (vector
                a
                b
                (vector-ref ainfo 0)
                (vector-ref binfo 0)
                sched
                a-fdc
                a-hc
                (if a-hc a-hc a-fdc)
                b-fdc
                b-hc
                (if b-hc b-hc b-fdc)
                (make-u8vector buf-size 0)
                (make-u8vector buf-size 0)
                buf-size
                (make-s32vector 12 0)
                (if ior0 (%ior-ptr-vec ior0) #f)
                w2info)))
    (%io-fd-bidir-loop! bctx 0 0)))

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
