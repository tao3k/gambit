#!/bin/sh
# Exercise calls and returns between grouped, per-procedure, split-entry,
# and dynamically loaded hosts with label values disabled.
# Run from a Gambit tree built with the Gerbil configuration.
set -eu
root=$(pwd)
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"

compile() {
  "$root/gsc/gsc" -:~~bin="$root/bin",~~lib="$root/lib",~~include="$root/include" -f "$@"
}

# Verify that separately compiled modules cannot mix a mismatched compiler
# ABI against a preserve_none runtime, and that the unwind declaration matches
# ___HOST_ABI when ___USE_UNWIND_C_STACK_TO_TRAMPOLINE is active.
cc=$("$root/bin/gambuild-C" C_COMPILER)
cflags=$("$root/bin/gambuild-C" FLAGS_OBJ)
defs=$("$root/bin/gambuild-C" DEFS_OBJ)
if grep -q '^#define ___HOST_ABI __attribute__((preserve_none))$' "$root/include/gambit.h"; then
  cat > abi_mismatch.c <<'EOF'
#ifdef __clang__
#ifdef __apple_build_version__
#undef __apple_build_version__
#else
#define __apple_build_version__ 1
#endif
#else
#define __clang__ 1
#endif
#include "gambit.h"
EOF
  if $cc $cflags $defs -I"$root/include" -c abi_mismatch.c -o abi_mismatch.o >abi_mismatch.err 2>&1; then
    echo "expected host ABI guard to reject mismatched compiler" >&2
    exit 1
  fi
  grep -q "requires the C compiler host ABI used to build the runtime" abi_mismatch.err
fi

cat > unwind_decl.c <<'EOF'
#define ___SUPPORT_MULTIPLE_C_COMPILERS
#include "gambit.h"
void check_unwind_type(___host *slot) {
#ifdef ___USE_UNWIND_C_STACK_TO_TRAMPOLINE
  *slot = ___GSTATE->___unwind_c_stack_to_trampoline;
#else
  (void)slot;
#endif
}
EOF
$cc $cflags $defs -Werror=incompatible-pointer-types -I"$root/include" -c unwind_decl.c -o unwind_decl.o

# ___JUMPPRMFIXED deliberately omits ___SET_NARGS(arity) and enters past the
# arity check, leaving ___ps->na at the sentinel value (17) stamped by the
# starter. A fallback to ___JUMPPRM overwrites ___ps->na with 5 on the first
# hop.
cat > grouped.scm <<'SCM'
(##meta-info cc-options "-D___SINGLE_HOST -D___NOT_USE_LABEL_VALUES")
(declare (standard-bindings) (extended-bindings))

(##define-macro (grouped-fixed-active?)
  '(##c-code "
#if defined(___USE_PROPER_TAIL_CALL_EXCLUSIVELY_TO_EXIT_HOST) && \
    ___HOST_PROC_PARAMS_IN_REGS >= ___HOST_PROC_PARAMS_THRESHOLD_PC && \
    !defined(___SAFE_CALLS) && defined(___INLINE_JUMPS)
___RESULT = ___TRU;
#else
___RESULT = ___FAL;
#endif
"))

(##define-macro (grouped-observed-na)
  '(##c-code "___RESULT = ___FIX(___ps->na);"))

(define (grouped n a b c d)
  (let ((na (grouped-observed-na)))
    (if (and (grouped-fixed-active?)
             (or (##fx= na 5)
                 (and (##fx>= n 1000000) (not (##fx= na 17)))))
        (error "grouped entry fell back to ordinary arity-checked call" na)))
  (if (##fxzero? n)
      (list a b c d)
      (##fast-call separate (##fx- n 1) b c d a)))

(define (enter-from-grouped n)
  (##c-code "___ps->na = 17;")
  (##fast-call separate n 1 2 3 4))

(define (grouped-dyn n a b c d)
  (let ((na (grouped-observed-na)))
    (if (and (grouped-fixed-active?)
             (or (##fx= na 5)
                 (and (##fx>= n 500000) (not (##fx= na 17)))))
        (error "grouped-dyn entry fell back to ordinary call" na)))
  (if (##fxzero? n)
      (list a b c d)
      (##fast-call dyn-step (##fx- n 1) b c d a)))

(define (enter-dyn-from-grouped n)
  (##c-code "___ps->na = 17;")
  (##fast-call dyn-step n 1 2 3 4))
SCM

cat > dyn_mod.scm <<'SCM'
(##meta-info cc-options "-U___SINGLE_HOST -D___NOT_USE_LABEL_VALUES")
(declare (standard-bindings) (extended-bindings))

(define dyn-collect!
  (c-lambda () void "___EXT(___garbage_collect) (___PSP 0);"))

(##define-macro (dyn-fixed-active?)
  '(##c-code "
#if defined(___USE_PROPER_TAIL_CALL_EXCLUSIVELY_TO_EXIT_HOST) && \
    ___HOST_PROC_PARAMS_IN_REGS >= ___HOST_PROC_PARAMS_THRESHOLD_PC && \
    !defined(___SAFE_CALLS) && defined(___INLINE_JUMPS)
___RESULT = ___TRU;
#else
___RESULT = ___FAL;
#endif
"))

(##define-macro (dyn-observed-na)
  '(##c-code "___RESULT = ___FIX(___ps->na);"))

(define (dyn-gc-roundtrip x)
  (let ((live (vector x (cons x 99))))
    (##c-code "___W_HEAP")
    (dyn-collect!)
    (if (not (##c-code "___RESULT = (___hp == ___ps->hp) ? ___TRU : ___FAL;"))
        (error "stale ___hp after foreign collection in dynamic module"))
    (list (vector-ref live 0) (cdr (vector-ref live 1)))))

(define (dyn-step n a b c d)
  (let ((na (dyn-observed-na)))
    (if (and (dyn-fixed-active?)
             (or (##fx= na 5)
                 (and (##fx>= n 500000) (not (##fx= na 17)))))
        (error "dynamic module entry fell back to ordinary call" na)))
  (if (##fx= n 250000)
      (if (not (equal? (dyn-gc-roundtrip a) (list a 99)))
          (error "bad FFI/GC roundtrip inside dynamic host")))
  (if (##fxzero? n)
      (list a b c d)
      (##fast-call grouped-dyn (##fx- n 1) b c d a)))

(define (enter-from-dyn n)
  (##c-code "___ps->na = 17;")
  (##fast-call grouped-dyn n 1 2 3 4))
SCM

cat > separate.scm <<'SCM'
(##meta-info cc-options "-U___SINGLE_HOST -D___NOT_USE_LABEL_VALUES")
(declare (standard-bindings) (extended-bindings))

(define force-gc!
  (c-lambda () void "___EXT(___garbage_collect) (___PSP 0);"))

(##define-macro (separate-fixed-active?)
  '(##c-code "
#if defined(___USE_PROPER_TAIL_CALL_EXCLUSIVELY_TO_EXIT_HOST) && \
    ___HOST_PROC_PARAMS_IN_REGS >= ___HOST_PROC_PARAMS_THRESHOLD_PC && \
    !defined(___SAFE_CALLS) && defined(___INLINE_JUMPS)
___RESULT = ___TRU;
#else
___RESULT = ___FAL;
#endif
"))

(define (host-params-in-regs)
  (##c-code "___RESULT = ___FIX(___HOST_PROC_PARAMS_IN_REGS);"))

(##define-macro (separate-observed-na)
  '(##c-code "___RESULT = ___FIX(___ps->na);"))

(define (gc-preserve-check tag)
  (let ((pair-box (cons tag (vector 10 20 30))))
    (##c-code "___W_HEAP")
    (force-gc!)
    (if (not (##c-code "___RESULT = (___hp == ___ps->hp) ? ___TRU : ___FAL;"))
        (error "stale ___hp after foreign collection"))
    (if (not (and (equal? (car pair-box) tag)
                  (equal? (vector-ref (cdr pair-box) 2) 30)))
        (error "corrupted live root across foreign collection"))))

(define (separate n a b c d)
  (let ((na (separate-observed-na)))
    (if (and (separate-fixed-active?)
             (or (##fx= na 5)
                 (and (##fx>= n 1000000) (not (##fx= na 17)))))
        (error "separate entry fell back to ordinary arity-checked call" na)))
  (if (##fx= n 500000)
      (gc-preserve-check a))
  (if (##fxzero? n)
      (list a b c d)
      (##fast-call grouped (##fx- n 1) b c d a)))

(define (enter-from-separate n)
  (##c-code "___ps->na = 17;")
  (##fast-call grouped n 1 2 3 4))

(if (and (>= (host-params-in-regs) 2)
         (not (separate-fixed-active?)))
    (error "expected fixed ##fast-call dispatch to be enabled"))

(unless (equal? (enter-from-grouped 1000001) '(2 3 4 1))
  (error "bad result starting from grouped host"))
(unless (equal? (enter-from-separate 1000001) '(2 3 4 1))
  (error "bad result starting from separate host"))

(load "dyn_mod.o1")
(unless (equal? (enter-dyn-from-grouped 500001) '(2 3 4 1))
  (error "bad result starting from grouped into dynamic module"))
(unless (equal? (enter-from-dyn 500001) '(2 3 4 1))
  (error "bad result starting from dynamic module into grouped"))
SCM

for mode in conventional split grouped-entries; do
  case $mode in
    conventional)    sep_opts="-no-c-entries" ;;
    split)           sep_opts="-c-entries -c-entry-limit 0" ;;
    grouped-entries) sep_opts="-c-entries -c-entry-limit 1" ;;
  esac
  if test "$mode" != conventional && ! grep -q '^#define ___SUPPORTS_C_ENTRIES' "$root/include/gambit.h" && \
     ! $cc $cflags $defs -I"$root/include" -E -dM "$root/include/gambit.h" | grep -q '___SUPPORTS_C_ENTRIES'; then
    continue
  fi
  compile -no-c-entries -c grouped.scm
  compile $sep_opts -c separate.scm
  case $mode in
    split)           grep -q '^___DEF_C_ENTRY(' separate.c ;;
    grouped-entries) grep -q '^___DEF_C_GROUP(' separate.c ;;
  esac
  for opt in default "-O0"; do
    rm -f dyn_mod.o1
    if test "$opt" = default; then
      compile $sep_opts -dynamic -o dyn_mod.o1 dyn_mod.scm
      compile -exe -o check grouped.c separate.c
    else
      compile $sep_opts -dynamic -cc-options "$opt" -o dyn_mod.o1 dyn_mod.scm
      compile -exe -cc-options "$opt" -o check grouped.c separate.c
    fi
    (ulimit -s 512 && ./check -:dq)
    echo "$mode $opt ok"
  done
done
