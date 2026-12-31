/* File: "_os_dyn/mir-api.inc" */

/*
 * Optional runtime libmir discovery, dynamic symbol binding, error trapping,
 * and whitelisted external symbol resolution for Direct-MIR dynamic modules.
 */

#if defined(USE_dlopen) && ___WORD_WIDTH == 64

#ifndef ___USE_NO_THREAD_SYSTEM
#define GMIR_LOCK()   ___MUTEX_LOCK(___dyn_mod.mir_mut)
#define GMIR_UNLOCK() ___MUTEX_UNLOCK(___dyn_mod.mir_mut)
#else
#define GMIR_LOCK()   ((void)0)
#define GMIR_UNLOCK() ((void)0)
#endif

#if ___HOST_PROC_PARAMS_IN_REGS > 1 || defined(___USE_PROPER_TAIL_CALL_EXCLUSIVELY_TO_EXIT_HOST)
#define ___GMIR_USE_BRIDGE 1
#else
#define ___GMIR_USE_BRIDGE 0
#endif

#define ___GMIR_FILE_MAGIC "#!GMIR1\n"
#define ___GMIR_BIN_MAGIC  "#!GMIRB\n"
#define ___GMIR_IDX_MAGIC  "#!GMIRX\n"
#define ___GMIR_FILE_MAGIC_LEN 8
#define ___GMIR_HDR_MAGIC     ((___WORD)0x474d495230303031LL)
#define ___GMIR_IDX_HDR_MAGIC ((___WORD)0x474d495249445800LL)

typedef void (*gmir_err_fn_t) (int, const char *, ...);
typedef void (*gmir_set_iface_fn_t) (void *, void *);
typedef void *(*gmir_resolver_fn_t) (const char *);

/* ABI-exact mirrors of MIR 0.19-0.21 mir-alloc.h, mir-code-alloc.h, and mir.h */
typedef struct ___gmir_alloc_vtbl
  {
    void *(*malloc_fn) (size_t, void *);
    void *(*calloc_fn) (size_t, size_t, void *);
    void *(*realloc_fn) (void *, size_t, size_t, void *);
    void (*free_fn) (void *, void *);
    void *user_data;
  } ___gmir_alloc_vtbl;

typedef enum ___gmir_mem_protect
  {
    ___GMIR_PROT_WRITE_EXEC = 0,
    ___GMIR_PROT_READ_EXEC = 1
  } ___gmir_mem_protect;

typedef struct ___gmir_code_alloc_vtbl
  {
    void *(*mem_map) (size_t, void *);
    int (*mem_unmap) (void *, size_t, void *);
    int (*mem_protect) (void *, size_t, ___gmir_mem_protect, void *);
    void *user_data;
  } ___gmir_code_alloc_vtbl;

typedef struct ___gmir_mir_item
  {
    void *data;
    void *module;
    struct ___gmir_mir_item *prev;
    struct ___gmir_mir_item *next;
    int item_type;
    void *ref_def;
    void *addr;
    char export_p;
    char section_head_p;
    void *u_ptr;
  } ___gmir_mir_item;

typedef struct ___gmir_mir_module
  {
    void *data;
    const char *name;
    ___gmir_mir_item *items_head;
    ___gmir_mir_item *items_tail;
    struct ___gmir_mir_module *prev;
    struct ___gmir_mir_module *next;
  } ___gmir_mir_module;

typedef struct ___gmir_api_struct
  {
    int state; /* 0 = untried, 1 = loaded, -1 = unavailable */
    void *dl_handle;
    double (*get_api_version) (void);
    void *(*init_ctx) (void *, void *);
    void (*other_finish) (void *);
    void (*finish_ctx) (void *);
    void (*set_error_func) (void *, gmir_err_fn_t);
    void (*scan_string) (void *, const char *);
    void (*write_bin) (void *, FILE *);
    void (*write_module) (void *, FILE *, void *);
    void (*read_bin) (void *, FILE *);
    void (*read_with_func) (void *, int (*) (void *));
    void **(*get_module_list) (void *);
    const char *(*item_name) (void *, void *);
    void (*load_module) (void *, void *);
    void (*link) (void *, gmir_set_iface_fn_t, gmir_resolver_fn_t);
    void (*gen_init) (void *);
    void (*gen_set_opt_level) (void *, unsigned int);
    void *(*gen) (void *, void *);
    void (*set_gen_interface) (void *, void *);
    void (*gen_finish) (void *);
  } ___gmir_api_struct;

___HIDDEN ___gmir_api_struct gmir_api = { 0 };
___HIDDEN jmp_buf gmir_err_jmp;
___HIDDEN char gmir_err_msg[256];

___HIDDEN ___WORD gmir_expected_abi_flags ___PVOID
{
  ___WORD flags = 0;
#ifdef ___SUPPORT_LABEL_VALUES
  flags |= 1;
#endif
#if ___GMIR_USE_BRIDGE
  flags |= 2;
#endif
#if defined(___GENERATIONAL_GC) && ___GENERATIONAL_GC
  flags |= 4;
#endif
  return flags;
}

___HIDDEN void gmir_error_handler (int err_type, const char *fmt, ...)
{
  va_list ap;
  (void)err_type;
  va_start (ap, fmt);
  vsnprintf (gmir_err_msg, sizeof (gmir_err_msg), fmt, ap);
  va_end (ap);
  gmir_err_msg[sizeof (gmir_err_msg) - 1] = '\0';
  longjmp (gmir_err_jmp, 1);
}

___HIDDEN void *gmir_open_libmir_path (const char *path)
{
  if (path == 0 || path[0] == '\0')
    return 0;
#ifdef RTLD_LOCAL
  return dlopen (path, RTLD_LAZY | RTLD_LOCAL);
#else
  return dlopen (path, RTLD_LAZY);
#endif
}

___HIDDEN int gmir_ensure_libmir_locked ___PVOID
{
  void *h = 0;
  const char *env_path;

  if (gmir_api.state == 1)
    return 1;

  env_path = getenv ("GAMBIT_LIBMIR");
  if (gmir_api.state == -1 && (env_path == 0 || env_path[0] == '\0'))
    return 0;

  if (env_path != 0 && env_path[0] != '\0')
    h = gmir_open_libmir_path (env_path);

#ifdef __APPLE__
  if (h == 0)
    {
      Dl_info dli;
      if (dladdr ((void *)&___dynamic_load, &dli) != 0 && dli.dli_fname != 0)
        {
          const char *slash = strrchr (dli.dli_fname, '/');
          if (slash != 0)
            {
              size_t dlen = (size_t)(slash - dli.dli_fname);
              char buf[1024];
              if (dlen + 32 < sizeof (buf))
                {
                  memcpy (buf, dli.dli_fname, dlen);
                  strcpy (buf + dlen, "/libmir.dylib");
                  h = gmir_open_libmir_path (buf);
                  if (h == 0)
                    {
                      strcpy (buf + dlen, "/../lib/libmir.dylib");
                      h = gmir_open_libmir_path (buf);
                    }
                }
            }
        }
    }
  if (h == 0)
    h = gmir_open_libmir_path ("libmir.dylib");
#else
  if (h == 0)
    h = gmir_open_libmir_path ("libmir.so");
  if (h == 0)
    h = gmir_open_libmir_path ("libmir.so.0");
#endif

  if (h == 0)
    {
      gmir_api.state = -1;
      return 0;
    }

  gmir_api.get_api_version = (double (*)(void))dlsym (h, "_MIR_get_api_version");
  gmir_api.init_ctx = (void *(*)(void *, void *))dlsym (h, "_MIR_init");
  gmir_api.other_finish = (void (*)(void *))dlsym (h, "MIR_other_finish");
  gmir_api.finish_ctx = (void (*)(void *))dlsym (h, "MIR_finish");
  gmir_api.set_error_func = (void (*)(void *, gmir_err_fn_t))dlsym (h, "MIR_set_error_func");
  gmir_api.scan_string = (void (*)(void *, const char *))dlsym (h, "MIR_scan_string");
  gmir_api.write_bin = (void (*)(void *, FILE *))dlsym (h, "MIR_write");
  gmir_api.write_module = (void (*)(void *, FILE *, void *))dlsym (h, "MIR_write_module");
  gmir_api.read_bin = (void (*)(void *, FILE *))dlsym (h, "MIR_read");
  gmir_api.read_with_func = (void (*)(void *, int (*) (void *)))dlsym (h, "MIR_read_with_func");
  gmir_api.get_module_list = (void **(*)(void *))dlsym (h, "MIR_get_module_list");
  gmir_api.item_name = (const char *(*)(void *, void *))dlsym (h, "MIR_item_name");
  gmir_api.load_module = (void (*)(void *, void *))dlsym (h, "MIR_load_module");
  gmir_api.link = (void (*)(void *, gmir_set_iface_fn_t, gmir_resolver_fn_t))dlsym (h, "MIR_link");
  gmir_api.gen_init = (void (*)(void *))dlsym (h, "MIR_gen_init");
  gmir_api.gen_set_opt_level = (void (*)(void *, unsigned int))dlsym (h, "MIR_gen_set_optimize_level");
  gmir_api.gen = (void *(*)(void *, void *))dlsym (h, "MIR_gen");
  gmir_api.set_gen_interface = (void (*)(void *, void *))dlsym (h, "MIR_set_gen_interface");
  gmir_api.gen_finish = (void (*)(void *))dlsym (h, "MIR_gen_finish");

  if (gmir_api.get_api_version == 0 ||
      gmir_api.init_ctx == 0 ||
      gmir_api.finish_ctx == 0 ||
      gmir_api.set_error_func == 0 ||
      gmir_api.scan_string == 0 ||
      gmir_api.get_module_list == 0 ||
      gmir_api.item_name == 0 ||
      gmir_api.load_module == 0 ||
      gmir_api.link == 0 ||
      gmir_api.gen_init == 0 ||
      gmir_api.gen_set_opt_level == 0 ||
      gmir_api.gen == 0 ||
      gmir_api.set_gen_interface == 0 ||
      gmir_api.gen_finish == 0)
    {
      dlclose (h);
      gmir_api.state = -1;
      return 0;
    }

  {
    double ver = gmir_api.get_api_version ();
    if (ver < 0.19 || ver > 0.21)
      {
        dlclose (h);
        gmir_api.state = -1;
        return 0;
      }
  }

  gmir_api.dl_handle = h;
  gmir_api.state = 1;
  return 1;
}

___HIDDEN unsigned int gmir_opt_level ___PVOID
{
  const char *s = getenv ("GAMBIT_MIR_OPT");
  if (s != 0 && s[0] >= '0' && s[0] <= '3' && s[1] == '\0')
    return (unsigned int)(s[0] - '0');
  return 1;
}

#endif /* USE_dlopen && ___WORD_WIDTH == 64 */


___EXP_FUNC(___BOOL,___mir_loader_available) ___PVOID
{
#if defined(USE_dlopen) && ___WORD_WIDTH == 64 && !(defined(___GENERATIONAL_GC) && ___GENERATIONAL_GC)
  int ok;
  GMIR_LOCK ();
  ok = gmir_ensure_libmir_locked ();
  GMIR_UNLOCK ();
  return ok ? 1 : 0;
#else
  return 0;
#endif
}
