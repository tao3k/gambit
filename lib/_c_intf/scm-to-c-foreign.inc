/* Convert a Scheme foreign object to a C pointer. */

___HIDDEN int can_convert_foreign_type
   ___P((___SCMOBJ src_tags,
         ___SCMOBJ dest_tags),
        (src_tags,
         dest_tags)
___SCMOBJ src_tags;
___SCMOBJ dest_tags;)
{
  ___SCMOBJ tag;
  ___SCMOBJ probe;
  ___SCMOBJ ___temp;

  if (src_tags == ___FAL || /* source type == void* */
      dest_tags == ___FAL) /* destination type == void* */
    return 1;

  tag = ___CAR(src_tags);
  probe = dest_tags;

  while (probe != ___NUL)
    {
      if (___EQP(tag,___CAR(probe)))
        return 1;
      probe = ___CDR(probe);
    }

  return 0;
}

         
___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_POINTER)
   ___P((___PSD
         ___SCMOBJ obj,
         void **x,
         ___SCMOBJ tags,
         int arg_num),
        (___PSV
         obj,
         x,
         tags,
         arg_num)
___PSDKR
___SCMOBJ obj;
void **x;
___SCMOBJ tags;
int arg_num;)
{
  ___SCMOBJ ___temp;

  if (___FALSEP(obj)) /* #f counts as NULL */
    {
      *x = 0;
      return ___FIX(___NO_ERR);
    }

  if (!___TESTSUBTYPE(obj,___sFOREIGN) ||
      !can_convert_foreign_type (___FOREIGN_TAGS_FIELD(obj), tags))
    return ___FIX(___STOC_POINTER_ERR+arg_num);

  *x = ___CAST(void*,___FOREIGN_PTR_FIELD(obj));
  return ___FIX(___NO_ERR);
}


/* Convert a Scheme foreign object to a nonnull C pointer. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLPOINTER)
   ___P((___PSD
         ___SCMOBJ obj,
         void **x,
         ___SCMOBJ tags,
         int arg_num),
        (___PSV
         obj,
         x,
         tags,
         arg_num)
___PSDKR
___SCMOBJ obj;
void **x;
___SCMOBJ tags;
int arg_num;)
{
  if (___SCMOBJ_to_POINTER (___PSP obj, x, tags, arg_num) != ___FIX(___NO_ERR) ||
      *x == 0)
    return ___FIX(___STOC_NONNULLPOINTER_ERR+arg_num);
  return ___FIX(___NO_ERR);
}


/* Convert a Scheme procedure to a C function. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_FUNCTION)
   ___P((___PSD
         ___SCMOBJ obj,
         void *converter,
         void **x,
         int arg_num),
        (___PSV
         obj,
         converter,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
void *converter;
void **x;
int arg_num;)
{
  ___SCMOBJ ___temp;

  if (___FALSEP(obj)) /* #f counts as NULL */
    *x = 0;
  else if (!___PROCEDUREP(obj))
    return ___FIX(___STOC_FUNCTION_ERR+arg_num);
  else
    {
      ___WORD *body = ___SUBTYPED_TO_BODY(obj);

      /*
       * Check if the Scheme procedure was defined with a c-define
       * form (in this case a statically allocated C function can be
       * used).
       */

      if (body[___LABEL_ENTRY_OR_DESCR] != obj /* closure? */
          || !___TESTHEADERTAG(body[-___LABEL_SIZE-1],___sVECTOR)/* not INTRO label? */
          || (*x = ___CAST(void*,body[-___LABEL_SIZE+___LABEL_HOST]))
             == 0) /* not "c-define"d? */
        {
          /*
           * The Scheme procedure was not defined with a c-define
           * form.  To convert the Scheme procedure to a C function we
           * have to dynamically allocate a "C closure" (this dynamic
           * code generation only works on some platforms).
           */

          if ((*x = ___make_c_closure (obj, converter)) == 0)
            return ___FIX(___STOC_FUNCTION_ERR+arg_num);
        }
    }

  return ___FIX(___NO_ERR);
}


/* Convert a Scheme procedure to a nonnull C function. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_NONNULLFUNCTION)
   ___P((___PSD
         ___SCMOBJ obj,
         void *converter,
         void **x,
         int arg_num),
        (___PSV
         obj,
         converter,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
void *converter;
void **x;
int arg_num;)
{
  if (___SCMOBJ_to_FUNCTION (___PSP obj, converter, x, arg_num)
      != ___FIX(___NO_ERR) ||
      *x == 0)
    return ___FIX(___STOC_NONNULLFUNCTION_ERR+arg_num);
  return ___FIX(___NO_ERR);
}


/* Convert a Scheme extended boolean to a C boolean. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_BOOL)
   ___P((___PSD
         ___SCMOBJ obj,
         ___BOOL *x,
         int arg_num),
        (___PSV
         obj,
         x,
         arg_num)
___PSDKR
___SCMOBJ obj;
___BOOL *x;
int arg_num;)
{
  *x = !___FALSEP(obj); /* #f is false, everything else counts as true */
  return ___FIX(___NO_ERR);
}


/* Convert a Scheme foreign object to a C struct pointer. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_STRUCT)
   ___P((___PSD
         ___SCMOBJ obj,
         void **x,
         ___SCMOBJ tags,
         int arg_num),
        (___PSV
         obj,
         x,
         tags,
         arg_num)
___PSDKR
___SCMOBJ obj;
void **x;
___SCMOBJ tags;
int arg_num;)
{
  ___SCMOBJ ___temp;

  if (!___TESTSUBTYPE(obj,___sFOREIGN) ||
      !can_convert_foreign_type (___FOREIGN_TAGS_FIELD(obj), tags))
    return ___FIX(___STOC_STRUCT_ERR+arg_num);

  *x = ___CAST(void*,___FOREIGN_PTR_FIELD(obj));
  return ___FIX(___NO_ERR);
}


/* Convert a Scheme foreign object to a C union pointer. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_UNION)
   ___P((___PSD
         ___SCMOBJ obj,
         void **x,
         ___SCMOBJ tags,
         int arg_num),
        (___PSV
         obj,
         x,
         tags,
         arg_num)
___PSDKR
___SCMOBJ obj;
void **x;
___SCMOBJ tags;
int arg_num;)
{
  ___SCMOBJ ___temp;

  if (!___TESTSUBTYPE(obj,___sFOREIGN) ||
      !can_convert_foreign_type (___FOREIGN_TAGS_FIELD(obj), tags))
    return ___FIX(___STOC_UNION_ERR+arg_num);

  *x = ___CAST(void*,___FOREIGN_PTR_FIELD(obj));
  return ___FIX(___NO_ERR);
}


/* Convert a Scheme foreign object to a C type pointer. */

___EXP_FUNC(___SCMOBJ,___SCMOBJ_to_TYPE)
   ___P((___PSD
         ___SCMOBJ obj,
         void **x,
         ___SCMOBJ tags,
         int arg_num),
        (___PSV
         obj,
         x,
         tags,
         arg_num)
___PSDKR
___SCMOBJ obj;
void **x;
___SCMOBJ tags;
int arg_num;)
{
  ___SCMOBJ ___temp;

  if (!___TESTSUBTYPE(obj,___sFOREIGN) ||
      !can_convert_foreign_type (___FOREIGN_TAGS_FIELD(obj), tags))
    return ___FIX(___STOC_TYPE_ERR+arg_num);

  *x = ___CAST(void*,___FOREIGN_PTR_FIELD(obj));
  return ___FIX(___NO_ERR);
}


/* Error code generation. */

___SCMOBJ err_code_from_char_encoding
   ___P((int char_encoding,
         ___BOOL ctos,
         int type,
         int arg_num),
        (char_encoding,
         ctos,
         type,
         arg_num)
int char_encoding;
___BOOL ctos;
int type;
int arg_num;)
{
  ___SCMOBJ *t;

  switch (char_encoding)
    {
    case ___CHAR_ENCODING_ISO_8859_1:
      {
        static ___SCMOBJ tbl[6] =
          { ___FIX(___STOC_ISO_8859_1STRING_ERR),
            ___FIX(___STOC_NONNULLISO_8859_1STRING_ERR),
            ___FIX(___STOC_NONNULLISO_8859_1STRINGLIST_ERR),
            ___FIX(___CTOS_ISO_8859_1STRING_ERR),
            ___FIX(___CTOS_NONNULLISO_8859_1STRING_ERR),
            ___FIX(___CTOS_NONNULLISO_8859_1STRINGLIST_ERR)
          };
        t = tbl;
        break;
      }
    case ___CHAR_ENCODING_UTF_8:
      {
        static ___SCMOBJ tbl[6] =
          { ___FIX(___STOC_UTF_8STRING_ERR),
            ___FIX(___STOC_NONNULLUTF_8STRING_ERR),
            ___FIX(___STOC_NONNULLUTF_8STRINGLIST_ERR),
            ___FIX(___CTOS_UTF_8STRING_ERR),
            ___FIX(___CTOS_NONNULLUTF_8STRING_ERR),
            ___FIX(___CTOS_NONNULLUTF_8STRINGLIST_ERR)
          };
        t = tbl;
        break;
      }
    case ___CHAR_ENCODING_UTF_16:
      {
        static ___SCMOBJ tbl[6] =
          { ___FIX(___STOC_UTF_16STRING_ERR),
            ___FIX(___STOC_NONNULLUTF_16STRING_ERR),
            ___FIX(___STOC_NONNULLUTF_16STRINGLIST_ERR),
            ___FIX(___CTOS_UTF_16STRING_ERR),
            ___FIX(___CTOS_NONNULLUTF_16STRING_ERR),
            ___FIX(___CTOS_NONNULLUTF_16STRINGLIST_ERR)
          };
        t = tbl;
        break;
      }
    case ___CHAR_ENCODING_UCS_2:
      {
        static ___SCMOBJ tbl[6] =
          { ___FIX(___STOC_UCS_2STRING_ERR),
            ___FIX(___STOC_NONNULLUCS_2STRING_ERR),
            ___FIX(___STOC_NONNULLUCS_2STRINGLIST_ERR),
            ___FIX(___CTOS_UCS_2STRING_ERR),
            ___FIX(___CTOS_NONNULLUCS_2STRING_ERR),
            ___FIX(___CTOS_NONNULLUCS_2STRINGLIST_ERR)
          };
        t = tbl;
        break;
      }
    case ___CHAR_ENCODING_UCS_4:
      {
        static ___SCMOBJ tbl[6] =
          { ___FIX(___STOC_UCS_4STRING_ERR),
            ___FIX(___STOC_NONNULLUCS_4STRING_ERR),
            ___FIX(___STOC_NONNULLUCS_4STRINGLIST_ERR),
            ___FIX(___CTOS_UCS_4STRING_ERR),
            ___FIX(___CTOS_NONNULLUCS_4STRING_ERR),
            ___FIX(___CTOS_NONNULLUCS_4STRINGLIST_ERR)
          };
        t = tbl;
        break;
      }
    case ___CHAR_ENCODING_WCHAR:
      {
        static ___SCMOBJ tbl[6] =
          { ___FIX(___STOC_WCHARSTRING_ERR),
            ___FIX(___STOC_NONNULLWCHARSTRING_ERR),
            ___FIX(___STOC_NONNULLWCHARSTRINGLIST_ERR),
            ___FIX(___CTOS_WCHARSTRING_ERR),
            ___FIX(___CTOS_NONNULLWCHARSTRING_ERR),
            ___FIX(___CTOS_NONNULLWCHARSTRINGLIST_ERR)
          };
        t = tbl;
        break;
      }
    case ___CHAR_ENCODING_NATIVE:
    default:
      {
        static ___SCMOBJ tbl[6] =
          { ___FIX(___STOC_CHARSTRING_ERR),
            ___FIX(___STOC_NONNULLCHARSTRING_ERR),
            ___FIX(___STOC_NONNULLCHARSTRINGLIST_ERR),
            ___FIX(___CTOS_CHARSTRING_ERR),
            ___FIX(___CTOS_NONNULLCHARSTRING_ERR),
            ___FIX(___CTOS_NONNULLCHARSTRINGLIST_ERR)
          };
        t = tbl;
        break;
      }
    }

  return ___FIXADD(t[ctos*3 + type], ___FIX(arg_num));
}


