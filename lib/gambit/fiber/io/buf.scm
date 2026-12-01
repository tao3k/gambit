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
  (cap   %fbr-cap   %fbr-cap-set!))

(define-type fiber-buf-writer
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000003D
  constructor: %make-fiber-buf-writer
  predicate: fiber-buf-writer?
  (inner %fbw-inner)
  (buf   %fbw-buf)
  (len   %fbw-len   %fbw-len-set!)
  (cap   %fbw-cap))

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
  (%make-fiber-buf-reader stream (make-u8vector cap 0) 0 0 cap))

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
                      (to-tag (list 'fbr-to))
                      (n (%io-any-read! (%fbr-inner br) buf 0 cap timeout-secs to-tag)))
                 (cond
                   ((eq? n to-tag) timeout-val)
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
    (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
          (to-tag (list 'fbr-exact-to)))
      (let lp ((cur start))
        (if (fx>= cur e)
            (fx- cur start)
            (let ((n (fiber-buf-read! br u8 cur e (%io-rem-timeout deadline) to-tag)))
              (cond
                ((eq? n to-tag)
                 (if (fx> cur start) (fx- cur start) timeout-val))
                ((fx<= n 0) (fx- cur start))
                (else (lp (fx+ cur n))))))))))

;; Internal delimiter scanner shared by `fiber-buf-read-until!` and `fiber-buf-read-line!`.
;; When `line-mode?` is #t, strips trailing `\n` / `\r\n` and converts directly from `buf`
;; into a Scheme string with ZERO intermediate u8vector allocation.
;; Preserves ALL buffered bytes on timeout/error (zero lost bytes).
(define (%fbr-read-delim! br delim line-mode? max-bytes timeout-secs timeout-val)
  (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
        (to-tag (list 'fbr-delim-to)))
    (let lp ((scan-from (%fbr-pos br)))
      (let* ((buf (%fbr-buf br))
             (pos (%fbr-pos br))
             (bend (%fbr-end br))
             (hit (%io-c-u8-memchr buf scan-from bend delim)))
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
                     (n (%io-any-read! (%fbr-inner br) use-buf cur-end use-cap (%io-rem-timeout deadline) to-tag)))
                (cond
                  ((eq? n to-tag)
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

;; Read one line delimited by `\n` (stripping trailing `\n` and optional `\r\n`).
;; Returns Scheme string, `#!eof` at clean EOF, or `timeout-val` on timeout.
(define (fiber-buf-read-line! br #!optional (max-bytes #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-buf-reader? br))
      (error "fiber-buf-read-line!: expected fiber-buf-reader" br))
  (if (and max-bytes (or (not (fixnum? max-bytes)) (fx< max-bytes 1)))
      (error "fiber-buf-read-line!: expected positive fixnum max-bytes or #f" max-bytes))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-buf-read-line!: expected non-negative real timeout or #f" timeout-secs))
  (%fbr-read-delim! br 10 #t max-bytes timeout-secs timeout-val))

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
  (%make-fiber-buf-writer stream (make-u8vector cap 0) 0 cap))

(define (fiber-buf-writer-inner bw)
  (if (not (fiber-buf-writer? bw))
      (error "fiber-buf-writer-inner: expected fiber-buf-writer" bw))
  (%fbw-inner bw))

(define (fiber-buf-writer-buffered bw)
  (if (not (fiber-buf-writer? bw))
      (error "fiber-buf-writer-buffered: expected fiber-buf-writer" bw))
  (%fbw-len bw))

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
        (let ((buf (%fbw-buf bw))
              (inner (%fbw-inner bw))
              (deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
              (to-tag (list 'fbw-flush-to)))
          (let lp ((pos 0))
            (if (fx>= pos len)
                (begin
                  (%fbw-len-set! bw 0)
                  len)
                (let ((n (%io-any-write! inner buf pos len (%io-rem-timeout deadline) to-tag)))
                  (cond
                    ((eq? n to-tag)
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
                    (else (lp (fx+ pos n)))))))))))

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
                (to-tag (list 'fbw-w-to))
                (fr (fiber-buf-flush! bw (%io-rem-timeout deadline) to-tag)))
           (if (eq? fr to-tag)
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
  (let ((slen (string-length str)))
    (if (fx= slen 0)
        0
        (let ((len (%fbw-len bw))
              (cap (%fbw-cap bw)))
          ;; Zero-alloc ASCII fast path directly into writer buffer
          (if (and (fx<= slen (fx- cap len))
                   (%io-c-string-ascii-into-u8! (%fbw-buf bw) len str))
              (begin
                (%fbw-len-set! bw (fx+ len slen))
                slen)
              (let ((u8 (string->utf8 str)))
                (fiber-buf-write! bw u8 0 (u8vector-length u8) timeout-secs timeout-val)))))))

(define (with-fiber-buf-writer stream proc #!optional (cap 8192))
  (if (not (procedure? proc))
      (error "with-fiber-buf-writer: expected procedure" proc))
  (let* ((bw (make-fiber-buf-writer stream cap))
         (res (proc bw)))
    (fiber-buf-flush! bw)
    res))

;;;----------------------------------------------------------------------------
;;; Stream Copy (`fiber-io-copy!` & `fiber-io-copy-bidirectional!`)

(define (fiber-io-copy! src dst #!optional (buf-size 16384))
  (if (or (not (fixnum? buf-size)) (fx< buf-size 1))
      (error "fiber-io-copy!: expected positive fixnum buf-size" buf-size))
  (let ((buf (make-u8vector buf-size 0)))
    (let lp ((tot 0))
      (let ((n (%io-any-read! src buf 0 buf-size #f #f)))
        (if (fx<= n 0)
            tot
            (begin
              (%io-any-write-all! dst buf 0 n #f #f)
              (lp (+ tot n))))))))

;; Full-duplex concurrent copy between two borrowed bidirectional streams `a` and `b`.
;; Propagates asymmetric EOF via `shutdown(..., 'write)` without closing either stream.
;; Returns `(values a->b-bytes b->a-bytes)`.
(define (fiber-io-copy-bidirectional! a b #!optional (buf-size 16384))
  (if (or (not (fixnum? buf-size)) (fx< buf-size 1))
      (error "fiber-io-copy-bidirectional!: expected positive fixnum buf-size" buf-size))
  (let ((n-ab 0)
        (n-ba 0))
    (with-nursery
     (lambda (nu)
       (fiber-spawn
        (lambda ()
          (set! n-ab (fiber-io-copy! a b buf-size))
          (%io-any-shutdown-write! b))
        nu)
       (fiber-spawn
        (lambda ()
          (set! n-ba (fiber-io-copy! b a buf-size))
          (%io-any-shutdown-write! a))
        nu)))
    (values n-ab n-ba)))

;;;============================================================================
