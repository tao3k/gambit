;;;----------------------------------------------------------------------------
;;
;; Back end for C language (part 1)
;; -----------------------

;; Back end parameters:

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; ***** REGISTERS AVAILABLE

;; The registers available in the virtual machine default to
;; targ-default-nb-gvm-regs and targ-default-nb-arg-regs but can be
;; changed with the gsc options -nb-gvm-regs and -nb-arg-regs.  They
;; must be compatible with the corresponding macros in the file
;; "include/gambit.h.in" (i.e. nb-gvm-regs <= ___NB_GVM_REGS and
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
                      '((cfg-host-limit fixnum))
                      0)))

    (define (begin! sem-changing-opts
                    sem-preserving-opts
                    info-port)

      (set! targ-info-port info-port)
      (set! targ-active-cfg-host-limit
            (get-option sem-preserving-opts 'cfg-host-limit #f))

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
      (targ-heap-end!)
      #f)

    (target-begin!-set! targ begin!)
    (target-end!-set! targ end!)

    (target-max-small-allocation-set! targ targ-max-small-allocation)

    targ))

(define targ-target (targ-make-target))

(target-add targ-target)

(define targ-info-port #f)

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
              key rest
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
  (let ((c-decls-queue (list->queue (c-intf-decls c-intf)))
        (c-procs (c-intf-procs c-intf))
        (c-inits (c-intf-inits c-intf))
        (c-objs (c-intf-objs c-intf)))

    (c-intf-decls-set! c-intf '()) ; clear c-intf structure so front-end
    (c-intf-procs-set! c-intf '()) ; will not generate C-interface file.
    (c-intf-inits-set! c-intf '())
    (c-intf-objs-set! c-intf '())

    (set! targ-track-scheme-option? compiler-option-track-scheme)

    (targ-heap-begin!)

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
     linker-name
     c-procs)

    (targ-heap-end!)

    (set! targ-track-scheme-option? #f)

    (lambda () output)))

(define targ-track-scheme-option? #f)

(define targ-tree-shake? #f)
(set! targ-tree-shake? #f) ;; no tree shaking

