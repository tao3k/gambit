(c-declare #<<c-declare-end

#include "os.h"
#include "os_setup.h"
#include "os_base.h"
#include "os_thread.h"
#include "os_time.h"
#include "os_files.h"
#include "os_dyn.h"
#include "os_tty.h"
#include "os_io.h"
#include "setup.h"
#include "mem.h"
#include "c_intf.h"
#include "conc_primitives.h"

#include "stamp-release.h"
#include "stamp.h"

#ifndef ___STAMP_VERSION
#define ___STAMP_VERSION ___STAMP_RELEASE_VERSION
#endif

#ifndef ___STAMP_YMD
#define ___STAMP_YMD ___STAMP_RELEASE_YMD
#endif

#ifndef ___STAMP_HMS
#define ___STAMP_HMS ___STAMP_RELEASE_HMS
#endif

#define ___ALLOC_SCMOBJ_INLINE(type, elem_type, nb_elems, align64) \
do { \
  if ((nb_elems) > ___CAST_WORD((___LMASK>>___LF) / sizeof (elem_type))) \
    result = ___FIX(___HEAP_OVERFLOW_ERR); \
  else \
    { \
      ___SIZE_TS bytes = (nb_elems) * sizeof (elem_type); \
      ___SIZE_TS words = ((bytes + (___WS - 1)) >> ___LWS) + ___SUBTYPED_BODY; \
      if (___WS == 4 && (align64)) words++; \
      if (words > ___MSECTION_BIGGEST) \
        { \
          ___FRAME_STORE_RA(___R0) \
          ___W_ALL \
          result = ___EXT(___alloc_scmobj) (___ps, ___s ## type, bytes); \
          ___R_ALL \
          ___SET_R0(___FRAME_FETCH_RA) \
          if (!___FIXNUMP(result)) \
            ___still_obj_refcount_dec (result); \
        } \
      else \
        { \
          ___BOOL overflow = 0; \
          if (___hp > ___ps->heap_limit) \
            { \
              ___FRAME_STORE_RA(___R0) \
              ___W_ALL \
              overflow = ___heap_limit (___PSPNC) && ___garbage_collect (___PSP 0); \
              ___R_ALL \
              ___SET_R0(___FRAME_FETCH_RA) \
            } \
          if (overflow) \
            result = ___FIX(___HEAP_OVERFLOW_ERR); \
          else \
            { \
              if (___WS == 4 && (align64)) \
                { \
                  ___hp = ___CAST(___WORD*, \
                                  ___CAST_WORD(___hp+(___SUBTYPED_BODY+1))&~7) \
                          - ___SUBTYPED_BODY; \
                  words--; \
                } \
              ___hp[___SUBTYPED_BODY-1] = ___MAKE_HD_BYTES(bytes, ___s ## type); \
              result = ___TAG(&___hp[___SUBTYPED_BODY-1], ___t ## type); \
              ___hp += words; \
            } \
        } \
    } \
  } while (0)

#define ___INIT_SCMOBJ_INLINE(type, elem_type, unsigned_elem_type, nb_elems, fill) \
do { \
  if (!___FIXNUMP(result)) \
    { \
      elem_type *body = ___CAST(elem_type*, ___BODY_AS(result,___t ## type)); \
      elem_type f = fill; \
      if (sizeof (elem_type) == 1 || \
          ___CAST_U8(f) * (~___CAST(unsigned_elem_type,0)/0xff) == \
          ___CAST(unsigned_elem_type,f)) /* repetition of identical bytes? */ \
        { \
          /* it is usually faster to initialize an array with memset */ \
          memset(body, ___CAST_U8(f), (nb_elems) * sizeof (elem_type)); \
        } \
      else \
        { \
          ___SIZE_TS i; \
          for (i=0; i<n; i++) \
            body[i] = f; \
        } \
    } \
  } while (0)

#define ___INIT_SCMOBJ_INLINE_FLOAT(type, elem_type, nb_elems, fill) \
do { \
  if (!___FIXNUMP(result)) \
    { \
      elem_type *body = ___CAST(elem_type*, ___BODY_AS(result,___t ## type)); \
      elem_type f = fill; \
      if (f == 0.0 && 1.0/f > 0.0) /* detect positive 0 */ \
        { \
          /* it is usually faster to initialize an array with memset */ \
          memset(body, 0, (nb_elems) * sizeof (elem_type)); \
        } \
      else \
        { \
          ___SIZE_TS i; \
          for (i=0; i<n; i++) \
            body[i] = f; \
        } \
    } \
  } while (0)

c-declare-end
)

;;;----------------------------------------------------------------------------

;;; Kernel handlers.

;; The procedure "##kernel-handlers" is only a container for the kernel
;; handlers.  It must never be called.  The function "___setup" in the
;; file "setup.c" is responsible for setting up the kernel handlers.

