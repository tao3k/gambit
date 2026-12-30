;;;============================================================================

;;; File: "_thread#.scm"

;;; Copyright (c) 1994-2021 by Marc Feeley, All Rights Reserved.

;;;============================================================================

(cond-expand (enable-smp

(##include "_thread/hdr-smp-exceptions-and-types.scm")
(##include "_thread/hdr-smp-queues.scm")
(##include "_thread/hdr-smp-thread-ops.scm")
(##include "_thread/hdr-smp-processor-vm.scm")

;;;============================================================================

) (else

;;;============================================================================

(##include "_thread/hdr-nonsmp-exceptions-and-types.scm")
(##include "_thread/hdr-nonsmp-queues.scm")
(##include "_thread/hdr-nonsmp-thread-ops.scm")
(##include "_thread/hdr-nonsmp-processor-vm.scm")

;;;============================================================================

))

;; Common stuff.

(##define-macro (macro-thread-interrupts-insert-at-tail! thread intr)
  `(let ((thread ,thread) (intr ,intr))

     (##declare (not interrupts-enabled))

     ;; Add item to tail of queue of interrupts

     (##vector-set! intr 0 '())
     (let ((tail (macro-thread-interrupts-tail thread)))
       (macro-thread-interrupts-tail-set! thread intr)
       (if (##null? tail)
           (macro-thread-interrupts-head-set! thread intr)
           (##vector-set! tail 0 intr)))))

(##define-macro (macro-thread-interrupts-remove-from-head! interrupt yes no)
  `(let ()

     (##declare (not interrupts-enabled))

     ;; Remove item from head of queue of interrupts

     (let ((,interrupt (macro-thread-interrupts-head (macro-current-thread))))
       (if (##null? ,interrupt)
           (begin
             ,no)
           (let (($$next (##vector-ref ,interrupt 0)))
             (##vector-set! ,interrupt 0 '())
             (macro-thread-interrupts-head-set! (macro-current-thread) $$next)
             (if (##null? $$next)
                 (macro-thread-interrupts-tail-set! (macro-current-thread) '()))
             ,yes)))))
