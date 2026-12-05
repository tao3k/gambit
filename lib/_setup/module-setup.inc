/*---------------------------------------------------------------------------*/

/*
 * Alignment of objects.
 */

___HIDDEN ___SCMOBJ *align
   ___P((___SCMOBJ *from,
         ___SIZE_TS words,
         int need_64bit_alignment),
        (from,
         words,
         need_64bit_alignment)
___SCMOBJ *from;
___SIZE_TS words;
int need_64bit_alignment;)
{
  ___SCMOBJ *to;

#if ___WS == 4
  if (need_64bit_alignment) /* body must be aligned at 8 byte multiple */
    to = ___ALIGNUP((from+___SUBTYPED_BODY), 8) - ___SUBTYPED_BODY;
  else
#endif
    to = ___ALIGNUP(from, ___WS);

  if (from != to)
    {
      /* move object up */
      int i;
      for (i=words-1; i>=0; i--)
        to[i] = from[i];
    }

  return to;
}


___HIDDEN ___SCMOBJ align_subtyped
   ___P((___SCMOBJ *ptr),
        (ptr)
___SCMOBJ *ptr;)
{
  ___SCMOBJ head = ptr[0];
  int subtype = ___HD_SUBTYPE(head);
  int words = ___HD_WORDS(head);
  int start = words+___SUBTYPED_BODY;

#ifndef ___NAN_BOXING
#if ___tFLONUM != ___tSUBTYPED
  if (subtype == ___sFLONUM)
    return ___FLONUM_FROM_START(align (ptr, start, 1));
#endif
#endif

#if ___tVECTOR != ___tSUBTYPED
  if (subtype == ___sVECTOR)
    return ___VECTOR_FROM_START(align (ptr, start, 0));
#endif

  return ___SUBTYPED_FROM_START(align (ptr, start, subtype>=___sS64VECTOR));
}


/*---------------------------------------------------------------------------*/

/*
 * Routines to setup a module for execution.
 */

___HIDDEN ___mod_or_lnk linker_to_mod_or_lnk
   ___P((___mod_or_lnk (*linker) (___global_state)),
        (linker)
___mod_or_lnk (*linker) ();)
{
  ___mod_or_lnk mol = linker (___GSTATE);
  if (mol->module.version != -1 && mol->module.kind == ___LINKFILE_KIND)
    {
      ___linkinfo *p = mol->linkfile.linkertbl;
      while (p->mol != 0)
        {
          p->mol = linker_to_mod_or_lnk
                     (___CAST(___mod_or_lnk (*) ___P((___global_state),()),p->mol));
          p++;
        }
    }
  return mol;
}


typedef struct fem_context
  {
    ___processor_state ps;
    int module_count;
    ___SCMOBJ program_descr;
    ___UTF_8STRING module_script_line;
    ___SCMOBJ flags;
    ___BOOL collect_undef_glo;
  } fem_context;


___HIDDEN ___SCMOBJ for_each_module
   ___P((fem_context *ctx,
         ___mod_or_lnk mol,
         ___SCMOBJ (*proc) (fem_context*, ___module_struct*)),
        (ctx,
         mol,
         proc)
fem_context *ctx;
___mod_or_lnk mol;
___SCMOBJ (*proc) ();)
{
  if (mol->module.kind == ___LINKFILE_KIND)
    {
      ___linkinfo *p = mol->linkfile.linkertbl;

      while (p->mol != 0)
        {
          ___SCMOBJ e;
          ___SCMOBJ save = ctx->flags;

          ctx->flags = p->flags;

          e = for_each_module (ctx, p->mol, proc);

          ctx->flags = save;

          if (e != ___FIX(___NO_ERR))
            return e;

          p++;
        }

      return ___FIX(___NO_ERR);
    }
  else
    {
      return proc (ctx, ___CAST(___module_struct*,mol));
    }
}


___HIDDEN void fixrefs
   ___P((___module_struct *module,
         ___SCMOBJ *p,
         int n),
        (module,
         p,
         n)
___module_struct *module;
___SCMOBJ *p;
int n;)
{
  while (n > 0)
    {
      ___SCMOBJ v = *p;
      int x = v >> ___TB;

      switch (___TYP(v))
        {

        case ___tMEM1:
          if (x < 0)
            *p = ___CAST(___SCMOBJ*,module->keytbl)[-1-x];
          else if (x < module->subcount)
            {
              v = ___CAST(___SCMOBJ*,module->subtbl)[x];
#ifdef ___NAN_BOXING
              if (___SUBTYPEDFLONUMP(v))
                {
                  ___F64 uv = *___CAST(___F64*,___BODY_AS(v,___tSUBTYPED));
                  v = ___F64BOX(uv);
                }
#elif ___FLONUM_SELF_TAGGING_TAGS > 0
              {
                ___SCMOBJ ___temp; /* for ___MEM_ISA */
                if (___MEM_ISA(FLONUM,v))
                  {
                    ___F64 uv = ___MEM_ALLOCATED_FLONUM_GET(v);
                    ___U64 ___u64_uv = ___F64_TO_U64_FOR_SELF_TAGGING(uv);
                    if (___EXPECT_TRUE(___SELF_TAGGED_FLONUM(___u64_uv)))
                      v = ___CAST(___WORD,___u64_uv);
                  }
              }
#endif
              *p = v;
            }
          else
            *p = ___SUBTYPED_FROM_BODY(&module->lbltbl[x-module->subcount].entry_or_descr);
          break;

        case ___tMEM2:
          if (x < 0)
            *p = ___CAST(___SCMOBJ*,module->symtbl)[-1-x];
          else
            *p = ___PAIR_FROM_START(&___CAST(___SCMOBJ*,module->cnstbl)[
                                     x*(___PAIR_BODY+___PAIR_SIZE)]);
          break;
        }

      p++;
      n--;
    }
}


___HIDDEN ___SCMOBJ make_global
   ___P((fem_context *ctx,
         ___UTF_8STRING str,
         int supply,
         ___glo_struct **glo),
        (ctx,
         str,
         supply,
         glo)
fem_context *ctx;
___UTF_8STRING str;
int supply;
___glo_struct **glo;)
{
  ___glo_struct *g;
  ___SCMOBJ sym = ___make_symkey_from_UTF_8_string (str, ___sSYMBOL);

  if (___FIXNUMP(sym))
    return sym;

  sym = ___make_global_var (sym);

  if (___FIXNUMP(sym))
    return sym;

  g = ___GLOBALVARSTRUCT(sym);

  if (ctx->collect_undef_glo)
    {
      /*
       * If the variable is supplied by the module, mark it specially
       * so that it won't be flagged as an undefined variable.
       */

      /* Module binding belongs to the loading VM, not an ambient TLS owner. */
      if (supply &&
          ___WORD_LOAD_ACQUIRE(&___GLOCELL_IN_VM((___VMSTATE_FROM_PSTATE(ctx->ps)),g->val)) == ___UNB1)
        ___store_global(ctx->ps,g,___UNB2);
    }

  *glo = g;

  return ___FIX(___NO_ERR);
}


/* A losing/failed setup never treats an unfinished shared fixup as ready.
 * Claim and completion use the existing registry gate; allocation and host
 * label initialization run outside it. An interrupted winner retains state1
 * until global teardown rather than allowing another owner to repeat writes. */
static ___SCMOBJ module_fixup_result(___module_struct *module, ___SCMOBJ result)
{
  ___MUTEX_LOCK(___GSTATE->mem.global_gate);
  if (result==___FIX(___NO_ERR)) {
    module->flags |= ___SETUP_FIXUP_DONE;
    ___WORD_STORE_RELEASE(&module->fixup_state,___MODULE_FIXUP_READY);
  } else ___WORD_STORE_RELEASE(&module->fixup_state,___MODULE_FIXUP_REFUSED);
  ___MUTEX_UNLOCK(___GSTATE->mem.global_gate);
  return result;
}

___HIDDEN ___SCMOBJ setup_module_fixup
   ___P((fem_context *ctx,
         ___module_struct *module),
        (ctx,
         module)
fem_context *ctx;
___module_struct *module;)
{
  ___processor_state ___ps = ctx->ps;
  int i, j;
  int flags;
  ___FAKEWORD *glotbl;
  int supcount;
  ___UTF_8STRING *glo_names;
  ___SCMOBJ *symtbl;
  int symcount;
  ___UTF_8STRING *sym_names;
  ___SCMOBJ *keytbl;
  int keycount;
  ___UTF_8STRING *key_names;
  ___SCMOBJ *lp;
  ___label_struct *lbltbl;
  ___label_struct *new_lbltbl = 0;
  int lblcount;
  ___SCMOBJ *ofdtbl;
  int ofd_length;
  ___SCMOBJ *cnstbl;
  int cnscount;
  ___SCMOBJ *subtbl;
  int subcount;
  ___WORD ___temp;

  /* Reject before cached completion or any fixup-state mutation. */
  /*
   * Check that the version of the compiler used to compile the module
   * is compatible with the compiler used to compile the runtime
   * system.
   */

  if (module->version < ___VERSION)
    return ___FIX(___MODULE_VERSION_TOO_OLD_ERR);

  if (module->version > ___VERSION)
    return ___FIX(___MODULE_VERSION_TOO_NEW_ERR);

  /*
   * Check that the module was compiled with a C compiler and options that
   * give the same size structures for ___GSTATE, ___VMSTATE and ___PSTATE.
   * This is a simple check that catches most mismatches that would cause
   * problems later.
   */

  if (module->sizeof_module_struct != ___MODULE_STRUCT_SIZE_STAMP(module->flags) ||
      module->sizeof_global_state_struct != sizeof(___global_state_struct) ||
      module->sizeof_virtual_machine_state_struct != sizeof(___virtual_machine_state_struct) ||
      module->sizeof_processor_state_struct != sizeof(___processor_state_struct))
    return ___FIX(___MODULE_INCOMPATIBILITY_ERR);

  if (module->flags & ___USES_INDEXED_HOST_ENTRIES)
    {
#ifndef ___SUPPORT_LABEL_VALUES
      return ___FIX(___MODULE_INCOMPATIBILITY_ERR);
#else
      if (!(module->flags & ___USES_INDIRECT_GOTO))
        return ___FIX(___MODULE_INCOMPATIBILITY_ERR);
#endif
    }

  lblcount = module->lblcount;

  if (lblcount > 0)
    ctx->module_count++;

  ___MUTEX_LOCK(___GSTATE->mem.global_gate);
  if (module->fixup_state!=___MODULE_FIXUP_PRIVATE) {
    ___SCMOBJ result=module->fixup_state==___MODULE_FIXUP_READY ? ___FIX(___NO_ERR) : ___FIX(___UNKNOWN_ERR);
    ___MUTEX_UNLOCK(___GSTATE->mem.global_gate); return result;
  }
  module->fixup_state=___MODULE_FIXUP_CLAIMED;
  flags=module->flags;
  ___MUTEX_UNLOCK(___GSTATE->mem.global_gate);

  glotbl     = module->glotbl;
  supcount   = module->supcount;
  glo_names  = module->glo_names;
  symtbl     = ___CAST(___SCMOBJ*,module->symtbl);
  symcount   = module->symcount;
  sym_names  = module->sym_names;
  keytbl     = ___CAST(___SCMOBJ*,module->keytbl);
  keycount   = module->keycount;
  key_names  = module->key_names;
  lp         = module->lp;
  lbltbl     = module->lbltbl;
  ofdtbl     = module->ofdtbl;
  ofd_length = module->ofd_length;
  cnstbl     = module->cnstbl;
  cnscount   = module->cnscount;
  subtbl     = ___CAST(___SCMOBJ*,module->subtbl);
  subcount   = module->subcount;

  /* Align label table */

  if (lblcount > 0)
    {
#ifdef ___SUPPORT_LOWLEVEL_EXEC

      new_lbltbl = ___alloc_mem_code (lblcount*___LABEL_SIZE*___WS);
      memmove (new_lbltbl, lbltbl, lblcount*___LABEL_SIZE*___WS);

#else

      new_lbltbl = ___CAST(___label_struct*,
                           align (___CAST(___SCMOBJ*,lbltbl),
                                  lblcount*___LABEL_SIZE,
                                  0));

#endif

      module->lbltbl = new_lbltbl;
    }

  /* Align pair table */

  cnstbl = align (cnstbl, (___PAIR_BODY+___PAIR_SIZE)*cnscount, 0);
  module->cnstbl = cnstbl;

  /* Setup module's global variable table */

  if (glo_names != 0)
    {
      /*
       * Create global variables in reverse order so that global
       * variables bound to c-lambdas are created last.
       */

      i = 0;
      while (i<module->glocount && glo_names[i] != 0)
        i++;
      if (i!=module->glocount || glo_names[i]!=0)
        return module_fixup_result(module,___FIX(___IMPL_LIMIT_ERR));
      while (i-- > 0)
        {
          ___glo_struct *glo = 0;
          ___SCMOBJ e = make_global (ctx,
                                     glo_names[i],
                                     i<supcount,
                                     &glo);
          if (e != ___FIX(___NO_ERR))
            return module_fixup_result(module,e);
          glotbl[i] = ___CAST(___FAKEWORD,glo);
        }
    }

  /* Setup module's symbol table */

  if (sym_names != 0)
    {
      i = 0;
      while (sym_names[i] != 0)
        {
          ___SCMOBJ sym = ___make_symkey_from_UTF_8_string (sym_names[i], ___sSYMBOL);
          if (___FIXNUMP(sym))
            return module_fixup_result(module,sym);
          symtbl[i] = sym;
          i++;
        }
    }
  else
    {
      for (i=symcount-1; i>=0; i--)
        symtbl[i] = ___SUBTYPED_FROM_START(___ALIGNUP(symtbl[i], ___WS));
    }

  /* Setup module's keyword table */

  if (key_names != 0)
    {
      i = 0;
      while (key_names[i] != 0)
        {
          ___SCMOBJ key = ___make_symkey_from_UTF_8_string (key_names[i], ___sKEYWORD);
          if (___FIXNUMP(key))
            return module_fixup_result(module,key);
          keytbl[i] = key;
          i++;
        }
    }
  else
    {
      for (i=keycount-1; i>=0; i--)
        keytbl[i] = ___SUBTYPED_FROM_START(___ALIGNUP(keytbl[i], ___WS));
    }

  /* Setup module's subtyped object table */

  for (i=subcount-1; i>=0; i--)
    subtbl[i] = align_subtyped (___CAST(___SCMOBJ*,subtbl[i]));

  /* Fix reference in module's descriptor */

  fixrefs (module, &module->moddescr, 1);

  /* Fix references in module's pair table */

  for (i=cnscount-1; i>=0; i--)
    fixrefs (module,
             cnstbl + i*(___PAIR_BODY+___PAIR_SIZE) + ___PAIR_BODY,
             ___PAIR_SIZE);

  /* Fix references in module's subtyped object table */

  for (j=subcount-1; j>=0; j--)
    {
      ___SCMOBJ obj = subtbl[j];
      ___SCMOBJ *p;
      ___SCMOBJ head;

#if ___tFLONUM != ___tSUBTYPED
      ___FLONUMP_DECL
      if (___FLONUMP(obj)) continue;
#endif

#if ___tVECTOR != ___tSUBTYPED
      if (___VECTORP(obj)) p = ___VECTOR_TO_START(obj); else
#endif

      p = ___SUBTYPED_TO_START(obj);
      head = p[0];
      if (___HD_SUBTYPE(head) <= ___sKEYWORD)
        fixrefs (module, p+___SUBTYPED_BODY, ___HD_WORDS(head));
    }

  /* Align module's out-of-line frame descriptor table */

  ofdtbl = ___CAST(___SCMOBJ*,align (ofdtbl, ofd_length, 0));

  /* Align module's label table */

  if (lblcount > 0)
    {
#ifdef ___SUPPORT_LABEL_VALUES
      void **hlbl_ptr = 0;
#endif
      ___host current_host = 0;
      ___SCMOBJ *ofd_alloc = ofdtbl;
      ___SCMOBJ *ofd_end = (ofdtbl != 0 && ofd_length > ___PADDING_SIZE)
                             ? (ofdtbl + (ofd_length - ___PADDING_SIZE))
                             : ofdtbl;

      for (i=0; i<lblcount; i++)
        {
          ___SCMOBJ lbl = ___SUBTYPED_FROM_BODY(&new_lbltbl[i].entry_or_descr);
          ___SCMOBJ head = ___SUBTYPED_HEADER(lbl);

          if (___TESTHEADERTAG(head,___sVECTOR))
            {
              /*
               * Setup name returned by
               * (##subprocedure-parent-name proc)
               */

              fixrefs (module, ___SUBTYPED_TO(lbl, ___LABEL_NAME), 1);

              /*
               * Setup debugging information returned by
               * (##subprocedure-parent-info proc)
               */

              fixrefs (module, ___SUBTYPED_TO(lbl, ___LABEL_INFO), 1);

#ifdef ___SUPPORT_LABEL_VALUES
              if (hlbl_ptr != 0 && !(flags & ___USES_INDEXED_HOST_ENTRIES))
                hlbl_ptr++; /* skip INTRO label */
#endif
            }
          else
            {
#ifdef ___SUPPORT_LABEL_VALUES
              if (flags & ___USES_INDIRECT_GOTO)
                {
                  /*
                   * The module uses the indirect goto statement, so
                   * we must call the current C host function to get
                   * the table of goto labels used to initialize the
                   * label structures.  This should be done once per C
                   * host function.
                   */

                  if (___LABEL_HOST_GET(lbl) != current_host)
                    {
                      ___WORD saved_pc = ___ps->context->pc;
                      current_host = ___LABEL_HOST_GET(lbl);
                      if ((flags & ___USES_INDEXED_HOST_ENTRIES) && current_host == 0)
                        return module_fixup_result(module,___FIX(___MODULE_INCOMPATIBILITY_ERR));
                      ___ps->context->pc = ___FIX(0); /* request goto labels */
                      current_host (___ps);
                      hlbl_ptr = ___CAST(void**,___ps->context->pc);
                      if (flags & ___USES_INDEXED_HOST_ENTRIES)
                        ___ps->context->pc = saved_pc;
                      else
                        hlbl_ptr++; /* skip INTRO label */
                    }

                  if (flags & ___USES_INDEXED_HOST_ENTRIES)
                    {
                      ___UWORD index = ___CAST(___UWORD,___LABEL_HOST_LABEL_GET(lbl));
                      if (hlbl_ptr == 0 || index == 0 ||
                          index > ___CAST(___UWORD,hlbl_ptr[0]) ||
                          hlbl_ptr[index] == 0)
                        return module_fixup_result(module,___FIX(___MODULE_INCOMPATIBILITY_ERR));
                      ___LABEL_HOST_LABEL_SET(lbl,
                                              ___CAST_VOIDSTAR_TO_FAKEVOIDSTAR(hlbl_ptr[index]));
                    }
                  else
                    ___LABEL_HOST_LABEL_SET(lbl,
                                            ___CAST_VOIDSTAR_TO_FAKEVOIDSTAR(*hlbl_ptr++));
                }
#endif

              /*
               * Return labels contain a GC map descriptor which has
               * to be bound if it is an unresolved out-of-line placeholder
               * (___IFD(kind,0,0,0)), distinct from valid zero-map IFDs.
               */

              if (head == ___MAKE_HD(0,___sRETURN,___PERM))
                {
                  ___SCMOBJ descr = ___LABEL_DESCR_GET(lbl);
                  if (___frame_is_unresolved_ofd(descr)) /* UnresolvedOutline -> BoundOutline */
                    {
                      int kind = ___IFD_KIND(descr);
                      int stored_fs, fs, link;
                      ___SIZE_TS ofd_words;
                      if (ofd_alloc == 0 || ofd_alloc >= ofd_end)
                        return module_fixup_result(module,___FIX(___MODULE_INCOMPATIBILITY_ERR));
                      if (___OFD_KIND(*ofd_alloc) != kind)
                        return module_fixup_result(module,___FIX(___MODULE_INCOMPATIBILITY_ERR));
                      stored_fs = ___OFD_FS(*ofd_alloc);
                      link = ___OFD_LINK(*ofd_alloc);
                      fs = (kind == ___RETI) ? ___RETI_CFS_TO_FS(stored_fs) : stored_fs;
                      ofd_words = 1 + ___CEILING_DIV(fs,___WORD_WIDTH);
                      if (fs <= 0 || link < 0 || link >= fs ||
                          ___CAST(___SIZE_TS, ofd_end - ofd_alloc) < ofd_words)
                        return module_fixup_result(module,___FIX(___MODULE_INCOMPATIBILITY_ERR));
                      ___LABEL_DESCR_SET(lbl, ___CAST(___SCMOBJ,ofd_alloc));
                      ofd_alloc += ofd_words;
                    }
                  else
                    {
                      ___frame_descriptor fd_check;
                      int is_internal = (___IFD_KIND(descr) == ___RETI);
                      if (!___decode_frame_descriptor_checked(descr, is_internal, &fd_check))
                        return module_fixup_result(module,___FIX(___MODULE_INCOMPATIBILITY_ERR));
                    }
                }
              else
                ___LABEL_ENTRY_SET(lbl, lbl);

#ifdef ___SUPPORT_LOWLEVEL_EXEC

              ___LABEL_LOWLEVEL_TRAMPOLINE_SETUP(___SUBTYPED_TO_BODY(lbl));

#endif
            }
        }

      if (ofd_alloc != ofd_end)
        return module_fixup_result(module,___FIX(___MODULE_INCOMPATIBILITY_ERR));

      *lp = ___SUBTYPED_FROM_BODY(&new_lbltbl[0].entry_or_descr);
    }

  return module_fixup_result(module,___FIX(___NO_ERR));
}


___HIDDEN ___SCMOBJ setup_module_collect_undef_globals
   ___P((fem_context *ctx,
         ___module_struct *module),
        (ctx,
         module)
fem_context *ctx;
___module_struct *module;)
{
  ___processor_state ___ps = ctx->ps;
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___UTF_8STRING *glo_names = module->glo_names;

  if (glo_names != 0)
    {
      ___UTF_8STRING name = module->name;
      ___FAKEWORD *glotbl = module->glotbl;
      int glocount = module->glocount;
      int supcount = module->supcount;
      int i;

      for (i=supcount; i<glocount; i++)
        {
          /*
           * If the global variable is undefined, add it to the list
           * of undefined variables in the module descriptor.
           */

          ___glo_struct *glo = ___CAST(___glo_struct*,glotbl[i]);

          if (___WORD_LOAD_ACQUIRE(&___GLOCELL_IN_VM(___vms,glo->val)) == ___UNB1)
            {
              ___SCMOBJ err;
              ___SCMOBJ glo_name;
              ___SCMOBJ module_name;
              ___SCMOBJ pair1;
              ___SCMOBJ pair2;

              if ((err = ___NONNULLUTF_8STRING_to_SCMOBJ
                           (NULL, /* allocate as permanent object */
                            glo_names[i],
                            &glo_name,
                            -1))
                  != ___FIX(___NO_ERR))
                return err;

              if ((err = ___NONNULLUTF_8STRING_to_SCMOBJ
                           (NULL, /* allocate as permanent object */
                            name,
                            &module_name,
                            -1))
                  != ___FIX(___NO_ERR))
                return err;

              pair1 = ___make_pair (NULL, /* allocate as permanent object */
                                    glo_name,
                                    module_name);

              if (___FIXNUMP(pair1))
                return pair1;

              pair2 = ___make_pair (NULL, /* allocate as permanent object */
                                    pair1,
                                    ___VECTORELEM(ctx->program_descr, 1));

              if (___FIXNUMP(pair2))
                return pair2;

              ___VECTORELEM(ctx->program_descr, 1) = pair2;
            }
        }
    }

  return ___FIX(___NO_ERR);
}


___HIDDEN ___SCMOBJ setup_module_collect_moddescrs
   ___P((fem_context *ctx,
         ___module_struct *module),
        (ctx,
         module)
fem_context *ctx;
___module_struct *module;)
{
  /* A program descriptor is executable authority. A failed or competing
   * fixup cannot reach setup_mod or publish a Scheme-visible descriptor. */
  if (___WORD_LOAD_ACQUIRE(&module->fixup_state)!=___MODULE_FIXUP_READY)
    return ___FIX(___UNKNOWN_ERR);

  if (module->lblcount > 0)
    {
      ___SCMOBJ err;
      ___SCMOBJ descr = module->moddescr;
      ___SCMOBJ module_scmobj;

      if (ctx->flags != ___FAL) /* override compiler flags */
        ___VECTORELEM(descr, ___MODULE_DESCR_FLAGS) = ctx->flags;

      if ((err = ___NONNULLPOINTER_to_SCMOBJ
                   (NULL, /* allocate as permanent object */
                    ___CAST(void*,module),
                    ___FAL,
                    NULL,
                    &module_scmobj,
                    ___RETURN_POS))
          != ___FIX(___NO_ERR))
        return err;

      ___VECTORELEM(descr, ___MODULE_DESCR_MODULE_STRUCT) = module_scmobj;
      ___VECTORELEM(___VECTORELEM(ctx->program_descr, 0), ctx->module_count) = descr;

      ctx->module_count++;
    }

  return module->setup_mod (ctx->ps);
}


___HIDDEN ___SCMOBJ get_script_line_proc
   ___P((fem_context *ctx,
         ___module_struct *module),
        (ctx,
         module)
fem_context *ctx;
___module_struct *module;)
{
  if (module->script_line != 0)
    ctx->module_script_line = module->script_line;
  return ___FIX(___NO_ERR);
}


___HIDDEN ___UTF_8STRING get_script_line
   ___P((___mod_or_lnk mol),
        (mol)
___mod_or_lnk mol;)
{
  fem_context fem_ctx;
  fem_context *ctx = &fem_ctx;

  ctx->module_script_line = 0;

  if (for_each_module (ctx, mol, get_script_line_proc) == ___FIX(___NO_ERR))
    return ctx->module_script_line;

  return 0;
}


___HIDDEN ___SCMOBJ setup_modules
   ___P((___processor_state ___ps,
         ___mod_or_lnk mol,
         ___BOOL collect_undef_glo),
        (___ps,
         mol,
         collect_undef_glo)
___processor_state ___ps;
___mod_or_lnk mol;
___BOOL collect_undef_glo;)
{
  ___SCMOBJ result;
  ___SCMOBJ script_line;
  fem_context fem_ctx;
  fem_context *ctx = &fem_ctx;

  /* Create program descriptor */

  if (___FIXNUMP(result = ___make_vector (NULL, 3, ___NUL)))
    return result;

  ctx->ps = ___ps;
  ctx->module_count = 0;
  ctx->program_descr = result;
  ctx->collect_undef_glo = collect_undef_glo;

  /* Fixup objects and tables in all the modules and count modules */

  if ((result = for_each_module (ctx,
                                 mol,
                                 setup_module_fixup))
      != ___FIX(___NO_ERR))
    return result;

  if (collect_undef_glo)
    {
      /* Collect undefined globals */

      if ((result = for_each_module (ctx,
                                     mol,
                                     setup_module_collect_undef_globals))
          != ___FIX(___NO_ERR))
        return result;
    }

  /* Create vector of module descriptors */

  if (___FIXNUMP(result = ___make_vector (NULL, ctx->module_count, ___FAL)))
    return result;

  ___VECTORELEM(ctx->program_descr, 0) = result;

  ctx->module_count = 0;
  ctx->flags = ___FAL; /* default to compiler flags */

  if ((result = for_each_module (ctx,
                                 mol,
                                 setup_module_collect_moddescrs))
      != ___FIX(___NO_ERR))
    return result;

  if ((result = ___UTF_8STRING_to_SCMOBJ
                  (NULL, /* allocate as permanent object */
                   get_script_line (mol),
                   &script_line,
                   -1))
      != ___FIX(___NO_ERR))
    return result;

  ___VECTORELEM(ctx->program_descr, 2) = script_line;

  return ctx->program_descr;
}


___SCMOBJ ___os_load_object_file
   ___P((___SCMOBJ path,
         ___SCMOBJ linkername),
        (path,
         linkername)
___SCMOBJ path;
___SCMOBJ linkername;)
{
  ___SCMOBJ result;
  void *linker;
  ___mod_or_lnk mol;

  if ((result = ___dynamic_load (path, linkername, &linker)) == ___FIX(___NO_ERR))
    {
      mol = linker_to_mod_or_lnk
              (___CAST(___mod_or_lnk (*) ___P((___global_state),()),
                       linker));

      if (mol->linkfile.version == -1) /* was it already setup? */
        result = ___FIX(___MODULE_ALREADY_LOADED_ERR);
      else
        {
          result = setup_modules (___PSTATE, mol, 1);
          mol->linkfile.version = -1; /* mark link file as 'setup' */
        }
    }

  return result;
}


