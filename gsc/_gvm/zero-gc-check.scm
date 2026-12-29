;;;----------------------------------------------------------------------------
;;
;; Compile-time static zero-GC allocation verifier (`(declare (zero-gc))`)
;;
;; Audits every statically reachable GVM basic block (both hot paths and
;; cold/error branches) of procedures declared `(declare (zero-gc))`, proving
;; at compile time that no reachable path performs heap allocation, closure
;; capture, rest/keyword parameter allocation, opaque C-procedure execution,
;; indirect/unverified calls, or enclave-blocking I/O.
;;
;; Works jointly with the C-backend exact heap-reservation gate
;; (`targ-proc-zero-gc-allocated?` in `_t-c-2/gvm-proc-header.scm`), which
;; additionally rejects escaping boxed flonums (`F64BOX`) and any hidden
;; backend `targ-heap-reserve` (`space > 0`) while admitting unboxed
;; register-local floating-point arithmetic with zero false positives.

(define (zero-gc-str-member? str lst)
  (let loop ((l lst))
    (if (pair? l)
        (if (string=? str (car l))
            #t
            (loop (cdr l)))
        #f)))

;; Closed allowlist of GVM `apply` primitives proven to allocate 0 heap bytes
;; (unboxed flonum primitives are admitted here and audited for escaping boxing
;; by the backend heap-reservation gate `targ-proc-zero-gc-allocated?`).
(define zero-gc-safe-apply-prims
  '(;; Low-level type / subtype inspection
    "##type" "##type-cast" "##subtype" "##subtype-set!"
    "##identity" "##void" "##mem-allocated?" "##subtyped?"
    ;; Immediate & type predicates
    "##not" "##boolean?" "##null?" "##false-or-null?" "##false-or-void?"
    "##unbound?" "##eq?" "##possibly-eqv?" "##possibly-equal?" "##eof-object?"
    "##fixnum?" "##fixnums?" "##pair?" "##vector?" "##ratnum?" "##cpxnum?"
    "##structure?" "##box?" "##values?" "##symbol?" "##keyword?" "##frame?"
    "##continuation?" "##promise?" "##will?" "##procedure?" "##subprocedure?"
    "##closure?" "##return?" "##foreign?" "##string?"
    "##s8vector?" "##u8vector?" "##s16vector?" "##u16vector?"
    "##s32vector?" "##u32vector?" "##s64vector?" "##u64vector?"
    "##f32vector?" "##f64vector?" "##flonum?" "##flonums?"
    "##bignum?" "##char?" "##special?"
    ;; Fixnum arithmetic, bitwise, and comparison operations (0 heap alloc)
    "##fx+" "##fx-" "##fx*" "##fxquotient" "##fxremainder" "##fxmodulo"
    "##fx+?" "##fx-?" "##fx*?"
    "##fxwrap+" "##fxwrap-" "##fxwrap*"
    "##fxwrapquotient" "##fxwrapabs"
    "##fxwraparithmetic-shift" "##fxwraparithmetic-shift-left"
    "##fxwraplogical-shift-right"
    "##fxarithmetic-shift" "##fxarithmetic-shift-left"
    "##fxarithmetic-shift-right" "##fxarithmetic-shift-left?"
    "##fxand" "##fxior" "##fxxor" "##fxnot" "##fxif"
    "##fxbit-count" "##fxlength" "##fxfirst-set-bit" "##fxbit-set?"
    "##fx=" "##fx<" "##fx<=" "##fx>" "##fx>="
    "##fxzero?" "##fxpositive?" "##fxnegative?" "##fxeven?" "##fxodd?"
    "##fxmin" "##fxmax" "##fxabs"
    ;; Character operations (immediate)
    "##char=?" "##char<?" "##char<=?" "##char>?" "##char>=?"
    "##char->integer" "##integer->char"
    ;; Unboxed flonum arithmetic & comparisons (escaping boxes caught by Stage B)
    "##fl+" "##fl-" "##fl*" "##fl/" "##flabs" "##flmin" "##flmax"
    "##flfloor" "##flceiling" "##fltruncate" "##flround"
    "##flsqrt" "##flsquare" "##flsin" "##flcos" "##fltan"
    "##flasin" "##flacos" "##flatan" "##flexp" "##fllog" "##flexpt"
    "##fl=" "##fl<" "##fl<=" "##fl>" "##fl>="
    "##flzero?" "##flpositive?" "##flnegative?" "##flnan?"
    "##flfinite?" "##flinfinite?" "##fleven?" "##flodd?" "##flinteger?"
    "##fixnum->flonum" "##flonum->fixnum" "##flcopy-sign"
    ;; Non-allocating container accessors and mutators
    ;; (bignum-capable s32/u32/s64/u64-vector-ref are intentionally excluded;
    ;;  use the *-ref-fixnum variants instead)
    "##car" "##cdr" "##set-car!" "##set-cdr!"
    "##unbox" "##set-box!"
    "##vector-length" "##vector-ref" "##vector-set!" "##vector-cas!"
    "##values-length" "##values-ref" "##values-set!"
    "##string-length" "##string-ref" "##string-set!"
    "##s8vector-length" "##s8vector-ref" "##s8vector-set!"
    "##u8vector-length" "##u8vector-ref" "##u8vector-set!"
    "##s16vector-length" "##s16vector-ref" "##s16vector-set!"
    "##u16vector-length" "##u16vector-ref" "##u16vector-set!"
    "##s32vector-length" "##s32vector-ref-fixnum" "##s32vector-set!"
    "##u32vector-length" "##u32vector-ref-fixnum" "##u32vector-set!"
    "##s64vector-length" "##s64vector-ref-fixnum" "##s64vector-set!"
    "##u64vector-length" "##u64vector-ref-fixnum" "##u64vector-set!"
    "##f32vector-length" "##f32vector-ref" "##f32vector-set!"
    "##f64vector-length" "##f64vector-ref" "##f64vector-set!"))

;; Closed allowlist of runtime primitives safe to call via GVM `jump` from
;; `(declare (zero-gc))` procedures (proven zero heap allocation AND safe
;; inside STW-decoupled enclaves; constructors, stats, and blocking FD I/O
;; are intentionally excluded).
(define zero-gc-safe-callee-names
  '(;; SPSC off-heap ring
    "##zero-gc-ring-capacity"
    "##zero-gc-ring-count"
    "##zero-gc-ring-try-push-fixnum!"
    "##zero-gc-ring-try-pop-fixnum!"
    "##zero-gc-ring-try-push-f64!"
    "##zero-gc-ring-try-pop-f64!"
    "##zero-gc-ring-try-push-s64!"
    "##zero-gc-ring-try-pop-s64!"
    "##zero-gc-ring-try-push-u8!"
    "##zero-gc-ring-try-pop-u8!"
    "##zero-gc-ring-wait-nonempty!"
    "##zero-gc-ring-wait-nonempty-raw!"
    "##zero-gc-ring-wake!"
    ;; Batched MPSC off-heap ring
    "##zero-gc-mpsc-capacity"
    "##zero-gc-mpsc-count"
    "##zero-gc-mpsc-try-push-fixnum!"
    "##zero-gc-mpsc-try-pop-fixnum!"
    "##zero-gc-mpsc-try-push-f64!"
    "##zero-gc-mpsc-try-pop-f64!"
    "##zero-gc-mpsc-try-push-s64!"
    "##zero-gc-mpsc-try-pop-s64!"
    "##zero-gc-mpsc-try-push-u8!"
    "##zero-gc-mpsc-try-pop-u8!"
    "##zero-gc-mpsc-try-push-f64-batch!"
    "##zero-gc-mpsc-try-pop-f64-batch!"
    "##zero-gc-mpsc-try-push-s64-batch!"
    "##zero-gc-mpsc-try-pop-s64-batch!"
    "##zero-gc-mpsc-wait-nonempty!"
    "##zero-gc-mpsc-wait-nonempty-raw!"
    "##zero-gc-mpsc-wake!"
    ;; Wait-free 1-to-N SPMC broadcast
    "##zero-gc-broadcast?"
    "##zero-gc-broadcast-capacity"
    "##zero-gc-broadcast-slot-bytes"
    "##zero-gc-broadcast-write-seq"
    "##zero-gc-broadcast-cursor-attach!"
    "##zero-gc-broadcast-publish-fixnum!"
    "##zero-gc-broadcast-try-read-fixnum!"
    "##zero-gc-broadcast-publish-f64!"
    "##zero-gc-broadcast-try-read-f64!"
    "##zero-gc-broadcast-publish-s64!"
    "##zero-gc-broadcast-try-read-s64!"
    "##zero-gc-broadcast-publish-f64-batch!"
    "##zero-gc-broadcast-try-read-f64-batch!"
    "##zero-gc-broadcast-publish-s64-batch!"
    "##zero-gc-broadcast-try-read-s64-batch!"
    "##zero-gc-broadcast-publish-u8!"
    "##zero-gc-broadcast-try-read-u8!"
    "##zero-gc-broadcast-wait!"
    "##zero-gc-broadcast-wait-check"
    "##zero-gc-broadcast-wake-all!"
    ;; Sharded lock-free off-heap slab pool + non-blocking FD/IOV I/O
    "##zero-gc-slab?"
    "##zero-gc-slab-capacity"
    "##zero-gc-slab-slot-bytes"
    "##zero-gc-slab-in-use"
    "##zero-gc-slab-shard-count"
    "##zero-gc-slab-alloc!"
    "##zero-gc-slab-retain!"
    "##zero-gc-slab-release!"
    "##zero-gc-slab-handle-valid?"
    "##zero-gc-slab-handle-refcnt"
    "##zero-gc-slab-payload-len"
    "##zero-gc-slab-set-payload-len!"
    "##zero-gc-slab-fixnum-ref"
    "##zero-gc-slab-fixnum-set!"
    "##zero-gc-slab-u8-ref"
    "##zero-gc-slab-u8-set!"
    "##zero-gc-slab-read-u8!"
    "##zero-gc-slab-write-u8!"
    "##zero-gc-slab-read-s64!"
    "##zero-gc-slab-write-s64!"
    "##zero-gc-slab-read-f64!"
    "##zero-gc-slab-write-f64!"
    "##zero-gc-slab-fd-try-read!"
    "##zero-gc-slab-fd-try-write!"
    "##zero-gc-slab-fd-try-readv!"
    "##zero-gc-slab-fd-try-writev!"
    ;; Monotonic clock & off-heap kqueue/epoll enclave reactor
    "##zero-gc-monotonic-ns"
    "##zero-gc-poller?"
    "##zero-gc-poller-close!"
    "##zero-gc-poller-add!"
    "##zero-gc-poller-mod!"
    "##zero-gc-poller-del!"
    "##zero-gc-poller-wake!"
    "##zero-gc-poller-try-poll!"
    "##zero-gc-poller-wait-raw!"
    "##zero-gc-poller-wait!"
    "##zero-gc-shm-ring-required-bytes"
    "##zero-gc-shm-ring-try-push-u8!"
    "##zero-gc-shm-ring-try-pop-u8!"
    "##zero-gc-shm-broadcast-required-bytes"
    "##zero-gc-shm-broadcast-publish-u8!"
    "##zero-gc-shm-broadcast-try-read-u8!"
    "##zero-gc-shm-broadcast-publish-f64!"
    "##zero-gc-shm-broadcast-try-read-f64!"
    "##zero-gc-shm-broadcast-publish-f32!"
    "##zero-gc-shm-broadcast-try-read-f32!"
    "##zero-gc-shm-broadcast-publish-s64!"
    "##zero-gc-shm-broadcast-try-read-s64!"
    "##zero-gc-shm-broadcast-publish-u64!"
    "##zero-gc-shm-broadcast-try-read-u64!"
    "##zero-gc-shm-slab-required-bytes"
    "##zero-gc-shm-slab-alloc!"
    "##zero-gc-shm-slab-retain!"
    "##zero-gc-shm-slab-release!"
    "##zero-gc-shm-slab-write-u8!"
    "##zero-gc-shm-slab-read-u8!"
    "##zero-gc-shm-slab-write-f64!"
    "##zero-gc-shm-slab-read-f64!"
    "##zero-gc-shm-slab-write-f32!"
    "##zero-gc-shm-slab-read-f32!"
    "##zero-gc-shm-slab-write-s64!"
    "##zero-gc-shm-slab-read-s64!"
    "##zero-gc-shm-slab-write-u64!"
    "##zero-gc-shm-slab-read-u64!"
    "##zero-gc-shm-slab-span-bind!"
    "##zero-gc-shm-ring-reserve-span!"
    "##zero-gc-shm-ring-commit-span!"
    "##zero-gc-shm-ring-peek-span!"
    "##zero-gc-shm-ring-release-span!"
    "##zero-gc-shm-view-detach!"
    "##zero-gc-shm-view-active-pins"
    "##zero-gc-shm-view-detached?"
    ;; Enclave status query
    "##zero-gc-region-last-violation"))

(define (zero-gc-safe-apply-prim? name)
  (zero-gc-str-member? name zero-gc-safe-apply-prims))

(define (zero-gc-safe-callee-name? name)
  (zero-gc-str-member? name zero-gc-safe-callee-names))

(define (zero-gc-instr-loc instr)
  (let ((node (comment-get (gvm-instr-comment instr) 'node)))
    (and node (node-source node))))

(define (zero-gc-bb-entry-declared? bb)
  (let ((lbl-instr (bb-label-instr bb)))
    (and (eq? (label-type lbl-instr) 'entry)
         (let ((node (comment-get (gvm-instr-comment lbl-instr) 'node)))
           (and node
                (prc? node)
                (zero-gc? (node-env node)))))))

(define (zero-gc-bb-outgoing-lbls bb)
  (let ((branch (bb-branch-instr bb)))
    (if (null? branch)
        '()
        (case (gvm-instr-type branch)
          ((ifjump)
           (list (ifjump-true branch) (ifjump-false branch)))
          ((switch)
           (cons (switch-default branch)
                 (map switch-case-lbl (switch-cases branch))))
          ((jump)
           (let* ((opnd (jump-opnd branch))
                  (ret (jump-ret branch))
                  (lbls (if (lbl? opnd) (list (lbl-num opnd)) '())))
             (if ret (cons ret lbls) lbls)))
          (else '())))))

(define (zero-gc-mark-reachable-bbs! bbs root-bbs)
  (let loop ((worklist root-bbs))
    (if (pair? worklist)
        (let ((bb (car worklist))
              (rest (cdr worklist)))
          (if (or (not bb) (bb-zero-gc? bb))
              (loop rest)
              (begin
                (bb-zero-gc?-set! bb #t)
                (let add-edges ((lbls (zero-gc-bb-outgoing-lbls bb))
                                (wl rest))
                  (if (pair? lbls)
                      (let ((target (lbl-num->bb (car lbls) bbs)))
                        (add-edges (cdr lbls)
                                   (if (and target (not (bb-zero-gc? target)))
                                       (cons target wl)
                                       wl)))
                      (loop wl)))))))))

(define *zero-gc-verified-exports* '())
(define *zero-gc-required-externs* '())

(define (zero-gc-reset-module-witnesses!)
  (set! *zero-gc-verified-exports* '())
  (set! *zero-gc-required-externs* '()))

(define (zero-gc-record-verified-export! pname)
  (if (not (zero-gc-str-member? pname *zero-gc-verified-exports*))
      (set! *zero-gc-verified-exports* (cons pname *zero-gc-verified-exports*))))

(define (zero-gc-record-required-extern! gname)
  (if (not (zero-gc-str-member? gname *zero-gc-required-externs*))
      (set! *zero-gc-required-externs* (cons gname *zero-gc-required-externs*))))

(define (zero-gc-instr-env instr)
  (let ((node (comment-get (gvm-instr-comment instr) 'node)))
    (and node (node-env node))))

(define (zero-gc-sig-boxed-bridge-return? sig)
  (and (pair? sig)
       (or (memq (cdr sig) '(f64 f32 s64 u64))
           (and (pair? (cdr sig))
                (memq (car (cdr sig)) '(values struct)))
           (let loop ((ps (car sig)))
             (and (pair? ps)
                  (or (and (pair? (car ps))
                           (memq (car (car ps)) '(struct struct-ref struct-slice)))
                      (loop (cdr ps))))))))

(define (zero-gc-lookup-local-sig name local-zgc-sigs)
  (let loop ((lst local-zgc-sigs))
    (cond ((null? lst) #f)
          ((string=? name (caar lst)) (cdar lst))
          (else (loop (cdr lst))))))

(define (zero-gc-check-instr proc-name proc-env local-zgc-names local-zgc-sigs instr)
  (case (gvm-instr-type instr)

    ((label)
     (if (and (eq? (label-type instr) 'entry)
              (or (label-entry-rest? instr)
                  (label-entry-keys instr)))
         (compiler-user-error
           (zero-gc-instr-loc instr)
           "zero-gc procedure cannot use rest or keyword parameters:"
           proc-name)))

    ((close)
     (compiler-user-error
       (zero-gc-instr-loc instr)
       "zero-gc procedure cannot allocate a heap closure:"
       proc-name))

    ((apply)
     (let* ((prim (apply-prim instr))
            (prim-name (proc-obj-name prim)))
       (if (not (zero-gc-safe-apply-prim? prim-name))
           (compiler-user-error
             (zero-gc-instr-loc instr)
             "zero-gc procedure cannot invoke allocating or unverified primitive:"
             prim-name
             "in"
             proc-name))))

    ((jump)
     (if (jump-nb-args instr)
         (let ((opnd (jump-opnd instr)))
           (cond ((lbl? opnd)
                  #f) ;; internal local label jump (loop / local tail call)
                 ((and (obj? opnd) (proc-obj? (obj-val opnd)))
                  (let* ((callee (obj-val opnd))
                         (csig (proc-obj-zero-gc-sig callee)))
                    (if (not (or (proc-obj-zero-gc? callee)
                                 (zero-gc-safe-callee-name? (proc-obj-name callee))))
                        (compiler-user-error
                          (zero-gc-instr-loc instr)
                          "zero-gc procedure cannot call non-zero-gc procedure:"
                          (proc-obj-name callee)
                          "from"
                          proc-name))
                    (if (zero-gc-sig-boxed-bridge-return? csig)
                        (compiler-user-error
                          (zero-gc-instr-loc instr)
                          "zero-gc procedure cannot call zero-gc-sig across Scheme-C bridge with heap-boxed return type:"
                          (cdr csig)
                          "calling"
                          (proc-obj-name callee)
                          "from"
                          proc-name))))
                 ((glo? opnd)
                  (let* ((gsym (glo-name opnd))
                         (gname (symbol->string gsym))
                         (ienv (zero-gc-instr-env instr))
                         (csig (or (zero-gc-lookup-local-sig gname local-zgc-sigs)
                                   (and ienv (zero-gc-sig ienv gsym))
                                   (and proc-env (zero-gc-sig proc-env gsym)))))
                    (if (zero-gc-sig-boxed-bridge-return? csig)
                        (compiler-user-error
                          (zero-gc-instr-loc instr)
                          "zero-gc procedure cannot call zero-gc-sig across Scheme-C bridge with heap-boxed return type:"
                          (cdr csig)
                          "calling"
                          gname
                          "from"
                          proc-name))
                    (cond ((zero-gc-safe-callee-name? gname)
                           #f)
                          ((zero-gc-str-member? gname local-zgc-names)
                           #f)
                          ((or (and ienv (zero-gc-extern? ienv gsym))
                               (and proc-env (zero-gc-extern? proc-env gsym)))
                           (zero-gc-record-required-extern! gname))
                          (else
                           (compiler-user-error
                             (zero-gc-instr-loc instr)
                             "zero-gc procedure cannot call unverified global procedure:"
                             gname
                             "from"
                             proc-name)))))
                 (else
                  (compiler-user-error
                    (zero-gc-instr-loc instr)
                    "zero-gc procedure cannot perform indirect call in:"
                    proc-name))))))

    ((copy ifjump switch)
     #f)

    (else
     (compiler-user-error
       (zero-gc-instr-loc instr)
       "zero-gc procedure contains unsupported GVM instruction in:"
       proc-name))))

(define (zero-gc-verify-proc! proc local-zgc-names local-zgc-sigs)
  (let ((code (proc-obj-code proc))
        (proc-name (proc-obj-name proc)))
    (cond ((proc-obj-zero-gc-sig proc)
           #f) ;; Strictly verified & compiled directly by `zero-gc-c99-compile-def!`
          ((bbs? code)
           (let ((roots '())
                 (proc-env #f))
             (if (proc-obj-zero-gc? proc)
                 (bbs-for-each-bb
                   (lambda (bb)
                     (if (not proc-env)
                         (let ((lbl (bb-label-instr bb)))
                           (if (eq? (label-type lbl) 'entry)
                               (set! proc-env (zero-gc-instr-env lbl)))))
                     (set! roots (cons bb roots)))
                   code)
                 (bbs-for-each-bb
                   (lambda (bb)
                     (if (zero-gc-bb-entry-declared? bb)
                         (begin
                           (if (not proc-env)
                               (set! proc-env (zero-gc-instr-env (bb-label-instr bb))))
                           (set! roots (cons bb roots)))))
                   code))
             (if (pair? roots)
                 (begin
                   (zero-gc-mark-reachable-bbs! code roots)
                   (bbs-for-each-bb
                     (lambda (bb)
                       (if (bb-zero-gc? bb)
                           (begin
                             (zero-gc-check-instr proc-name proc-env local-zgc-names local-zgc-sigs (bb-label-instr bb))
                             (for-each
                               (lambda (ins)
                                 (zero-gc-check-instr proc-name proc-env local-zgc-names local-zgc-sigs ins))
                               (bb-non-branch-instrs bb))
                             (if (not (null? (bb-branch-instr bb)))
                                 (zero-gc-check-instr proc-name proc-env local-zgc-names local-zgc-sigs (bb-branch-instr bb))))))
                     code)))))
          ((proc-obj-zero-gc? proc)
           (compiler-user-error
             #f
             "zero-gc procedure cannot be an opaque C procedure:"
             proc-name)))))

(define (zero-gc-verify-procs! procs)
  (zero-gc-reset-module-witnesses!)
  (let ((local-zgc-names '())
        (local-zgc-sigs '()))
    (for-each
      (lambda (p)
        (if (proc-obj-zero-gc? p)
            (set! local-zgc-names (cons (proc-obj-name p) local-zgc-names)))
        (let ((s (proc-obj-zero-gc-sig p)))
          (if s
              (set! local-zgc-sigs (cons (cons (proc-obj-name p) s) local-zgc-sigs)))))
      procs)
    (for-each
      (lambda (p)
        (zero-gc-verify-proc! p local-zgc-names local-zgc-sigs))
      procs))
  procs)
