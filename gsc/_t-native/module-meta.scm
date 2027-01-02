;;;============================================================================
;;; File: "_t-native/module-meta.scm"
;;; Emits Gambit static module ABI metadata (__DATA,__data / __DATA,__bss /
;;; __TEXT,__cstring) and C-ABI module entry/init routines (___LNK_<mod>,
;;; ___setup_mod, ___init_mod) directly into an nobj.
;;;============================================================================

;; Emit Gambit's static ___module_descr, ___lbltbl, ___subtbl, ___cnstbl,
;; ___symtbl, ___keytbl, ___lp, ___setup_mod, ___init_mod, and ___LNK_<mod>.
;;
;; Descriptor spec plist/record passed as `mod-spec`:
;;   (vector mod-name          ; 0: string, e.g. "stage0"
;;           linker-sym        ; 1: string, e.g. "___LNK_stage0"
;;           syms              ; 2: list of (idx c-sym-name) e.g. (0 "___S_add1")
;;           keys              ; 3: list of (idx c-key-name)
;;           lbls              ; 4: list of label records (see below)
;;           sub-entries       ; 5: list of (sym-name words-list) for ___subtbl
;;           cns-words         ; 6: list of 64-bit words for ___cnstbl (or '())
;;           ofd-words         ; 7: list of 64-bit words for ___ofdtbl (or '())
;;           mod-prms          ; 8: list of (c-glo-name lbl-idx) for ___setup_mod
;;           mod-glos          ; 9: list of (c-glo-name lbl-idx) for ___init_mod
;;           moddescr-word     ; 10: 64-bit word (e.g. ___REF_SUB(0))
;;           glocount          ; 11: integer
;;           supcount)         ; 12: integer
;;
;; Label record in `lbls`:
;;   '(intro name-word info-word nlbls)
;;   '(proc  fixed-sym entry-sym nbparms nbclosed)
;;   '(ret   entry-sym ifd-word)

(define (nmeta-emit-static-module! o abi mod-spec)
  (let* ((mod-name      (vector-ref mod-spec 0))
         (linker-sym    (vector-ref mod-spec 1))
         (syms          (vector-ref mod-spec 2))
         (keys          (vector-ref mod-spec 3))
         (lbls          (vector-ref mod-spec 4))
         (sub-entries   (vector-ref mod-spec 5))
         (cns-words     (vector-ref mod-spec 6))
         (ofd-words     (vector-ref mod-spec 7))
         (mod-prms      (vector-ref mod-spec 8))
         (mod-glos      (vector-ref mod-spec 9))
         (moddescr-word (vector-ref mod-spec 10))
         (glocount      (vector-ref mod-spec 11))
         (supcount      (vector-ref mod-spec 12))
         (dynamic?      (and (> (vector-length mod-spec) 13) (vector-ref mod-spec 13)))
         (glos          (if (> (vector-length mod-spec) 14) (vector-ref mod-spec 14) '()))
         (ws            (nabi-ws abi))
         (lbl-size      (nabi-sizeof-lbl abi))
         (symcount      (length syms))
         (keycount      (length keys))
         (lblcount      (length lbls))
         (subcount      (length sub-entries))
         (cnscount      (quotient (length cns-words) (nabi-pair-words abi)))
         (ofdcount      (length ofd-words))
         (text          (nobj-text o))
         (data          (nobj-data o)))

    ;; 1. Module name cstring in __TEXT,__cstring
    (nobj-add-cstring! o "___mod_name_str" mod-name)

    ;; 2. BSS allocations: ___lp (8 bytes), ___local_gstate & ___glotbl (dynamic), ___symtbl, ___keytbl
    (nobj-alloc-bss! o "___lp" ws ws #f)
    (if dynamic?
        (nobj-alloc-bss! o "___local_gstate" ws ws #f))
    (if (and dynamic? (> glocount 0))
        (nobj-alloc-bss! o "___glotbl" (* glocount ws) ws #f))
    (if (> symcount 0)
        (nobj-alloc-bss! o "___symtbl" (* symcount ws) ws #f))
    (if (> keycount 0)
        (nobj-alloc-bss! o "___keytbl" (* keycount ws) ws #f))

    ;; 2b. Dynamic (___BIND_LATE) UTF-8 name tables: ___glo_names, ___sym_names, ___key_names
    (if dynamic?
        (begin
          (if (> glocount 0)
              (let ((g-syms
                      (map (lambda (g)
                             (let ((csym (string-append "___gn_" (number->string (car g)))))
                               (nobj-add-cstring! o csym (cadr g))
                               csym))
                           glos)))
                (nbuf-align! data ws)
                (nobj-def-sym! o "___glo_names" 'data (nbuf-len data) #f)
                (for-each (lambda (csym) (nbuf-ptr64! data csym 0)) g-syms)
                (nbuf-u64! data 0)))
          (if (> symcount 0)
              (let ((s-syms
                      (map (lambda (s)
                             (let ((csym (string-append "___sn_" (number->string (car s)))))
                               (nobj-add-cstring! o csym (caddr s))
                               csym))
                           syms)))
                (nbuf-align! data ws)
                (nobj-def-sym! o "___sym_names" 'data (nbuf-len data) #f)
                (for-each (lambda (csym) (nbuf-ptr64! data csym 0)) s-syms)
                (nbuf-u64! data 0)))
          (if (> keycount 0)
              (let ((k-syms
                      (map (lambda (k)
                             (let ((csym (string-append "___kn_" (number->string (car k)))))
                               (nobj-add-cstring! o csym (caddr k))
                               csym))
                           keys)))
                (nbuf-align! data ws)
                (nobj-def-sym! o "___key_names" 'data (nbuf-len data) #f)
                (for-each (lambda (csym) (nbuf-ptr64! data csym 0)) k-syms)
                (nbuf-u64! data 0)))))

    ;; 3. Emit ___subtbl objects (___X0, ___X1, ...) and ___subtbl pointer table
    (if (> subcount 0)
        (begin
          (for-each
            (lambda (se)
              (let ((sname (car se))
                    (words (cadr se)))
                (nbuf-align! data ws)
                (nobj-def-sym! o sname 'data (nbuf-len data) #f)
                (for-each (lambda (w) (nbuf-u64! data w)) words)))
            sub-entries)
          (nbuf-align! data ws)
          (nobj-def-sym! o "___subtbl" 'data (nbuf-len data) #f)
          (for-each
            (lambda (se)
              (nbuf-ptr64! data (car se) 0))
            sub-entries)))

    ;; 4. Emit ___cnstbl if present
    (if (> cnscount 0)
        (begin
          (nbuf-align! data ws)
          (nobj-def-sym! o "___cnstbl" 'data (nbuf-len data) #f)
          (for-each (lambda (w) (nbuf-u64! data w)) cns-words)))

    ;; 5. Emit ___ofdtbl if present
    (if (> ofdcount 0)
        (begin
          (nbuf-align! data ws)
          (nobj-def-sym! o "___ofdtbl" 'data (nbuf-len data) #f)
          (for-each (lambda (w) (nbuf-u64! data w)) ofd-words)))

    ;; 6. Emit ___lbltbl[] in __DATA,__data (32 bytes per ___label_struct)
    ;;    Layout verified from gambit.h:
    ;;      +0:  host_label
    ;;      +8:  host
    ;;      +16: header
    ;;      +24: entry_or_descr
    (nbuf-align! data ws)
    (nobj-def-sym! o "___lbltbl" 'data (nbuf-len data) #f)
    (for-each
      (lambda (lr)
        (case (car lr)
          ((intro)
           (let ((name-w (list-ref lr 1))
                 (info-w (list-ref lr 2))
                 (nlbls  (list-ref lr 3)))
             (nbuf-u64! data name-w)
             (nbuf-u64! data 0) ;; cproc = NULL
             (nbuf-u64! data (nabi-make-hd abi
                                           (arithmetic-shift nlbls (nabi-lws abi))
                                           (nabi-s-vector abi)
                                           (nabi-perm abi)))
             (nbuf-u64! data info-w)))
          ((proc)
           (let ((fixed-sym (list-ref lr 1))
                 (entry-sym (list-ref lr 2))
                 (nbparms   (list-ref lr 3))
                 (nbclosed  (list-ref lr 4)))
             ;; host_label = unchecked fixed-arity direct native entry!
             (nbuf-ptr64! data fixed-sym 0)
             ;; host = checked entry (nargs check -> falls through to fixed)
             (nbuf-ptr64! data entry-sym 0)
             (nbuf-u64! data (nabi-make-prd abi nbparms nbclosed))
             (nbuf-u64! data 0)))
          ((ret)
           (let ((entry-sym (list-ref lr 1))
                 (ifd-w     (list-ref lr 2)))
             (nbuf-u64! data 0)
             ;; host = direct continuation native entry (ZERO switch dispatch!)
             (nbuf-ptr64! data entry-sym 0)
             (nbuf-u64! data (nabi-make-hd abi 0 (nabi-s-return abi) (nabi-perm abi)))
             (nbuf-u64! data ifd-w)))
          (else
           (error "nmeta-emit-static-module!: unknown label record" lr))))
      lbls)

    ;; 7. Emit ___module_descr (exact sizeof(___module_struct) bytes)
    (nbuf-align! data ws)
    (let ((base (nbuf-len data)))
      (nobj-def-sym! o "___module_descr" 'data base #f)
      ;; Helper to emit field at exact struct offset (zero-pads alignment gaps).
      (let ((emit-u32-at
              (lambda (off val)
                (let ((cur (- (nbuf-len data) base)))
                  (if (> off cur) (nbuf-zeros! data (- off cur)))
                  (if (< off cur) (error "nmeta: field overlap" off cur))
                  (nbuf-u32! data val))))
            (emit-u64-at
              (lambda (off val)
                (let ((cur (- (nbuf-len data) base)))
                  (if (> off cur) (nbuf-zeros! data (- off cur)))
                  (if (< off cur) (error "nmeta: field overlap" off cur))
                  (nbuf-u64! data val))))
            (emit-ptr-at
              (lambda (off sym-or-#f)
                (let ((cur (- (nbuf-len data) base)))
                  (if (> off cur) (nbuf-zeros! data (- off cur)))
                  (if (< off cur) (error "nmeta: field overlap" off cur))
                  (if sym-or-#f
                      (nbuf-ptr64! data sym-or-#f 0)
                      (nbuf-u64! data 0))))))
        (emit-u32-at (nabi-mod-version abi)      (nabi-version abi))
        (emit-u32-at (nabi-mod-kind abi)         (nabi-module-kind abi))
        (emit-u32-at (nabi-mod-sizeof-mod abi)   (nabi-sizeof-module abi))
        (emit-u32-at (nabi-mod-sizeof-gs abi)    (nabi-sizeof-gs abi))
        (emit-u32-at (nabi-mod-sizeof-vms abi)   (nabi-sizeof-vms abi))
        (emit-u32-at (nabi-mod-sizeof-ps abi)    (nabi-sizeof-ps abi))
        (emit-ptr-at (nabi-mod-name abi)         "___mod_name_str")
        (emit-u32-at (nabi-mod-flags abi)        0) ;; flags=0 (no indirect goto!)
        (emit-ptr-at (nabi-mod-glotbl abi)       (if (and dynamic? (> glocount 0)) "___glotbl" #f))
        (emit-u32-at (nabi-mod-glocount abi)     glocount)
        (emit-u32-at (nabi-mod-supcount abi)     supcount)
        (emit-ptr-at (nabi-mod-glo-names abi)    (if (and dynamic? (> glocount 0)) "___glo_names" #f))
        (emit-ptr-at (nabi-mod-symtbl abi)       (if (> symcount 0) "___symtbl" #f))
        (emit-u32-at (nabi-mod-symcount abi)     symcount)
        (emit-ptr-at (nabi-mod-sym-names abi)    (if (and dynamic? (> symcount 0)) "___sym_names" #f))
        (emit-ptr-at (nabi-mod-keytbl abi)       (if (> keycount 0) "___keytbl" #f))
        (emit-u32-at (nabi-mod-keycount abi)     keycount)
        (emit-ptr-at (nabi-mod-key-names abi)    (if (and dynamic? (> keycount 0)) "___key_names" #f))
        (emit-ptr-at (nabi-mod-lp abi)           "___lp")
        (emit-ptr-at (nabi-mod-lbltbl abi)       "___lbltbl")
        (emit-u32-at (nabi-mod-lblcount abi)     lblcount)
        (emit-ptr-at (nabi-mod-ofdtbl abi)       (if (> ofdcount 0) "___ofdtbl" #f))
        (emit-u32-at (nabi-mod-ofd-length abi)   ofdcount)
        (emit-ptr-at (nabi-mod-cnstbl abi)       (if (> cnscount 0) "___cnstbl" #f))
        (emit-u32-at (nabi-mod-cnscount abi)     cnscount)
        (emit-ptr-at (nabi-mod-cns-packed abi)   #f)
        (emit-ptr-at (nabi-mod-subtbl abi)       (if (> subcount 0) "___subtbl" #f))
        (emit-u32-at (nabi-mod-subcount abi)     subcount)
        (emit-ptr-at (nabi-mod-sub-packed abi)   #f)
        (emit-ptr-at (nabi-mod-sub-pool abi)     #f)
        (emit-ptr-at (nabi-mod-sub-unpacked abi) #f)
        (emit-ptr-at (nabi-mod-setup-mod abi)    "___setup_mod")
        (emit-ptr-at (nabi-mod-init-mod abi)     "___init_mod")
        (emit-ptr-at (nabi-mod-script-line abi)  #f)
        (emit-ptr-at (nabi-mod-next abi)         #f)
        (emit-u64-at (nabi-mod-moddescr abi)     moddescr-word)
        (let ((cur (- (nbuf-len data) base))
              (tot (nabi-sizeof-module abi)))
          (if (< cur tot) (nbuf-zeros! data (- tot cur))))))

    ;; 8..10. Emit C-ABI ___setup_mod, ___init_mod, and exported ___LNK_<mod>
    (case (nabi-arch abi)
      ((arm64)
       (nbuf-align! text 4)
       (nobj-def-sym! o "___setup_mod" 'text (nbuf-len text) #f)
       (if (not (null? mod-prms))
           (begin
             (a64-adrp-ldr text A64-X8 "___lp")
             (if dynamic? (a64-adrp-add text A64-X12 "___glotbl"))
             (for-each
               (lambda (mp)
                 (let ((glo-ref (car mp))
                       (lbl-idx (cadr mp)))
                   (a64-add-offset text A64-X9 A64-X8 (* lbl-idx lbl-size) A64-X11)
                   (if dynamic?
                       (a64-ldr-off text A64-X10 A64-X12 (* glo-ref ws) A64-X11)
                       (a64-got-load text A64-X10 glo-ref))
                   (a64-str-imm text A64-X9 A64-X10 (nabi-glo-prm abi))))
               mod-prms)))
       (a64-movz text A64-X0 0 0) ;; return ___FIX(___NO_ERR) == 0
       (a64-ret text)

       (nbuf-align! text 4)
       (nobj-def-sym! o "___init_mod" 'text (nbuf-len text) #f)
       (if (not (null? mod-glos))
           (begin
             (a64-adrp-ldr text A64-X8 "___lp")
             (if dynamic? (a64-adrp-add text A64-X12 "___glotbl"))
             (for-each
               (lambda (mg)
                 (let ((glo-ref (car mg))
                       (lbl-idx (cadr mg)))
                   (a64-add-offset text A64-X9 A64-X8 (* lbl-idx lbl-size) A64-X11)
                   (if dynamic?
                       (a64-ldr-off text A64-X10 A64-X12 (* glo-ref ws) A64-X11)
                       (a64-got-load text A64-X10 glo-ref))
                   (a64-str-imm text A64-X9 A64-X10 (nabi-glo-val abi))))
               mod-glos)))
       (a64-movz text A64-X0 0 0)
       (a64-ret text)

       (nbuf-align! text 4)
       (nobj-def-sym! o linker-sym 'text (nbuf-len text) #t)
       (if dynamic?
           (begin
             (a64-adrp-add text A64-X8 "___local_gstate")
             (a64-str-imm text A64-X0 A64-X8 0)))
       (if (and (not dynamic?) (> symcount 0))
           (begin
             (a64-adrp-add text A64-X8 "___symtbl")
             (for-each
               (lambda (s)
                 (let ((idx  (car s))
                       (csym (cadr s)))
                   (a64-got-load text A64-X9 csym)
                   (a64-str-off text A64-X9 A64-X8 (* idx ws) A64-X10)))
               syms)))
       (if (and (not dynamic?) (> keycount 0))
           (begin
             (a64-adrp-add text A64-X8 "___keytbl")
             (for-each
               (lambda (k)
                 (let ((idx  (car k))
                       (ckey (cadr k)))
                   (a64-got-load text A64-X9 ckey)
                   (a64-str-off text A64-X9 A64-X8 (* idx ws) A64-X10)))
               keys)))
       (a64-adrp-add text A64-X0 "___module_descr")
       (a64-ret text))
      ((x86-64)
       (nmeta-emit-x64-entry-procs! o abi linker-sym syms keys mod-prms mod-glos dynamic?))
      (else
       (error "nmeta-emit-static-module!: unsupported arch" (nabi-arch abi))))))
