(define (targ-end-dump)
  (targ-line)
  (targ-display "#endif")
  (targ-line)
  (close-output-port targ-port))

(define (targ-sort lst ->string)
  (sort-list
    lst
    (lambda (x y)
      (string<? (->string (car x)) (->string (car y))))))

(define (targ-write-rsrc-names marker lst)
  (targ-display "( ")
  (targ-write-escaped marker)
  (targ-line)
  (for-each
    (lambda (r)
      (let ((name (targ-rsrc-name r)))
        (write-returning-len-without-read-macros name targ-port)
        (targ-line)))
    lst)
  (targ-display ") ")
  (targ-write-escaped marker)
  (targ-line))

(define (targ-write-escaped obj)
  ;; writes obj so that it can't be part of valid C code (even in a
  ;; C string or mutliline C comment)
  (targ-display "#|*/\"*/\"")
  (write-returning-len-without-read-macros obj targ-port)
  (targ-display "|#"))

(define (targ-dump-module-info name linker-name linkfile? extension? meta-info)

  (targ-macro-definition '("VERSION")
                         (compiler-version))

  (targ-macro-definition (if linkfile?
                             '("LINKFILE_NAME")
                             '("MODULE_NAME"))
                         (targ-c-string name))

  (targ-macro-definition '("LINKER_ID")
                         (targ-linker-id linker-name))

  (if linkfile?

      (targ-macro-definition (if extension?
                                 '("INCREMENTAL_LINKFILE")
                                 '("FLAT_LINKFILE"))
                             #f)

      (targ-macro-definition '("MH_PROC")
                             (targ-c-id-host name)))

  (let ((script-line
         (cond ((assq 'script-line meta-info)
                =>
                (lambda (pair)
                  (let ((x (cdr pair)))
                    (if (pair? x) (car x) x))))
               (else
                #f))))
    (targ-macro-definition '("SCRIPT_LINE")
                           (if script-line
                               (targ-c-string script-line)
                               0))))

(define (targ-begin-shard-guard shard-idx)
  (targ-line)
  (targ-display "#if !defined(")
  (targ-display c-id-prefix)
  (targ-display-no-line-info "GAMBIT_SHARD) || ")
  (targ-display c-id-prefix)
  (targ-display-no-line-info "GAMBIT_SHARD == ")
  (targ-display-no-line-info shard-idx)
  (targ-line))

(define (targ-end-shard-guard)
  (targ-display "#endif /* ")
  (targ-display-no-line-info c-id-prefix)
  (targ-display-no-line-info "GAMBIT_SHARD */")
  (targ-line))

(define (targ-meta-info-forces-single-host? meta-info)
  (define (contains-single-host? s)
    (and (string? s)
         (let ((n (string-length s))
               (pat "-D___SINGLE_HOST")
               (m 16))
           (let loop ((i 0))
             (and (<= (+ i m) n)
                  (or (let check ((j 0))
                        (or (= j m)
                            (and (char=? (string-ref s (+ i j))
                                         (string-ref pat j))
                                 (check (+ j 1)))))
                      (loop (+ i 1))))))))
  (and (pair? meta-info)
       (let ((cc-opts (assq 'cc-options meta-info)))
         (and cc-opts
              (let loop ((xs (cdr cc-opts)))
                (and (pair? xs)
                     (or (contains-single-host? (car xs))
                         (loop (cdr xs)))))))))

(define (targ-sub-obj-weight obj)
  ;; Approximate the emitted C initializer chunk lines for a subtyped literal
  ;; so large static data tables (e.g. Unicode u8vectors in lib/_std) carry
  ;; their true Shard-0 compilation weight in LPT balancing.
  (case (targ-obj-subtype obj)
    ((s8vector)  (+ 1 (quotient (s8vect-length obj) targ-max-word-size)))
    ((u8vector)  (+ 1 (quotient (u8vect-length obj) targ-max-word-size)))
    ((s16vector) (+ 1 (quotient (s16vect-length obj) (quotient targ-max-word-size 2))))
    ((u16vector) (+ 1 (quotient (u16vect-length obj) (quotient targ-max-word-size 2))))
    ((s32vector) (+ 1 (quotient (s32vect-length obj) (quotient targ-max-word-size 4))))
    ((u32vector) (+ 1 (quotient (u32vect-length obj) (quotient targ-max-word-size 4))))
    ((s64vector) (+ 1 (s64vect-length obj)))
    ((u64vector) (+ 1 (u64vect-length obj)))
    ((f32vector) (+ 1 (quotient (f32vect-length obj) (quotient targ-max-word-size 4))))
    ((f64vector) (+ 1 (f64vect-length obj)))
    ((string)    (+ 1 (quotient (string-length obj) targ-max-word-size)))
    ((vector)    (+ 1 (vector-length obj)))
    ((structure) (+ 1 (length (structure->list obj))))
    ((bignum bigfixnum)
     (+ 1 (quotient (length (targ-bignum-digits obj))
                    (quotient targ-max-adigit-width
                              targ-min-adigit-width))))
    (else 1)))

(define (targ-sub-list-weight sub-list)
  (let loop ((lst sub-list) (acc 0))
    (if (pair? lst)
        (loop (cdr lst) (+ acc (targ-sub-obj-weight (car (car lst)))))
        acc)))

(define (targ-c-decl-ool-cproc? x)
  (and (pair? x)
       (eq? (car x) 'append)
       (pair? (cdr x))
       (string? (cadr x))
       (string=? (cadr x) "#define ")))

(define (targ-c-decl-header-only? x)
  ;; Return #t iff x is a raw C declaration string containing only whitespace,
  ;; comments, and balanced preprocessor directives (#include of headers,
  ;; #define/#undef, #if/#ifdef/#ifndef/#elif/#else/#endif, #pragma).
  ;; Such declarations emit zero linkage symbols or mutable state and may be
  ;; hoisted outside Shard 0 so inline ##c-code procedures shard freely.
  (and (string? x)
       (let ((n (string-length x)))
         (define (ws? c)
           (or (char=? c #\space)
               (char=? c #\tab)
               (char=? c #\return)
               (char=? c #\page)))
         (define (skip-block-comment i)
           (let loop ((j (+ i 2)))
             (cond ((>= (+ j 1) n) #f)
                   ((and (char=? (string-ref x j) #\*)
                         (char=? (string-ref x (+ j 1)) #\/))
                    (+ j 2))
                   (else (loop (+ j 1))))))
         (define (skip-line-comment i)
           (let loop ((j (+ i 2)))
             (cond ((>= j n) n)
                   ((char=? (string-ref x j) #\newline) j)
                   (else (loop (+ j 1))))))
         (define (skip-logical-directive-line i)
           (let loop ((j i))
             (cond ((>= j n) n)
                   ((and (char=? (string-ref x j) #\/)
                         (< (+ j 1) n)
                         (char=? (string-ref x (+ j 1)) #\*))
                    (let ((k (skip-block-comment j)))
                      (and k (loop k))))
                   ((and (char=? (string-ref x j) #\/)
                         (< (+ j 1) n)
                         (char=? (string-ref x (+ j 1)) #\/))
                    (loop (skip-line-comment j)))
                   ((char=? (string-ref x j) #\\)
                    (cond ((and (< (+ j 1) n)
                                (char=? (string-ref x (+ j 1)) #\newline))
                           (loop (+ j 2)))
                          ((and (< (+ j 2) n)
                                (char=? (string-ref x (+ j 1)) #\return)
                                (char=? (string-ref x (+ j 2)) #\newline))
                           (loop (+ j 3)))
                          (else (loop (+ j 1)))))
                   ((char=? (string-ref x j) #\newline)
                    (+ j 1))
                   (else
                    (loop (+ j 1))))))
         (define (include-safe? i end)
           (let loop ((j i))
             (if (and (< j end) (ws? (string-ref x j)))
                 (loop (+ j 1))
                 (if (>= j end)
                     #f
                     (let ((delim (string-ref x j)))
                       (cond ((char=? delim #\<) #t)
                             ((char=? delim #\")
                              (let find-end ((k (+ j 1)))
                                (cond ((>= k end) #f)
                                      ((char=? (string-ref x k) #\")
                                       (let* ((inc (substring x (+ j 1) k))
                                              (len (string-length inc)))
                                         (define (ends? suf)
                                           (let ((slen (string-length suf)))
                                             (and (>= len slen)
                                                  (string=? (substring inc (- len slen) len)
                                                            suf))))
                                         (not (or (ends? ".c")
                                                  (ends? ".C")
                                                  (ends? ".cc")
                                                  (ends? ".cpp")
                                                  (ends? ".cxx")
                                                  (ends? ".m")
                                                  (ends? ".mm")))))
                                      (else (find-end (+ k 1))))))
                             (else #f)))))))
         (let scan ((i 0) (if-depth 0))
           (cond ((>= i n) (= if-depth 0))
                 ((or (ws? (string-ref x i))
                      (char=? (string-ref x i) #\newline))
                  (scan (+ i 1) if-depth))
                 ((and (char=? (string-ref x i) #\/)
                       (< (+ i 1) n)
                       (char=? (string-ref x (+ i 1)) #\/))
                  (scan (skip-line-comment i) if-depth))
                 ((and (char=? (string-ref x i) #\/)
                       (< (+ i 1) n)
                       (char=? (string-ref x (+ i 1)) #\*))
                  (let ((k (skip-block-comment i)))
                    (and k (scan k if-depth))))
                 ((char=? (string-ref x i) #\#)
                  (let skip-ws ((j (+ i 1)))
                    (if (and (< j n) (ws? (string-ref x j)))
                        (skip-ws (+ j 1))
                        (let read-kw ((k j))
                          (if (and (< k n)
                                   (let ((c (string-ref x k)))
                                     (and (char>=? c #\a) (char<=? c #\z))))
                              (read-kw (+ k 1))
                              (let ((kw (substring x j k))
                                    (next (skip-logical-directive-line k)))
                                (and next
                                     (cond ((string=? kw "include")
                                            (and (include-safe? k next)
                                                 (scan next if-depth)))
                                           ((or (string=? kw "if")
                                                (string=? kw "ifdef")
                                                (string=? kw "ifndef"))
                                            (scan next (+ if-depth 1)))
                                           ((string=? kw "endif")
                                            (and (> if-depth 0)
                                                 (scan next (- if-depth 1))))
                                           ((or (string=? kw "elif")
                                                (string=? kw "else"))
                                            (and (> if-depth 0)
                                                 (scan next if-depth)))
                                           ((or (string=? kw "define")
                                                (string=? kw "undef")
                                                (string=? kw "pragma"))
                                            (scan next if-depth))
                                           (else #f)))))))))
                 (else #f))))))

(define (targ-c-decls-user-header-only? c-decls)
  (let loop ((lst c-decls))
    (if (pair? lst)
        (let ((x (car lst)))
          (and (or (targ-c-decl-ool-cproc? x)
                   (targ-c-decl-header-only? x))
               (loop (cdr lst))))
        #t)))

(define (targ-partition-host-shards prc-list anchor-weight c-decls c-inits meta-info)
  (if (or (not targ-host-shards?)
          (null? prc-list)
          (targ-meta-info-forces-single-host? meta-info))
      (vector prc-list)
      (let ((user-header-only? (targ-c-decls-user-header-only? c-decls))
            (w0 (+ anchor-weight
                   (* targ-host-prologue-weight
                      (+ (length c-decls) (length c-inits)))))
            (w-pure 0)
            (pure-rev '()))
        (let scan ((lst prc-list) (idx 0))
          (if (pair? lst)
              (let* ((obj (car lst))
                     (proc (car obj))
                     (info (car (cdr obj)))
                     (val-lbls (vector-ref info 1))
                     (body-len (vector-ref info 6))
                     ;; Sum exact emitted statement weights across hot direct
                     ;; segment functions and any cold-reachable recovery blocks.
                     (seg-plan (and targ-c-entries? (targ-proc-segments obj)))
                     (w (if seg-plan
                            (let* ((blocks (vector-ref seg-plan 0))
                                   (segs (vector-ref seg-plan 1))
                                   (has-cold? (vector-ref seg-plan 5))
                                   (cold-reach (vector-ref seg-plan 7))
                                   (nb-blocks (vector-length blocks))
                                   (nb-fns (+ (length segs)
                                              (if has-cold? 1 0)))
                                   (hot-len
                                    (let sloop ((sl segs) (acc 0))
                                      (if (pair? sl)
                                          (sloop (cdr sl)
                                                 (let mloop ((ml (vector-ref (car sl) 1))
                                                             (a acc))
                                                   (if (pair? ml)
                                                       (let ((b (vector-ref blocks (car ml))))
                                                         (mloop (cdr ml)
                                                                (+ a 1 (length (vector-ref b 5)))))
                                                       a)))
                                          acc)))
                                   (cold-len
                                    (if has-cold?
                                        (let cloop ((bi 0) (acc 0))
                                          (if (< bi nb-blocks)
                                              (cloop (+ bi 1)
                                                     (if (vector-ref cold-reach bi)
                                                         (+ acc 1 (length (vector-ref (vector-ref blocks bi) 5)))
                                                         acc))
                                              acc))
                                        0)))
                              (+ (* nb-fns targ-host-prologue-weight)
                                 hot-len
                                 cold-len))
                            (+ targ-host-prologue-weight body-len)))
                     (uses-c? (vector-ref info 7))
                     (pin-s0? (or (proc-obj-c-name proc)
                                  (not (bbs? (proc-obj-code proc)))
                                  (and uses-c? (not user-header-only?)))))
                (if pin-s0?
                    (set! w0 (+ w0 w))
                    (begin
                      (set! w-pure (+ w-pure w))
                      (set! pure-rev (cons (vector obj idx w) pure-rev))))
                (scan (cdr lst) (+ idx 1)))))
        (let* ((b targ-host-shard-weight)
               (n-pure (length pure-rev))
               (k-extra
                (if (or (< (+ w0 w-pure) (* 2 b))
                        (< w-pure b)
                        (= n-pure 0))
                    0
                    (min n-pure
                         (- (quotient (+ w-pure (min w0 b)) b) 1))))
               (k (+ 1 (max 0 k-extra))))
          (if (<= k 1)
              (vector prc-list)
              (let* ((sorted-pure
                      (sort-list
                       pure-rev
                       (lambda (a b)
                         (let ((wa (vector-ref a 2))
                               (wb (vector-ref b 2)))
                           (if (= wa wb)
                               (< (vector-ref a 1) (vector-ref b 1))
                               (> wa wb))))))
                     (loads (make-vector k 0))
                     (proc-shard (make-vector (length prc-list) 0))
                     (shards-rev (make-vector k '())))
                (vector-set! loads 0 w0)
                (for-each
                 (lambda (entry)
                   (let ((orig-idx (vector-ref entry 1))
                         (w (vector-ref entry 2)))
                     ;; Populate any empty shard 1..k-1 first, then pick minimum load.
                     (let find-empty ((s 1))
                       (if (< s k)
                           (if (= (vector-ref loads s) 0)
                               (begin
                                 (vector-set! proc-shard orig-idx s)
                                 (vector-set! loads s w))
                               (find-empty (+ s 1)))
                           (let find-min ((s 1)
                                          (best-s 0)
                                          (best-load (vector-ref loads 0)))
                             (if (< s k)
                                 (let ((ld (vector-ref loads s)))
                                   (if (< ld best-load)
                                       (find-min (+ s 1) s ld)
                                       (find-min (+ s 1) best-s best-load)))
                                 (begin
                                   (vector-set! proc-shard orig-idx best-s)
                                   (vector-set! loads best-s (+ best-load w)))))))))
                 sorted-pure)
                (let collect ((lst prc-list) (idx 0))
                  (if (pair? lst)
                      (let ((s (vector-ref proc-shard idx)))
                        (vector-set! shards-rev
                                     s
                                     (cons (car lst) (vector-ref shards-rev s)))
                        (collect (cdr lst) (+ idx 1)))))
                (let finish ((s 0))
                  (if (< s k)
                      (begin
                        (vector-set! shards-rev
                                     s
                                     (reverse (vector-ref shards-rev s)))
                        (finish (+ s 1)))))
                shards-rev))))))

(define (targ-dump-sym-key-glo-comp sym-list key-list glo-list sharded?)

  (if (and sharded?
           (or (not (null? sym-list))
               (not (null? key-list))))
      (targ-begin-shard-guard 0))

  (if (not (null? sym-list))
    (begin
      (targ-line)
      (for-each
        (lambda (s)
          (let ((sym (car s)))
            (if (symbol-object-interned? sym)
                (let ((name (symbol->string sym)))
                  (targ-code* (list "NEED_SYM" (targ-c-id-sym name)))))))
        sym-list)))

  (if (not (null? key-list))
    (begin
      (targ-line)
      (for-each
        (lambda (k)
          (let ((key (car k)))
            (if (keyword-object-interned? key)
                (let ((name (keyword-object->string key)))
                  (targ-code* (list "NEED_KEY" (targ-c-id-key name)))))))
        key-list)))

  (if (and sharded?
           (or (not (null? sym-list))
               (not (null? key-list))))
      (targ-end-shard-guard))

  (if (not (null? glo-list))
    (begin
      (targ-line)
      (for-each
        (lambda (g)
          (let ((name (symbol->string (car g))))
            (targ-code* (list "NEED_GLO" (targ-c-id-glo name)))))
        glo-list)))

  (if (and sharded? (not (null? sym-list)))
      (targ-begin-shard-guard 0))

  (targ-dump-section "BEGIN_SYM" "END_SYM" #f sym-list
    (lambda (i s)
      (targ-cell-set! (cdr s) i)
      (let ((name (symbol->string (car s))))
        (targ-code* (list "DEF_SYM"
                          i
                          (targ-c-id-sym name)
                          (targ-c-string name))))))

  (if (and sharded? (not (null? sym-list)))
      (targ-end-shard-guard))

  (targ-dump-section #f #f #f sym-list
    (lambda (i s)
      (let ((name (symbol->string (car s))))
        (targ-macro-definition (targ-c-id-sym2 name)
                               (list "SYM"
                                     i
                                     (targ-c-id-sym name))))))

  (if (and sharded? (not (null? key-list)))
      (targ-begin-shard-guard 0))

  (targ-dump-section "BEGIN_KEY" "END_KEY" #f key-list
    (lambda (i k)
      (targ-cell-set! (cdr k) i)
      (let ((name (keyword-object->string (car k))))
        (targ-code* (list "DEF_KEY"
                          i
                          (targ-c-id-key name)
                          (targ-c-string name))))))

  (if (and sharded? (not (null? key-list)))
      (targ-end-shard-guard))

  (targ-dump-section #f #f #f key-list
    (lambda (i k)
      (let ((name (keyword-object->string (car k))))
        (targ-macro-definition (targ-c-id-key2 name)
                               (list "KEY"
                                     i
                                     (targ-c-id-key name))))))

  (let ((glos
         (append (keep targ-glo-supplied? glo-list)
                 (keep targ-glo-not-supplied? glo-list))))

    (if (and sharded? (not (null? glos)))
        (targ-begin-shard-guard 0))

    (targ-dump-section "BEGIN_GLO" "END_GLO" #f glos
      (lambda (i g)
        (targ-cell-set! (cadr g) i)
        (let ((name (symbol->string (car g))))
          (targ-code* (list "DEF_GLO"
                            i
                            (targ-c-string name))))))

    (if (and sharded? (not (null? glos)))
        (targ-end-shard-guard))

    (targ-dump-section #f #f #f glos
      (lambda (i g)
        (let ((name (symbol->string (car g))))
          (targ-macro-definition (targ-c-id-glo2 name)
                                 (list "GLO"
                                       i
                                       (targ-c-id-glo name)))
          (targ-macro-definition (targ-c-id-prm2 name)
                                 (list "PRM"
                                       i
                                       (targ-c-id-glo name))))))))

(define (targ-dump-sym-key-glo-link
          old-sym-glo-rsrc
          old-key-rsrc
          new-sym-glo-rsrc
          new-key-rsrc)

  (targ-dump-section "BEGIN_OLD_KEY" "END_OLD_KEY" #f old-key-rsrc
    (lambda (i r)
      (let* ((name (targ-rsrc-name r))
             (key (targ-c-id-key name)))
        (targ-code* (list "DEF_OLD_KEY" key)))))

  (targ-dump-section "BEGIN_OLD_SYM_GLO" "END_OLD_SYM_GLO" #f old-sym-glo-rsrc
    (lambda (i r)
      (let* ((name (targ-rsrc-name r))
             (sym (targ-c-id-sym name))
             (glo (targ-c-id-glo name)))
        (targ-code* (list "DEF_OLD_SYM_GLO" sym glo)))))

  (let ((key-count 0) (prev-key 0) (sym-count 0) (prev-sym 0))

    (targ-dump-section "BEGIN_NEW_KEY" "END_NEW_KEY" #f new-key-rsrc
      (lambda (i r)
        (let* ((name (targ-rsrc-name r))
               (key (targ-c-id-key name))
               (id (targ-sub-name key-count)))
          (targ-dump-nstring name id)
          (targ-code*
            (list "DEF_NEW_KEY" prev-key key id (targ-hash name)))
          (set! key-count (+ key-count 1))
          (set! prev-key key))))

    (targ-line)
    (targ-code* '("BEGIN_NEW_SYM_GLO"))
    (for-each
      (lambda (r)
        (let* ((name (targ-rsrc-name r))
               (sym (targ-c-id-sym name))
               (glo (targ-c-id-glo name))
               (id (targ-sub-name (+ key-count sym-count))))
          (targ-dump-nstring name id)
          (targ-code*
            (list (if (targ-rsrc-supplied? r)
                    "DEF_NEW_SYM_GLO_SUP"
                    "DEF_NEW_SYM_GLO")
                  prev-sym
                  sym
                  id
                  (targ-hash name)
                  glo))
          (set! sym-count (+ sym-count 1))
          (set! prev-sym sym)))
      new-sym-glo-rsrc)
    (targ-code* (list "END_NEW_SYM_GLO" prev-sym prev-key))))

(define (targ-define-count name n)
  (if (not (= n 0))
      (targ-macro-definition (list name) n)))

(define (targ-define-prefix var)
  (targ-display "#undef ")
  (targ-code var)
  (targ-line)
  (targ-display "#define ")
  (targ-code var))

(define (targ-dump-section begin-name end-name comma? lst dump)
  (if (not (null? lst))
    (begin
      (targ-line)
      (if begin-name (targ-code* (list begin-name)))
      (if comma? (targ-display " "))
      (dump 0 (car lst))
      (let loop ((i 1) (lst (cdr lst)))
        (if (not (null? lst))
          (begin
            (if comma? (targ-display ","))
            (dump i (car lst))
            (loop (+ i 1) (cdr lst)))))
      (if end-name (targ-code* (list end-name))))))

(define targ-packed-cns-threshold 16)
(define targ-packed-sub-threshold 16)

(define targ-cns-hex-digits "0123456789abcdef")

(define (targ-sub-packable? x mir-data-sub-tbl)
  (and (not (and mir-data-sub-tbl (table-ref mir-data-sub-tbl x #f)))
       (case (targ-obj-subtype (car x))
         ((vector structure box string ratnum cpxnum symbol keyword) #t)
         (else #f))))

;; Return #(packed-count unpacked-count fixed-words str-count str-chars).
(define (targ-sub-pack-stats objs mir-data-sub-tbl)
  (let loop ((lst objs) (p-cnt 0) (u-cnt 0) (f-words 0) (s-cnt 0) (s-chars 0))
    (if (pair? lst)
        (let ((x (car lst)))
          (if (targ-sub-packable? x mir-data-sub-tbl)
              (let* ((obj (car x))
                     (subtype (targ-obj-subtype obj)))
                (case subtype
                  ((vector)
                   (loop (cdr lst) (+ p-cnt 1) u-cnt
                         (+ f-words (vector-length obj)) s-cnt s-chars))
                  ((structure)
                   (loop (cdr lst) (+ p-cnt 1) u-cnt
                         (+ f-words (length (structure->list obj))) s-cnt s-chars))
                  ((box)
                   (loop (cdr lst) (+ p-cnt 1) u-cnt (+ f-words 1) s-cnt s-chars))
                  ((ratnum cpxnum)
                   (loop (cdr lst) (+ p-cnt 1) u-cnt (+ f-words 2) s-cnt s-chars))
                  ((symbol)
                   (loop (cdr lst) (+ p-cnt 1) u-cnt (+ f-words 4) s-cnt s-chars))
                  ((keyword)
                   (loop (cdr lst) (+ p-cnt 1) u-cnt (+ f-words 3) s-cnt s-chars))
                  ((string)
                   (loop (cdr lst) (+ p-cnt 1) u-cnt f-words
                         (+ s-cnt 1) (+ s-chars (string-length obj))))
                  (else
                   (loop (cdr lst) p-cnt (+ u-cnt 1) f-words s-cnt s-chars))))
              (loop (cdr lst) p-cnt (+ u-cnt 1) f-words s-cnt s-chars)))
        (vector p-cnt u-cnt f-words s-cnt s-chars))))

(define (targ-with-packed-u32 begin-macro end-macro body-fn)
  (let ((b0 0) (b1 0) (b2 0) (b3 0)
        (bcount 0)
        (wcount 0))

    (define (flush-word!)
      (if (> wcount 0)
          (if (= (modulo wcount 8) 0)
              (begin
                (write-char #\, targ-port)
                (targ-line))
              (write-char #\, targ-port)))
      (display "0x" targ-port)
      (write-char (string-ref targ-cns-hex-digits (quotient b3 16)) targ-port)
      (write-char (string-ref targ-cns-hex-digits (modulo b3 16)) targ-port)
      (write-char (string-ref targ-cns-hex-digits (quotient b2 16)) targ-port)
      (write-char (string-ref targ-cns-hex-digits (modulo b2 16)) targ-port)
      (write-char (string-ref targ-cns-hex-digits (quotient b1 16)) targ-port)
      (write-char (string-ref targ-cns-hex-digits (modulo b1 16)) targ-port)
      (write-char (string-ref targ-cns-hex-digits (quotient b0 16)) targ-port)
      (write-char (string-ref targ-cns-hex-digits (modulo b0 16)) targ-port)
      (write-char #\U targ-port)
      (set! wcount (+ wcount 1))
      (set! b0 0)
      (set! b1 0)
      (set! b2 0)
      (set! b3 0)
      (set! bcount 0))

    (define (emit-byte! b)
      (case bcount
        ((0) (set! b0 b) (set! bcount 1))
        ((1) (set! b1 b) (set! bcount 2))
        ((2) (set! b2 b) (set! bcount 3))
        (else (set! b3 b) (flush-word!))))

    (define (emit-uleb! n)
      (let ()
        (declare (generic))
        (let loop ((v n))
          (let ((lo (modulo v 128))
                (hi (quotient v 128)))
            (if (= hi 0)
                (emit-byte! lo)
                (begin
                  (emit-byte! (+ lo 128))
                  (loop hi)))))))

    (define (emit-signed-uleb! n)
      (let ()
        (declare (generic))
        (let* ((neg? (< n 0))
               (sign (if neg? 1 0))
               (mag (if neg? (- -1 n) n))
               (lo (+ (* (modulo mag 64) 2) sign))
               (hi (quotient mag 64)))
          (if (= hi 0)
              (emit-byte! lo)
              (begin
                (emit-byte! (+ lo 128))
                (emit-uleb! hi))))))

    (define (emit-tagged! tag val)
      (let ((lo (modulo val 16))
            (hi (quotient val 16)))
        (if (= hi 0)
            (emit-byte! (+ tag (* lo 8)))
            (begin
              (emit-byte! (+ 128 tag (* lo 8)))
              (emit-uleb! hi)))))

    (define (emit-signed-tagged! tag n)
      (let ()
        (declare (generic))
        (let* ((neg? (< n 0))
               (sign (if neg? 1 0))
               (mag (if neg? (- -1 n) n))
               (lo (+ (* (modulo mag 8) 2) sign))
               (hi (quotient mag 8)))
          (if (= hi 0)
              (emit-byte! (+ tag (* lo 8)))
              (begin
                (emit-byte! (+ 128 tag (* lo 8)))
                (emit-uleb! hi))))))

    (define (emit-special! code)
      (emit-byte! (+ 7 (* code 8))))

    (define (encode-ref! obj pair-idx)
      (define (err)
        (compiler-internal-error
          "targ-with-packed-u32, object was not scanned 'obj'" obj))
      (define (sub-idx sub-obj)
        (let ((x (ordered-table-lookup targ-sub-objs sub-obj)))
          (if x
              (targ-cell-val (cadr x))
              (err))))
      (let ((type (targ-obj-type obj)))
        (case type
          ((pair)
           (let ((x (ordered-table-lookup targ-cns-objs obj)))
             (if x
                 (let ((idx (targ-cell-val (cadr x))))
                   (if (and pair-idx (= idx (+ pair-idx 1)))
                       (emit-special! 15)
                       (emit-tagged! 0 idx)))
                 (err))))
          ((subtyped)
           (let ((subtype (targ-obj-subtype obj)))
             (case subtype
               ((symbol)
                (if (symbol-object-interned? obj)
                    (let ((x (table-ref targ-sym-objs obj #f)))
                      (if x
                          (emit-tagged! 1 (targ-cell-val x))
                          (err)))
                    (emit-tagged! 3 (sub-idx obj))))
               ((keyword)
                (if (keyword-object-interned? obj)
                    (let ((x (table-ref targ-key-objs obj #f)))
                      (if x
                          (emit-tagged! 2 (targ-cell-val x))
                          (err)))
                    (emit-tagged! 3 (sub-idx obj))))
               ((bigfixnum)
                (let ((x (table-ref targ-num-objs obj #f)))
                  (if x
                      (begin
                        (emit-special! 14)
                        (emit-uleb! (sub-idx x))
                        (emit-signed-uleb! obj))
                      (err))))
               ((flonum bignum ratnum cpxnum)
                (let ((x (table-ref targ-num-objs obj #f)))
                  (if x
                      (emit-tagged! 3 (sub-idx x))
                      (err))))
               ((procedure)
                (let ((x (table-ref targ-prc-objs-seen obj #f)))
                  (if x
                      (emit-tagged! 4 (targ-cell-val (car (cdddr x))))
                      (err))))
               (else
                (emit-tagged! 3 (sub-idx obj))))))
          ((boolean)  (emit-special! (if (eq? obj #t) 1 0)))
          ((null)     (emit-special! 2))
          ((absent)   (emit-special! 3))
          ((unused)   (emit-special! 4))
          ((deleted)  (emit-special! 5))
          ((void)     (emit-special! 6))
          ((unbound1) (emit-special! 7))
          ((unbound2) (emit-special! 8))
          ((eof)      (emit-special! 9))
          ((optional) (emit-special! 10))
          ((key)      (emit-special! 11))
          ((rest)     (emit-special! 12))
          ((missing)  (emit-special! 13))
          ((fixnum)   (emit-signed-tagged! 5 obj))
          ((char)     (emit-tagged! 6 (character->unicode obj)))
          (else       (err)))))

    (targ-line)
    (targ-code* (list begin-macro))
    (body-fn emit-byte! emit-uleb! encode-ref!)
    (if (> bcount 0) (flush-word!))
    (targ-line)
    (targ-code* (list end-macro))))

(define (targ-dump-cns-packed objs)
  (targ-with-packed-u32
   "BEGIN_CNS_PACKED"
   "END_CNS_PACKED"
   (lambda (emit-byte! emit-uleb! encode-ref!)
     (let loop ((i 0) (lst objs))
       (if (pair? lst)
           (let ((pair (caar lst)))
             (encode-ref! (car pair) i)
             (encode-ref! (cdr pair) i)
             (loop (+ i 1) (cdr lst))))))))

(define (targ-dump-cns objs)
  (if (>= (length objs) targ-packed-cns-threshold)
      (targ-dump-cns-packed objs)
      (targ-dump-section "BEGIN_CNS" "END_CNS" #t objs
        (lambda (i x)
          (let ((obj (car x)) (i (caddr x)))
            (targ-code* (list "DEF_CNS"
                              (targ-heap-ref-obj (car obj))
                              (targ-heap-ref-obj (cdr obj)))))))))

(define (targ-dump-sub-entry obj id)
  (let ((subtype (targ-obj-subtype obj)))
    (case subtype
      ((symbol)
       (targ-dump-symbol obj id))
      ((keyword)
       (targ-dump-keyword obj id))
      ((string)
       (targ-dump-string obj id))
      ((bignum)
       (targ-dump-bignum obj id))
      ((bigfixnum)
       (targ-dump-bigfixnum obj id))
      ((ratnum)
       (targ-dump-ratnum obj id))
      ((flonum)
       (targ-dump-flonum obj id))
      ((cpxnum)
       (targ-dump-cpxnum obj id))
      ((vector
        s8vector
        u8vector
        s16vector
        u16vector
        s32vector
        u32vector
        s64vector
        u64vector
        f32vector
        f64vector
        structure
        box)
       (targ-dump-vector subtype obj id))
      (else
       (compiler-internal-error
         "targ-dump, unknown subtype" subtype)))))

(define (targ-dump-sub-packed objs packed-count mir-data-sub-tbl)
  (let ((unpacked-rev '()))
    (for-each
     (lambda (x)
       (if (not (targ-sub-packable? x mir-data-sub-tbl))
           (set! unpacked-rev (cons x unpacked-rev))))
     objs)
    (let ((unpacked (reverse unpacked-rev)))
      (let sub-loop ((lst unpacked) (in-mir-skip? #f))
        (if (pair? lst)
            (let* ((x (car lst))
                   (skip? (and mir-data-sub-tbl
                               (table-ref mir-data-sub-tbl x #f)))
                   (obj (car x))
                   (id (targ-sub-name (caddr x))))
              (if (and skip? (not in-mir-skip?))
                  (begin
                    (targ-display "#ifndef ")
                    (targ-display-no-line-info c-id-prefix)
                    (targ-display-no-line-info "GAMBIT_DIRECT_MIR")
                    (targ-line)))
              (if (and (not skip?) in-mir-skip?)
                  (begin
                    (targ-display "#endif /* !")
                    (targ-display-no-line-info c-id-prefix)
                    (targ-display-no-line-info "GAMBIT_DIRECT_MIR */")
                    (targ-line)))
              (targ-dump-sub-entry obj id)
              (sub-loop (cdr lst) skip?))
            (if in-mir-skip?
                (begin
                  (targ-display "#endif /* !")
                  (targ-display-no-line-info c-id-prefix)
                  (targ-display-no-line-info "GAMBIT_DIRECT_MIR */")
                  (targ-line)))))
      (if (pair? unpacked)
          (targ-dump-section "BEGIN_SUB_UNPACKED" "END_SUB_UNPACKED" #t unpacked
            (lambda (i x)
              (let ((idx (targ-cell-val (caddr x)))
                    (id (targ-sub-name (caddr x))))
                (targ-code* (list "DEF_SUB_UNPACKED" idx id))))))
      (targ-with-packed-u32
       "BEGIN_SUB_PACKED"
       "END_SUB_PACKED"
       (lambda (emit-byte! emit-uleb! encode-ref!)
         (define (emit-hdr! idx prev-idx kind len)
           (let* ((delta (- idx (+ prev-idx 1)))
                  (gap-bit (if (> delta 0) 128 0))
                  (len-nib (if (< len 15) len 15)))
             (emit-byte! (+ gap-bit (* kind 16) len-nib))
             (if (> delta 0) (emit-uleb! delta))
             (if (>= len 15) (emit-uleb! (- len 15)))))
         (emit-uleb! packed-count)
         (let loop ((lst objs) (prev-idx -1))
           (if (pair? lst)
               (let ((x (car lst)))
                 (if (targ-sub-packable? x mir-data-sub-tbl)
                     (let* ((obj (car x))
                            (idx (targ-cell-val (caddr x)))
                            (subtype (targ-obj-subtype obj)))
                       (case subtype
                         ((vector)
                          (let ((elems (vect->list obj)))
                            (emit-hdr! idx prev-idx 0 (length elems))
                            (for-each (lambda (e) (encode-ref! e #f)) elems)))
                         ((structure)
                          (let ((elems (structure->list obj)))
                            (emit-hdr! idx prev-idx 1 (length elems))
                            (for-each (lambda (e) (encode-ref! e #f)) elems)))
                         ((box)
                          (emit-hdr! idx prev-idx 2 1)
                          (encode-ref! (unbox-object obj) #f))
                         ((string)
                          (let ((chars (str->list obj)))
                            (emit-hdr! idx prev-idx 3 (length chars))
                            (for-each (lambda (c) (emit-uleb! (character->unicode c))) chars)))
                         ((ratnum)
                          (emit-hdr! idx prev-idx 4 2)
                          (encode-ref! (targ-numerator obj) #f)
                          (encode-ref! (targ-denominator obj) #f))
                         ((cpxnum)
                          (emit-hdr! idx prev-idx 5 2)
                          (encode-ref! (targ-real-part obj) #f)
                          (encode-ref! (targ-imag-part obj) #f))
                         ((symbol)
                          (emit-hdr! idx prev-idx 6 4)
                          (encode-ref! (symbol->string obj) #f)
                          (encode-ref! (symbol-object-hash obj) #f))
                         ((keyword)
                          (emit-hdr! idx prev-idx 7 3)
                          (encode-ref! (keyword-object->string obj) #f)
                          (encode-ref! (keyword-object-hash obj) #f)))
                       (loop (cdr lst) idx))
                     (loop (cdr lst) prev-idx))))))))))

(define (targ-dump-sub objs linker-name mir-data-sub-tbl sub-pack-stats)
  (if (not (null? objs))
    (begin
      (targ-line)
      (if mir-data-sub-tbl
          (begin
            (targ-display "#ifdef ")
            (targ-display-no-line-info c-id-prefix)
            (targ-display-no-line-info "GAMBIT_DIRECT_MIR")
            (targ-line)
            (for-each
             (lambda (x)
               (if (table-ref mir-data-sub-tbl x #f)
                   (let* ((idx (targ-cell-val (caddr x)))
                          (local-id (string-append c-id-prefix "X" (number->string idx)))
                          (mir-id (targ-mir-sub-id linker-name idx)))
                     (targ-display "extern ")
                     (targ-display-no-line-info c-id-prefix)
                     (targ-display-no-line-info "WORD ")
                     (targ-display-no-line-info mir-id)
                     (targ-display-no-line-info "[];")
                     (targ-line)
                     (targ-display "#define ")
                     (targ-display-no-line-info local-id)
                     (targ-display-no-line-info " ")
                     (targ-display-no-line-info mir-id)
                     (targ-line))))
             objs)
            (targ-display "#endif /* ")
            (targ-display-no-line-info c-id-prefix)
            (targ-display-no-line-info "GAMBIT_DIRECT_MIR */")
            (targ-line)))
      (let ((packed-count (if sub-pack-stats (vector-ref sub-pack-stats 0) 0)))
        (if (>= packed-count targ-packed-sub-threshold)
            (targ-dump-sub-packed objs packed-count mir-data-sub-tbl)
            (begin
              (let sub-loop ((lst objs) (in-mir-skip? #f))
                (if (pair? lst)
                    (let* ((x (car lst))
                           (skip? (and mir-data-sub-tbl
                                       (table-ref mir-data-sub-tbl x #f)))
                           (obj (car x))
                           (id (targ-sub-name (caddr x))))
                      (if (and skip? (not in-mir-skip?))
                          (begin
                            (targ-display "#ifndef ")
                            (targ-display-no-line-info c-id-prefix)
                            (targ-display-no-line-info "GAMBIT_DIRECT_MIR")
                            (targ-line)))
                      (if (and (not skip?) in-mir-skip?)
                          (begin
                            (targ-display "#endif /* !")
                            (targ-display-no-line-info c-id-prefix)
                            (targ-display-no-line-info "GAMBIT_DIRECT_MIR */")
                            (targ-line)))
                      (targ-dump-sub-entry obj id)
                      (sub-loop (cdr lst) skip?))
                    (if in-mir-skip?
                        (begin
                          (targ-display "#endif /* !")
                          (targ-display-no-line-info c-id-prefix)
                          (targ-display-no-line-info "GAMBIT_DIRECT_MIR */")
                          (targ-line)))))
              (targ-dump-section "BEGIN_SUB" "END_SUB" #t objs
                (lambda (i x)
                  (let ((id (targ-sub-name (caddr x))))
                    (targ-code* (list "DEF_SUB" id))))))))
      (targ-line))))

(define (targ-vector-like-object def-name id chunk-name elems convert cycle)
  (let ((len (length elems)))
    (targ-code* (list def-name id (targ-c-unsigned-long len)))
    (targ-vector-like-object-body chunk-name elems convert cycle)))

(define (targ-vector-like-object-body chunk-name elems convert cycle)
  (let ((len (length elems)))
    (let loop1 ((i 0) (elems elems))
      (if (<= i len)
        (let ((n (min cycle (- len i))))
          (let loop2 ((j (- n 1)) (elems elems) (lst '()))
            (if (>= j 0)
              (loop2 (- j 1) (cdr elems) (cons (convert (car elems)) lst))
              (begin
                (targ-display "               ")
                (targ-code* (cons chunk-name (cons n (reverse lst))))
                (if (= n cycle) (loop1 (+ i n) elems))))))))))

(define (targ-dump-symbol obj id)
  (targ-code* (list "DEF_SUB_SYM" id
                    (targ-heap-ref-obj (symbol->string obj))
                    (targ-heap-ref-obj (symbol-object-hash obj)))))

(define (targ-dump-keyword obj id)
  (targ-code* (list "DEF_SUB_KEY" id
                    (targ-heap-ref-obj (keyword-object->string obj))
                    (targ-heap-ref-obj (keyword-object-hash obj)))))

(define (targ-dump-string obj id)
  (targ-vector-like-object "DEF_SUB_STR" id 'str
                           (str->list obj)
                           targ-c-char
                           targ-max-word-size))

(define (targ-dump-nstring obj id)
  (targ-vector-like-object "DEF_SUB_NSTR" id 'nstr
                           (str->list obj)
                           targ-c-char
                           targ-max-word-size))

(define (targ-dump-bignum obj id)
  (targ-vector-like-object "DEF_SUB_BIG" id 'big
                           (targ-bignum-digits obj)
                           targ-c-hex-u32
                           (quotient targ-max-adigit-width
                                     targ-min-adigit-width)))

(define (targ-dump-bigfixnum obj id)
  (targ-vector-like-object "DEF_SUB_BIGFIX" id 'bigfix
                           (targ-bignum-digits obj)
                           targ-c-hex-u32
                           (quotient targ-max-adigit-width
                                     targ-min-adigit-width)))

(define (targ-dump-ratnum obj id)
  (targ-code* (list "DEF_SUB_RAT" id
                    (targ-heap-ref-obj (targ-numerator obj))
                    (targ-heap-ref-obj (targ-denominator obj)))))

(define (targ-dump-flonum obj id)
  (let ((hi-lo-bits (targ-f64->hi-lo-bits obj)))
    (targ-code* (list "DEF_SUB_FLO" id
                      (targ-c-hex-u32 (car hi-lo-bits))
                      (targ-c-hex-u32 (cdr hi-lo-bits))))))

(define (targ-dump-cpxnum obj id)
  (targ-code* (list "DEF_SUB_CPX" id
                    (targ-heap-ref-obj (targ-real-part obj))
                    (targ-heap-ref-obj (targ-imag-part obj)))))

(define (targ-dump-vector subtype obj id)
  (let ((def-name
          (case subtype
            ((s8vector)  "DEF_SUB_S8VEC")
            ((u8vector)  "DEF_SUB_U8VEC")
            ((s16vector) "DEF_SUB_S16VEC")
            ((u16vector) "DEF_SUB_U16VEC")
            ((s32vector) "DEF_SUB_S32VEC")
            ((u32vector) "DEF_SUB_U32VEC")
            ((s64vector) "DEF_SUB_S64VEC")
            ((u64vector) "DEF_SUB_U64VEC")
            ((f32vector) "DEF_SUB_F32VEC")
            ((f64vector) "DEF_SUB_F64VEC")
            ((structure) "DEF_SUB_STRUCTURE")
            ((box)       "DEF_SUB_BOX")
            (else        "DEF_SUB_VEC")))
        (chunk-name
          (case subtype
            ((s8vector)  's8vec)
            ((u8vector)  'u8vec)
            ((s16vector) 's16vec)
            ((u16vector) 'u16vec)
            ((s32vector) 's32vec)
            ((u32vector) 'u32vec)
            ((s64vector) 's64vec)
            ((u64vector) 'u64vec)
            ((f32vector) 'f32vec)
            ((f64vector) 'f64vec)
            (else        'vec)))
        (elems
          (case subtype
            ((s8vector)  (s8vect->list obj))
            ((u8vector)  (u8vect->list obj))
            ((s16vector) (s16vect->list obj))
            ((u16vector) (u16vect->list obj))
            ((s32vector) (s32vect->list obj))
            ((u32vector) (u32vect->list obj))
            ((s64vector) (s64vect->list obj))
            ((u64vector) (u64vect->list obj))
            ((f32vector) (f32vect->list obj))
            ((f64vector) (f64vect->list obj))
            ((structure) (structure->list obj))
            ((box)       (list (unbox-object obj)))
            (else        (vect->list obj))))
        (convert
          (case subtype
            ((s8vector)  (lambda (x)
                           (targ-c-hex x)))
            ((u8vector)  (lambda (x)
                           (targ-c-hex-u32 x)))
            ((s16vector) (lambda (x)
                           (targ-c-hex x)))
            ((u16vector) (lambda (x)
                           (targ-c-hex-u32 x)))
            ((s32vector) (lambda (x)
                           (targ-c-hex x)))
            ((u32vector) (lambda (x)
                           (targ-c-hex-u32 x)))
            ((s64vector) (lambda (x)
                           (let ((hi-lo-bits (targ-s64->hi-lo-bits x)))
                             (list 'append
                                   (targ-c-hex (car hi-lo-bits))
                                   ","
                                   (targ-c-hex-u32 (cdr hi-lo-bits))))))
            ((u64vector) (lambda (x)
                           (let ((hi-lo-bits (targ-u64->hi-lo-bits x)))
                             (list 'append
                                   (targ-c-hex-u32 (car hi-lo-bits))
                                   ","
                                   (targ-c-hex-u32 (cdr hi-lo-bits))))))
            ((f32vector) (lambda (x)
                           (targ-c-hex-u32 (targ-f32->bits x))))
            ((f64vector) (lambda (x)
                           (let ((hi-lo-bits (targ-f64->hi-lo-bits x)))
                             (list 'append
                                   (targ-c-hex-u32 (car hi-lo-bits))
                                   ","
                                   (targ-c-hex-u32 (cdr hi-lo-bits))))))
            (else        targ-heap-ref-obj)))
        (cycle
          (case subtype
            ((s8vector)  targ-max-word-size)
            ((u8vector)  targ-max-word-size)
            ((s16vector) (quotient targ-max-word-size 2))
            ((u16vector) (quotient targ-max-word-size 2))
            ((s32vector) (quotient targ-max-word-size 4))
            ((u32vector) (quotient targ-max-word-size 4))
            ((s64vector) (quotient targ-max-word-size 8))
            ((u64vector) (quotient targ-max-word-size 8))
            ((f32vector) (quotient targ-max-word-size 4))
            ((f64vector) (quotient targ-max-word-size 8))
            (else        1))))
    (targ-vector-like-object def-name id chunk-name elems convert cycle)))

(define (targ-dump-prc objs prc-shards c-objs c-decls ofd-count linker-name mir-eligible-tbl)
  (let* ((nb-shards (vector-length prc-shards))
         (sharded? (> nb-shards 1)))

    (if (pair? objs)
      (begin
        (targ-line)
        (for-each
         (lambda (obj)
           (let* ((proc (car obj))
                  (p (cdr obj))
                  (c-name (proc-obj-c-name proc)))
             (if c-name
                 (targ-macro-definition (cons 'c-lbl- c-name) (caddr p)))))
         objs)))

    (if (pair? c-objs)
      (begin
        (targ-line)
        (let loop ((i 0) (lst c-objs))
          (if (pair? lst)
            (let ((x (car lst)))
              (targ-macro-definition (car x) (cdr x))
              (loop (+ i 1) (cdr lst)))))))

    (if (pair? c-decls)
      (if (and sharded? (targ-c-decls-user-header-only? c-decls))
        (let ((hdr-decls (keep targ-c-decl-header-only? c-decls))
              (s0-decls  (keep (lambda (x) (not (targ-c-decl-header-only? x))) c-decls)))
          (if (pair? hdr-decls)
            (begin
              (targ-line)
              (for-each
                (lambda (x)
                  (targ-code x)
                  (targ-line))
                hdr-decls)))
          (if (pair? s0-decls)
            (begin
              (targ-begin-shard-guard 0)
              (targ-line)
              (for-each
                (lambda (x)
                  (targ-code x)
                  (targ-line))
                s0-decls)
              (targ-end-shard-guard))))
        (begin
          (if sharded? (targ-begin-shard-guard 0))
          (targ-line)
          (for-each
            (lambda (x)
              (targ-code x)
              (targ-line))
            c-decls)
          (if sharded? (targ-end-shard-guard)))))

    (targ-line)

    (if mir-eligible-tbl
        (let ((emitted-externs (make-table 'test: equal?)))
          (targ-display "#ifdef ")
          (targ-display-no-line-info c-id-prefix)
          (targ-display-no-line-info "GAMBIT_DIRECT_MIR")
          (targ-line)
          (for-each
           (lambda (obj)
             (let ((mhost (table-ref mir-eligible-tbl obj #f)))
               (if mhost
                   (let* ((proc (car obj))
                          (uname (targ-unique-name proc))
                          (lhost (targ-mir-local-host-c-id uname)))
                     (if (not (table-ref emitted-externs mhost #f))
                         (begin
                           (table-set! emitted-externs mhost #t)
                           (targ-display "extern void ")
                           (targ-display-no-line-info mhost)
                           (targ-display-no-line-info "(")
                           (targ-display-no-line-info c-id-prefix)
                           (targ-display-no-line-info "processor_state);")
                           (targ-line)))
                     (targ-display "#define ")
                     (targ-display-no-line-info lhost)
                     (targ-display-no-line-info " ")
                     (targ-display-no-line-info mhost)
                     (targ-line)))))
           objs)
          (targ-display "#endif /* ")
          (targ-display-no-line-info c-id-prefix)
          (targ-display-no-line-info "GAMBIT_DIRECT_MIR */")
          (targ-line)))

    ;; A local jump or Shard-0 label descriptor may target a host defined in
    ;; any shard of this module.
    (let decl-loop ((lst objs) (in-mir-skip? #f))
      (if (pair? lst)
          (let* ((obj (car lst))
                 (skip? (and mir-eligible-tbl
                             (table-ref mir-eligible-tbl obj #f)))
                 (proc (car obj))
                 (unique-name (targ-unique-name proc))
                 (host (targ-c-id-host unique-name))
                 (val-lbls (vector-ref (car (cdr obj)) 1)))
            (if (and skip? (not in-mir-skip?))
                (begin
                  (targ-display "#ifndef ")
                  (targ-display-no-line-info c-id-prefix)
                  (targ-display-no-line-info "GAMBIT_DIRECT_MIR")
                  (targ-line)))
            (if (and (not skip?) in-mir-skip?)
                (begin
                  (targ-display "#endif /* !")
                  (targ-display-no-line-info c-id-prefix)
                  (targ-display-no-line-info "GAMBIT_DIRECT_MIR */")
                  (targ-line)))
            (targ-code* (list "DECL_P_HOST" host))
            (if targ-c-entries?
                (begin
                  (if (targ-fixed-arity proc)
                      (targ-code* (list "DECL_C_FIXED" host)))
                  (let ((seg-plan (targ-proc-segments obj)))
                    (if seg-plan
                        (let ((has-cold? (vector-ref seg-plan 5))
                              (hot-val-vec (vector-ref seg-plan 6)))
                          (if has-cold?
                              (targ-code* (list "DECL_C_COLD" host)))
                          (for-each
                           (lambda (lbl)
                             (let ((n (targ-cell-val (targ-lbl-num lbl))))
                               (if (vector-ref hot-val-vec n)
                                   (targ-code*
                                    (list "DECL_P_HOST"
                                          (targ-make-glbl (targ-lbl-num lbl) unique-name))))))
                           (cdr val-lbls))
                          (for-each
                           (lambda (fn)
                             (targ-code* (list "DECL_C_SEG" fn)))
                           (vector-ref seg-plan 2)))))))
            (decl-loop (cdr lst) skip?))
          (if in-mir-skip?
              (begin
                (targ-display "#endif /* !")
                (targ-display-no-line-info c-id-prefix)
                (targ-display-no-line-info "GAMBIT_DIRECT_MIR */")
                (targ-line)))))

    (targ-begin-cod targ-module-rd-res targ-module-wr-res
                    targ-module-max-stk-cache-vars
                    "BEGIN_M_COD" #t
                    "BEGIN_M_HLBL" "DEF_M_HLBL_INTRO" "DEF_M_HLBL" "END_M_HLBL"
                    objs)

    (targ-line)

    (targ-code* '("BEGIN_M_SW"))

    (targ-line)

    (if sharded?
        (let loop-s ((s 0))
          (if (< s nb-shards)
              (begin
                (targ-begin-shard-guard s)
                (for-each targ-dump-cod (vector-ref prc-shards s))
                (targ-end-shard-guard)
                (loop-s (+ s 1)))))
        (let cod-loop ((lst objs) (in-mir-skip? #f))
          (if (pair? lst)
              (let* ((obj (car lst))
                     (skip? (and mir-eligible-tbl
                                 (table-ref mir-eligible-tbl obj #f))))
                (if (and skip? (not in-mir-skip?))
                    (begin
                      (targ-display "#ifndef ")
                      (targ-display-no-line-info c-id-prefix)
                      (targ-display-no-line-info "GAMBIT_DIRECT_MIR")
                      (targ-line)))
                (if (and (not skip?) in-mir-skip?)
                    (begin
                      (targ-display "#endif /* !")
                      (targ-display-no-line-info c-id-prefix)
                      (targ-display-no-line-info "GAMBIT_DIRECT_MIR */")
                      (targ-line)))
                (targ-dump-cod obj)
                (cod-loop (cdr lst) skip?))
              (if in-mir-skip?
                  (begin
                    (targ-display "#endif /* !")
                    (targ-display-no-line-info c-id-prefix)
                    (targ-display-no-line-info "GAMBIT_DIRECT_MIR */")
                    (targ-line))))))

    (targ-code* '("END_M_SW"))

    (targ-end-cod "END_M_COD")

    (if sharded? (targ-begin-shard-guard 0))

    (if targ-current-module-name
        (for-each
         (lambda (obj)
           (if (targ-proc-direct-fixed-export? obj)
               (let* ((proc (car obj))
                      (p (cdr obj))
                      (name (proc-obj-name proc))
                      (unique-name (targ-unique-name proc))
                      (host (targ-c-id-host unique-name)))
                 (targ-code* (list "DEF_GFIXED"
                                   (targ-c-id-gfixed targ-current-module-name name)
                                   host
                                   (caddr p))))))
         objs))

    (targ-line)

    (targ-code* '("BEGIN_LBL"))

  (let ((i 0))
    (for-each
     (lambda (obj)
       (let* ((proc (car obj))
              (c-name (proc-obj-c-name proc))
              (name (proc-obj-name proc))
              (unique-name (targ-unique-name proc))
              (host (targ-c-id-host unique-name))
              (p (cdr obj))
              (info (car p))
              (val-lbls (vector-ref info 1))
              (seg-plan (and targ-c-entries? (targ-proc-segments obj)))
              (split? (not (not seg-plan)))
              (hot-val-vec (and seg-plan (vector-ref seg-plan 6)))
              (proc-info (vector-ref info 4)))
         (if (= i 0)
           (targ-display " ")
           (targ-display ","))
         (set! i (+ i 1))
         (targ-code* (list "DEF_LBL_INTRO"
                           host
                           (targ-heap-ref-obj
                            (and (proc-obj-primitive? proc)
                                 (string->symbol name)))
                           (targ-heap-ref-obj proc-info)
                           (length val-lbls)
                           (if c-name c-name 0)))
         (for-each
          (lambda (lbl)
            (let* ((class (vector-ref lbl 2))
                   (info (vector-ref lbl 3))
                   (n (targ-cell-val (targ-lbl-num lbl)))
                   (lbl-host
                    (cond ((or (not split?) (eq? lbl (car val-lbls)))
                           host)
                          ((or (not hot-val-vec)
                               (vector-ref hot-val-vec n))
                           (targ-make-glbl (targ-lbl-num lbl) unique-name))
                          (else
                           (list "C_COLD" host)))))
              (targ-display ",")
              (targ-code*
               (case class
                 ((proc)
                  (let ((nb-params (vector-ref info 0))
                        (nb-closed (vector-ref info 1)))
                    (if (and (eq? lbl (car val-lbls))
                             (targ-fixed-arity proc))
                        (list "DEF_LBL_PROC_FIXED"
                              lbl-host
                              (list "C_FIXED" host)
                              nb-params
                              nb-closed)
                        (list "DEF_LBL_PROC"
                              lbl-host
                              nb-params
                              nb-closed))))
                 ((return)
                  (let ((kind (vector-ref info 0))
                        (fs (vector-ref info 1))
                        (link (vector-ref info 2))
                        (gc-map (vector-ref info 3)))
                    (list
                     "DEF_LBL_RET"
                     lbl-host
                     (list
                      (if (targ-out-of-line-frame? kind fs) "OFD" "IFD")
                      (case kind
                        ((internal) '("RETI"))
                        ((task)     '("RETT"))
                        (else       '("RETN")))
                      fs
                      link
                      (targ-c-hex gc-map)))))
                 (else
                  (compiler-internal-error
                   "targ-dump-prc, unknown label type"))))))
          val-lbls)))
     objs))

  (targ-code* '("END_LBL"))

  (targ-line)

  (if (> ofd-count 0)
    (begin
      (targ-code* '("BEGIN_OFD"))
      (let ((i 0))
        (for-each
         (lambda (obj)
           (let* ((p (cdr obj))
                  (info (car p)))
             (for-each
              (lambda (lbl)
                (let ((class (vector-ref lbl 2))
                      (info (vector-ref lbl 3)))
                  (if (eq? class 'return)
                    (let ((kind (vector-ref info 0))
                          (fs (vector-ref info 1))
                          (link (vector-ref info 2))
                          (gc-map (vector-ref info 3)))
                      (if (targ-out-of-line-frame? kind fs)
                        (begin
                          (if (= i 0)
                            (targ-display " ")
                            (targ-display ","))
                          (set! i (+ i 1))
                          (targ-code*
                           (list
                            "DEF_OFD"
                            (case kind
                              ((internal) '("RETI"))
                              ((task)     '("RETT"))
                              (else       '("RETN")))
                            fs
                            link))
                          (targ-vector-like-object-body
                           'gcmap
                           (targ-gc-map-chunks gc-map kind fs)
                           (lambda (x) (targ-c-hex-u32 x))
                           (quotient targ-max-word-size 4))))))))
              (vector-ref info 1))))
         objs))
      (targ-code* '("END_OFD"))
      (targ-line)))

    (if sharded? (targ-end-shard-guard))))

