/* File: "_os_dyn/mir-loader.inc" */

/*
 * Self-contained Direct-MIR dynamic module loader ("#!GMIRX\n" indexed lazy,
 * "#!GMIRB\n" binary, and "#!GMIR1\n" text), shared executable arena,
 * per-cluster on-demand JIT compilation, and atomic packer.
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
    void *mod_handle;
  } ___gmir_module_header;

typedef struct ___gmir_idx_header { ___U32 n_clusters; ___U32 reserved; } ___gmir_idx_header;
typedef struct ___gmir_idx_slice  { ___U64 off; ___U64 len; } ___gmir_idx_slice;

typedef struct ___gmir_code_slab
  {
    struct ___gmir_code_slab *next;
    unsigned char *base, *cur, *end;
    size_t len;
  } ___gmir_code_slab;

typedef struct ___gmir_data_slab
  {
    struct ___gmir_data_slab *next;
    unsigned char *cur, *end;
    unsigned char buf[1];
  } ___gmir_data_slab;

typedef struct ___gmir_mod_handle
  {
    void *ctx;
    ___gmir_alloc_vtbl alloc;
    int pin_phase;
    ___gmir_data_slab *slabs;
    void **extras;
    size_t n_extras, cap_extras;
    unsigned char *mmap_base;
    size_t mmap_len;
    ___U32 n_clusters, compiled_clusters;
    ___gmir_idx_slice *cluster_slices;
    void **cluster_ctxs;
    void **cluster_code;
    ___gmir_mod_wrapper *wrapper;
  } ___gmir_mod_handle;

___HIDDEN const char *gmir_target_name = 0;
___HIDDEN void *gmir_target_addr = 0;
___HIDDEN ___gmir_code_slab *gmir_code_slabs = 0;
___HIDDEN size_t gmir_page_size = 0;
___HIDDEN const unsigned char *gmir_mem_cur = 0;
___HIDDEN const unsigned char *gmir_mem_end = 0;

___HIDDEN int gmir_mem_reader (void *ctx)
{
  (void)ctx;
  return (gmir_mem_cur < gmir_mem_end) ? (int)(*gmir_mem_cur++) : EOF;
}

#if ___GMIR_USE_BRIDGE && defined(___SUPPORT_LABEL_VALUES)
___HIDDEN void gmir_lazy_unregister_locked (___gmir_mod_wrapper *w);
#endif

/* Shared executable arena (one contiguous 128 MiB MAP_JIT/exec slab). */
___HIDDEN void *gmir_code_mem_map (size_t len, void *ud)
{
  ___gmir_code_slab *s;
  size_t rsz;
  int prot, flags;
  void *m;
  (void)ud;

  if (len >= (size_t)64 * 1024 * 1024)
    return 0;
  if (gmir_page_size == 0)
    {
      long ps = sysconf (_SC_PAGESIZE);
      gmir_page_size = (ps > 0) ? (size_t)ps : 4096;
    }
  len = (len + gmir_page_size - 1) & ~(gmir_page_size - 1);
  if (len == 0)
    len = gmir_page_size;

  s = gmir_code_slabs;
  if (s == 0 || (size_t)(s->end - s->cur) < len)
    {
      rsz = (len > (size_t)128 * 1024 * 1024) ? len : (size_t)128 * 1024 * 1024;
#if defined(__APPLE__) && defined(__aarch64__)
      prot = PROT_READ | PROT_WRITE | PROT_EXEC;
      flags = MAP_PRIVATE | MAP_ANONYMOUS | MAP_JIT;
#else
      prot = PROT_EXEC;
      flags = MAP_PRIVATE | MAP_ANONYMOUS;
#endif
      m = mmap (0, rsz, prot, flags, -1, 0);
      if (m == MAP_FAILED)
        return 0;
      s = (___gmir_code_slab *)malloc (sizeof (___gmir_code_slab));
      if (s == 0)
        {
          munmap (m, rsz);
          return 0;
        }
      s->next = gmir_code_slabs;
      s->base = s->cur = (unsigned char *)m;
      s->end = s->base + rsz;
      s->len = rsz;
      gmir_code_slabs = s;
    }
  m = (void *)s->cur;
  s->cur += len;
  return m;
}

___HIDDEN int gmir_code_mem_unmap (void *addr, size_t len, void *ud)
{
  (void)addr; (void)len; (void)ud;
  return 0;
}

___HIDDEN int gmir_code_mem_protect (void *addr, size_t len, ___gmir_mem_protect prot, void *ud)
{
  (void)ud;
#if defined(__APPLE__) && defined(__aarch64__)
  if (pthread_jit_write_protect_supported_np ())
    pthread_jit_write_protect_np (prot == ___GMIR_PROT_WRITE_EXEC ? 0 : 1);
  if (prot != ___GMIR_PROT_WRITE_EXEC)
    sys_icache_invalidate (addr, len);
  return 0;
#else
  return mprotect (addr, len,
                   prot == ___GMIR_PROT_WRITE_EXEC
                     ? (PROT_READ | PROT_WRITE | PROT_EXEC)
                     : (PROT_READ | PROT_EXEC));
#endif
}

___HIDDEN ___gmir_code_alloc_vtbl gmir_shared_code_alloc =
  { gmir_code_mem_map, gmir_code_mem_unmap, gmir_code_mem_protect, 0 };

/* Per-module slab allocator pinning MIR_load_module data/bss across MIR_other_finish. */
___HIDDEN int gmir_is_pinned (___gmir_mod_handle *mh, void *ptr)
{
  unsigned char *p = (unsigned char *)ptr;
  ___gmir_data_slab *s;
  size_t i;
  for (s = mh->slabs; s != 0; s = s->next)
    if (p >= s->buf && p < s->end)
      return 1;
  for (i = 0; i < mh->n_extras; i++)
    if (mh->extras[i] == ptr)
      return 1;
  return 0;
}

___HIDDEN void gmir_add_extra (___gmir_mod_handle *mh, void *ptr)
{
  if (ptr == 0 || gmir_is_pinned (mh, ptr))
    return;
  if (mh->n_extras == mh->cap_extras)
    {
      size_t ncap = mh->cap_extras ? mh->cap_extras * 2 : 8;
      void **next = (void **)realloc (mh->extras, ncap * sizeof (void *));
      if (next == 0)
        return;
      mh->extras = next;
      mh->cap_extras = ncap;
    }
  mh->extras[mh->n_extras++] = ptr;
}

___HIDDEN void *gmir_slab_alloc (___gmir_mod_handle *mh, size_t sz, int zero)
{
  size_t asz = (sz + 15) & ~(size_t)15;
  ___gmir_data_slab *s = mh->slabs;
  void *res;
  if (asz == 0)
    asz = 16;
  if (s == 0 || (size_t)(s->end - s->cur) < asz)
    {
      size_t cap = (asz > 32768) ? asz : 65536;
      s = (___gmir_data_slab *)malloc (sizeof (___gmir_data_slab) + cap);
      if (s == 0)
        return 0;
      s->next = mh->slabs;
      s->cur = s->buf;
      s->end = s->buf + cap;
      mh->slabs = s;
    }
  res = (void *)s->cur;
  s->cur += asz;
  if (zero && sz > 0)
    memset (res, 0, sz);
  return res;
}

___HIDDEN void *gmir_alloc_malloc (size_t sz, void *ud)
{
  ___gmir_mod_handle *mh = (___gmir_mod_handle *)ud;
  return mh->pin_phase ? gmir_slab_alloc (mh, sz, 0) : malloc (sz);
}

___HIDDEN void *gmir_alloc_calloc (size_t n, size_t sz, void *ud)
{
  ___gmir_mod_handle *mh = (___gmir_mod_handle *)ud;
  return mh->pin_phase ? gmir_slab_alloc (mh, n * sz, 1) : calloc (n, sz);
}

___HIDDEN void *gmir_alloc_realloc (void *ptr, size_t old_sz, size_t new_sz, void *ud)
{
  ___gmir_mod_handle *mh = (___gmir_mod_handle *)ud;
  if (ptr == 0)
    return gmir_alloc_malloc (new_sz, ud);
  if (gmir_is_pinned (mh, ptr) || mh->pin_phase)
    {
      int pinned = gmir_is_pinned (mh, ptr);
      void *np = mh->pin_phase ? gmir_slab_alloc (mh, new_sz, 0) : malloc (new_sz);
      if (np != 0 && old_sz > 0)
        memcpy (np, ptr, old_sz < new_sz ? old_sz : new_sz);
      if (!pinned)
        free (ptr);
      return np;
    }
  return realloc (ptr, new_sz);
}

___HIDDEN void gmir_alloc_free (void *ptr, void *ud)
{
  if (ptr != 0 && !gmir_is_pinned ((___gmir_mod_handle *)ud, ptr))
    free (ptr);
}

___HIDDEN void gmir_unmap_lazy_locked (___gmir_mod_handle *mh)
{
  if (mh->mmap_base != 0)
    {
      munmap ((void *)mh->mmap_base, mh->mmap_len);
      mh->mmap_base = 0;
      mh->mmap_len = 0;
    }
  free (mh->cluster_slices);
  mh->cluster_slices = 0;
}

___HIDDEN void gmir_free_handle_locked (___gmir_mod_handle *mh)
{
  ___gmir_data_slab *s;
  size_t i;
  ___U32 c;
  if (mh == 0)
    return;
  if (mh->wrapper != 0)
    {
#if ___GMIR_USE_BRIDGE && defined(___SUPPORT_LABEL_VALUES)
      gmir_lazy_unregister_locked (mh->wrapper);
#endif
      mh->wrapper->mod_handle = 0;
      mh->wrapper = 0;
    }
  gmir_unmap_lazy_locked (mh);
  if (mh->cluster_ctxs != 0)
    {
      for (c = 0; c < mh->n_clusters; c++)
        if (mh->cluster_ctxs[c] != 0 && gmir_api.state == 1 && gmir_api.finish_ctx != 0)
          gmir_api.finish_ctx (mh->cluster_ctxs[c]);
      free (mh->cluster_ctxs);
    }
  free (mh->cluster_code);
  if (mh->ctx != 0 && gmir_api.state == 1 && gmir_api.finish_ctx != 0)
    gmir_api.finish_ctx (mh->ctx);
  for (s = mh->slabs; s != 0; )
    {
      ___gmir_data_slab *next = s->next;
      free (s);
      s = next;
    }
  for (i = 0; i < mh->n_extras; i++)
    free (mh->extras[i]);
  free (mh->extras);
  free (mh);
}

/* Shared load/link/JIT/pin/reclaim driver used for both shell and lazy clusters. */
___HIDDEN void gmir_jit_module_locked (___gmir_mod_handle *mh,
                                       void *ctx,
                                       ___gmir_mir_module *mod,
                                       gmir_set_iface_fn_t set_iface,
                                       gmir_resolver_fn_t resolver,
                                       volatile int *gen_active_out,
                                       int attach_hdr_handle)
{
  ___gmir_mir_item *pre_tail = mod->items_tail;
  mh->pin_phase = 1;
  gmir_api.load_module (ctx, (void *)mod);
  mh->pin_phase = 0;
  gmir_api.gen_init (ctx);
  *gen_active_out = 1;
  gmir_api.gen_set_opt_level (ctx, gmir_opt_level ());
  gmir_api.link (ctx, set_iface, resolver);
  gmir_api.gen_finish (ctx);
  *gen_active_out = 0;

  if (attach_hdr_handle)
    {
      ___gmir_mir_item *it;
      for (it = mod->items_head; it != 0; it = it->next)
        if (it->item_type == 5 && it->section_head_p && it->addr != 0)
          {
            const char *iname = gmir_api.item_name (ctx, (void *)it);
            if (iname != 0 && strcmp (iname, "D_gmir_hdr") == 0)
              {
                ((___gmir_module_header *)it->addr)->mod_handle = (void *)mh;
                break;
              }
          }
    }

  if (gmir_api.other_finish != 0)
    {
      ___gmir_mir_item *it = (pre_tail != 0) ? pre_tail->next : mod->items_head;
      for (; it != 0; it = it->next)
        {
          if (it->section_head_p && it->addr != 0)
            gmir_add_extra (mh, it->addr);
          if (it->item_type == 5 && it->u_ptr != 0)
            gmir_add_extra (mh, it->u_ptr);
        }
      gmir_api.other_finish (ctx);
    }
}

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
  if ((hdr->magic == ___GMIR_HDR_MAGIC || hdr->magic == ___GMIR_IDX_HDR_MAGIC) &&
      hdr->label_size == ___LABEL_SIZE &&
      hdr->abi_flags == gmir_expected_abi_flags ())
    {
      w->mod.sizeof_module_struct = (int)sizeof (___module_struct);
      w->mod.sizeof_global_state_struct = (int)sizeof (___global_state_struct);
      w->mod.sizeof_virtual_machine_state_struct = (int)sizeof (___virtual_machine_state_struct);
      w->mod.sizeof_processor_state_struct = (int)sizeof (___processor_state_struct);
    }

  w->mod.name = hdr->name;
  w->mod.glotbl = hdr->glotbl;     w->mod.glocount = (int)hdr->glocount;
  w->mod.supcount = (int)hdr->supcount; w->mod.glo_names = hdr->glo_names;
  w->mod.symtbl = hdr->symtbl;     w->mod.symcount = (int)hdr->symcount;
  w->mod.sym_names = hdr->sym_names;
  w->mod.keytbl = hdr->keytbl;     w->mod.keycount = (int)hdr->keycount;
  w->mod.key_names = hdr->key_names;
  w->mod.lp = hdr->lp;             w->mod.lbltbl = hdr->lbltbl;
  w->mod.lblcount = (int)hdr->lblcount;
  w->mod.ofdtbl = hdr->ofdtbl;     w->mod.ofd_length = (int)hdr->ofd_length;
  w->mod.cnstbl = hdr->cnstbl;     w->mod.cnscount = (int)hdr->cnscount;
  w->mod.subtbl = hdr->subtbl;     w->mod.subcount = (int)hdr->subcount;
  w->mod.setup_mod = hdr->setup_mod;
  w->mod.init_mod = hdr->init_mod;
  w->mod.script_line = hdr->script_line;
  w->mod.moddescr = hdr->moddescr;
  if (hdr->magic == ___GMIR_IDX_HDR_MAGIC)
    {
      w->indexed_lazy = 1;
      w->mod_handle = hdr->mod_handle;
      w->cluster_spans = (___WORD *)hdr->mir_hosts;
    }
  else
    w->mir_hosts = hdr->mir_hosts;

  GMIR_LOCK ();
  w->next = gmir_wrappers_head;
  gmir_wrappers_head = w;
  if (w->indexed_lazy && w->mod_handle != 0)
    ((___gmir_mod_handle *)w->mod_handle)->wrapper = w;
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
    "fabs", "fmod", "hypot", "scalbn", "ilogb", "copysign", 0
  };
  int i;

  if (strcmp (name, "___gmir_entry_trampoline") == 0) return (void *)&___gmir_entry_trampoline;
#if ___GMIR_USE_BRIDGE
  if (strcmp (name, "___mir_preserve_none_bridge") == 0) return (void *)&___mir_preserve_none_bridge;
#endif
  if (strcmp (name, "___trunc") == 0)              return (void *)&___trunc;
  if (strcmp (name, "___round") == 0)              return (void *)&___round;
  if (strcmp (name, "___copysign") == 0)           return (void *)&___copysign;
  if (strcmp (name, "___mir_vector_cas") == 0)     return (void *)&___mir_vector_cas;
  if (strcmp (name, "___mir_processor") == 0)      return (void *)&___mir_processor;
  if (strcmp (name, "___mir_primitive_lock") == 0) return (void *)&___mir_primitive_lock;
  if (strcmp (name, "___mir_primitive_unlock") == 0) return (void *)&___mir_primitive_unlock;

  for (i = 0; libm_syms[i] != 0; i++)
    if (strcmp (name, libm_syms[i]) == 0)
      return dlsym (RTLD_DEFAULT, name);
  return 0;
}

#if ___GMIR_USE_BRIDGE && defined(___SUPPORT_LABEL_VALUES)

typedef struct ___gmir_lazy_mod_entry { ___UWORD lo, hi; ___gmir_mod_wrapper *w; } ___gmir_lazy_mod_entry;
___HIDDEN ___gmir_lazy_mod_entry *gmir_lazy_mods = 0;
___HIDDEN size_t gmir_lazy_mods_len = 0, gmir_lazy_mods_cap = 0;
___HIDDEN ___module_struct *gmir_active_cluster_mod = 0;
___HIDDEN void *gmir_cluster_gen_addr = 0;

___HIDDEN void gmir_lazy_register_locked (___gmir_mod_wrapper *w)
{
  ___UWORD lo, hi;
  size_t pos;
  if (w == 0 || w->mod.lp == 0 || w->mod.lblcount <= 0)
    return;
  lo = (___UWORD)(*w->mod.lp);
  hi = lo + (___UWORD)w->mod.lblcount * (___LABEL_SIZE * ___WS);
  if (gmir_lazy_mods_len == gmir_lazy_mods_cap)
    {
      size_t ncap = gmir_lazy_mods_cap ? gmir_lazy_mods_cap * 2 : 32;
      ___gmir_lazy_mod_entry *next = (___gmir_lazy_mod_entry *)realloc (
        gmir_lazy_mods, ncap * sizeof (___gmir_lazy_mod_entry));
      if (next == 0) return;
      gmir_lazy_mods = next;
      gmir_lazy_mods_cap = ncap;
    }
  for (pos = gmir_lazy_mods_len; pos > 0 && gmir_lazy_mods[pos - 1].lo > lo; pos--)
    gmir_lazy_mods[pos] = gmir_lazy_mods[pos - 1];
  gmir_lazy_mods[pos].lo = lo;
  gmir_lazy_mods[pos].hi = hi;
  gmir_lazy_mods[pos].w = w;
  gmir_lazy_mods_len++;
}

___HIDDEN void gmir_lazy_unregister_locked (___gmir_mod_wrapper *w)
{
  size_t i;
  for (i = 0; i < gmir_lazy_mods_len; i++)
    if (gmir_lazy_mods[i].w == w)
      {
        memmove (&gmir_lazy_mods[i], &gmir_lazy_mods[i + 1],
                 (gmir_lazy_mods_len - i - 1) * sizeof (___gmir_lazy_mod_entry));
        gmir_lazy_mods_len--;
        return;
      }
}

___HIDDEN void gmir_lazy_cleanup_locked ___PVOID
{
  free (gmir_lazy_mods);
  gmir_lazy_mods = 0;
  gmir_lazy_mods_len = gmir_lazy_mods_cap = 0;
}

___HIDDEN void *gmir_cluster_import_resolver (const char *name)
{
  ___module_struct *m = gmir_active_cluster_mod;
  if (m != 0 && name[0] == 'D' && name[1] == '_')
    {
      if (strcmp (name, "D_lp") == 0)     return (void *)m->lp;
      if (strcmp (name, "D_glotbl") == 0) return (void *)m->glotbl;
      if (strcmp (name, "D_cnstbl") == 0) return (void *)m->cnstbl;
      if (strcmp (name, "D_subtbl") == 0) return (void *)m->subtbl;
      if (strcmp (name, "D_symtbl") == 0) return (void *)m->symtbl;
      if (strcmp (name, "D_keytbl") == 0) return (void *)m->keytbl;
    }
  return gmir_import_resolver (name);
}

___HIDDEN void gmir_cluster_set_interface (void *ctx, void *func_item)
{
  if (func_item == 0) gmir_api.set_gen_interface (ctx, 0);
  else gmir_cluster_gen_addr = gmir_api.gen (ctx, func_item);
}

___HIDDEN void *gmir_compile_cluster_for_pc (___SCMOBJ pc)
{
  ___SCMOBJ stamp_pc = pc;
  void *cur, *code = 0;
  ___UWORD upc = (___UWORD)pc, mod_lo = 0;
  size_t lo_i = 0, hi_i;
  ___gmir_mod_wrapper *w = 0;
  ___gmir_mod_handle *mh;
  ___WORD lbl_idx, *spans, span_start = 0, span_count = 0, j, end_j;
  ___U32 k_cnt, c_lo = 0, c_hi, c_idx;
  void *volatile cctx = 0;
  volatile int gen_active = 0;

  GMIR_LOCK ();
  cur = ___CAST_VOIDPTR(___LABEL_HOST_LABEL_GET(stamp_pc));
  if (cur == (void *)___mir_preserve_none_bridge)
    {
      stamp_pc = ___FIXED_ENTRY_PC(stamp_pc);
      cur = ___CAST_VOIDPTR(___LABEL_HOST_LABEL_GET(stamp_pc));
    }
  if (cur != (void *)gmir_lazy_compile_trampoline)
    {
      GMIR_UNLOCK ();
      return cur;
    }

  hi_i = gmir_lazy_mods_len;
  while (lo_i < hi_i)
    {
      size_t mid = lo_i + ((hi_i - lo_i) >> 1);
      if (upc < gmir_lazy_mods[mid].lo) hi_i = mid;
      else if (upc >= gmir_lazy_mods[mid].hi) lo_i = mid + 1;
      else { w = gmir_lazy_mods[mid].w; mod_lo = gmir_lazy_mods[mid].lo; break; }
    }
  if (w == 0 || w->mod_handle == 0 || w->cluster_spans == 0)
    { GMIR_UNLOCK (); return 0; }

  mh = (___gmir_mod_handle *)w->mod_handle;
  lbl_idx = (___WORD)((upc - mod_lo) / (___LABEL_SIZE * ___WS));
  spans = w->cluster_spans;
  k_cnt = (___U32)spans[0];
  if (k_cnt != mh->n_clusters || k_cnt == 0)
    { GMIR_UNLOCK (); return 0; }

  c_hi = c_idx = k_cnt;
  while (c_lo < c_hi)
    {
      ___U32 mid = c_lo + ((c_hi - c_lo) >> 1);
      ___WORD st = spans[1 + (size_t)mid * 2], cn = spans[2 + (size_t)mid * 2];
      if (lbl_idx < st) c_hi = mid;
      else if (lbl_idx >= st + cn) c_lo = mid + 1;
      else { c_idx = mid; span_start = st; span_count = cn; break; }
    }
  if (c_idx >= k_cnt)
    { GMIR_UNLOCK (); return 0; }

  code = mh->cluster_code[c_idx];
  if (code == 0)
    {
      void **mod_list;
      ___gmir_mir_module *cmod;
      if (mh->mmap_base == 0 || mh->cluster_slices == 0 ||
          gmir_api.state != 1 || gmir_api.read_with_func == 0)
        { GMIR_UNLOCK (); return 0; }

      gmir_err_msg[0] = '\0';
      if (setjmp (gmir_err_jmp) != 0)
        {
          gmir_active_cluster_mod = 0;
          mh->pin_phase = 0;
          if (gen_active && cctx != 0) gmir_api.gen_finish (cctx);
          if (cctx != 0) gmir_api.finish_ctx (cctx);
          GMIR_UNLOCK ();
          fprintf (stderr, "Direct-MIR lazy cluster compile failed: %s\n",
                   gmir_err_msg[0] != '\0' ? gmir_err_msg : "unknown error");
          abort ();
        }

      cctx = gmir_api.init_ctx ((void *)&mh->alloc, (void *)&gmir_shared_code_alloc);
      if (cctx == 0) { GMIR_UNLOCK (); abort (); }
      gmir_api.set_error_func (cctx, gmir_error_handler);
      gmir_mem_cur = mh->mmap_base + mh->cluster_slices[c_idx].off;
      gmir_mem_end = gmir_mem_cur + mh->cluster_slices[c_idx].len;
      gmir_api.read_with_func (cctx, gmir_mem_reader);
      mod_list = gmir_api.get_module_list (cctx);
      cmod = (mod_list != 0) ? (___gmir_mir_module *)mod_list[0] : 0;
      if (cmod == 0) { gmir_api.finish_ctx (cctx); GMIR_UNLOCK (); abort (); }

      gmir_active_cluster_mod = &w->mod;
      gmir_cluster_gen_addr = 0;
      gmir_jit_module_locked (mh, cctx, cmod, gmir_cluster_set_interface,
                              gmir_cluster_import_resolver, &gen_active, 0);
      gmir_active_cluster_mod = 0;
      code = gmir_cluster_gen_addr;
      if (code == 0) { gmir_api.finish_ctx (cctx); GMIR_UNLOCK (); abort (); }

      mh->cluster_ctxs[c_idx] = cctx;
      mh->cluster_code[c_idx] = code;
      mh->compiled_clusters++;
    }

  end_j = span_start + span_count;
  if (end_j > (___WORD)w->mod.lblcount)
    end_j = (___WORD)w->mod.lblcount;
  for (j = span_start; j < end_j; j++)
    {
      ___SCMOBJ lbl = ___SUBTYPED_FROM_BODY(&w->mod.lbltbl[j].entry_or_descr);
      if (___TESTHEADERTAG(___SUBTYPED_HEADER(lbl), ___sVECTOR) ||
          ___CAST_VOIDPTR(___LABEL_HOST_LABEL_GET(lbl)) != (void *)___mir_preserve_none_bridge)
        {
#if defined(__GNUC__) || defined(__clang__)
          __atomic_store_n (&___LABEL_HOST_LABEL_GET(lbl),
                            ___CAST_VOIDPTR_TO_FAKEVOIDPTR(code), __ATOMIC_RELEASE);
#else
          ___LABEL_HOST_LABEL_SET(lbl, ___CAST_VOIDPTR_TO_FAKEVOIDPTR(code));
#endif
        }
    }

  if (mh->compiled_clusters >= mh->n_clusters)
    {
      gmir_unmap_lazy_locked (mh);
      gmir_lazy_unregister_locked (w);
    }

  GMIR_UNLOCK ();
  return code;
}

___HIDDEN void gmir_lazy_compile_trampoline (___processor_state ___ps)
{
  void *fn = gmir_compile_cluster_for_pc (___ps->pc);
  if (fn == 0)
    abort ();
  ((void (*) (___processor_state))fn) (___ps);
}

#endif /* ___GMIR_USE_BRIDGE && ___SUPPORT_LABEL_VALUES */

___HIDDEN int gmir_try_load_file (const char *cpath,
                                  const char *clinkername,
                                  ___dl_entry *p,
                                  void **linker,
                                  ___SCMOBJ *result)
{
  FILE *volatile f;
  char magic[___GMIR_FILE_MAGIC_LEN];
  int is_bin = 0, is_indexed = 0;
  volatile int locked = 0, gen_active = 0;
  long fsize = 0;
  char *volatile buf = 0;
  unsigned char *volatile map_base = 0;
  size_t map_len = 0;
  ___U32 idx_n_clusters = 0;
  ___gmir_idx_slice shell_slice = { 0, 0 };
  ___gmir_idx_slice *volatile idx_slices = 0;
  void *volatile ctx = 0;
  ___gmir_mod_handle *volatile mh = 0;
  const char *volatile err_msg = 0;
  ___SCMOBJ volatile err_code = ___FIX(___NO_ERR);
  void **mod_list;
  ___gmir_mir_module *mod;
  ___SCMOBJ e;

  f = fopen (cpath, "rb");
  if (f == 0)
    return 0;
  if (fread (magic, 1, ___GMIR_FILE_MAGIC_LEN, f) != ___GMIR_FILE_MAGIC_LEN)
    { fclose (f); return 0; }

  if (memcmp (magic, ___GMIR_IDX_MAGIC, ___GMIR_FILE_MAGIC_LEN) == 0)
    is_indexed = 1;
  else if (memcmp (magic, ___GMIR_BIN_MAGIC, ___GMIR_FILE_MAGIC_LEN) == 0)
    is_bin = 1;
  else if (memcmp (magic, ___GMIR_FILE_MAGIC, ___GMIR_FILE_MAGIC_LEN) != 0)
    { fclose (f); return 0; }

  if (is_indexed)
    {
      ___gmir_idx_header ihdr;
      size_t hdr_bytes;
      ___U32 ci;
      void *m;
      if (fseek (f, 0, SEEK_END) != 0 ||
          (fsize = ftell (f)) < (long)(___GMIR_FILE_MAGIC_LEN + sizeof (___gmir_idx_header)))
        { err_msg = "Direct-MIR indexed module header truncated"; goto fail; }
      map_len = (size_t)fsize;
      m = mmap (0, map_len, PROT_READ, MAP_PRIVATE, fileno (f), 0);
      fclose (f); f = 0;
      if (m == MAP_FAILED)
        { err_msg = "Direct-MIR indexed module mmap failed"; goto fail; }
      map_base = (unsigned char *)m;
      memcpy (&ihdr, map_base + ___GMIR_FILE_MAGIC_LEN, sizeof (ihdr));
      idx_n_clusters = ihdr.n_clusters;
      hdr_bytes = ___GMIR_FILE_MAGIC_LEN + sizeof (ihdr) +
                  ((size_t)idx_n_clusters + 1) * sizeof (___gmir_idx_slice);
      if (idx_n_clusters == 0 || ihdr.reserved != 0 || hdr_bytes > map_len)
        { err_msg = "Direct-MIR indexed module table malformed"; goto fail; }
      memcpy (&shell_slice, map_base + ___GMIR_FILE_MAGIC_LEN + sizeof (ihdr), sizeof (shell_slice));
      if (shell_slice.off > (___U64)map_len || shell_slice.len > (___U64)map_len - shell_slice.off)
        { err_msg = "Direct-MIR indexed shell slice out of bounds"; goto fail; }
      idx_slices = (___gmir_idx_slice *)malloc ((size_t)idx_n_clusters * sizeof (___gmir_idx_slice));
      if (idx_slices == 0) { err_code = ___FIX(___HEAP_OVERFLOW_ERR); goto fail; }
      memcpy (idx_slices,
              map_base + ___GMIR_FILE_MAGIC_LEN + sizeof (ihdr) + sizeof (shell_slice),
              (size_t)idx_n_clusters * sizeof (___gmir_idx_slice));
      for (ci = 0; ci < idx_n_clusters; ci++)
        if (idx_slices[ci].off > (___U64)map_len ||
            idx_slices[ci].len > (___U64)map_len - idx_slices[ci].off)
          { err_msg = "Direct-MIR indexed cluster slice out of bounds"; goto fail; }
    }
  else if (!is_bin)
    {
      size_t body_len, nread;
      if (fseek (f, 0, SEEK_END) != 0 || (fsize = ftell (f)) < ___GMIR_FILE_MAGIC_LEN ||
          fseek (f, ___GMIR_FILE_MAGIC_LEN, SEEK_SET) != 0)
        { err_msg = "Direct-MIR loader failed to size module file"; goto fail; }
      body_len = (size_t)(fsize - ___GMIR_FILE_MAGIC_LEN);
      buf = (char *)___ALLOC_MEM(body_len + 1);
      if (buf == 0) { err_code = ___FIX(___HEAP_OVERFLOW_ERR); goto fail; }
      nread = fread (buf, 1, body_len, f);
      fclose (f); f = 0;
      buf[nread] = '\0';
    }

  GMIR_LOCK ();
  locked = 1;

  if (!gmir_ensure_libmir_locked () ||
      (is_bin && gmir_api.read_bin == 0) ||
      (is_indexed && gmir_api.read_with_func == 0))
    { err_msg = "Direct-MIR module requires libmir (set GAMBIT_LIBMIR or install libmir)"; goto fail; }

  gmir_err_msg[0] = '\0';
  if (setjmp (gmir_err_jmp) != 0)
    {
      err_msg = gmir_err_msg[0] != '\0' ? gmir_err_msg : "Direct-MIR load error";
      goto fail;
    }

  mh = (___gmir_mod_handle *)calloc (1, sizeof (___gmir_mod_handle));
  if (mh == 0) { err_code = ___FIX(___HEAP_OVERFLOW_ERR); goto fail; }
  mh->alloc.malloc_fn = gmir_alloc_malloc;
  mh->alloc.calloc_fn = gmir_alloc_calloc;
  mh->alloc.realloc_fn = gmir_alloc_realloc;
  mh->alloc.free_fn = gmir_alloc_free;
  mh->alloc.user_data = (void *)mh;

  if (is_indexed)
    {
      mh->mmap_base = map_base;       mh->mmap_len = map_len;
      mh->n_clusters = idx_n_clusters; mh->cluster_slices = idx_slices;
      map_base = 0; idx_slices = 0;
      mh->cluster_ctxs = (void **)calloc ((size_t)idx_n_clusters, sizeof (void *));
      mh->cluster_code = (void **)calloc ((size_t)idx_n_clusters, sizeof (void *));
      if (mh->cluster_ctxs == 0 || mh->cluster_code == 0)
        { err_code = ___FIX(___HEAP_OVERFLOW_ERR); goto fail; }
    }

  ctx = gmir_api.init_ctx ((void *)&mh->alloc, (void *)&gmir_shared_code_alloc);
  if (ctx == 0) { err_code = ___FIX(___HEAP_OVERFLOW_ERR); goto fail; }
  mh->ctx = ctx;

  gmir_api.set_error_func (ctx, gmir_error_handler);
  if (is_indexed)
    {
      gmir_mem_cur = mh->mmap_base + shell_slice.off;
      gmir_mem_end = gmir_mem_cur + shell_slice.len;
      gmir_api.read_with_func (ctx, gmir_mem_reader);
    }
  else if (is_bin)
    { gmir_api.read_bin (ctx, f); fclose (f); f = 0; }
  else
    { gmir_api.scan_string (ctx, buf); ___FREE_MEM((void *)buf); buf = 0; }

  mod_list = gmir_api.get_module_list (ctx);
  mod = (mod_list != 0) ? (___gmir_mir_module *)mod_list[0] : 0;
  if (mod == 0)
    { err_msg = "Direct-MIR module file contains no MIR module"; goto fail; }

  gmir_target_name = clinkername;
  gmir_target_addr = 0;
  gmir_jit_module_locked (mh, ctx, mod, gmir_set_interface,
                          gmir_import_resolver, &gen_active, is_indexed);
  gmir_target_name = 0;

  if (gmir_target_addr == 0)
    { err_code = ___FIX(___DYNAMIC_LOADING_LOOKUP_ERR); goto fail; }

  p->descr = 0;
  p->mir_ctx = (void *)mh;
  *linker = gmir_target_addr;
  *result = ___FIX(___NO_ERR);
  GMIR_UNLOCK ();
  return 1;

fail:
  gmir_target_name = 0;
  if (gen_active && ctx != 0) gmir_api.gen_finish (ctx);
  if (mh != 0) { mh->ctx = ctx; gmir_free_handle_locked (mh); }
  else if (ctx != 0) gmir_api.finish_ctx (ctx);
  if (locked) GMIR_UNLOCK ();
  if (f != 0) fclose (f);
  if (buf != 0) ___FREE_MEM((void *)buf);
  if (idx_slices != 0) free (idx_slices);
  if (map_base != 0) munmap ((void *)map_base, map_len);
  if (err_code != ___FIX(___NO_ERR))
    *result = err_code;
  else if ((e = ___NONNULLCHARSTRING_to_SCMOBJ (___PSTATE,
              ___CAST(char*, err_msg != 0 ? err_msg : "Direct-MIR load error"),
              result, ___RETURN_POS)) != ___FIX(___NO_ERR))
    *result = e;
  return 1;
}

___HIDDEN void gmir_finish_ctx (void *handle)
{
  if (handle != 0)
    {
      GMIR_LOCK ();
      gmir_free_handle_locked ((___gmir_mod_handle *)handle);
      GMIR_UNLOCK ();
    }
}

___HIDDEN void gmir_cleanup_all ___PVOID
{
  ___gmir_code_slab *cs;
  GMIR_LOCK ();
  gmir_bridge_cleanup_locked ();
  for (cs = gmir_code_slabs; cs != 0; )
    {
      ___gmir_code_slab *next = cs->next;
      munmap ((void *)cs->base, cs->len);
      free (cs);
      cs = next;
    }
  gmir_code_slabs = 0;
  GMIR_UNLOCK ();
}

#endif /* USE_dlopen && ___WORD_WIDTH == 64 */

/*
 * Repack an emitted "#!GMIR1\n" text dynamic module file in place into compact
 * binary "#!GMIRX\n" (multi-cluster indexed lazy) or "#!GMIRB\n" (single module).
 */
___EXP_FUNC(___BOOL,___mir_pack_o1_file)
   ___P((const char *cpath),
        (cpath)
const char *cpath;)
{
#if defined(USE_dlopen) && ___WORD_WIDTH == 64 && !(defined(___GENERATIONAL_GC) && ___GENERATIONAL_GC)
  static unsigned long gmir_pack_seq = 0;
  FILE *f = 0;
  FILE *volatile out = 0;
  char magic[___GMIR_FILE_MAGIC_LEN];
  long fsize;
  char *volatile buf = 0;
  char *volatile tmp_path = 0;
  ___gmir_idx_slice *volatile slices = 0;
  void *volatile ctx = 0;
  volatile int locked = 0;
  size_t plen, body_len, nread;

  if (cpath == 0 || cpath[0] == '\0')
    return 0;
  f = fopen (cpath, "rb");
  if (f == 0)
    return 0;
  if (fread (magic, 1, ___GMIR_FILE_MAGIC_LEN, f) != ___GMIR_FILE_MAGIC_LEN ||
      memcmp (magic, ___GMIR_FILE_MAGIC, ___GMIR_FILE_MAGIC_LEN) != 0 ||
      fseek (f, 0, SEEK_END) != 0 || (fsize = ftell (f)) < ___GMIR_FILE_MAGIC_LEN ||
      fseek (f, ___GMIR_FILE_MAGIC_LEN, SEEK_SET) != 0)
    { fclose (f); return 0; }

  body_len = (size_t)(fsize - ___GMIR_FILE_MAGIC_LEN);
  buf = (char *)___ALLOC_MEM(body_len + 1);
  if (buf == 0) { fclose (f); return 0; }
  nread = fread (buf, 1, body_len, f);
  fclose (f);
  buf[nread] = '\0';

  plen = strlen (cpath);
  tmp_path = (char *)___ALLOC_MEM(plen + 48);
  if (tmp_path == 0) { ___FREE_MEM((void *)buf); return 0; }

  GMIR_LOCK ();
  locked = 1;
  snprintf ((char *)tmp_path, plen + 48, "%s.bmir.%lu.%lu",
            cpath, (unsigned long)getpid (), ++gmir_pack_seq);

  if (!gmir_ensure_libmir_locked () || gmir_api.write_bin == 0)
    goto fail;

  gmir_err_msg[0] = '\0';
  if (setjmp (gmir_err_jmp) != 0)
    goto fail;

  ctx = gmir_api.init_ctx (0, (void *)&gmir_shared_code_alloc);
  if (ctx == 0)
    goto fail;
  gmir_api.set_error_func (ctx, gmir_error_handler);
  gmir_api.scan_string (ctx, buf);
  ___FREE_MEM((void *)buf); buf = 0;

  out = fopen ((const char *)tmp_path, "wb");
  if (out == 0)
    goto fail;

  {
    void **mod_list = gmir_api.get_module_list (ctx);
    ___gmir_mir_module *head = (mod_list != 0) ? (___gmir_mir_module *)mod_list[0] : 0;
    ___gmir_mir_module *m;
    size_t n_mods = 0;
    for (m = head; m != 0; m = m->next)
      n_mods++;

    if (n_mods > 1 && gmir_api.write_module != 0)
      {
        ___gmir_idx_header ihdr = { (___U32)(n_mods - 1), 0 };
        size_t mi = 0;
        slices = (___gmir_idx_slice *)calloc (n_mods, sizeof (___gmir_idx_slice));
        if (slices == 0 ||
            fwrite (___GMIR_IDX_MAGIC, 1, ___GMIR_FILE_MAGIC_LEN, out) != ___GMIR_FILE_MAGIC_LEN ||
            fwrite (&ihdr, sizeof (ihdr), 1, out) != 1 ||
            fwrite (slices, sizeof (___gmir_idx_slice), n_mods, out) != n_mods)
          goto fail;
        for (m = head; m != 0; m = m->next, mi++)
          {
            long off = ftell (out), end_off;
            gmir_api.write_module (ctx, out, (void *)m);
            end_off = ftell (out);
            if (off < 0 || end_off < off)
              goto fail;
            slices[mi].off = (___U64)off;
            slices[mi].len = (___U64)(end_off - off);
          }
        if (fseek (out, (long)(___GMIR_FILE_MAGIC_LEN + sizeof (ihdr)), SEEK_SET) != 0 ||
            fwrite (slices, sizeof (___gmir_idx_slice), n_mods, out) != n_mods)
          goto fail;
        free (slices); slices = 0;
      }
    else
      {
        if (fwrite (___GMIR_BIN_MAGIC, 1, ___GMIR_FILE_MAGIC_LEN, out) != ___GMIR_FILE_MAGIC_LEN)
          goto fail;
        gmir_api.write_bin (ctx, out);
      }
  }

  gmir_api.finish_ctx (ctx); ctx = 0;
  GMIR_UNLOCK (); locked = 0;

  if (fflush (out) != 0 || fclose (out) != 0)
    { out = 0; goto fail; }
  out = 0;
  if (rename ((const char *)tmp_path, cpath) != 0)
    goto fail;
  ___FREE_MEM((void *)tmp_path);
  return 1;

fail:
  if (ctx != 0) gmir_api.finish_ctx (ctx);
  if (locked) GMIR_UNLOCK ();
  if (out != 0) fclose (out);
  if (tmp_path != 0) { remove ((const char *)tmp_path); ___FREE_MEM((void *)tmp_path); }
  if (slices != 0) free (slices);
  if (buf != 0) ___FREE_MEM((void *)buf);
  return 0;
#else
  (void)cpath;
  return 0;
#endif
}
