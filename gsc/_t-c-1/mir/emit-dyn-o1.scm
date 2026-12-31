;;;============================================================================
;;; File: "mir/emit-dyn-o1.scm"
;;; Direct-MIR self-contained dynamic .o1 module emitter ("#!GMIR1\n").
;;;
;;; Emits a complete, zero-C-compiler dynamic module containing all static
;;; tables (globals/symbols/keywords/pairs/subtyped constants/OFDs/labels),
;;; MIR host clusters, setup_mod/init_mod, and ___gmir_module_header for
;;; in-process libmir JIT loading in lib/_os_dyn/.
;;;============================================================================

(define mir-two32 4294967296)

;; Split an exact integer (signed 64-bit two's complement) into (hi32 . lo32).
(define (mir-int64->hi-lo n)
  (declare (generic))
  (let* ((lo (modulo n mir-two32))
         (q (quotient (- n lo) mir-two32))
         (hi (modulo q mir-two32)))
    (cons hi lo)))

;; Return #t if sub-list entry can be emitted into a self-contained MIR .o1.
(define (targ-sub-mir-dyn-eligible? entry layout)
  (or (targ-sub-mir-data-eligible? entry layout)
      (and (= (mir-abi-ws layout) 8)
           (= (mir-abi-padding-size layout) 0)
           (= (mir-abi-subtyped-body layout) 1)
           (case (targ-obj-subtype (car entry))
             ((vector structure box ratnum cpxnum symbol keyword) #t)
             (else #f)))))

;; Exhaustive module-level gate for self-contained Direct-MIR dynamic .o1.
;; Any module touching C FFI, inline C, custom compiler/linker flags, or an
;; ineligible procedure falls back cleanly to standard C compilation.
(define (targ-module-mir-dyn-eligible?
         layout meta-info prc-list mir-eligible sub-list c-decls c-inits c-objs)
  (and layout
       (= (mir-abi-ws layout) 8)
       (= (mir-abi-padding-size layout) 0)
       (= (mir-abi-label-size layout) 4)
       (= (mir-abi-subtyped-body layout) 1)
       (= (mir-abi-pair-body layout) 1)
       (= (mir-abi-pair-size layout) 2)
       (pair? prc-list)
       (= (length mir-eligible) (length prc-list))
       (null? c-decls)
       (null? c-inits)
       (null? c-objs)
       (not (assq 'cc-options meta-info))
       (not (assq 'ld-options meta-info))
       (not (assq 'ld-options-prelude meta-info))
       (not (assq 'pkg-config meta-info))
       (not (assq 'pkg-config-path meta-info))
       (let loop-p ((lst prc-list))
         (or (null? lst)
             (and (not (proc-obj-c-name (caar lst)))
                  (loop-p (cdr lst)))))
       (let loop-s ((lst sub-list))
         (or (null? lst)
             (and (targ-sub-mir-dyn-eligible? (car lst) layout)
                  (loop-s (cdr lst)))))))

;; Encode a Gambit static heap reference (identical to ___REF_* macros in
;; object_tags.h.in) as a 64-bit (hi32 . lo32) integer token for fixrefs().
(define (mir-dyn-heap-ref-hi-lo obj layout subcount)
  (declare (generic))
  (let* ((tb (mir-abi-tb layout))
         (tb-scale (expt 2 tb))
         (tb-fx-scale (expt 2 (mir-abi-tb-fixnum layout)))
         (t-mem1 (mir-abi-t-mem1 layout))
         (t-mem2 (mir-abi-t-mem2 layout))
         (t-fixnum (mir-abi-t-fixnum layout))
         (t-special (mir-abi-t-special layout))
         (fix-width (mir-abi-fix-width layout))
         (half-fix (expt 2 (- fix-width 1)))
         (min-fix (- half-fix))
         (max-fix (- half-fix 1)))
    (define (ref-mem x tag)
      (mir-int64->hi-lo (+ (* x tb-scale) tag)))
    (define (ref-sub obj)
      (let ((x (ordered-table-lookup targ-sub-objs obj)))
        (if x
            (ref-mem (targ-cell-val (cadr x)) t-mem1)
            (compiler-internal-error
             "mir-dyn-heap-ref-hi-lo, subtyped object not scanned" obj))))
    (let ((type (targ-obj-type obj)))
      (case type
        ((pair)
         (let ((x (ordered-table-lookup targ-cns-objs obj)))
           (if x
               (ref-mem (targ-cell-val (cadr x)) t-mem2)
               (compiler-internal-error
                "mir-dyn-heap-ref-hi-lo, pair not scanned" obj))))
        ((subtyped)
         (let ((subtype (targ-obj-subtype obj)))
           (case subtype
             ((symbol)
              (if (symbol-object-interned? obj)
                  (let ((x (table-ref targ-sym-objs obj #f)))
                    (if x
                        (ref-mem (- -1 (targ-cell-val x)) t-mem2)
                        (compiler-internal-error
                         "mir-dyn-heap-ref-hi-lo, symbol not scanned" obj)))
                  (ref-sub obj)))
             ((keyword)
              (if (keyword-object-interned? obj)
                  (let ((x (table-ref targ-key-objs obj #f)))
                    (if x
                        (ref-mem (- -1 (targ-cell-val x)) t-mem1)
                        (compiler-internal-error
                         "mir-dyn-heap-ref-hi-lo, keyword not scanned" obj)))
                  (ref-sub obj)))
             ((bigfixnum)
              (if (and (>= obj min-fix) (<= obj max-fix))
                  (mir-int64->hi-lo (+ (* obj tb-fx-scale) t-fixnum))
                  (let ((x (table-ref targ-num-objs obj #f)))
                    (if x
                        (ref-sub x)
                        (compiler-internal-error
                         "mir-dyn-heap-ref-hi-lo, bigfixnum not scanned" obj)))))
             ((flonum bignum ratnum cpxnum)
              (let ((x (table-ref targ-num-objs obj #f)))
                (if x
                    (ref-sub x)
                    (compiler-internal-error
                     "mir-dyn-heap-ref-hi-lo, number not scanned" obj))))
             ((procedure)
              (let ((x (table-ref targ-prc-objs-seen obj #f)))
                (if x
                    (ref-mem (+ subcount (targ-cell-val (car (cdddr x)))) t-mem1)
                    (compiler-internal-error
                     "mir-dyn-heap-ref-hi-lo, proc not scanned" obj))))
             (else
              (ref-sub obj)))))
        ((boolean)
         (mir-int64->hi-lo (if (eq? obj #t)
                               (mir-abi-imm-tru layout)
                               (mir-abi-imm-fal layout))))
        ((null)     (mir-int64->hi-lo (mir-abi-imm-nul layout)))
        ((absent)   (mir-int64->hi-lo (mir-abi-imm-absent layout)))
        ((unused)   (mir-int64->hi-lo (mir-abi-imm-unused layout)))
        ((deleted)  (mir-int64->hi-lo (mir-abi-imm-deleted layout)))
        ((void)     (mir-int64->hi-lo (mir-abi-imm-void layout)))
        ((unbound1) (mir-int64->hi-lo (mir-abi-imm-unb1 layout)))
        ((unbound2) (mir-int64->hi-lo (mir-abi-imm-unb2 layout)))
        ((eof)      (mir-int64->hi-lo (mir-abi-imm-eof layout)))
        ((optional) (mir-int64->hi-lo (mir-abi-imm-optional layout)))
        ((key)      (mir-int64->hi-lo (mir-abi-imm-keyobj layout)))
        ((rest)     (mir-int64->hi-lo (mir-abi-imm-rest layout)))
        ((missing)  (mir-int64->hi-lo (mir-abi-imm-missing layout)))
        ((fixnum)   (mir-int64->hi-lo (+ (* obj tb-fx-scale) t-fixnum)))
        ((char)
         (mir-int64->hi-lo (+ (* (character->unicode obj) tb-scale) t-special)))
        (else
         (compiler-internal-error
          "mir-dyn-heap-ref-hi-lo, unknown object" obj))))))

;; Emit a NUL-terminated UTF-8 byte array data item in MIR text format.
(define (mir-dyn-emit-utf8-cstr! port item-name str)
  (let ((len (string-length str))
        (col 0)
        (first-line? #t))
    (define (emit-byte! b)
      (cond ((= col 0)
             (if first-line?
                 (begin
                   (display item-name port)
                   (display ": u8 " port)
                   (set! first-line? #f))
                 (display "  u8 " port)))
            (else
             (display ", " port)))
      (display b port)
      (set! col (+ col 1))
      (if (= col 24)
          (begin
            (newline port)
            (set! col 0))))
    (let loop ((i 0))
      (if (< i len)
          (let ((cp (character->unicode (string-ref str i))))
            (cond ((<= cp #x7f)
                   (emit-byte! cp))
                  ((<= cp #x7ff)
                   (emit-byte! (##fxior #xc0 (##fxarithmetic-shift-right cp 6)))
                   (emit-byte! (##fxior #x80 (##fxand cp #x3f))))
                  ((<= cp #xffff)
                   (emit-byte! (##fxior #xe0 (##fxarithmetic-shift-right cp 12)))
                   (emit-byte! (##fxior #x80 (##fxand (##fxarithmetic-shift-right cp 6) #x3f)))
                   (emit-byte! (##fxior #x80 (##fxand cp #x3f))))
                  (else
                   (emit-byte! (##fxior #xf0 (##fxarithmetic-shift-right cp 18)))
                   (emit-byte! (##fxior #x80 (##fxand (##fxarithmetic-shift-right cp 12) #x3f)))
                   (emit-byte! (##fxior #x80 (##fxand (##fxarithmetic-shift-right cp 6) #x3f)))
                   (emit-byte! (##fxior #x80 (##fxand cp #x3f)))))
            (loop (+ i 1)))))
    (emit-byte! 0)
    (if (> col 0) (newline port))))

;; Emit a compound (pointer-bearing) static subtyped object as MIR u64 data.
(define (mir-dyn-emit-compound-sub! port sym-name obj layout subcount)
  (let ((subtype (targ-obj-subtype obj))
        (lws (mir-abi-lws layout))
        (col 0)
        (first-line? #t))
    (define (emit-hl! hl)
      (cond ((= col 0)
             (if first-line?
                 (begin
                   (display sym-name port)
                   (display ": u64 " port)
                   (set! first-line? #f))
                 (display "  u64 " port)))
            (else
             (display ", " port)))
      (mir-write-u64-hi-lo! port (car hl) (cdr hl))
      (set! col (+ col 1))
      (if (= col 16)
          (begin
            (newline port)
            (set! col 0))))
    (define (emit-ref! x)
      (emit-hl! (mir-dyn-heap-ref-hi-lo x layout subcount)))
    (define (emit-hd-words! nwords stag)
      (emit-hl! (mir-perm-header-hi-lo layout
                                       (##fxarithmetic-shift-left nwords lws)
                                       stag)))
    (case subtype
      ((vector)
       (let ((len (vector-length obj)))
         (emit-hd-words! len (mir-abi-s-vector layout))
         (let loop ((i 0))
           (if (< i len)
               (begin
                 (emit-ref! (vector-ref obj i))
                 (loop (+ i 1)))))))
      ((structure)
       (let ((elems (structure->list obj)))
         (emit-hd-words! (length elems) (mir-abi-s-structure layout))
         (for-each emit-ref! elems)))
      ((box)
       (emit-hd-words! (mir-abi-box-size layout) (mir-abi-s-boxvalues layout))
       (emit-ref! (unbox-object obj)))
      ((ratnum)
       (emit-hd-words! (mir-abi-rat-size layout) (mir-abi-s-ratnum layout))
       (emit-ref! (targ-numerator obj))
       (emit-ref! (targ-denominator obj)))
      ((cpxnum)
       (emit-hd-words! (mir-abi-cpx-size layout) (mir-abi-s-cpxnum layout))
       (emit-ref! (targ-real-part obj))
       (emit-ref! (targ-imag-part obj)))
      ((symbol)
       (emit-hd-words! (mir-abi-symbol-size layout) (mir-abi-s-symbol layout))
       (emit-ref! (symbol->string obj))
       (emit-ref! (symbol-object-hash obj))
       (emit-hl! (mir-int64->hi-lo (mir-abi-imm-fal layout)))
       (emit-hl! (cons 0 0)))
      ((keyword)
       (emit-hd-words! (mir-abi-keyword-size layout) (mir-abi-s-keyword layout))
       (emit-ref! (keyword-object->string obj))
       (emit-ref! (keyword-object-hash obj))
       (emit-hl! (mir-int64->hi-lo (mir-abi-imm-fal layout))))
      (else
       (compiler-internal-error
        "mir-dyn-emit-compound-sub!, unexpected subtype" subtype)))
    (if (> col 0) (newline port))))

;; Emit a self-contained "#!GMIR1\n" dynamic .o1 file directly to out-filename.
(define (targ-dump-mir-dyn-o1
         out-filename
         module-name
         linker-name
         module-descr
         meta-info
         sym-list
         key-list
         glo-list
         cns-list
         sub-list
         prc-list
         prm-list
         mir-clusters
         mir-host-map-tbl
         ofd-count
         layout)
  (let* ((ws (mir-abi-ws layout))
         (lws (mir-abi-lws layout))
         (lbl-bytes (mir-abi-label-bytes layout))
         (abi-flags (mir-abi-flags layout))
         (has-label-values? (not (= (##fxand abi-flags 1) 0)))
         (uses-bridge? (not (= (##fxand abi-flags 2) 0)))
         (glos-sup (keep targ-glo-supplied? glo-list))
         (glos-dem (keep targ-glo-not-supplied? glo-list))
         (glos (append glos-sup glos-dem))
         (glocount (length glos))
         (supcount (length glos-sup))
         (symcount (length sym-list))
         (keycount (length key-list))
         (cnscount (length cns-list))
         (subcount (length sub-list))
         (lblcount targ-lbl-alloc)
         (script-line
          (cond ((assq 'script-line meta-info)
                 =>
                 (lambda (pair)
                   (let ((x (cdr pair)))
                     (if (pair? x) (car x) x))))
                (else #f)))
         (linker-c-id
          (string-append c-id-prefix targ-linker-tag (scheme-id->c-id linker-name)))
         (glo-idx-tbl (make-table 'test: equal?)))

    ;; Assign canonical 0..N-1 indices to symbols, keywords, and globals
    ;; (matching targ-dump-sym-key-glo-comp) before emitting references/clusters.
    (let loop ((i 0) (lst sym-list))
      (if (pair? lst)
          (begin
            (targ-cell-set! (cdar lst) i)
            (loop (+ i 1) (cdr lst)))))
    (let loop ((i 0) (lst key-list))
      (if (pair? lst)
          (begin
            (targ-cell-set! (cdar lst) i)
            (loop (+ i 1) (cdr lst)))))
    (let loop ((i 0) (lst glos))
      (if (pair? lst)
          (let* ((g (car lst))
                 (name (symbol->string (car g))))
            (targ-cell-set! (cadr g) i)
            (table-set! glo-idx-tbl (targ-mir-glo-c-id name) i)
            (loop (+ i 1) (cdr lst)))))

    (let* ((indexed-lazy? (and uses-bridge?
                               has-label-values?
                               (> lblcount 0)
                               (pair? mir-clusters)
                               (pair? (cdr mir-clusters))))
           (scan (if indexed-lazy?
                     #f
                     (mir-scan-clusters-imports mir-clusters #f #f)))
           (math-imports (if indexed-lazy? '() (vector-ref scan 0)))
           (port (open-output-file-preserving-case out-filename)))

      (define (write-u64-line! hl)
        (display "  u64 " port)
        (mir-write-u64-hi-lo! port (car hl) (cdr hl))
        (newline port))

      (define (write-u64-int! n)
        (write-u64-line! (mir-int64->hi-lo n)))

      (define (write-ref-line! sym)
        (display "  ref " port)
        (display sym port)
        (display ", 0\n" port))

      (define (emit-name-table! tbl-name str-pfx strs)
        (if (pair? strs)
            (begin
              (let loop ((i 0) (lst strs))
                (if (pair? lst)
                    (begin
                      (mir-dyn-emit-utf8-cstr!
                       port
                       (string-append str-pfx (number->string i))
                       (car lst))
                      (loop (+ i 1) (cdr lst)))))
              (display tbl-name port)
              (display ": ref " port)
              (display str-pfx port)
              (display "0, 0\n" port)
              (let loop ((i 1) (lst (cdr strs)))
                (if (pair? lst)
                    (begin
                      (display "  ref " port)
                      (display str-pfx port)
                      (display (number->string i) port)
                      (display ", 0\n" port)
                      (loop (+ i 1) (cdr lst)))))
              (display "  u64 0\n" port))))

      (define (frame-kind-code kind)
        (case kind
          ((internal) 2)
          ((task)     3)
          (else       1)))

      ;; 1. Magic file prefix + MIR module header.
      (display "#!GMIR1\n" port)
      (display "M0: module\n" port)

      ;; 2. External runtime imports (trampoline, optional bridge, libm).
      (let ((all-imports
             (cons "___gmir_entry_trampoline"
                   (if uses-bridge?
                       (cons "___mir_preserve_none_bridge" math-imports)
                       math-imports))))
        (let loop ((lst all-imports))
          (if (pair? lst)
              (begin
                (display "  import " port)
                (let chunk ((k 0) (l lst))
                  (display (car l) port)
                  (if (and (pair? (cdr l)) (< k 7))
                      (begin
                        (display ", " port)
                        (chunk (+ k 1) (cdr l)))
                      (begin
                        (newline port)
                        (loop (cdr l)))))))))

      ;; 3. Prototypes & sole exported linker entry symbol.
      (display "  p_gmir_entry: proto i64, i64:gs, i64:hdr\n" port)
      (if (not indexed-lazy?)
          (mir-emit-extra-protos! port scan))
      (display "  export " port)
      (display linker-c-id port)
      (newline port)

      ;; 4. Module name, optional script line, and name pointer tables.
      (mir-dyn-emit-utf8-cstr! port "D_name" module-name)
      (if script-line
          (mir-dyn-emit-utf8-cstr! port "D_script" script-line))
      (emit-name-table! "D_glo_names" "D_gs"
                        (map (lambda (g) (symbol->string (car g))) glos))
      (emit-name-table! "D_sym_names" "D_ss"
                        (map (lambda (s) (symbol->string (car s))) sym-list))
      (emit-name-table! "D_key_names" "D_ks"
                        (map (lambda (k) (keyword-object->string (car k))) key-list))

      ;; 5. Zero-initialized runtime pointer tables (BSS).
      (if (> lblcount 0) (display "D_lp: bss 8\n" port))
      (if (> glocount 0)
          (begin
            (display "D_glotbl: bss " port)
            (display (* glocount ws) port)
            (newline port)))
      (if (> symcount 0)
          (begin
            (display "D_symtbl: bss " port)
            (display (* symcount ws) port)
            (newline port)))
      (if (> keycount 0)
          (begin
            (display "D_keytbl: bss " port)
            (display (* keycount ws) port)
            (newline port)))

      ;; 6. Static permanent pair table (D_cnstbl).
      (if (> cnscount 0)
          (let ((pair-hd (mir-perm-header-hi-lo
                          layout
                          (##fxarithmetic-shift-left (mir-abi-pair-size layout) lws)
                          (mir-abi-s-pair layout)))
                (col 0)
                (first-line? #t))
            (define (emit-cns-word! hl)
              (cond ((= col 0)
                     (if first-line?
                         (begin
                           (display "D_cnstbl: u64 " port)
                           (set! first-line? #f))
                         (display "  u64 " port)))
                    (else
                     (display ", " port)))
              (mir-write-u64-hi-lo! port (car hl) (cdr hl))
              (set! col (+ col 1))
              (if (= col 15)
                  (begin
                    (newline port)
                    (set! col 0))))
            (for-each
             (lambda (x)
               (let ((obj (car x)))
                 (emit-cns-word! pair-hd)
                 (emit-cns-word! (mir-dyn-heap-ref-hi-lo (cdr obj) layout subcount))
                 (emit-cns-word! (mir-dyn-heap-ref-hi-lo (car obj) layout subcount))))
             cns-list)
            (if (> col 0) (newline port))))

      ;; 7. Static subtyped object pool (D_sub_<i>) and pointer table (D_subtbl).
      (if (> subcount 0)
          (begin
            (for-each
             (lambda (entry)
               (let* ((obj (car entry))
                      (idx (targ-cell-val (caddr entry)))
                      (sym (string-append "D_sub_" (number->string idx))))
                 (if (targ-sub-mir-data-eligible? entry layout)
                     (mir-dump-one-sub-data-named! port sym obj layout)
                     (mir-dyn-emit-compound-sub! port sym obj layout subcount))))
             sub-list)
            (display "D_subtbl: ref D_sub_" port)
            (display (targ-cell-val (caddr (car sub-list))) port)
            (display ", 0\n" port)
            (for-each
             (lambda (entry)
               (display "  ref D_sub_" port)
               (display (targ-cell-val (caddr entry)) port)
               (display ", 0\n" port))
             (cdr sub-list))))

      ;; 8. Out-of-line continuation frame descriptors (D_ofdtbl).
      (let ((ofd-words 0))
        (if (> ofd-count 0)
            (let ((col 0)
                  (first-line? #t))
              (define (emit-ofd-word! hl)
                (set! ofd-words (+ ofd-words 1))
                (cond ((= col 0)
                       (if first-line?
                           (begin
                             (display "D_ofdtbl: u64 " port)
                             (set! first-line? #f))
                           (display "  u64 " port)))
                      (else
                       (display ", " port)))
                (mir-write-u64-hi-lo! port (car hl) (cdr hl))
                (set! col (+ col 1))
                (if (= col 16)
                    (begin
                      (newline port)
                      (set! col 0))))
              (for-each
               (lambda (obj)
                 (let ((val-lbls (vector-ref (cadr obj) 1)))
                   (for-each
                    (lambda (lbl)
                      (if (eq? (vector-ref lbl 2) 'return)
                          (let* ((info (vector-ref lbl 3))
                                 (kind (vector-ref info 0))
                                 (fs (vector-ref info 1))
                                 (link (vector-ref info 2))
                                 (gc-map (vector-ref info 3)))
                            (if (targ-out-of-line-frame? kind fs)
                                (begin
                                  (emit-ofd-word!
                                   (mir-int64->hi-lo
                                    (let ()
                                      (declare (generic))
                                      (+ (* link 65536)
                                         (* fs 4)
                                         (frame-kind-code kind)))))
                                  (let loop-c ((chunks (targ-gc-map-chunks gc-map kind fs)))
                                    (cond ((null? chunks) #f)
                                          ((null? (cdr chunks))
                                           (emit-ofd-word! (cons 0 (car chunks))))
                                          (else
                                           (emit-ofd-word! (cons (cadr chunks) (car chunks)))
                                           (loop-c (cddr chunks))))))))))
                    val-lbls)))
               prc-list)
              (if (> col 0) (newline port))))

        ;; 9. MIR host clusters (for non-indexed single-module builds, emitted
        ;; before D_lbltbl/D_mir_hosts so no forward decls are needed).
        (if (not indexed-lazy?)
            (mir-emit-clusters! port mir-clusters layout #f glo-idx-tbl))

        ;; 10. Label table (D_lbltbl) matching ___label_struct layout verbatim.
        (if (> lblcount 0)
            (let ((first-item? #t))
              (define (emit-lbl-u64! hl)
                (if first-item?
                    (begin
                      (display "D_lbltbl: u64 " port)
                      (set! first-item? #f))
                    (display "  u64 " port))
                (mir-write-u64-hi-lo! port (car hl) (cdr hl))
                (newline port))
              (define (emit-lbl-ref! sym)
                (if first-item?
                    (begin
                      (display "D_lbltbl: ref " port)
                      (set! first-item? #f))
                    (display "  ref " port))
                (display sym port)
                (display ", 0\n" port))
              (for-each
               (lambda (obj)
                 (let* ((proc (car obj))
                        (name (proc-obj-name proc))
                        (p (cdr obj))
                        (info (car p))
                        (val-lbls (vector-ref info 1))
                        (proc-info (vector-ref info 4))
                        (fn-id (table-ref mir-host-map-tbl obj #f))
                        (host-sym (if uses-bridge? "___mir_preserve_none_bridge" fn-id))
                        (intro-name-hl
                         (mir-dyn-heap-ref-hi-lo
                          (and (proc-obj-primitive? proc) (string->symbol name))
                          layout subcount))
                        (intro-info-hl
                         (mir-dyn-heap-ref-hi-lo proc-info layout subcount))
                        (intro-hd-hl
                         (mir-perm-header-hi-lo
                          layout
                          (##fxarithmetic-shift-left (length val-lbls) lws)
                          (mir-abi-s-vector layout))))
                   ;; INTRO label (4 words)
                   (if has-label-values?
                       (begin
                         (emit-lbl-u64! intro-name-hl)
                         (emit-lbl-u64! (cons 0 0))
                         (emit-lbl-u64! intro-hd-hl)
                         (emit-lbl-u64! intro-info-hl))
                       (begin
                         (emit-lbl-u64! (cons 0 0))
                         (emit-lbl-u64! intro-hd-hl)
                         (emit-lbl-u64! intro-info-hl)
                         (emit-lbl-u64! intro-name-hl)))
                   ;; PROC / RETURN labels (4 words each)
                   (for-each
                    (lambda (lbl)
                      (let ((class (vector-ref lbl 2))
                            (linfo (vector-ref lbl 3)))
                        (case class
                          ((proc)
                           (let* ((nbp (vector-ref linfo 0))
                                  (nbc (vector-ref linfo 1))
                                  (prd-val (+ (* (+ nbc 1) 4096) nbp))
                                  (prd-hl (mir-perm-header-hi-lo
                                           layout prd-val (mir-abi-s-procedure layout)))
                                  (fixed-entry? (and (eq? lbl (car val-lbls))
                                                     (targ-fixed-arity proc))))
                             (if has-label-values?
                                 (begin
                                   (if fixed-entry?
                                       (emit-lbl-ref! host-sym)
                                       (emit-lbl-u64! (cons 0 0)))
                                   (emit-lbl-ref! host-sym)
                                   (emit-lbl-u64! prd-hl)
                                   (emit-lbl-u64! (cons 0 0)))
                                 (begin
                                   (emit-lbl-ref! host-sym)
                                   (emit-lbl-u64! prd-hl)
                                   (emit-lbl-u64! (cons 0 0))
                                   (emit-lbl-u64! (cons 0 0))))))
                          ((return)
                           (let* ((kind (vector-ref linfo 0))
                                  (fs (vector-ref linfo 1))
                                  (link (vector-ref linfo 2))
                                  (gc-map (vector-ref linfo 3))
                                  (kc (frame-kind-code kind))
                                  (frm-val (if (targ-out-of-line-frame? kind fs)
                                               kc
                                               (let ()
                                                 (declare (generic))
                                                 (+ (* gc-map 4096)
                                                    (* link 128)
                                                    (* fs 4)
                                                    kc))))
                                  (ret-hd (mir-perm-header-hi-lo
                                           layout 0 (mir-abi-s-return layout)))
                                  (frm-hl (mir-int64->hi-lo frm-val)))
                             (if has-label-values?
                                 (begin
                                   (emit-lbl-u64! (cons 0 0))
                                   (emit-lbl-ref! host-sym)
                                   (emit-lbl-u64! ret-hd)
                                   (emit-lbl-u64! frm-hl))
                                 (begin
                                   (emit-lbl-ref! host-sym)
                                   (emit-lbl-u64! ret-hd)
                                   (emit-lbl-u64! frm-hl)
                                   (emit-lbl-u64! (cons 0 0))))))
                          (else
                           (compiler-internal-error
                            "targ-dump-mir-dyn-o1, unknown label class" class)))))
                    val-lbls)))
               prc-list)))

        ;; 11. Per-label host pointers (non-indexed) or per-cluster label spans (indexed lazy).
        (cond (indexed-lazy?
               (display "D_cluster_spans: u64 " port)
               (display (length mir-clusters) port)
               (newline port)
               (let loop-c ((lst mir-clusters) (start 0))
                 (if (pair? lst)
                     (let ((cnt (let loop-o ((objs (cdar lst)) (n 0))
                                  (if (pair? objs)
                                      (loop-o (cdr objs)
                                              (+ n 1 (length (vector-ref (cadr (car objs)) 1))))
                                      n))))
                       (display "  u64 " port)
                       (display start port)
                       (display ", " port)
                       (display cnt port)
                       (newline port)
                       (loop-c (cdr lst) (+ start cnt))))))
              ((and uses-bridge? (> lblcount 0))
               (let ((first-h? #t))
                 (define (emit-host! fn-id)
                   (if first-h?
                       (begin
                         (display "D_mir_hosts: ref " port)
                         (set! first-h? #f))
                       (display "  ref " port))
                   (display fn-id port)
                   (display ", 0\n" port))
                 (for-each
                  (lambda (obj)
                    (let ((fn-id (table-ref mir-host-map-tbl obj #f))
                          (n-val (length (vector-ref (cadr obj) 1))))
                      ;; INTRO slot + all val-lbl slots point to the owning cluster.
                      (emit-host! fn-id)
                      (let loop ((k 0))
                        (if (< k n-val)
                            (begin
                              (emit-host! fn-id)
                              (loop (+ k 1)))))))
                  prc-list))))

        ;; 12. setup_mod and init_mod functions.
        (let ((emit-mod-bind-fn!
               (lambda (fn-name has-ps? field-off)
                 (display fn-name port)
                 (display (if has-ps? ": func i64, i64:___ps\n" ": func i64\n") port)
                 (if (pair? prm-list)
                     (begin
                       (display "  local i64:v_lp, i64:v_glo, i64:t0, i64:t1\n" port)
                       (display "  mov v_lp, D_lp\n" port)
                       (display "  mov v_lp, i64:0(v_lp)\n" port)
                       (display "  mov v_glo, D_glotbl\n" port)
                       (for-each
                        (lambda (obj)
                          (let* ((proc (car obj))
                                 (p (cdr obj))
                                 (name (proc-obj-name proc))
                                 (gid (targ-mir-glo-c-id name))
                                 (gidx (table-ref glo-idx-tbl gid #f))
                                 (lbl-idx (targ-cell-val (caddr p))))
                            (display "  mov t0, " port)
                            (display (mir-mem-i64 "v_glo" (* gidx ws)) port)
                            (newline port)
                            (display "  add t1, v_lp, " port)
                            (display (* lbl-idx lbl-bytes) port)
                            (newline port)
                            (display "  mov " port)
                            (display (mir-mem-i64 "t0" field-off) port)
                            (display ", t1\n" port)))
                        prm-list)))
                 (display "  ret 0\n  endfunc\n" port))))
          (emit-mod-bind-fn! "D_setup_mod" #f (mir-abi-glo-prm layout))
          (emit-mod-bind-fn! "D_init_mod"  #t (mir-abi-glo-val layout)))

        ;; 13. Self-contained ___gmir_module_header (exact 31-word ABI match).
        (display (if indexed-lazy?
                     "D_gmir_hdr: u64 0x474d495249445800\n"
                     "D_gmir_hdr: u64 0x474d495230303031\n")
                 port)
        (write-u64-int! (mir-abi-version layout))
        (write-u64-int! (mir-abi-label-size layout))
        (write-u64-int! abi-flags)
        (write-ref-line! "D_name")
        (if script-line (write-ref-line! "D_script") (write-u64-int! 0))
        (if (> glocount 0) (write-ref-line! "D_glotbl") (write-u64-int! 0))
        (write-u64-int! glocount)
        (write-u64-int! supcount)
        (if (> glocount 0) (write-ref-line! "D_glo_names") (write-u64-int! 0))
        (if (> symcount 0) (write-ref-line! "D_symtbl") (write-u64-int! 0))
        (write-u64-int! symcount)
        (if (> symcount 0) (write-ref-line! "D_sym_names") (write-u64-int! 0))
        (if (> keycount 0) (write-ref-line! "D_keytbl") (write-u64-int! 0))
        (write-u64-int! keycount)
        (if (> keycount 0) (write-ref-line! "D_key_names") (write-u64-int! 0))
        (if (> lblcount 0) (write-ref-line! "D_lp") (write-u64-int! 0))
        (if (> lblcount 0) (write-ref-line! "D_lbltbl") (write-u64-int! 0))
        (write-u64-int! lblcount)
        (if (> ofd-words 0) (write-ref-line! "D_ofdtbl") (write-u64-int! 0))
        (write-u64-int! ofd-words)
        (if (> cnscount 0) (write-ref-line! "D_cnstbl") (write-u64-int! 0))
        (write-u64-int! cnscount)
        (if (> subcount 0) (write-ref-line! "D_subtbl") (write-u64-int! 0))
        (write-u64-int! subcount)
        (write-ref-line! "D_setup_mod")
        (write-ref-line! "D_init_mod")
        (write-u64-line! (mir-dyn-heap-ref-hi-lo module-descr layout subcount))
        (cond (indexed-lazy? (write-ref-line! "D_cluster_spans"))
              ((and uses-bridge? (> lblcount 0)) (write-ref-line! "D_mir_hosts"))
              (else (write-u64-int! 0)))
        (write-u64-int! 0)
        (write-u64-int! 0)

        ;; 14. Exported Gambit module linker entry function.
        (display linker-c-id port)
        (display ": func i64, i64:gs\n" port)
        (display "  local i64:r\n" port)
        (display "  call p_gmir_entry, ___gmir_entry_trampoline, r, gs, D_gmir_hdr\n" port)
        (display "  ret r\n  endfunc\n" port)

        (display "endmodule\n" port)

        ;; 15. Standalone per-cluster MIR modules for indexed lazy JIT.
        (if indexed-lazy?
            (mir-emit-cluster-modules! port mir-clusters layout glo-idx-tbl))

        (close-output-port port)
        (**mir-pack-o1-file out-filename)))))
