;;;============================================================================
;;; File: "_t-native/driver.scm"
;;; Entry point wiring Gambit's targ-heap-dump into direct native .o emission.
;;;============================================================================

(define targ-native-obj-output #f)
(define targ-native-obj-emitted? #f)
(define targ-native-obj-keep-temp? #f)
(define targ-native-obj-dynamic? #f)

(define (targ-native-obj-output-set! v)    (set! targ-native-obj-output v))
(define (targ-native-obj-emitted?-set! v)  (set! targ-native-obj-emitted? v))
(define (targ-native-obj-keep-temp?-set! v)(set! targ-native-obj-keep-temp? v))
(define (targ-native-obj-dynamic?-set! v)  (set! targ-native-obj-dynamic? v))

(define (targ-native-obj-enabled?)
  (**native-obj-enabled?))

;; Write the minimal #ifdef ___LINKER_INFO ... #endif stub to `c-filename`
;; when keep-temp is requested (so gsc -link works seamlessly without running cc1).
(define (native-write-linker-info-stub!
          c-filename module-name module-descr
          sym-rsrc key-rsrc glo-rsrc dump-meta-info)
  (let ((supply-modules (vector-ref module-descr 0))
        (demand-modules (vector-ref module-descr 1)))
    (targ-start-dump
      c-filename
      module-name
      (map symbol->string (vector->list supply-modules))
      (map symbol->string (vector->list demand-modules))
      (list (cons module-name '()))
      sym-rsrc
      key-rsrc
      glo-rsrc
      dump-meta-info)
    (targ-end-dump)))

;; Attempt direct native .o emission for the current compilation module.
;; Returns #t if emitted cleanly (caller skips C generation and cc1), or #f
;; to fall back untouched to the C backend.
(define (targ-try-emit-native-obj!
          c-filename module-name linker-name module-descr
          sym-list key-list glo-list cns-list sub-list prc-list prm-list
          sym-rsrc key-rsrc glo-rsrc dump-meta-info
          c-decls c-inits c-objs)
  (if (not targ-native-obj-output)
      #f
      (let* ((abi      (**host-native-abi-layout))
             (dynamic? (not (not targ-native-obj-dynamic?)))
             (glos-ord (if dynamic?
                           (append (keep targ-glo-supplied? glo-list)
                                   (keep targ-glo-not-supplied? glo-list))
                           '()))
             (glocount (length glo-list))
             (supcount (length (keep targ-glo-supplied? glo-list)))
             (glo-idx-tbl (make-table 'test: equal?))
             (glos-meta   '()))
        (if dynamic?
            (begin
              (let loop ((xs glos-ord) (i 0))
                (if (pair? xs)
                    (let ((gname (symbol->string (caar xs))))
                      (table-set! glo-idx-tbl gname i)
                      (set! glos-meta (cons (list i gname) glos-meta))
                      (loop (cdr xs) (+ i 1)))))
              (set! glos-meta (reverse glos-meta))))
        (if (not (and (native-module-eligible? abi prc-list c-decls c-inits c-objs)
                      (or (not dynamic?)
                          (and (< (* glocount (nabi-ws abi)) #x1000000)
                               (let loop ((ps prm-list))
                                 (or (null? ps)
                                     (and (table-ref glo-idx-tbl (proc-obj-name (caar ps)) #f)
                                          (loop (cdr ps)))))))))
            #f
            (let* ((o           (make-nobj))
                   (sym-idx-tbl (make-table 'test: equal?))
                   (key-idx-tbl (make-table 'test: equal?))
                   (fixed-tbl   (make-table 'test: equal?))
                   (entry-tbl   (make-table 'test: equal?))
                   (subcount    (length sub-list))
                   (syms-meta   '())
                   (keys-meta   '()))

              ;; 1. Index symbols & keywords in exact sorted order
              (let loop ((xs sym-list) (i 0))
                (if (pair? xs)
                    (let ((sname (symbol->string (caar xs))))
                      (table-set! sym-idx-tbl sname i)
                      (set! syms-meta (cons (list i (native-sym-c-id sname) sname) syms-meta))
                      (loop (cdr xs) (+ i 1)))))
              (set! syms-meta (reverse syms-meta))

              (let loop ((xs key-list) (i 0))
                (if (pair? xs)
                    (let ((kname (keyword-object->string (caar xs))))
                      (table-set! key-idx-tbl kname i)
                      (set! keys-meta (cons (list i (native-key-c-id kname) kname) keys-meta))
                      (loop (cdr xs) (+ i 1)))))
              (set! keys-meta (reverse keys-meta))

              ;; 2. Pre-register every procedure's fixed-entry and checked-entry symbol
              ;;    so intra-module JUMPINTFIXED resolves directly in 1 instruction!
              (let loop ((xs prc-list) (i 0))
                (if (pair? xs)
                    (let* ((obj   (car xs))
                           (proc  (car obj))
                           (uname (targ-unique-name proc))
                           (hid   (native-mangle-c-id
                                    (string-append (targ-cell-val (car uname))
                                                   (cdr uname))))
                           (pfx   (string-append "___N_" (number->string i) "_")))
                      (if (targ-fixed-arity proc)
                          (table-set! fixed-tbl hid (string-append pfx "fixed")))
                      (table-set! entry-tbl hid (string-append pfx "L0"))
                      (loop (cdr xs) (+ i 1)))))

              ;; 3. Emit native machine code for every procedure in prc-list
              (let* ((arch (nabi-arch abi))
                     (emit-proc!
                       (case arch
                         ((arm64)  nlow-emit-proc!)
                         ((x86-64) x64-emit-proc!)
                         (else (error "targ-try-emit-native-obj!: unsupported arch" arch))))
                     (ctx (vector o abi sym-idx-tbl key-idx-tbl fixed-tbl entry-tbl
                                  0 #f '() 0 "" #f #f #f #f #f #f 0 0 '() 0
                                  dynamic? glo-idx-tbl))
                     (proc-lbl-info
                       (let loop ((xs prc-list) (i 0) (acc '()))
                         (if (null? xs)
                             (reverse acc)
                             (loop (cdr xs) (+ i 1)
                                   (cons (emit-proc! ctx (car xs) i module-name)
                                         acc)))))
                     ;; 4. Build ___lbltbl records matching Gambit's exact layout
                     (lbls-meta
                       (let loop ((ps prc-list) (ls proc-lbl-info) (acc '()))
                         (if (null? ps)
                             (reverse acc)
                             (let* ((obj      (car ps))
                                    (proc     (car obj))
                                    (info     (car (cdr obj)))
                                    (val-lbls (vector-ref info 1))
                                    (dbg-info (vector-ref info 4))
                                    (vlbl-tbl (caar ls))
                                    (fixed-s  (cdar ls))
                                    (name-w   (native-ref-obj
                                                abi
                                                (and (proc-obj-primitive? proc)
                                                     (string->symbol (proc-obj-name proc)))
                                                sym-idx-tbl key-idx-tbl subcount))
                                    (info-w   (native-ref-obj
                                                abi dbg-info sym-idx-tbl key-idx-tbl subcount))
                                    (acc1     (cons (list 'intro name-w info-w (length val-lbls))
                                                    acc)))
                               (let vloop ((vs val-lbls) (first? #t) (a acc1))
                                 (if (null? vs)
                                     (loop (cdr ps) (cdr ls) a)
                                     (let* ((vl    (car vs))
                                            (cls   (vector-ref vl 2))
                                            (vinf  (vector-ref vl 3))
                                            (n     (targ-cell-val (targ-lbl-num vl)))
                                            (esym  (table-ref vlbl-tbl n)))
                                       (vloop (cdr vs)
                                              #f
                                              (cons
                                                (case cls
                                                  ((proc)
                                                   (let ((nbp (vector-ref vinf 0))
                                                         (nbc (vector-ref vinf 1)))
                                                     (list 'proc
                                                           (if (and first? fixed-s) fixed-s esym)
                                                           esym nbp nbc)))
                                                  ((return)
                                                   (let* ((kind   (vector-ref vinf 0))
                                                          (fs     (vector-ref vinf 1))
                                                          (link   (vector-ref vinf 2))
                                                          (gcmap  (vector-ref vinf 3))
                                                          (kint   (nabi-ret-kind abi kind))
                                                          (ifd-w  (if (targ-out-of-line-frame? kind fs)
                                                                      (nabi-make-ifd abi kint 0 0 0)
                                                                      (nabi-make-ifd abi kint fs link gcmap))))
                                                     (list 'ret esym ifd-w))))
                                                a)))))))))
                     ;; 5. Encode subtyped literals, pair literals, and OFD table
                     (sub-entries
                       (let loop ((xs sub-list) (i 0) (acc '()))
                         (if (null? xs)
                             (reverse acc)
                             (let ((sname (string-append "___X" (number->string i)))
                                   (words (native-encode-sub-words
                                            abi (caar xs) sym-idx-tbl key-idx-tbl subcount)))
                               (loop (cdr xs) (+ i 1) (cons (list sname words) acc))))))
                     (cns-words (native-encode-cns-words abi cns-list sym-idx-tbl key-idx-tbl subcount))
                     (ofd-words (native-encode-ofd-words abi prc-list))
                     ;; 6. Build ___setup_mod (mod-prms) and ___init_mod (mod-glos)
                     (mod-prms
                       (map (lambda (obj)
                              (let* ((proc (car obj))
                                     (lbl0 (targ-cell-val (cadddr obj))))
                                (list (if dynamic?
                                          (table-ref glo-idx-tbl (proc-obj-name proc))
                                          (native-glo-c-id (proc-obj-name proc)))
                                      lbl0)))
                            prm-list))
                     (moddescr-w (native-ref-obj abi module-descr sym-idx-tbl key-idx-tbl subcount))
                     (mod-spec (vector module-name
                                       (native-lnk-c-id linker-name)
                                       syms-meta keys-meta lbls-meta
                                       sub-entries cns-words ofd-words
                                       mod-prms mod-prms
                                       moddescr-w glocount supcount
                                       dynamic? glos-meta)))
                (nmeta-emit-static-module! o abi mod-spec)
                ;; Write the linker-info .c stub BEFORE the native .o so
                ;; mtime(.o) >= mtime(.c) and downstream freshness checks
                ;; (e.g. Gerbil's (not (file-newer? c o))) reuse the native .o.
                (if targ-native-obj-keep-temp?
                    (native-write-linker-info-stub!
                      c-filename module-name module-descr
                      sym-rsrc key-rsrc glo-rsrc dump-meta-info))
                (let ((arch (nabi-arch abi))
                      (fmt  (nabi-obj-fmt abi)))
                  (case arch
                    ((arm64)  (a64-resolve-fixups! (nobj-text o)))
                    ((x86-64) (x64-resolve-fixups! (nobj-text o)))
                    (else (error "targ-try-emit-native-obj!: unsupported arch" arch)))
                  (case fmt
                    ((macho64) (nobj-write-macho64! o targ-native-obj-output (nabi-macos-minos abi) arch))
                    ((elf64)   (nobj-write-elf64! o targ-native-obj-output arch))
                    (else (error "targ-try-emit-native-obj!: unsupported obj format" fmt))))
                (set! targ-native-obj-emitted? #t)
                #t))))))

;; Restore default (fixnum) declaration for subsequent _t-c-1 files.
(##declare (fixnum))
