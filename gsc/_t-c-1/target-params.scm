;; nb-arg-regs = ___NB_ARG_REGS).
;;
;; nb-gvm-regs = total number of registers available
;;               3 <= nb-gvm-regs <= 25
;; nb-arg-regs = maximum number of arguments passed in registers
;;               1 <= nb-arg-regs <= min( 12, nb-gvm-regs-2 )
;; compactness = compactness of the generated code (0..9)

(define targ-default-nb-gvm-regs 5) ;; default value of nb-gvm-regs
(define targ-default-nb-arg-regs 3) ;; default value of nb-arg-regs
(define targ-default-compactness 5) ;; default value of compactness

(define (targ-nb-gvm-regs) (target-nb-regs targ-target))
(define (targ-nb-arg-regs) (target-nb-arg-regs targ-target))
(define (targ-compactness) (target-compactness targ-target))

(define (targ-set-nb-regs targ sem-changing-opts)
  (let ((nb-gvm-regs
         (get-option sem-changing-opts
                     'nb-gvm-regs
                     targ-default-nb-gvm-regs))
        (nb-arg-regs
         (get-option sem-changing-opts
                     'nb-arg-regs
                     targ-default-nb-arg-regs))
        (compactness
         (get-option sem-changing-opts
                     'compactness
                     targ-default-compactness)))

    (if (not (and (<= 3 nb-gvm-regs)
                  (<= nb-gvm-regs 25)))
        (compiler-error "-nb-gvm-regs option must be between 3 and 25"))

    (if (not (and (<= 1 nb-arg-regs)
                  (<= nb-arg-regs (min 12 (- nb-gvm-regs 2)))))
        (compiler-error
         (string-append "-nb-arg-regs option must be between 1 and "
                        (number->string (min 12 (- nb-gvm-regs 2))))))

    (target-nb-regs-set! targ nb-gvm-regs)
    (target-nb-arg-regs-set! targ nb-arg-regs)
    (target-compactness-set! targ compactness)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; ***** IMPLEMENTATION LIMITS

;; These limits are due to the implementation of the stack and heap.

(define targ-max-nb-parms        1024) ; max. number of formal parameters
(define targ-max-nb-args         4096) ; max. number of actual parameters
(define targ-max-nb-frame-slots  4096) ; max. number of slots in frames

;************** use these constants!

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; ***** SUPPORTED WORD SIZES (in bytes per word)

;; It is assumed that the target machine's word size (in bytes)
;; is a power of 2.  The minimal supported word size must be known to
;; decide if an integer should be represented with a fixnum or bignum.  The
;; largest supported word size is needed in order to generate portable macros
;; to pack strings and bignums into words.

(define targ-min-word-size 4) ; At least 4 bytes per word
(define targ-max-word-size 8) ; Up to 8 bytes per word

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; ***** DATA REPRESENTATION

;; Note: The data representation is mostly machine independent.  This means
;; that it is possible to change the format of objects by redefining the
;; appropriate macros in "gambit.h".  However, the back end must know
;; a few things about the representation in order for the output to be
;; portable to different word sizes and to perform a few optimizations.
;; In the following definitions, space is expressed in number of words.

(define targ-msection-biggest  255) ;; Max size in words of msection objects
(define targ-msection-fudge   4096) ;; Space in words reserved for allocations
                                    ;; before heap overflow check

;; Number of tag bits per pointer:

(define targ-min-tag-bits 2)
(define targ-max-tag-bits 3)
(define targ-min-alignment (expt 2 targ-min-tag-bits))

;; Upper bound on space needed by various objects:

(define (targ-round-up-to-multiple-of n i)
  (* (quotient (+ i (- n 1)) n) n))

(define (targ-max-words i) ;; minimum k such that targ-min-word-size*k >= i
                           ;; and targ-min-word-size*k mod targ-min-alignment = 0
  (quotient (targ-round-up-to-multiple-of
              targ-min-word-size
              (targ-round-up-to-multiple-of targ-min-alignment i))
            targ-min-word-size))

;; Space occupied by various types of objects.

(define targ-header-words 2) ;; account for possible handle

(define (targ-obj-words words)
  (targ-max-words (* targ-min-word-size (+ targ-header-words words))))

(define targ-pair-space          (targ-obj-words 2))
(define targ-box-space           (targ-obj-words 1))
(define targ-will-space          (targ-obj-words 3))
(define targ-delay-promise-space (targ-obj-words 4))
(define targ-continuation-space  (targ-obj-words 2))
(define targ-ratnum-space        (targ-obj-words 2))
(define targ-cpxnum-space        (targ-obj-words 2))
(define targ-symbol-space        (targ-obj-words 4))
(define targ-keyword-space       (targ-obj-words 3))

(define (targ-vector-of-byte-elements-space n) ;; no alignment constraints
  (quotient
   (targ-round-up-to-multiple-of
    targ-min-word-size
    (+ n (* targ-header-words targ-min-word-size)))
   targ-min-word-size))

(define (targ-vector-of-64-bit-elements-space n) ;; has alignment constraints
  (quotient
   (targ-round-up-to-multiple-of
    8
    (+ (* 8 n) targ-min-word-size (* targ-header-words targ-min-word-size)))
   targ-min-word-size))

(define targ-flonum-space
  (targ-vector-of-64-bit-elements-space 1))

(define (targ-closure-space n)
  (targ-obj-words (+ n 1)))

(define (targ-string-space n)
  (targ-s8vector-space (* n 4))) ;; 4 bytes max per character

(define (targ-s8vector-space n)
  (targ-vector-of-byte-elements-space n))

(define (targ-vector-space n)
  (targ-obj-words n))

(define (targ-max-small-allocation vect-kind)
  (let ((min-msection-max-size-bytes
         (* (- targ-msection-biggest targ-header-words)
            targ-min-word-size)))
    (quotient
     min-msection-max-size-bytes
     (case vect-kind
       ((string)
        4) ;; 4 bytes max per character
       ((s8vector u8vector)
        1)
       ((s16vector u16vector)
        2)
       ((s32vector u32vector f32vector)
        4)
       ((s64vector u64vector f64vector)
        8)
       (else ;; vector
        targ-min-word-size)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; The frame constraints are defined by the parameters
;; targ-frame-reserve and targ-frame-alignment.  The definitions must
;; agree with the corresponding macros in the file "include/gambit.h.in"
;; (i.e. ___FRAME_RESERVE and ___FRAME_ALIGNMENT).

(define targ-frame-reserve #f)
(set! targ-frame-reserve 3) ;; when the stack frame is transformed to a
                            ;; heap frame, 3 extra slots are needed to
                            ;; store the subtype object header, the link
                            ;; to the next frame and the return address.

(define targ-frame-alignment #f)
(set! targ-frame-alignment 4) ;; align frame to multiple of 4 slots

;;;----------------------------------------------------------------------------
;;
;; Initialization/finalization of back-end

(define (targ-make-target)
  (let ((targ
         (make-target 15
                      'C
                      '((".c"    . C)
                        (".C"    . C++)
                        (".cc"   . C++)
                        (".cp"   . C++)
                        (".cpp"  . C++)
                        (".CPP"  . C++)
                        (".cxx"  . C++)
                        (".c++"  . C++)
                        (".m"    . Objective-C)
                        (".M"    . Objective-C++)
                        (".mm"   . Objective-C++))
                      '()
                      '((c-entries) (no-c-entries) (c-entry-limit fixnum)
                        (host-shards) (no-host-shards) (host-shard-weight fixnum))
                      0)))

    (define (begin! sem-changing-opts
                    sem-preserving-opts
                    info-port)

      (set! targ-info-port info-port)
      (let ((limit (**default-c-entry-limit)))
        (set! targ-c-entries?
              (and (not (assq 'no-c-entries sem-preserving-opts))
                   (or limit (assq 'c-entries sem-preserving-opts))))
        (set! targ-c-entry-limit
              (get-option sem-preserving-opts 'c-entry-limit (or limit 0))))
      (if (< targ-c-entry-limit 0)
          (compiler-error "-c-entry-limit must be nonnegative"))

      (let ((weight (**default-host-shard-weight)))
        (set! targ-host-shards?
              (and (not (assq 'no-host-shards sem-preserving-opts))
                   (or weight
                       (assq 'host-shards sem-preserving-opts)
                       (assq 'host-shard-weight sem-preserving-opts))))
        (set! targ-host-shard-weight
              (get-option sem-preserving-opts
                          'host-shard-weight
                          (or weight targ-default-host-shard-weight))))
      (if (<= targ-host-shard-weight 0)
          (compiler-error "-host-shard-weight must be positive"))

      (target-dump-set!              targ targ-dump)
      (target-link-info-set!         targ targ-link-info)
      (target-link-set!              targ targ-link)
      (target-prim-info-set!         targ targ-prim-info)
      (target-frame-constraints-set! targ (make-frame-constraints
                                           targ-frame-reserve
                                           targ-frame-alignment))
      (target-proc-result-set!       targ (make-reg 1))
      (target-switch-testable?-set!  targ targ-switch-testable?)
      (target-eq-testable?-set!      targ targ-eq-testable?)
      (target-object-type-set!       targ targ-object-type)

      (targ-set-nb-regs targ sem-changing-opts)

      #f)

    (define (end!)
      #f)

    (target-begin!-set! targ begin!)
    (target-end!-set! targ end!)

    (target-max-small-allocation-set! targ targ-max-small-allocation)

    targ))

(define targ-target (targ-make-target))

(target-add targ-target)

(define targ-info-port #f)
(define targ-c-entries? #f)
(define targ-c-entry-limit 0)

;; Emitted GVM C statement budget per host shard (24,576 statements amortizes
;; PCH compiler startup and module-header parsing at >= 40:1 under -O1/-O2 so
;; only genuine multi-second stragglers partition while saturated parallel
;; builds incur minimal extra process overhead), plus exact 16-directive host
;; prologue/epilogue cost (6 resource sets, PH_PROC/PH_LBL0, BEGIN/END).
(define targ-default-host-shard-weight 24576)
(define targ-host-prologue-weight 16)
(define targ-host-shards? #f)
(define targ-host-shard-weight targ-default-host-shard-weight)

;; Zero-clone segment lowering is strictly O(E) with zero body duplication,
;; so the default limit is 0 (unbounded).  When an explicit positive
;; -c-entry-limit is requested, count only hot non-internal entry labels
;; (excluding internal poll/heap-check recovery labels routed via ___C_COLD).
(define (targ-count-hot-entry-labels labels)
  (let loop ((lst labels) (n 0))
    (if (pair? lst)
        (let* ((lbl (car lst))
               (lclass (vector-ref lbl 2))
               (linfo (vector-ref lbl 3)))
          (loop (cdr lst)
                (if (and (eq? lclass 'return)
                         (vector? linfo)
                         (eq? (vector-ref linfo 0) 'internal))
                    n
                    (+ n 1))))
        n)))

(define (targ-split-entries? labels)
  (and targ-c-entries?
       (or (zero? targ-c-entry-limit)
           (<= (targ-count-hot-entry-labels labels)
               targ-c-entry-limit))))

;;;----------------------------------------------------------------------------

;; ***** PROCEDURE CALLING CONVENTION

(define (targ-label-info nb-params closed?)
  ((target-label-info targ-target) nb-params closed?))

(define (targ-jump-info nb-args)
  ((target-jump-info targ-target) nb-args))

;;;----------------------------------------------------------------------------

;; ***** PRIMITIVE PROCEDURE DATABASE

(define targ-prim-proc-table
  (let ((t (make-prim-proc-table)))
    (for-each
     (lambda (x) (prim-proc-add! t x))
     '(("##c-code"  0            #t 0        0 (#f)   extended)))
    t))

(define (targ-prim-info name)
  (prim-proc-info targ-prim-proc-table name))

(define (targ-get-prim-info name)
  (let ((proc (targ-prim-info (string->canonical-symbol name))))
    (if proc
        proc
        (compiler-internal-error
         "targ-get-prim-info, unknown primitive:" name))))

;;;----------------------------------------------------------------------------

;; ***** OBJECT PROPERTIES

(define (targ-switch-testable? obj)
  (targ-eq-testable? obj))

(define (targ-eq-testable? obj)
  (or (symbol-object? obj)
      (keyword-object? obj)
      (memq (targ-obj-type obj)
            '(boolean null absent unused deleted void eof optional
              key rest missing
              fixnum char))))

(define (targ-object-type obj)
  (let ((t (targ-obj-type obj)))
    (if (eq? t 'subtyped)
        (targ-obj-subtype obj)
        t)))

;;;----------------------------------------------------------------------------
;;
;; Dumping of a compilation module

(define (targ-dump procs output c-intf module-descr linker-name)
  (let* ((c-decls-queue (list->queue (c-intf-decls c-intf)))
         (c-procs (c-intf-procs c-intf))
         (c-inits (c-intf-inits c-intf))
         (c-objs (c-intf-objs c-intf))
         (supply-modules (vector-ref module-descr 0))
         (mod-name (symbol->string
                    (vector-ref supply-modules
                                (- (vector-length supply-modules) 1)))))

    (c-intf-decls-set! c-intf '()) ; clear c-intf structure so front-end
    (c-intf-procs-set! c-intf '()) ; will not generate C-interface file.
    (c-intf-inits-set! c-intf '())
    (c-intf-objs-set! c-intf '())

    (set! targ-track-scheme-option? compiler-option-track-scheme)

    (targ-heap-begin!)
    (set! targ-current-module-name mod-name)

    (let ((proc (car procs)))
      (targ-use-prc proc #f)
      (targ-use-prc proc #t))

    (if (not targ-tree-shake?)
        (for-each (lambda (proc) (targ-use-prc proc #t)) (cdr procs)))

    ; scan and convert each procedure

    (if targ-info-port
      (begin
        (display "Dumping:" targ-info-port)
        (newline targ-info-port)))

    (let loop ()
      (if (not (queue-empty? targ-prc-objs-to-scan))
        (begin
          (targ-scan-procedure
           (queue-get! targ-prc-objs-to-scan)
           c-decls-queue)
          (loop))))

    (if targ-info-port
      (newline targ-info-port))

    (targ-use-obj module-descr)

    (targ-heap-dump
     output
     (queue->list c-decls-queue)
     c-inits
     (map (lambda (x) (cons (car x) (targ-use-obj (cdr x)))) c-objs)
     module-descr
     linker-name)

    (targ-heap-end!)

    (set! targ-track-scheme-option? #f)

    (lambda () output)))

(define targ-track-scheme-option? #f)

(define targ-tree-shake? #f)
(set! targ-tree-shake? #f) ;; no tree shaking

;;;----------------------------------------------------------------------------
;;
;; Object management

;; These routines are used to keep track of all the Scheme objects and
;; global variables that the compilation module uses.  These objects and
;; variables will have to be created before the module is run (either
;; at compile time, link time or run time).

(define targ-glo-vars #f)  ; table of global variables used
(define targ-lbl-alloc #f) ; label table allocation pointer
(define targ-cns-objs #f)  ; ordered table of pair objects
(define targ-sym-objs #f)  ; table of interned symbol objects
(define targ-key-objs #f)  ; table of interned keyword objects
(define targ-num-objs #f)  ; table of numbers that may be subtyped objects
(define targ-sub-objs #f)  ; ordered table of subtyped objects (vector, ...)
(define targ-prc-objs #f)  ; queue of procedure objects
(define targ-prc-objs-seen #f)    ; table of procedure objects seen
(define targ-prc-objs-to-scan #f) ; queue of procedure objects remaining to scan

(define targ-module-rd-res #f) ; set of resources read from
(define targ-module-wr-res #f) ; set of resources written to
(define targ-module-max-stk-cache-vars 0) ; max concurrent clean-copy stack scalars

(define targ-fp-cache #f) ; floating point number cache
(define targ-fr-cell #f)  ; cell of floating point region start

(define targ-sharing-table #f) ; table for compacting meta-information

(define targ-unique-name-table #f) ; table for generating unique procedure object names
(define targ-current-module-name #f)
(define targ-demanded-gfixed #f)
(define targ-demanded-gfixed-list #f)
(define targ-cached-rt-direct-fixed-key #f)
(define targ-cached-rt-direct-fixed-tbl #f)

(define (targ-heap-begin!)
  (set! targ-glo-vars         (make-table 'test: eq?))
  (set! targ-lbl-alloc        0)
  (set! targ-cns-objs         (make-ordered-table eq?))
  (set! targ-sym-objs         (make-table 'test: eq?))
  (set! targ-key-objs         (make-table 'test: eq?))
  (set! targ-num-objs         (make-table 'test: eqv?))
  (set! targ-sub-objs         (make-ordered-table eq?))
  (set! targ-prc-objs         (queue-empty))
  (set! targ-prc-objs-seen    (make-table 'test: eq?))
  (set! targ-prc-objs-to-scan (queue-empty))
  (set! targ-module-rd-res    (make-stretchable-vector #f))
  (set! targ-module-wr-res    (make-stretchable-vector #f))
  (set! targ-module-max-stk-cache-vars 0)
  (set! targ-fp-cache #f)
  (set! targ-fr-cell #f)
  (set! targ-sharing-table    (make-table))
  (set! targ-unique-name-table (make-table))
  (set! targ-current-module-name #f)
  (set! targ-demanded-gfixed  (make-table 'test: equal?))
  (set! targ-demanded-gfixed-list '())
  #f)

(define (targ-heap-end!)
  (set! targ-glo-vars #f)
  (set! targ-lbl-alloc #f)
  (set! targ-cns-objs #f)
  (set! targ-sym-objs #f)
  (set! targ-key-objs #f)
  (set! targ-num-objs #f)
  (set! targ-sub-objs #f)
  (set! targ-prc-objs #f)
  (set! targ-prc-objs-seen #f)
  (set! targ-prc-objs-to-scan #f)
  (set! targ-module-rd-res #f)
  (set! targ-module-wr-res #f)
  (set! targ-module-max-stk-cache-vars 0)
  (set! targ-fp-cache #f)
  (set! targ-fr-cell #f)
  (set! targ-sharing-table #f)
  (set! targ-unique-name-table #f)
  (set! targ-current-module-name #f)
  (set! targ-demanded-gfixed #f)
  (set! targ-demanded-gfixed-list #f)
  #f)

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-use-glo glo supply?)
  (if (symbol-object-interned? glo)
      (let ((x (table-ref targ-glo-vars glo #f)))
        (if x
            (begin
              (if supply?
                  (targ-rsrc-suppliers-set! (cdr x) '(""))
                  (targ-rsrc-demanders-set! (cdr x) '("")))
              (car x))
            (let* ((y (targ-make-cell #f))
                   (name (symbol->string glo))
                   (r (if supply?
                          (targ-make-rsrc name '() '(""))
                          (targ-make-rsrc name '("") '()))))
              (table-set! targ-glo-vars glo (cons y r))
              y)))
      (compiler-error
       "invalid uninterned global variable" glo)))

(define (targ-glo-rsrc g)
  (cddr g))

(define (targ-glo-not-supplied? g)
  (targ-rsrc-not-supplied? (targ-glo-rsrc g)))

(define (targ-glo-supplied? g)
  (targ-rsrc-supplied? (targ-glo-rsrc g)))

(define (targ-make-rsrc name demanders suppliers)
  (vector name demanders suppliers))

(define (targ-rsrc-name r)
  (vector-ref r 0))

(define (targ-rsrc-demanders r)
  (vector-ref r 1))

(define (targ-rsrc-demanders-set! r demanders)
  (vector-set! r 1 demanders))

(define (targ-rsrc-suppliers r)
  (vector-ref r 2))

(define (targ-rsrc-suppliers-set! r suppliers)
  (vector-set! r 2 suppliers))

(define (targ-rsrc-not-demanded? r)
  (null? (targ-rsrc-demanders r)))

(define (targ-rsrc-demanded? r)
  (not (null? (targ-rsrc-demanders r))))

(define (targ-rsrc-not-supplied? r)
  (null? (targ-rsrc-suppliers r)))

(define (targ-rsrc-supplied? r)
  (not (null? (targ-rsrc-suppliers r))))

(define (targ-rsrc-supplied-and-demanded? r)
  (and (targ-rsrc-demanded? r)
       (targ-rsrc-supplied? r)))

(define (targ-rsrc-supplied-and-not-demanded? r)
  (and (targ-rsrc-not-demanded? r)
       (targ-rsrc-supplied? r)))

(define (targ-union-list-of-rsrc list-of-rsrc)
  (let loop ((lst list-of-rsrc) (table '()))
    (if (null? lst)
      table
      (loop (cdr lst)
            (targ-union-rsrc (car lst) table)))))

(define (targ-union-rsrc lst1 lst2)
  (if (null? lst1)
    lst2
    (let* ((r1 (car lst1))
           (r1-name (targ-rsrc-name r1)))
      (if (null? lst2)
        (cons r1 (targ-union-rsrc (cdr lst1) lst2))
        (let* ((r2 (car lst2))
               (r2-name (targ-rsrc-name r2)))
          (cond ((string<? r1-name r2-name)
                 (cons r1 (targ-union-rsrc (cdr lst1) lst2)))
                ((string>? r1-name r2-name)
                 (cons r2 (targ-union-rsrc lst1 (cdr lst2))))
                (else
                 (cons (targ-make-rsrc
                         r1-name
                         (append (targ-rsrc-demanders r1)
                                 (targ-rsrc-demanders r2))
                         (append (targ-rsrc-suppliers r1)
                                 (targ-rsrc-suppliers r2)))
                       (targ-union-rsrc (cdr lst1) (cdr lst2))))))))))

(define (targ-difference-rsrc lst1 lst2)
  (if (null? lst1)
    '()
    (if (null? lst2)
      lst1
      (let* ((r1 (car lst1))
             (r1-name (targ-rsrc-name r1))
             (r2 (car lst2))
             (r2-name (targ-rsrc-name r2)))
        (cond ((string<? r1-name r2-name)
               (cons r1 (targ-difference-rsrc (cdr lst1) lst2)))
              ((string>? r1-name r2-name)
               (targ-difference-rsrc lst1 (cdr lst2)))
              (else
               (targ-difference-rsrc (cdr lst1) (cdr lst2))))))))

(define (targ-validate-rsrc lst)
  (for-each
    (lambda (r)
      (let ((name (targ-rsrc-name r))
            (demanders (targ-rsrc-demanders r))
            (suppliers (targ-rsrc-suppliers r)))

        (if (and all-warnings (> (length suppliers) 1))
          (begin
            (display "*** WARNING -- \"")
            (display name)
            (display "\" is defined more than once,")
            (newline)
            (display "***            defined in: ")
            (write suppliers)
            (newline)))

        (cond ((and (null? suppliers) (not (null? demanders)))
               (display "*** WARNING -- \"")
               (display name)
               (display "\" is not defined,")
               (newline)
               (display "***            referenced in: ")
               (write demanders)
               (newline))
              ((and all-warnings (null? demanders) (not (null? suppliers)))
               (display "*** WARNING -- \"")
               (display name)
               (display "\" is defined but not referenced,")
               (newline)
               (display "***            defined in: ")
               (write suppliers)
               (newline)))))
    lst))

(define (targ-validate-modules supply-modules demand-modules)
  (for-each
   (lambda (mod)
     (if (not (member mod supply-modules))
         (begin
           (display "*** WARNING -- dynamic loading of module ")
           (write mod)
           (newline))))
   demand-modules))

(define all-warnings #t)
(set! all-warnings #f)

(define (targ-use-sym sym)
  (targ-use-sym-key sym targ-sym-objs))

(define (targ-use-key key)
  (targ-use-sym-key key targ-key-objs))

(define (targ-use-sym-key obj obj-table)
  (let ((x (table-ref obj-table obj #f)))
    (or x
        (let ((y (targ-make-cell #f)))
          (table-set! obj-table obj y)
          y))))

(define (targ-sym-rsrc s)
  (targ-make-rsrc (symbol->string (car s)) '() '()))

(define (targ-key-rsrc k)
  (targ-make-rsrc (keyword-object->string (car k)) '() '()))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

