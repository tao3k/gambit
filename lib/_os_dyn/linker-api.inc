___HIDDEN void cleanup_dynamic_load ___PVOID
{
#ifndef ___DONT_UNLOAD_DYN_CODE

/*
 * When the --fprofile-arcs option of gcc is used, shared libraries
 * must not be unloaded, otherwise a segmentation fault occurs on
 * program exit (specifically when gcov_exit is called).
 */

#ifdef ___DL_DESCR

  {
    ___BOOL cohort_pinned = (___WORD_LOAD_ACQUIRE(&dyn_cohort_pin_count) > 0);
    ___dl_entry *p;

    dyn_dl_list_lock ();
    p = ___dyn_mod.dl_list;
    if (!cohort_pinned)
      ___dyn_mod.dl_list = 0;
    dyn_dl_list_unlock ();

    if (cohort_pinned)
      return;

    while (p != 0)
      {
        ___dl_entry *next = p->next;

#ifdef USE_shl_load
        shl_unload (p->descr);
#endif

#ifdef USE_LoadLibrary
        FreeLibrary (p->descr);
#endif

#ifdef USE_DosLoadModule
        DosFreeModule (p->descr);
#endif

#ifdef USE_dxe_load
#endif

#ifdef USE_GetDiskFragment
        CloseConnection (&p->descr);
#endif

#ifdef USE_dlopen
#ifdef __APPLE__
        if (!retain_dyn_modules_until_exit)
#endif
          dlclose (p->descr);
#endif

#ifdef USE_NSLinkModule
        NSUnLinkModule (p->descr, NSUNLINKMODULE_OPTION_NONE);
#endif

        ___FREE_MEM(p);
        p = next;
      }
  }

#endif

#endif
}


___HIDDEN char c_id_prefix[] =
#ifdef ___IMPORTED_ID_PREFIX
___IMPORTED_ID_PREFIX
#endif
___C_ID_PREFIX "LNK_";

#define c_id_prefix_length (sizeof (c_id_prefix) - 1)

___HIDDEN char c_id_suffix[] =
#ifdef ___IMPORTED_ID_SUFFIX
___IMPORTED_ID_SUFFIX
#endif
"";

#define c_id_suffix_length (sizeof (c_id_suffix) - 1)

___HIDDEN char hex_digits[] = "0123456789abcdef";

#define c_id_subsequent(c) \
(((c)>='A'&&(c)<='Z') || \
 ((c)>='a'&&(c)<='z') || \
 ((c)>='0'&&(c)<='9') || \
 ((c)=='_'))


___HIDDEN ___SCMOBJ ___SCMOBJ_to_LINKERNAMESTRING
   ___P((___SCMOBJ obj,
         void **x,
         int arg_num),
        (obj,
         x,
         arg_num)
___SCMOBJ obj;
void **x;
int arg_num;)
{
  ___STRING_TYPE(___DL_LINKERNAME_CE_SELECT) r;
  int len;
  int i;
  int j;
  ___SCMOBJ ___temp; /* used by ___STRINGP */

  if (!___STRINGP(obj))
    return ___FIX(___DL_LINKERNAME_CE_SELECT(___STOC_NONNULLISO_8859_1STRING_ERR,
                                             ___STOC_NONNULLUTF_8STRING_ERR,
                                             ___STOC_NONNULLUCS_2STRING_ERR,
                                             ___STOC_NONNULLUCS_4STRING_ERR,
                                             ___STOC_NONNULLWCHARSTRING_ERR,
                                             ___STOC_NONNULLCHARSTRING_ERR)
                  + arg_num);

  len = ___INT(___STRINGLENGTH(obj));
  i = len - 1;
  j = c_id_prefix_length + c_id_suffix_length;

  for (i=len-1; i>=0; i--)
    {
      ___UCS_4 c = ___ORD(___STRINGREF(obj,___FIX(i)));
      if (c == '_')
        j += 2;
      else if (c_id_subsequent(c))
        j++;
      else
        {
          j += 3;
          while (c > 15)
            {
              c >>= 4;
              j++;
            }
        }
    }

  r = ___CAST(___STRING_TYPE(___DL_LINKERNAME_CE_SELECT),
              ___ALLOC_MEM((j+1) *
                           sizeof (___CHAR_TYPE(___DL_LINKERNAME_CE_SELECT))));

  if (r == 0)
    return ___FIX(___STOC_HEAP_OVERFLOW_ERR+arg_num);

  r[j--] = '\0';

  i = c_id_suffix_length;

  while (i > 0)
    r[j--] = c_id_suffix[--i];

  for (i=len-1; i>=0; i--)
    {
      ___UCS_4 c = ___ORD(___STRINGREF(obj,___FIX(i)));
      if (c == '_')
        {
          r[j--] = '_';
          r[j--] = '_';
        }
      else if (c_id_subsequent(c))
        r[j--] = c;
      else
        {
          r[j--] = '_';
          do
            {
              r[j--] = hex_digits[c & 15];
              c >>= 4;
            } while (c != 0);
          r[j--] = '_';
        }
    }

  for (i=c_id_prefix_length-1; i>=0; i--)
    r[j--] = c_id_prefix[i];

  *x = r;

  return ___FIX(___NO_ERR);
}


___SCMOBJ ___dynamic_load
   ___P((___SCMOBJ path,
         ___SCMOBJ linkername,
         void **linker),
        (path,
         linkername,
         linker)
___SCMOBJ path;
___SCMOBJ linkername;
void **linker;)
{
  ___SCMOBJ e;
  ___SCMOBJ result;
  void *cpath;
  void *clinkername;

  if ((e = ___SCMOBJ_to_NONNULLSTRING
             (___PSA(___PSTATE)
              path,
              &cpath,
              1,
              ___CE(___DL_PATH_CE_SELECT),
              0))
      != ___FIX(___NO_ERR))
    result = e;
  else
    {
      if ((e = ___SCMOBJ_to_LINKERNAMESTRING
                 (linkername,
                  &clinkername,
                  2))
          != ___FIX(___NO_ERR))
        result = e;
      else
        {
          result = dynamic_load_module
                     (___CAST(___STRING_TYPE(___DL_PATH_CE_SELECT),cpath),
                      ___CAST(___STRING_TYPE(___DL_LINKERNAME_CE_SELECT),clinkername),
                      linker);

          /* TODO: check if should do ___release_scmobj (result); to avoid memory leak */

          ___FREE_MEM(clinkername);
        }

      ___release_string (cpath);
    }

  return result;
}


