(define-prim (##display-continuation-backtrace
              cont
              #!optional
              (port (##current-output-port))
              (detail-level (##fxmax 1 (##repl-backtrace-detail-level)))
              (highlight-source-level (##repl-highlight-source-level))
              (depth 0)
              (max-head ##backtrace-default-max-head)
              (max-tail ##backtrace-default-max-tail)
              (line-numbers? ##highlight-source-default-line-numbers?)
              (context-inner ##highlight-source-default-context-inner)
              (context-outer ##highlight-source-default-context-outer))

  ;; detail-level indicates the level of detail of the backtrace:
  ;;  1 - display a backtrace without environment
  ;;  2 - display a backtrace with lexical environment only
  ;;  3 - display a backtrace with lexical and dynamic environments
  ;;  4 - same as 1 but includes all frames
  ;;  5 - same as 2 but includes all frames
  ;;  6 - same as 3 but includes all frames

  (let* ((all-frames? (##fx>= detail-level 4))
         (detail-level (if all-frames? (##fx- detail-level 3) detail-level)))
    (let loop ((i 0)
               (j (##fx- (##continuation-count-frames cont all-frames?) 1))
               (cont (##continuation-first-frame cont all-frames?)))
      (and cont
           (begin
             (cond ((or (##fx< i max-head) (##fx< j max-tail)
                        (and (##fx= i max-head) (##fx= j max-tail)))
                    (##display-continuation-frame
                     cont
                     port
                     (##fx= i 0)
                     detail-level
                     highlight-source-level
                     (##fx+ depth i)
                     max-head
                     max-tail
                     line-numbers?
                     context-inner
                     context-outer))
                   ((##fx= i max-head)
                    (##write-string "..." port)
                    (##newline port)))
             (loop (##fx+ i 1)
                   (##fx- j 1)
                   (##continuation-next-frame cont all-frames?)))))))

(define-prim (display-continuation-backtrace
              cont
              #!optional
              (port (macro-absent-obj))
              (detail-level (macro-absent-obj))
              (highlight-source-level (macro-absent-obj))
              (depth (macro-absent-obj))
              (max-head (macro-absent-obj))
              (max-tail (macro-absent-obj))
              (line-numbers? (macro-absent-obj))
              (context-inner (macro-absent-obj))
              (context-outer (macro-absent-obj)))
  (macro-force-vars (cont port all-frames? detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-output-port)
               port))
          (dl
           (if (##eq? detail-level (macro-absent-obj))
               (##fxmax 1 (##repl-backtrace-detail-level))
               detail-level))
          (hsl
           (if (##eq? highlight-source-level (macro-absent-obj))
               (##repl-highlight-source-level)
               highlight-source-level))
          (d
           (if (##eq? depth (macro-absent-obj))
               0
               depth))
          (mh
           (if (##eq? max-head (macro-absent-obj))
               ##backtrace-default-max-head
               max-head))
          (mt
           (if (##eq? max-tail (macro-absent-obj))
               ##backtrace-default-max-tail
               max-tail))
          (ln?
           (if (##eq? line-numbers? (macro-absent-obj))
               #t
               line-numbers?))
          (ci
           (if (##eq? context-inner (macro-absent-obj))
               ##highlight-source-default-context-inner
               context-inner))
          (co
           (if (##eq? context-outer (macro-absent-obj))
               ##highlight-source-default-context-outer
               context-outer)))
      (macro-check-continuation cont 1 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
        (macro-check-character-output-port p 2 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
          (macro-check-fixnum dl 3 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
            (macro-check-fixnum hsl 4 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
              (macro-check-fixnum d 5 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
                (macro-check-fixnum mh 6 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
                  (macro-check-fixnum mt 7 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
                    (macro-check-fixnum co 9 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
                      (macro-check-fixnum ci 10 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
                        (##display-continuation-backtrace cont p dl hsl d mh mt ln? ci co)))))))))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

