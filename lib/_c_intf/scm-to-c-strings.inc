/* Convert a Scheme string to a nonnull C string. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLSTRING)
   ___P((___PSD
         ___SCMOBJ obj,
         void **x,
         int arg_num,
         int char_encoding,
         int fudge),
        (___PSV
         obj,
         x,
         arg_num,
         char_encoding,
         fudge)
___PSDKR
___SCMOBJ obj;
void **x;
int arg_num;
int char_encoding;
int fudge;)
{
  ___SCMOBJ ___temp;

  if (!___STRINGP(obj))
    return err_code_from_char_encoding (char_encoding, 0, 1, arg_num);

  switch (char_encoding)
    {
    case ___CHAR_ENCODING_ISO_8859_1:
      {
        ___SIZE_T i, n;
        ___ISO_8859_1STRING r;

        n = ___INT(___STRINGLENGTH(obj));
        r = ___CAST(___ISO_8859_1STRING,
                    ___alloc_rc (___PSP
                                 n + 1 + fudge));

        if (r == 0)
          return ___FIX(___STOC_HEAP_OVERFLOW_ERR+arg_num);

        for (i=0; i<n; i++)
          {
            ___UCS_4 c = ___ORD(___STRINGREF(obj,___FIX(i)));
            if (c == 0 || c > 0xff) /* ISO-8859-1 is 8 bits */
              {
                ___release_rc (r);
                return ___FIX(___STOC_ISO_8859_1STRING_ERR+arg_num);
              }
            r[i] = c;
          }

        r[n] = 0;

        *x = ___CAST(void*,r);

        break;
      }

    case ___CHAR_ENCODING_UTF_8:
      {
        ___SIZE_T i, bytes, n;
        ___UTF_8STRING r;
        ___UTF_8STRING p;

        bytes = 0;
        n = ___INT(___STRINGLENGTH(obj));

        for (i=0; i<n; i++)
          {
            ___UCS_4 c = ___ORD(___STRINGREF(obj,___FIX(i)));
            int c_bytes = ___UTF_8_bytes (c);
            if (c == 0 || c_bytes == 0)
              return ___FIX(___STOC_UTF_8STRING_ERR+arg_num);
            bytes += c_bytes;
          }

        r = ___CAST(___UTF_8STRING,
                    ___alloc_rc (___PSP
                                 bytes + 1 + fudge));

        if (r == 0)
          return ___FIX(___STOC_HEAP_OVERFLOW_ERR+arg_num);

        p = r;

        for (i=0; i<n; i++)
          ___UTF_8_put (&p, ___ORD(___STRINGREF(obj,___FIX(i))));

        *p = 0;

        *x = ___CAST(void*,r);

        break;
      }

    case ___CHAR_ENCODING_UTF_16:
      {
        ___SIZE_T i, bytes, n;
        ___UTF_16STRING r;
        ___UTF_16STRING p;

        bytes = 0;
        n = ___INT(___STRINGLENGTH(obj));

        for (i=0; i<n; i++)
          {
            ___UCS_4 c = ___ORD(___STRINGREF(obj,___FIX(i)));
            if (c > 0xffff)
              bytes += 4;
            else if ((c > 0 && c <= 0xd7ff) || c > 0xdbff)
              bytes += 2;
            else
              return ___FIX(___STOC_UTF_16STRING_ERR+arg_num);
          }

        r = ___CAST(___UTF_16STRING,
                    ___alloc_rc (___PSP
                                 bytes + 2 + fudge));

        if (r == 0)
          return ___FIX(___STOC_HEAP_OVERFLOW_ERR+arg_num);

        p = r;

        for (i=0; i<n; i++)
          {
            ___UCS_4 c = ___ORD(___STRINGREF(obj,___FIX(i)));
            if (c > 0xffff)
              {
                c -= 0x10000;
                *p++ = 0xd800 + ((c>>10)&0x3ff);
                *p++ = 0xdc00 + (c&0x3ff);
              }
            else
              *p++ = c;
          }

        *p = 0;

        *x = ___CAST(void*,r);

        break;
      }

    case ___CHAR_ENCODING_UCS_2:
      {
        ___SIZE_T i, n;
        ___UCS_2STRING r;

        n = ___INT(___STRINGLENGTH(obj));
        r = ___CAST(___UCS_2STRING,
                    ___alloc_rc (___PSP
                                 (n + 1 + fudge) * sizeof (___UCS_2)));

        if (r == 0)
          return ___FIX(___STOC_HEAP_OVERFLOW_ERR+arg_num);

        for (i=0; i<n; i++)
          {
            ___UCS_4 c = ___ORD(___STRINGREF(obj,___FIX(i)));
            if (c == 0 || c > 0xffff) /* UCS-2 is 16 bits */
              {
                ___release_rc (r);
                return ___FIX(___STOC_UCS_2STRING_ERR+arg_num);
              }
            r[i] = c;
          }

        r[n] = 0;

        *x = ___CAST(void*,r);

        break;
      }

    case ___CHAR_ENCODING_UCS_4:
      {
        ___SIZE_T i, n;
        ___UCS_4STRING r;

        n = ___INT(___STRINGLENGTH(obj));
        r = ___CAST(___UCS_4STRING,
                    ___alloc_rc (___PSP
                                 (n + 1 + fudge) * sizeof (___UCS_4)));

        if (r == 0)
          return ___FIX(___STOC_HEAP_OVERFLOW_ERR+arg_num);

        for (i=0; i<n; i++)
          {
            ___UCS_4 c = ___ORD(___STRINGREF(obj,___FIX(i)));
            if (c == 0 || c > 0x7fffffff) /* UCS-4 is 31 bits */
              {
                ___release_rc (r);
                return ___FIX(___STOC_UCS_4STRING_ERR+arg_num);
              }
            r[i] = c;
          }

        r[n] = 0;

        *x = ___CAST(void*,r);

        break;
      }

    case ___CHAR_ENCODING_WCHAR:
      {
        ___SIZE_T i, n;
        ___WCHARSTRING r;

        n = ___INT(___STRINGLENGTH(obj));
        r = ___CAST(___WCHARSTRING,
                    ___alloc_rc (___PSP
                                 (n + 1 + fudge) * sizeof (___WCHAR)));

        if (r == 0)
          return ___FIX(___STOC_HEAP_OVERFLOW_ERR+arg_num);

        for (i=0; i<n; i++)
          {
#if ___WCHAR_MIN < 0
            ___SM32 c = ___CAST(___SM32,___ORD(___STRINGREF(obj,___FIX(i))));
#else
            ___UM32 c = ___CAST(___UM32,___ORD(___STRINGREF(obj,___FIX(i))));
#endif

            if (c == 0
#if 0 < ___WCHAR_MIN
                || c < ___WCHAR_MIN
#endif
#if ___MAX_CHR > ___WCHAR_MAX
                || c > ___WCHAR_MAX
#endif
                )
              {
                ___release_rc (r);
                return ___FIX(___STOC_WCHARSTRING_ERR+arg_num);
              }

            r[i] = ___CAST(___WCHAR,c);
          }

        r[n] = 0;

        *x = ___CAST(void*,r);

        break;
      }

    case ___CHAR_ENCODING_NATIVE:
      {
        ___SIZE_T i, n;
        char *r;

        n = ___INT(___STRINGLENGTH(obj));
        r = ___CAST(char*,
                    ___alloc_rc (___PSP
                                 n + 1 + fudge));

        if (r == 0)
          return ___FIX(___STOC_HEAP_OVERFLOW_ERR+arg_num);

        for (i=0; i<n; i++)
          {
            ___UCS_4 c = UCS_4_to_uchar (___ORD(___STRINGREF(obj,___FIX(i))));
            if (c == 0 || c > (1<<___CHAR_WIDTH)-1)
              {
                ___release_rc (r);
                return ___FIX(___STOC_CHARSTRING_ERR+arg_num);
              }
            r[i] = c;
          }

        r[n] = 0;

        *x = ___CAST(void*,r);

        break;
      }

    default:
      return ___FIX(___UNKNOWN_ERR);
    }

  return ___FIX(___NO_ERR);
}


/* Convert a Scheme string to a C string. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_STRING)
   ___P((___PSD
         ___SCMOBJ obj,
         void **x,
         int arg_num,
         int char_encoding,
         int fudge),
        (___PSV
         obj,
         x,
         arg_num,
         char_encoding,
         fudge)
___PSDKR
___SCMOBJ obj;
void **x;
int arg_num;
int char_encoding;
int fudge;)
{
  ___SCMOBJ e;

  if (___FALSEP(obj)) /* #f counts as NULL */
    {
      *x = 0;
      return ___FIX(___NO_ERR);
    }

  if ((e = ___SCMOBJ_to_NONNULLSTRING (___PSP obj, x, arg_num, char_encoding, fudge))
      != ___FIX(___NO_ERR))
    if (e == err_code_from_char_encoding (char_encoding, 0, 1, arg_num))
      e = err_code_from_char_encoding (char_encoding, 0, 0, arg_num);

  return e;
}


/* Convert a Scheme list of strings to a nonnull C string list. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLSTRINGLIST)
   ___P((___PSD
         ___SCMOBJ obj,
         void **x,
         int arg_num,
         int char_encoding),
        (___PSV
         obj,
         x,
         arg_num,
         char_encoding)
___PSDKR
___SCMOBJ obj;
void **x;
int arg_num;
int char_encoding;)
{
  ___SCMOBJ ___temp;
  ___SCMOBJ e;
  void **string_list;
  ___SCMOBJ list1;
  ___SCMOBJ list2;
  int len;
  int i;

  if (___FALSEP(obj)) /* #f counts as NULL */
    {
      *x = 0;
      return ___FIX(___NO_ERR);
    }

  list1 = obj;
  list2 = obj;
  len = 0;

  while (___PAIRP(list1)) /* compute length, checking for circular lists */
    {
      list1 = ___CDR(list1);
      len++;
      if (___EQP(list1,list2) || !___PAIRP(list1))
        break;
      list1 = ___CDR(list1);
      list2 = ___CDR(list2);
      len++;
    }

  if (!___NULLP(list1))
    return err_code_from_char_encoding (char_encoding, 0, 2, arg_num);

  string_list = ___CAST(void**,
                        ___alloc_rc (___PSP
                                     (len + 1) * sizeof (void*)));

  if (string_list == 0)
    return ___FIX(___STOC_HEAP_OVERFLOW_ERR+arg_num);

  e = ___FIX(___NO_ERR);
  list1 = obj;
  i = 0;

  while (i < len)
    {
      if ((e = ___SCMOBJ_to_NONNULLSTRING
                 (___PSP
                  ___CAR(list1),
                  &string_list[i],
                  arg_num,
                  char_encoding,
                  0))
          != ___FIX(___NO_ERR))
        {
          if (e == err_code_from_char_encoding (char_encoding, 0, 1, arg_num))
            e = err_code_from_char_encoding (char_encoding, 0, 2, arg_num);
          break;
        }

      i++;
      list1 = ___CDR(list1);
    }

  string_list[i] = 0;

  if (e != ___FIX(___NO_ERR))
    {
      ___release_string_list (string_list);
      return e;
    }

  *x = string_list;

  return ___FIX(___NO_ERR);
}


/* Convert a Scheme string to a C 'char *'. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_CHARSTRING)
   ___P((___PSD
         ___SCMOBJ obj,
         char **x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
char **x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_STRING
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_NATIVE,
              0))
      == ___FIX(___NO_ERR))
    *x = ___CAST(char*,result);

  return e;
}


/* Convert a Scheme string to a nonnull C 'char *'. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLCHARSTRING)
   ___P((___PSD
         ___SCMOBJ obj,
         char **x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
char **x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_NONNULLSTRING
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_NATIVE,
              0))
      == ___FIX(___NO_ERR))
    *x = ___CAST(char*,result);

  return e;
}


/* Convert a Scheme list of strings to a nonnull C 'char *' list. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLCHARSTRINGLIST)
   ___P((___PSD
         ___SCMOBJ obj,
         char ***x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
char ***x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_NONNULLSTRINGLIST
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_NATIVE))
      == ___FIX(___NO_ERR))
    *x = ___CAST(char**,result);

  return e;
}


/* Convert a Scheme string to a C ISO-8859-1 encoded character string. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_ISO_8859_1STRING)
   ___P((___PSD
         ___SCMOBJ obj,
         ___ISO_8859_1STRING *x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___ISO_8859_1STRING *x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_STRING
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_ISO_8859_1,
              0))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___ISO_8859_1STRING,result);

  return e;
}


/* Convert a Scheme string to a nonnull C ISO-8859-1 encoded character string. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLISO_8859_1STRING)
   ___P((___PSD
         ___SCMOBJ obj,
         ___ISO_8859_1STRING *x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___ISO_8859_1STRING *x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_NONNULLSTRING
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_ISO_8859_1,
              0))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___ISO_8859_1STRING,result);

  return e;
}


/* Convert a Scheme list of strings to a nonnull C ISO-8859-1 encoded character string list. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLISO_8859_1STRINGLIST)
   ___P((___PSD
         ___SCMOBJ obj,
         ___ISO_8859_1STRING **x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___ISO_8859_1STRING **x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_NONNULLSTRINGLIST
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_ISO_8859_1))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___ISO_8859_1STRING*,result);

  return e;
}


/* Convert a Scheme string to a C UTF-8 encoded character string. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_UTF_8STRING)
   ___P((___PSD
         ___SCMOBJ obj,
         ___UTF_8STRING *x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___UTF_8STRING *x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_STRING
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_UTF_8,
              0))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___UTF_8STRING,result);

  return e;
}


/* Convert a Scheme string to a nonnull C UTF-8 encoded character string. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLUTF_8STRING)
   ___P((___PSD
         ___SCMOBJ obj,
         ___UTF_8STRING *x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___UTF_8STRING *x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_NONNULLSTRING
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_UTF_8,
              0))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___UTF_8STRING,result);

  return e;
}


/* Convert a Scheme list of strings to a nonnull C UTF-8 encoded character string list. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLUTF_8STRINGLIST)
   ___P((___PSD
         ___SCMOBJ obj,
         ___UTF_8STRING **x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___UTF_8STRING **x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_NONNULLSTRINGLIST
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_UTF_8))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___UTF_8STRING*,result);

  return e;
}


/* Convert a Scheme string to a C UTF-16 encoded character string. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_UTF_16STRING)
   ___P((___PSD
         ___SCMOBJ obj,
         ___UTF_16STRING *x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___UTF_16STRING *x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_STRING
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_UTF_16,
              0))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___UTF_16STRING,result);

  return e;
}


/* Convert a Scheme string to a nonnull C UTF-16 encoded character string. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLUTF_16STRING)
   ___P((___PSD
         ___SCMOBJ obj,
         ___UTF_16STRING *x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___UTF_16STRING *x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_NONNULLSTRING
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_UTF_16,
              0))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___UTF_16STRING,result);

  return e;
}


/* Convert a Scheme list of strings to a nonnull C UTF-16 encoded character string list. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLUTF_16STRINGLIST)
   ___P((___PSD
         ___SCMOBJ obj,
         ___UTF_16STRING **x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___UTF_16STRING **x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_NONNULLSTRINGLIST
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_UTF_16))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___UTF_16STRING*,result);

  return e;
}


/* Convert a Scheme string to a C UCS-2 encoded character string. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_UCS_2STRING)
   ___P((___PSD
         ___SCMOBJ obj,
         ___UCS_2STRING *x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___UCS_2STRING *x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_STRING
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_UCS_2,
              0))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___UCS_2STRING,result);

  return e;
}


/* Convert a Scheme string to a nonnull C UCS-2 encoded character string. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLUCS_2STRING)
   ___P((___PSD
         ___SCMOBJ obj,
         ___UCS_2STRING *x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___UCS_2STRING *x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_NONNULLSTRING
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_UCS_2,
              0))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___UCS_2STRING,result);

  return e;
}


/* Convert a Scheme list of strings to a nonnull C UCS-2 encoded character string list. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLUCS_2STRINGLIST)
   ___P((___PSD
         ___SCMOBJ obj,
         ___UCS_2STRING **x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___UCS_2STRING **x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_NONNULLSTRINGLIST
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_UCS_2))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___UCS_2STRING*,result);

  return e;
}


/* Convert a Scheme string to a C UCS-4 encoded character string. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_UCS_4STRING)
   ___P((___PSD
         ___SCMOBJ obj,
         ___UCS_4STRING *x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___UCS_4STRING *x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_STRING
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_UCS_4,
              0))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___UCS_4STRING,result);

  return e;
}


/* Convert a Scheme string to a nonnull C UCS-4 encoded character string. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLUCS_4STRING)
   ___P((___PSD
         ___SCMOBJ obj,
         ___UCS_4STRING *x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___UCS_4STRING *x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_NONNULLSTRING
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_UCS_4,
              0))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___UCS_4STRING,result);

  return e;
}


/* Convert a Scheme list of strings to a nonnull C UCS-4 encoded character string list. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLUCS_4STRINGLIST)
   ___P((___PSD
         ___SCMOBJ obj,
         ___UCS_4STRING **x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___UCS_4STRING **x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_NONNULLSTRINGLIST
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_UCS_4))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___UCS_4STRING*,result);

  return e;
}


/* Convert a Scheme string to a C ___WCHAR encoded character string. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_WCHARSTRING)
   ___P((___PSD
         ___SCMOBJ obj,
         ___WCHARSTRING *x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___WCHARSTRING *x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_STRING
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_WCHAR,
              0))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___WCHARSTRING,result);

  return e;
}


/* Convert a Scheme string to a nonnull C ___WCHAR encoded character string. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLWCHARSTRING)
   ___P((___PSD
         ___SCMOBJ obj,
         ___WCHARSTRING *x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___WCHARSTRING *x;
int arg_num;)
{
  void *result = 0;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_NONNULLSTRING
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_WCHAR,
              0))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___WCHARSTRING,result);

  return e;
}


/* Convert a Scheme list of strings to a nonnull C ___WCHAR encoded character string list. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLWCHARSTRINGLIST)
   ___P((___PSD
         ___SCMOBJ obj,
         ___WCHARSTRING **x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___WCHARSTRING **x;
int arg_num;)
{
  void *result;
  ___SCMOBJ e;

  if ((e = ___SCMOBJ_to_NONNULLSTRINGLIST
             (___PSP
              obj,
              &result,
              arg_num,
              ___CHAR_ENCODING_WCHAR))
      == ___FIX(___NO_ERR))
    *x = ___CAST(___WCHARSTRING*,result);

  return e;
}


/* Convert a Scheme object to a variant. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_VARIANT)
   ___P((___PSD
         ___SCMOBJ obj,
         ___VARIANT *x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___VARIANT *x;
int arg_num;)
{
  /*
   * Not yet implemented.
   */
  return ___FIX(___STOC_VARIANT_ERR+arg_num);
}


