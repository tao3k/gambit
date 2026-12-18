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


