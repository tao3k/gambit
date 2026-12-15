
(define (make-codegen-context)
  (let ((cgc (make-vector (+ (asm-code-block-size) 16) 'codegen-context)))
    (codegen-context-listing-format-set!             cgc #f)
    (codegen-context-arch-set!                       cgc #f)

    (codegen-context-target-set!                     cgc #f)

    (codegen-context-fixup-locs-set!                 cgc '())
    (codegen-context-fixup-objs-set!                 cgc (make-table 'test: eq?))

    (codegen-context-current-proc-set!               cgc #f)
    (codegen-context-current-code-set!               cgc #f)
    (codegen-context-frame-set!                      cgc #f)
    (codegen-context-nargs-set!                      cgc #f)
    (codegen-context-delayed-actions-set!             cgc '())
    (codegen-context-label-struct-position-set!      cgc #f)

    (codegen-context-registers-status-set!           cgc #f)
    (codegen-context-memory-allocated-set!           cgc 0)

    (codegen-context-primitive-labels-table-set!     cgc (make-table 'test: equal?))
    (codegen-context-proc-labels-table-set!          cgc (make-table 'test: equal?))
    (codegen-context-other-labels-table-set!         cgc (make-table 'test: equal?))

    cgc))

;; Instruction encoding

(define (codegen-context-listing-format cgc)
  (vector-ref cgc (+ (asm-code-block-size) 0)))

(define (codegen-context-listing-format-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 0) x))

(define (codegen-context-arch cgc)
  (vector-ref cgc (+ (asm-code-block-size) 1)))

(define (codegen-context-arch-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 1) x))

;; Target

(define (codegen-context-target cgc)
  (vector-ref cgc (+ (asm-code-block-size) 2)))

(define (codegen-context-target-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 2) x))

;; Loader values

(define (codegen-context-fixup-locs cgc)
  (vector-ref cgc (+ (asm-code-block-size) 3)))

(define (codegen-context-fixup-locs-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 3) x))

(define (codegen-context-fixup-objs cgc)
  (vector-ref cgc (+ (asm-code-block-size) 4)))

(define (codegen-context-fixup-objs-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 4) x))

;; Execution context

(define (codegen-context-current-proc cgc)
  (vector-ref cgc (+ (asm-code-block-size) 5)))

(define (codegen-context-current-proc-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 5) x))

(define (codegen-context-current-code cgc)
  (vector-ref cgc (+ (asm-code-block-size) 6)))

(define (codegen-context-current-code-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 6) x))

(define (codegen-context-frame cgc)
  (vector-ref cgc (+ (asm-code-block-size) 7)))

(define (codegen-context-frame-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 7) x))

(define (codegen-context-nargs cgc)
  (vector-ref cgc (+ (asm-code-block-size) 8)))

(define (codegen-context-nargs-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 8) x))

(define (codegen-context-delayed-actions cgc)
  (vector-ref cgc (+ (asm-code-block-size) 9)))

(define (codegen-context-delayed-actions-set! cgc x)
  (vector-set! cgc (+ (asm-code-block-size) 9) x))

