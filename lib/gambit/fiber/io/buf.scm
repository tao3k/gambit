;;;============================================================================

;;; File: "io/buf.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; High-Throughput Buffered Async I/O & Stream Copy
;;; (`fiber-buf-reader`, `fiber-buf-writer`, `fiber-io-copy!`,
;;;  `fiber-io-copy-bidirectional!`)
;;;
;;; Works polymorphically across ALL async byte-stream types (`fiber-tcp-stream`,
;;; `fiber-unix-stream`, `fiber-fd-stream`, `fiber-stream-reader`,
;;; `fiber-stream-writer`, and `fiber-buf-reader`/`fiber-buf-writer`) with:
;;;   - SIMD `memchr(3)` / `memmove(3)` fast line & delimiter scanning
;;;   - Zero-copy large-read / large-write bypass when buffer is empty
;;;   - Zero lost or duplicated bytes on timeout / partial flush
;;;   - Optional `max-bytes` OOM guard on `read-until!` / `read-line!`
;;;   - Asymmetric `SHUT_WR` half-close bidirectional copy with borrowed semantics

(define-type fiber-buf-reader
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000003C
  constructor: %make-fiber-buf-reader
  predicate: fiber-buf-reader?
  (inner %fbr-inner)
  (buf   %fbr-buf   %fbr-buf-set!)
  (pos   %fbr-pos   %fbr-pos-set!)
  (end   %fbr-end   %fbr-end-set!)
  (cap   %fbr-cap   %fbr-cap-set!)
  (fd    %fbr-fd)
  (sched %fbr-sched)
  (fdc   %fbr-fdc)
  (hc    %fbr-hc))

(define-type fiber-buf-writer
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000003D
  constructor: %make-fiber-buf-writer
  predicate: fiber-buf-writer?
  (inner %fbw-inner)
  (buf   %fbw-buf)
  (len   %fbw-len   %fbw-len-set!)
  (cap   %fbw-cap)
  (fd    %fbw-fd)
  (sched %fbw-sched)
  (fdc   %fbw-fdc)
  (hc    %fbw-hc))

;; Private sentinel avoiding per-call heap allocation on timeout checks.
(define %BUF-TO-TAG (cons 'buf-to '()))

;; Extract raw FD metadata #(fd sched fd-closed half-closed) for FD-backed streams,
;; or #f for wrapper streams (e.g. nested fiber-buf-reader/writer).
(define (%io-raw-fd-info s)
  (cond
    ((fiber-stream-reader? s)
     (vector (%fstrr-fd s) (%fstrr-sched s) (%fstrr-fd-closed s) (%fstrr-half-closed s)))
    ((fiber-stream-writer? s)
     (vector (%fstrw-fd s) (%fstrw-sched s) (%fstrw-fd-closed s) (%fstrw-half-closed s)))
    ((fiber-tcp-stream? s)
     (vector (%ftcps-fd s) (%ftcps-sched s) (%ftcps-closed s) #f))
    ((fiber-unix-stream? s)
     (vector (%funixs-fd s) (%funixs-sched s) (%funixs-closed s) #f))
    ((fiber-fd-stream? s)
     (vector (%ffds-fd s) (%ffds-sched s) (%ffds-closed s) #f))
    (else #f)))

(define (%io-raw-closed? fd-closed half-closed)
  (or (not (fx= (%fxatom-load-acq fd-closed) 0))
      (and half-closed (not (fx= (%fxatom-load-acq half-closed) 0)))))

;; Zero-alloc direct-FD refill for internal trusted buffer slices [start..end).
(define (%io-raw-src-read! src u8 start end deadline timeout-val)
  (let ((fd #f) (sched #f) (fdc #f) (hc #f))
    (cond
      ((fiber-stream-reader? src)
       (set! fd (%fstrr-fd src)) (set! sched (%fstrr-sched src))
       (set! fdc (%fstrr-fd-closed src)) (set! hc (%fstrr-half-closed src)))
      ((fiber-tcp-stream? src)
       (set! fd (%ftcps-fd src)) (set! sched (%ftcps-sched src)) (set! fdc (%ftcps-closed src)))
      ((fiber-unix-stream? src)
       (set! fd (%funixs-fd src)) (set! sched (%funixs-sched src)) (set! fdc (%funixs-closed src)))
      ((fiber-fd-stream? src)
       (set! fd (%ffds-fd src)) (set! sched (%ffds-sched src)) (set! fdc (%ffds-closed src))))
    (if (not fd)
        (%io-any-read! src u8 start end (%io-rem-timeout deadline) timeout-val)
        (let* ((park-closed (if hc hc fdc))
               (ctx0 (%current-wctx))
               (ior0 (%sched-io sched)))
          (let lp ((cur-ctx ctx0) (pvec (if ior0 (%ior-ptr-vec ior0) #f)))
            (if (%io-raw-closed? fdc hc)
                0
                (let ((n (%io-c-fd-read-gen-nb pvec fd u8 start end cur-ctx)))
                  (cond
                    ((fx>= n 0) n)
                    ((fx= n -1)
                     (let ((seen-gen (%wctx-picked-n cur-ctx)))
                       (%wctx-picked-n-set! cur-ctx #f)
                       (if (%io-wait-fd-edge! sched fd #f seen-gen deadline park-closed)
                           (let* ((nctx (%current-wctx))
                                  (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                             (lp nctx npvec))
                           (if (%io-raw-closed? fdc hc) 0 timeout-val))))
                    (else
                     (if (%io-raw-closed? fdc hc)
                         0
                         (error "fiber-buf-read!: read failed" (fx- -2 n))))))))))))

;; Zero-alloc direct-FD write-all for internal trusted buffer slices [0..len) when timeout is #f.
(define (%io-raw-dst-write-all! dst u8 start end)
  (let ((fd #f) (sched #f) (fdc #f) (hc #f))
    (cond
      ((fiber-stream-writer? dst)
       (set! fd (%fstrw-fd dst)) (set! sched (%fstrw-sched dst))
       (set! fdc (%fstrw-fd-closed dst)) (set! hc (%fstrw-half-closed dst)))
      ((fiber-tcp-stream? dst)
       (set! fd (%ftcps-fd dst)) (set! sched (%ftcps-sched dst)) (set! fdc (%ftcps-closed dst)))
      ((fiber-unix-stream? dst)
       (set! fd (%funixs-fd dst)) (set! sched (%funixs-sched dst)) (set! fdc (%funixs-closed dst)))
      ((fiber-fd-stream? dst)
       (set! fd (%ffds-fd dst)) (set! sched (%ffds-sched dst)) (set! fdc (%ffds-closed dst))))
    (if (not fd)
        (%io-any-write-all! dst u8 start end #f #f)
        (let* ((park-closed (if hc hc fdc))
               (ctx0 (%current-wctx))
               (ior0 (%sched-io sched)))
          (let lp ((pos start) (cur-ctx ctx0) (pvec (if ior0 (%ior-ptr-vec ior0) #f)))
            (if (fx>= pos end)
                (fx- end start)
                (if (%io-raw-closed? fdc hc)
                    (error "fiber-buf-flush!: stream is closed" dst)
                    (let ((n (%io-c-fd-write-all-gen-nb pvec fd u8 pos end cur-ctx)))
                      (cond
                        ((fx> n 0) (lp (fx+ pos n) cur-ctx pvec))
                        ((fx= n -1)
                         (let ((seen-gen (%wctx-picked-n cur-ctx)))
                           (%wctx-picked-n-set! cur-ctx #f)
                           (if (%io-wait-fd-edge! sched fd #t seen-gen #f park-closed)
                               (let* ((nctx (%current-wctx))
                                      (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                                 (lp pos nctx npvec))
                               (error "fiber-buf-flush!: stream is closed" dst))))
                        ((fx= n 0)
                         (error "fiber-buf-flush!: short zero write" dst))
                        (else
                         (error "fiber-buf-flush!: write failed" (fx- -2 n))))))))))))

;; Polymorphic byte-stream dispatchers (single source of truth across all stream types)
(define (%io-any-read! src u8 start end timeout-secs timeout-val)
  (cond
    ((fiber-tcp-stream? src)    (fiber-tcp-read! src u8 start end timeout-secs timeout-val))
    ((fiber-unix-stream? src)   (fiber-unix-read! src u8 start end timeout-secs timeout-val))
    ((fiber-fd-stream? src)     (fiber-fd-stream-read! src u8 start end timeout-secs timeout-val))
    ((fiber-stream-reader? src) (fiber-stream-read! src u8 start end timeout-secs timeout-val))
    ((fiber-buf-reader? src)    (fiber-buf-read! src u8 start end timeout-secs timeout-val))
    (else (error "fiber buffered I/O: expected readable async stream" src))))

(define (%io-any-write! dst u8 start end timeout-secs timeout-val)
  (cond
    ((fiber-tcp-stream? dst)    (fiber-tcp-write! dst u8 start end timeout-secs timeout-val))
    ((fiber-unix-stream? dst)   (fiber-unix-write! dst u8 start end timeout-secs timeout-val))
    ((fiber-fd-stream? dst)     (fiber-fd-stream-write! dst u8 start end timeout-secs timeout-val))
    ((fiber-stream-writer? dst) (fiber-stream-write! dst u8 start end timeout-secs timeout-val))
    ((fiber-buf-writer? dst)    (fiber-buf-write! dst u8 start end timeout-secs timeout-val))
    (else (error "fiber buffered I/O: expected writable async stream" dst))))

(define (%io-any-write-all! dst u8 start end timeout-secs timeout-val)
  (cond
    ((fiber-tcp-stream? dst)    (fiber-tcp-write-all! dst u8 start end timeout-secs timeout-val))
    ((fiber-unix-stream? dst)   (fiber-unix-write-all! dst u8 start end timeout-secs timeout-val))
    ((fiber-fd-stream? dst)     (fiber-fd-stream-write-all! dst u8 start end timeout-secs timeout-val))
    ((fiber-stream-writer? dst) (fiber-stream-write-all! dst u8 start end timeout-secs timeout-val))
    ((fiber-buf-writer? dst)    (fiber-buf-write! dst u8 start end timeout-secs timeout-val))
    (else (error "fiber buffered I/O: expected writable async stream" dst))))

(define (%io-any-shutdown-write! dst)
  (cond
    ((fiber-tcp-stream? dst)    (fiber-tcp-shutdown! dst 'write))
    ((fiber-unix-stream? dst)   (fiber-unix-shutdown! dst 'write))
    ((fiber-stream-writer? dst) (fiber-stream-writer-shutdown! dst))
    (else #!void)))

;;;----------------------------------------------------------------------------
;;; fiber-buf-reader

(define (make-fiber-buf-reader stream #!optional (cap 8192))
  (if (not (or (fiber-tcp-stream? stream)
               (fiber-unix-stream? stream)
               (fiber-fd-stream? stream)
               (fiber-stream-reader? stream)))
      (error "make-fiber-buf-reader: expected readable async stream" stream))
  (if (or (not (fixnum? cap)) (fx< cap 1))
      (error "make-fiber-buf-reader: expected positive fixnum capacity" cap))
  (let ((info (%io-raw-fd-info stream)))
    (if info
        (%make-fiber-buf-reader stream (make-u8vector cap 0) 0 0 cap
                                (vector-ref info 0) (vector-ref info 1)
                                (vector-ref info 2) (vector-ref info 3))
        (%make-fiber-buf-reader stream (make-u8vector cap 0) 0 0 cap #f #f #f #f))))

(define (fiber-buf-reader-inner br)
  (if (not (fiber-buf-reader? br))
      (error "fiber-buf-reader-inner: expected fiber-buf-reader" br))
  (%fbr-inner br))

(define (fiber-buf-reader-buffered br)
  (if (not (fiber-buf-reader? br))
      (error "fiber-buf-reader-buffered: expected fiber-buf-reader" br))
  (fx- (%fbr-end br) (%fbr-pos br)))

;; Helper computing remaining seconds before an absolute deadline (or #f).
(define (%io-rem-timeout deadline)
  (if deadline
      (let ((rem (- deadline (real-time))))
        (if (<= rem 0) 0.0 rem))
      #f))

(define (fiber-buf-read! br u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-buf-reader? br))
      (error "fiber-buf-read!: expected fiber-buf-reader" br))
  (if (not (u8vector? u8))
      (error "fiber-buf-read!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-buf-read!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-buf-read!: expected non-negative real timeout or #f" timeout-secs))
    (let ((want (fx- e start)))
      (if (fx= want 0)
          0
          (let* ((pos (%fbr-pos br))
                 (bend (%fbr-end br))
                 (avail (fx- bend pos)))
            (cond
              ((fx> avail 0)
               (let ((take (if (fx< want avail) want avail)))
                 (%io-c-u8-memmove! u8 start (%fbr-buf br) pos take)
                 (let ((npos (fx+ pos take)))
                   (if (fx= npos bend)
                       (begin (%fbr-pos-set! br 0) (%fbr-end-set! br 0))
                       (%fbr-pos-set! br npos)))
                 take))
              ;; Zero-copy bypass: large read on empty buffer goes straight to caller u8
              ((fx>= want (%fbr-cap br))
               (%io-any-read! (%fbr-inner br) u8 start e timeout-secs timeout-val))
              (else
               (let* ((buf (%fbr-buf br))
                      (cap (%fbr-cap br))
                      (deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
                      (n (%io-raw-src-read! (%fbr-inner br) buf 0 cap deadline %BUF-TO-TAG)))
                 (cond
                   ((eq? n %BUF-TO-TAG) timeout-val)
                   ((fx<= n 0) 0)
                   (else
                    (let ((take (if (fx< want n) want n)))
                      (%io-c-u8-memmove! u8 start buf 0 take)
                      (if (fx= take n)
                          (begin (%fbr-pos-set! br 0) (%fbr-end-set! br 0))
                          (begin (%fbr-pos-set! br take) (%fbr-end-set! br n)))
                      take)))))))))))

(define (fiber-buf-read-exact! br u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-buf-reader? br))
      (error "fiber-buf-read-exact!: expected fiber-buf-reader" br))
  (if (not (u8vector? u8))
      (error "fiber-buf-read-exact!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-buf-read-exact!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-buf-read-exact!: expected non-negative real timeout or #f" timeout-secs))
    (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
      (let lp ((cur start))
        (if (fx>= cur e)
            (fx- cur start)
            (let ((n (fiber-buf-read! br u8 cur e (%io-rem-timeout deadline) %BUF-TO-TAG)))
              (cond
                ((eq? n %BUF-TO-TAG)
                 (if (fx> cur start) (fx- cur start) timeout-val))
                ((fx<= n 0) (fx- cur start))
                (else (lp (fx+ cur n))))))))))

;; Internal delimiter scanner shared by `fiber-buf-read-until!` and `fiber-buf-read-line!`.
;; When `line-mode?` is #t, strips trailing `\n` / `\r\n` and converts directly from `buf`
;; into a Scheme string with ZERO intermediate u8vector allocation.
;; Preserves ALL buffered bytes on timeout/error (zero lost bytes).
(define (%fbr-read-delim! br delim line-mode? max-bytes timeout-secs timeout-val)
  (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
        (inner (%fbr-inner br)))
    (let lp ((scan-from (%fbr-pos br)))
      (let* ((buf (%fbr-buf br))
             (pos (%fbr-pos br))
             (bend (%fbr-end br))
             (hit (if (fx< scan-from bend)
                      (%io-c-u8-memchr buf scan-from bend delim)
                      -1)))
        (if (fx>= hit 0)
            (let ((out-len (fx- (fx+ hit 1) pos)))
              (if (and max-bytes (fx> out-len max-bytes))
                  (error (if line-mode?
                             "fiber-buf-read-line!: line exceeded max-bytes limit"
                             "fiber-buf-read-until!: delimiter exceeded max-bytes limit")
                         max-bytes))
              (let* ((npos (fx+ hit 1))
                     (out (if line-mode?
                              (let ((strip-end (if (and (fx> hit pos)
                                                        (fx= (u8vector-ref buf (fx- hit 1)) 13))
                                                   (fx- hit 1)
                                                   hit)))
                                (%io-c-u8-slice->string buf pos strip-end))
                              (subu8vector buf pos npos))))
                (if (fx= npos bend)
                    (begin (%fbr-pos-set! br 0) (%fbr-end-set! br 0))
                    (%fbr-pos-set! br npos))
                out))
            (let ((avail (fx- bend pos)))
              (if (and max-bytes (fx>= avail max-bytes))
                  (error (if line-mode?
                             "fiber-buf-read-line!: exceeded max-bytes limit without newline"
                             "fiber-buf-read-until!: exceeded max-bytes limit without delimiter")
                         max-bytes))
              ;; Compact [pos..bend) -> [0..avail) if pos > 0
              (if (fx> pos 0)
                  (begin
                    (%io-c-u8-memmove! buf 0 buf pos avail)
                    (%fbr-pos-set! br 0)
                    (%fbr-end-set! br avail)))
              ;; Grow buffer if full (pos == 0 and end == cap)
              (let* ((cur-buf (%fbr-buf br))
                     (cur-end (%fbr-end br))
                     (cur-cap (%fbr-cap br))
                     (use-buf (if (fx= cur-end cur-cap)
                                  (let* ((dbl (fx* cur-cap 2))
                                         (ncap (if (and max-bytes (fx> dbl max-bytes))
                                                   (fx+ max-bytes 1)
                                                   dbl))
                                         (nbuf (make-u8vector ncap 0)))
                                    (%io-c-u8-memmove! nbuf 0 cur-buf 0 cur-end)
                                    (%fbr-buf-set! br nbuf)
                                    (%fbr-cap-set! br ncap)
                                    nbuf)
                                  cur-buf))
                     (use-cap (%fbr-cap br))
                     (n (%io-raw-src-read! inner use-buf cur-end use-cap deadline %BUF-TO-TAG)))
                (cond
                  ((eq? n %BUF-TO-TAG)
                   ;; Timeout: [0..cur-end) remains completely intact in br!
                   timeout-val)
                  ((fx<= n 0)
                   (if (fx= cur-end 0)
                       #!eof
                       (let ((out (if line-mode?
                                      (%io-c-u8-slice->string use-buf 0 cur-end)
                                      (subu8vector use-buf 0 cur-end))))
                         (%fbr-pos-set! br 0)
                         (%fbr-end-set! br 0)
                         out)))
                  (else
                   (%fbr-end-set! br (fx+ cur-end n))
                   (lp cur-end))))))))))

;; Scan until `delim` byte (0..255) using SIMD memchr(3).
;; Preserves ALL buffered bytes on timeout/error (zero lost bytes).
;; Returns u8vector including `delim` (or trailing bytes before EOF), `#!eof`
;; at clean EOF with 0 buffered bytes, or `timeout-val` on timeout.
(define (fiber-buf-read-until! br delim #!optional (max-bytes #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-buf-reader? br))
      (error "fiber-buf-read-until!: expected fiber-buf-reader" br))
  (if (or (not (fixnum? delim)) (fx< delim 0) (fx> delim 255))
      (error "fiber-buf-read-until!: expected byte 0..255" delim))
  (if (and max-bytes (or (not (fixnum? max-bytes)) (fx< max-bytes 1)))
      (error "fiber-buf-read-until!: expected positive fixnum max-bytes or #f" max-bytes))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-buf-read-until!: expected non-negative real timeout or #f" timeout-secs))
  (%fbr-read-delim! br delim #f max-bytes timeout-secs timeout-val))

;; Single-C-call fused line reader for cached-FD fiber-buf-reader (cap < 2^24):
;; scans buffered bytes with memchr('\n'), compacts & refills via non-blocking
;; read(2) with pre-read C-slab r_gen snapshot, strips optional '\r\n', and
;; updates br.pos/br.end in one C crossing.
;; Returns:
;;   >= 0   : hit! start = rc >> 24, strip_end = rc & #xffffff
;;   -1     : EAGAIN (ctx.picked-n holds seen_gen)
;;   -2     : clean EOF or closed (br.pos == 0, br.end holds trailing bytes)
;;   -3     : buffer full without '\n' (fallback to slow grow path)
;;   -4     : max-bytes limit exceeded
;;   -5     : partial refill budget reached without '\n' (retry loop)
(define (%fbr-line-slice->string buf pos se)
  (let ((len (fx- se pos)))
    (if (fx= len 0) ""
        (macro-if-c-compiled
         (let* ((s (make-string len))
                (ok (##c-code
                     "const ___U8 *___b = ___CAST(const ___U8*, ___BODY_AS(___ARG1, ___tU8VECTOR)) + ___INT(___ARG2);
                      int ___n = ___INT(___ARG3), ___ok = 1, ___i = 0;
#if ___CS == 4
                      ___UCS_4 *___d = ___CAST(___UCS_4*, ___BODY_AS(___ARG4, ___tSTRING));
                      for (; ___i + 8 <= ___n; ___i += 8) {
                        uint64_t ___w; memcpy(&___w, ___b + ___i, 8);
                        if (___EXPECT_FALSE((___w & 0x8080808080808080ULL) != 0ULL)) { ___ok = 0; break; }
                        for (int ___k = 0; ___k < 8; ___k++) ___d[___i + ___k] = (___UCS_4)___b[___i + ___k];
                      }
                      if (___ok) for (; ___i < ___n; ___i++) { ___U8 ___c = ___b[___i]; if (___EXPECT_FALSE(___c >= 128)) { ___ok = 0; break; } ___d[___i] = (___UCS_4)___c; }
#else
                      for (; ___i < ___n; ___i++) { ___U8 ___c = ___b[___i]; if (___EXPECT_FALSE(___c >= 128)) { ___ok = 0; break; } ___STRINGSET(___ARG4, ___FIX(___i), ___CHR(___c)); }
#endif
                      ___RESULT = ___ok ? ___TRU : ___FAL;"
                     buf pos len s)))
           (if ok s (%io-c-u8-slice->string buf pos se)))
         (%io-c-u8-slice->string buf pos se)))))

(define (fiber-buf-read-line! br #!optional (max-bytes #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-buf-reader? br))
      (error "fiber-buf-read-line!: expected fiber-buf-reader" br))
  (if (and max-bytes (or (not (fixnum? max-bytes)) (fx< max-bytes 1)))
      (error "fiber-buf-read-line!: expected positive fixnum max-bytes or #f" max-bytes))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-buf-read-line!: expected non-negative real timeout or #f" timeout-secs))
  (let ((fast (if (fx< (%fbr-pos br) (%fbr-end br))
                  (macro-if-c-compiled
                   (##c-code
                    "___WORD *___br = ___BODY_AS(___ARG1, ___tSTRUCTURE);
                     int ___pos = (int)___INT(___br[3]);
                     int ___end = (int)___INT(___br[4]);
                     const uint8_t *___b = ___CAST(const uint8_t*, ___BODY_AS(___br[2], ___tU8VECTOR));
                     const uint8_t *___nl = (const uint8_t *)memchr(___b + ___pos, 10, (size_t)(___end - ___pos));
                     if (!___nl) {
                       ___RESULT = ___FIX(-1);
                     } else {
                       int ___hit = (int)(___nl - ___b);
                       int ___olen = ___hit + 1 - ___pos;
                       if (___ARG2 != ___FAL && ___olen > (int)___INT(___ARG2)) {
                         ___RESULT = ___FIX(-4);
                       } else {
                         int ___se = (___hit > ___pos && ___b[___hit - 1] == 13) ? (___hit - 1) : ___hit;
                         int ___npos = ___hit + 1;
                         if (___npos == ___end) {
                           ___br[3] = ___FIX(0);
                           ___br[4] = ___FIX(0);
                         } else {
                           ___br[3] = ___FIX(___npos);
                         }
                         ___RESULT = ___FIX((((___WORD)___pos) << 24) | (___WORD)___se);
                       }
                     }"
                    br max-bytes)
                   -1)
                  -1)))
    (cond
      ((fx>= fast 0)
       (%fbr-line-slice->string (%fbr-buf br)
                                (fxarithmetic-shift-right fast 24)
                                (fxand fast #xffffff)))
      ((fx= fast -4)
       (error "fiber-buf-read-line!: line exceeded max-bytes limit" max-bytes))
      (else
        (let ((fd (%fbr-fd br)))
          (if (and fd (fx< (%fbr-cap br) 16777216))
              (let* ((sched (%fbr-sched br))
                     (fdc (%fbr-fdc br))
                     (hc (%fbr-hc br))
                     (park-closed (if hc hc fdc))
                     (deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f))
                     (ior0 (%sched-io sched)))
                (let lp ((ior ior0))
                  (let ((rc (macro-if-c-compiled
                             (##c-code
                              "___WORD *___br = ___BODY_AS(___ARG1, ___tSTRUCTURE);
                               fiber_io_reactor_t *___r = NULL;
                               if (___ARG2 != ___FAL) {
                                 ___SCMOBJ ___pv = ___BODY_AS(___ARG2, ___tSTRUCTURE)[1];
                                 ___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___pv, ___tU64VECTOR)))[0];
                               }
                               int ___pos = (int)___INT(___br[3]);
                               int ___end = (int)___INT(___br[4]);
                               int ___seen = -1;
                               ___SCMOBJ ___hc = ___br[9];
                               ___WORD ___rc = fiber_fbr_read_line_fast(
                                 ___r, (int)___INT(___br[6]),
                                 ___CAST(uint8_t*, ___BODY_AS(___br[2], ___tU8VECTOR)),
                                 &___pos, &___end, (int)___INT(___br[5]),
                                 (___ARG3 != ___FAL) ? (int)___INT(___ARG3) : 0, &___seen,
                                 ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___br[8], ___tVECTOR)),
                                 (___hc != ___FAL) ? ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___hc, ___tVECTOR)) : NULL);
                               ___br[3] = ___FIX(___pos);
                               ___br[4] = ___FIX(___end);
                               if (___rc == -1 && ___seen >= -1 && ___seen < 100000000) {
                                 ___RESULT = ___FIX(-1000000 - (___seen + 1));
                               } else {
                                 ___RESULT = ___FIX(___rc);
                               }"
                              br ior max-bytes)
                             -3)))
                    (cond
                      ((fx>= rc 0)
                       (%fbr-line-slice->string (%fbr-buf br)
                                                (fxarithmetic-shift-right rc 24)
                                                (fxand rc #xffffff)))
                      ((or (fx<= rc -1000000) (fx= rc -1))
                       (let ((seen-gen (if (fx<= rc -1000000) (fx- (fx- -1000000 rc) 1) -1)))
                         (if (%io-wait-fd-edge! sched fd #f seen-gen deadline park-closed)
                             (lp (if ior ior (%sched-io sched)))
                             (if (%io-raw-closed? fdc hc)
                                 (let ((cur-end (%fbr-end br)))
                                   (if (fx= cur-end 0)
                                       #!eof
                                       (let ((out (%io-c-u8-slice->string (%fbr-buf br) 0 cur-end)))
                                         (%fbr-pos-set! br 0)
                                         (%fbr-end-set! br 0)
                                         out)))
                                 timeout-val))))
                      ((fx= rc -2)
                       (let ((cur-end (%fbr-end br)))
                         (if (fx= cur-end 0)
                             #!eof
                             (let ((out (%io-c-u8-slice->string (%fbr-buf br) 0 cur-end)))
                               (%fbr-pos-set! br 0)
                               (%fbr-end-set! br 0)
                               out))))
                      ((fx= rc -5) (lp ior))
                      ((fx= rc -4)
                       (error "fiber-buf-read-line!: line exceeded max-bytes limit" max-bytes))
                      ((fx= rc -3)
                       (%fbr-read-delim! br 10 #t max-bytes
                                         (if deadline
                                             (let ((rem-us (fx- deadline (%timer-now-us))))
                                               (if (fx<= rem-us 0) 0.0 (* rem-us 1e-6)))
                                             #f)
                                         timeout-val))
                      (else
                       (error "fiber-buf-read!: read failed" (fx- -10 rc)))))))
              (%fbr-read-delim! br 10 #t max-bytes timeout-secs timeout-val)))))))

;;;----------------------------------------------------------------------------
;;; fiber-buf-writer

(define (make-fiber-buf-writer stream #!optional (cap 8192))
  (if (not (or (fiber-tcp-stream? stream)
               (fiber-unix-stream? stream)
               (fiber-fd-stream? stream)
               (fiber-stream-writer? stream)))
      (error "make-fiber-buf-writer: expected writable async stream" stream))
  (if (or (not (fixnum? cap)) (fx< cap 1))
      (error "make-fiber-buf-writer: expected positive fixnum capacity" cap))
  (let ((info (%io-raw-fd-info stream)))
    (if info
        (%make-fiber-buf-writer stream (make-u8vector cap 0) 0 cap
                                (vector-ref info 0) (vector-ref info 1)
                                (vector-ref info 2) (vector-ref info 3))
        (%make-fiber-buf-writer stream (make-u8vector cap 0) 0 cap #f #f #f #f))))

(define (fiber-buf-writer-inner bw)
  (if (not (fiber-buf-writer? bw))
      (error "fiber-buf-writer-inner: expected fiber-buf-writer" bw))
  (%fbw-inner bw))

(define (fiber-buf-writer-buffered bw)
  (if (not (fiber-buf-writer? bw))
      (error "fiber-buf-writer-buffered: expected fiber-buf-writer" bw))
  (%fbw-len bw))

;; Single-C-call fused flush for cached-FD fiber-buf-writer:
;; drains bw.buf[0..len) via non-blocking write(2) with pre-write w_gen snapshot;
;; compacts any unwritten suffix to [0..rem) on partial + EAGAIN so zero bytes
;; are ever lost or duplicated.
;; Returns: >=0 bytes flushed cleanly (bw.len == 0), -1 on EAGAIN (ctx.picked-n = seen_gen),
;;          -2 on closed, -3 on short zero write, <=-10 on write error (-10 - errno).
(define (%fbw-flush-fast-c! bw pvec ctx)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___bw = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     fiber_io_reactor_t *___r = (___ARG2 != ___FAL)
       ? (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG2, ___tU64VECTOR)))[0]
       : NULL;
     int ___len = (int)___INT(___bw[3]);
     int ___seen = -1;
     ___SCMOBJ ___hc = ___bw[8];
     ___WORD ___rc = fiber_fbw_flush_fast(
       ___r, (int)___INT(___bw[5]),
       ___CAST(uint8_t*, ___BODY_AS(___bw[2], ___tU8VECTOR)),
       &___len, &___seen,
       ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bw[7], ___tVECTOR)),
       (___hc != ___FAL) ? ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___hc, ___tVECTOR)) : NULL);
     ___bw[3] = ___FIX(___len);
     if (___rc == -1) {
       ___WORD *___cf = ___BODY_AS(___ARG3, ___tSTRUCTURE);
       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG3, &___cf[16], ___FIX(___seen));
       }
       ___WORD_STORE_RELAXED(&___cf[16], ___FIX(___seen));
     }
     ___RESULT = ___FIX(___rc);"
    bw pvec ctx)
   -4))

;; Flush all buffered bytes to inner stream. On timeout after partial progress,
;; compacts remaining unwritten bytes to [0..rem) so zero bytes are lost or duplicated.
(define (fiber-buf-flush! bw #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-buf-writer? bw))
      (error "fiber-buf-flush!: expected fiber-buf-writer" bw))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-buf-flush!: expected non-negative real timeout or #f" timeout-secs))
  (let ((len (%fbw-len bw)))
    (if (fx= len 0)
        0
        (let ((fd (%fbw-fd bw)))
          (if (and (not timeout-secs) fd)
              (let ((first (macro-if-c-compiled
                            (##c-code
                             "___WORD *___bw = ___BODY_AS(___ARG1, ___tSTRUCTURE);
                              ___SCMOBJ ___hc = ___bw[8];
                              if (___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bw[7], ___tVECTOR)), 1)) != 0 ||
                                  (___hc != ___FAL && ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___hc, ___tVECTOR)), 1)) != 0)) {
                                ___RESULT = ___FIX(-1000000);
                              } else {
                                int ___len = (int)___INT(___bw[3]);
                                const ___U8 *___buf = ___CAST(const ___U8*, ___BODY_AS(___bw[2], ___tU8VECTOR));
                                ssize_t ___n = fiber_io_write_raw_nb((int)___INT(___bw[5]), ___buf, (size_t)___len);
                                if (___n == (ssize_t)___len) { ___bw[3] = ___FIX(0); ___RESULT = ___FIX(___len); }
                                else if (___n >= 0) ___RESULT = ___FIX((int)___n);
                                else if (errno == EAGAIN || errno == EWOULDBLOCK) ___RESULT = ___FIX(-1);
                                else ___RESULT = ___FIX(-2 - errno);
                              }"
                             bw)
                            (if (%io-raw-closed? (%fbw-fdc bw) (%fbw-hc bw))
                                -1000000
                                (let ((n (%io-c-fd-write-nb fd (%fbw-buf bw) 0 len)))
                                  (if (fx= n len) (%fbw-len-set! bw 0))
                                  n)))))
                (cond
                  ((fx= first len) len)
                  ((fx= first -1000000)
                   (error "fiber-buf-flush!: stream is closed" bw))
                  ((fx= first 0)
                   (error "fiber-buf-flush!: short zero write" bw))
                  ((fx< first -1)
                   (error "fiber-buf-flush!: write failed" (fx- -2 first)))
                  (else
                   (let ((buf (%fbw-buf bw))
                         (fdc (%fbw-fdc bw))
                         (hc (%fbw-hc bw)))
                     (if (fx> first 0)
                         (let ((rem (fx- len first)))
                           (%io-c-u8-memmove! buf 0 buf first rem)
                           (%fbw-len-set! bw rem)))
                     (let* ((sched (%fbw-sched bw))
                            (park-closed (if hc hc fdc))
                            (ctx0 (%current-wctx))
                            (ior0 (%sched-io sched)))
                       (let lp ((cur-ctx ctx0) (pvec (if ior0 (%ior-ptr-vec ior0) #f)))
                         (let ((rc (%fbw-flush-fast-c! bw pvec cur-ctx)))
                           (cond
                             ((fx>= rc 0) len)
                             ((fx= rc -1)
                              (let ((seen-gen (%wctx-picked-n cur-ctx)))
                                (%wctx-picked-n-set! cur-ctx #f)
                                (if (%io-wait-fd-edge! sched fd #t seen-gen #f park-closed)
                                    (let* ((nctx (%current-wctx))
                                           (npvec (if pvec pvec (let ((i2 (%sched-io sched))) (if i2 (%ior-ptr-vec i2) #f)))))
                                      (lp nctx npvec))
                                    (error "fiber-buf-flush!: stream is closed" bw))))
                             ((fx= rc -2)
                              (error "fiber-buf-flush!: stream is closed" bw))
                             ((fx= rc -3)
                              (error "fiber-buf-flush!: short zero write" bw))
                             ((fx= rc -4)
                              (%io-raw-dst-write-all! (%fbw-inner bw) buf 0 (%fbw-len bw))
                              (%fbw-len-set! bw 0)
                              len)
                             (else
                              (error "fiber-buf-flush!: write failed" (fx- -10 rc)))))))))))
              (let ((buf (%fbw-buf bw))
                    (inner (%fbw-inner bw)))
                (if (not timeout-secs)
                    (begin
                      (%io-raw-dst-write-all! inner buf 0 len)
                      (%fbw-len-set! bw 0)
                      len)
                    (let ((deadline (+ (real-time) timeout-secs)))
                      (let lp ((pos 0))
                        (if (fx>= pos len)
                            (begin
                              (%fbw-len-set! bw 0)
                              len)
                            (let ((n (%io-any-write! inner buf pos len (%io-rem-timeout deadline) %BUF-TO-TAG)))
                              (cond
                                ((eq? n %BUF-TO-TAG)
                                 (let ((rem (fx- len pos)))
                                   (if (fx> pos 0)
                                       (%io-c-u8-memmove! buf 0 buf pos rem))
                                   (%fbw-len-set! bw rem)
                                   timeout-val))
                                ((fx<= n 0)
                                 (let ((rem (fx- len pos)))
                                   (if (fx> pos 0)
                                       (%io-c-u8-memmove! buf 0 buf pos rem))
                                   (%fbw-len-set! bw rem)
                                   (error "fiber-buf-flush!: short zero write" bw)))
                                (else (lp (fx+ pos n)))))))))))))))

(define (fiber-buf-write! bw u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-buf-writer? bw))
      (error "fiber-buf-write!: expected fiber-buf-writer" bw))
  (if (not (u8vector? u8))
      (error "fiber-buf-write!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-buf-write!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-buf-write!: expected non-negative real timeout or #f" timeout-secs))
    (let* ((want (fx- e start))
           (cap (%fbw-cap bw))
           (len (%fbw-len bw))
           (buf (%fbw-buf bw)))
      (cond
        ((fx= want 0) 0)
        ;; Fast path: fits directly in buffer with ZERO syscalls!
        ((fx<= want (fx- cap len))
         (%io-c-u8-memmove! buf len u8 start want)
         (%fbw-len-set! bw (fx+ len want))
         want)
        ;; Zero-copy bypass: empty buffer + large write goes straight to inner stream!
        ((and (fx= len 0) (fx>= want cap))
         (%io-any-write-all! (%fbw-inner bw) u8 start e timeout-secs timeout-val))
        ;; Otherwise flush existing buffered bytes first, then either buffer or bypass
        (else
         (let* ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
                (fr (fiber-buf-flush! bw (%io-rem-timeout deadline) %BUF-TO-TAG)))
           (if (eq? fr %BUF-TO-TAG)
               timeout-val
               (if (fx>= want cap)
                   (%io-any-write-all! (%fbw-inner bw) u8 start e (%io-rem-timeout deadline) timeout-val)
                   (begin
                     (%io-c-u8-memmove! buf 0 u8 start want)
                     (%fbw-len-set! bw want)
                     want)))))))))

(define (fiber-buf-write-string! bw str #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-buf-writer? bw))
      (error "fiber-buf-write-string!: expected fiber-buf-writer" bw))
  (if (not (string? str))
      (error "fiber-buf-write-string!: expected string" str))
  (let ((rc (macro-if-c-compiled
             (##c-code
              "___WORD *___bw = ___BODY_AS(___ARG1, ___tSTRUCTURE);
               int ___n = (int)___INT(___STRINGLENGTH(___ARG2));
               int ___len = (int)___INT(___bw[3]);
               int ___cap = (int)___INT(___bw[4]);
               if (___n == 0) {
                 ___RESULT = ___FIX(0);
               } else if (___n > ___cap - ___len) {
                 ___RESULT = ___FIX(-1);
               } else {
                 ___U8 *___d = ___CAST(___U8*, ___BODY_AS(___bw[2], ___tU8VECTOR)) + ___len;
                 int ___ok = 1, ___i = 0;
#if ___CS == 4
                 const ___UCS_4 *___src = ___CAST(const ___UCS_4*, ___BODY_AS(___ARG2, ___tSTRING));
                 for (; ___i + 4 <= ___n; ___i += 4) {
                   ___UCS_4 ___c0 = ___src[___i], ___c1 = ___src[___i + 1], ___c2 = ___src[___i + 2], ___c3 = ___src[___i + 3];
                   if (___EXPECT_FALSE((___c0 | ___c1 | ___c2 | ___c3) >= 128)) { ___ok = 0; break; }
                   ___d[___i] = (___U8)___c0; ___d[___i + 1] = (___U8)___c1; ___d[___i + 2] = (___U8)___c2; ___d[___i + 3] = (___U8)___c3;
                 }
                 if (___ok) for (; ___i < ___n; ___i++) {
                   ___UCS_4 ___ch = ___src[___i];
                   if (___EXPECT_FALSE(___ch >= 128)) { ___ok = 0; break; }
                   ___d[___i] = (___U8)___ch;
                 }
#else
                 for (; ___i < ___n; ___i++) {
                   int ___ch = (int)___ORD(___STRINGREF(___ARG2, ___FIX(___i)));
                   if (___EXPECT_FALSE(___ch >= 128)) { ___ok = 0; break; }
                   ___d[___i] = (___U8)___ch;
                 }
#endif
                 if (___ok) { ___bw[3] = ___FIX(___len + ___n); ___RESULT = ___FIX(___n); }
                 else { ___RESULT = ___FIX(-1); }
               }"
              bw str)
             (let ((slen (string-length str))
                   (len (%fbw-len bw)))
               (if (fx= slen 0)
                   0
                   (if (and (fx<= slen (fx- (%fbw-cap bw) len))
                            (%io-c-string-ascii-into-u8! (%fbw-buf bw) len str))
                       (begin (%fbw-len-set! bw (fx+ len slen)) slen)
                       -1))))))
    (if (fx>= rc 0)
        rc
        (let ((u8 (string->utf8 str)))
          (fiber-buf-write! bw u8 0 (u8vector-length u8) timeout-secs timeout-val)))))

(define (with-fiber-buf-writer stream proc #!optional (cap 8192))
  (if (not (procedure? proc))
      (error "with-fiber-buf-writer: expected procedure" proc))
  (let* ((bw (make-fiber-buf-writer stream cap))
         (res (proc bw)))
    (fiber-buf-flush! bw)
    res))

;;;----------------------------------------------------------------------------
;;; Stream Copy (`fiber-io-copy!` & `fiber-io-copy-bidirectional!`)

;; Fused single-C-call FD-to-FD copy loop with dual-FD Dekker snapshots
;; and zero-loss/zero-duplication partial-write state across dst EAGAIN.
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
                  (if (%io-wait-fd-edge! sched sfd #f seen-gen #f s-park-c)
                      (lp ntot pvec)
                      ntot)))
               ((fx= rc -2)
                (let ((seen-gen (%wctx-picked-n cur-ctx)))
                  (%wctx-picked-n-set! cur-ctx #f)
                  (if (%io-wait-fd-edge! sched dfd #t seen-gen #f d-park-c)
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
;; cross-core FD cache-line contention, with 2-FD 4-state Dekker wait when both
;; directions simultaneously block on EAGAIN.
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
                  (if (%io-wait-fd-edge! sched wfd wwr wseen #f wcl)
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
