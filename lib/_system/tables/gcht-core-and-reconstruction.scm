(implement-library-type-invalid-hash-number-exception)

(define-prim (##raise-invalid-hash-number-exception proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   #f
   #f
   #f
   (lambda (procedure arguments dummy1 dummy2 dummy3)
     (macro-raise
      (macro-make-invalid-hash-number-exception
       procedure
       arguments)))))

(define-prim (##mem-allocated? obj))

(##define-macro (macro-gc-hash-table-make-minimal flags count)
  `(##gc-hash-table-make
    ,flags
    ,count
    0 ;; min-count
    3 ;; free = (- (macro-gc-hash-table-minimal-size)
      ;;           (macro-gc-hash-table-minimal-free))
    (macro-gc-hash-table-minimal-size)))

(##define-macro (macro-gc-hash-table-make flags count min-count free size)
  `(##gc-hash-table-make ,flags ,count ,min-count ,free ,size))

(define-prim (##gc-hash-table-make flags count min-count free size)
  (##declare (not interrupts-enabled))
  (let ((gcht (##c-code #<<end-of-code

___SCMOBJ flags;
___SCMOBJ count;
___SCMOBJ min_count;
___SCMOBJ free;
___SCMOBJ size;
___SIZE_TS i;
___SIZE_TS n;
___SCMOBJ result;
___POP_ARGS5(flags,count,min_count,free,size);
n = ___GCHASHTABLE_KEY0 + (___INT(size) << 1);
if (___INT(size) > ((___CAST(___WORD, ___LMASK>>(___LF+___LWS)) - ___GCHASHTABLE_KEY0) >> 1))
  result = ___FIX(___HEAP_OVERFLOW_ERR); /* requested object is too big! */
else
  {
    ___SIZE_TS words = n + 1;
    if (words > ___MSECTION_BIGGEST)
      {
        ___FRAME_STORE_RA(___R0)
        ___W_ALL
        result = ___EXT(___alloc_scmobj) (___ps, ___sWEAK, n<<___LWS);
        ___R_ALL
        ___SET_R0(___FRAME_FETCH_RA)
        if (!___FIXNUMP(result))
          ___still_obj_refcount_dec (result);
      }
    else
      {
        ___BOOL overflow = 0;
#ifdef ___GAMBIT_DEV_RESTORE_PROBE
        ___hp += ___dev_restore_census_provisional(___ps,___hp,(___SIZE_TS)words,"system-gchash-provisional");
#else
        ___hp += words;
#endif
        if (___hp > ___ps->heap_limit)
          {
            ___FRAME_STORE_RA(___R0)
            ___W_ALL
            overflow = ___heap_limit (___PSPNC) && ___garbage_collect (___PSP 0);
            ___R_ALL
            ___SET_R0(___FRAME_FETCH_RA)
          }
        else
          {
            ___hp -= words;
#ifdef ___GAMBIT_DEV_RESTORE_PROBE
            ___dev_restore_note_cursor(___ps,___hp);
#endif
          }
        if (overflow)
          result = ___FIX(___HEAP_OVERFLOW_ERR);
        else
          {
            result = ___SUBTYPED_FROM_START(___hp);
#ifdef ___GAMBIT_DEV_RESTORE_PROBE
            ___dev_restore_census_other(___ps,___hp,"system-gchash-header");
#endif
            ___SUBTYPED_HEADER_SET(result, ___MAKE_HD_WORDS(n, ___sWEAK));
#ifdef ___GAMBIT_DEV_RESTORE_PROBE
            ___hp += ___dev_restore_census_direct(___ps,___hp,(___SIZE_TS)words,"system-gchash-commit");
#else
            ___hp += words;
#endif
          }
      }
  }
if (!___FIXNUMP(result))
  {
    ___SCMOBJ *body = ___CAST(___SCMOBJ*, ___BODY_AS(result,___tSUBTYPED));

    body[___GCHASHTABLE_NEXT]      = ___FIX(0);
    body[___GCHASHTABLE_FLAGS]     = flags;
    body[___GCHASHTABLE_COUNT]     = count;
    body[___GCHASHTABLE_MIN_COUNT] = min_count;
    body[___GCHASHTABLE_FREE]      = free;

    for (i=___GCHASHTABLE_KEY0; i<n; i++)
      body[i] = ___UNUSED;
  }
___RESULT = result;
___PUSH_ARGS5(flags,count,min_count,free,size);

end-of-code
)))
    (if (##fixnum? gcht)
      (begin
        (##raise-heap-overflow-exception)
        (##gc-hash-table-make flags count min-count free size))
      gcht)))

(define-prim (##gc-hash-table-length gcht)
  ;;TODO: update to new gcht primitives
  (##structure-length gcht))

(define-prim (##gc-hash-table-field-ref gcht i)
  ;;TODO: update to new gcht primitives
  (##unchecked-structure-ref gcht i #f #f))

(define-prim (##gc-hash-table-field-set! gcht i val)
  ;;TODO: update to new gcht primitives
  (##unchecked-structure-set! gcht val i #f #f))

(##define-macro (macro-gc-hash-table-size gcht)
  `(##fxwraplogical-shift-right
    (##fx- (##gc-hash-table-length ,gcht) (macro-gc-hash-table-key0))
    1))

(##define-macro (macro-gc-hash-table-key-ref gcht i*2)
  `(##gc-hash-table-field-ref ,gcht (##fx+ ,i*2 (macro-gc-hash-table-key0))))
(##define-macro (macro-gc-hash-table-key-set! gcht i*2 x)
  `(##gc-hash-table-field-set! ,gcht (##fx+ ,i*2 (macro-gc-hash-table-key0)) ,x))

(##define-macro (macro-gc-hash-table-val-ref gcht i*2)
  `(##gc-hash-table-field-ref ,gcht (##fx+ ,i*2 (macro-gc-hash-table-val0))))
(##define-macro (macro-gc-hash-table-val-set! gcht i*2 x)
  `(##gc-hash-table-field-set! ,gcht (##fx+ ,i*2 (macro-gc-hash-table-val0)) ,x))

(define-prim (##gc-hash-table-ref gcht key))
(define-prim (##gc-hash-table-set! gcht key val))
(define-prim (##gc-hash-table-union! gcht key1 key2))
(define-prim (##gc-hash-table-find! gcht key1 key2))
(define-prim (##gc-hash-table-rehash! gcht-src gcht-dst))

(define-prim (##explode-gc-hash-table gcht)
  (##declare (not interrupts-enabled))
  (##dynamic-wind
   (lambda () (##gc-hash-table-cursor-pin! gcht))
   (lambda ()
     (##declare (not interrupts-enabled))
     (let ((len (##gc-hash-table-length gcht)))
       (let loop ((i (macro-gc-hash-table-key0))
                  (key-vals '()))
         (if (##fx< i len)
             (let ((key (##gc-hash-table-field-ref gcht i)))
               (if (and (##not (##eq? key (macro-unused-obj)))
                        (##not (##eq? key (macro-deleted-obj))))
                   (let ((val (##gc-hash-table-field-ref gcht (##fx+ i 1))))
                     (let ((new-key-vals (##cons (##cons key val) key-vals)))
                       (##declare (interrupts-enabled))
                       (loop (##fx+ i 2) new-key-vals)))
                   (let ()
                     (##declare (interrupts-enabled))
                     (loop (##fx+ i 2) key-vals))))
             (let ((size
                    (macro-gc-hash-table-size gcht))
                   (flags
                    (##fxand (macro-gc-hash-table-flags gcht) 255))
                   (count
                    (macro-gc-hash-table-count gcht))
                   (min-count
                    (macro-gc-hash-table-min-count gcht))
                   (free
                    (macro-gc-hash-table-free gcht)))
               (##declare (interrupts-enabled))
               (##vector size flags count min-count free key-vals))))))
   (lambda () (##gc-hash-table-cursor-unpin! gcht))))

(define-prim (##gc-hash-table-reconstruction-begin count min-count free size)
  ;; Both decoders may reach a safepoint between field stores. Until commit,
  ;; the construction owns strong references to every installed key/value,
  ;; independently of the final table's weak flags and index algorithm.
  (##gc-hash-table-make
   (macro-gc-hash-table-flag-mem-alloc-keys)
   count min-count free size))

(define-prim (##gc-hash-table-reconstruction-commit! gcht flags)
  (##declare (not interrupts-enabled))
  ;; Publish the final reference policy only after payload construction.
  ;; Decoded slot order still owes reconstruction to the semantic index owner.
  (macro-gc-hash-table-flags-set!
   gcht
   (##fxior flags
            (##fx+ (macro-gc-hash-table-flag-key-moved)
                   (macro-gc-hash-table-flag-need-rehash))))
  gcht)

(define-prim (##implode-gc-hash-table re fields)
  (let ((size (##vector-ref fields 0))
        (flags (##vector-ref fields 1))
        (count (##vector-ref fields 2))
        (min-count (##vector-ref fields 3))
        (free (##vector-ref fields 4))
        (key-vals (##vector-ref fields 5)))
    (let ((gcht (##gc-hash-table-reconstruction-begin count min-count free size)))
      (let loop ((i (macro-gc-hash-table-key0))
                 (key-vals key-vals))
        (if (##pair? key-vals)
            (let ((key-val (##car key-vals)))
              (let ((key (##car key-val))
                    (val (##cdr key-val)))
                (##gc-hash-table-field-set! gcht i key)
                (##gc-hash-table-field-set! gcht (##fx+ i 1) val)
                (loop (##fx+ i 2) (##cdr key-vals))))
            (##gc-hash-table-reconstruction-commit! gcht flags))))))

