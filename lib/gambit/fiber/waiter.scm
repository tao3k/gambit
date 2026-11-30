;;;============================================================================

;;; File: "waiter.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Unified 5-State Waiter, Timed-Handoff & Mixed Queue Wake Kernel
;;;
;;; Single source of truth shared across timers, channels, locks, barriers,
;;; oneshots, pub/sub, async tasks, and dynamic join-sets:
;;;   est states (128B-padded fxatom):
;;;     0 = ARMING       (entry allocated/enqueued; waiter has not parked yet)
;;;     1 = PARKED       (waiter parked; producer or timer may claim and wake fk)
;;;     2 = WOKEN        (claimed from PARKED; producer wakes fk once)
;;;     3 = EARLY_WOKEN  (claimed from ARMING; waiter self-resumes on park with
;;;                       acquire visibility of any producer handoff payload)
;;;     4 = TIMED_OUT    (timer won from ARMING or PARKED; wakes fk iff PARKED)

;; Claim a 5-state waiter entry atomically without waking yet:
;;   - returns `fk` if CAS 1->2 won (caller wakes `fk` outside locks)
;;   - returns `'early` if CAS 0->3 won (waiter will observe 3 on park)
;;   - returns `#f` if already claimed or timed out
(define (%waiter-est-claim! est fk)
  (let lp ()
    (let ((s (%fxatom-load-acq est)))
      (cond
        ((fx= s 1)
         (if (fx= (%fxatom-cas-seq! est 1 2) 1)
             fk
             (lp)))
        ((fx= s 0)
         (if (fx= (%fxatom-cas-seq! est 0 3) 0)
             'early
             (lp)))
        (else #f)))))

;; Expire a 5-state waiter entry from a timer callback:
;;   - transitions 1->4 and wakes `fk` with `timeout-val`
;;   - transitions 0->4 silently (waiter will observe 4 on park)
;;   - no-op if already claimed (2 or 3) or timed out (4)
(define (%waiter-est-timeout! est fk timeout-val)
  (let lp ()
    (let ((s (%fxatom-load-acq est)))
      (cond
        ((fx= s 1)
         (if (fx= (%fxatom-cas-seq! est 1 4) 1)
             (begin
               (%fk-val-set! fk timeout-val)
               (%wake-fk! fk))
             (lp)))
        ((fx= s 0)
         (if (not (fx= (%fxatom-cas-seq! est 0 4) 0))
             (lp)))
        (else #!void)))))

;; Transition a 5-state waiter entry from ARMING (0) to PARKED (1):
;;   - returns `'parked` if CAS 0->1 won (waiter should yield to scheduler)
;;   - returns `'early` if producer already won 0->3 (acquire-ordered via seq CAS)
;;   - returns `'timed-out` if timer already won 0->4
(define (%waiter-est-park! est)
  (let ((prev (%fxatom-cas-seq! est 0 1)))
    (cond
      ((fx= prev 0) 'parked)
      ((fx= prev 3) 'early)
      (else 'timed-out))))

;; Standard 3+ slot timed entry helpers: #(est fk timeout-val [extra...])
(define (%timed-entry-claim! entry)
  (%waiter-est-claim! (vector-ref entry 0) (vector-ref entry 1)))

(define (%timed-entry-timeout! entry)
  (%waiter-est-timeout! (vector-ref entry 0)
                        (vector-ref entry 1)
                        (vector-ref entry 2)))

(define (%timed-entry-park! entry)
  (%waiter-est-park! (vector-ref entry 0)))

;; Wake a list of 4-state select registration entries outside locks.
(define (%wake-select-list! sels)
  (let lp ((ss sels))
    (if (pair? ss)
        (begin
          (%ch-sel-wake-entry! (car ss))
          (lp (cdr ss))))))

;; Wake a mixed list of `%fiber-k` continuations (setting `%fk-val-set!` to
;; `val`) and 4-state select entries outside locks.
(define (%wake-waiter-list! ws val)
  (let lp ((xs ws))
    (if (pair? xs)
        (let ((item (car xs)))
          (if (%fiber-k? item)
              (begin
                (%fk-val-set! item val)
                (%wake-fk! item))
              (%ch-sel-wake-entry! item))
          (lp (cdr xs))))))

;; Drain a singly-linked FIFO waiter chain whose elements are either raw
;; `%fiber-k` continuations or standard timed entries (`#(est fk timeout-val)`),
;; claiming every live timed entry and prepending all wakeable `%fiber-k`s onto
;; `acc` (skipping `'early` and already-timed-out entries).
(define (%drain-mixed-waiters! cur acc)
  (let drain ((node cur) (out acc))
    (if (pair? node)
        (let ((item (car node)))
          (if (%fiber-k? item)
              (drain (cdr node) (cons item out))
              (let ((c (%timed-entry-claim! item)))
                (if (%fiber-k? c)
                    (drain (cdr node) (cons c out))
                    (drain (cdr node) out)))))
        out)))

;;;============================================================================
