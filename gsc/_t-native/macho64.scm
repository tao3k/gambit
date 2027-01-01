;;;============================================================================
;;; File: "_t-native/macho64.scm"
;;; Minimal, Apple-ld64-clean relocatable ARM64 Mach-O64 (.o) writer.
;;;============================================================================

;; Mach-O64 constants (ARM64, macOS)
(define MH-MAGIC-64         #xfeedfacf)
(define CPU-TYPE-ARM64      #x0100000c)
(define CPU-SUBTYPE-ARM64   0)
(define MH-OBJECT           1)

(define LC-SEGMENT-64       #x19)
(define LC-SYMTAB           #x02)
(define LC-DYSYMTAB         #x0b)
(define LC-BUILD-VERSION    #x32)

(define PLATFORM-MACOS      1)
(define MACOS-MINOS-DEFAULT #x000e0000) ;; fallback when host probe omitted

;; Section flags
(define S-REGULAR                 #x00000000)
(define S-ZEROFILL                #x00000001)
(define S-CSTRING-LITERALS        #x00000002)
(define S-ATTR-PURE-INSTRUCTIONS  #x80000000)
(define S-ATTR-SOME-INSTRUCTIONS  #x00000400)

;; nlist_64 types
(define N-UNDF #x00)
(define N-SECT #x0e)
(define N-EXT  #x01)

;; ARM64 Mach-O relocation types
(define ARM64-RELOC-UNSIGNED          0)
(define ARM64-RELOC-BRANCH26          2)
(define ARM64-RELOC-PAGE21            3)
(define ARM64-RELOC-PAGEOFF12         4)
(define ARM64-RELOC-GOT-LOAD-PAGE21   5)
(define ARM64-RELOC-GOT-LOAD-PAGEOFF12 6)

(define (macho-align-up x align)
  (let ((mask (- align 1)))
    (bitwise-and (+ x mask) (bitwise-not mask))))

;; Object container for building a single relocatable object file.
;; Sections:
;;   text    : nbuf (__TEXT,__text, align 4)
;;   cstring : nbuf (__TEXT,__cstring, align 1)
;;   const   : nbuf (__TEXT,__const, align 8)
;;   data    : nbuf (__DATA,__data, align 8)
;;   bss-len : integer (__DATA,__bss, align 8)
;;   defs    : list of (name sect-sym offset global?)
(define (make-nobj)
  (vector (make-nbuf 1024) ;; 0: text
          (make-nbuf 128)  ;; 1: cstring
          (make-nbuf 128)  ;; 2: const
          (make-nbuf 512)  ;; 3: data
          0                ;; 4: bss-len
          '()))            ;; 5: defs

(define (nobj-text o)    (vector-ref o 0))
(define (nobj-cstring o) (vector-ref o 1))
(define (nobj-const o)   (vector-ref o 2))
(define (nobj-data o)    (vector-ref o 3))
(define (nobj-bss-len o) (vector-ref o 4))
(define (nobj-defs o)    (vector-ref o 5))

(define (nobj-def-sym! o name sect-sym offset global?)
  (vector-set! o 5 (cons (list name sect-sym offset global?) (vector-ref o 5))))

(define (nobj-alloc-bss! o name size #!optional (align 8) (global? #f))
  (let* ((cur (macho-align-up (vector-ref o 4) align)))
    (vector-set! o 4 (+ cur size))
    (nobj-def-sym! o name 'bss cur global?)
    cur))

(define (nobj-add-cstring! o sym-name str)
  (let ((off (nbuf-cstring! (nobj-cstring o) str)))
    (nobj-def-sym! o sym-name 'cstring off #f)
    off))

;; Encode one 8-byte Mach-O relocation_info word pair:
;;   word0: r_address (int32)
;;   word1: r_symbolnum[23:0] | r_pcrel[24] | r_length[26:25] | r_extern[27] | r_type[31:28]
(define (macho-emit-reloc! out addr sym-idx pcrel length type)
  (nbuf-u32! out addr)
  (nbuf-u32! out
             (bitwise-ior
               (bitwise-and sym-idx #x00ffffff)
               (arithmetic-shift (if pcrel 1 0) 24)
               (arithmetic-shift (bitwise-and length 3) 25)
               (arithmetic-shift 1 27) ;; r_extern = 1
               (arithmetic-shift (bitwise-and type 15) 28))))

(define (macho-reloc-spec kind)
  ;; Returns (values pcrel length macho-type)
  (case kind
    ((abs64)         (values #f 3 ARM64-RELOC-UNSIGNED))
    ((branch26)      (values #t 2 ARM64-RELOC-BRANCH26))
    ((page21)        (values #t 2 ARM64-RELOC-PAGE21))
    ((pageoff12)     (values #f 2 ARM64-RELOC-PAGEOFF12))
    ((got-page21)    (values #t 2 ARM64-RELOC-GOT-LOAD-PAGE21))
    ((got-pageoff12) (values #f 2 ARM64-RELOC-GOT-LOAD-PAGEOFF12))
    (else (error "macho-reloc-spec: unknown relocation kind" kind))))

;; Emit a complete ARM64 Mach-O64 relocatable .o file to a u8vector.
(define (nobj->macho64-u8vector o #!optional (minos MACOS-MINOS-DEFAULT))
  ;; 1. Resolve local PC-relative fixups in text section.
  (a64-resolve-fixups! (nobj-text o))

  ;; 2. Assemble active sections in deterministic order:
  ;;    (sect-sym segname sectname align-log2 flags buf-or-#f size relocs)
  (let* ((raw-sects
           (list
             (list 'text    "__TEXT" "__text"    2
                   (bitwise-ior S-ATTR-PURE-INSTRUCTIONS S-ATTR-SOME-INSTRUCTIONS)
                   (nobj-text o) (nbuf-len (nobj-text o))
                   (reverse (nbuf-relocs (nobj-text o))))
             (list 'cstring "__TEXT" "__cstring" 0
                   S-CSTRING-LITERALS
                   (nobj-cstring o) (nbuf-len (nobj-cstring o)) '())
             (list 'const   "__TEXT" "__const"   3
                   S-REGULAR
                   (nobj-const o) (nbuf-len (nobj-const o))
                   (reverse (nbuf-relocs (nobj-const o))))
             (list 'data    "__DATA" "__data"    3
                   S-REGULAR
                   (nobj-data o) (nbuf-len (nobj-data o))
                   (reverse (nbuf-relocs (nobj-data o))))
             (list 'bss     "__DATA" "__bss"     3
                   S-ZEROFILL
                   #f (nobj-bss-len o) '())))
         ;; Keep non-empty sections (always keep text).
         (sects
           (let loop ((xs raw-sects) (acc '()))
             (if (null? xs)
                 (reverse acc)
                 (let ((s (car xs)))
                   (if (or (eq? (car s) 'text) (> (list-ref s 6) 0))
                       (loop (cdr xs) (cons s acc))
                       (loop (cdr xs) acc))))))
         (nsects (length sects))
         ;; Header (32) + LC_SEGMENT_64 (72 + 80*nsects) + LC_BUILD_VERSION (24)
         ;; + LC_SYMTAB (24) + LC_DYSYMTAB (80)
         (seg-cmdsize (+ 72 (* 80 nsects)))
         (sizeofcmds  (+ seg-cmdsize 24 24 80))
         (fileoff-base (macho-align-up (+ 32 sizeofcmds) 8))
         ;; Assign 1-based section ordinals, VM addresses, and file offsets.
         (sect-map (make-table 'test: eq?))
         (sect-layouts '())
         (vm-cur 0)
         (file-cur fileoff-base)
         (filesize 0))

    (let loop ((xs sects) (idx 1))
      (if (not (null? xs))
          (let* ((s        (car xs))
                 (ssym     (list-ref s 0))
                 (segname  (list-ref s 1))
                 (sectname (list-ref s 2))
                 (align-lg (list-ref s 3))
                 (align    (arithmetic-shift 1 align-lg))
                 (flags    (list-ref s 4))
                 (buf      (list-ref s 5))
                 (size     (list-ref s 6))
                 (relocs   (list-ref s 7))
                 (zerofill? (= flags S-ZEROFILL)))
            (set! vm-cur (macho-align-up vm-cur align))
            (let ((addr vm-cur)
                  (foff 0))
              (if (not zerofill?)
                  (begin
                    (set! file-cur (macho-align-up file-cur align))
                    (set! foff file-cur)
                    (set! file-cur (+ file-cur size))
                    (set! filesize (- file-cur fileoff-base))))
              (set! vm-cur (+ vm-cur size))
              (let ((entry (vector idx ssym segname sectname align-lg flags
                                   buf size relocs addr foff 0)))
                (table-set! sect-map ssym entry)
                (set! sect-layouts (cons entry sect-layouts)))
              (loop (cdr xs) (+ idx 1))))))
    (set! sect-layouts (reverse sect-layouts))

    ;; 3. Build symbol table sorted as Mach-O requires:
    ;;    [locals..., extdefs..., undefs...].
    (let* ((def-tbl  (make-table 'test: equal?))
           (locals   '())
           (extdefs  '())
           (undefs   '())
           (undef-tbl (make-table 'test: equal?)))
      (for-each
        (lambda (d)
          (let* ((name    (list-ref d 0))
                 (ssym    (list-ref d 1))
                 (off     (list-ref d 2))
                 (global? (list-ref d 3))
                 (sl      (table-ref sect-map ssym #f)))
            (if (not sl)
                (error "nobj->macho64: symbol in empty section" name ssym))
            (let ((rec (vector name (vector-ref sl 0)
                               (+ (vector-ref sl 9) off)
                               (if global? (bitwise-ior N-SECT N-EXT) N-SECT))))
              (table-set! def-tbl name rec)
              (if global?
                  (set! extdefs (cons rec extdefs))
                  (set! locals  (cons rec locals))))))
        (reverse (nobj-defs o)))

      ;; Collect undefined external symbols referenced by any relocation.
      (for-each
        (lambda (sl)
          (for-each
            (lambda (rel)
              (let ((sym-name (list-ref rel 2)))
                (if (and (not (table-ref def-tbl sym-name #f))
                         (not (table-ref undef-tbl sym-name #f)))
                    (let ((rec (vector sym-name 0 0 (bitwise-ior N-UNDF N-EXT))))
                      (table-set! undef-tbl sym-name rec)
                      (set! undefs (cons rec undefs))))))
            (vector-ref sl 8)))
        sect-layouts)

      (set! locals  (reverse locals))
      (set! extdefs (reverse extdefs))
      (set! undefs  (reverse undefs))

      (let* ((all-syms   (append locals extdefs undefs))
             (nlocals    (length locals))
             (nextdefs   (length extdefs))
             (nundefs    (length undefs))
             (nsyms      (length all-syms))
             (sym-idx-tbl (make-table 'test: equal?))
             (strtab     (make-nbuf 256))
             (sym-strx   (make-vector nsyms 0)))
        ;; Leading NUL byte in Mach-O string table (strx=0 means empty).
        (nbuf-u8! strtab 0)
        (let loop ((xs all-syms) (i 0))
          (if (not (null? xs))
              (let* ((rec  (car xs))
                     (name (vector-ref rec 0))
                     ;; C symbols in Mach-O carry a leading '_'.
                     (mname (string-append "_" name))
                     (strx  (nbuf-cstring! strtab mname)))
                (table-set! sym-idx-tbl name i)
                (vector-set! sym-strx i strx)
                (loop (cdr xs) (+ i 1)))))
        (nbuf-align! strtab 8)

        ;; 4. Compute relocation file offsets (right after section data).
        (let ((rel-cur (macho-align-up (+ fileoff-base filesize) 8)))
          (for-each
            (lambda (sl)
              (let ((nrel (length (vector-ref sl 8))))
                (if (> nrel 0)
                    (begin
                      (vector-set! sl 11 rel-cur)
                      (set! rel-cur (+ rel-cur (* 8 nrel)))))))
            sect-layouts)

          (let* ((symoff  (macho-align-up rel-cur 8))
                 (stroff  (+ symoff (* 16 nsyms)))
                 (strsize (nbuf-len strtab))
                 (out     (make-nbuf (+ stroff strsize))))

            ;; --- Mach-O Header (32 bytes) ---
            (nbuf-u32! out MH-MAGIC-64)
            (nbuf-u32! out CPU-TYPE-ARM64)
            (nbuf-u32! out CPU-SUBTYPE-ARM64)
            (nbuf-u32! out MH-OBJECT)
            (nbuf-u32! out 4) ;; ncmds
            (nbuf-u32! out sizeofcmds)
            (nbuf-u32! out 0) ;; flags
            (nbuf-u32! out 0) ;; reserved

            ;; --- LC_SEGMENT_64 (72 + 80*nsects bytes) ---
            (nbuf-u32! out LC-SEGMENT-64)
            (nbuf-u32! out seg-cmdsize)
            (nbuf-fixed-string! out "" 16)
            (nbuf-u64! out 0)            ;; vmaddr
            (nbuf-u64! out vm-cur)       ;; vmsize
            (nbuf-u64! out fileoff-base) ;; fileoff
            (nbuf-u64! out filesize)     ;; filesize
            (nbuf-u32! out 7)            ;; maxprot (rwx)
            (nbuf-u32! out 7)            ;; initprot (rwx)
            (nbuf-u32! out nsects)
            (nbuf-u32! out 0)            ;; flags

            (for-each
              (lambda (sl)
                (nbuf-fixed-string! out (vector-ref sl 3) 16) ;; sectname
                (nbuf-fixed-string! out (vector-ref sl 2) 16) ;; segname
                (nbuf-u64! out (vector-ref sl 9))             ;; addr
                (nbuf-u64! out (vector-ref sl 7))             ;; size
                (nbuf-u32! out (vector-ref sl 10))            ;; offset
                (nbuf-u32! out (vector-ref sl 4))             ;; align (log2)
                (nbuf-u32! out (vector-ref sl 11))            ;; reloff
                (nbuf-u32! out (length (vector-ref sl 8)))    ;; nreloc
                (nbuf-u32! out (vector-ref sl 5))             ;; flags
                (nbuf-u32! out 0)                             ;; reserved1
                (nbuf-u32! out 0)                             ;; reserved2
                (nbuf-u32! out 0))                            ;; reserved3
              sect-layouts)

            ;; --- LC_BUILD_VERSION (24 bytes) ---
            (nbuf-u32! out LC-BUILD-VERSION)
            (nbuf-u32! out 24)
            (nbuf-u32! out PLATFORM-MACOS)
            (nbuf-u32! out minos)
            (nbuf-u32! out minos)
            (nbuf-u32! out 0) ;; ntools

            ;; --- LC_SYMTAB (24 bytes) ---
            (nbuf-u32! out LC-SYMTAB)
            (nbuf-u32! out 24)
            (nbuf-u32! out symoff)
            (nbuf-u32! out nsyms)
            (nbuf-u32! out stroff)
            (nbuf-u32! out strsize)

            ;; --- LC_DYSYMTAB (80 bytes) ---
            (nbuf-u32! out LC-DYSYMTAB)
            (nbuf-u32! out 80)
            (nbuf-u32! out 0)                      ;; ilocalsym
            (nbuf-u32! out nlocals)                ;; nlocalsym
            (nbuf-u32! out nlocals)                ;; iextdefsym
            (nbuf-u32! out nextdefs)               ;; nextdefsym
            (nbuf-u32! out (+ nlocals nextdefs))   ;; iundefsym
            (nbuf-u32! out nundefs)                ;; nundefsym
            (nbuf-zeros! out (* 12 4))             ;; remaining 12 uint32 fields

            ;; --- Section Payloads ---
            (for-each
              (lambda (sl)
                (let ((buf  (vector-ref sl 6))
                      (foff (vector-ref sl 10)))
                  (if buf
                      (begin
                        (nbuf-zeros! out (- foff (nbuf-len out)))
                        (nbuf-bytes! out (nbuf->u8vector buf))))))
              sect-layouts)

            ;; --- Relocations ---
            (for-each
              (lambda (sl)
                (let ((relocs (vector-ref sl 8))
                      (reloff (vector-ref sl 11)))
                  (if (not (null? relocs))
                      (begin
                        (nbuf-zeros! out (- reloff (nbuf-len out)))
                        (for-each
                          (lambda (rel)
                            (let* ((addr     (list-ref rel 0))
                                   (kind     (list-ref rel 1))
                                   (sym-name (list-ref rel 2))
                                   (sidx     (table-ref sym-idx-tbl sym-name)))
                              (call-with-values
                                (lambda () (macho-reloc-spec kind))
                                (lambda (pcrel len mtype)
                                  (macho-emit-reloc! out addr sidx pcrel len mtype)))))
                          relocs)))))
              sect-layouts)

            ;; --- Symbol Table (nlist_64: 16 bytes each) ---
            (nbuf-zeros! out (- symoff (nbuf-len out)))
            (let loop ((xs all-syms) (i 0))
              (if (not (null? xs))
                  (let ((rec (car xs)))
                    (nbuf-u32! out (vector-ref sym-strx i)) ;; n_strx
                    (nbuf-u8!  out (vector-ref rec 3))      ;; n_type
                    (nbuf-u8!  out (vector-ref rec 1))      ;; n_sect
                    (nbuf-u16! out 0)                       ;; n_desc
                    (nbuf-u64! out (vector-ref rec 2))      ;; n_value
                    (loop (cdr xs) (+ i 1)))))

            ;; --- String Table ---
            (nbuf-zeros! out (- stroff (nbuf-len out)))
            (nbuf-bytes! out (nbuf->u8vector strtab))

            (nbuf->u8vector out)))))))

(define (nobj-write-macho64! o path #!optional (minos MACOS-MINOS-DEFAULT))
  (let ((bytes (nobj->macho64-u8vector o minos)))
    (call-with-output-file path
      (lambda (p)
        (write-subu8vector bytes 0 (u8vector-length bytes) p)))))
