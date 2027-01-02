(include "#.scm")

(define ref-src
  (##make-source 'root (##make-locat (##path->container "sourcify_deep.scm") 0 #f)))

;; Atom and already-sourcified atom fast paths
(let ((s (##sourcify-deep 'foo ref-src)))
  (test-assert (##source? s))
  (test-assert (eq? (##source-code s) 'foo))
  (test-assert (eq? (##sourcify-deep s ref-src) s)))

;; Small DAG sharing (<= 16 compound nodes)
(let* ((shared (list 1 2))
       (dag1 (list shared shared))
       (res1 (##sourcify-deep dag1 ref-src))
       (c1 (##source-code res1))
       (dag2 (cons shared shared))
       (res2 (##sourcify-deep dag2 ref-src))
       (c2 (##source-code res2)))
  (test-assert (eq? (##car c1) (##cadr c1)))
  (test-assert (eq? (##source-code (##car c2)) (##cdr c2)))
  (test-equal dag2 (##desourcify res2)))

;; Large DAG sharing (> 16 compound nodes, promoting inline vector to table)
(let* ((shared (list 10 20 30))
       (big (append '(1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18)
                    (list shared shared)))
       (res (##sourcify-deep big ref-src))
       (tail (list-tail (##source-code res) 18)))
  (test-assert (eq? (##car tail) (##cadr tail)))
  (test-equal big (##desourcify res)))

;; Cyclic car pair, vector, and box
(let ((cyc (cons #f 2))
      (v (vector 1 #f))
      (b (box #f)))
  (set-car! cyc cyc)
  (vector-set! v 1 v)
  (set-box! b b)
  (let ((rc (##sourcify-deep cyc ref-src))
        (rv (##sourcify-deep v ref-src))
        (rb (##sourcify-deep b ref-src)))
    (test-assert (eq? (##car (##source-code rc)) rc))
    (test-assert (eq? (vector-ref (##source-code rv) 1) rv))
    (test-assert (eq? (unbox (##source-code rb)) rb))))

;; Shared ##source? inner code
(let* ((inner (list 7 8))
       (s1 (##sourcify-aux1 inner ref-src))
       (dag (list s1 inner))
       (res (##sourcify-deep dag ref-src))
       (c (##source-code res)))
  (test-assert (eq? (##car c) (##cadr c))))
