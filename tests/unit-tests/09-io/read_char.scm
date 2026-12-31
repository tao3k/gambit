(include "#.scm")

(test-equal #\newline (with-input-from-string "\n" (lambda () (read-char))))

(test-equal #!eof (with-input-from-string "" (lambda () (read-char))))

(test-equal
 '(#\a #\b #!eof)
 (with-input-from-string
  "ab"
  (lambda ()
    (let* ((a (read-char)) (b (read-char)) (c (read-char))) (list a b c)))))

(test-equal
 '(#\a #\b #!eof)
 (call-with-input-string
  "ab"
  (lambda (port)
    (let* ((a (read-char port)) (b (read-char port)) (c (read-char port)))
      (list a b c)))))

(test-error-tail
 wrong-number-of-arguments-exception?
 (read-char (current-input-port) #f))

(test-error-tail type-exception? (read-char #f))

;; characters of 1 to 4 bytes, also when they cross the end of the port's buffer

(define (check-utf8 str)
  (test-equal
   str
   (call-with-input-u8vector
    (list init: (string->utf8 str) char-encoding: 'UTF-8)
    (lambda (port) (read-line port #f)))))

(check-utf8 (string #\a (integer->char #xe9) (integer->char #x20ac)
                    (integer->char #x10000) (integer->char #x1f600)
                    (integer->char #x10ffff)))
(check-utf8 (make-string 2000 (integer->char #x1f600)))
(check-utf8 (string-append "a" (make-string 2000 (integer->char #x1f600))))
(check-utf8 (string-append "ab" (make-string 2000 (integer->char #x1f600))))
(check-utf8 (string-append "abc" (make-string 2000 (integer->char #x1f600))))

;; decoding must not change the u8vector that the port reads from

(let* ((u8vect (u8vector 97 98 195 169 99))
       (port (open-input-u8vector (list init: u8vect char-encoding: 'UTF-8))))
  (test-equal (string #\a #\b (integer->char #xe9) #\c) (read-line port #f))
  (test-assert (eof-object? (read-char port)))
  (test-equal (u8vector 97 98 195 169 99) u8vect))

;; SMP fast-path read-char/peek-char/write-char mutual exclusion and close-port safety

(let* ((n 4000)
       (s (make-string n #\a))
       (port (open-input-string s)))
  (let loop ((i 0))
    (if (< i n)
        (begin
          (string-set! s i (integer->char (+ 65 (modulo i 26))))
          (loop (+ i 1)))))
  (let* ((port (open-input-string s))
         (workers
          (map (lambda (_)
                 (thread-start!
                  (make-thread
                   (lambda ()
                     (let lp ((cnt 0))
                       (let ((c (read-char port)))
                         (if (eof-object? c)
                             cnt
                             (lp (+ cnt 1)))))))))
               '(1 2 3 4)))
         (total (apply + (map thread-join! workers))))
    (test-equal n total)))

(let loop ((i 0))
  (if (< i 100)
      (let* ((port (open-input-string (make-string 1024 #\x)))
             (reader
              (thread-start!
               (make-thread
                (lambda ()
                  (with-exception-catcher
                   (lambda (e) #t)
                   (lambda ()
                     (let lp ()
                       (let ((c (read-char port)))
                         (if (eof-object? c)
                             #t
                             (begin
                               (if (not (char=? c #\x))
                                   (error "corrupt char" c))
                               (lp)))))))))))
             (closer
              (thread-start!
               (make-thread
                (lambda ()
                  (close-input-port port))))))
        (test-equal #t (thread-join! reader))
        (thread-join! closer)
        (loop (+ i 1)))))

;; Solo-mutator lease -> active SMP transition on read-char/peek-char/write-char
(let* ((s (make-string 2048 #\z))
       (in (open-input-string s))
       (out (open-output-string)))
  ;; Phase 1: run solo so P0 acquires wb_solo_lease_ and hits lockless fast path
  (let lp ((i 0))
    (if (< i 512)
        (begin
          (test-equal #\z (peek-char in))
          (write-char (read-char in) out)
          (lp (+ i 1)))))
  ;; Phase 2: wake peer threads to force solo-lease revocation mid-stream
  (let* ((workers
          (map (lambda (_)
                 (thread-start!
                  (make-thread
                   (lambda ()
                     (let lp ((cnt 0))
                       (let ((c (read-char in)))
                         (if (eof-object? c)
                             cnt
                             (begin
                               (write-char c out)
                               (lp (+ cnt 1))))))))))
               '(1 2 3)))
         (rest (apply + (map thread-join! workers))))
    (test-equal 1536 rest)
    (test-equal 2048 (string-length (get-output-string out)))))
