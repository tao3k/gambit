(define (cpu-dump targ
                  procs
                  output
                  c-intf
                  module-descr
                  linker-name
                  sem-changing-options
                  sem-preserving-options
                  info-port)

  (if info-port
      (virtual.dump-gvm procs info-port))

  (let ((cgc ((get-make-cgc-fun targ)))) ; XXX
    (codegen-context-target-set! cgc targ) ; XXX
    (encode-procs cgc procs) ; XXX
    (cpu-compile output linker-name info-port cgc)
    (lambda () output)))

;;-----------------------------------------------------------------------------

(define (cpu-compile output linker-name info-port cgc)
  (let ((code (asm-assemble-to-u8vector cgc))
        (fixup-locs (codegen-context-fixup-locs->vector cgc))
        (fixup-objs (codegen-context-fixup-objs->vector cgc)))

    (if info-port
        (asm-display-listing cgc info-port #t))

    ;; The compiler creates an object file using the C backend.
    ;; When loaded, it will execute the assembly code.
    (compile-file-to-target "cpu.scm"
                            options: `((linker-name ,linker-name))
                            output: output
                            expression: `((##machine-code-fixup
                                           ,code
                                           ,fixup-locs
                                           ,fixup-objs)))))

;;-----------------------------------------------------------------------------

(target-add (x86-32-target))
(target-add (x86-64-target))
(target-add (arm-target))
(target-add (riscv-32-target))
(target-add (riscv-64-target))

;;=============================================================================
