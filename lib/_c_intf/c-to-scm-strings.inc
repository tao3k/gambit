/* Convert a nonnull C string to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___NONNULLSTRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         void *x,
         ___SCMOBJ *obj,
         int arg_num,
         int char_encoding),
        (___ps,
         x,
         obj,
         arg_num,
         char_encoding)
___processor_state ___ps;
void *x;
___SCMOBJ *obj;
int arg_num;
int char_encoding;)
{
  ___SCMOBJ result = ___FAL;
  ___SIZE_T i, n = 0;

  if (x == 0)
    return err_code_from_char_encoding (char_encoding, 1, 1, arg_num);

  switch (char_encoding)
    {
    case ___CHAR_ENCODING_ISO_8859_1:
      {
        ___ISO_8859_1STRING str = ___CAST(___ISO_8859_1STRING,x);

        while (str[n] != 0)
          n++;

        result = ___alloc_scmobj (___ps, ___sSTRING, n<<___LCS);

        if (___FIXNUMP(result))
          result = ___FAL;
        else
          {
            for (i=0; i<n; i++)
              {
                /*
                 * No error possible because a ISO-8859-1 character
                 * always fits in a Scheme character.
                 */
                ___UCS_4 c = str[i];
                ___STRINGSET(result,___FIX(i),___CHR(c))
              }
          }

        break;
      }

    case ___CHAR_ENCODING_UTF_8:
      {
        ___UTF_8STRING str = ___CAST(___UTF_8STRING,x);
        ___UTF_8STRING p = str;
        ___UCS_4 c;

        while (___UTF_8_get_var (&p, c) != 0) /* advance until end or error */
          n++;

        result = ___alloc_scmobj (___ps, ___sSTRING, n<<___LCS);

        if (___FIXNUMP(result))
          result = ___FAL;
        else
          {
            p = str;

            for (i=0; i<n; i++)
              {
                ___UTF_8STRING start = p;
                ___UTF_8_get_var (&p, c);
                if (p == start || c > ___MAX_CHR)
                  {
                    ___release_scmobj (result);
                    *obj = ___FAL;
                    return ___FIX(___CTOS_NONNULLUTF_8STRING_ERR+arg_num);
                  }
                ___STRINGSET(result,___FIX(i),___CHR(c))
              }
          }

        break;
      }

    case ___CHAR_ENCODING_UTF_16:
      {
        ___UTF_16STRING str = ___CAST(___UTF_16STRING,x);
        ___UTF_16STRING p = str;

        for (;;)
          {
            ___UCS_4 c = *p++;
            if (c == 0)
              break;
            if (c > 0xd7ff && c <= 0xdfff)
              {
                if (c > 0xdbff)
                  return ___FIX(___CTOS_NONNULLUTF_16STRING_ERR+arg_num);
                c = *p++;
                if (c <= 0xdbff || c > 0xdfff)
                  return ___FIX(___CTOS_NONNULLUTF_16STRING_ERR+arg_num);
              }
            n++;
          }

        result = ___alloc_scmobj (___ps, ___sSTRING, n<<___LCS);

        if (___FIXNUMP(result))
          result = ___FAL;
        else
          {
            p = str;

            for (i=0; i<n; i++)
              {
                ___UCS_4 c = *p++;
                if (c > 0xd7ff && c <= 0xdfff)
                  c = (c << 10) + *p++ -
                      ((0xd800 << 10) + 0xdc00 - 0x10000);
                if (c > ___MAX_CHR)
                  {
                    ___release_scmobj (result);
                    *obj = ___FAL;
                    return ___FIX(___CTOS_NONNULLUTF_16STRING_ERR+arg_num);
                  }
                ___STRINGSET(result,___FIX(i),___CHR(c))
              }
          }

        break;
      }

    case ___CHAR_ENCODING_UCS_2:
      {
        ___UCS_2STRING str = ___CAST(___UCS_2STRING,x);

        while (str[n] != 0)
          n++;

        result = ___alloc_scmobj (___ps, ___sSTRING, n<<___LCS);

        if (___FIXNUMP(result))
          result = ___FAL;
        else
          {
            for (i=0; i<n; i++)
              {
                ___UCS_4 c = str[i];
                if (c > ___MAX_CHR)
                  {
                    ___release_scmobj (result);
                    *obj = ___FAL;
                    return ___FIX(___CTOS_NONNULLUCS_2STRING_ERR+arg_num);
                  }
                ___STRINGSET(result,___FIX(i),___CHR(c))
              }
          }

        break;
      }

    case ___CHAR_ENCODING_UCS_4:
      {
        ___UCS_4STRING str = ___CAST(___UCS_4STRING,x);

        while (str[n] != 0)
          n++;

        result = ___alloc_scmobj (___ps, ___sSTRING, n<<___LCS);

        if (___FIXNUMP(result))
          result = ___FAL;
        else
          {
            for (i=0; i<n; i++)
              {
                ___UCS_4 c = str[i];
                if (c > ___MAX_CHR)
                  {
                    ___release_scmobj (result);
                    *obj = ___FAL;
                    return ___FIX(___CTOS_NONNULLUCS_4STRING_ERR+arg_num);
                  }
                ___STRINGSET(result,___FIX(i),___CHR(c))
              }
          }

        break;
      }

    case ___CHAR_ENCODING_WCHAR:
      {
        ___WCHARSTRING str = ___CAST(___WCHARSTRING,x);

        while (str[n] != 0)
          n++;

        result = ___alloc_scmobj (___ps, ___sSTRING, n<<___LCS);

        if (___FIXNUMP(result))
          result = ___FAL;
        else
          {
            for (i=0; i<n; i++)
              {
#if ___WCHAR_MIN < 0
                ___SM32 c = ___CAST(___SM32,str[i]);
#else
                ___UM32 c = ___CAST(___UM32,str[i]);
#endif

#if ___WCHAR_MIN < 0 || ___WCHAR_MAX > ___MAX_CHR
#if ___WCHAR_MIN < 0
#if ___WCHAR_MAX > ___MAX_CHR
                if (c < 0 || c > ___MAX_CHR)
#else
                if (c < 0)
#endif
#else
                if (c > ___MAX_CHR)
#endif
                  {
                    ___release_scmobj (result);
                    *obj = ___FAL;
                    return ___FIX(___CTOS_NONNULLWCHARSTRING_ERR+arg_num);
                  }
#endif

                ___STRINGSET(result,___FIX(i),___CHR(c))
              }
          }

        break;
      }

    case ___CHAR_ENCODING_NATIVE:
      {
        char *str = ___CAST(char*,x);

        while (str[n] != 0)
          n++;

        result = ___alloc_scmobj (___ps, ___sSTRING, n<<___LCS);

        if (___FIXNUMP(result))
          result = ___FAL;
        else
          {
            for (i=0; i<n; i++)
              {
                ___UCS_4 c = uchar_to_UCS_4 (___CAST(unsigned char,str[i]));
                if (c > ___MAX_CHR)
                  {
                    ___release_scmobj (result);
                    *obj = ___FAL;
                    return ___FIX(___CTOS_NONNULLCHARSTRING_ERR+arg_num);
                  }
                ___STRINGSET(result,___FIX(i),___CHR(c))
              }
          }

        break;
      }

    default:
      return ___FIX(___UNKNOWN_ERR);
    }

  *obj = result;

  if (result == ___FAL)
    return ___FIX(___CTOS_HEAP_OVERFLOW_ERR+arg_num);

  return ___FIX(___NO_ERR);
}


/* Convert a nonnull C string to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___STRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         void *x,
         ___SCMOBJ *obj,
         int arg_num,
         int char_encoding),
        (___ps,
         x,
         obj,
         arg_num,
         char_encoding)
___processor_state ___ps;
void *x;
___SCMOBJ *obj;
int arg_num;
int char_encoding;)
{
  ___SCMOBJ e;

  if (x == 0)
    {
      *obj = ___FAL; /* #f counts as NULL */
      e = ___FIX(___NO_ERR);
    }
  else if ((e = ___NONNULLSTRING_to_SCMOBJ
                  (___ps,
                   x,
                   obj,
                   arg_num,
                   char_encoding))
           != ___FIX(___NO_ERR))
    {
      *obj = ___FAL;
      if (e == err_code_from_char_encoding (char_encoding, 1, 1, arg_num))
        e = err_code_from_char_encoding (char_encoding, 1, 0, arg_num);
    }

  return e;
}


/* Convert a nonnull C string list to a Scheme string list. */

___EXP_FUNC(___SCMOBJ,___NONNULLSTRINGLIST_to_SCMOBJ)
   ___P((___processor_state ___ps,
         void *x,
         ___SCMOBJ *obj,
         int arg_num,
         int char_encoding),
        (___ps,
         x,
         obj,
         arg_num,
         char_encoding)
___processor_state ___ps;
void *x;
___SCMOBJ *obj;
int arg_num;
int char_encoding;)
{
  ___SCMOBJ lst;
  void **string_list = ___CAST(void**,x);
  int i;

  if (string_list == 0)
    {
      *obj = ___FAL;
      return ___FIX(___NO_ERR);
    }

  i = 0;

  while (string_list[i] != 0)
    i++;

  lst = ___NUL;

  while (i-- > 0)
    {
      ___SCMOBJ e;
      ___SCMOBJ str;
      ___SCMOBJ pair;

      if ((e = ___NONNULLSTRING_to_SCMOBJ
                 (___ps,
                  string_list[i],
                  &str,
                  arg_num,
                  char_encoding))
          != ___FIX(___NO_ERR))
        {
          ___release_scmobj (lst);
          *obj = ___FAL;
          if (e == err_code_from_char_encoding (char_encoding, 1, 1, arg_num))
            e = err_code_from_char_encoding (char_encoding, 1, 2, arg_num);
          return e;
        }

      pair = ___make_pair (___ps, str, lst);

      ___release_scmobj (str);
      ___release_scmobj (lst);

      if (___FIXNUMP(pair))
        {
          *obj = ___FAL;
          return ___FIX(___CTOS_HEAP_OVERFLOW_ERR+arg_num);
        }

      lst = pair;
    }

  *obj = lst;

  return ___FIX(___NO_ERR);
}


/* Convert a C 'char *' to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___CHARSTRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         char *x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
char *x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___STRING_to_SCMOBJ
           (___ps,
            x,
            obj,
            arg_num,
            ___CHAR_ENCODING_NATIVE);
}


/* Convert a nonnull C 'char *' to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___NONNULLCHARSTRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         char *x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
char *x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___NONNULLSTRING_to_SCMOBJ
           (___ps,
            x,
            obj,
            arg_num,
            ___CHAR_ENCODING_NATIVE);
}


/* Convert a nonnull C 'char *' list to a Scheme list of strings. */

___EXP_FUNC(___SCMOBJ,___NONNULLCHARSTRINGLIST_to_SCMOBJ)
   ___P((___processor_state ___ps,
         char **x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
char **x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___NONNULLSTRINGLIST_to_SCMOBJ
           (___ps,
            ___CAST(void*,x),
            obj,
            arg_num,
            ___CHAR_ENCODING_NATIVE);
}


/* Convert a C ISO-8859-1 encoded character string to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___ISO_8859_1STRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___ISO_8859_1STRING x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___ISO_8859_1STRING x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___STRING_to_SCMOBJ
           (___ps,
            x,
            obj,
            arg_num,
            ___CHAR_ENCODING_ISO_8859_1);
}


/* Convert a nonnull C ISO-8859-1 encoded character string to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___NONNULLISO_8859_1STRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___ISO_8859_1STRING x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___ISO_8859_1STRING x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___NONNULLSTRING_to_SCMOBJ
           (___ps,
            x,
            obj,
            arg_num,
            ___CHAR_ENCODING_ISO_8859_1);
}


/* Convert a nonnull C ISO-8859-1 encoded character string list to a Scheme list of strings. */

___EXP_FUNC(___SCMOBJ,___NONNULLISO_8859_1STRINGLIST_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___ISO_8859_1STRING *x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___ISO_8859_1STRING *x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___NONNULLSTRINGLIST_to_SCMOBJ
           (___ps,
            ___CAST(void*,x),
            obj,
            arg_num,
            ___CHAR_ENCODING_ISO_8859_1);
}


/* Convert a C UTF-8 encoded character string to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___UTF_8STRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___UTF_8STRING x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___UTF_8STRING x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___STRING_to_SCMOBJ
           (___ps,
            x,
            obj,
            arg_num,
            ___CHAR_ENCODING_UTF_8);
}


/* Convert a nonnull C UTF-8 encoded character string to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___NONNULLUTF_8STRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___UTF_8STRING x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___UTF_8STRING x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___NONNULLSTRING_to_SCMOBJ
           (___ps,
            x,
            obj,
            arg_num,
            ___CHAR_ENCODING_UTF_8);
}


/* Convert a nonnull C UTF-8 encoded character string list to a Scheme list of strings. */

___EXP_FUNC(___SCMOBJ,___NONNULLUTF_8STRINGLIST_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___UTF_8STRING *x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___UTF_8STRING *x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___NONNULLSTRINGLIST_to_SCMOBJ
           (___ps,
            ___CAST(void*,x),
            obj,
            arg_num,
            ___CHAR_ENCODING_UTF_8);
}


/* Convert a C UTF-16 encoded character string to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___UTF_16STRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___UTF_16STRING x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___UTF_16STRING x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___STRING_to_SCMOBJ
           (___ps,
            x,
            obj,
            arg_num,
            ___CHAR_ENCODING_UTF_16);
}


/* Convert a nonnull C UTF-16 encoded character string to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___NONNULLUTF_16STRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___UTF_16STRING x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___UTF_16STRING x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___NONNULLSTRING_to_SCMOBJ
           (___ps,
            x,
            obj,
            arg_num,
            ___CHAR_ENCODING_UTF_16);
}


/* Convert a nonnull C UTF-16 encoded character string list to a Scheme list of strings. */

___EXP_FUNC(___SCMOBJ,___NONNULLUTF_16STRINGLIST_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___UTF_16STRING *x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___UTF_16STRING *x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___NONNULLSTRINGLIST_to_SCMOBJ
           (___ps,
            ___CAST(void*,x),
            obj,
            arg_num,
            ___CHAR_ENCODING_UTF_16);
}


/* Convert a C UCS-2 encoded character string to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___UCS_2STRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___UCS_2STRING x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___UCS_2STRING x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___STRING_to_SCMOBJ
           (___ps,
            x,
            obj,
            arg_num,
            ___CHAR_ENCODING_UCS_2);
}


/* Convert a nonnull C UCS-2 encoded character string to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___NONNULLUCS_2STRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___UCS_2STRING x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___UCS_2STRING x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___NONNULLSTRING_to_SCMOBJ
           (___ps,
            x,
            obj,
            arg_num,
            ___CHAR_ENCODING_UCS_2);
}

/* Convert a nonnull C UCS-2 encoded character string list to a Scheme list of strings. */

___EXP_FUNC(___SCMOBJ,___NONNULLUCS_2STRINGLIST_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___UCS_2STRING *x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___UCS_2STRING *x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___NONNULLSTRINGLIST_to_SCMOBJ
           (___ps,
            ___CAST(void*,x),
            obj,
            arg_num,
            ___CHAR_ENCODING_UCS_2);
}


/* Convert a C UCS-4 encoded character string to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___UCS_4STRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___UCS_4STRING x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___UCS_4STRING x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___STRING_to_SCMOBJ
           (___ps,
            x,
            obj,
            arg_num,
            ___CHAR_ENCODING_UCS_4);
}


/* Convert a nonnull C UCS-4 encoded character string to a Scheme string. */

___EXP_FUNC(___SCMOBJ,___NONNULLUCS_4STRING_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___UCS_4STRING x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___UCS_4STRING x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___NONNULLSTRING_to_SCMOBJ
           (___ps,
            x,
            obj,
            arg_num,
            ___CHAR_ENCODING_UCS_4);
}


/* Convert a nonnull C UCS-4 encoded character string list to a Scheme list of strings. */

___EXP_FUNC(___SCMOBJ,___NONNULLUCS_4STRINGLIST_to_SCMOBJ)
   ___P((___processor_state ___ps,
         ___UCS_4STRING *x,
         ___SCMOBJ *obj,
         int arg_num),
        (___ps,
         x,
         obj,
         arg_num)
___processor_state ___ps;
___UCS_4STRING *x;
___SCMOBJ *obj;
int arg_num;)
{
  return ___NONNULLSTRINGLIST_to_SCMOBJ
           (___ps,
            ___CAST(void*,x),
            obj,
            arg_num,
            ___CHAR_ENCODING_UCS_4);
}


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
            ___CAST(void*,x),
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

___HIDDEN ___SCMOBJ make_sfun_stack_marker
   ___P((___processor_state ___ps,
         ___SCMOBJ *marker,
         ___SCMOBJ proc_or_false,
         const ___SCMOBJ *root),
        (___ps,
         marker,
         proc_or_false,
         root)
___processor_state ___ps;
___SCMOBJ *marker;
___SCMOBJ proc_or_false;
const ___SCMOBJ *root;)
{
  ___SCMOBJ stack_marker;

#ifdef ___SINGLE_THREADED_VMS
  stack_marker = ___make_vector (___ps, 1, ___FAL);
#else
  stack_marker = ___make_vector (___ps, 2, ___FAL);
#endif

  /* Legacy callers retain their existing contract. Startup supplies a borrowed
   * stable root cell and reloads only after the allocating constructor. */
  if (root != 0) proc_or_false=*root;

  if (___FIXNUMP(stack_marker))
    return ___FIX(___SFUN_HEAP_OVERFLOW_ERR);

  if (proc_or_false == ___FAL)
    {
      void *self = ___c_closure_self ();
      if (self == 0)
        {
          ___still_obj_refcount_dec (stack_marker);
          return ___FIX(___UNKNOWN_ERR);
        }
      ___VECTORELEM(stack_marker, 0) = ___data_rc (self);
    }
  else
    ___VECTORELEM(stack_marker, 0) = proc_or_false;

#ifndef ___SINGLE_THREADED_VMS
  ___VECTORELEM(stack_marker, 1) = ___FIX(___PROCESSOR_ID(___ps,___VMSTATE_FROM_PSTATE(___ps)));
#endif

  *marker = stack_marker;

  return ___FIX(___NO_ERR);
}

___EXP_FUNC(___SCMOBJ,___make_sfun_stack_marker)
 ___P((___processor_state ps,___SCMOBJ *marker,___SCMOBJ proc),(ps,marker,proc)
 ___processor_state ps;___SCMOBJ *marker;___SCMOBJ proc;)
{
  ___processor_state ___ps=ps;___SCMOBJ ___err,result=___FIX(___SFUN_HEAP_OVERFLOW_ERR);
  ___activation_record *record=___lifecycle_marker_prepare(ps);
  void *volatile held=0;volatile int borrowed=0;const ___SCMOBJ *root=0;
  if(!record)return ___FIX(___UNKNOWN_ERR);
  ___BEGIN_TRY
    if(proc==___FAL || (___TESTTYPE(proc,___tSUBTYPED) && ___HD_TYP(___SUBTYPED_HEADER(proc))==___PERM))
      result=make_sfun_stack_marker(ps,marker,proc,0);
    else {
      held=___alloc_rc(___PSA(ps) 0);
      if(held && ___try_set_data_rc(ps,held,proc)) {
        root=___borrow_rc_root(ps,held);
        if(root){borrowed=1;result=make_sfun_stack_marker(ps,marker,___TRU,root);}
      }
    }
  ___END_TRY
  if(borrowed)___return_rc_root(held);
  if(held)___release_rc(held);
  if(___err!=___FIX(___NO_ERR))result=___err;
  if(result==___FIX(___NO_ERR))record->marker=*marker;
  else ___lifecycle_marker_abort(record);
  return result;
}
___SCMOBJ ___make_sfun_stack_marker_root(___processor_state ps,___SCMOBJ *marker,const ___SCMOBJ *root)
{
  ___processor_state ___ps=ps;___SCMOBJ ___err,result=___FIX(___SFUN_HEAP_OVERFLOW_ERR);
  ___activation_record *record=___lifecycle_marker_prepare(ps);
  if(!record)return ___FIX(___UNKNOWN_ERR);
  ___BEGIN_TRY
    result=make_sfun_stack_marker(ps,marker,___TRU,root);
  ___END_TRY
  if(___err!=___FIX(___NO_ERR))result=___err;
  if(result==___FIX(___NO_ERR))record->marker=*marker;
  else ___lifecycle_marker_abort(record);
  return result;
}



#include "_c_intf/sfun-entry.inc"

/*
 * Invalidate a stack marker.  This happens when a C to Scheme
 * function call returns.
 */

___EXP_FUNC(void,___kill_sfun_stack_marker)
   ___P((___SCMOBJ marker),
        (marker)
___SCMOBJ marker;)
{
  ___lifecycle_marker_kill(___PSTATE,marker);
}


/*---------------------------------------------------------------------------*/
