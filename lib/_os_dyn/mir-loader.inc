/* File: "_os_dyn/mir-loader.inc" */

/*
 * Self-contained Direct-MIR dynamic module header, in-process JIT loading,
 * symbol resolution, and unload cleanup.
 */

#if defined(USE_dlopen) && ___WORD_WIDTH == 64

typedef struct ___gmir_module_header
  {
    ___WORD magic;
    ___WORD abi_version;
    ___WORD label_size;
    ___WORD abi_flags;
    ___UTF_8STRING name;
    ___UTF_8STRING script_line;
    ___FAKEWORD *glotbl;        ___WORD glocount;   ___WORD supcount;   ___UTF_8STRING *glo_names;
    ___FAKEWORD *symtbl;        ___WORD symcount;   ___UTF_8STRING *sym_names;
    ___FAKEWORD *keytbl;        ___WORD keycount;   ___UTF_8STRING *key_names;
    ___WORD *lp;
    ___label_struct *lbltbl;    ___WORD lblcount;
    ___WORD *ofdtbl;            ___WORD ofd_length;
    ___WORD *cnstbl;            ___WORD cnscount;
    ___FAKEWORD *subtbl;        ___WORD subcount;
    ___WORD (*setup_mod) ___PVOID;
    ___WORD (*init_mod) ___P((___PSDNC),());
    ___SCMOBJ moddescr;
    void **mir_hosts;
    void *cached_wrapper;
  } ___gmir_module_header;

___HIDDEN const char *gmir_target_name = 0;
___HIDDEN void *gmir_target_addr = 0;

___HIDDEN ___mod_or_lnk ___gmir_entry_trampoline (___global_state ___gs,
                                                  ___gmir_module_header *hdr)
{
  ___gmir_mod_wrapper *w;
  (void)___gs;

  if (hdr == 0)
    return 0;

  if (hdr->cached_wrapper != 0)
    return (___mod_or_lnk)&((___gmir_mod_wrapper *)hdr->cached_wrapper)->mod;

  w = (___gmir_mod_wrapper *)___ALLOC_MEM(sizeof (___gmir_mod_wrapper));
  if (w == 0)
    return 0;

  memset (w, 0, sizeof (___gmir_mod_wrapper));

  w->mod.version = (int)hdr->abi_version;
  w->mod.kind = ___MODULE_KIND;
  if (hdr->magic == ___GMIR_HDR_MAGIC &&
      hdr->label_size == ___LABEL_SIZE &&
      hdr->abi_flags == gmir_expected_abi_flags ())
    {
      w->mod.sizeof_module_struct = (int)sizeof (___module_struct);
      w->mod.sizeof_global_state_struct = (int)sizeof (___global_state_struct);
      w->mod.sizeof_virtual_machine_state_struct = (int)sizeof (___virtual_machine_state_struct);
      w->mod.sizeof_processor_state_struct = (int)sizeof (___processor_state_struct);
    }
  else
    {
      /* Trigger Gambit's native module ABI check error path. */
      w->mod.sizeof_module_struct = 0;
    }

  w->mod.name = hdr->name;
  w->mod.flags = 0;
  w->mod.glotbl = hdr->glotbl;
  w->mod.glocount = (int)hdr->glocount;
  w->mod.supcount = (int)hdr->supcount;
  w->mod.glo_names = hdr->glo_names;
  w->mod.symtbl = hdr->symtbl;
  w->mod.symcount = (int)hdr->symcount;
  w->mod.sym_names = hdr->sym_names;
  w->mod.keytbl = hdr->keytbl;
  w->mod.keycount = (int)hdr->keycount;
  w->mod.key_names = hdr->key_names;
  w->mod.lp = hdr->lp;
  w->mod.lbltbl = hdr->lbltbl;
  w->mod.lblcount = (int)hdr->lblcount;
  w->mod.ofdtbl = hdr->ofdtbl;
  w->mod.ofd_length = (int)hdr->ofd_length;
  w->mod.cnstbl = hdr->cnstbl;
  w->mod.cnscount = (int)hdr->cnscount;
  w->mod.subtbl = hdr->subtbl;
  w->mod.subcount = (int)hdr->subcount;
  w->mod.setup_mod = hdr->setup_mod;
  w->mod.init_mod = hdr->init_mod;
  w->mod.script_line = hdr->script_line;
  w->mod.next = 0;
  w->mod.moddescr = hdr->moddescr;
  w->mir_hosts = hdr->mir_hosts;

  GMIR_LOCK ();
  w->next = gmir_wrappers_head;
  gmir_wrappers_head = w;
  GMIR_UNLOCK ();

  hdr->cached_wrapper = w;
  return (___mod_or_lnk)&w->mod;
}

___HIDDEN void gmir_set_interface (void *ctx, void *func_item)
{
  if (func_item == 0)
    gmir_api.set_gen_interface (ctx, 0);
  else
    {
      void *addr = gmir_api.gen (ctx, func_item);
      if (gmir_target_name != 0)
        {
          const char *iname = gmir_api.item_name (ctx, func_item);
          if (iname != 0 && strcmp (iname, gmir_target_name) == 0)
            gmir_target_addr = addr;
        }
    }
}

___HIDDEN void *gmir_import_resolver (const char *name)
{
  static const char *const libm_syms[] = {
    "sin", "cos", "tan", "asin", "acos", "atan", "atan2",
    "sinh", "cosh", "tanh", "asinh", "acosh", "atanh",
    "exp", "expm1", "log", "log1p", "sqrt", "pow",
    "floor", "ceil", "trunc", "round", "rint", "nearbyint",
    "fabs", "fmod", "hypot", "scalbn", "ilogb", "copysign",
    0
  };
  int i;

  if (strcmp (name, "___gmir_entry_trampoline") == 0)
    return (void *)&___gmir_entry_trampoline;

#if ___GMIR_USE_BRIDGE
  if (strcmp (name, "___mir_preserve_none_bridge") == 0)
    return (void *)&___mir_preserve_none_bridge;
#endif

  if (strcmp (name, "___trunc") == 0)
    return (void *)&___trunc;
  if (strcmp (name, "___round") == 0)
    return (void *)&___round;
  if (strcmp (name, "___copysign") == 0)
    return (void *)&___copysign;
  if (strcmp (name, "___mir_vector_cas") == 0)
    return (void *)&___mir_vector_cas;
  if (strcmp (name, "___mir_processor") == 0)
    return (void *)&___mir_processor;
  if (strcmp (name, "___mir_primitive_lock") == 0)
    return (void *)&___mir_primitive_lock;
  if (strcmp (name, "___mir_primitive_unlock") == 0)
    return (void *)&___mir_primitive_unlock;

  for (i = 0; libm_syms[i] != 0; i++)
    if (strcmp (name, libm_syms[i]) == 0)
      return dlsym (RTLD_DEFAULT, name);

  return 0;
}

___HIDDEN int gmir_try_load_file (const char *cpath,
                                  const char *clinkername,
                                  ___dl_entry *p,
                                  void **linker,
                                  ___SCMOBJ *result)
{
  FILE *volatile f;
  char magic[___GMIR_FILE_MAGIC_LEN];
  int is_bin = 0;
  long fsize;
  char *volatile buf = 0;
  size_t nread;
  void *volatile ctx = 0;
  volatile int gen_active = 0;
  void **mod_list;
  void *mod;
  ___SCMOBJ e;

  f = fopen (cpath, "rb");
  if (f == 0)
    return 0;

  if (fread (magic, 1, ___GMIR_FILE_MAGIC_LEN, f) != ___GMIR_FILE_MAGIC_LEN)
    {
      fclose (f);
      return 0;
    }

  if (memcmp (magic, ___GMIR_BIN_MAGIC, ___GMIR_FILE_MAGIC_LEN) == 0)
    is_bin = 1;
  else if (memcmp (magic, ___GMIR_FILE_MAGIC, ___GMIR_FILE_MAGIC_LEN) != 0)
    {
      fclose (f);
      return 0;
    }

  if (!is_bin)
    {
      if (fseek (f, 0, SEEK_END) != 0 || (fsize = ftell (f)) < ___GMIR_FILE_MAGIC_LEN ||
          fseek (f, ___GMIR_FILE_MAGIC_LEN, SEEK_SET) != 0)
        {
          fclose (f);
          if ((e = ___NONNULLCHARSTRING_to_SCMOBJ
                     (___PSTATE, "Direct-MIR loader failed to size module file",
                      result, ___RETURN_POS)) != ___FIX(___NO_ERR))
            *result = e;
          return 1;
        }

      {
        size_t body_len = (size_t)(fsize - ___GMIR_FILE_MAGIC_LEN);
        buf = (char *)___ALLOC_MEM(body_len + 1);
        if (buf == 0)
          {
            fclose (f);
            *result = ___FIX(___HEAP_OVERFLOW_ERR);
            return 1;
          }
        nread = fread (buf, 1, body_len, f);
        fclose (f);
        f = 0;
        buf[nread] = '\0';
      }
    }

  GMIR_LOCK ();

  if (!gmir_ensure_libmir_locked () || (is_bin && gmir_api.read_bin == 0))
    {
      GMIR_UNLOCK ();
      if (f != 0)
        fclose (f);
      if (buf != 0)
        ___FREE_MEM((void *)buf);
      if ((e = ___NONNULLCHARSTRING_to_SCMOBJ
                 (___PSTATE, "Direct-MIR module requires libmir (set GAMBIT_LIBMIR or install libmir)",
                  result, ___RETURN_POS)) != ___FIX(___NO_ERR))
        *result = e;
      return 1;
    }

  gmir_err_msg[0] = '\0';
  if (setjmp (gmir_err_jmp) != 0)
    {
      if (gen_active && ctx != 0)
        gmir_api.gen_finish (ctx);
      if (ctx != 0)
        gmir_api.finish_ctx (ctx);
      GMIR_UNLOCK ();
      if (f != 0)
        {
          fclose (f);
          f = 0;
        }
      if (buf != 0)
        {
          ___FREE_MEM((void *)buf);
          buf = 0;
        }
      if ((e = ___NONNULLCHARSTRING_to_SCMOBJ
                 (___PSTATE,
                  gmir_err_msg[0] != '\0' ? gmir_err_msg : "Direct-MIR load error",
                  result, ___RETURN_POS)) != ___FIX(___NO_ERR))
        *result = e;
      return 1;
    }

  ctx = gmir_api.init_ctx (0, 0);
  if (ctx == 0)
    {
      GMIR_UNLOCK ();
      if (f != 0)
        fclose (f);
      if (buf != 0)
        ___FREE_MEM((void *)buf);
      *result = ___FIX(___HEAP_OVERFLOW_ERR);
      return 1;
    }

  gmir_api.set_error_func (ctx, gmir_error_handler);
  if (is_bin)
    {
      gmir_api.read_bin (ctx, f);
      fclose (f);
      f = 0;
    }
  else
    {
      gmir_api.scan_string (ctx, buf);
      ___FREE_MEM((void *)buf);
      buf = 0;
    }

  mod_list = gmir_api.get_module_list (ctx);
  mod = (mod_list != 0) ? mod_list[0] : 0;
  if (mod == 0)
    {
      gmir_api.finish_ctx (ctx);
      GMIR_UNLOCK ();
      if ((e = ___NONNULLCHARSTRING_to_SCMOBJ
                 (___PSTATE, "Direct-MIR module file contains no MIR module",
                  result, ___RETURN_POS)) != ___FIX(___NO_ERR))
        *result = e;
      return 1;
    }

  gmir_api.load_module (ctx, mod);
  gmir_api.gen_init (ctx);
  gen_active = 1;
  gmir_api.gen_set_opt_level (ctx, gmir_opt_level ());
  gmir_target_name = clinkername;
  gmir_target_addr = 0;
  gmir_api.link (ctx, gmir_set_interface, gmir_import_resolver);
  gmir_target_name = 0;
  gmir_api.gen_finish (ctx);
  gen_active = 0;

  if (gmir_target_addr == 0)
    {
      gmir_api.finish_ctx (ctx);
      GMIR_UNLOCK ();
      *result = ___FIX(___DYNAMIC_LOADING_LOOKUP_ERR);
      return 1;
    }

  p->descr = 0;
  p->mir_ctx = ctx;
  *linker = gmir_target_addr;
  *result = ___FIX(___NO_ERR);

  GMIR_UNLOCK ();
  return 1;
}

___HIDDEN void gmir_finish_ctx (void *ctx)
{
  if (ctx != 0 && gmir_api.state == 1 && gmir_api.finish_ctx != 0)
    gmir_api.finish_ctx (ctx);
}

___HIDDEN void gmir_cleanup_all ___PVOID
{
  ___gmir_mod_wrapper *w;
  ___gmir_range_table *t;

  GMIR_LOCK ();

#if defined(__GNUC__) || defined(__clang__)
  t = __atomic_load_n (&gmir_ranges_cur, __ATOMIC_ACQUIRE);
  __atomic_store_n (&gmir_ranges_cur, (___gmir_range_table *)0, __ATOMIC_RELEASE);
#else
  t = gmir_ranges_cur;
  gmir_ranges_cur = 0;
#endif
  gmir_ranges_epoch++;

  if (t != 0)
    ___FREE_MEM(t);

  t = gmir_ranges_retired;
  while (t != 0)
    {
      ___gmir_range_table *next = t->retired_next;
      ___FREE_MEM(t);
      t = next;
    }
  gmir_ranges_retired = 0;

  w = gmir_wrappers_head;
  while (w != 0)
    {
      ___gmir_mod_wrapper *next = w->next;
      ___FREE_MEM(w);
      w = next;
    }
  gmir_wrappers_head = 0;

  GMIR_UNLOCK ();
}

#endif /* USE_dlopen && ___WORD_WIDTH == 64 */

/*
 * Repack an emitted "#!GMIR1\n" text dynamic module file in place into
 * compressed binary "#!GMIRB\n" via libmir's MIR_write. Atomic via temp
 * sibling + rename; leaves the original text file intact on any failure.
 */
___EXP_FUNC(___BOOL,___mir_pack_o1_file)
   ___P((const char *cpath),
        (cpath)
const char *cpath;)
{
#if defined(USE_dlopen) && ___WORD_WIDTH == 64 && !(defined(___GENERATIONAL_GC) && ___GENERATIONAL_GC)
  static unsigned long gmir_pack_seq = 0;
  unsigned long seq;
  FILE *f = 0;
  FILE *volatile out = 0;
  char magic[___GMIR_FILE_MAGIC_LEN];
  long fsize;
  char *volatile buf = 0;
  char *volatile tmp_path = 0;
  void *volatile ctx = 0;
  size_t plen;

  if (cpath == 0 || cpath[0] == '\0')
    return 0;

  f = fopen (cpath, "rb");
  if (f == 0)
    return 0;

  if (fread (magic, 1, ___GMIR_FILE_MAGIC_LEN, f) != ___GMIR_FILE_MAGIC_LEN ||
      memcmp (magic, ___GMIR_FILE_MAGIC, ___GMIR_FILE_MAGIC_LEN) != 0 ||
      fseek (f, 0, SEEK_END) != 0 ||
      (fsize = ftell (f)) < ___GMIR_FILE_MAGIC_LEN ||
      fseek (f, ___GMIR_FILE_MAGIC_LEN, SEEK_SET) != 0)
    {
      fclose (f);
      return 0;
    }

  {
    size_t body_len = (size_t)(fsize - ___GMIR_FILE_MAGIC_LEN);
    size_t nread;
    buf = (char *)___ALLOC_MEM(body_len + 1);
    if (buf == 0)
      {
        fclose (f);
        return 0;
      }
    nread = fread (buf, 1, body_len, f);
    fclose (f);
    buf[nread] = '\0';
  }

  plen = strlen (cpath);
  tmp_path = (char *)___ALLOC_MEM(plen + 48);
  if (tmp_path == 0)
    {
      ___FREE_MEM((void *)buf);
      return 0;
    }

  GMIR_LOCK ();

  seq = ++gmir_pack_seq;
  snprintf ((char *)tmp_path, plen + 48, "%s.bmir.%lu.%lu",
            cpath, (unsigned long)getpid (), seq);

  if (!gmir_ensure_libmir_locked () || gmir_api.write_bin == 0)
    {
      GMIR_UNLOCK ();
      ___FREE_MEM((void *)buf);
      ___FREE_MEM((void *)tmp_path);
      return 0;
    }

  gmir_err_msg[0] = '\0';
  if (setjmp (gmir_err_jmp) != 0)
    {
      if (ctx != 0)
        gmir_api.finish_ctx (ctx);
      GMIR_UNLOCK ();
      if (out != 0)
        fclose (out);
      remove ((const char *)tmp_path);
      if (buf != 0)
        ___FREE_MEM((void *)buf);
      ___FREE_MEM((void *)tmp_path);
      return 0;
    }

  ctx = gmir_api.init_ctx (0, 0);
  if (ctx == 0)
    {
      GMIR_UNLOCK ();
      ___FREE_MEM((void *)buf);
      ___FREE_MEM((void *)tmp_path);
      return 0;
    }

  gmir_api.set_error_func (ctx, gmir_error_handler);
  gmir_api.scan_string (ctx, buf);
  ___FREE_MEM((void *)buf);
  buf = 0;

  out = fopen ((const char *)tmp_path, "wb");
  if (out == 0 ||
      fwrite (___GMIR_BIN_MAGIC, 1, ___GMIR_FILE_MAGIC_LEN, out) != ___GMIR_FILE_MAGIC_LEN)
    {
      gmir_api.finish_ctx (ctx);
      GMIR_UNLOCK ();
      if (out != 0)
        fclose (out);
      remove ((const char *)tmp_path);
      ___FREE_MEM((void *)tmp_path);
      return 0;
    }

  gmir_api.write_bin (ctx, out);
  gmir_api.finish_ctx (ctx);
  ctx = 0;
  GMIR_UNLOCK ();

  if (fflush (out) != 0 || fclose (out) != 0)
    {
      remove ((const char *)tmp_path);
      ___FREE_MEM((void *)tmp_path);
      return 0;
    }
  out = 0;

  if (rename ((const char *)tmp_path, cpath) != 0)
    {
      remove ((const char *)tmp_path);
      ___FREE_MEM((void *)tmp_path);
      return 0;
    }

  ___FREE_MEM((void *)tmp_path);
  return 1;
#else
  (void)cpath;
  return 0;
#endif
}
