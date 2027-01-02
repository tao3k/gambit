;;;============================================================================
;;; File: "_t-native/elf64.scm"
;;; Minimal, ld/lld/mold-clean relocatable ELF64 (.o) writer supporting both
;;; AArch64 (EM_AARCH64) and x86-64 (EM_X86_64).
;;;============================================================================

;; ELF64 header & machine constants
(define ELF-CLASS-64         2)
(define ELF-DATA-2LSB        1)
(define ELF-EV-CURRENT       1)
(define ELF-OSABI-NONE       0)
(define ELF-ET-REL           1)
(define ELF-EM-X86-64       62)
(define ELF-EM-AARCH64     183)

;; Section types
(define SHT-NULL             0)
(define SHT-PROGBITS         1)
(define SHT-SYMTAB           2)
(define SHT-STRTAB           3)
(define SHT-RELA             4)
(define SHT-NOBITS           8)

;; Section flags
(define SHF-WRITE            1)
(define SHF-ALLOC            2)
(define SHF-EXECINSTR        4)
(define SHF-MERGE           16)
(define SHF-STRINGS         32)
(define SHF-INFO-LINK       64)

;; Symbol bindings & types
(define STB-LOCAL            0)
(define STB-GLOBAL           1)
(define STT-NOTYPE           0)
(define STT-OBJECT           1)
(define STT-FUNC             2)
(define STV-DEFAULT          0)

;; AArch64 ELF64 relocation types
(define R-AARCH64-ABS64               257)
(define R-AARCH64-ADR-PREL-PG-HI21    275)
(define R-AARCH64-ADD-ABS-LO12-NC     277)
(define R-AARCH64-JUMP26              282)
(define R-AARCH64-CALL26              283)
(define R-AARCH64-LDST64-ABS-LO12-NC  286)
(define R-AARCH64-ADR-GOT-PAGE        311)
(define R-AARCH64-LD64-GOT-LO12-NC    312)

;; x86-64 ELF64 relocation types
(define R-X86-64-64                     1)
(define R-X86-64-PC32                   2)
(define R-X86-64-PLT32                  4)
(define R-X86-64-REX-GOTPCRELX         42)

(define (elf64-reloc-spec arch kind)
  ;; Returns (values r-type default-addend)
  (case arch
    ((arm64)
     (case kind
       ((abs64)         (values R-AARCH64-ABS64 0))
       ((jump26)        (values R-AARCH64-JUMP26 0))
       ((call26)        (values R-AARCH64-CALL26 0))
       ((page21)        (values R-AARCH64-ADR-PREL-PG-HI21 0))
       ((pageoff12-add) (values R-AARCH64-ADD-ABS-LO12-NC 0))
       ((pageoff12-ldr64) (values R-AARCH64-LDST64-ABS-LO12-NC 0))
       ((got-page21)    (values R-AARCH64-ADR-GOT-PAGE 0))
       ((got-pageoff12) (values R-AARCH64-LD64-GOT-LO12-NC 0))
       (else (error "elf64-reloc-spec: unknown arm64 relocation kind" kind))))
    ((x86-64)
     (case kind
       ((abs64)        (values R-X86-64-64 0))
       ((x64-pc32)     (values R-X86-64-PC32 -4))
       ((x64-branch32) (values R-X86-64-PLT32 -4))
       ((x64-gotpcrel) (values R-X86-64-REX-GOTPCRELX -4))
       (else (error "elf64-reloc-spec: unknown x86-64 relocation kind" kind))))
    (else (error "elf64-reloc-spec: unsupported arch" arch))))

(define (elf64-emit-shdr! out name-off type flags addr foff size link info align entsize)
  (nbuf-u32! out name-off)
  (nbuf-u32! out type)
  (nbuf-u64! out flags)
  (nbuf-u64! out addr)
  (nbuf-u64! out foff)
  (nbuf-u64! out size)
  (nbuf-u32! out link)
  (nbuf-u32! out info)
  (nbuf-u64! out align)
  (nbuf-u64! out entsize))

(define (elf64-emit-sym! out name-off bind type shndx val size)
  (nbuf-u32! out name-off)
  (nbuf-u8!  out (bitwise-ior (arithmetic-shift bind 4) (bitwise-and type 15)))
  (nbuf-u8!  out STV-DEFAULT)
  (nbuf-u16! out shndx)
  (nbuf-u64! out val)
  (nbuf-u64! out size))

;; Emit a complete little-endian ELF64 relocatable .o file to a u8vector.
;; Caller must resolve local text fixups before calling this procedure.
(define (nobj->elf64-u8vector o arch)
  (let* ((e-machine  (case arch
                       ((arm64)  ELF-EM-AARCH64)
                       ((x86-64) ELF-EM-X86-64)
                       (else (error "nobj->elf64: unsupported arch" arch))))
         (text-align (if (eq? arch 'x86-64) 16 4))
         (shstrtab   (make-nbuf 256))
         (strtab     (make-nbuf 512))
         (sect-map   (make-table 'test: eq?))
         ;; Candidate content sections:
         ;;   (sym name type flags align entsize buf-or-#f size relocs)
         (raw-sects
           (list
             (list 'text ".text" SHT-PROGBITS
                   (bitwise-ior SHF-ALLOC SHF-EXECINSTR)
                   text-align 0
                   (nobj-text o) (nbuf-len (nobj-text o))
                   (reverse (nbuf-relocs (nobj-text o))))
             (list 'cstring ".rodata.str1.1" SHT-PROGBITS
                   (bitwise-ior SHF-ALLOC SHF-MERGE SHF-STRINGS)
                   1 1
                   (nobj-cstring o) (nbuf-len (nobj-cstring o)) '())
             (list 'const ".rodata" SHT-PROGBITS
                   SHF-ALLOC
                   8 0
                   (nobj-const o) (nbuf-len (nobj-const o))
                   (reverse (nbuf-relocs (nobj-const o))))
             (list 'data ".data" SHT-PROGBITS
                   (bitwise-ior SHF-WRITE SHF-ALLOC)
                   8 0
                   (nobj-data o) (nbuf-len (nobj-data o))
                   (reverse (nbuf-relocs (nobj-data o))))
             (list 'bss ".bss" SHT-NOBITS
                   (bitwise-ior SHF-WRITE SHF-ALLOC)
                   8 0
                   #f (nobj-bss-len o) '())))
         (sects
           (let loop ((xs raw-sects) (acc '()))
             (if (null? xs)
                 (reverse acc)
                 (let ((s (car xs)))
                   (if (or (eq? (car s) 'text) (> (list-ref s 7) 0))
                       (loop (cdr xs) (cons s acc))
                       (loop (cdr xs) acc)))))))
    ;; Leading NUL byte in both string tables.
    (nbuf-u8! shstrtab 0)
    (nbuf-u8! strtab 0)

    ;; 1. Assign 1-based section indices to content sections and build metadata.
    ;;    Each entry: (vector idx ssym name-off type flags align entsize
    ;;                        buf size relocs foff)
    (let ((sect-layouts '())
          (next-idx 1))
      (for-each
        (lambda (s)
          (let* ((ssym   (list-ref s 0))
                 (sname  (list-ref s 1))
                 (stype  (list-ref s 2))
                 (sflags (list-ref s 3))
                 (salign (list-ref s 4))
                 (sentsz (list-ref s 5))
                 (sbuf   (list-ref s 6))
                 (ssize  (list-ref s 7))
                 (srels  (list-ref s 8))
                 (noff   (nbuf-cstring! shstrtab sname))
                 (entry  (vector next-idx ssym noff stype sflags salign sentsz
                                 sbuf ssize srels 0)))
            (table-set! sect-map ssym entry)
            (set! sect-layouts (cons entry sect-layouts))
            (set! next-idx (+ next-idx 1))))
        sects)
      (set! sect-layouts (reverse sect-layouts))

      ;; Non-executable stack note section (.note.GNU-stack).
      (let* ((gnu-stack-idx  next-idx)
             (gnu-stack-noff (nbuf-cstring! shstrtab ".note.GNU-stack"))
             ;; Pre-assign RELA section indices for sections with relocations.
             (rela-layouts   '()))
        (set! next-idx (+ next-idx 1))
        (for-each
          (lambda (sl)
            (let ((rels (vector-ref sl 9)))
              (if (not (null? rels))
                  (let* ((ssym  (vector-ref sl 1))
                         (rname (case ssym
                                  ((text)  ".rela.text")
                                  ((const) ".rela.rodata")
                                  ((data)  ".rela.data")
                                  (else (error "elf64: unexpected reloc section" ssym))))
                         (noff  (nbuf-cstring! shstrtab rname))
                         ;; (vector rela-idx target-idx noff rels foff)
                         (rent  (vector next-idx (vector-ref sl 0) noff rels 0)))
                    (set! rela-layouts (cons rent rela-layouts))
                    (set! next-idx (+ next-idx 1))))))
          sect-layouts)
        (set! rela-layouts (reverse rela-layouts))

        (let* ((symtab-idx   next-idx)
               (symtab-noff  (nbuf-cstring! shstrtab ".symtab"))
               (strtab-idx   (+ symtab-idx 1))
               (strtab-noff  (nbuf-cstring! shstrtab ".strtab"))
               (shstrtab-idx (+ strtab-idx 1))
               (shstrtab-noff (nbuf-cstring! shstrtab ".shstrtab"))
               (nshdrs       (+ shstrtab-idx 1)))

          ;; 2. Build symbol table with ELF ordering:
          ;;    [STN_UNDEF, locals..., globals..., undefs...]
          (let* ((def-tbl   (make-table 'test: equal?))
                 (undef-tbl (make-table 'test: equal?))
                 (locals    '())
                 (globals   '())
                 (undefs    '()))
            (for-each
              (lambda (d)
                (let* ((name    (list-ref d 0))
                       (ssym    (list-ref d 1))
                       (off     (list-ref d 2))
                       (global? (list-ref d 3))
                       (sl      (table-ref sect-map ssym #f)))
                  (if (not sl)
                      (error "nobj->elf64: symbol in empty section" name ssym))
                  (let* ((shndx (vector-ref sl 0))
                         (stype (if (eq? ssym 'text) STT-FUNC STT-OBJECT))
                         (rec   (vector name
                                        (if global? STB-GLOBAL STB-LOCAL)
                                        stype shndx off)))
                    (table-set! def-tbl name rec)
                    (if global?
                        (set! globals (cons rec globals))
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
                          (let ((rec (vector sym-name STB-GLOBAL STT-NOTYPE 0 0)))
                            (table-set! undef-tbl sym-name rec)
                            (set! undefs (cons rec undefs))))))
                  (vector-ref sl 9)))
              sect-layouts)

            (set! locals  (reverse locals))
            (set! globals (reverse globals))
            (set! undefs  (reverse undefs))

            (let* ((all-syms     (append locals globals undefs))
                   (first-global (+ 1 (length locals)))
                   (nsyms        (+ 1 (length all-syms)))
                   (sym-idx-tbl  (make-table 'test: equal?))
                   (sym-strx     (make-vector nsyms 0)))
              ;; ELF C symbols carry NO leading '_'.
              (let loop ((xs all-syms) (i 1))
                (if (not (null? xs))
                    (let* ((rec  (car xs))
                           (name (vector-ref rec 0))
                           (strx (nbuf-cstring! strtab name)))
                      (table-set! sym-idx-tbl name i)
                      (vector-set! sym-strx i strx)
                      (loop (cdr xs) (+ i 1)))))

              ;; 3. Lay out file offsets:
              ;;    Ehdr (64) -> content sections -> RELA -> .symtab -> .strtab -> .shstrtab -> Shdrs
              (let ((fcur 64))
                (for-each
                  (lambda (sl)
                    (let ((stype  (vector-ref sl 3))
                          (salign (vector-ref sl 5))
                          (ssize  (vector-ref sl 8)))
                      (if (= stype SHT-NOBITS)
                          (vector-set! sl 10 fcur)
                          (begin
                            (set! fcur (nobj-align-up fcur salign))
                            (vector-set! sl 10 fcur)
                            (set! fcur (+ fcur ssize))))))
                  sect-layouts)

                (let ((gnu-stack-foff fcur))
                  (for-each
                    (lambda (rl)
                      (set! fcur (nobj-align-up fcur 8))
                      (vector-set! rl 4 fcur)
                      (set! fcur (+ fcur (* 24 (length (vector-ref rl 3))))))
                    rela-layouts)

                  (set! fcur (nobj-align-up fcur 8))
                  (let* ((symtab-foff   fcur)
                         (symtab-size   (* 24 nsyms))
                         (strtab-foff   (+ symtab-foff symtab-size))
                         (strtab-size   (nbuf-len strtab))
                         (shstrtab-foff (+ strtab-foff strtab-size))
                         (shstrtab-size (nbuf-len shstrtab))
                         (shoff         (nobj-align-up (+ shstrtab-foff shstrtab-size) 8))
                         (total-size    (+ shoff (* 64 nshdrs)))
                         (out           (make-nbuf total-size)))

                    ;; --- ELF64 Header (64 bytes) ---
                    (nbuf-u8! out #x7f)
                    (nbuf-u8! out (char->integer #\E))
                    (nbuf-u8! out (char->integer #\L))
                    (nbuf-u8! out (char->integer #\F))
                    (nbuf-u8! out ELF-CLASS-64)
                    (nbuf-u8! out ELF-DATA-2LSB)
                    (nbuf-u8! out ELF-EV-CURRENT)
                    (nbuf-u8! out ELF-OSABI-NONE)
                    (nbuf-zeros! out 8)
                    (nbuf-u16! out ELF-ET-REL)
                    (nbuf-u16! out e-machine)
                    (nbuf-u32! out ELF-EV-CURRENT)
                    (nbuf-u64! out 0)             ;; e_entry
                    (nbuf-u64! out 0)             ;; e_phoff
                    (nbuf-u64! out shoff)         ;; e_shoff
                    (nbuf-u32! out 0)             ;; e_flags
                    (nbuf-u16! out 64)            ;; e_ehsize
                    (nbuf-u16! out 0)             ;; e_phentsize
                    (nbuf-u16! out 0)             ;; e_phnum
                    (nbuf-u16! out 64)            ;; e_shentsize
                    (nbuf-u16! out nshdrs)        ;; e_shnum
                    (nbuf-u16! out shstrtab-idx)  ;; e_shstrndx

                    ;; --- Content Section Payloads ---
                    (for-each
                      (lambda (sl)
                        (let ((sbuf (vector-ref sl 7))
                              (foff (vector-ref sl 10)))
                          (if sbuf
                              (begin
                                (nbuf-zeros! out (- foff (nbuf-len out)))
                                (nbuf-bytes! out (nbuf->u8vector sbuf))))))
                      sect-layouts)

                    ;; --- RELA Tables (Elf64_Rela: 24 bytes each) ---
                    (for-each
                      (lambda (rl)
                        (let ((rels (vector-ref rl 3))
                              (foff (vector-ref rl 4)))
                          (nbuf-zeros! out (- foff (nbuf-len out)))
                          (for-each
                            (lambda (rel)
                              (let* ((off      (list-ref rel 0))
                                     (kind     (list-ref rel 1))
                                     (sym-name (list-ref rel 2))
                                     (addend   (list-ref rel 3))
                                     (sidx     (table-ref sym-idx-tbl sym-name)))
                                (call-with-values
                                  (lambda () (elf64-reloc-spec arch kind))
                                  (lambda (rtype def-add)
                                    (nbuf-u64! out off)
                                    (nbuf-u64! out (bitwise-ior (arithmetic-shift sidx 32)
                                                                (bitwise-and rtype #xffffffff)))
                                    (nbuf-u64! out (+ addend def-add))))))
                            rels)))
                      rela-layouts)

                    ;; --- Symbol Table (.symtab: 24 bytes each) ---
                    (nbuf-zeros! out (- symtab-foff (nbuf-len out)))
                    (elf64-emit-sym! out 0 STB-LOCAL STT-NOTYPE 0 0 0) ;; STN_UNDEF
                    (let loop ((xs all-syms) (i 1))
                      (if (not (null? xs))
                          (let ((rec (car xs)))
                            (elf64-emit-sym! out
                                             (vector-ref sym-strx i)
                                             (vector-ref rec 1)
                                             (vector-ref rec 2)
                                             (vector-ref rec 3)
                                             (vector-ref rec 4)
                                             0)
                            (loop (cdr xs) (+ i 1)))))

                    ;; --- String Tables ---
                    (nbuf-zeros! out (- strtab-foff (nbuf-len out)))
                    (nbuf-bytes! out (nbuf->u8vector strtab))
                    (nbuf-zeros! out (- shstrtab-foff (nbuf-len out)))
                    (nbuf-bytes! out (nbuf->u8vector shstrtab))

                    ;; --- Section Header Table (64 bytes each) ---
                    (nbuf-zeros! out (- shoff (nbuf-len out)))
                    ;; 0: SHT_NULL
                    (elf64-emit-shdr! out 0 SHT-NULL 0 0 0 0 0 0 0 0)
                    ;; 1..K: content sections
                    (for-each
                      (lambda (sl)
                        (elf64-emit-shdr! out
                                          (vector-ref sl 2)
                                          (vector-ref sl 3)
                                          (vector-ref sl 4)
                                          0
                                          (vector-ref sl 10)
                                          (vector-ref sl 8)
                                          0 0
                                          (vector-ref sl 5)
                                          (vector-ref sl 6)))
                      sect-layouts)
                    ;; .note.GNU-stack
                    (elf64-emit-shdr! out gnu-stack-noff SHT-PROGBITS 0 0
                                      gnu-stack-foff 0 0 0 1 0)
                    ;; .rela.* sections
                    (for-each
                      (lambda (rl)
                        (elf64-emit-shdr! out
                                          (vector-ref rl 2)
                                          SHT-RELA
                                          SHF-INFO-LINK
                                          0
                                          (vector-ref rl 4)
                                          (* 24 (length (vector-ref rl 3)))
                                          symtab-idx
                                          (vector-ref rl 1)
                                          8 24))
                      rela-layouts)
                    ;; .symtab
                    (elf64-emit-shdr! out symtab-noff SHT-SYMTAB 0 0
                                      symtab-foff symtab-size
                                      strtab-idx first-global 8 24)
                    ;; .strtab
                    (elf64-emit-shdr! out strtab-noff SHT-STRTAB 0 0
                                      strtab-foff strtab-size 0 0 1 0)
                    ;; .shstrtab
                    (elf64-emit-shdr! out shstrtab-noff SHT-STRTAB 0 0
                                      shstrtab-foff shstrtab-size 0 0 1 0)

                    (nbuf->u8vector out)))))))))))

(define (nobj-write-elf64! o path arch)
  (let ((bytes (nobj->elf64-u8vector o arch)))
    (call-with-output-file path
      (lambda (p)
        (write-subu8vector bytes 0 (u8vector-length bytes) p)))))
