#!/bin/sh
# Run from a static Gambit build on Linux with a GNU-compatible linker.
# Fail only the conversion that wraps an already allocated raw device.
set -eu
gsc=${GSC:-./gsc/gsc}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cat > "$work/ownership.scm" <<'SCM'
(##include "~~lib/_gambit#.scm")
(c-declare #<<c-end
#include <fcntl.h>
#include <unistd.h>

extern ___SCMOBJ ___os_device_raw_open_from_fd (___SCMOBJ, ___SCMOBJ);
extern ___SCMOBJ __real____NONNULLPOINTER_to_SCMOBJ
  (___processor_state, void *, ___SCMOBJ, ___SCMOBJ (*)(void *), ___SCMOBJ *, int);

static int inject;

___SCMOBJ __wrap____NONNULLPOINTER_to_SCMOBJ
  (___processor_state ps, void *ptr, ___SCMOBJ tags,
   ___SCMOBJ (*release_fn)(void *), ___SCMOBJ *obj, int arg)
{
  if (inject)
    {
      inject = 0;
      *obj = ___FAL;
      return ___FIX(___CTOS_HEAP_OVERFLOW_ERR+arg);
    }

  return __real____NONNULLPOINTER_to_SCMOBJ (ps, ptr, tags, release_fn, obj, arg);
}

static int check_failed_open (int flags)
{
  int fd = open ("/dev/null", O_RDWR);
  ___SCMOBJ result;

  if (fd < 0)
    return 1;

  inject = 1;
  result = ___os_device_raw_open_from_fd (___FIX(fd), ___FIX(flags));

  if (inject || !___FIXNUMP(result) || result == ___FIX(___NO_ERR))
    return 2;

  /* The caller must still be able to close its descriptor. */
  return close (fd) == 0 ? 0 : 3;
}
c-end
)

(define check (c-lambda (int) int "check_failed_open"))

(for-each
 (lambda (direction)
   (let* ((flags (##make-psettings direction '() '()
                                  (lambda () (error "bad settings"))
                                  ##psettings->device-flags))
          (rc (check flags)))
     (case rc
       ((0) #t)
       ((1) (error "cannot open /dev/null"))
       ((2) (error "fault not injected, check static linking"))
       ((3) (error "failed open closed the caller's descriptor" direction)))))
 '(1 2 3))
SCM

"$gsc" -f -exe -ld-options "-Wl,--wrap=___NONNULLPOINTER_to_SCMOBJ" \
  -o "$work/ownership" "$work/ownership.scm"
"$work/ownership" -:dq
