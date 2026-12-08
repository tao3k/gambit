___EXP_FUNC(void,___setup_params_reset)
   ___P((___setup_params_struct *setup_params),
        (setup_params)
___setup_params_struct *setup_params;)
{
  int index;
  setup_params->version             = 0;
  setup_params->argv                = setup_params->reset_argv;
  setup_params->min_heap            = 0;
  setup_params->max_heap            = 0;
  setup_params->live_percent        = 0;
#ifdef ___SINGLE_THREADED_VMS
  setup_params->parallelism_level   = 1;
#else
  setup_params->parallelism_level   = 0;
#endif
  setup_params->adjust_heap_hook    = 0;
  setup_params->display_error       = 0;
  setup_params->fatal_error         = 0;
  setup_params->standard_level      = 0;
  setup_params->debug_settings      = 0;
  for (index=0; index<=___IO_SETTINGS_LAST; index++)
    setup_params->io_settings[index] = 0;
  setup_params->gambitdir           = 0;
  setup_params->gambitdir_map       = 0;
  setup_params->module_search_order = 0;
  setup_params->module_whitelist    = 0;
  setup_params->repl_client_addr    = 0;
  setup_params->repl_server_addr    = 0;
  setup_params->linker              = 0;
  setup_params->reset_argv0[0]      = '\0'; /* empty string */
  setup_params->reset_argv[0]       = setup_params->reset_argv0;
  setup_params->reset_argv[1]       = 0;
}


___EXP_FUNC(___SIZE_T,___get_min_heap) ___PVOID
{
  return ___GSTATE->setup_params.min_heap;
}


___EXP_FUNC(void,___set_min_heap)
   ___P((___SIZE_T bytes),
        (bytes)
___SIZE_T bytes;)
{
  ___GSTATE->setup_params.min_heap = bytes;
}


___EXP_FUNC(___SIZE_T,___get_max_heap) ___PVOID
{
  return ___GSTATE->setup_params.max_heap;
}


___EXP_FUNC(void,___set_max_heap)
   ___P((___SIZE_T bytes),
        (bytes)
___SIZE_T bytes;)
{
  ___GSTATE->setup_params.max_heap = bytes;
}


static int ___live_percent_explicit_flag = 0;

int ___live_percent_is_explicit ___PVOID
{
  return ___live_percent_explicit_flag;
}

void ___set_live_percent_explicit
   ___P((int flag),
        (flag)
int flag;)
{
  ___live_percent_explicit_flag = flag ? 1 : 0;
}


___EXP_FUNC(int,___get_live_percent) ___PVOID
{
  return ___GSTATE->setup_params.live_percent;
}


___EXP_FUNC(void,___set_live_percent)
   ___P((int percent),
        (percent)
int percent;)
{
  ___GSTATE->setup_params.live_percent = percent;
  ___live_percent_explicit_flag = (percent > 0 && percent <= 100) ? 1 : 0;
}


___EXP_FUNC(int,___get_parallelism_level) ___PVOID
{
  return ___GSTATE->setup_params.parallelism_level;
}


___EXP_FUNC(void,___set_parallelism_level)
   ___P((int level),
        (level)
int level;)
{
  ___GSTATE->setup_params.parallelism_level = level;
}


___EXP_FUNC(int,___get_standard_level) ___PVOID
{
  return ___GSTATE->setup_params.standard_level;
}


___EXP_FUNC(void,___set_standard_level)
   ___P((int level),
        (level)
int level;)
{
  ___GSTATE->setup_params.standard_level = level;
}


___EXP_FUNC(int,___get_debug_settings) ___PVOID
{
#if defined(__ATOMIC_RELAXED)
  return __atomic_load_n (&___GSTATE->setup_params.debug_settings, __ATOMIC_RELAXED);
#elif defined(_MSC_VER) && defined(___USE_WIN32_sync)
  return (int)ReadNoFence ((LONG const volatile *)&___GSTATE->setup_params.debug_settings);
#else
  return ___GSTATE->setup_params.debug_settings;
#endif
}


___EXP_FUNC(int,___set_debug_settings)
   ___P((int mask,
         int new_settings),
        (mask,
         new_settings)
int mask;
int new_settings;)
{
#if defined(__ATOMIC_RELAXED)
  int old_settings =
    __atomic_load_n (&___GSTATE->setup_params.debug_settings, __ATOMIC_RELAXED);

  if (mask == 0)
    return old_settings;

  for (;;)
    {
      int next_settings = (old_settings & ~mask) | (new_settings & mask);
      if (next_settings == old_settings)
        return old_settings;
      if (__atomic_compare_exchange_n (&___GSTATE->setup_params.debug_settings,
                                       &old_settings,
                                       next_settings,
                                       0,
                                       __ATOMIC_RELAXED,
                                       __ATOMIC_RELAXED))
        return old_settings;
    }
#elif defined(_MSC_VER) && defined(___USE_WIN32_sync)
  LONG old_settings =
    ReadNoFence ((LONG const volatile *)&___GSTATE->setup_params.debug_settings);

  if (mask == 0)
    return (int)old_settings;

  for (;;)
    {
      LONG next_settings = (LONG)(((int)old_settings & ~mask) | (new_settings & mask));
      LONG seen;
      if (next_settings == old_settings)
        return (int)old_settings;
      seen = _InterlockedCompareExchange (
               (LONG volatile *)&___GSTATE->setup_params.debug_settings,
               next_settings,
               old_settings);
      if (seen == old_settings)
        return (int)old_settings;
      old_settings = seen;
    }
#else
  int old_settings = ___GSTATE->setup_params.debug_settings;

  ___GSTATE->setup_params.debug_settings =
    (old_settings & ~mask) | (new_settings & mask);

  return old_settings;
#endif
}


___EXP_FUNC(int,___get_io_settings)
   ___P((int index),
        (index)
int index;)
{
  return ___GSTATE->setup_params.io_settings[index];
}


___EXP_FUNC(void,___set_io_settings)
   ___P((int index,
         int settings),
        (index,
         settings)
int index;
int settings;)
{
  ___GSTATE->setup_params.io_settings[index] = settings;
}


___EXP_FUNC(___UCS_2STRING,___get_gambitdir) ___PVOID
{
  return ___GSTATE->setup_params.gambitdir;
}


___EXP_FUNC(void,___set_gambitdir)
   ___P((___UCS_2STRING gambitdir),
        (gambitdir)
___UCS_2STRING gambitdir;)
{
  ___addref_string (gambitdir);
#if 0
  /* can't release old setting because it is initially not an RC object */
  ___release_string (___GSTATE->setup_params.gambitdir);
#endif
  ___GSTATE->setup_params.gambitdir = gambitdir;
}


___EXP_FUNC(___UCS_2STRING*,___get_gambitdir_map) ___PVOID
{
  return ___GSTATE->setup_params.gambitdir_map;
}


___EXP_FUNC(void,___set_gambitdir_map)
   ___P((___UCS_2STRING *gambitdir_map),
        (gambitdir_map)
___UCS_2STRING *gambitdir_map;)
{
  ___addref_string_list (gambitdir_map);
#if 0
  /* can't release old setting because it is initially not an RC object */
  ___release_string_list (___GSTATE->setup_params.gambitdir_map);
#endif
  ___GSTATE->setup_params.gambitdir_map = gambitdir_map;
}


___EXP_FUNC(___UCS_2STRING*,___get_module_search_order) ___PVOID
{
  return ___GSTATE->setup_params.module_search_order;
}


___EXP_FUNC(void,___set_module_search_order)
   ___P((___UCS_2STRING *module_search_order),
        (module_search_order)
___UCS_2STRING *module_search_order;)
{
  ___addref_string_list (module_search_order);
#if 0
  /* can't release old setting because it is initially not an RC object */
  ___release_string_list (___GSTATE->setup_params.module_search_order);
#endif
  ___GSTATE->setup_params.module_search_order = module_search_order;
}


___EXP_FUNC(___UCS_2STRING*,___get_module_whitelist) ___PVOID
{
  return ___GSTATE->setup_params.module_whitelist;
}


___EXP_FUNC(void,___set_module_whitelist)
   ___P((___UCS_2STRING *module_whitelist),
        (module_whitelist)
___UCS_2STRING *module_whitelist;)
{
  ___addref_string_list (module_whitelist);
#if 0
  /* can't release old setting because it is initially not an RC object */
  ___release_string_list (___GSTATE->setup_params.module_whitelist);
#endif
  ___GSTATE->setup_params.module_whitelist = module_whitelist;
}


___EXP_FUNC(int,___get_module_install_mode) ___PVOID
{
  return ___GSTATE->setup_params.module_install_mode;
}


___EXP_FUNC(void,___set_module_install_mode)
   ___P((int module_install_mode),
        (module_install_mode)
int module_install_mode;)
{
  ___GSTATE->setup_params.module_install_mode = module_install_mode;
}


___EXP_FUNC(___UCS_2STRING,___get_repl_client_addr) ___PVOID
{
  return ___GSTATE->setup_params.repl_client_addr;
}


___EXP_FUNC(void,___set_repl_client_addr)
   ___P((___UCS_2STRING repl_client_addr),
        (repl_client_addr)
___UCS_2STRING repl_client_addr;)
{
  ___addref_string (repl_client_addr);
#if 0
  /* can't release old setting because it is initially not an RC object */
  ___release_string (___GSTATE->setup_params.repl_client_addr);
#endif
  ___GSTATE->setup_params.repl_client_addr = repl_client_addr;
}


___EXP_FUNC(___UCS_2STRING,___get_repl_server_addr) ___PVOID
{
  return ___GSTATE->setup_params.repl_server_addr;
}


___EXP_FUNC(void,___set_repl_server_addr)
   ___P((___UCS_2STRING repl_server_addr),
        (repl_server_addr)
___UCS_2STRING repl_server_addr;)
{
  ___addref_string (repl_server_addr);
#if 0
  /* can't release old setting because it is initially not an RC object */
  ___release_string (___GSTATE->setup_params.repl_server_addr);
#endif
  ___GSTATE->setup_params.repl_server_addr = repl_server_addr;
}


___EXP_FUNC(___program_startup_info_struct*,___get_program_startup_info)
   ___PVOID
{
  return &___program_startup_info;
}


___HIDDEN ___SCMOBJ setup_command_line_arguments ___PVOID
{
  ___UCS_2STRING *argv = ___GSTATE->setup_params.argv;

  if (argv[0] == 0) /* use dummy program name if none supplied */
    argv = ___GSTATE->setup_params.reset_argv;

#define ___COMMAND_LINE_CE_SELECT(ISO_8859_1,UTF_8,UCS_2,UCS_4,wchar,native) UCS_2

  CANONICALIZE_PATH(___UCS_2STRING, argv[0]);

  return ___NONNULLSTRINGLIST_to_SCMOBJ
           (NULL, /* allocate as permanent object */
            argv,
            &___GSTATE->command_line,
            -1,
            ___CE(___COMMAND_LINE_CE_SELECT));
}


___HIDDEN ___SCMOBJ setup_kernel_handlers ___PVOID
{
  ___SCMOBJ labels[___KERNEL_ROLE_COUNT] = {0};
  int i, j;

  ___kernel_role_labels(labels);

  for (i=0; i<___KERNEL_ROLE_COUNT; ++i)
    {
      if (labels[i]==0)
        return ___FIX(___MODULE_INCOMPATIBILITY_ERR);
      for (j=0; j<i; ++j)
        if (labels[i]==labels[j])
          return ___FIX(___MODULE_INCOMPATIBILITY_ERR);
    }

#define ___PUBLISH_KERNEL_ROLE(field) \
  ___GSTATE->field = labels[___KERNEL_ROLE_ ## field];
  ___KERNEL_ROLES(___PUBLISH_KERNEL_ROLE)
#undef ___PUBLISH_KERNEL_ROLE

  ___setup_rest_fast_hosts(labels);

  return ___FIX(___NO_ERR);
}


___HIDDEN void setup_dynamic_linking ___PVOID
{
  /*
   * Setup global state to avoid problems on systems that don't
   * support the dynamic loading of files that import functions.
   */

#ifndef ___CAN_IMPORT_CLIB_DYNAMICALLY

  ___GSTATE->fabs  = fabs;
  ___GSTATE->floor = floor;
  ___GSTATE->ceil  = ceil;
#ifndef ___DEFINE_SCALBN
  ___GSTATE->scalbn= scalbn;
#endif
#ifndef ___DEFINE_ILOGB
  ___GSTATE->ilogb = ilogb;
#endif
  ___GSTATE->exp   = exp;
#ifndef ___DEFINE_EXPM1
  ___GSTATE->expm1 = expm1;
#endif
  ___GSTATE->log   = log;
#ifndef ___DEFINE_LOG1P
  ___GSTATE->log1p = log1p;
#endif
  ___GSTATE->sin   = sin;
  ___GSTATE->cos   = cos;
  ___GSTATE->tan   = tan;
  ___GSTATE->asin  = asin;
  ___GSTATE->acos  = acos;
  ___GSTATE->atan  = atan;
#ifndef ___DEFINE_SINH
  ___GSTATE->sinh  = sinh;
#endif
#ifndef ___DEFINE_COSH
  ___GSTATE->cosh  = cosh;
#endif
#ifndef ___DEFINE_TANH
  ___GSTATE->tanh  = tanh;
#endif
#ifndef ___DEFINE_ASINH
  ___GSTATE->asinh = asinh;
#endif
#ifndef ___DEFINE_ACOSH
  ___GSTATE->acosh = acosh;
#endif
#ifndef ___DEFINE_ATANH
  ___GSTATE->atanh = atanh;
#endif
#ifndef ___DEFINE_ATAN2
  ___GSTATE->atan2 = atan2;
#endif
#ifndef ___DEFINE_POW
  ___GSTATE->pow   = pow;
#endif
  ___GSTATE->sqrt  = sqrt;

#endif

#ifdef ___USE_SETJMP
#ifndef ___CAN_IMPORT_SETJMP_DYNAMICALLY

  ___GSTATE->setjmp = setjmp;

#endif
#endif

#ifndef ___CAN_IMPORT_DYNAMICALLY

#ifdef ___USE_C_RTS_CHAR_OPERATIONS

  ___GSTATE->___iswalpha
    = ___iswalpha;

  ___GSTATE->___iswdigit
    = ___iswdigit;

  ___GSTATE->___iswspace
    = ___iswspace;

  ___GSTATE->___iswupper
    = ___iswupper;

  ___GSTATE->___iswlower
    = ___iswlower;

  ___GSTATE->___towupper
    = ___towupper;

  ___GSTATE->___towlower
    = ___towlower;

  ___GSTATE->___string_collate
    = ___string_collate;

  ___GSTATE->___string_collate_ci
    = ___string_collate_ci;

#endif

  ___GSTATE->___copysign
    = ___copysign;

  ___GSTATE->___isfinite
    = ___isfinite;

  ___GSTATE->___isinf
    = ___isinf;

  ___GSTATE->___isnan
    = ___isnan;

  ___GSTATE->___trunc
    = ___trunc;

  ___GSTATE->___round
    = ___round;

#ifdef ___DEFINE_SCALBN
  ___GSTATE->___scalbn
    = ___scalbn;
#endif

#ifdef ___DEFINE_ILOGB
  ___GSTATE->___ilogb
    = ___ilogb;
#endif

#ifdef ___DEFINE_EXPM1
  ___GSTATE->___expm1
    = ___expm1;
#endif

#ifdef ___DEFINE_LOG1P
  ___GSTATE->___log1p
    = ___log1p;
#endif

#ifdef ___DEFINE_SINH
  ___GSTATE->___sinh
    = ___sinh;
#endif

#ifdef ___DEFINE_COSH
  ___GSTATE->___cosh
    = ___cosh;
#endif

#ifdef ___DEFINE_TANH
  ___GSTATE->___tanh
    = ___tanh;
#endif

#ifdef ___DEFINE_ASINH
  ___GSTATE->___asinh
    = ___asinh;
#endif

#ifdef ___DEFINE_ACOSH
  ___GSTATE->___acosh
    = ___acosh;
#endif

#ifdef ___DEFINE_ATANH
  ___GSTATE->___atanh
    = ___atanh;
#endif

#ifdef ___DEFINE_ATAN2
  ___GSTATE->___atan2
    = ___atan2;
#endif

#ifdef ___DEFINE_POW
  ___GSTATE->___pow
    = ___pow;
#endif

  ___GSTATE->___F64_to_STRING
    = ___F64_to_STRING;

  ___GSTATE->___S64_from_SM32_fn
    = ___S64_from_SM32_fn;

  ___GSTATE->___S64_from_SM32_UM32_fn
    = ___S64_from_SM32_UM32_fn;

  ___GSTATE->___S64_from_LONGLONG_fn
    = ___S64_from_LONGLONG_fn;

  ___GSTATE->___S64_to_LONGLONG_fn
    = ___S64_to_LONGLONG_fn;

  ___GSTATE->___S64_fits_in_width_fn
    = ___S64_fits_in_width_fn;

  ___GSTATE->___U64_from_UM32_fn
    = ___U64_from_UM32_fn;

  ___GSTATE->___U64_from_UM32_UM32_fn
    = ___U64_from_UM32_UM32_fn;

  ___GSTATE->___U64_from_ULONGLONG_fn
    = ___U64_from_ULONGLONG_fn;

  ___GSTATE->___U64_to_ULONGLONG_fn
    = ___U64_to_ULONGLONG_fn;

  ___GSTATE->___U64_fits_in_width_fn
    = ___U64_fits_in_width_fn;

  ___GSTATE->___U64_mul_UM32_UM32_fn
    = ___U64_mul_UM32_UM32_fn;

  ___GSTATE->___U64_add_U64_U64_fn
    = ___U64_add_U64_U64_fn;

  ___GSTATE->___SCMOBJ_to_S8
    = ___SCMOBJ_to_S8;

  ___GSTATE->___SCMOBJ_to_U8
    = ___SCMOBJ_to_U8;

  ___GSTATE->___SCMOBJ_to_S16
    = ___SCMOBJ_to_S16;

  ___GSTATE->___SCMOBJ_to_U16
    = ___SCMOBJ_to_U16;

  ___GSTATE->___SCMOBJ_to_S32
    = ___SCMOBJ_to_S32;

  ___GSTATE->___SCMOBJ_to_U32
    = ___SCMOBJ_to_U32;

  ___GSTATE->___SCMOBJ_to_S64
    = ___SCMOBJ_to_S64;

  ___GSTATE->___SCMOBJ_to_U64
    = ___SCMOBJ_to_U64;

  ___GSTATE->___SCMOBJ_to_F32
    = ___SCMOBJ_to_F32;

  ___GSTATE->___SCMOBJ_to_F64
    = ___SCMOBJ_to_F64;

  ___GSTATE->___SCMOBJ_to_CHAR
    = ___SCMOBJ_to_CHAR;

  ___GSTATE->___SCMOBJ_to_SCHAR
    = ___SCMOBJ_to_SCHAR;

  ___GSTATE->___SCMOBJ_to_UCHAR
    = ___SCMOBJ_to_UCHAR;

  ___GSTATE->___SCMOBJ_to_ISO_8859_1
    = ___SCMOBJ_to_ISO_8859_1;

  ___GSTATE->___SCMOBJ_to_UCS_2
    = ___SCMOBJ_to_UCS_2;

  ___GSTATE->___SCMOBJ_to_UCS_4
    = ___SCMOBJ_to_UCS_4;

  ___GSTATE->___SCMOBJ_to_WCHAR
    = ___SCMOBJ_to_WCHAR;

  ___GSTATE->___SCMOBJ_to_SIZE_T
    = ___SCMOBJ_to_SIZE_T;

  ___GSTATE->___SCMOBJ_to_SSIZE_T
    = ___SCMOBJ_to_SSIZE_T;

  ___GSTATE->___SCMOBJ_to_PTRDIFF_T
    = ___SCMOBJ_to_PTRDIFF_T;

  ___GSTATE->___SCMOBJ_to_SHORT
    = ___SCMOBJ_to_SHORT;

  ___GSTATE->___SCMOBJ_to_USHORT
    = ___SCMOBJ_to_USHORT;

  ___GSTATE->___SCMOBJ_to_INT
    = ___SCMOBJ_to_INT;

  ___GSTATE->___SCMOBJ_to_UINT
    = ___SCMOBJ_to_UINT;

  ___GSTATE->___SCMOBJ_to_LONG
    = ___SCMOBJ_to_LONG;

  ___GSTATE->___SCMOBJ_to_ULONG
    = ___SCMOBJ_to_ULONG;

  ___GSTATE->___SCMOBJ_to_LONGLONG
    = ___SCMOBJ_to_LONGLONG;

  ___GSTATE->___SCMOBJ_to_ULONGLONG
    = ___SCMOBJ_to_ULONGLONG;

  ___GSTATE->___SCMOBJ_to_FLOAT
    = ___SCMOBJ_to_FLOAT;

  ___GSTATE->___SCMOBJ_to_DOUBLE
    = ___SCMOBJ_to_DOUBLE;

  ___GSTATE->___SCMOBJ_to_STRUCT
    = ___SCMOBJ_to_STRUCT;

  ___GSTATE->___SCMOBJ_to_UNION
    = ___SCMOBJ_to_UNION;

  ___GSTATE->___SCMOBJ_to_TYPE
    = ___SCMOBJ_to_TYPE;

  ___GSTATE->___SCMOBJ_to_POINTER
    = ___SCMOBJ_to_POINTER;

  ___GSTATE->___SCMOBJ_to_NONNULLPOINTER
    = ___SCMOBJ_to_NONNULLPOINTER;

  ___GSTATE->___SCMOBJ_to_FUNCTION
    = ___SCMOBJ_to_FUNCTION;

  ___GSTATE->___SCMOBJ_to_NONNULLFUNCTION
    = ___SCMOBJ_to_NONNULLFUNCTION;

  ___GSTATE->___SCMOBJ_to_BOOL
    = ___SCMOBJ_to_BOOL;

  ___GSTATE->___SCMOBJ_to_STRING
    = ___SCMOBJ_to_STRING;

  ___GSTATE->___SCMOBJ_to_NONNULLSTRING
    = ___SCMOBJ_to_NONNULLSTRING;

  ___GSTATE->___SCMOBJ_to_NONNULLSTRINGLIST
    = ___SCMOBJ_to_NONNULLSTRINGLIST;

  ___GSTATE->___SCMOBJ_to_CHARSTRING
    = ___SCMOBJ_to_CHARSTRING;

  ___GSTATE->___SCMOBJ_to_NONNULLCHARSTRING
    = ___SCMOBJ_to_NONNULLCHARSTRING;

  ___GSTATE->___SCMOBJ_to_NONNULLCHARSTRINGLIST
    = ___SCMOBJ_to_NONNULLCHARSTRINGLIST;

  ___GSTATE->___SCMOBJ_to_ISO_8859_1STRING
    = ___SCMOBJ_to_ISO_8859_1STRING;

  ___GSTATE->___SCMOBJ_to_NONNULLISO_8859_1STRING
    = ___SCMOBJ_to_NONNULLISO_8859_1STRING;

  ___GSTATE->___SCMOBJ_to_NONNULLISO_8859_1STRINGLIST
    = ___SCMOBJ_to_NONNULLISO_8859_1STRINGLIST;

  ___GSTATE->___SCMOBJ_to_UTF_8STRING
    = ___SCMOBJ_to_UTF_8STRING;

  ___GSTATE->___SCMOBJ_to_NONNULLUTF_8STRING
    = ___SCMOBJ_to_NONNULLUTF_8STRING;

  ___GSTATE->___SCMOBJ_to_NONNULLUTF_8STRINGLIST
    = ___SCMOBJ_to_NONNULLUTF_8STRINGLIST;

  ___GSTATE->___SCMOBJ_to_UTF_16STRING
    = ___SCMOBJ_to_UTF_16STRING;

  ___GSTATE->___SCMOBJ_to_NONNULLUTF_16STRING
    = ___SCMOBJ_to_NONNULLUTF_16STRING;

  ___GSTATE->___SCMOBJ_to_NONNULLUTF_16STRINGLIST
    = ___SCMOBJ_to_NONNULLUTF_16STRINGLIST;

  ___GSTATE->___SCMOBJ_to_UCS_2STRING
    = ___SCMOBJ_to_UCS_2STRING;

  ___GSTATE->___SCMOBJ_to_NONNULLUCS_2STRING
    = ___SCMOBJ_to_NONNULLUCS_2STRING;

  ___GSTATE->___SCMOBJ_to_NONNULLUCS_2STRINGLIST
    = ___SCMOBJ_to_NONNULLUCS_2STRINGLIST;

  ___GSTATE->___SCMOBJ_to_UCS_4STRING
    = ___SCMOBJ_to_UCS_4STRING;

  ___GSTATE->___SCMOBJ_to_NONNULLUCS_4STRING
    = ___SCMOBJ_to_NONNULLUCS_4STRING;

  ___GSTATE->___SCMOBJ_to_NONNULLUCS_4STRINGLIST
    = ___SCMOBJ_to_NONNULLUCS_4STRINGLIST;

  ___GSTATE->___SCMOBJ_to_WCHARSTRING
    = ___SCMOBJ_to_WCHARSTRING;

  ___GSTATE->___SCMOBJ_to_NONNULLWCHARSTRING
    = ___SCMOBJ_to_NONNULLWCHARSTRING;

  ___GSTATE->___SCMOBJ_to_NONNULLWCHARSTRINGLIST
    = ___SCMOBJ_to_NONNULLWCHARSTRINGLIST;

  ___GSTATE->___SCMOBJ_to_VARIANT
    = ___SCMOBJ_to_VARIANT;

  ___GSTATE->___release_foreign
    = ___release_foreign;

  ___GSTATE->___release_pointer
    = ___release_pointer;

  ___GSTATE->___release_function
    = ___release_function;

  ___GSTATE->___addref_function
    = ___addref_function;

  ___GSTATE->___release_string
    = ___release_string;

  ___GSTATE->___addref_string
    = ___addref_string;

  ___GSTATE->___release_string_list
    = ___release_string_list;

  ___GSTATE->___addref_string_list
    = ___addref_string_list;

  ___GSTATE->___release_variant
    = ___release_variant;

  ___GSTATE->___addref_variant
    = ___addref_variant;

  ___GSTATE->___S8_to_SCMOBJ
    = ___S8_to_SCMOBJ;

  ___GSTATE->___U8_to_SCMOBJ
    = ___U8_to_SCMOBJ;

  ___GSTATE->___S16_to_SCMOBJ
    = ___S16_to_SCMOBJ;

  ___GSTATE->___U16_to_SCMOBJ
    = ___U16_to_SCMOBJ;

  ___GSTATE->___S32_to_SCMOBJ
    = ___S32_to_SCMOBJ;

  ___GSTATE->___U32_to_SCMOBJ
    = ___U32_to_SCMOBJ;

  ___GSTATE->___S64_to_SCMOBJ
    = ___S64_to_SCMOBJ;

  ___GSTATE->___U64_to_SCMOBJ
    = ___U64_to_SCMOBJ;

  ___GSTATE->___F32_to_SCMOBJ
    = ___F32_to_SCMOBJ;

  ___GSTATE->___F64_to_SCMOBJ
    = ___F64_to_SCMOBJ;

  ___GSTATE->___CHAR_to_SCMOBJ
    = ___CHAR_to_SCMOBJ;

  ___GSTATE->___SCHAR_to_SCMOBJ
    = ___SCHAR_to_SCMOBJ;

  ___GSTATE->___UCHAR_to_SCMOBJ
    = ___UCHAR_to_SCMOBJ;

  ___GSTATE->___ISO_8859_1_to_SCMOBJ
    = ___ISO_8859_1_to_SCMOBJ;

  ___GSTATE->___UCS_2_to_SCMOBJ
    = ___UCS_2_to_SCMOBJ;

  ___GSTATE->___UCS_4_to_SCMOBJ
    = ___UCS_4_to_SCMOBJ;

  ___GSTATE->___WCHAR_to_SCMOBJ
    = ___WCHAR_to_SCMOBJ;

  ___GSTATE->___SIZE_T_to_SCMOBJ
    = ___SIZE_T_to_SCMOBJ;

  ___GSTATE->___SSIZE_T_to_SCMOBJ
    = ___SSIZE_T_to_SCMOBJ;

  ___GSTATE->___PTRDIFF_T_to_SCMOBJ
    = ___PTRDIFF_T_to_SCMOBJ;

  ___GSTATE->___SHORT_to_SCMOBJ
    = ___SHORT_to_SCMOBJ;

  ___GSTATE->___USHORT_to_SCMOBJ
    = ___USHORT_to_SCMOBJ;

  ___GSTATE->___INT_to_SCMOBJ
    = ___INT_to_SCMOBJ;

  ___GSTATE->___UINT_to_SCMOBJ
    = ___UINT_to_SCMOBJ;

  ___GSTATE->___LONG_to_SCMOBJ
    = ___LONG_to_SCMOBJ;

  ___GSTATE->___ULONG_to_SCMOBJ
    = ___ULONG_to_SCMOBJ;

  ___GSTATE->___LONGLONG_to_SCMOBJ
    = ___LONGLONG_to_SCMOBJ;

  ___GSTATE->___ULONGLONG_to_SCMOBJ
    = ___ULONGLONG_to_SCMOBJ;

  ___GSTATE->___FLOAT_to_SCMOBJ
    = ___FLOAT_to_SCMOBJ;

  ___GSTATE->___DOUBLE_to_SCMOBJ
    = ___DOUBLE_to_SCMOBJ;

  ___GSTATE->___STRUCT_to_SCMOBJ
    = ___STRUCT_to_SCMOBJ;

  ___GSTATE->___UNION_to_SCMOBJ
    = ___UNION_to_SCMOBJ;

  ___GSTATE->___TYPE_to_SCMOBJ
    = ___TYPE_to_SCMOBJ;

  ___GSTATE->___POINTER_to_SCMOBJ
    = ___POINTER_to_SCMOBJ;

  ___GSTATE->___NONNULLPOINTER_to_SCMOBJ
    = ___NONNULLPOINTER_to_SCMOBJ;

  ___GSTATE->___FUNCTION_to_SCMOBJ
    = ___FUNCTION_to_SCMOBJ;

  ___GSTATE->___NONNULLFUNCTION_to_SCMOBJ
    = ___NONNULLFUNCTION_to_SCMOBJ;

  ___GSTATE->___BOOL_to_SCMOBJ
    = ___BOOL_to_SCMOBJ;

  ___GSTATE->___STRING_to_SCMOBJ
    = ___STRING_to_SCMOBJ;

  ___GSTATE->___NONNULLSTRING_to_SCMOBJ
    = ___NONNULLSTRING_to_SCMOBJ;

  ___GSTATE->___NONNULLSTRINGLIST_to_SCMOBJ
    = ___NONNULLSTRINGLIST_to_SCMOBJ;

  ___GSTATE->___CHARSTRING_to_SCMOBJ
    = ___CHARSTRING_to_SCMOBJ;

  ___GSTATE->___NONNULLCHARSTRING_to_SCMOBJ
    = ___NONNULLCHARSTRING_to_SCMOBJ;

  ___GSTATE->___NONNULLCHARSTRINGLIST_to_SCMOBJ
    = ___NONNULLCHARSTRINGLIST_to_SCMOBJ;

  ___GSTATE->___ISO_8859_1STRING_to_SCMOBJ
    = ___ISO_8859_1STRING_to_SCMOBJ;

  ___GSTATE->___NONNULLISO_8859_1STRING_to_SCMOBJ
    = ___NONNULLISO_8859_1STRING_to_SCMOBJ;

  ___GSTATE->___NONNULLISO_8859_1STRINGLIST_to_SCMOBJ
    = ___NONNULLISO_8859_1STRINGLIST_to_SCMOBJ;

  ___GSTATE->___UTF_8STRING_to_SCMOBJ
    = ___UTF_8STRING_to_SCMOBJ;

  ___GSTATE->___NONNULLUTF_8STRING_to_SCMOBJ
    = ___NONNULLUTF_8STRING_to_SCMOBJ;

  ___GSTATE->___NONNULLUTF_8STRINGLIST_to_SCMOBJ
    = ___NONNULLUTF_8STRINGLIST_to_SCMOBJ;

  ___GSTATE->___UTF_16STRING_to_SCMOBJ
    = ___UTF_16STRING_to_SCMOBJ;

  ___GSTATE->___NONNULLUTF_16STRING_to_SCMOBJ
    = ___NONNULLUTF_16STRING_to_SCMOBJ;

  ___GSTATE->___NONNULLUTF_16STRINGLIST_to_SCMOBJ
    = ___NONNULLUTF_16STRINGLIST_to_SCMOBJ;

  ___GSTATE->___UCS_2STRING_to_SCMOBJ
    = ___UCS_2STRING_to_SCMOBJ;

  ___GSTATE->___NONNULLUCS_2STRING_to_SCMOBJ
    = ___NONNULLUCS_2STRING_to_SCMOBJ;

  ___GSTATE->___NONNULLUCS_2STRINGLIST_to_SCMOBJ
    = ___NONNULLUCS_2STRINGLIST_to_SCMOBJ;

  ___GSTATE->___UCS_4STRING_to_SCMOBJ
    = ___UCS_4STRING_to_SCMOBJ;

  ___GSTATE->___NONNULLUCS_4STRING_to_SCMOBJ
    = ___NONNULLUCS_4STRING_to_SCMOBJ;

  ___GSTATE->___NONNULLUCS_4STRINGLIST_to_SCMOBJ
    = ___NONNULLUCS_4STRINGLIST_to_SCMOBJ;

  ___GSTATE->___WCHARSTRING_to_SCMOBJ
    = ___WCHARSTRING_to_SCMOBJ;

  ___GSTATE->___NONNULLWCHARSTRING_to_SCMOBJ
    = ___NONNULLWCHARSTRING_to_SCMOBJ;

  ___GSTATE->___NONNULLWCHARSTRINGLIST_to_SCMOBJ
    = ___NONNULLWCHARSTRINGLIST_to_SCMOBJ;

  ___GSTATE->___VARIANT_to_SCMOBJ
    = ___VARIANT_to_SCMOBJ;

  ___GSTATE->___STRING_to_UCS_2STRING
    = ___STRING_to_UCS_2STRING;

  ___GSTATE->___free_UCS_2STRING
    = ___free_UCS_2STRING;

  ___GSTATE->___NONNULLSTRINGLIST_to_NONNULLUCS_2STRINGLIST
    = ___NONNULLSTRINGLIST_to_NONNULLUCS_2STRINGLIST;

  ___GSTATE->___free_NONNULLUCS_2STRINGLIST
    = ___free_NONNULLUCS_2STRINGLIST;

  ___GSTATE->___begin_sfun = ___begin_sfun;
  ___GSTATE->___sfun_arg = ___sfun_arg;
  ___GSTATE->___sfun_marker = ___sfun_marker;
  ___GSTATE->___call_sfun = ___call_sfun;
  ___GSTATE->___end_sfun = ___end_sfun;

  ___GSTATE->___make_sfun_stack_marker
    = ___make_sfun_stack_marker;

  ___GSTATE->___kill_sfun_stack_marker
    = ___kill_sfun_stack_marker;

  ___GSTATE->___alloc_rc_no_register
    = ___alloc_rc_no_register;

  ___GSTATE->___register_rc
    = ___register_rc;

  ___GSTATE->___alloc_rc
    = ___alloc_rc;

  ___GSTATE->___release_rc
    = ___release_rc;

  ___GSTATE->___addref_rc
    = ___addref_rc;

  ___GSTATE->___refcount_rc
    = ___refcount_rc;

  ___GSTATE->___data_rc
    = ___data_rc;

  ___GSTATE->___set_data_rc
    = ___set_data_rc;

  ___GSTATE->___store_global
    = ___store_global;
  ___GSTATE->___global_cell = ___global_cell;
  ___GSTATE->___primitive_ref = ___primitive_ref;
  ___GSTATE->___store_primitive = ___store_primitive;
  ___GSTATE->___bind_primitive = ___bind_primitive;
  ___GSTATE->___group_demand_enter = ___group_demand_enter;
  ___GSTATE->___group_demand_commit = ___group_demand_commit;
  ___GSTATE->___publish_raw_stack_span = ___publish_raw_stack_span;
  ___GSTATE->___try_return_oneshot_fiber_cont = ___try_return_oneshot_fiber_cont;
  ___GSTATE->___rest_observation_room = ___rest_observation_room;
  ___GSTATE->___rest_observation_settled = ___rest_observation_settled;
  ___GSTATE->___rest_observation_last_demand = ___rest_observation_last_demand;
  ___GSTATE->___rest_observation_last_entry_room = ___rest_observation_last_entry_room;
  ___GSTATE->___rest_observation_reset_admission = ___rest_observation_reset_admission;
#ifdef ___GAMBIT_REST_OBSERVATION
  ___GSTATE->___gate2_group_site = ___gate2_group_site;
  ___GSTATE->___rest_observation_store_fast = ___rest_observation_store_fast;
  ___GSTATE->___rest_observation_adjust_fast = ___rest_observation_adjust_fast;
  ___GSTATE->___rest_observation_pop_fast = ___rest_observation_pop_fast;
  ___GSTATE->___rest_observation_active_ptr = &___rest_observation_active;
  ___GSTATE->___rest_observation_open = ___rest_observation_open;
  ___GSTATE->___rest_observation_case = ___rest_observation_case;
  ___GSTATE->___rest_observation_case_end = ___rest_observation_case_end;
#endif


  ___GSTATE->___alloc_scmobj
    = ___alloc_scmobj;

  ___GSTATE->___release_scmobj
    = ___release_scmobj;

  ___GSTATE->___make_pair
    = ___make_pair;

  ___GSTATE->___make_vector
    = ___make_vector;

  ___GSTATE->___still_obj_refcount_inc
    = ___still_obj_refcount_inc;

  ___GSTATE->___still_obj_refcount_dec
    = ___still_obj_refcount_dec;

  ___GSTATE->___still_obj_refcount
    = ___still_obj_refcount;

  ___GSTATE->___gc_hash_table_ref
    = ___gc_hash_table_ref;

  ___GSTATE->___gc_hash_table_set
    = ___gc_hash_table_set;

  ___GSTATE->___gc_hash_table_union_find
    = ___gc_hash_table_union_find;

  ___GSTATE->___gc_hash_table_rehash
    = ___gc_hash_table_rehash;

  ___GSTATE->___gc_write_barrier_slow
    = ___gc_write_barrier_slow;

  ___GSTATE->___gc_write_barrier_slow_val
    = ___gc_write_barrier_slow_val;

  ___GSTATE->___gc_write_barrier_range
    = ___gc_write_barrier_range;

  ___GSTATE->___gc_shrink_object_slow
    = ___gc_shrink_object_slow;

  ___GSTATE->___gc_generational_stats
    = ___gc_generational_stats;

  ___GSTATE->___gc_set_generational_enabled
    = ___gc_set_generational_enabled;

  ___GSTATE->___gc_satb_barrier_slot
    = ___gc_satb_barrier_slot;

  ___GSTATE->___gc_satb_barrier_val
    = ___gc_satb_barrier_val;

  ___GSTATE->___gc_satb_barrier_range
    = ___gc_satb_barrier_range;

  ___GSTATE->___tc_mount_barrier_slow
    = ___tc_mount_barrier_slow;

  ___GSTATE->___tc_suspend_dirty
    = ___tc_suspend_dirty;

  ___GSTATE->___gc_concurrent_major_stats
    = ___gc_concurrent_major_stats;

  ___GSTATE->___gc_set_concurrent_major_enabled
    = ___gc_set_concurrent_major_enabled;

  ___GSTATE->___gc_start_concurrent_major
    = ___gc_start_concurrent_major;

  ___GSTATE->___gc_major_mark_slice
    = ___gc_major_mark_slice;

  ___GSTATE->___gc_major_mark_idle_slice
    = ___gc_major_mark_idle_slice;

  ___GSTATE->___gc_register_phantom_bytes
    = ___gc_register_phantom_bytes;

  ___GSTATE->___gc_pacing_stats
    = ___gc_pacing_stats;

  ___GSTATE->___gc_refc_bin_create
    = ___gc_refc_bin_create;

  ___GSTATE->___gc_refc_bin_share
    = ___gc_refc_bin_share;

  ___GSTATE->___gc_refc_bin_freeze
    = ___gc_refc_bin_freeze;

  ___GSTATE->___gc_refc_bin_release
    = ___gc_refc_bin_release;

  ___GSTATE->___gc_refc_bin_wrap
    = ___gc_refc_bin_wrap;

  ___GSTATE->___gc_refc_bin_unwrap
    = ___gc_refc_bin_unwrap;

  ___GSTATE->___gc_refc_bin_data
    = ___gc_refc_bin_data;

  ___GSTATE->___gc_refc_bin_length
    = ___gc_refc_bin_length;

  ___GSTATE->___gc_refc_bin_is_immutable
    = ___gc_refc_bin_is_immutable;

  ___GSTATE->___gc_refc_bin_refcount
    = ___gc_refc_bin_refcount;

  ___GSTATE->___cleanup
    = ___cleanup;

  ___GSTATE->___cleanup_and_exit_process
    = ___cleanup_and_exit_process;

  ___GSTATE->___current_vm_resize
    = ___current_vm_resize;

  ___GSTATE->___garbage_collect
    = ___garbage_collect;

  ___GSTATE->___enter_blocking_ffi
    = ___enter_blocking_ffi;

  ___GSTATE->___leave_blocking_ffi
    = ___leave_blocking_ffi;

  ___GSTATE->___gc_primlock_wait_slow
    = ___gc_primlock_wait_slow;

  ___GSTATE->___gc_primlock_wake_all
    = ___gc_primlock_wake_all;

  ___GSTATE->___gc_yield_os_hint
    = ___gc_yield_os_hint;

  ___GSTATE->___time_get_current_time_seconds
    = ___time_get_current_time_seconds;

  ___GSTATE->___time_get_monotonic_ns
    = ___time_get_monotonic_ns;

  ___GSTATE->___setup_vmstate
    = ___setup_vmstate;

  ___GSTATE->___cleanup_vmstate
    = ___cleanup_vmstate;

  ___GSTATE->___setup_pstate
    = ___setup_pstate;

  ___GSTATE->___cleanup_pstate
    = ___cleanup_pstate;

  ___GSTATE->___get_min_heap
    = ___get_min_heap;

  ___GSTATE->___set_min_heap
    = ___set_min_heap;

  ___GSTATE->___get_min_heap
    = ___get_min_heap;

  ___GSTATE->___set_min_heap
    = ___set_min_heap;

  ___GSTATE->___get_max_heap
    = ___get_max_heap;

  ___GSTATE->___set_max_heap
    = ___set_max_heap;

  ___GSTATE->___get_live_percent
    = ___get_live_percent;

  ___GSTATE->___set_live_percent
    = ___set_live_percent;

  ___GSTATE->___get_parallelism_level
    = ___get_parallelism_level;

  ___GSTATE->___set_parallelism_level
    = ___set_parallelism_level;

  ___GSTATE->___get_standard_level
    = ___get_standard_level;

  ___GSTATE->___set_standard_level
    = ___set_standard_level;

  ___GSTATE->___get_debug_settings
    = ___get_debug_settings;

  ___GSTATE->___set_debug_settings
    = ___set_debug_settings;

  ___GSTATE->___get_io_settings
    = ___get_io_settings;

  ___GSTATE->___set_io_settings
    = ___set_io_settings;

  ___GSTATE->___get_gambitdir
    = ___get_gambitdir;

  ___GSTATE->___set_gambitdir
    = ___set_gambitdir;

  ___GSTATE->___get_gambitdir_map
    = ___get_gambitdir_map;

  ___GSTATE->___set_gambitdir_map
    = ___set_gambitdir_map;

  ___GSTATE->___get_module_search_order
    = ___get_module_search_order;

  ___GSTATE->___set_module_search_order
    = ___set_module_search_order;

  ___GSTATE->___get_module_whitelist
    = ___get_module_whitelist;

  ___GSTATE->___set_module_whitelist
    = ___set_module_whitelist;

  ___GSTATE->___get_module_install_mode
    = ___get_module_install_mode;

  ___GSTATE->___set_module_install_mode
    = ___set_module_install_mode;

  ___GSTATE->___get_repl_client_addr
    = ___get_repl_client_addr;

  ___GSTATE->___set_repl_client_addr
    = ___set_repl_client_addr;

  ___GSTATE->___get_repl_server_addr
    = ___get_repl_server_addr;

  ___GSTATE->___set_repl_server_addr
    = ___set_repl_server_addr;

  ___GSTATE->___get_program_startup_info
    = ___get_program_startup_info;

  ___GSTATE->___call
    = ___call;

  ___GSTATE->___run
    = ___run;

#ifdef ___USE_UNWIND_C_STACK_TO_TRAMPOLINE

  ___GSTATE->___unwind_c_stack_to_trampoline
    = ___unwind_c_stack_to_trampoline;

#endif

#ifdef ___SUPPORT_LOWLEVEL_EXEC

  ___GSTATE->___lowlevel_exec
    = ___lowlevel_exec;

#endif

  ___GSTATE->___machine_code_block_fixup
    = ___machine_code_block_fixup;

  ___GSTATE->___throw_error
    = ___throw_error;

  ___GSTATE->___propagate_error
    = ___propagate_error;

#ifdef ___DEBUG_HOST_CHANGES

  ___GSTATE->___register_host_entry
    = ___register_host_entry;

#endif

#ifdef ___ACTIVITY_LOG

  ___GSTATE->___actlog_add_pstate
    = ___actlog_add_pstate;

  ___GSTATE->___actlog_begin_pstate
    = ___actlog_begin_pstate;

  ___GSTATE->___actlog_end_pstate
    = ___actlog_end_pstate;

  ___GSTATE->___actlog_start
    = ___actlog_start;

  ___GSTATE->___actlog_stop
    = ___actlog_stop;

  ___GSTATE->___actlog_dump
    = ___actlog_dump;

#endif

  ___GSTATE->___raise_high_level_interrupt_pstate
    = ___raise_high_level_interrupt_pstate;

  ___GSTATE->___get_next_high_level_interrupt_pstate
    = ___get_next_high_level_interrupt_pstate;

  ___GSTATE->___init_procedural_interrupt
    = ___init_procedural_interrupt;

  ___GSTATE->___raise_procedural_interrupt_pstate
    = ___raise_procedural_interrupt_pstate;

  ___GSTATE->___raise_interrupt_vmstate
    = ___raise_interrupt_vmstate;

  ___GSTATE->___raise_interrupt
    = ___raise_interrupt;

  ___GSTATE->___service_interrupts_pstate
    = ___service_interrupts_pstate;

  ___GSTATE->___refresh_interrupts_pstate
    = ___refresh_interrupts_pstate;

  ___GSTATE->___disable_interrupts_pstate
    = ___disable_interrupts_pstate;

  ___GSTATE->___enable_interrupts_pstate
    = ___enable_interrupts_pstate;

  ___GSTATE->___mask_all_interrupts_begin
    = ___mask_all_interrupts_begin;

  ___GSTATE->___mask_all_interrupts_end
    = ___mask_all_interrupts_end;

  ___GSTATE->___mask_user_interrupts_begin
    = ___mask_user_interrupts_begin;

  ___GSTATE->___mask_user_interrupts_end
    = ___mask_user_interrupts_end;

  ___GSTATE->___mask_heartbeat_interrupts_begin
    = ___mask_heartbeat_interrupts_begin;

  ___GSTATE->___mask_heartbeat_interrupts_end
    = ___mask_heartbeat_interrupts_end;

  ___GSTATE->___mask_child_interrupts_begin
    = ___mask_child_interrupts_begin;

  ___GSTATE->___mask_child_interrupts_end
    = ___mask_child_interrupts_end;

  ___GSTATE->___alloc_mem
    = ___alloc_mem;

  ___GSTATE->___free_mem
    = ___free_mem;

  ___GSTATE->___alloc_mem_code
    = ___alloc_mem_code;

  ___GSTATE->___free_mem_code
    = ___free_mem_code;

  ___GSTATE->___make_executable_mem_code
    = ___make_executable_mem_code;

  ___GSTATE->___thread_init_from_self
    = ___thread_init_from_self;

  ___GSTATE->___thread_create
    = ___thread_create;

  ___GSTATE->___thread_join
    = ___thread_join;

  ___GSTATE->___thread_exit
    = ___thread_exit;

#ifdef ___DEFINE_THREAD_LOCAL_STORAGE_GETTER_SETTER

  ___GSTATE->___get_tls_ptr
    = ___get_tls_ptr;

  ___GSTATE->___set_tls_ptr
    = ___set_tls_ptr;

#endif

#endif
}


___EXP_FUNC(___SCMOBJ,___setup)
   ___P((___setup_params_struct *setup_params),
        (setup_params)
___setup_params_struct *setup_params;)
{
  ___SCMOBJ err;
  ___virtual_machine_state ___vms = &___GSTATE->vmstate0;
  ___processor_state ___ps;
  ___SCMOBJ module_descrs;
  ___SCMOBJ supply_modules;
  int registry_owned=0;
  ___mod_or_lnk mol;

  /*
   * Check for valid setup_params structure.
   */

  if (setup_params == 0 ||
      setup_params->version != ___VERSION)
    return ___FIX(___UNKNOWN_ERR);

  /*
   * Remember setup parameters.
   */

  if (!vm_registry_begin_setup()) return ___FIX(___UNKNOWN_ERR);
  registry_owned=1;
  ___GSTATE->setup_params = *setup_params;
#ifndef ___SINGLE_THREADED_VMS
  if (!vm_alloc_processor_storage(___vms, vm_compute_processor_capacity())) {
    ___WORD_STORE_RELEASE(&vm_registry_gate, VM_REGISTRY_CLOSED);
    return ___FIX(___HEAP_OVERFLOW_ERR);
  }
#endif
  ___ps = ___PSTATE_FROM_PROCESSOR_ID(0,___vms);

  /*
   * Disallow cleanup, in case setup fails.
   */

  ___GSTATE->setup_state = 2;

  /*
   * Set virtual machine to clean state.
   */

  ___vms->processor_count = 0;

#ifndef ___SINGLE_VM


  ___vms->prev = ___vms;
  ___vms->next = ___vms;

#endif

#ifdef ___DEBUG

  /*
   * Check that the endianness is correct.
   */

  ___U16 endianness_test = 0x0102;

  if (*___CAST(___U8*,&endianness_test) !=
#ifdef ___LITTLE_ENDIAN
      0x02
#else
      0x01
#endif
      )
    {
      static char *msgs[] = { "Endianness is incorrectly set!", NULL };
      ___fatal_error (msgs);
    }

#endif

  /*
   * Setup interrupt system of processor 0 of vm 0.
   */

  {
    ___virtual_machine_state ___vms = &___GSTATE->vmstate0;
    ___processor_state initial = ___PSTATE_FROM_PROCESSOR_ID(0,___vms);
    initial->context = ___EXECUTION_CONTEXT_FROM_PROCESSOR_ID(0,___vms);
    setup_interrupts_pstate (initial);
  }

  /*
   * Setup support for dynamic linking.
   */

  setup_dynamic_linking ();

  /*
   * Setup the operating system and memory management modules.
   */

  if ((err = setup_os_and_mem ()) != ___FIX(___NO_ERR)) {
    vm_free_processor_storage(___vms);
    ___WORD_STORE_RELEASE(&vm_registry_gate,VM_REGISTRY_CLOSED);
    return err;
  }

  /*
   * Allow cleanup.
   */

  ___GSTATE->setup_state = 1;

  /*
   * Setup program's linker structure.
   */

  mol = linker_to_mod_or_lnk (___GSTATE->setup_params.linker);

  /*
   * Initialize symbol table, keyword table, global variables
   * and primitives.
   */

  init_symkey_glo1 (mol);
  do
    {
      err=init_symkey_glo2(mol);
      if (err!=___FIX(___NO_ERR)) break;

      /*
       * Setup each module.
       */

      err = setup_modules (___ps, mol, 0);

      if (___FIXNUMP(err))
        break;

      ___GSTATE->program_descr = err;

      /*
       * Setup kernel handlers.
       */

      if ((err = setup_kernel_handlers ()) != ___FIX(___NO_ERR))
        break;

      /*
       * Create list of command line arguments (for ##command-line).
       */

      if ((err = setup_command_line_arguments ())
          != ___FIX(___NO_ERR))
        break;

      /*
       * Setup the main virtual machine.
       */

      if ((err = setup_vmstate_owned (___vms))
          != ___FIX(___NO_ERR))
        break;

#ifndef ___SINGLE_THREADED_VMS

      /*
       * Associate the current OS thread with the processor state
       * it is running.
       */

      if ((err = ___thread_init_from_self (&___ps->os_thread))
          != ___FIX(___NO_ERR))
        break;

#endif

      /*
       * Setup current OS thread so that it can find the processor state
       * it is running.
       */

      ___thread_set_pstate (___ps);
      ___WORD_STORE_RELEASE(&___vms->lifecycle->phase,___VM_LIVE);
      vm_registry_publish(___vms); vm_registry_open(); registry_owned=0;
      ___glo_list_open();

      /*
       * By convention, the main module is the last one in the module
       * descriptors.
       */

      module_descrs = ___VECTORELEM(___GSTATE->program_descr, 0);

      supply_modules = ___VECTORELEM(___VECTORELEM(module_descrs,
                                                   ___INT(___VECTORLENGTH(module_descrs))-1),
                                     ___MODULE_DESCR_SUPPLY_MODS);

      ___vms->main_module_ref = ___VECTORELEM(supply_modules,
                                              ___INT(___VECTORLENGTH(supply_modules))-1);

      /*
       * Start virtual machine execution by loading _kernel module.
       */

      err = ___run (___PSP
                    ___VECTORELEM(
                      ___VECTORELEM(___VECTORELEM(___GSTATE->program_descr, 0), 0),
                      ___MODULE_DESCR_THUNK));
    } while (0);

  /*
   * Cleanup if there are any errors.
   */

  if (registry_owned) {
    /* No VM was published. The registry writer still owns every known setup
     * stage; it does not pass through the LIVE-owner teardown protocol. */
    abort_vm_setup(___vms);
#ifndef ___SINGLE_VM

#endif
    cleanup_os_and_mem();___GSTATE->setup_state=2;
    vm_free_processor_storage(___vms);
    ___WORD_STORE_RELEASE(&vm_registry_gate,VM_REGISTRY_CLOSED);
  }else if (err != ___FIX(___NO_ERR)) {
#ifdef __APPLE__
    if (err > ___FIX(___NO_ERR))
      ___dyn_process_prepare_exit ();
#endif
    cleanup_runtime(1);
  }
  return err;
}


/*---------------------------------------------------------------------------*/
