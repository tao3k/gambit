/*---------------------------------------------------------------------------*/

___HIDDEN void setup_dynamic_linking_runtime ___PVOID
{
#ifndef ___CAN_IMPORT_DYNAMICALLY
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

  ___GSTATE->___gc_hash_table_set_ps
    = ___gc_hash_table_set_ps;

  ___GSTATE->___gc_hash_table_union_find
    = ___gc_hash_table_union_find;

  ___GSTATE->___gc_hash_table_union_find_ps
    = ___gc_hash_table_union_find_ps;

  ___GSTATE->___gc_hash_table_rehash
    = ___gc_hash_table_rehash;

  ___GSTATE->___gc_hash_table_rehash_ps
    = ___gc_hash_table_rehash_ps;

  ___GSTATE->___gc_write_barrier_slow_val
    = ___gc_write_barrier_slow_val;

  ___GSTATE->___gc_store_barrier_trap
    = ___gc_store_barrier_trap;

  ___GSTATE->___gc_always_barrier_trap
    = ___gc_always_barrier_trap;

  ___GSTATE->___gc_store_same3_trap
    = ___gc_store_same3_trap;

  ___GSTATE->___gc_write_barrier_slow
    = ___gc_write_barrier_slow;

  ___GSTATE->___gc_write_barrier_range
    = ___gc_write_barrier_range;

  ___GSTATE->___gc_shrink_object_slow
    = ___gc_shrink_object_slow;

  ___GSTATE->___cleanup
    = ___cleanup;

  ___GSTATE->___cleanup_and_exit_process
    = ___cleanup_and_exit_process;

  ___GSTATE->___current_vm_resize
    = ___current_vm_resize;

  ___GSTATE->___garbage_collect
    = ___garbage_collect;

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


