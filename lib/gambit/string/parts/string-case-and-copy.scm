(define-prim (string-downcase str)

  (include "~~lib/gambit/prim/prim#.scm") ;; map fx+ to ##fx+, etc
  (namespace ("" string-downcase)) ;; but not string-downcase to ##string-downcase

  (macro-force-vars (str)
    (macro-check-string
      str
      1
      (string-downcase str)
      (##string-downcase str))))

(define-prim (##string-foldcase str)

  (include "~~lib/gambit/prim/prim#.scm") ;; map fx+ to ##fx+, etc

  (macro-string-foldcase str 0 (string-length str)))

(define-prim (string-foldcase str)

  (include "~~lib/gambit/prim/prim#.scm") ;; map fx+ to ##fx+, etc
  (namespace ("" string-foldcase)) ;; but not string-foldcase to ##string-foldcase

  (macro-force-vars (str)
    (macro-check-string
      str
      1
      (string-foldcase str)
      (##string-foldcase str))))

(define-prim (##copy-string-list lst)

  (include "~~lib/gambit/prim/prim#.scm") ;; map fx+ to ##fx+, etc

  (define (copy lst i)
    (macro-force-vars (lst)
      (cond ((pair? lst)
             (let ((str (car lst)))
               (macro-force-vars (str)
                 (if (string? str)
                     (let ((x (copy (cdr lst) (fx+ i 1))))
                       (if (fixnum? x)
                           x
                           (cons str x)))
                     i))))
            ((null? lst)
             '())
            (else
             0))))

  (copy lst 1))

(define-prim&proc
  (string-prefix-length
   (s1     string)
   (s2     string)
   (start1 (index-range-incl 0 (string-length s1)) 0)
   (end1   (index-range-incl start1 (string-length s1)) (string-length s1))
   (start2 (index-range-incl 0 (string-length s2)) 0)
   (end2   (index-range-incl start2 (string-length s2)) (string-length s2)))

  (let* ((delta (fxmin (fx- end1 start1) (fx- end2 start2)))
         (end1 (fx+ start1 delta)))

    (if (and (eq? s1 s2) (fx= start1 start2))
        delta
        (let loop ((i start1) (j start2))
          (if (or (fx>= i end1)
                  (not (char=? (string-ref s1 i)
                               (string-ref s2 j))))
              (fx- i start1)
              (loop (fx+ i 1) (fx+ j 1)))))))

(define-prim&proc
  (string-suffix-length
   (s1     string)
   (s2     string)
   (start1 (index-range-incl 0 (string-length s1)) 0)
   (end1   (index-range-incl start1 (string-length s1)) (string-length s1))
   (start2 (index-range-incl 0 (string-length s2)) 0)
   (end2   (index-range-incl start2 (string-length s2)) (string-length s2)))

  (let* ((delta (fxmin (fx- end1 start1) (fx- end2 start2)))
         (start1 (fx- end1 delta)))

    (if (and (eq? s1 s2) (fx= end1 end2))
        delta
        (let loop ((i (fx- end1 1)) (j (fx- end2 1)))
          (if (or (fx< i start1)
                  (not (char=? (string-ref s1 i)
                               (string-ref s2 j))))
              (fx- (fx- end1 i) 1)
              (loop (fx- i 1) (fx- j 1)))))))

(define-prim&proc
  (string-prefix-length-ci
   (s1     string)
   (s2     string)
   (start1 (index-range-incl 0 (string-length s1)) 0)
   (end1   (index-range-incl start1 (string-length s1)) (string-length s1))
   (start2 (index-range-incl 0 (string-length s2)) 0)
   (end2   (index-range-incl start2 (string-length s2)) (string-length s2)))

  (let* ((delta (fxmin (fx- end1 start1) (fx- end2 start2)))
         (end1 (fx+ start1 delta)))

    (if (and (eq? s1 s2) (fx= start1 start2))
        delta
        (let loop ((i start1) (j start2))
          (if (or (fx>= i end1)
                  (not (char-ci=? (string-ref s1 i)
                                  (string-ref s2 j))))
              (fx- i start1)
              (loop (fx+ i 1) (fx+ j 1)))))))

(define-prim&proc
  (string-suffix-length-ci
   (s1     string)
   (s2     string)
   (start1 (index-range-incl 0 (string-length s1)) 0)
   (end1   (index-range-incl start1 (string-length s1)) (string-length s1))
   (start2 (index-range-incl 0 (string-length s2)) 0)
   (end2   (index-range-incl start2 (string-length s2)) (string-length s2)))

  (let* ((delta (fxmin (fx- end1 start1) (fx- end2 start2)))
         (start1 (fx- end1 delta)))

    (if (and (eq? s1 s2) (fx= end1 end2))
        delta
        (let loop ((i (fx- end1 1)) (j (fx- end2 1)))
          (if (or (fx< i start1)
                  (not (char-ci=? (string-ref s1 i)
                                  (string-ref s2 j))))
              (fx- (fx- end1 i) 1)
              (loop (fx- i 1) (fx- j 1)))))))

(define-prim&proc
  (string-prefix?
   (s1     string)
   (s2     string)
   (start1 (index-range-incl 0 (string-length s1)) 0)
   (end1   (index-range-incl start1 (string-length s1)) (string-length s1))
   (start2 (index-range-incl 0 (string-length s2)) 0)
   (end2   (index-range-incl start2 (string-length s2)) (string-length s2)))

  (let ((len1 (fx- end1 start1)))
    (and (fx<= len1 (fx- end2 start2))
         (fx= len1
              (string-prefix-length s1 s2 start1 end1 start2 end2)))))

(define-prim&proc
  (string-suffix?
   (s1     string)
   (s2     string)
   (start1 (index-range-incl 0 (string-length s1)) 0)
   (end1   (index-range-incl start1 (string-length s1)) (string-length s1))
   (start2 (index-range-incl 0 (string-length s2)) 0)
   (end2   (index-range-incl start2 (string-length s2)) (string-length s2)))

  (let ((len1 (fx- end1 start1)))
    (and (fx<= len1 (fx- end2 start2))
         (fx= len1
              (string-suffix-length s1 s2 start1 end1 start2 end2)))))

(define-prim&proc
  (string-prefix-ci?
   (s1     string)
   (s2     string)
   (start1 (index-range-incl 0 (string-length s1)) 0)
   (end1   (index-range-incl start1 (string-length s1)) (string-length s1))
   (start2 (index-range-incl 0 (string-length s2)) 0)
   (end2   (index-range-incl start2 (string-length s2)) (string-length s2)))

  (let ((len1 (fx- end1 start1)))
    (and (fx<= len1 (fx- end2 start2))
         (fx= len1
              (string-prefix-length-ci s1 s2 start1 end1 start2 end2)))))

(define-prim&proc
  (string-suffix-ci?
   (s1     string)
   (s2     string)
   (start1 (index-range-incl 0 (string-length s1)) 0)
   (end1   (index-range-incl start1 (string-length s1)) (string-length s1))
   (start2 (index-range-incl 0 (string-length s2)) 0)
   (end2   (index-range-incl start2 (string-length s2)) (string-length s2)))

  (let ((len1 (fx- end1 start1)))
    (and (fx<= len1 (fx- end2 start2))
         (fx= len1
              (string-suffix-length-ci s1 s2 start1 end1 start2 end2)))))

(define-prim&proc
  (string-contains
   (s1     string)
   (s2     string)
   (start1 (index-range-incl 0 (string-length s1)) 0)
   (end1   (index-range-incl start1 (string-length s1)) (string-length s1))
   (start2 (index-range-incl 0 (string-length s2)) 0)
   (end2   (index-range-incl start2 (string-length s2)) (string-length s2)))

  (let* ((len (fx- end2 start2))
	 (limit (fx- end1 len)))
    (let loop1 ((i start1))
      (and (fx<= i limit)
           (let loop2 ((j (fx- len 1)))
             (if (fx>= j 0)
                 (if (char=? (string-ref s1 (fx+ i j))
                             (string-ref s2 j))
                     (loop2 (fx- j 1))
                     (loop1 (fx+ i 1)))
                 i))))))

(define-prim&proc
  (string-contains-ci
   (s1     string)
   (s2     string)
   (start1 (index-range-incl 0 (string-length s1)) 0)
   (end1   (index-range-incl start1 (string-length s1)) (string-length s1))
   (start2 (index-range-incl 0 (string-length s2)) 0)
   (end2   (index-range-incl start2 (string-length s2)) (string-length s2)))

  (let* ((len (fx- end2 start2))
	 (limit (fx- end1 len)))
    (let loop1 ((i start1))
      (and (fx<= i limit)
           (let loop2 ((j (fx- len 1)))
             (if (fx>= j 0)
                 (if (char-ci=? (string-ref s1 (fx+ i j))
                                (string-ref s2 j))
                     (loop2 (fx- j 1))
                     (loop1 (fx+ i 1)))
                 i))))))
