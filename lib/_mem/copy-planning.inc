/* Closed-source, read-only preflight. This is not a second Scheme object
 * scanner: scan()/mark_frame() provide the same typed edge visitor used by
 * relocation. Only the sink (census_array) and structural frame walk differ.
 * Destination scan bits and STILL_MARK are collector-private scratch; no
 * root, forwarding header, payload, table layout or will flag is written. */

___HIDDEN int census_checked_add(___SIZE_TS *sum, ___SIZE_TS value)
{
  if(value<0 || *sum>___CAST(___SIZE_TS,___MAX_FIX)-value) return 0;
  *sum+=value;return 1;
}

static inline int census_claim(___collector_worker *work, ___WORD *source,
                          ___SIZE_TS span, ___SIZE_TS request, int frame)
{
  ___processor_state ___ps=work->carrier;
  ___gc_census *c=work->census;
  ___SIZE_TS at,j,half=___MSECTION_SIZE>>1;
  ___msection *section;
  ___WORD *bits;
  if(__builtin_expect(c->failed, 0)) return 0;
  if(__builtin_expect(span<1 || request<1, 0)) goto invalid;
  /* Consecutive objects in one half share the section found last time;
   * cross-section pointers hit the worker-private 64-entry direct cache. */
  if(__builtin_expect(
       work->census_section_ && work->census_epoch_==___COLLECTION(work->vm).epoch &&
       source>=work->census_base_+work->census_offset_ &&
       source<work->census_base_+work->census_offset_+half, 1)) {
    section=work->census_section_;
  } else {
    section=___gc_find_msection_cached(work, the_msections, source);
    if(__builtin_expect(!section, 0)) goto invalid;
    if(___COLLECTION(work->vm).is_minor &&
       section->region_age==___GC_REGION_MATURE && !section->gc_evacuating)
      return 0;
    work->census_section_=section;
    work->census_base_=section->base;
    work->census_offset_=section->gc_src_offset;
    work->census_epoch_=___COLLECTION(work->vm).epoch;
  }
  { ___UWORD address=___CAST(___UWORD,source);
    ___UWORD base=___CAST(___UWORD,section->base+section->gc_src_offset);
    if(__builtin_expect(address<base || address-base>=half*___WS || (address-base)%___WS, 0)) goto invalid;
    at=(address-base)/___WS;
  }
  if(__builtin_expect(span>half-at || request>half-3, 0)) goto invalid;
  bits=section->base+___MSECTION_SIZE;
  {
    const ___SIZE_TS spw=___WORD_WIDTH/2;
    const ___UWORD ones=(~___CAST(___UWORD,0))/3;
    const ___UWORD head_val=___CAST(___UWORD,frame?2:3);
    ___SIZE_TS w=at/spw;
    unsigned int off=(unsigned int)(at&(spw-1));
    unsigned int shift=2*off;
    ___UWORD cur=___CAST(___UWORD,bits[w]);
    int old=(int)((cur>>shift)&3);
    ___SIZE_TS first_take=spw-off;
    ___UWORD first_mask;
    ___UWORD first_pat;
    if(old==(int)head_val) return 0;
    if(__builtin_expect(old!=0, 0)) goto invalid;
    if(first_take>span) first_take=span;
    first_mask=(first_take==spw)
      ? ~___CAST(___UWORD,0)
      : (((___CAST(___UWORD,1)<<(2*first_take))-1)<<shift);
    first_pat=((ones&first_mask)&~(___CAST(___UWORD,3)<<shift))|(head_val<<shift);
    /* Full source intervals, not only pointer keys, must be disjoint. This
     * detects a frame/header inside another object's extent before copying. */
    if(__builtin_expect(first_take==span, 1)) {
      if(__builtin_expect((cur&first_mask)!=0, 0)) goto invalid;
      bits[w]=___CAST(___WORD,cur|first_pat);
    } else {
      ___SIZE_TS rem=span-first_take;
      ___SIZE_TS full_words=rem/spw;
      ___SIZE_TS tail_take=rem&(spw-1);
      ___UWORD tail_mask=tail_take
        ? ((___CAST(___UWORD,1)<<(2*tail_take))-1)
        : 0;
      if(__builtin_expect((cur&first_mask)!=0, 0)) goto invalid;
      for(j=0;j<full_words;j++)
        if(bits[w+1+j]!=0) goto invalid;
      if(tail_take && (___CAST(___UWORD,bits[w+1+full_words])&tail_mask))
        goto invalid;
      bits[w]=___CAST(___WORD,cur|first_pat);
      for(j=0;j<full_words;j++)
        bits[w+1+j]=___CAST(___WORD,ones);
      if(tail_take)
        bits[w+1+full_words]|=___CAST(___WORD,ones&tail_mask);
    }
  }
  if(__builtin_expect(!census_checked_add(&c->source_words,span) ||
     !census_checked_add(&c->destination_words,request), 0)) goto invalid;
  if(request>c->largest_request)c->largest_request=request;
  if(__builtin_expect(request>(___MSECTION_SIZE>>1)-___MSECTION_FUDGE-3, 0)) ++c->large_count;
  else {
    if(__builtin_expect(!census_checked_add(&c->small_words,request), 0)) goto invalid;
    if(request>c->small_max)c->small_max=request;
  }
  if(frame)++c->frames;else ++c->objects;
  return 1;
invalid:
  c->failed=1;return 0;
}

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) void census_enqueue_grow(___collector_worker *work, ___SCMOBJ value)
#else
___HIDDEN void census_enqueue_grow(___collector_worker *work, ___SCMOBJ value)
#endif
{
  ___gc_census *c=work->census;
  ___SIZE_T capacity=c->capacity?2*c->capacity:___WORD_WIDTH;
  if(capacity<c->capacity || capacity>~___CAST(___SIZE_T,0)/sizeof(*c->queue)) {
    c->failed=1;return;
  }
  /* Both superseded and replacement buffers have a VM-owned publication
   * slot. Interruption of malloc/copy/free is never an idempotent retry. */
  {
    ___SIZE_T old_cap = c->capacity;
    c->state=___GC_PLAN_ALLOCATING;
    c->replacement=census_queue_alloc(capacity);
    if(c->replacement==0) {c->state=___GC_PLAN_READING;c->failed=1;return;}
    if(c->count)memcpy(c->replacement,c->queue,c->count*sizeof(*c->queue));
    c->retired=c->queue;c->queue=c->replacement;c->replacement=0;
    if(c->retired)census_queue_free(c->retired, old_cap);
    c->retired=0;c->capacity=capacity;c->state=___GC_PLAN_READING;
  }
  if(capacity*sizeof(*c->queue)>c->peak_bytes)c->peak_bytes=capacity*sizeof(*c->queue);
  c->queue[c->count++]=value;
}

static inline void census_enqueue(___collector_worker *work, ___SCMOBJ value)
{
  ___gc_census *c=work->census;
  if(__builtin_expect(c->failed, 0))return;
  if(__builtin_expect(c->count<c->capacity, 1)) {
    c->queue[c->count++]=value;
    return;
  }
  census_enqueue_grow(work, value);
}

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) int census_claim_section_miss_cold
#else
static int census_claim_section_miss_cold
#endif
   (___collector_worker *work, ___WORD *source, ___SIZE_TS epoch)
{
  ___processor_state ___ps = work->carrier;
  ___msection *section = ___gc_find_msection_cached(work, the_msections, source);
  if (__builtin_expect(!section, 0))
    return -1;
  if (___COLLECTION(work->vm).is_minor &&
      section->region_age == ___GC_REGION_MATURE && !section->gc_evacuating)
    return 0;
  work->census_section_ = section;
  work->census_base_ = section->base;
  work->census_offset_ = section->gc_src_offset;
  work->census_epoch_ = epoch;
  return 1;
}

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) int census_claim_multiword_cold
#else
static int census_claim_multiword_cold
#endif
   (___WORD *bits, ___SIZE_TS w, unsigned int off, ___SIZE_TS span, ___UWORD head_val)
{
  const ___SIZE_TS spw = ___WORD_WIDTH / 2;
  const ___UWORD ones = (~___CAST(___UWORD, 0)) / 3;
  unsigned int shift = 2 * off;
  ___SIZE_TS first_take = spw - off;
  ___UWORD cur = ___CAST(___UWORD, bits[w]);
  ___UWORD first_mask = (first_take == spw)
    ? ~___CAST(___UWORD, 0)
    : (((___CAST(___UWORD, 1) << (2 * first_take)) - 1) << shift);
  ___UWORD first_pat = ((ones & first_mask) & ~(___CAST(___UWORD, 3) << shift)) | (head_val << shift);
  ___SIZE_TS rem = span - first_take;
  ___SIZE_TS full_words = rem / spw;
  ___SIZE_TS tail_take = rem & (spw - 1);
  ___UWORD tail_mask = tail_take
    ? ((___CAST(___UWORD, 1) << (2 * tail_take)) - 1)
    : 0;
  ___SIZE_TS j;
  if (__builtin_expect((cur & first_mask) != 0, 0))
    return 0;
  for (j = 0; j < full_words; j++)
    if (bits[w + 1 + j] != 0)
      return 0;
  if (tail_take && (___CAST(___UWORD, bits[w + 1 + full_words]) & tail_mask))
    return 0;
  bits[w] = ___CAST(___WORD, cur | first_pat);
  for (j = 0; j < full_words; j++)
    bits[w + 1 + j] = ___CAST(___WORD, ones);
  if (tail_take)
    bits[w + 1 + full_words] |= ___CAST(___WORD, ones & tail_mask);
  return 1;
}

#if defined(__GNUC__) || defined(__clang__)
static __attribute__((noinline, cold)) int census_record_still_cold
#else
static int census_record_still_cold
#endif
   (___collector_worker *work,
    ___gc_census *c,
    ___WORD *body,
    ___WORD head,
    ___SCMOBJ value,
    int is_minor)
{
#ifndef ___USE_HANDLES
  int is_young = ((body[___STILL_DIRTY - ___STILL_BODY] & ___STILL_FLAG_YOUNG) != 0) ? 1 : 0;
#else
  int is_young = 0;
#endif
  ___WORD *mark = body + ___STILL_MARK - ___STILL_BODY;
  unsigned int act = ___conc_census_still_action(
    is_minor,
    is_young,
    (*mark != 0) ? 1 : 0,
    still_subtype_has_pointers(___HD_SUBTYPE(head)) ? 1 : 0);
  if (act == 0u)
    return 0;
  *mark = 1;
  ++c->still;
  if (___conc_census_queue_sync_needed(act))
    {
      ___SIZE_T qc = c->count;
      if (__builtin_expect(
            ___conc_census_queue_has_room(
              ___CAST(uint64_t, qc), ___CAST(uint64_t, c->capacity)), 1))
        {
          c->queue[qc] = value;
          c->count = qc + 1;
        }
      else
        {
          census_enqueue_grow(work, value);
          if (c->failed)
            return -1;
        }
      return 1;
    }
  return 0;
}

#if defined(__GNUC__) || defined(__clang__)
static __attribute__((noinline, cold)) ___SIZE_TS census_update_peaks_cold
#else
static ___SIZE_TS census_update_peaks_cold
#endif
   (___gc_census *c,
    ___SIZE_TS request,
    ___SIZE_TS small_limit)
{
  if (___conc_census_max_update_needed(
        ___CAST(uint64_t, request), ___CAST(uint64_t, c->largest_request)))
    c->largest_request = request;
  if (request > small_limit)
    ++c->large_count;
  else if (___conc_census_max_update_needed(
             ___CAST(uint64_t, request), ___CAST(uint64_t, c->small_max)))
    c->small_max = request;
  return ___CAST(___SIZE_TS,
           ___conc_census_fast_peak_init(
             ___CAST(uint64_t, c->small_max),
             ___CAST(uint64_t, c->largest_request),
             ___CAST(uint64_t, small_limit)));
}

#if ___WS == 8
#if defined(__GNUC__) || defined(__clang__)
static __attribute__((noinline, cold)) int census_account_slow_cold
#else
static int census_account_slow_cold
#endif
   (___gc_census *c,
    int64_t delta,
    ___SIZE_TS span,
    ___SIZE_TS request,
    ___SIZE_TS small_limit,
    int64_t max_fix,
    ___SIZE_TS *fast_peak_out,
    int64_t *rem_out)
{
  int64_t src_w = ___CAST(int64_t, c->source_words) + delta;
  int64_t dst_w = ___CAST(int64_t, c->destination_words) + delta;
  int64_t small_w = ___CAST(int64_t, c->small_words) + delta;
  if (__builtin_expect(
        !___conc_census_slow_add_safe(
          src_w, dst_w, small_w,
          ___CAST(int64_t, span),
          ___CAST(int64_t, request),
          ___CAST(int64_t, small_limit),
          max_fix), 0))
    {
      c->source_words = ___CAST(___SIZE_TS, src_w);
      c->destination_words = ___CAST(___SIZE_TS, dst_w);
      c->small_words = ___CAST(___SIZE_TS, small_w);
      *rem_out = INT64_C(-1);
      return 0;
    }
  src_w += ___CAST(int64_t, span);
  dst_w += ___CAST(int64_t, request);
  if (request <= small_limit)
    small_w += ___CAST(int64_t, request);
  c->source_words = ___CAST(___SIZE_TS, src_w);
  c->destination_words = ___CAST(___SIZE_TS, dst_w);
  c->small_words = ___CAST(___SIZE_TS, small_w);
  *fast_peak_out = census_update_peaks_cold(c, request, small_limit);
  *rem_out = ___conc_census_triple_budget(src_w, dst_w, small_w, max_fix);
  return 1;
}
#endif

#ifndef ENABLE_CONSISTENCY_CHECKS
/* Out-of-line cold minor-GC 4-entry mature-skip probe & read-only radix lookup:
 * checks secondary `mature_skip_bases_[2..3]` before radix traversal and keeps
 * `[0..3]` duplicate-free and epoch-tagged to pre-warm mark/scan with zero
 * additional register pressure inside the hot `census_array` loop. */
#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) ___UWORD census_resolve_mature_miss_cold
#else
___HIDDEN ___UWORD census_resolve_mature_miss_cold
#endif
   (___collector_worker *work,
    ___UWORD hdr_addr)
{
  const ___SIZE_TS epoch = ___COLLECTION(work->vm).epoch;
  const int epoch_match = (work->mature_skip_epoch_ == epoch) ? 1 : 0;
  const ___UWORD mskip0 = work->mature_skip_bases_[0];
  const ___UWORD mskip1 = work->mature_skip_bases_[1];
  const ___UWORD sec_m2 = epoch_match ? work->mature_skip_bases_[2] : 0;
  const ___UWORD sec_m3 = epoch_match ? work->mature_skip_bases_[3] : 0;
  const ___UWORD half_bytes = (___MSECTION_SIZE >> 1) * ___WS;
  ___UWORD resolved = ___CAST(___UWORD,
    ___conc_mskip_ext2_hit_base(
      ___CAST(uint64_t, hdr_addr),
      ___CAST(uint64_t, sec_m2),
      ___CAST(uint64_t, sec_m3),
      ___CAST(uint64_t, half_bytes)));
  if (resolved == 0)
    {
      ___msection *msec = mature_radix_lookup_ro(work->vm, hdr_addr);
      if (msec != 0 && !msec->gc_evacuating)
        resolved = ___CAST(___UWORD, msec->base + msec->active_offset);
    }
  if (resolved != 0 && resolved != mskip0)
    {
      work->mature_skip_bases_[3] = ___CAST(___UWORD,
        ___conc_scan_mskip_ext_next_m3(
          epoch_match,
          ___CAST(uint64_t, mskip1),
          ___CAST(uint64_t, sec_m2),
          ___CAST(uint64_t, sec_m3),
          ___CAST(uint64_t, resolved)));
      work->mature_skip_bases_[2] = ___CAST(___UWORD,
        ___conc_scan_mskip_ext_next_m2(
          epoch_match,
          ___CAST(uint64_t, mskip1),
          ___CAST(uint64_t, sec_m2),
          ___CAST(uint64_t, resolved)));
      work->mature_skip_bases_[1] = mskip0;
      work->mature_skip_bases_[0] = resolved;
      work->mature_skip_epoch_ = epoch;
    }
  return resolved;
}
#endif

#if defined(__GNUC__) && !defined(__clang__) && !defined(CBMC)
___HIDDEN __attribute__((optimize("no-tree-vectorize"))) void census_array(___collector_worker *work, ___WORD *start, ___WORD n)
#else
___HIDDEN void census_array(___collector_worker *work, ___WORD *start, ___WORD n)
#endif
{
  ___gc_census *c = work->census;
  ___virtual_machine_state vm = work->vm;
  if (__builtin_expect(c->failed || n <= 0, 0))
    return;
  const int is_minor = ___COLLECTION(vm).is_minor;
  const ___SIZE_TS epoch = ___COLLECTION(vm).epoch;
  const ___SIZE_TS half = ___MSECTION_SIZE >> 1;
  const ___UWORD half_bytes = ___CAST(___UWORD, half) * ___WS;
  const ___SIZE_TS small_limit = half - ___MSECTION_FUDGE - 3;
  const int64_t max_fix = ___CAST(int64_t, ___MAX_FIX);
  const unsigned int spw = ___WORD_WIDTH / 2;
#ifndef ENABLE_CONSISTENCY_CHECKS
  const ___UWORD m_lo = is_minor ? vm->mem.mature_addr_lo_ : 0;
  const ___UWORD m_span = is_minor ? vm->mem.mature_addr_span_ : 0;
  ___UWORD mskip0 = (m_span != 0) ? work->mature_skip_bases_[0] : 0;
  ___UWORD mskip1 = (m_span != 0) ? work->mature_skip_bases_[1] : 0;
  const ___UWORD init_mskip0 = mskip0;
  const ___UWORD init_mskip1 = mskip1;
#endif
  ___UWORD census_lo = 0;
  ___WORD *census_bits = 0;
  if (work->census_section_ && work->census_epoch_ == epoch)
    {
      census_lo = ___CAST(___UWORD, work->census_base_ + work->census_offset_);
      census_bits = work->census_base_ + ___MSECTION_SIZE;
    }

#if ___WS == 8
  int64_t init_rem = ___conc_census_triple_budget(
    ___CAST(int64_t, c->source_words),
    ___CAST(int64_t, c->destination_words),
    ___CAST(int64_t, c->small_words),
    max_fix);
  int64_t fast_rem = init_rem;
#else
  int64_t src_w = ___CAST(int64_t, c->source_words);
  int64_t dst_w = ___CAST(int64_t, c->destination_words);
  int64_t small_w = ___CAST(int64_t, c->small_words);
#endif
  ___SIZE_TS fast_peak = ___CAST(___SIZE_TS,
                           ___conc_census_fast_peak_init(
                             ___CAST(uint64_t, c->small_max),
                             ___CAST(uint64_t, c->largest_request),
                             ___CAST(uint64_t, small_limit)));
  ___SIZE_TS objs = c->objects;
  ___SCMOBJ *q_buf = c->queue;
  ___SIZE_T q_cnt = c->count;
  ___SIZE_T q_cap = c->capacity;
  int failed = 0;

  while (n > 0)
    {
#if !defined(___NAN_BOXING) && (!defined(___FLONUM_SELF_TAGGING_TAGS) || ___FLONUM_SELF_TAGGING_TAGS <= 2)
      while (n >= 4 && ___conc_scan_quad_all_imm(
                         ___CAST(uint64_t, ___CAST(___UWORD, start[0])),
                         ___CAST(uint64_t, ___CAST(___UWORD, start[1])),
                         ___CAST(uint64_t, ___CAST(___UWORD, start[2])),
                         ___CAST(uint64_t, ___CAST(___UWORD, start[3]))))
        {
          start += 4;
          n -= 4;
        }
      if (n <= 0)
        break;
#endif
      --n;
      ___SCMOBJ value = *start++;
      ___WORD *body, head;
      ___SIZE_TS span, request, at, w;
      ___UWORD hdr_addr;
      unsigned int off;
      int type;
#if defined(__GNUC__) || defined(__clang__)
      if (___conc_gc_prefetch_stage_valid(___CAST(int64_t, n), 10))
        {
          ___SCMOBJ pf = start[9];
          if (___MEM_ALLOCATED(pf))
            {
#ifndef ENABLE_CONSISTENCY_CHECKS
              ___UWORD pf_hdr = ___CAST(___UWORD, ___BODY0(pf) - 1);
              if (!((mskip0 != 0 && pf_hdr - mskip0 < half_bytes) ||
                    (mskip1 != 0 && pf_hdr - mskip1 < half_bytes)))
                {
                  __builtin_prefetch(___CAST(const void*, pf_hdr), 0, 3);
                  if (___conc_census_bitmap_prefetch_valid(
                        ___CAST(uint64_t, pf_hdr),
                        ___CAST(uint64_t, census_lo),
                        ___CAST(uint64_t, half_bytes),
                        census_bits != 0 ? 1 : 0))
                    {
                      ___SIZE_TS pf_w = ___CAST(___SIZE_TS,
                        ___conc_census_bitmap_word_index(
                          ___CAST(uint64_t, pf_hdr - census_lo),
                          ___CAST(unsigned int, ___LWS),
                          spw));
                      if (___conc_census_bitmap_prefetch_rw(1))
                        __builtin_prefetch(___CAST(void*, &census_bits[pf_w]), 1, 3);
                      else
                        __builtin_prefetch(___CAST(const void*, &census_bits[pf_w]), 0, 3);
                    }
                }
#else
              __builtin_prefetch(___BODY0(pf) - 1, 0, 3);
#endif
            }
        }
#endif
      if (!___MEM_ALLOCATED(value))
        continue;
      body = ___BODY0(value);
      hdr_addr = ___CAST(___UWORD, body - 1);
#ifndef ENABLE_CONSISTENCY_CHECKS
      /* O(1) minor-GC 2-entry MRU mature-skip front-cache + read-only radix check:
       * bypasses cold mature header loads and section lookups for non-evacuating
       * mature references during remembered-set and young-graph census traversal. */
      if (__builtin_expect(m_span != 0, 1))
        {
          if ((mskip0 != 0 && hdr_addr - mskip0 < half_bytes) ||
              (mskip1 != 0 && hdr_addr - mskip1 < half_bytes))
            continue;
          if (__builtin_expect(
                ___conc_census_mature_radix_needed(
                  ___CAST(uint64_t, hdr_addr),
                  ___CAST(uint64_t, census_lo),
                  ___CAST(uint64_t, half_bytes),
                  census_bits != 0 ? 1 : 0,
                  ___CAST(uint64_t, m_lo),
                  ___CAST(uint64_t, m_span)), 0))
            {
              work->mature_skip_bases_[0] = mskip0;
              work->mature_skip_bases_[1] = mskip1;
              ___UWORD mbase = census_resolve_mature_miss_cold(work, hdr_addr);
              if (mbase != 0)
                {
                  mskip1 = mskip0;
                  mskip0 = mbase;
                  continue;
                }
            }
        }
#endif
      head = body[-1];
      type = ___HD_TYP(head);
      {
        unsigned int hdr_act = ___conc_census_header_type_action(
          ___CAST(unsigned int, type),
          ___CAST(unsigned int, ___MOVABLE0),
          ___CAST(unsigned int, ___PERM),
          ___CAST(unsigned int, ___STILL));
        if (__builtin_expect(hdr_act != 0u, 0))
          {
            if (hdr_act == 1u)
              continue;
            if (hdr_act == 2u)
              {
                int sr;
                c->count = q_cnt;
                sr = census_record_still_cold(work, c, body, head, value, is_minor);
                if (__builtin_expect(sr < 0, 0))
                  {
                    failed = 1;
                    break;
                  }
                if (sr > 0)
                  {
                    q_buf = c->queue;
                    q_cnt = c->count;
                    q_cap = c->capacity;
                  }
                continue;
              }
            failed = 1;
            break;
          }
      }

      /* Fast single-word 2-bit occupancy claim on register-cached census section. */
      if (__builtin_expect(census_bits == 0 || hdr_addr - census_lo >= half_bytes, 0))
        {
          int rc = census_claim_section_miss_cold(work, body - 1, epoch);
          if (rc == 0)
            continue;
          if (__builtin_expect(rc < 0, 0))
            {
              failed = 1;
              break;
            }
          census_lo = ___CAST(___UWORD, work->census_base_ + work->census_offset_);
          census_bits = work->census_base_ + ___MSECTION_SIZE;
          if (__builtin_expect(hdr_addr < census_lo || hdr_addr - census_lo >= half_bytes, 0))
            {
              failed = 1;
              break;
            }
        }
      {
        ___UWORD rel = hdr_addr - census_lo;
        if (__builtin_expect((rel & (___WS - 1)) != 0, 0))
          {
            failed = 1;
            break;
          }
        at = rel / ___WS;
      }
      span = ___HD_WORDS(head) + 1;
      request = span;
#if ___WS == 4
      if (___HD_SUBTYPE(head) >= ___sS64VECTOR)
        request++;
#endif
      if (__builtin_expect(span < 1 || span > half - at || request > half - 3, 0))
        {
          failed = 1;
          break;
        }
      w = at / spw;
      off = ___CAST(unsigned int, at & (spw - 1));
      {
        ___UWORD cur = ___CAST(___UWORD, census_bits[w]);
        int old = ___CAST(int, (cur >> (2u * off)) & 3u);
        if (old == 3)
          continue;
        if (__builtin_expect(old != 0, 0))
          {
            failed = 1;
            break;
          }
        if (__builtin_expect(span <= ___CAST(___SIZE_TS, spw - off), 1))
          {
            uint64_t mask = ___conc_census_single_word_mask(off, ___CAST(uint64_t, span), spw);
            if (__builtin_expect((cur & ___CAST(___UWORD, mask)) != 0, 0))
              {
                failed = 1;
                break;
              }
            {
              uint64_t pat = ___conc_census_single_word_pat(off, ___CAST(uint64_t, span), spw, 3u);
              census_bits[w] = ___CAST(___WORD, cur | ___CAST(___UWORD, pat));
            }
          }
        else if (__builtin_expect(___conc_census_two_word_eligible(off, ___CAST(uint64_t, span), spw), 1))
          {
            uint64_t m0 = ___conc_census_two_word_first_mask(off, spw);
            uint64_t m1 = ___conc_census_two_word_second_mask(off, ___CAST(uint64_t, span), spw);
            ___UWORD cur1 = ___CAST(___UWORD, census_bits[w + 1]);
            if (__builtin_expect(((cur & ___CAST(___UWORD, m0)) | (cur1 & ___CAST(___UWORD, m1))) != 0, 0))
              {
                failed = 1;
                break;
              }
            census_bits[w] =
              ___CAST(___WORD, cur | ___CAST(___UWORD, ___conc_census_two_word_first_pat(off, spw, 3u)));
            census_bits[w + 1] =
              ___CAST(___WORD, cur1 | ___CAST(___UWORD, ___conc_census_two_word_second_pat(off, ___CAST(uint64_t, span), spw)));
          }
        else if (__builtin_expect(!census_claim_multiword_cold(census_bits, w, off, span, 3u), 0))
          {
            failed = 1;
            break;
          }
      }

#if ___WS == 8
      if (__builtin_expect(
            ___conc_census_peak_fast_skip(
              ___CAST(uint64_t, request), ___CAST(uint64_t, fast_peak)), 1))
        {
          int64_t add_w = ___CAST(int64_t, span);
          if (__builtin_expect(!___conc_census_budget_fits(add_w, fast_rem), 0))
            {
              failed = 1;
              break;
            }
          fast_rem -= add_w;
        }
      else
        {
          int64_t delta = ___conc_census_budget_used(init_rem, fast_rem);
          if (__builtin_expect(
                !census_account_slow_cold(
                  c, delta, span, request, small_limit, max_fix,
                  &fast_peak, &init_rem), 0))
            {
              fast_rem = init_rem;
              failed = 1;
              break;
            }
          fast_rem = init_rem;
        }
#else
      if (__builtin_expect(
            !___conc_census_checked_add_u64(&src_w, ___CAST(int64_t, span), max_fix) ||
            !___conc_census_checked_add_u64(&dst_w, ___CAST(int64_t, request), max_fix), 0))
        {
          failed = 1;
          break;
        }
      if (__builtin_expect(
            ___conc_census_peak_fast_skip(
              ___CAST(uint64_t, request), ___CAST(uint64_t, fast_peak)), 1))
        {
          if (__builtin_expect(
                !___conc_census_checked_add_u64(&small_w, ___CAST(int64_t, request), max_fix), 0))
            {
              failed = 1;
              break;
            }
        }
      else
        {
          fast_peak = census_update_peaks_cold(c, request, small_limit);
          if (request <= small_limit &&
              __builtin_expect(
                !___conc_census_checked_add_u64(&small_w, ___CAST(int64_t, request), max_fix), 0))
            {
              failed = 1;
              break;
            }
        }
#endif
      ++objs;

      /* Pointer-free leaf movable subtypes (>= ___sFOREIGN: strings, numeric/byte
       * vectors, flonums, bignums) emit zero edges under scan() and skip enqueue. */
      if (___HD_SUBTYPE(head) < ___sFOREIGN)
        {
          if (__builtin_expect(
                ___conc_census_queue_has_room(
                  ___CAST(uint64_t, q_cnt), ___CAST(uint64_t, q_cap)), 1))
            {
#if defined(__GNUC__) || defined(__clang__)
              {
                uint64_t q_stride = ___conc_census_queue_store_stride(
                  ___CAST(uint64_t, q_cnt),
                  ___CAST(uint64_t, q_cap),
                  UINT64_C(64),
                  UINT64_C(128),
                  UINT64_C(15));
                if (__builtin_expect(q_stride != UINT64_C(0), 0))
                  __builtin_prefetch(___CAST(void*, &q_buf[q_cnt + q_stride]), 1, 0);
              }
#endif
              q_buf[q_cnt++] = value;
            }
          else
            {
              c->count = q_cnt;
              census_enqueue_grow(work, value);
              q_buf = c->queue;
              q_cnt = c->count;
              q_cap = c->capacity;
              if (c->failed)
                {
                  failed = 1;
                  break;
                }
            }
        }
    }

#if ___WS == 8
  {
    int64_t delta = ___conc_census_budget_used(init_rem, fast_rem);
    if (delta > 0)
      {
        c->source_words += ___CAST(___SIZE_TS, delta);
        c->destination_words += ___CAST(___SIZE_TS, delta);
        c->small_words += ___CAST(___SIZE_TS, delta);
      }
  }
#else
  c->source_words = ___CAST(___SIZE_TS, src_w);
  c->destination_words = ___CAST(___SIZE_TS, dst_w);
  c->small_words = ___CAST(___SIZE_TS, small_w);
#endif
  c->objects = objs;
  c->count = q_cnt;
  if (__builtin_expect(failed, 0))
    c->failed = 1;
#ifndef ENABLE_CONSISTENCY_CHECKS
  if (mskip0 != init_mskip0 || mskip1 != init_mskip1)
    {
      work->mature_skip_bases_[0] = mskip0;
      work->mature_skip_bases_[1] = mskip1;
    }
#endif
}

___HIDDEN int census_frame_descriptor(___collector_worker *work, ___WORD *top,
                                     ___WORD ra, int carry,
                                     ___WORD *logical_past,
                                     ___frame_descriptor *d,
                                     ___SIZE_TS *half_words_out)
{
  ___gc_census *c=work->census;
  if (read_source_stack_frame(work,top,c->source_offset,logical_past,
                              &ra,carry,d,half_words_out,0)) return 1;
  c->failed=1;
  return 0;
}

___HIDDEN void census_capture(___collector_worker *work, ___WORD *cell)
{
  ___gc_census *c=work->census;
  ___WORD cf=*cell,ra=0;
  ___WORD *logical_past=0;
  int carry=0;
  /* Each recorded segment supplies its own bound. Reuse it only while
   * traversing that segment, and independently admit a raw break target. */
  while(___FIXNUMP(cf) && cf!=___END_OF_CONT_MARKER && !c->failed) {
    ___WORD *top=___CAST(___WORD*,cf),*base,*known_break,next;
    ___frame_descriptor d;
    ___SIZE_TS half_words=0,words;
    int at_break;
    if(!read_source_stack_frame(work,top,c->source_offset,logical_past,&ra,carry,&d,
                                &half_words,&known_break)) {c->failed=1;return;}
    words=___FRAME_SPACE(d.fs);
    base=top+words;next=___FP_STK(base,d.link+1);
    if(!source_break_agrees(base,known_break,next)) {c->failed=1;return;}
    if(___FIXNUMP(next)) {
      cf=___TAG(___UNTAG_AS(next,___tFIXNUM),___tSUBTYPED);break;
    }
    at_break=next==___GSTATE->handler_break;
    if(at_break && half_words-words<=___BREAK_FRAME_NEXT) {
      c->failed=1;return;
    }
    if(!census_claim(work,top,words,d.fs+___FRAME_EXTRA_SLOTS+1,1))return;
    mark_frame(work,base,&d);
    if(at_break) {
      cf=___FP_STK(base,-___BREAK_FRAME_NEXT);carry=0;logical_past=0;
    } else {cf=___CAST(___WORD,base);ra=next;carry=1;logical_past=known_break;}
  }
  if(cf!=___END_OF_CONT_MARKER && !c->failed)census_array(work,&cf,1);
}

/* Admit the frozen owner's stack_msection_ and its source-parity claim.
 * find_msection plus numeric containment is not ownership: another carrier's
 * active stack can contain the same addresses. Returns 0 when the grant is
 * stored, 1 when a valid shape is owned by someone else, 2 when the source
 * is malformed. Frame words are not loaded. */
___HIDDEN int capture_continuation_source
 (___root_member *member, ___SIZE_TS source_offset, ___gc_resume_space *resume)
{
  ___processor_state owner;
  ___execution_context *context;
  ___msection *section;
  section_claim *claim;
  ___WORD *fp, *brk, *half_base, *half_past, *cell=0, *scan=0;
  ___SIZE_TS length=0;
  int shape=0;
  if(member==0 || resume==0) return 2;
  owner=member->owner;
  context=member->context;
  if(owner==0 || context==0 || owner->context!=context) return 2;
  section=owner->mem.stack_msection_;
  fp=context->fp;
  brk=context->stack_break;
  if(section==0) return 2;
  half_base=section->base+source_offset;
  half_past=half_base+(___MSECTION_SIZE>>1);
  /* Geometry, the first frame load and later copy share fp. A cursor
   * below the half is not admitted by checking the half base while
   * storing the raw pointer. */
  scan=fp;
  if(fp && ___gc_stack_span_words(half_base,half_past,fp,brk,
       ___FIRST_BREAK_FRAME_SPACE,&length)) {
    cell=___gc_stack_first_read_cell(fp);
    shape=___gc_stack_cell_inside(fp,length,cell);
  }
  claim=section_claim_at(section,source_offset);
  if(shape && claim->stack_state==STACK_ACTIVE &&
     claim->stack_owner!=0 && claim->stack_owner!=owner) return 1;
  if(!shape || claim->stack_state!=STACK_ACTIVE || claim->stack_owner!=owner)
    return 2;
  resume->context=context;
  resume->owner=owner;
  resume->source_section=section;
  resume->source_fp=fp;
  resume->source_break=brk;
  resume->source_half=source_offset;
  resume->source_words=length;
  resume->copy_admitted=0;
  return 0;
}

___HIDDEN void census_continuation(___collector_worker *work, ___root_member *member,
                                   ___gc_resume_space *resume, ___SIZE_TS source_offset)
{
  ___WORD *top,*logical_past,ra=0;
  int carry=0,gate;
  if(work==0 || member==0 || member->owner==0 || resume==0) {
    rc_contract_error("Continuation source stack is malformed at census entry");
    return;
  }
  gate=capture_continuation_source(member,source_offset,resume);
  if(gate!=0) {
    if(work->census) work->census->failed=1;
    rc_contract_error(gate==1
      ? "Continuation source stack is owned by another carrier"
      : "Continuation source stack is malformed at census entry");
    return;
  }
  /* Same coordinate capture_continuation_source stored. Exact end stops
   * on it; a frame that would pass it fails in the descriptor first. */
  logical_past=resume->source_break;
  top=resume->source_fp;
  while(top!=logical_past && !work->census->failed) {
    ___frame_descriptor d;___WORD *base,next;
    if(!census_frame_descriptor(work,top,ra,carry,logical_past,&d,0))return;
    base=top+___FRAME_SPACE(d.fs);next=___FP_STK(base,d.link+1);
    mark_frame(work,base,&d);
    top=base;ra=next;carry=1;
  }
  if(!work->census->failed)census_capture(work,&___FP_STK(top,-___BREAK_FRAME_NEXT));
}

___HIDDEN void census_drain(___collector_worker *work)
{
  ___gc_census *c=work->census;
#ifdef ENABLE_CONSISTENCY_CHECKS
  while(c->next<c->count && !c->failed) {
    ___WORD *body=___BODY0(c->queue[c->next++]);
    scan(work,body,body[-1]);
  }
#else
  /* Batch small plain pointer-only objects (___sVECTOR..___sJAZZ, 1..16 words)
   * into an L1-resident 128-slot (1 KB) stack buffer with dual-stage BFS queue
   * prefetch. This halves census_array transition overhead while sustaining
   * the 10-ahead dual-target header/bitmap prefetch across 93% of batch slots.
   * Re-checks `next < count || bcnt > 0` after tail flush because flushing the
   * final batch can enqueue newly discovered transitive descendants. */
  ___SCMOBJ batch[128];
  unsigned int bcnt = 0u;
  while (___conc_census_drain_must_continue(
           ___CAST(uint64_t, c->next),
           ___CAST(uint64_t, c->count),
           bcnt,
           c->failed ? 1 : 0))
    {
      while (c->next < c->count && !c->failed)
        {
#if defined(__GNUC__) || defined(__clang__)
          if (__builtin_expect(
                ___conc_census_queue_slot_prefetch_valid(
                  ___CAST(uint64_t, c->next),
                  ___CAST(uint64_t, c->count),
                  UINT64_C(64),
                  UINT64_C(15)), 0))
            __builtin_prefetch(___CAST(const void*, &c->queue[c->next + 64]), 0, 1);
          if (___conc_census_queue_prefetch_valid(
                ___CAST(uint64_t, c->next),
                ___CAST(uint64_t, c->count),
                UINT64_C(32)))
            __builtin_prefetch(___BODY0(c->queue[c->next + 32]) - 1, 0, 3);
#endif
          ___WORD *body = ___BODY0(c->queue[c->next++]);
          ___WORD head = body[-1];
          unsigned int subtype = ___CAST(unsigned int, ___HD_SUBTYPE(head));
          ___SIZE_TS words = ___HD_WORDS(head);
          unsigned int kind = ___conc_census_drain_dispatch(
            subtype,
            ___CAST(uint64_t, words),
            ___CAST(unsigned int, ___sJAZZ),
            ___CAST(unsigned int, ___sFOREIGN),
            UINT64_C(16));
          if (kind == 0u)
            continue;
          if (kind == 1u)
            {
              ___SIZE_TS i;
              if (___conc_census_batch_flush_needed(
                    bcnt, ___CAST(unsigned int, words), 128u))
                {
                  census_array(work, batch, ___CAST(___WORD, bcnt));
                  bcnt = 0u;
                  if (__builtin_expect(c->failed, 0))
                    break;
                }
              {
                unsigned int arity = ___conc_census_drain_fast_arity_v2(___CAST(uint64_t, words));
                if (arity == 2u)
                  {
                    ___SCMOBJ v0 = body[0];
                    ___SCMOBJ v1 = body[1];
                    if (___MEM_ALLOCATED(v0)) batch[bcnt++] = v0;
                    if (___MEM_ALLOCATED(v1)) batch[bcnt++] = v1;
                  }
                else if (arity == 3u)
                  {
                    ___SCMOBJ v0 = body[0];
                    ___SCMOBJ v1 = body[1];
                    ___SCMOBJ v2 = body[2];
                    if (___MEM_ALLOCATED(v0)) batch[bcnt++] = v0;
                    if (___MEM_ALLOCATED(v1)) batch[bcnt++] = v1;
                    if (___MEM_ALLOCATED(v2)) batch[bcnt++] = v2;
                  }
                else if (arity == 4u)
                  {
                    ___SCMOBJ v0 = body[0];
                    ___SCMOBJ v1 = body[1];
                    ___SCMOBJ v2 = body[2];
                    ___SCMOBJ v3 = body[3];
                    if (___MEM_ALLOCATED(v0)) batch[bcnt++] = v0;
                    if (___MEM_ALLOCATED(v1)) batch[bcnt++] = v1;
                    if (___MEM_ALLOCATED(v2)) batch[bcnt++] = v2;
                    if (___MEM_ALLOCATED(v3)) batch[bcnt++] = v3;
                  }
                else
                  {
                    i = 0;
#if !defined(___NAN_BOXING) && (!defined(___FLONUM_SELF_TAGGING_TAGS) || ___FLONUM_SELF_TAGGING_TAGS <= 2)
                    while (___conc_census_drain_quad_skip_valid(
                             ___CAST(uint64_t, i), ___CAST(uint64_t, words)) &&
                           ___conc_scan_quad_all_imm(
                             ___CAST(uint64_t, ___CAST(___UWORD, body[i])),
                             ___CAST(uint64_t, ___CAST(___UWORD, body[i + 1])),
                             ___CAST(uint64_t, ___CAST(___UWORD, body[i + 2])),
                             ___CAST(uint64_t, ___CAST(___UWORD, body[i + 3]))))
                      i += 4;
#endif
                    for (; i < words; i++)
                      {
                        ___SCMOBJ v = body[i];
                        if (___MEM_ALLOCATED(v))
                          batch[bcnt++] = v;
                      }
                  }
              }
              continue;
            }
          if (bcnt > 0u)
            {
              census_array(work, batch, ___CAST(___WORD, bcnt));
              bcnt = 0u;
              if (__builtin_expect(c->failed, 0))
                break;
            }
          if (kind == 2u)
            census_array(work, body, ___CAST(___WORD, words));
          else
            scan(work, body, head);
        }
      if (bcnt > 0u && !c->failed)
        {
          census_array(work, batch, ___CAST(___WORD, bcnt));
          bcnt = 0u;
        }
    }
#endif
}

/* Validate a bounded raw continuation break chain starting at `cf` without
 * mutating source words or scan bits, accumulating exact copied frame destination
 * words, maximum frame request, and frame count for fast parallel GC admission. */
___HIDDEN int validate_raw_break_chain(___collector_worker *work,
                                       ___SIZE_TS source_offset,
                                       ___WORD cf,
                                       ___SIZE_TS *dest_words_io,
                                       ___SIZE_TS *max_req_io,
                                       ___SIZE_TS *frames_io)
{
  ___WORD *cap_past = 0;
  ___WORD cap_ra = 0;
  int cap_carry = 0;
  int cap_steps = 0;
  while (___FIXNUMP(cf) && cf != ___END_OF_CONT_MARKER)
    {
      ___WORD *ctop = ___CAST(___WORD*, cf);
      ___WORD *cbase, *known_break, next;
      ___frame_descriptor cd;
      ___SIZE_TS chw = 0, cwords, req;
      int at_break;
      if (++cap_steps > 64 ||
          !read_source_stack_frame(work, ctop, source_offset, cap_past,
                                   &cap_ra, cap_carry, &cd, &chw, &known_break))
        return 0;
      cwords = ___FRAME_SPACE(cd.fs);
      if (cwords <= 0 || cwords > chw)
        return 0;
      cbase = ctop + cwords;
      next = ___FP_STK(cbase, cd.link + 1);
      if (!source_break_agrees(cbase, known_break, next))
        return 0;
      if (___FIXNUMP(next))
        break;
      at_break = (next == ___GSTATE->handler_break);
      if (at_break && chw - cwords <= ___BREAK_FRAME_NEXT)
        return 0;
      req = cd.fs + ___FRAME_EXTRA_SLOTS + 1;
      if (req <= 0 || req > (___MSECTION_SIZE >> 1) - 3)
        return 0;
      if (dest_words_io && !census_checked_add(dest_words_io, req))
        return 0;
      if (max_req_io && req > *max_req_io)
        *max_req_io = req;
      if (frames_io)
        (*frames_io)++;
      if (at_break)
        {
          cf = ___FP_STK(cbase, -___BREAK_FRAME_NEXT);
          cap_carry = 0;
          cap_past = 0;
        }
      else
        {
          cf = ___CAST(___WORD, cbase);
          cap_ra = next;
          cap_carry = 1;
          cap_past = known_break;
        }
    }
  return 1;
}

/* Frame-validate every published raw continuation span recorded in a section's
 * raw_marks bitmap in O(raw_spans) time. Fails closed (returns 0 -> full census)
 * on any non-live claim, span-count/alignment/bounds mismatch, malformed or
 * overlapping mark pairing, undecodable frame, fixnum link inside an uncopied
 * span, break-link disagreement, or invalid break-chain target. Accumulates the
 * exact unclamped destination word upper bound, max frame request, and frame count. */
___HIDDEN int validate_section_raw_marks_fast(___collector_worker *work,
                                              ___msection *section,
                                              ___SIZE_TS src_off,
                                              ___SIZE_TS source_offset,
                                              ___SIZE_TS half_words,
                                              ___SIZE_TS *raw_dest_words_out,
                                              ___SIZE_TS *max_stack_words_io,
                                              ___SIZE_TS *frames_io)
{
  const section_claim *cl = section_claim_at(section, src_off);
  const unsigned char *marks = cl->raw_marks;
  const unsigned char *expected_marks;
  ___WORD *half_base = section->base + src_off;
  ___WORD *half_past = half_base + half_words;
  ___SIZE_TS lo_idx, hi_idx, idx;
  ___SIZE_TS dest_words = 0;
  int open_span = 0;
  ___WORD *span_start = 0;
  unsigned seen_spans = 0;

  *raw_dest_words_out = 0;
  if (marks == 0)
    return 1;
  if (src_off != source_offset || !source_claim_is_live(cl))
    return 0;
  if (cl->raw_live_spans == 0 || cl->raw_live_spans > 64)
    return 0;
  expected_marks = ___CAST(unsigned char*, section_claim_at(section, 0) + 2)
    + (src_off ? RAW_STACK_MAP_BYTES : 0);
  if (marks != expected_marks)
    return 0;
  if (cl->raw_low == 0 || cl->raw_high == 0 ||
      (___CAST(___UWORD, cl->raw_low) & (___WS - 1)) != 0 ||
      (___CAST(___UWORD, cl->raw_high) & (___WS - 1)) != 0 ||
      cl->raw_low < half_base ||
      cl->raw_low >= cl->raw_high ||
      cl->raw_high >= half_past)
    return 0;

  lo_idx = cl->raw_low - half_base;
  hi_idx = cl->raw_high - half_base;
  if (raw_stack_mark_at(marks, lo_idx) != RAW_STACK_START ||
      raw_stack_mark_at(marks, hi_idx) != RAW_STACK_END)
    return 0;

  idx = lo_idx;
  while (idx <= hi_idx)
    {
      int mk;
      if ((idx & 31) == 0 && hi_idx - idx >= 31)
        {
          ___U64 z;
          memcpy(&z, &marks[idx >> 2], 8);
          if (z == 0)
            {
              idx += 32;
              continue;
            }
        }
      if ((idx & 3) == 0 && hi_idx - idx >= 3 && marks[idx >> 2] == 0)
        {
          idx += 4;
          continue;
        }
      mk = raw_stack_mark_at(marks, idx);
      if (mk == 0)
        {
          idx++;
          continue;
        }
      if (mk == RAW_STACK_START)
        {
          if (open_span)
            return 0;
          open_span = 1;
          span_start = half_base + idx;
        }
      else if (mk == RAW_STACK_END)
        {
          ___WORD *span_end = half_base + idx;
          ___WORD *top = span_start;
          ___WORD ra = 0;
          int carry = 0;
          int reached_end = 0;
          if (!open_span || top == 0 || top >= span_end)
            return 0;
          open_span = 0;
          seen_spans++;
          if (seen_spans > cl->raw_live_spans)
            return 0;
          while (top < span_end)
            {
              ___frame_descriptor d;
              ___SIZE_TS words, req;
              ___WORD *base, next;
              if (!decode_source_stack_frame(top, span_end - top, &ra, carry, &d))
                return 0;
              words = ___FRAME_SPACE(d.fs);
              if (words <= 0 || words > span_end - top)
                return 0;
              base = top + words;
              next = ___FP_STK(base, d.link + 1);
              if (___FIXNUMP(next) || !source_break_agrees(base, span_end, next))
                return 0;
              req = d.fs + ___FRAME_EXTRA_SLOTS + 1;
              if (req <= 0 || req > half_words - 3)
                return 0;
              if (!census_checked_add(&dest_words, req))
                return 0;
              if (req > *max_stack_words_io)
                *max_stack_words_io = req;
              if (frames_io)
                (*frames_io)++;
              if (base == span_end)
                {
                  if (half_past - base <= ___BREAK_FRAME_NEXT)
                    return 0;
                  if (!validate_raw_break_chain(work, source_offset,
                                                ___FP_STK(base, -___BREAK_FRAME_NEXT),
                                                &dest_words, max_stack_words_io, 0))
                    return 0;
                  reached_end = 1;
                  break;
                }
              top = base;
              ra = next;
              carry = 1;
            }
          if (!reached_end)
            return 0;
        }
      else
        return 0;
      idx++;
    }

  if (open_span != 0 || seen_spans != cl->raw_live_spans)
    return 0;
  *raw_dest_words_out = dest_words;
  return 1;
}

___HIDDEN int plan_copy_round(___processor_state ps, ___SIZE_TS requested_words_still)
{
  ___virtual_machine_state vm=___VMSTATE_FROM_PSTATE(ps);
  ___root_round *round=___ROOT_UNION(vm);
  ___gc_round *g=&round->collection;
  ___gc_census *c=&g->census;
  ___collector_worker *work=&round->workers[0];
  ___processor_state ___ps=ps;
  ___msection *section;
  ___SIZE_TS capacity=(___MSECTION_SIZE>>1)-___MSECTION_FUDGE-3;
  int k;
  int i,n=round->participants,w=g->worker_count;
  /* A prior unknown allocation/free result remains retained. No initialization
   * below can erase the queue or a superseded pointer with unsettled custody. */
  if(c->state==___GC_PLAN_ALLOCATING || c->state==___GC_PLAN_RETAINED ||
     c->replacement || c->retired) {c->state=___GC_PLAN_RETAINED;return 3;}
  for(i=0;i<round->slot_capacity;i++) {
    ___collector_worker *old=&round->workers[i];
    if(old->copy_request.state || old->arena.pending || old->copy_begin_ || old->tail_cell_) {
      c->state=___GC_PLAN_RETAINED;return 3;
    }
  }
  for(i=0;i<n;i++)g->observed[i]=0;
  if(custom_msection_alloc || w<1 || w>n ||
     ___WORD_LOAD_ACQUIRE(&g->requested_workers)<0 ||
     ___WORD_LOAD_ACQUIRE(&g->requested_workers)>n)goto refuse;

  prepare_generational_round(ps, requested_words_still);

 retry_major:
  c->count=c->next=0;c->source_words=c->destination_words=0;
  c->objects=c->frames=c->still=0;c->small_words=c->small_max=0;
  c->largest_request=c->large_count=0;c->failed=0;
  c->source_offset=ps->mem.tospace_offset_;c->state=___GC_PLAN_READING;

  /* Fast O(M + n) parallel GC admission: when max_heap is unbounded, compute a
   * strict destination-word upper bound directly from section usage, captured
   * raw continuation spans, parked stack spans, and active processor stacks so
   * both Minor GC (including selective evacuation) and multi-worker Major GC
   * skip single-threaded full-graph census and trace/copy in parallel at once. */
  g->fast_minor_pre_nb = 0;
  ___WORD_STORE_RELAXED(&g->has_reached_gc_hash_tables, 0);
  if (___GSTATE->setup_params.max_heap == 0 &&
      the_msections != 0 &&
      (g->is_minor || w >= 1))
    {
      ___SIZE_TS half_words = (___MSECTION_SIZE >> 1);
#if ___WS == 4
      ___SIZE_TS sec_bound = half_words + (half_words >> 1);
#else
      ___SIZE_TS sec_bound = half_words;
#endif
      ___SIZE_TS actual_words = 0;
      ___SIZE_TS total_stack_words = 0;
      ___SIZE_TS max_stack_words = ___MSECTION_BIGGEST + 4;
      ___SIZE_TS fast_frames = 0;
      int total_secs = 0;
      int fast_ok = 1;
      int k_upper = 0;

      work->sec_cache_epoch_ = 0;
      work->sec_cache_nb_sections_ = -1;

      if (g->is_minor)
        {
          if (g->evac_selective && g->old_mature_tail != 0)
            {
              for (section = the_msections->head; section != 0 && fast_ok; section = section->next)
                {
                  if (section->gc_evacuating)
                    {
                      ___SIZE_TS src_off = section->gc_src_offset;
                      section_claim *cl = section_claim_at(section, src_off);
                      ___SIZE_TS u = section->mature_words;
                      ___SIZE_TS sec_extra_stack = 0;
                      ___SIZE_TS raw_dest_words = 0;
                      if (cl->raw_marks != 0 &&
                          !validate_section_raw_marks_fast(work, section, src_off, c->source_offset,
                                                           half_words, &raw_dest_words,
                                                           &max_stack_words, &fast_frames))
                        {
                          fast_ok = 0;
                          break;
                        }
                      if (cl->stack_state == STACK_PARKED)
                        {
                          if (cl->parked_words <= 0 || cl->parked_words > half_words)
                            {
                              fast_ok = 0;
                              break;
                            }
                          if (cl->parked_words > sec_extra_stack)
                            sec_extra_stack = cl->parked_words;
                          if (cl->parked_words + ___FRAME_EXTRA_SLOTS + 2 > max_stack_words)
                            max_stack_words = cl->parked_words + ___FRAME_EXTRA_SLOTS + 2;
                        }
                      if (section->gc_dest_words > u)
                        u = section->gc_dest_words;
                      if (u <= 0 || u > half_words)
                        u = half_words;
                      if (sec_extra_stack > 0)
                        {
                          u += sec_extra_stack;
                          if (u > half_words)
                            u = half_words;
                        }
#if ___WS == 4
                      u = u + (u >> 1);
#endif
                      if (!census_checked_add(&actual_words, u) ||
                          !census_checked_add(&actual_words, raw_dest_words))
                        {
                          fast_ok = 0;
                          break;
                        }
                      total_secs++;
                    }
                  if (section == g->old_mature_tail)
                    break;
                }
            }

          for (section = g->young_head; section != 0 && fast_ok; section = section->next)
            {
              section_claim *cl = section_claim_at(section, c->source_offset);
              ___WORD *half_base = section->base + c->source_offset;
              ___WORD *half_past = half_base + half_words;
              ___SIZE_TS sec_extra_stack = 0;
              ___SIZE_TS raw_dest_words = 0;
              total_secs++;
              if (cl->raw_marks != 0 &&
                  !validate_section_raw_marks_fast(work, section, c->source_offset, c->source_offset,
                                                   half_words, &raw_dest_words,
                                                   &max_stack_words, &fast_frames))
                {
                  fast_ok = 0;
                  break;
                }
              if (cl->stack_state == STACK_PARKED)
                {
                  if (cl->parked_words <= 0 || cl->parked_words > half_words)
                    {
                      fast_ok = 0;
                      break;
                    }
                  if (cl->parked_words > sec_extra_stack)
                    sec_extra_stack = cl->parked_words;
                  if (cl->parked_words + ___FRAME_EXTRA_SLOTS + 2 > max_stack_words)
                    max_stack_words = cl->parked_words + ___FRAME_EXTRA_SLOTS + 2;
                }
              if (cl->heap_used != 0)
                {
                  ___SIZE_TS used = sec_bound;
                  if (cl->stack_state == 0 && cl->raw_marks == 0)
                    {
                      int p;
                      for (p = 0; p < n; p++)
                        {
                          ___processor_state pps = round->members[p].owner;
                          if (pps != 0 &&
                              pps->mem.heap_msection_ == section &&
                              pps->mem.stack_msection_ != section &&
                              pps->mem.alloc_heap_start_ != 0 &&
                              pps->mem.alloc_heap_ptr_ >= half_base &&
                              pps->mem.alloc_heap_ptr_ <= half_past)
                            {
                              ___SIZE_TS u = pps->mem.alloc_heap_ptr_ - half_base;
                              if (u > half_words)
                                u = half_words;
#if ___WS == 4
                              used = u + (u >> 1);
#else
                              used = u;
#endif
                              break;
                            }
                        }
                    }
                  if (!census_checked_add(&actual_words, used) ||
                      !census_checked_add(&actual_words, raw_dest_words))
                    {
                      fast_ok = 0;
                      break;
                    }
                }
              else if (sec_extra_stack > 0 || raw_dest_words > 0)
                {
                  if (!census_checked_add(&actual_words, sec_extra_stack) ||
                      !census_checked_add(&actual_words, raw_dest_words))
                    {
                      fast_ok = 0;
                      break;
                    }
                }
              if (section == alloc_msection)
                break;
            }
        }
      else
        {
          /* Full/Major GC fast O(M + n) upper bound across all mature and young sections. */
          for (section = the_msections->head; section != 0 && fast_ok; section = section->next)
            {
              ___SIZE_TS src_off = section->gc_src_offset;
              section_claim *cl = section_claim_at(section, src_off);
              ___WORD *half_base = section->base + src_off;
              ___WORD *half_past = half_base + half_words;
              ___SIZE_TS sec_extra_stack = 0;
              ___SIZE_TS raw_dest_words = 0;
              total_secs++;
              if (cl->raw_marks != 0 &&
                  !validate_section_raw_marks_fast(work, section, src_off, c->source_offset,
                                                   half_words, &raw_dest_words,
                                                   &max_stack_words, &fast_frames))
                {
                  fast_ok = 0;
                  break;
                }
              if (cl->stack_state == STACK_PARKED)
                {
                  if (cl->parked_words <= 0 || cl->parked_words > half_words)
                    {
                      fast_ok = 0;
                      break;
                    }
                  if (cl->parked_words > sec_extra_stack)
                    sec_extra_stack = cl->parked_words;
                  if (cl->parked_words + ___FRAME_EXTRA_SLOTS + 2 > max_stack_words)
                    max_stack_words = cl->parked_words + ___FRAME_EXTRA_SLOTS + 2;
                }
              if (section->region_age == ___GC_REGION_MATURE)
                {
                  ___SIZE_TS u = section->mature_words;
                  if (section->gc_dest_words > u)
                    u = section->gc_dest_words;
                  if (cl->heap_used != 0 || u <= 0 || u > half_words)
                    u = half_words;
                  if (sec_extra_stack > 0)
                    {
                      u += sec_extra_stack;
                      if (u > half_words)
                        u = half_words;
                    }
#if ___WS == 4
                  u = u + (u >> 1);
#endif
                  if (!census_checked_add(&actual_words, u) ||
                      !census_checked_add(&actual_words, raw_dest_words))
                    {
                      fast_ok = 0;
                      break;
                    }
                }
              else if (cl->heap_used != 0)
                {
                  ___SIZE_TS used = sec_bound;
                  if (cl->stack_state == 0 && cl->raw_marks == 0 && src_off == c->source_offset)
                    {
                      int p;
                      for (p = 0; p < n; p++)
                        {
                          ___processor_state pps = round->members[p].owner;
                          if (pps != 0 &&
                              pps->mem.heap_msection_ == section &&
                              pps->mem.stack_msection_ != section &&
                              pps->mem.alloc_heap_start_ != 0 &&
                              pps->mem.alloc_heap_ptr_ >= half_base &&
                              pps->mem.alloc_heap_ptr_ <= half_past)
                            {
                              ___SIZE_TS u = pps->mem.alloc_heap_ptr_ - half_base;
                              if (u > half_words)
                                u = half_words;
#if ___WS == 4
                              used = u + (u >> 1);
#else
                              used = u;
#endif
                              break;
                            }
                        }
                    }
                  if (!census_checked_add(&actual_words, used) ||
                      !census_checked_add(&actual_words, raw_dest_words))
                    {
                      fast_ok = 0;
                      break;
                    }
                }
              else if (sec_extra_stack > 0 || raw_dest_words > 0)
                {
                  if (!census_checked_add(&actual_words, sec_extra_stack) ||
                      !census_checked_add(&actual_words, raw_dest_words))
                    {
                      fast_ok = 0;
                      break;
                    }
                }
            }
        }

      for (i = 0; i < n && fast_ok; i++)
        {
          int gate = capture_continuation_source(&round->members[i], c->source_offset, &round->resume[i]);
          if (gate != 0)
            {
              fast_ok = 0;
              break;
            }
          /* Validate active stack frames and any immediate raw captured break
           * chain in O(stack_depth) before skipping full census so any
           * non-decodable frame falls back cleanly to census refusal instead
           * of faulting inside mark_continuation. */
          {
            ___WORD *top = round->resume[i].source_fp;
            ___WORD *logical_past = round->resume[i].source_break;
            ___WORD ra = 0;
            int carry = 0;
            while (top != logical_past)
              {
                ___frame_descriptor d;
                ___WORD *base;
                if (!decode_source_stack_frame(top, logical_past - top, &ra, carry, &d))
                  {
                    fast_ok = 0;
                    break;
                  }
                base = top + ___FRAME_SPACE(d.fs);
                ra = ___FP_STK(base, d.link + 1);
                top = base;
                carry = 1;
              }
            if (fast_ok &&
                !validate_raw_break_chain(work, c->source_offset,
                                          ___FP_STK(logical_past, -___BREAK_FRAME_NEXT),
                                          &actual_words, &max_stack_words, &fast_frames))
              fast_ok = 0;
          }
          if (!fast_ok)
            break;
          total_stack_words += round->resume[i].source_words;
          if (round->resume[i].source_words + ___FRAME_EXTRA_SLOTS + 2 > max_stack_words)
            max_stack_words = round->resume[i].source_words + ___FRAME_EXTRA_SLOTS + 2;
        }
      if (fast_ok && max_stack_words < capacity)
        {
          ___SIZE_TS upper_small = actual_words;
          if (total_stack_words <= ___CAST(___SIZE_TS, ___MAX_FIX) / 2 &&
              census_checked_add(&upper_small, 2 * total_stack_words) &&
              total_secs <= 1024 &&
              ___gc_copy_section_bound(w, upper_small, max_stack_words, 0,
                                       capacity, ___MSECTION_CHUNK, &k_upper))
            {
              int admit = 0;
              if (g->is_minor)
                {
                  int nm = vm->mem.nb_msections_mature_;
                  int need_upper = nm + 2 * n + k_upper;
                  if (need_upper <= the_msections->nb_sections + w ||
                      actual_words >= (half_words * 2))
                    {
                      g->fast_minor_pre_nb = the_msections->nb_sections;
                      admit = 1;
                    }
                }
              else
                {
                  int want_yh = g->segregate_mature ? n : 0;
                  int spare = vm->mem.msection_spare_count_;
                  int pool_budget = the_msections->nb_sections;
                  int pct_headroom = (the_msections->nb_sections >> 2) + 2;
                  if (spare > 0)
                    pool_budget = (spare <= INT_MAX - pool_budget)
                                    ? (pool_budget + spare)
                                    : INT_MAX;
                  if (pct_headroom > 0)
                    pool_budget = (pct_headroom <= INT_MAX - pool_budget)
                                    ? (pool_budget + pct_headroom)
                                    : INT_MAX;
                  if (w > 0 && w <= (INT_MAX - pool_budget) / 3)
                    pool_budget += 3 * w;
                  else
                    pool_budget = INT_MAX;
                  /* Admit multi-worker Major GC directly to parallel copying
                   * when the heap has a non-trivial mature generation (>= 4
                   * mature sections and >= max(16, 2*w) halves of usage so
                   * small transient heaps still benefit from adaptive worker
                   * shrinking) and the live section pool plus retained spares
                   * and parametric headroom (S/4 + 3*w + 2) covers the bound. */
                  {
                    ___SIZE_TS min_halves =
                      ((___SIZE_TS)(2 * w) > (___SIZE_TS)16)
                        ? (___SIZE_TS)(2 * w)
                        : (___SIZE_TS)16;
                    if (vm->mem.nb_msections_mature_ >= 4 &&
                        actual_words >= (half_words * min_halves) &&
                        ___conc_major_fast_admit(n, want_yh, k_upper, pool_budget, 1, 1))
                      admit = 1;
#if !defined(___GAMBIT_DEV_RESTORE_PROBE) && !defined(___GC_SLOT_TEST_FROZEN) && !defined(___GC_COPY_CONTROL_ACTIVE)
                    else if (k_upper >= 0 && n <= (INT_MAX - k_upper) / 2)
                      {
                        int tw = w;
                        int k_tw = k_upper;
                        if (___WORD_LOAD_ACQUIRE(&g->requested_workers) == 0 &&
                            w > 1 && g->worker_proc[0] == g->coordinator_id)
                          {
                            ___SIZE_TS half_cap = capacity >> 1;
                            int min_req = 1;
                            int wi;
                            for (wi = w - 1; wi >= 1; wi--)
                              {
                                int pid = g->worker_proc[wi];
                                if (pid < 0 || pid >= n ||
                                    restore_loan_words(round->resume[pid].source_words) < ___MSECTION_FUDGE + 2)
                                  {
                                    min_req = wi + 1;
                                    break;
                                  }
                              }
                            tw = ___conc_major_fast_target_w(
                              w,
                              ___CAST(uint64_t, upper_small),
                              ___CAST(uint64_t, occupied_words_still > 0 ? occupied_words_still : 0),
                              ___CAST(uint64_t, half_cap > 0 ? half_cap : 1),
                              min_req);
                            if (tw < w)
                              {
                                if (!___gc_copy_section_bound(tw, upper_small, max_stack_words, 0,
                                                              capacity, ___MSECTION_CHUNK, &k_tw))
                                  k_tw = -1;
                              }
                          }
                        if (___conc_major_fast_admit(n, want_yh, k_tw, pool_budget, 1, 1))
                          {
                            if (tw < w)
                              {
                                int wi;
                                for (wi = tw; wi < w; wi++)
                                  {
                                    int pid = g->worker_proc[wi];
                                    if (pid >= 0 && pid < g->slot_capacity)
                                      g->proc_worker[pid] = -1;
                                    g->worker_proc[wi] = 0;
                                  }
                                g->worker_count = tw;
                                if (g->promo_tail_count > tw)
                                  g->promo_tail_count = tw;
                                for (wi = 0; wi < n; wi++)
                                  {
                                    ___root_member *m = &round->members[wi];
                                    ___processor_state exec = ___PSTATE_FROM_PROCESSOR_ID(
                                      g->worker_proc[wi % tw], vm);
                                    m->global_task.executor = exec;
                                    m->stack_task.executor = exec;
                                    m->bank_task.executor = exec;
                                    ___RC_LOCK(m->rc);
                                    m->rc->task.executor = exec;
                                    ___RC_UNLOCK(m->rc);
                                  }
                                w = tw;
                              }
                            k_upper = k_tw;
                            admit = 1;
                          }
                      }
#endif
                  }
                }
              if (admit)
                {
                  c->source_words = upper_small;
                  c->destination_words = upper_small;
                  c->frames = fast_frames;
                  c->small_words = upper_small;
                  c->small_max = max_stack_words;
                  c->large_count = 0;
                  k = k_upper;
                  goto fast_minor_admitted;
                }
            }
        }
    }

  if (g->is_minor) {
    if (g->evac_selective && vm->mem.mature_tail_ != 0) {
      for(section=the_msections->head;section;section=section->next) {
        if (section->gc_evacuating)
          memset(section->base+___MSECTION_SIZE,0,___msection_scan_words(___MSECTION_SIZE)*___WS);
        if (section==g->old_mature_tail) break;
      }
    }
    for(section=g->young_head;section;section=section->next) {
      memset(section->base+___MSECTION_SIZE,0,___msection_scan_words(___MSECTION_SIZE)*___WS);
      if(section==alloc_msection) break;
    }
    if (g->has_young_still) {
      for(i=0;i<n;i++) {
        ___WORD *base=___CAST(___WORD*,round->members[i].owner->mem.young_still_objs_);
        while(base) {base[___STILL_MARK]=0;base=___CAST(___WORD*,base[___STILL_LINK]);}
      }
    }
  } else {
    for(section=the_msections->head;section;section=section->next)
      memset(section->base+___MSECTION_SIZE,0,___msection_scan_words(___MSECTION_SIZE)*___WS);
    for(i=0;i<n;i++) {
      ___WORD *base=___CAST(___WORD*,round->members[i].owner->mem.still_objs_);
      while(base) {base[___STILL_MARK]=0;base=___CAST(___WORD*,base[___STILL_LINK]);}
      base=___CAST(___WORD*,round->members[i].owner->mem.young_still_objs_);
      while(base) {base[___STILL_MARK]=0;base=___CAST(___WORD*,base[___STILL_LINK]);}
    }
  }

  work->sec_cache_epoch_=0;work->sec_cache_nb_sections_=-1;
  work->census_section_=0;work->census_epoch_=0;
  work->mature_skip_bases_[0]=0;work->mature_skip_bases_[1]=0;work->mature_skip_bases_[2]=0;work->mature_skip_bases_[3]=0;work->mature_skip_epoch_=0;
  work->census=c;ps->collector=work;work->traverse_weak_refs_=1;
  mark_vm_scmobj(work, vm);mark_symkey_tables(___PSP ___GSTATE);
  for(i=0;i<n && !c->failed;i++) {
    ___root_member *m=&round->members[i];___rc_header *h;___WORD *base;
    ___RC_LOCK(m->rc);
    for(h=m->rc->head.next;h!=&m->rc->head;h=h->next) {
      census_array(work,&h->data,1);
      census_array(work,___CAST(___SCMOBJ*,h+1),h->root_count);
    }
    ___RC_UNLOCK(m->rc);
    mark_global_variables(___PSP &m->globals);
    mark_registers(work, m->context);mark_saved(work, m->context);
    mark_type_cache(work, m->context);mark_processor_scmobj(work, m->context);
    census_continuation(work,m,&round->resume[i],c->source_offset);
    if (!g->is_minor) {
      base=___CAST(___WORD*,m->owner->mem.still_objs_);
      while(base) {
        if(base[___STILL_REFCOUNT]!=0) {___WORD value=___SUBTYPED_FROM_BODY(base+___STILL_BODY);census_array(work,&value,1);}
        base=___CAST(___WORD*,base[___STILL_LINK]);
      }
    }
    if (!g->is_minor || g->has_young_still) {
      base=___CAST(___WORD*,m->owner->mem.young_still_objs_);
      while(base) {
        if(base[___STILL_REFCOUNT]!=0) {___WORD value=___SUBTYPED_FROM_BODY(base+___STILL_BODY);census_array(work,&value,1);}
        base=___CAST(___WORD*,base[___STILL_LINK]);
      }
    }
    { ___WORD lists[2]={m->owner->mem.executable_wills_,m->owner->mem.nonexecutable_wills_};int j;
      for(j=0;j<2;j++) {___WORD list=lists[j];while(___UNTAG(list)!=0 && !c->failed) {
        ___WORD value=___SUBTYPED_FROM_START(___UNTAG(list));
        list=___BODY0(value)[___WILL_NEXT];census_array(work,&value,1);
      }}
    }
  }
  if (g->is_minor && !c->failed)
    scan_remembered_set(work);
  census_drain(work);work->census=0;ps->collector=0;
  if(c->failed)goto refuse;

  /* Slice 3A-1 O(live) Adaptive GC Copy Worker Sizing (verified in
   * slice3a_dynamic_vm_domains_v2.qnt, Slice3ADynamicDomainsRefinement.lean,
   * and slice3a_dynamic_domains_pso.c):
   * When requested_workers == 0 (automatic mode), size active copy workers
   * proportionally to live work so idle P-core VMs allocate O(1) mature
   * sections instead of P nearly-empty 1 MiB sections, while heavy workloads
   * and parallel remark/evacuation rounds use 100% of active cores. */
  if (___WORD_LOAD_ACQUIRE(&g->requested_workers) == 0 && w > 1 &&
      g->worker_proc[0] == g->coordinator_id)
    {
      ___SIZE_TS half_cap = capacity >> 1;
      ___SIZE_TS copy_demand =
        1 + ((half_cap > 0) ? (c->small_words / half_cap) : 0) + c->large_count;
      ___SIZE_TS parallel_demand = 0;
      ___SIZE_TS demand = copy_demand;
      int target_w;
      if (g->is_minor)
        {
          if (g->evac_selective || g->major_action != 0 || g->card_overflow)
            parallel_demand = ___CAST(___SIZE_TS, vm->mem.nb_msections_mature_);
          else
            {
              if (g->hint_count >= 16)
                parallel_demand = ___CAST(___SIZE_TS, g->hint_count / 16);
              if (g->still_task_count > 1 &&
                  ___CAST(___SIZE_TS, g->still_task_count) > parallel_demand)
                parallel_demand = ___CAST(___SIZE_TS, g->still_task_count);
            }
        }
      else if (occupied_words_still > 0 && half_cap > 0)
        {
          parallel_demand = 1 + (occupied_words_still / half_cap);
        }
      if (parallel_demand > demand)
        demand = parallel_demand;
      if (g->promo_tail_count > 0 && ___CAST(___SIZE_TS, g->promo_tail_count) > demand)
        demand = ___CAST(___SIZE_TS, g->promo_tail_count);
      target_w = (demand >= ___CAST(___SIZE_TS, w))
                 ? w
                 : (demand < 1 ? 1 : ___CAST(int, demand));
      /* Never demote a processor whose continuation requires worker-backed
       * restoration instead of stack-section loan fallback. */
      for (i = w - 1; i >= target_w; i--)
        {
          int pid = g->worker_proc[i];
          if (pid < 0 || pid >= n ||
              restore_loan_words(round->resume[pid].source_words) < ___MSECTION_FUDGE + 2)
            {
              target_w = i + 1;
              break;
            }
        }
      if (target_w >= 1 && target_w < w)
        {
          for (i = target_w; i < w; i++)
            {
              int pid = g->worker_proc[i];
              if (pid >= 0 && pid < g->slot_capacity)
                g->proc_worker[pid] = -1;
              g->worker_proc[i] = 0;
            }
          g->worker_count = target_w;
          if (g->promo_tail_count > target_w)
            g->promo_tail_count = target_w;
          for (i = 0; i < n; i++)
            {
              ___root_member *m = &round->members[i];
              ___processor_state exec = ___PSTATE_FROM_PROCESSOR_ID(
                g->worker_proc[i % target_w], vm);
              m->global_task.executor = exec;
              m->stack_task.executor = exec;
              m->bank_task.executor = exec;
              ___RC_LOCK(m->rc);
              m->rc->task.executor = exec;
              ___RC_UNLOCK(m->rc);
            }
          w = target_w;
        }
    }

  /* Threshold markers each charge at least MSECTION_CHUNK successful words.
   * Large requests are isolated events, not part of the small no-fit bound. */
  if(!___gc_copy_section_bound(w,c->small_words,c->small_max,c->large_count,
       capacity,___MSECTION_CHUNK,&k))goto refuse;

 fast_minor_admitted:
  /* Verify resume grants and stack extents before assigning destination roles. */
  for(i=0;i<n;i++) {
    ___gc_resume_space *r=&round->resume[i];
    ___root_member *m=&round->members[i];
    ___execution_context *context=m->context;
    ___WORD *fp, *brk, *half_base, *half_past, *cell;
    ___SIZE_TS length=0;
    section_claim *claim;
    if(m->owner==0 || !context || r->source_section==0 ||
       r->source_section!=m->owner->mem.stack_msection_ ||
       r->owner!=m->owner || r->context!=context ||
       r->source_half!=c->source_offset)goto refuse;
    fp=context->fp;brk=context->stack_break;
    if(r->source_fp!=fp || r->source_break!=brk)goto refuse;
    half_base=r->source_section->base+r->source_half;
    half_past=half_base+(___MSECTION_SIZE>>1);
    cell=___gc_stack_first_read_cell(fp);
    claim=section_claim_at(r->source_section,r->source_half);
    if(claim->stack_state!=STACK_ACTIVE || claim->stack_owner!=m->owner ||
       !___gc_stack_span_words(half_base,half_past,fp,brk,
          ___FIRST_BREAK_FRAME_SPACE,&length) ||
       length!=r->source_words ||
       !___gc_stack_cell_inside(fp,length,cell) ||
       length>(___MSECTION_SIZE>>1)-___MSECTION_FUDGE ||
       (g->proc_worker[i]<0 && restore_loan_words(length)<___MSECTION_FUDGE+2))goto refuse;
  }

  /* Under a tight explicit max_heap, parallel GC workers each reserve an open
   * destination section (w buffers), which can exhaust a tight cap even when
   * single-worker compaction fits cleanly. When requested_workers is not pinned,
   * demote to serial compaction on the coordinator before the round barrier. */
  if (!g->is_minor && w > 1 &&
      ___GSTATE->setup_params.max_heap > 0 &&
      ___WORD_LOAD_ACQUIRE(&g->requested_workers) == 0 &&
      g->worker_proc[0] == g->coordinator_id &&
      the_msections != 0)
    {
      ___SIZE_TS cap = ___GSTATE->setup_params.max_heap >> ___LWS;
      ___SIZE_TS still = occupied_words_still;
      ___SIZE_TS cap_secs = (still >= 0 && still <= cap)
        ? ((cap - still) / ___MSECTION_SIZE) : 0;
      int avail_secs = the_msections->nb_sections;
      if ((___SIZE_TS)avail_secs < cap_secs)
        avail_secs = (int)cap_secs;
      if (n + k + 2 > avail_secs)
        {
          int coord_id = g->coordinator_id;
          int k1 = 0;
          int loans_ok = (coord_id >= 0 && coord_id < n);
          for (i = 0; i < n && loans_ok; i++)
            if (i != coord_id &&
                restore_loan_words(round->resume[i].source_words) < ___MSECTION_FUDGE + 2)
              loans_ok = 0;
          if (loans_ok &&
              ___gc_copy_section_bound(1, c->small_words, c->small_max,
                                       c->large_count, capacity,
                                       ___MSECTION_CHUNK, &k1) &&
              k1 < k)
            {
              for (i = 1; i < w; i++)
                {
                  int pid = g->worker_proc[i];
                  if (pid >= 0 && pid < g->slot_capacity)
                    g->proc_worker[pid] = -1;
                  g->worker_proc[i] = 0;
                }
              g->worker_count = 1;
              if (g->promo_tail_count > 1)
                g->promo_tail_count = 1;
              for (i = 0; i < n; i++)
                {
                  ___root_member *m = &round->members[i];
                  m->global_task.executor = ps;
                  m->stack_task.executor = ps;
                  m->bank_task.executor = ps;
                  ___RC_LOCK(m->rc);
                  m->rc->task.executor = ps;
                  ___RC_UNLOCK(m->rc);
                }
              w = 1;
              k = k1;
            }
        }
    }

  /* Reserve sections according to round mode: Minor GC, segregated Major GC,
   * or classic non-segregated Major GC. */
  {
    int nm = g->is_minor ? vm->mem.nb_msections_mature_ : 0;
    int want_young_heaps = (g->is_minor || g->segregate_mature) ? n : 0;
    int compat = 0;
    int need_compat;
    int need;
    ___msection *old_tail;

    for (section = g->is_minor ? g->young_head : the_msections->head;
         section != 0;
         section = section->next)
      if (section->gc_src_offset == c->source_offset)
        compat++;

    if (n < 0 || k < 0 || nm < 0 || k > INT_MAX - nm - n - want_young_heaps)
      goto refuse;

    if (!g->is_minor && want_young_heaps > 0 && ___GSTATE->setup_params.max_heap > 0)
      {
        ___SIZE_TS cap_secs =
          (___GSTATE->setup_params.max_heap >> ___LWS) / ___MSECTION_SIZE;
        if (___CAST(___SIZE_TS, k + 2 * n + 2) > cap_secs)
          {
            if (the_msections != 0 && compat == the_msections->nb_sections)
              {
                g->segregate_mature = 0;
                want_young_heaps = 0;
              }
            else
              {
                int loans_ok = 1;
                for (i = 0; i < n; i++)
                  if (restore_loan_words(round->resume[i].source_words) < ___MSECTION_FUDGE + 2)
                    loans_ok = 0;
                if (loans_ok)
                  want_young_heaps = 0;
              }
          }
      }

    need_compat = n + want_young_heaps;
    need = nm + need_compat + k;
    if (compat < need_compat && the_msections != 0)
      {
        int extra = need_compat - compat;
        if (extra <= INT_MAX - the_msections->nb_sections &&
            the_msections->nb_sections + extra > need)
          need = the_msections->nb_sections + extra;
      }

    if (the_msections == 0 || the_msections->nb_sections < need || compat < need_compat)
      {
        ___SIZE_TS max_heap = ___GSTATE->setup_params.max_heap;
        old_tail = the_msections ? the_msections->tail : 0;
        if (need > 0 && max_heap == 0)
          adjust_msections_ex(vm, &the_msections, need, 1);
        else if (need > 0)
          {
            ___SIZE_TS cap = max_heap >> ___LWS;
            ___SIZE_TS still = occupied_words_still;
            if (still >= 0 && still <= cap &&
                (___SIZE_TS)need <= (cap - still) / ___MSECTION_SIZE)
              adjust_msections_ex(vm, &the_msections, need, 1);
          }
        if (the_msections != 0)
          {
            ___msection *s = old_tail ? old_tail->next : the_msections->head;
            while (s != 0)
              {
                s->gc_src_offset = c->source_offset;
                s->gc_dest_offset = 0;
                s->gc_dest_words = 0;
                s->gc_is_dest = 0;
                s->gc_role = 0;
                compat++;
                s = s->next;
              }
            if (g->young_head == 0)
              g->young_head = g->old_mature_tail ? g->old_mature_tail->next : the_msections->head;
          }
      }

    if (g->is_minor &&
        (the_msections == 0 || the_msections->nb_sections < need || compat < need_compat))
      {
        /* Tight max_heap prevented Minor GC; transparently retry as Major GC. */
        downgrade_minor_to_major(ps);
        goto retry_major;
      }

    if (!g->is_minor && want_young_heaps > 0 &&
        (the_msections == 0 || the_msections->nb_sections < need || compat < need_compat))
      {
        /* Tight max_heap in Major GC: drop dedicated young heap sections and
         * use stack-section loan fallback (or classic mode if no mature exists). */
        int loans_ok = 1;
        for (i = 0; i < n; i++)
          if (restore_loan_words(round->resume[i].source_words) < ___MSECTION_FUDGE + 2)
            loans_ok = 0;
        if (loans_ok)
          {
            want_young_heaps = 0;
            need_compat = n;
            need = n + k;
          }
        else if (vm->mem.nb_msections_mature_ == 0)
          {
            g->segregate_mature = 0;
            want_young_heaps = 0;
            need_compat = n;
            need = n + k;
          }
        if (the_msections == 0 || the_msections->nb_sections < need || compat < need_compat)
          {
            ___SIZE_TS max_heap = ___GSTATE->setup_params.max_heap;
            old_tail = the_msections ? the_msections->tail : 0;
            if (need > 0 && max_heap > 0)
              {
                ___SIZE_TS cap = max_heap >> ___LWS;
                ___SIZE_TS still = occupied_words_still;
                if (still >= 0 && still <= cap &&
                    (___SIZE_TS)need <= (cap - still) / ___MSECTION_SIZE)
                  adjust_msections(&the_msections, need);
              }
            if (the_msections != 0)
              {
                ___msection *s = old_tail ? old_tail->next : the_msections->head;
                while (s != 0)
                  {
                    s->gc_src_offset = c->source_offset;
                    s->gc_dest_offset = 0;
                    s->gc_dest_words = 0;
                    s->gc_is_dest = 0;
                    s->gc_role = 0;
                    compat++;
                    s = s->next;
                  }
              }
          }
        if (the_msections == 0 || the_msections->nb_sections < need || compat < need_compat)
          goto refuse;
      }
    else if (the_msections == 0 || !___gc_copy_plan_fits(n, k, the_msections->nb_sections))
      goto refuse;

    /* Assign stack sections (gc_role = 1) from compatible sections. */
    section = g->is_minor ? g->young_head : the_msections->head;
    for (i = 0; i < n; i++)
      {
        ___gc_resume_space *r = &round->resume[i];
        ___root_member *m = &round->members[i];
        while (section != 0 && (section->gc_role != 0 || section->gc_src_offset != c->source_offset))
          section = section->next;
        if (!section) goto refuse;
        section->gc_role = 1;
        r->stack_section = section;
        r->context = m->context;
        r->owner = m->owner;
        r->epoch = round->epoch;
        r->accepted = r->restored = r->loan_used = r->copy_admitted = 0;
        section = section->next;
      }

    /* Assign dedicated fresh young heap sections (gc_role = 2) when segregated. */
    for (i = 0; i < n; i++)
      g->young_heap_secs[i] = 0;
    if (want_young_heaps > 0)
      {
        for (i = 0; i < n; i++)
          {
            while (section != 0 && (section->gc_role != 0 || section->gc_src_offset != c->source_offset))
              section = section->next;
            if (!section) goto refuse;
            section->gc_role = 2;
            g->young_heap_secs[i] = section;
            section = section->next;
          }
      }

    /* Reserve k copy-destination sections (gc_role == 0). */
    section = next_copy_plan_section(g->is_minor ? g->young_head : the_msections->head);
    g->copy_first = section;
    g->copy_cursor = section;
    for (i = 0; i < k; i++)
      {
        if (!section) goto refuse;
        section = next_copy_plan_section(section->next);
      }
    g->copy_past = section;
  }

  g->planned_copy_sections=(int)k;
  g->issued_copy_sections=w - g->promo_tail_count;
  g->large_sections=0;
  g->source_words=c->source_words;g->source_sections=nb_msections_assigned;
  g->destination_offset=(___MSECTION_SIZE>>1)-c->source_offset;
  c->count=c->next=0;c->state=___GC_PLAN_ACCEPTED;
  {
    ___SIZE_T retain_bytes =
      (___GSTATE->setup_params.max_heap == 0)
        ? (___CENSUS_QUEUE_RETAIN_MAX_BYTES * 4u)
        : ___CENSUS_QUEUE_RETAIN_MAX_BYTES;
    if(c->queue && !c->replacement && !c->retired &&
       c->capacity > (retain_bytes / sizeof(*c->queue))) {
      census_queue_free(c->queue, c->capacity);
      c->queue=0; c->capacity=0;
    }
  }
  return 1;
 refuse:
  work->census=0;ps->collector=0;c->count=c->next=0;c->state=___GC_PLAN_REFUSED;
  {
    ___SIZE_T retain_bytes =
      (___GSTATE->setup_params.max_heap == 0)
        ? (___CENSUS_QUEUE_RETAIN_MAX_BYTES * 4u)
        : ___CENSUS_QUEUE_RETAIN_MAX_BYTES;
    if(c->queue && !c->replacement && !c->retired &&
       c->capacity > (retain_bytes / sizeof(*c->queue))) {
      census_queue_free(c->queue, c->capacity);
      c->queue=0; c->capacity=0;
    }
  }
  return 2;
}
