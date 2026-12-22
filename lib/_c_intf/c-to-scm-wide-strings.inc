/* Convert a C ___WCHAR encoded character string to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___WCHARSTRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___WCHARSTRING x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___WCHARSTRING x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___STRING_to_SCMOBJ
           (___ps,
            x,
            obj,
            arg_num,
            ___CHAR_ENCODING_WCHAR);
}


/* Convert a nonnull C ___WCHAR encoded character string to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___NONNULLWCHARSTRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___WCHARSTRING x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___WCHARSTRING x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___NONNULLSTRING_to_SCMOBJ
           (___ps,
            x,
            obj,
            arg_num,
            ___CHAR_ENCODING_WCHAR);
}


/* Convert a nonnull C ___WCHAR encoded character string list to a Scheme list of strings. */

___EXP_FUNC(___SCMOBJ,___NONNULLWCHARSTRINGLIST_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___WCHARSTRING *x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___WCHARSTRING *x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___NONNULLSTRINGLIST_to_SCMOBJ
           (___ps,
            ___CAST_VOIDPTR(x),
            obj,
            arg_num,
            ___CHAR_ENCODING_WCHAR);
}


/* Convert a variant to a Scheme object. */

___EXP_FUNC(___SCMOBJ,___VARIANT_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___VARIANT x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___VARIANT x;
___SCMOBJ *obj;
int arg_num;)
{
  /*
   * Not yet implemented.
   */
  return ___FIX(___CTOS_VARIANT_ERR+arg_num);
}


/* Convert a C 'char *' to a C UCS-2 encoded character string. */

___EXP_FUNC(void,___free_UCS_2STRING)
   ___P((___UCS_2STRING str_UCS_2),
        (str_UCS_2)
___UCS_2STRING str_UCS_2;)
{
  if (str_UCS_2 != 0)
    ___FREE_MEM(str_UCS_2);
}


___EXP_FUNC(___SCMOBJ,___STRING_to_UCS_2STRING)
   ___P((char *str_char,
         ___UCS_2STRING *str_UCS_2,
         int char_encoding),
        (str_char,
         str_UCS_2,
         char_encoding)
char *str_char;
___UCS_2STRING *str_UCS_2;
int char_encoding;)
{
  ___UCS_2STRING s;

  if (str_char == 0)
    s = 0;
  else
    {
      char *p = str_char;
      int len = 0;
      int i;
      ___UCS_4 c;

      switch (char_encoding)
        {
        case ___CHAR_ENCODING_UTF_8:
          while (___UTF_8_get_var (&p, c) != 0) /* advance until end or error */
            len++;
          break;

        case ___CHAR_ENCODING_ISO_8859_1:
        default:
          while (*p++ != '\0')
            len++;
          break;
        }

      s = ___CAST(___UCS_2STRING,
                  ___ALLOC_MEM((len + 1) * sizeof (___UCS_2)));

      if (s == 0)
        return ___FIX(___HEAP_OVERFLOW_ERR);

      p = str_char;
      i = 0;

      switch (char_encoding)
        {
        case ___CHAR_ENCODING_UTF_8:
          while (___UTF_8_get_var (&p, c) != 0 && i<len) /* advance until end or error */
            s[i++] = c;
          break;

        case ___CHAR_ENCODING_ISO_8859_1:
        default:
          while ((c = ___CAST(___UCS_4,___CAST(unsigned char,*p++))) != '\0' && i<len)
            s[i++] = c;
          break;
        }

      s[i] = '\0';
    }

  *str_UCS_2 = s;

  return ___FIX(___NO_ERR);
}


/* Convert a nonnull C 'char *' list to a nonnull C UCS-2 encoded character string list. */

___EXP_FUNC(void,___free_NONNULLUCS_2STRINGLIST)
   ___P((___UCS_2STRING *str_list_UCS_2),
        (str_list_UCS_2)
___UCS_2STRING *str_list_UCS_2;)
{
  ___UCS_2STRING *probe = str_list_UCS_2;
  ___UCS_2STRING str;

  while ((str = *probe++) != 0)
    ___free_UCS_2STRING (str);

  ___FREE_MEM(str_list_UCS_2);
}


___EXP_FUNC(___SCMOBJ,___NONNULLSTRINGLIST_to_NONNULLUCS_2STRINGLIST)
   ___P((char **str_list_char,
         ___UCS_2STRING **str_list_UCS_2,
         int char_encoding),
        (str_list_char,
         str_list_UCS_2,
         char_encoding)
char **str_list_char;
___UCS_2STRING **str_list_UCS_2;
int char_encoding;)
{
  ___SCMOBJ e;
  ___UCS_2STRING *lst;
  int len;

  if (str_list_char == 0)
    {
      *str_list_UCS_2 = 0;
      return ___FIX(___NO_ERR);
    }

  e = ___FIX(___HEAP_OVERFLOW_ERR);
  len = 0;

  while (str_list_char[len] != 0)
    len++;

  lst = ___CAST(___UCS_2STRING*,
                ___ALLOC_MEM((len + 1) * sizeof (___UCS_2STRING)));

  if (lst != 0)
    {
      char **probe = str_list_char;
      char *str;
      int i = 0;

      while ((str = *probe++) != 0 && i < len)
        {
          if ((e = ___STRING_to_UCS_2STRING (str, &lst[i], char_encoding))
              != ___FIX(___NO_ERR))
            {
              lst[i] = 0;
              ___free_NONNULLUCS_2STRINGLIST (lst);
              return e;
            }
          i++;
        }

      lst[i] = 0;

      *str_list_UCS_2 = lst;
    }

  return e;
}


/* Create a stack marker for a C to Scheme function call. */

___EXP_FUNC(___SCMOBJ,___make_sfun_stack_marker)
   ___P((___processor_state ___ps,
         ___SCMOBJ *marker,
         ___SCMOBJ proc_or_false),
        (___ps,
         marker,
         proc_or_false)
___processor_state ___ps;
___SCMOBJ *marker;
___SCMOBJ proc_or_false;)
{
  ___SCMOBJ stack_marker;
  void *proc_root = 0;
#ifndef ___SINGLE_THREADED_VMS
  int saved_park = 0;

  /* Unpark cleanly if a c-define callback re-enters Scheme from parked blocking FFI. */
  if (___ps != NULL && ___ps == ___PSTATE && ___ps->ffi_park_depth > 0)
    saved_park = ___leave_blocking_ffi_all (___ps);
#endif

  /*
   * Root proc_or_false in this processor's per-processor RC list before
   * ___make_vector, which may trigger GC and move proc_or_false.
   */
  if (proc_or_false != ___FAL && ___MEM_ALLOCATED(proc_or_false))
    {
      proc_root = ___alloc_rc (___PSP 0);
      if (proc_root == 0)
        {
#ifndef ___SINGLE_THREADED_VMS
          if (saved_park > 0)
            ___enter_blocking_ffi_depth (___ps, saved_park);
#endif
          return ___FIX(___SFUN_HEAP_OVERFLOW_ERR);
        }
      ___set_data_rc (proc_root, proc_or_false);
    }

#ifdef ___SINGLE_THREADED_VMS
  stack_marker = ___make_vector (___ps, 1, ___FAL);
#else
  stack_marker = ___make_vector (___ps, 3, ___FAL);
#endif

  if (proc_root != 0)
    {
      proc_or_false = ___data_rc (proc_root);
      ___release_rc (proc_root);
    }

  if (___FIXNUMP(stack_marker))
    {
#ifndef ___SINGLE_THREADED_VMS
      if (saved_park > 0)
        ___enter_blocking_ffi_depth (___ps, saved_park);
#endif
      return ___FIX(___SFUN_HEAP_OVERFLOW_ERR);
    }

  {
    ___SCMOBJ ___sm_val =
      (proc_or_false == ___FAL) ? ___data_rc (___c_closure_self ()) : proc_or_false;
    ___GC_STORE_SLOT(___ps, stack_marker, &___VECTORELEM(stack_marker, 0), ___sm_val);
  }

#ifndef ___SINGLE_THREADED_VMS
  ___WORD_STORE_RELAXED(
    ___CAST(___VOLATILE ___WORD*, &___VECTORELEM(stack_marker, 1)),
    ___FIX(___PROCESSOR_ID(___ps,___VMSTATE_FROM_PSTATE(___ps))));
  ___WORD_STORE_RELAXED(
    ___CAST(___VOLATILE ___WORD*, &___VECTORELEM(stack_marker, 2)),
    ___FIX(saved_park));
#endif

  *marker = stack_marker;

  return ___FIX(___NO_ERR);
}


/*
 * Invalidate a stack marker.  This happens when a C to Scheme
 * function call returns.
 */

___EXP_FUNC(void,___kill_sfun_stack_marker)
   ___P((___SCMOBJ marker),
        (marker)
___SCMOBJ marker;)
{
  ___processor_state ___ps = ___PSTATE;
#ifndef ___SINGLE_THREADED_VMS
  int saved_park = ___INT(___VECTORELEM(marker, 2));
#endif
  /* Barriered atomic overwrite: preserves SATB snapshot of the C-to-Scheme
   * closure and avoids concurrent Major GC scan data races on the still vector. */
  if (___ps != 0)
    ___GC_STORE_SLOT(___ps, marker, &___VECTORELEM(marker, 0), ___FAL);
  else
    ___WORD_STORE_RELAXED(___CAST(___VOLATILE ___WORD*, &___VECTORELEM(marker, 0)), ___FAL);
  ___still_obj_refcount_dec (marker); /* allow GC of stack marker */
#ifndef ___SINGLE_THREADED_VMS
  if (saved_park > 0)
    ___enter_blocking_ffi_depth (___ps, saved_park);
#endif
}


/*---------------------------------------------------------------------------*/
