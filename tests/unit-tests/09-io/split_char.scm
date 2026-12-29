;;; A character whose bytes arrive in two parts is read like any other.

(include "#.scm")

(cond-expand
  ((compilation-target js python ruby php java)) ;; only UTF-8 there

  (else

   (define (read-split encoding first second)
     (call-with-values
         (lambda () (open-u8vector-pipe (list char-encoding: encoding) '()))
       (lambda (in out)
         (write-subu8vector first 0 (u8vector-length first) out)
         (force-output out)
         (let ((reader
                (thread-start!
                 (make-thread
                  (lambda ()
                    (with-exception-catcher
                     (lambda (exc) 'error)
                     (lambda () (read-char in))))))))
           (thread-sleep! .05) ;; the reader has to see the first part alone
           (write-subu8vector second 0 (u8vector-length second) out)
           (close-output-port out)
           (thread-join! reader 10 'timeout)))))

   (define key (integer->char #x1f511))

   (test-equal key (read-split 'UTF-8 '#u8(#xf0 #x9f) '#u8(#x94 #x91)))
   (test-equal key (read-split 'UTF-16LE '#u8(#x3d #xd8) '#u8(#x11 #xdd)))
   (test-equal key (read-split 'UTF-16BE '#u8(#xd8 #x3d) '#u8(#xdd #x11)))
   (test-equal #\A (read-split 'UTF-16LE '#u8(#x41) '#u8(#x00)))
   (test-equal #\A (read-split 'UTF-16BE '#u8(#x00) '#u8(#x41)))

   ;; without the second part, it's an error

   (test-equal 'error (read-split 'UTF-16LE '#u8(#x3d #xd8) '#u8()))
   (test-equal 'error (read-split 'UTF-16BE '#u8(#xd8 #x3d) '#u8()))

   ;; and with something else there

   (test-equal 'error (read-split 'UTF-16LE '#u8(#x3d #xd8) '#u8(#x41 #x00)))
   (test-equal 'error (read-split 'UTF-16BE '#u8(#xd8 #x3d) '#u8(#x00 #x41)))

   ;; the second half alone doesn't wait for more

   (test-equal 'error (read-split 'UTF-16LE '#u8(#x11 #xdd) '#u8(#x41 #x00)))
   (test-equal 'error (read-split 'UTF-16BE '#u8(#xdd #x11) '#u8(#x00 #x41)))))
