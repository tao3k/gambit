(include "#.scm")

;; constants must have the same representation as other vectors

(define-macro (js-typed-array? vect name)
  `(##inline-host-expression
    ,(string-append "@host2scm@(@1@.@elems@ instanceof " name ")")
    ,vect))

(cond-expand
  ((compilation-target js)
   (test-assert (js-typed-array? '#u8(1 2 255) "Uint8Array"))
   (test-assert (js-typed-array? '#u8() "Uint8Array"))
   (test-assert (js-typed-array? '#u16(1 2 65535) "Uint16Array"))
   (test-assert (js-typed-array? '#u32(1 2 4294967295) "Uint32Array"))
   (test-assert (js-typed-array? '#s8(1 2 -128) "Int8Array"))
   (test-assert (js-typed-array? '#f64(1. 2. 3.) "Float64Array")))
  (else))

(test-equal (u8vector 1 2 255) '#u8(1 2 255))
(test-equal (u16vector 1 2 65535) '#u16(1 2 65535))
(test-equal (u32vector 1 2 4294967295) '#u32(1 2 4294967295))
(test-equal (u8vector 1 2 255 3) (u8vector-append '#u8(1 2 255) (u8vector 3)))
(test-equal (u8vector 2 255) (subu8vector '#u8(1 2 255) 1 3))
