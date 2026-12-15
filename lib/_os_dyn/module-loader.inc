/*---------------------------------------------------------------------------*/

/* Dynamic code loading. */

/* Ownership is distinct from the terminal state: ordinary cleanup can occur
 * while a standalone process is still running. Cohort pins keep dynamically
 * loaded .o1 FrameSpec/OFD metadata mapped while continuations reference it. */
static int dyn_process_owner = 0;
static int retain_dyn_modules_until_exit = 0;
static ___VOLATILE ___WORD dyn_cohort_pin_count = 0;
#ifdef ___DL_DESCR
static ___VOLATILE ___WORD dyn_dl_list_gate = 0;

static void dyn_dl_list_lock ___PVOID
{
  for (;;)
    {
      ___WORD expected = 0;
      if (___WORD_CAS_ACQUIRE(&dyn_dl_list_gate, expected, 1))
        break;
      ___CPU_RELAX();
    }
}

static void dyn_dl_list_unlock ___PVOID
{
  ___WORD_STORE_RELEASE(&dyn_dl_list_gate, 0);
}
#endif

___EXP_FUNC(void,___dyn_process_set_owner) ___PVOID
{
  dyn_process_owner = 1;
}

___EXP_FUNC(void,___dyn_cohort_pin) ___PVOID
{
  ___WORD_FETCH_ADD_RELEASE(&dyn_cohort_pin_count, 1);
}

___EXP_FUNC(void,___dyn_cohort_unpin) ___PVOID
{
  ___WORD cur = ___WORD_LOAD_ACQUIRE(&dyn_cohort_pin_count);
  while (cur > 0)
    {
      if (___WORD_CAS_ACQUIRE(&dyn_cohort_pin_count, cur, cur - 1))
        break;
      cur = ___WORD_LOAD_ACQUIRE(&dyn_cohort_pin_count);
    }
}

___EXP_FUNC(___WORD,___dyn_cohort_pinned_count) ___PVOID
{
  return ___WORD_LOAD_ACQUIRE(&dyn_cohort_pin_count);
}

void ___dyn_process_prepare_exit ___PVOID
{
  if (dyn_process_owner)
    retain_dyn_modules_until_exit = 1;
}

void ___retain_dyn_modules_until_process_exit ___PVOID
{
  retain_dyn_modules_until_exit = 1;
}


___HIDDEN void setup_dynamic_load ___PVOID
{
#ifdef ___DL_DESCR

  ___dyn_mod.dl_list = 0;

#endif
}


___HIDDEN ___SCMOBJ dynamic_load_module
   ___P((___STRING_TYPE(___DL_PATH_CE_SELECT) cpath,
         ___STRING_TYPE(___DL_LINKERNAME_CE_SELECT) clinkername,
         void **linker),
        (cpath,
         clinkername,
         linker)
___STRING_TYPE(___DL_PATH_CE_SELECT) cpath;
___STRING_TYPE(___DL_LINKERNAME_CE_SELECT) clinkername;
void **linker;)
{
  ___SCMOBJ e;
  ___SCMOBJ result = ___FIX(___UNIMPL_ERR);

#ifndef ___DL_DESCR

  result = ___FIX(___DYNAMIC_LOADING_NOT_AVAILABLE_ERR);

#else

  ___dl_entry *p;

  p = ___CAST(___dl_entry*,
              ___ALLOC_MEM(sizeof (___dl_entry)));

  if (p == 0)
    return ___FIX(___HEAP_OVERFLOW_ERR);

#ifdef USE_shl_load

  p->descr = shl_load (cpath, BIND_IMMEDIATE, 0);

  if (p->descr == 0)
    result = err_code_from_errno ();
  else if (!shl_findsym (&p->descr, clinkername, TYPE_PROCEDURE, linker) &&
           *linker != 0)
    result = ___FIX(___NO_ERR);
  else
    {
      result = ___FIX(___DYNAMIC_LOADING_LOOKUP_ERR);
      shl_unload (p->descr);
    }

#endif

#ifdef USE_LoadLibrary

  p->descr = LoadLibrary (cpath);

  if (p->descr != 0 &&
      (*linker = ___CAST(void*,GetProcAddress (p->descr, clinkername))) != 0)
    result = ___FIX(___NO_ERR);
  else
    {
      result = err_code_from_GetLastError ();

      if (p->descr != 0)
        FreeLibrary (p->descr);
    }

#endif

#ifdef USE_DosLoadModule

  {
    HMODULE hmodule;
    APIRET rc;
    char real_path[280];
    int i;

    e = ___FIX(___NO_ERR);

    i = 0;
    while (cpath[i] != '\0')
      i++;

    if (i <= 4 ||
        cpath[i-1] != 'l' && cpath[i-1] != 'L' ||
        cpath[i-2] != 'l' && cpath[i-2] != 'L' ||
        cpath[i-3] != 'd' && cpath[i-3] != 'D' ||
        cpath[i-4] != '.')
      {
        /* if path doesn't end in ".dll" we must find the real ".dll" path */

        FILE *f = fopen (cpath, "r");

        if (f == 0 || !fgets (real_path, 280, f))
          e = err_code_from_errno ();
        else
          cpath = real_path;

        if (f != 0)
          fclose (f);
      }

    if (e != ___FIX(___NO_ERR))
      result = e;
    else
      {
        char *errmsg = 0;
        char errbuf[256];

        if (DosLoadModule (errbuf, 256, cpath, &hmodule) != NO_ERROR)
          errmsg = errbuf;
        else
          {
            p->descr = hmodule;

            rc = DosQueryProcAddr (hmodule, 0L, clinkername, linker);

            if (rc != NO_ERROR || *linker == 0)
              {
                switch (rc)
                  {
                  case ERROR_INVALID_HANDLE:
                    errmsg = "Invalid handle";
                    break;
                  case ERROR_INVALID_NAME:
                    errmsg = "Invalid name";
                    break;
                  case ERROR_INVALID_ORDINAL:
                    errmsg = "Invalid ordinal";
                    break;
                  case ERROR_ENTRY_IS_CALLGATE:
                    errmsg = "Entry is callgate";
                    break;
                  default:
                    errmsg = "Unknown error";
                    break;
                  }

                DosFreeModule (hmodule);
              }
          }

        if (errmsg != 0)
          {
            if ((e = ___NONNULLCHARSTRING_to_SCMOBJ
                       (___PSTATE,
                        errmsg,
                        &result,
                        ___RETURN_POS))
                != ___FIX(___NO_ERR))
              result = e;
          }
      }
  }

#endif

#ifdef USE_dxe_load

  p->descr = _dxe_load (cpath);

  if ((*linker = p->descr) != 0)
    result = ___FIX(___NO_ERR);
  else
    result = ___FIX(___DYNAMIC_LOADING_LOOKUP_ERR);

#endif

#ifdef USE_GetDiskFragment

  {
    OSErr err;
    Ptr mainadr, procadr;
    Str63 ppath;
    Str255 plinkername;
    Str255 pmsg;
    char msg[256];
    FSSpec spec;

    if (!c2pascal (cpath, ppath, sizeof(ppath)-1))
      *errmsg = "Path is too long";
    else if (!c2pascal (clinkername, plinkername, sizeof(plinkername)-1))
      *errmsg = "Linker name is too long";
    else if (make_ResolvedFSSpec (0, 0, ppath, &spec) != noErr)
      *errmsg = "Invalid path";
    else
      {
        err = GetDiskFragment (&spec, 0, kCFragGoesToEOF, ppath,
                               kPrivateCFragCopy, &p->descr, &mainadr, pmsg);
        if (err != noErr)
          {
            pascal2c (pmsg, msg, 255);
            sprintf (dl_error_buffer,
                     "GetDiskFragment failed with error code %d on \"%s\"",
                     err,
                     msg);
            *errmsg = dl_error_buffer;
          }
        else
          {
            if (FindSymbol (p->descr, plinkername, &procadr, kCodeCFragSymbol)
                != noErr)
              {
                *errmsg = "FindSymbol failed";
                CloseConnection (&p->descr);
              }
            else
              *linker = ___CAST(void*,procadr);
          }
      }
  }

#endif

#ifdef USE_dlopen

#ifdef RTLD_NOW
  p->descr = dlopen (cpath, RTLD_NOW);
#else
  p->descr = dlopen (cpath, 1);
#endif

  if (p->descr != 0 &&
      (*linker = dlsym (p->descr, clinkername)) != 0)
    result = ___FIX(___NO_ERR);
  else
    {
      if ((e = ___NONNULLCHARSTRING_to_SCMOBJ
                 (___PSTATE,
                  ___CAST(char*,dlerror ()),
                  &result,
                  ___RETURN_POS))
          != ___FIX(___NO_ERR))
        result = e;

      if (p->descr != 0)
        dlclose (p->descr);
    }

#endif

#ifdef USE_NSLinkModule

  {
    NSSymbol sym;

    if (NSIsSymbolNameDefined (clinkername))
      {
        sym = NSLookupAndBindSymbol (clinkername);

        if ((*linker = NSAddressOfSymbol (sym)) != 0)
          result = ___FIX(___NO_ERR);
        else
          result = ___FIX(___DYNAMIC_LOADING_LOOKUP_ERR);
      }
    else
      {
        NSObjectFileImage img;
        NSObjectFileImageReturnCode code;

        if ((code = NSCreateObjectFileImageFromFile (cpath, &img))
            == NSObjectFileImageSuccess)
          {
            p->descr = NSLinkModule (img, cpath, NSLINKMODULE_OPTION_BINDNOW);

            if (p->descr != 0 &&
                (sym = NSLookupSymbolInModule (p->descr, clinkername)) != 0 &&
                (*linker = NSAddressOfSymbol (sym)) != 0)
              result = ___FIX(___NO_ERR);
            else
              {
                result = ___FIX(___DYNAMIC_LOADING_LOOKUP_ERR);

                if (p->descr != 0)
                  NSUnLinkModule (p->descr, NSUNLINKMODULE_OPTION_NONE);
              }

            NSDestroyObjectFileImage (img);
          }
        else
          {
            char *errmsg = 0;

            switch (code)
              {
              case NSObjectFileImageFailure:
                errmsg = "(NSObjectFileImageFailure) The operation was not successfully completed";
                break;

              case NSObjectFileImageInappropriateFile:
                errmsg = "(NSObjectFileImageInappropriateFile) The specified Mach-O file is not of a type this function can operate upon";
                break;

              case NSObjectFileImageArch:
                errmsg = "(NSObjectFileImageArch) The specified Mach-O file is for a different CPU architecture";
                break;

              case NSObjectFileImageFormat:
                errmsg = "(NSObjectFileImageFormat) The specified file does not appear to be a Mach-O file";
                break;

              case NSObjectFileImageAccess:
                errmsg = "(NSObjectFileImageAccess) The access permissions for the specified file do not permit the creation of the image";
                break;

              default:
                errmsg = "unknown error returned from NSCreateObjectFileImageFromFile";
                break;
              }

            if (errmsg != 0)
              {
                if ((e = ___NONNULLCHARSTRING_to_SCMOBJ
                           (___PSTATE,
                            errmsg,
                            &result,
                            ___RETURN_POS))
                    != ___FIX(___NO_ERR))
                  result = e;
              }
          }
      }
  }

#endif

  if (result != ___FIX(___NO_ERR))
    ___FREE_MEM(p);
  else
    {
      dyn_dl_list_lock ();
      p->next = ___dyn_mod.dl_list;
      ___dyn_mod.dl_list = p;
      dyn_dl_list_unlock ();
    }

#endif

  if (result != ___FIX(___NO_ERR))
    {
      ___SCMOBJ r = ___make_vector (___PSTATE, 2, ___FAL);

      if (!___FIXNUMP(r))
        {
          ___SCMOBJ linkername;

          if ((e = ___NONNULLSTRING_to_SCMOBJ
                     (___PSTATE,
                      clinkername,
                      &linkername,
                      ___RETURN_POS,
                      ___CE(___DL_LINKERNAME_CE_SELECT)))
              != ___FIX(___NO_ERR))
            ___release_scmobj (r);
          else
            {
              ___processor_state ___ps = ___PSTATE;
              ___VECTORSET(r,___FIX(0),result)
              ___VECTORSET(r,___FIX(1),linkername)
              ___release_scmobj (result);
              ___release_scmobj (linkername);
              result = r;
            }
        }
    }

  return result;
}


