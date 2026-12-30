___EXP_FUNC(___SCMOBJ,___current_vm_resize)
   ___P((___PSD
         ___SCMOBJ thunk,
         int target_processor_count),
        (___PSV
         thunk,
         target_processor_count)
___PSDKR
___SCMOBJ thunk;
int target_processor_count;)
{
  ___PSGET
  ___sync_op_struct sop;

  if (target_processor_count > ___MAX_PROCESSORS)
    target_processor_count = ___MAX_PROCESSORS;

  sop.op = OP_VM_RESIZE;
  sop.arg[0] = thunk;
  sop.arg[1] = target_processor_count;

  on_all_processors (___PSP &sop);

  return sop.arg[0];
}


___EXP_FUNC(___BOOL,___garbage_collect)
   ___P((___PSD
         ___SIZE_TS requested_words_still),
        (___PSV
         requested_words_still)
___PSDKR
___SIZE_TS requested_words_still;)
{
  ___PSGET
  ___sync_op_struct sop;

  /* Fast-path NO-GLOBAL-STW per-core local nursery collection (0 other cores stopped). */
  if (requested_words_still == 0 && ___gc_try_local_nursery_collect (___ps))
    return 0;

  sop.op = OP_GARBAGE_COLLECT;
  sop.arg[0] = requested_words_still;

  on_all_processors (___PSP &sop);

  return sop.arg[0] != 0;
}


#ifdef USE_FDSET_RESIZING

___EXP_FUNC(___BOOL, ___fdset_resize)
   ___P((int fd1,
         int fd2),
        (fd1,
         fd2)
int fd1;
int fd2;)
{
#if defined(USE_kqueue) || defined(USE_epoll)
  (void)fd1;
  (void)fd2;
  return 1;
#else
  ___processor_state ___ps = ___PSTATE;
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___sync_op_struct sop;

  int maxfd = (fd2 > fd1) ? fd2 : fd1;

  if (maxfd < ___vms->os.fdset.size)
    return 1;

  sop.op = OP_FDSET_RESIZE;
  sop.arg[0] = maxfd;

  on_all_processors (___PSP &sop);

  return !___vms->os.fdset.overflow;
#endif
}

#endif

___EXP_FUNC(void,___actlog_start)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifdef ___ACTIVITY_LOG

  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___sync_op_struct sop;

  sop.op = OP_ACTLOG_START;

  on_all_processors (___PSP &sop);

  ___vms->actlog.auto_dump = 0;

#endif
}


___EXP_FUNC(void,___actlog_stop)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifdef ___ACTIVITY_LOG

  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___sync_op_struct sop;

  sop.op = OP_ACTLOG_STOP;

  on_all_processors (___PSP &sop);

  ___vms->actlog.auto_dump = 0;

#endif
}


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

#if ___tSTRUCTURE != ___tSUBTYPED
  if (subtype == ___sSTRUCTURE)
    return ___STRUCTURE_FROM_START(align (ptr, start, 0));
#elif ___tVECTOR != ___tSUBTYPED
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
                      v = ___CAST_WORD(___u64_uv);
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
   ___P((___PSD
         ___BOOL collect_undef_glo,
         ___UTF_8STRING str,
         int supply,
         ___glo_struct **glo),
        (___PSV
         collect_undef_glo,
         str,
         supply,
         glo)
___PSDKR
___BOOL collect_undef_glo;
___UTF_8STRING str;
int supply;
___glo_struct **glo;)
{
  ___PSGET
  ___glo_struct *g;
  ___SCMOBJ sym = ___make_symkey_from_UTF_8_string (str, ___sSYMBOL);

  if (___FIXNUMP(sym))
    return sym;

  sym = ___make_global_var (sym);

  if (___FIXNUMP(sym))
    return sym;

  g = ___GLOBALVARSTRUCT(sym);

  if (collect_undef_glo)
    {
      /*
       * If the variable is supplied by the module, mark it specially
       * so that it won't be flagged as an undefined variable.
       */

      if (supply && ___GLOCELL(g->val) == ___UNB1)
        ___GLOCELL(g->val) = ___UNB2;
    }

  *glo = g;

  return ___FIX(___NO_ERR);
}


/*
 * Portable packed pair-table decoder.
 * Decodes the architecture- and endianness-independent ___U32 varint stream
 * emitted by gsc into the module's zero-initialized .bss ___cnstbl before
 * fixrefs() resolves symbolic references.
 */

___HIDDEN ___U8 cns_packed_next_u8
   ___P((const ___U32 *packed,
         ___SIZE_TS *pos),
        (packed,
         pos)
const ___U32 *packed;
___SIZE_TS *pos;)
{
  ___SIZE_TS p = (*pos)++;
  return ___CAST(___U8, (packed[p >> 2] >> ((p & 3) << 3)) & 0xffU);
}

___HIDDEN ___U64 cns_packed_read_uleb
   ___P((const ___U32 *packed,
         ___SIZE_TS *pos,
         ___U64 acc,
         unsigned int shift),
        (packed,
         pos,
         acc,
         shift)
const ___U32 *packed;
___SIZE_TS *pos;
___U64 acc;
unsigned int shift;)
{
  for (;;)
    {
      ___U8 b = cns_packed_next_u8 (packed, pos);
      acc |= ___CAST(___U64, b & 0x7fU) << shift;
      if ((b & 0x80U) == 0)
        return acc;
      shift += 7;
    }
}

___HIDDEN ___S64 cns_packed_zigzag_s64
   ___P((___U64 u),
        (u)
___U64 u;)
{
  if ((u & 1) != 0)
    return -___CAST(___S64, (u >> 1) + 1);
  return ___CAST(___S64, u >> 1);
}

___HIDDEN ___SCMOBJ cns_packed_decode_ref
   ___P((const ___U32 *packed,
         ___SIZE_TS *pos,
         int pair_idx,
         int subcount),
        (packed,
         pos,
         pair_idx,
         subcount)
const ___U32 *packed;
___SIZE_TS *pos;
int pair_idx;
int subcount;)
{
  ___U8 h = cns_packed_next_u8 (packed, pos);
  unsigned int tag = h & 7U;
  ___U64 val = ___CAST(___U64, (h >> 3) & 0x0fU);

  if (tag == 7U)
    {
      switch ((unsigned int)val)
        {
        case 0:  return ___REF_FAL;
        case 1:  return ___REF_TRU;
        case 2:  return ___REF_NUL;
        case 3:  return ___REF_ABSENT;
        case 4:  return ___REF_UNUSED;
        case 5:  return ___REF_DELETED;
        case 6:  return ___REF_VOID;
        case 7:  return ___REF_UNB1;
        case 8:  return ___REF_UNB2;
        case 9:  return ___REF_EOF;
        case 10: return ___REF_OPTIONAL;
        case 11: return ___REF_KEYOBJ;
        case 12: return ___REF_REST;
        case 13: return ___REF_MISSING;
        case 14:
          {
            ___U64 idx = cns_packed_read_uleb (packed, pos, 0, 0);
            ___S64 sval = cns_packed_zigzag_s64 (cns_packed_read_uleb (packed, pos, 0, 0));
#if ___FIX_WIDTH == 30
            (void)sval;
            return ___REF_SUB(___CAST(___WORD, idx));
#else
            if (sval >= ___MIN_FIX && sval <= ___MAX_FIX)
              return ___REF_FIX(___CAST(___WORD, sval));
            return ___REF_SUB(___CAST(___WORD, idx));
#endif
          }
        default: /* 15: shorthand for next cons cell */
          return ___REF_CNS(___CAST(___WORD, pair_idx + 1));
        }
    }

  if ((h & 0x80U) != 0)
    val = cns_packed_read_uleb (packed, pos, val, 4);

  switch (tag)
    {
    case 0:  return ___REF_CNS(___CAST(___WORD, val));
    case 1:  return ___REF_SYM(___CAST(___WORD, val), 0);
    case 2:  return ___REF_KEY(___CAST(___WORD, val), 0);
    case 3:  return ___REF_SUB(___CAST(___WORD, val));
    case 4:  return ___REF_MEM(___CAST(___WORD, subcount) + ___CAST(___WORD, val), ___tMEM1);
    case 5:  return ___REF_FIX(___CAST(___WORD, cns_packed_zigzag_s64 (val)));
    default: return ___REF_CHR(___CAST(___WORD, val));
    }
}

___HIDDEN void decode_packed_cnstbl
   ___P((___SCMOBJ *cnstbl,
         int cnscount,
         const ___U32 *packed,
         int subcount),
        (cnstbl,
         cnscount,
         packed,
         subcount)
___SCMOBJ *cnstbl;
int cnscount;
const ___U32 *packed;
int subcount;)
{
  ___SIZE_TS pos = 0;
  ___SCMOBJ hd = ___MAKE_HD((___PAIR_SIZE << ___LWS), ___sPAIR, ___PERM);
  int i;

  for (i = 0; i < cnscount; i++)
    {
      ___SCMOBJ *cell = cnstbl + i * (___PAIR_BODY + ___PAIR_SIZE);
      cell[0] = hd;
      cell[___PAIR_BODY + ___PAIR_CAR] = cns_packed_decode_ref (packed, &pos, i, subcount);
      cell[___PAIR_BODY + ___PAIR_CDR] = cns_packed_decode_ref (packed, &pos, i, subcount);
    }
}

/*
 * Portable packed subtyped-object table decoder.
 * Decodes packable permanent subtyped literals (vectors, structures, boxes,
 * strings, ratnums, cpxnums, uninterned symbols/keywords) from the .rodata
 * ___U32 stream into the module's .bss pool and populates ___subtbl before
 * align_subtyped() and fixrefs() run.
 */

___HIDDEN void decode_packed_subtbl
   ___P((___FAKEWORD *subtbl,
         int subcount,
         const ___U32 *packed,
         ___WORD *pool),
        (subtbl,
         subcount,
         packed,
         pool)
___FAKEWORD *subtbl;
int subcount;
const ___U32 *packed;
___WORD *pool;)
{
  ___SIZE_TS pos = 0;
  ___WORD *dst = ___ALIGNUP(pool, ___WS);
  ___U64 count = cns_packed_read_uleb (packed, &pos, 0, 0);
  int idx = -1;
  ___U64 n;

  for (n = 0; n < count; n++)
    {
      ___U8 h = cns_packed_next_u8 (packed, &pos);
      unsigned int kind = (h >> 4) & 7U;
      ___SIZE_TS len = ___CAST(___SIZE_TS, h & 0x0fU);
      ___SIZE_TS k;

      if ((h & 0x80U) != 0)
        idx += 1 + ___CAST(int, cns_packed_read_uleb (packed, &pos, 0, 0));
      else
        idx += 1;

      if (len == 15)
        len = 15 + ___CAST(___SIZE_TS, cns_packed_read_uleb (packed, &pos, 0, 0));

      subtbl[idx] = ___CAST_WORDPTR_TO_FAKEWORD(dst);

      switch (kind)
        {
        case 0: /* vector */
          dst[0] = ___MAKE_HD((___CAST(___WORD, len) << ___LWS), ___sVECTOR, ___PERM);
          for (k = 0; k < len; k++)
            dst[___SUBTYPED_BODY + k] = cns_packed_decode_ref (packed, &pos, -1, subcount);
          dst += ___SUBTYPED_BODY + len;
          break;
        case 1: /* structure */
          dst[0] = ___MAKE_HD((___CAST(___WORD, len) << ___LWS), ___sSTRUCTURE, ___PERM);
          for (k = 0; k < len; k++)
            dst[___SUBTYPED_BODY + k] = cns_packed_decode_ref (packed, &pos, -1, subcount);
          dst += ___SUBTYPED_BODY + len;
          break;
        case 2: /* box */
          dst[0] = ___MAKE_HD((1 << ___LWS), ___sBOXVALUES, ___PERM);
          dst[___SUBTYPED_BODY] = cns_packed_decode_ref (packed, &pos, -1, subcount);
          dst += ___SUBTYPED_BODY + 1;
          break;
        case 3: /* string */
          dst[0] = ___MAKE_HD((___CAST(___WORD, len) << ___LCS), ___sSTRING, ___PERM);
          for (k = 0; k < len; k++)
            {
              ___U64 cp = cns_packed_read_uleb (packed, &pos, 0, 0);
              ___STORE_C(dst + ___SUBTYPED_BODY, k, ___CAST(___C, cp));
            }
          dst += ___SUBTYPED_BODY + ___WORDS(len << ___LCS);
          break;
        case 4: /* ratnum */
          dst[0] = ___MAKE_HD((___RATNUM_SIZE << ___LWS), ___sRATNUM, ___PERM);
          dst[___SUBTYPED_BODY] = cns_packed_decode_ref (packed, &pos, -1, subcount);
          dst[___SUBTYPED_BODY + 1] = cns_packed_decode_ref (packed, &pos, -1, subcount);
          dst += ___SUBTYPED_BODY + ___RATNUM_SIZE;
          break;
        case 5: /* cpxnum */
          dst[0] = ___MAKE_HD((___CPXNUM_SIZE << ___LWS), ___sCPXNUM, ___PERM);
          dst[___SUBTYPED_BODY] = cns_packed_decode_ref (packed, &pos, -1, subcount);
          dst[___SUBTYPED_BODY + 1] = cns_packed_decode_ref (packed, &pos, -1, subcount);
          dst += ___SUBTYPED_BODY + ___CPXNUM_SIZE;
          break;
        case 6: /* uninterned symbol */
          dst[0] = ___MAKE_HD((___SYMBOL_SIZE << ___LWS), ___sSYMBOL, ___PERM);
          dst[___SUBTYPED_BODY] = cns_packed_decode_ref (packed, &pos, -1, subcount);
          dst[___SUBTYPED_BODY + 1] = cns_packed_decode_ref (packed, &pos, -1, subcount);
          dst[___SUBTYPED_BODY + 2] = ___FAL;
          dst[___SUBTYPED_BODY + 3] = 0;
          dst += ___SUBTYPED_BODY + ___SYMBOL_SIZE;
          break;
        default: /* 7: uninterned keyword */
          dst[0] = ___MAKE_HD((___KEYWORD_SIZE << ___LWS), ___sKEYWORD, ___PERM);
          dst[___SUBTYPED_BODY] = cns_packed_decode_ref (packed, &pos, -1, subcount);
          dst[___SUBTYPED_BODY + 1] = cns_packed_decode_ref (packed, &pos, -1, subcount);
          dst[___SUBTYPED_BODY + 2] = ___FAL;
          dst += ___SUBTYPED_BODY + ___KEYWORD_SIZE;
          break;
        }
    }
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

  (void)___temp;

  /* TODO: make this phase atomic for when there are multiple VMs? */

  lblcount = module->lblcount;

  if (lblcount > 0)
    ctx->module_count++;

  flags = module->flags;

  if (flags & ___SETUP_FIXUP_DONE)
    return ___FIX(___NO_ERR);

  module->flags = flags | ___SETUP_FIXUP_DONE;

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

  if (module->sizeof_module_struct != sizeof(___module_struct) ||
      module->sizeof_global_state_struct != sizeof(___global_state_struct) ||
      module->sizeof_virtual_machine_state_struct != sizeof(___virtual_machine_state_struct) ||
      module->sizeof_processor_state_struct != sizeof(___processor_state_struct))
    return ___FIX(___MODULE_INCOMPATIBILITY_ERR);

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

  if (module->cns_packed != 0)
    {
      cnstbl = ___ALIGNUP(cnstbl, ___WS);
      module->cnstbl = cnstbl;
      decode_packed_cnstbl (cnstbl, cnscount, module->cns_packed, subcount);
    }
  else
    {
      cnstbl = align (cnstbl, (___PAIR_BODY+___PAIR_SIZE)*cnscount, 0);
      module->cnstbl = cnstbl;
    }

  /* Setup module's global variable table */

  if (glo_names != 0)
    {
      /*
       * Create global variables in reverse order so that global
       * variables bound to c-lambdas are created last.
       */

      i = 0;
      while (glo_names[i] != 0)
        i++;
      while (i-- > 0)
        {
          ___glo_struct *glo = 0;
          ___SCMOBJ e = make_global (___PSP
                                     ctx->collect_undef_glo,
                                     glo_names[i],
                                     i<supcount,
                                     &glo);
          if (e != ___FIX(___NO_ERR))
            return e;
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
            return sym;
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
            return key;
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

  if (module->sub_packed != 0)
    {
      decode_packed_subtbl (module->subtbl,
                            subcount,
                            module->sub_packed,
                            module->sub_pool);
      if (module->sub_unpacked != 0)
        {
          const ___sub_unpacked_entry *u = module->sub_unpacked;
          while (u->idx >= 0)
            {
              module->subtbl[u->idx] = u->ptr;
              u++;
            }
        }
    }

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

#if ___tSTRUCTURE != ___tSUBTYPED
      if (___STRUCTUREP(obj)) p = ___STRUCTURE_TO_START(obj); else
#elif ___tVECTOR != ___tSUBTYPED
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
      ___SCMOBJ *ofd_alloc;

      ofd_alloc = ofdtbl;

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
              /* Share the info word between the procedure name and
                 optional debugging information.  This frees host_label
                 for the fixed-arity entry without enlarging labels. */
              {
                ___SCMOBJ name = ___LABEL_NAME_GET(lbl);
                ___SCMOBJ info = ___LABEL_INFO_GET(lbl);

                if (info != ___FAL)
                  {
                    name = ___make_pair (NULL, name, info);
                    if (___FIXNUMP(name))
                      return name;
                  }

                ___LABEL_INFO_SET(lbl, name);
              }

              if (flags & ___USES_INDIRECT_GOTO)
                {
                  /* The procedure label following INTRO identifies the
                     host.  Retrieve its table once per host, starting
                     with the fixed entry, then the ordinary entry. */
                  ___host host = ___LABEL_HOST_GET(lbl + ___LABEL_SIZE * ___WS);

                  if (host != current_host)
                    {
                      ___ps->pc = ___FIX(0);
                      current_host = host;
                      current_host (___HOST_PROC_PARAMS_PS);
                      hlbl_ptr = ___CAST(void**,___ps->pc);
                    }

                  ___LABEL_HOST_LABEL_SET(lbl,
                                          ___CAST_VOIDPTR_TO_FAKEVOIDPTR(*hlbl_ptr++));
                }
#endif
            }
          else
            {
#ifdef ___SUPPORT_LABEL_VALUES
              if (hlbl_ptr != 0)
                ___LABEL_HOST_LABEL_SET(lbl,
                                        ___CAST_VOIDPTR_TO_FAKEVOIDPTR(*hlbl_ptr++));
#endif

              /*
               * Return labels contain a GC map descriptor which has
               * to be setup if it is out-of-line (which happens when
               * the stack frame is large.
               */

              if (head == ___MAKE_HD(0,___sRETURN,___PERM))
                {
                  ___SCMOBJ descr = ___LABEL_DESCR_GET(lbl);
                  if (___IFD_GCMAP(descr) == 0) /* out-of-line descriptor? */
                    {
                      int fs;
                      ___LABEL_DESCR_SET(lbl, ___CAST(___SCMOBJ,ofd_alloc));
                      fs = ___OFD_FS(*ofd_alloc);
                      if (___IFD_KIND(descr) == ___RETI)
                        fs = ___RETI_CFS_TO_FS(fs);
                      ofd_alloc += 1 + ___CEILING_DIV(fs,___WORD_WIDTH);
                    }
                }
              else
                ___LABEL_ENTRY_SET(lbl, lbl);

#ifdef ___SUPPORT_LOWLEVEL_EXEC

              ___LABEL_LOWLEVEL_TRAMPOLINE_SETUP(___SUBTYPED_TO_BODY(lbl));

#endif
            }
        }

      *lp = ___SUBTYPED_FROM_BODY(&new_lbltbl[0].entry_or_descr);
      ___mir_register_module_labels (module);
    }

  return ___FIX(___NO_ERR);
}


