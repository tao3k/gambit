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
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_STORE_RELEASE(
    ___CAST(___VOLATILE ___WORD*, &___GSTATE->setup_params.module_whitelist),
    ___CAST(___WORD, module_whitelist));
#else
  ___GSTATE->setup_params.module_whitelist = module_whitelist;
#endif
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
#ifndef ___SINGLE_THREADED_VMS
  return ___CAST(___UCS_2STRING,
                 ___WORD_LOAD_ACQUIRE(
                   ___CAST(___VOLATILE ___WORD*,
                           &___GSTATE->setup_params.repl_client_addr)));
#else
  return ___GSTATE->setup_params.repl_client_addr;
#endif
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
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_STORE_RELEASE(
    ___CAST(___VOLATILE ___WORD*, &___GSTATE->setup_params.repl_client_addr),
    ___CAST(___WORD, repl_client_addr));
#else
  ___GSTATE->setup_params.repl_client_addr = repl_client_addr;
#endif
}


___EXP_FUNC(___UCS_2STRING,___get_repl_server_addr) ___PVOID
{
#ifndef ___SINGLE_THREADED_VMS
  return ___CAST(___UCS_2STRING,
                 ___WORD_LOAD_ACQUIRE(
                   ___CAST(___VOLATILE ___WORD*,
                           &___GSTATE->setup_params.repl_server_addr)));
#else
  return ___GSTATE->setup_params.repl_server_addr;
#endif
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
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_STORE_RELEASE(
    ___CAST(___VOLATILE ___WORD*, &___GSTATE->setup_params.repl_server_addr),
    ___CAST(___WORD, repl_server_addr));
#else
  ___GSTATE->setup_params.repl_server_addr = repl_server_addr;
#endif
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

  {
    ___SCMOBJ e = ___NONNULLSTRINGLIST_to_SCMOBJ
                    (NULL, /* allocate as permanent object */
                     argv,
                     &___GSTATE->command_line,
                     0,
                     ___CE(___COMMAND_LINE_CE_SELECT));
    if (e == ___FIX(___CTOS_NONNULLUTF_16STRINGLIST_ERR))
      {
        static char *msgs[] = { "A command line argument is not valid Unicode", NULL };
        ___fatal_error (msgs);
      }
    return e;
  }
}


___HIDDEN void setup_kernel_handlers ___PVOID
{
  ___SCMOBJ ___start;

#define ___PH_LBL0 1

  /*
   * The label numbers must match those in the procedure
   * "##kernel-handlers" in the file "_kernel.scm".
   */

  ___start = ___PRMCELL(___G__23__23_kernel_2d_handlers.prm);

  ___GSTATE->handler_sfun_conv_error = ___LBL(0);
  ___GSTATE->handler_cfun_conv_error = ___LBL(1);
  ___GSTATE->handler_stack_limit     = ___LBL(2);
  ___GSTATE->handler_heap_limit      = ___LBL(3);
  ___GSTATE->handler_not_proc        = ___LBL(4);
  ___GSTATE->handler_not_proc_glo    = ___LBL(5);
  ___GSTATE->handler_wrong_nargs     = ___LBL(6);
  ___GSTATE->handler_get_rest        = ___LBL(7);
  ___GSTATE->handler_get_key         = ___LBL(8);
  ___GSTATE->handler_get_key_rest    = ___LBL(9);
  ___GSTATE->handler_force           = ___LBL(10);
  ___GSTATE->handler_return_to_c     = ___LBL(11);
  ___GSTATE->handler_break           = ___LBL(12);
  ___GSTATE->internal_return         = ___LBL(13);

  /*
   * The label numbers must match those in the procedure
   * "##dynamic-env-bind" in the file "_kernel.scm".
   */

  ___start = ___PRMCELL(___G__23__23_dynamic_2d_env_2d_bind.prm);

  ___GSTATE->dynamic_env_bind_return = ___LBL(1);

#undef ___PH_LBL0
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
#ifdef ___HAVE_GOOD_HYPOT
  ___GSTATE->hypot = hypot;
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

  setup_gstate_c_intf_exports ();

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

  ___GSTATE->___gc_hash_table_ref_ps
    = ___gc_hash_table_ref_ps;

  ___GSTATE->___gc_hash_table_set
    = ___gc_hash_table_set;

  ___GSTATE->___gc_write_barrier_slow_val
    = ___gc_write_barrier_slow_val;

  ___GSTATE->___gc_store_barrier_trap
    = ___gc_store_barrier_trap;

  ___GSTATE->___gc_always_barrier_trap
    = ___gc_always_barrier_trap;

  ___GSTATE->___gc_satb_imm_trap
    = ___gc_satb_imm_trap;

  ___GSTATE->___gc_store_same3_trap
    = ___gc_store_same3_trap;

  ___GSTATE->___gc_write_barrier_slow
    = ___gc_write_barrier_slow;

  ___GSTATE->___gc_write_barrier_range
    = ___gc_write_barrier_range;

  ___GSTATE->___gc_satb_barrier_val
    = ___gc_satb_barrier_val;

  ___GSTATE->___gc_satb_barrier_range
    = ___gc_satb_barrier_range;

  ___GSTATE->___gc_shrink_object_slow
    = ___gc_shrink_object_slow;

  ___GSTATE->___gc_hash_table_set_ps
    = ___gc_hash_table_set_ps;

  ___GSTATE->___gc_hash_table_rehash_ps
    = ___gc_hash_table_rehash_ps;

  ___GSTATE->___gc_hash_table_union_find_ps
    = ___gc_hash_table_union_find_ps;

  ___GSTATE->___try_return_oneshot_fiber_cont
    = ___try_return_oneshot_fiber_cont;

  ___GSTATE->___try_return_oneshot_underflow_cont
    = ___try_return_oneshot_underflow_cont;

  ___GSTATE->___gc_hash_table_union_find
    = ___gc_hash_table_union_find;

  ___GSTATE->___gc_hash_table_rehash
    = ___gc_hash_table_rehash;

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

  ___GSTATE->___enter_zero_gc_region
    = ___enter_zero_gc_region;

  ___GSTATE->___leave_zero_gc_region
    = ___leave_zero_gc_region;

  ___GSTATE->___zero_gc_region_trap
    = ___zero_gc_region_trap;

  ___GSTATE->___call_in_zero_gc_region
    = ___call_in_zero_gc_region;

  ___GSTATE->___call_in_zero_gc_request_arena
    = ___call_in_zero_gc_request_arena;

  ___GSTATE->___zero_gc_shm_slab_borrow_span
    = ___zero_gc_shm_slab_borrow_span;

  ___GSTATE->___zero_gc_shm_slab_unborrow_span
    = ___zero_gc_shm_slab_unborrow_span;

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

#ifdef ___USE_emulated_sync

  ___GSTATE->___emulated_compare_and_swap_word
    = ___emulated_compare_and_swap_word;

  ___GSTATE->___emulated_fetch_and_add_word
    = ___emulated_fetch_and_add_word;

  ___GSTATE->___emulated_fetch_and_clear_word
    = ___emulated_fetch_and_clear_word;

#endif

#ifdef ___DEFINE_THREAD_LOCAL_STORAGE_GETTER_SETTER

  ___GSTATE->___get_tls_ptr
    = ___get_tls_ptr;

  ___GSTATE->___set_tls_ptr
    = ___set_tls_ptr;

#endif

#endif
}


