#!/bin/sh
# Exercise both directions of the interface between conventional hosts
# and -c-entries. Run from a configured Gambit build directory.
set -eu
root=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
compile() {
    "$root/gsc/gsc" -:~~bin="$root/bin",~~lib="$root/lib",~~include="$root/include" -f "$@"
}

cat > left.scm <<'SCM'
(declare (standard-bindings) (extended-bindings))
(define (left n a b c d)
  (if (##fxzero? n)
      (list a b c d)
      (##fast-call right (##fx- n 1) b c d a)))

(define (make-adder n)
  (lambda (x) (##fx+ n x)))

(define (optional a #!optional (b 2) #!key (c 3))
  (list a b c))

(define (under-gc f x)
  (##gc)
  (thread-yield!)
  (f (f x)))

(define (deliver f x)
  (call-with-values (lambda () (values x (f x))) list))

(define (rest-args a . xs) (cons a xs))
(define (apply-one f x) (f x))
(define (foreign-inc x)
  ((c-lambda (int) int "___result = ___arg1 + 1;") x))
SCM
cat > right.scm <<'SCM'
(declare (standard-bindings) (extended-bindings))
(define (right n a b c d)
  (if (##fxzero? n)
      (list a b c d)
      (##fast-call left (##fx- n 1) b c d a)))

(define (expect result expected)
  (unless (equal? result expected)
    (error "bad result" result expected)))
(define (arity-error? proc args)
  (with-exception-catcher wrong-number-of-arguments-exception?
    (lambda () (apply proc args) #f)))

(define inc (make-adder 1))
(define plus-ten (make-adder 10))
(expect (left 2000001 1 2 3 4) '(2 3 4 1))
(expect (right 2000002 1 2 3 4) '(3 4 1 2))
(expect (under-gc plus-ten 22) 42)
(expect (deliver inc 16) '(16 17))
(expect (call/cc (lambda (k) (+ 1 (apply-one k 42)))) 42)
(expect (optional 1) '(1 2 3))
(expect (optional 1 4 c: 5) '(1 4 5))
(expect (rest-args 1 2 3 4 5) '(1 2 3 4 5))
(expect (foreign-inc 41) 42)
(expect (arity-error? inc '()) #t)
(expect (arity-error? plus-ten '(1 2)) #t)
(expect (arity-error? left '(1)) #t)
(expect (arity-error? optional '()) #t)
(expect (thread-join! (thread-start! (make-thread (lambda () (under-gc inc 40))))) 42)
(display "ok")
(newline)
SCM

# An optional argument specifies the expected build default (off or N).
compile -no-c-entries -c right.scm
if grep -q '^#define ___C_ENTRIES' right.c; then exit 1; fi
mv right.c ordinary.c
if test "$#" -gt 0; then
    compile -c right.scm
    mv right.c configured.c
    if test "$1" = off; then
        cmp ordinary.c configured.c
    else
        compile -c-entries -c-entry-limit "$1" -c right.scm
        cmp right.c configured.c
        compile -c-entry-limit 1 -c right.scm
        grep -q '^___DEF_C_GROUP(' right.c
    fi
fi

# The entry limit applies to each outer procedure independently.
compile -c-entries -c-entry-limit 16 -c right.scm
grep -q '^___DEF_C_GROUP(' right.c
grep -q '^___DEF_C_ENTRY(' right.c
if test "${1-}" = off; then
    compile -c-entries -c-entry-limit 0 -c right.scm
    mv right.c explicit.c
    compile -c-entries -c right.scm
    cmp explicit.c right.c
fi
if compile -c-entries -c-entry-limit -1 -c left.scm >invalid.log 2>&1; then
    echo "negative entry limit accepted" >&2
    exit 1
fi

for mode in stock caller callee default split grouped; do
    case $mode in
        stock)   left='-no-c-entries' right=$left ;;
        caller)  left='-no-c-entries' right='-c-entries' ;;
        callee)  left='-c-entries' right='-no-c-entries' ;;
        default) left='-c-entries' right=$left ;;
        split)   left='-c-entries -c-entry-limit 0' right=$left ;;
        grouped) left='-c-entries -c-entry-limit 1' right=$left ;;
    esac
    compile $left -c left.scm
    compile $right -c right.scm
    case $mode in
        split)   grep -q '^___DEF_C_ENTRY(' left.c ;;
        grouped) grep -q '^___DEF_C_GROUP(' left.c ;;
    esac
    compile -exe -o check left.c right.c
    result=$(ulimit -s 512 && ./check -:dq)
    test "$result" = ok
    echo "$mode $result"

    # Both kinds of entry wrapper must preserve tail calls after inlining,
    # even with the C compiler's sibling-call optimization disabled.
    case $mode in
        split|grouped)
            compile -exe -cc-options "-O0" -o check left.c right.c
            result=$(ulimit -s 512 && ./check -:dq)
            test "$result" = ok
            echo "$mode -O0 $result"
            ;;
    esac
done

# Apply the module's grouping request, including the host-size fallback.
for limit in 4096 1; do
    compile -exe -cc-options "-D___SINGLE_HOST -D___SINGLE_HOST_LIMIT=$limit" \
        -o check left.c right.c
    result=$(ulimit -s 512 && ./check -:dq)
    test "$result" = ok
    echo "single-host limit $limit $result"
done
