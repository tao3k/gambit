;;;============================================================================

;;; File: "io/net.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Non-Blocking DNS Resolution & Dual-Stack IPv4/IPv6 Helpers
;;;
;;; Offloads `getaddrinfo(3)` onto the lock-free OS blocking-offload pool
;;; (`fiber-blocking-call` / `fiber-blocking-call-timeout`) so slow DNS queries
;;; never stall fiber carrier threads (even on `workers: 1`).

(define (fiber-ipv6-address? host)
  (if (not (string? host))
      #f
      (let ((n (string-length host)))
        (let lp ((i 0))
          (cond
            ((fx>= i n) #f)
            ((char=? (string-ref host i) #\:) #t)
            (else (lp (fx+ i 1))))))))

;; Parse newline-delimited `"4:<ip>\n"` / `"6:<ip>\n"` buffer into a deduplicated
;; list of `(ip-string . family)` pairs preserving OS resolution order.
(define (%io-parse-dns-records u8 n)
  (let lp ((pos 0) (acc '()))
    (if (fx>= pos n)
        (reverse acc)
        (let ((nl (%io-c-u8-memchr u8 pos n 10)))
          (let ((end (if (fx>= nl 0) nl n)))
            (if (and (fx>= (fx- end pos) 3)
                     (fx= (u8vector-ref u8 (fx+ pos 1)) 58))
                (let* ((fam (if (fx= (u8vector-ref u8 pos) 54) 'ipv6 'ipv4))
                       (ip (%io-c-u8-slice->string u8 (fx+ pos 2) end))
                       (entry (cons ip fam)))
                  (lp (fx+ end 1)
                      (if (member entry acc) acc (cons entry acc))))
                (lp (fx+ end 1) acc)))))))

(define %DNS-TO-TAG (list 'dns-to))

;; Resolve `host` without blocking any fiber carrier thread.
;; `family`: 'any (default), 'ipv4, or 'ipv6.
;; Returns a list of `(ip-string . family)` pairs, or `timeout-val` on timeout.
(define (fiber-resolve-host! host #!optional (family 'any) (timeout-secs #f) (timeout-val #f))
  (if (or (not (string? host)) (fx= (string-length host) 0))
      (error "fiber-resolve-host!: expected non-empty host string" host))
  (let ((fc (cond
              ((eq? family 'any) 0)
              ((eq? family 'ipv4) 4)
              ((eq? family 'ipv6) 6)
              (else (error "fiber-resolve-host!: expected family 'any, 'ipv4, or 'ipv6" family)))))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-resolve-host!: expected non-negative real timeout or #f" timeout-secs))
    (let* ((work (lambda ()
                   (let* ((buf (make-u8vector 1024 0))
                          (n (%io-c-resolve-host-blocking host fc buf)))
                     (if (fx< n 0)
                         #f
                         (%io-parse-dns-records buf n)))))
           (res (if timeout-secs
                    (fiber-blocking-call-timeout work timeout-secs %DNS-TO-TAG)
                    (fiber-blocking-call work))))
      (cond
        ((eq? res %DNS-TO-TAG) timeout-val)
        ((not res) (error "fiber-resolve-host!: resolution failed" host family))
        (else res)))))

;;;============================================================================
