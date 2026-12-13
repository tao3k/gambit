#line 3627 ___MEM_SOURCE_FILE
/*---------------------------------------------------------------------------*/

/* State transitions belong to an object identity, not to the worker/chunk
 * currently carrying it. A duplicate queue/frontier task transfers no new
 * authority to mutate fields. Its first scanner remains active until DONE.
 * READY excludes payload-initialization debt; first-field Tail remains owned
 * by the copying worker and is never executed by scan. */
#define GC_SCAN_UNPUBLISHED 0
#define GC_SCAN_READY       1
#define GC_SCAN_OWNED       2
#define GC_SCAN_DONE        3

static inline int change_object_scan_state_at_ex
   (int single_worker, ___WORD *cell, int shift, ___WORD mask,
    int from, int to)
{
  ___WORD old, updated;
  int state;
  if (single_worker)
    {
      old=*cell;
      state=(___CAST(___UWORD,old) >> shift) & 3;
      if (state!=from) return state;
      *cell=(old & ~mask) |
        ___CAST(___WORD,___CAST(___UWORD,to) << shift);
      return from;
    }
#ifndef ___SINGLE_THREADED_VMS
  /* Single-instruction monotonic bit-OR state transitions on packed scan-state
   * words avoid CAS retry loops while preserving exact contract checks and
   * idempotent duplicate-scan detection for leaf objects. */
  if (from == GC_SCAN_UNPUBLISHED && to == GC_SCAN_READY)
    {
      ___WORD prev = ___WORD_FETCH_OR_RELEASE(
        cell, ___CAST(___WORD, ___CAST(___UWORD, GC_SCAN_READY) << shift));
      return (___CAST(___UWORD, prev) >> shift) & 3;
    }
  if (from == GC_SCAN_OWNED && to == GC_SCAN_DONE)
    {
      ___WORD prev = ___WORD_FETCH_OR_RELEASE(
        cell, ___CAST(___WORD, ___CAST(___UWORD, 1) << shift));
      return (___CAST(___UWORD, prev) >> shift) & 3;
    }
  if (from == GC_SCAN_READY && to == GC_SCAN_DONE)
    {
      ___WORD prev = ___WORD_FETCH_OR_ACQ_REL(
        cell, ___CAST(___WORD, ___CAST(___UWORD, 2) << shift));
      return (___CAST(___UWORD, prev) >> shift) & 3;
    }
#endif
  old = ___WORD_LOAD_ACQUIRE(cell);
  for (;;)
    {
      ___WORD found;
      state = (___CAST(___UWORD,old) >> shift) & 3;
      if (state != from)
        return state;
      updated=(old & ~mask) |
        ___CAST(___WORD,___CAST(___UWORD,to) << shift);
      found = ___COMPARE_AND_SWAP_WORD(cell,old,updated);
      if (found == old)
        return from;
      old = found;
    }
}

static inline int change_object_scan_state_at
   (___collector_worker *work, ___WORD *cell, int shift, ___WORD mask,
    int from, int to)
{
  return change_object_scan_state_at_ex(
    ___COLLECTION(work->vm).worker_count <= 1, cell, shift, mask, from, to);
}

static inline ___WORD *locate_object_scan_cell_ex
   (___collector_worker *work, ___WORD *header, ___SIZE_TS epoch, int *shift_out, ___WORD *mask_out)
{
  ___processor_state ___ps = work->carrier;
  ___msection *section;
  ___PTRDIFF_T pos;
  if (__builtin_expect(
        work->scan_state_section_ && work->scan_state_epoch_==epoch &&
        header>=work->scan_state_base_+work->scan_state_offset_ &&
        header<work->scan_state_base_+work->scan_state_offset_+(___MSECTION_SIZE>>1), 1))
    {
      section=work->scan_state_section_;
      pos=header-(work->scan_state_base_+work->scan_state_offset_);
    }
  else
    {
      ___SIZE_TS sdest;
      section = ___gc_find_msection_cached(work, the_msections, header);
#if defined(__ATOMIC_ACQUIRE)
      if (!section || !__atomic_load_n(&section->gc_is_dest, __ATOMIC_ACQUIRE)) goto outside;
#else
      if (!section || !section->gc_is_dest) goto outside;
#endif
      sdest = section->gc_dest_offset;
      pos=header-section->base-sdest;
      if (pos < 0 || pos >= (___MSECTION_SIZE>>1)) goto outside;
      work->scan_state_section_=section;
      work->scan_state_base_=section->base;
      work->scan_state_offset_=sdest;
      work->scan_state_epoch_=epoch;
    }
  {
    int shift = 2*(int)(pos & ((___WORD_WIDTH/2)-1));
    *shift_out = shift;
    *mask_out = ___CAST(___WORD,___CAST(___UWORD,3) << shift);
    return section->base + ___MSECTION_SIZE + (pos / (___WORD_WIDTH/2));
  }
 outside:
  {
    static char *msgs[] = { "GC scan identity outside destination", NULL };
    ___fatal_error (msgs);
  }
  return 0;
}

static inline ___WORD *locate_object_scan_cell
   (___collector_worker *work, ___WORD *header, int *shift_out, ___WORD *mask_out)
{
  return locate_object_scan_cell_ex(
    work, header, ___COLLECTION(work->vm).epoch, shift_out, mask_out);
}

static inline int change_object_scan_state
   (___collector_worker *work, ___WORD *header, int from, int to)
{
  int shift;
  ___WORD mask;
  ___WORD *cell = locate_object_scan_cell(work, header, &shift, &mask);
  return change_object_scan_state_at(work, cell, shift, mask, from, to);
}


static inline void publish_arena_object_scan_ex
   (___msection *sec, int single_worker, ___WORD *header)
{
  ___PTRDIFF_T pos = header - (sec->base + sec->gc_dest_offset);
  if (__builtin_expect(pos < 0 || pos >= (___MSECTION_SIZE >> 1), 0))
    {
      static char *msgs[] = { "GC scan identity outside destination", NULL };
      ___fatal_error (msgs);
    }
  {
    int shift = 2 * (int)(pos & ((___WORD_WIDTH / 2) - 1));
    ___WORD mask = ___CAST(___WORD, ___CAST(___UWORD, 3) << shift);
    ___WORD *cell = sec->base + ___MSECTION_SIZE + (pos / (___WORD_WIDTH / 2));
    if (__builtin_expect(
          change_object_scan_state_at_ex(single_worker, cell, shift, mask,
                                         GC_SCAN_UNPUBLISHED, GC_SCAN_READY)
          != GC_SCAN_UNPUBLISHED, 0))
      {
        static char *msgs[] = { "GC object initialized more than once", NULL };
        ___fatal_error (msgs);
      }
  }
}

static inline void publish_object_scan_ex
   (___collector_worker *work, int single_worker, ___WORD *header)
{
  int shift;
  ___WORD mask;
  ___WORD *cell = locate_object_scan_cell(work, header, &shift, &mask);
  if (__builtin_expect(
        change_object_scan_state_at_ex(single_worker, cell, shift, mask,
                                       GC_SCAN_UNPUBLISHED, GC_SCAN_READY)
        != GC_SCAN_UNPUBLISHED, 0))
    {
      static char *msgs[] = { "GC object initialized more than once", NULL };
      ___fatal_error (msgs);
    }
}

static inline void publish_object_scan
   (___collector_worker *work, ___WORD *header)
{
  publish_object_scan_ex(work, ___COLLECTION(work->vm).worker_count <= 1, header);
}


___HIDDEN ___msection *require_fromspace_copy_source
   ___P((___collector_worker *work, ___WORD *cell, ___WORD *body),
        (work, cell, body)
___collector_worker *work;
___WORD *cell;
___WORD *body;)
{
  ___processor_state ___ps = work->carrier;
  ___virtual_machine_state vms = work->vm;
  ___WORD *header = body-1;
  ___SIZE_TS epoch = ___COLLECTION(vms).epoch;
  if (__builtin_expect(
        work->census_section_ && work->census_epoch_ == epoch, 1))
    {
      ___UWORD address = ___CAST(___UWORD, header);
      ___UWORD sbase = ___CAST(___UWORD, work->census_base_ + work->census_offset_);
      if (__builtin_expect(address >= sbase && address - sbase < (___MSECTION_SIZE>>1) * ___WS, 1))
        return work->census_section_;
    }
  {
    ___msection *section = ___gc_find_msection_cached(work, the_msections, header);
    if (section != 0 &&
        (!___COLLECTION(vms).is_minor ||
         section->region_age != ___GC_REGION_MATURE ||
         section->gc_evacuating))
      {
        ___SIZE_TS source_off = section->gc_src_offset;
        ___UWORD address = ___CAST(___UWORD,header);
        ___UWORD base = ___CAST(___UWORD,section->base);
        ___SIZE_TS pos = (address-base)/___WS;
        if (pos >= source_off && pos < source_off + (___MSECTION_SIZE>>1))
          {
            work->census_section_ = section;
            work->census_base_ = section->base;
            work->census_offset_ = source_off;
            work->census_epoch_ = epoch;
            return section;
          }
      }
  }
  /* Recopying tospace invalidates any source-size capacity bound. Do not
   * silently skip a repeated cell or enlarge the heap. Retain coordinates
   * at the ordinary fatal boundary. This per-attempt lookup is a deliberate
   * qualification cost, not a claimed fast-path optimization. */
  MISC_MEM_LOCK();
  if (___COLLECTION(vms).invalid_copy_worker < 0)
    {
      ___COLLECTION(vms).invalid_copy_cell = cell;
      ___COLLECTION(vms).invalid_copy_body = body;
      ___COLLECTION(vms).invalid_copy_worker = work->id;
    }
  MISC_MEM_UNLOCK();
  {
    static char *msgs[] = { "GC copy source is not in frozen fromspace", NULL };
    ___fatal_error (msgs);
  }
  return 0;
}


/* Frame roots, stack-to-heap construction and structural links share one
 * access domain. The queue gate is never held while entering this domain.
 * READY publishes raw payload, not permission to race a link constructor. */
static inline void acquire_frame_access
   (___collector_worker *work)
{
#ifndef ___SINGLE_THREADED_VMS
  ___virtual_machine_state vms = work->vm;
  if (___COLLECTION(vms).worker_count > 1)
    {
      int spins = 0;
      for (;;)
        {
          while (___WORD_LOAD_RELAXED(&___COLLECTION(vms).frame_gate) != 0)
            {
              if (spins < 64) { ___CPU_RELAX(); spins++; }
              else { ___THREAD_YIELD(); spins = 0; }
            }
          if (___COMPARE_AND_SWAP_WORD(&___COLLECTION(vms).frame_gate, 0, 1) == 0)
            break;
        }
    }
#endif
  work->frame_accesses_++;
}

static inline void release_frame_access
   (___collector_worker *work)
{
#ifndef ___SINGLE_THREADED_VMS
  ___virtual_machine_state vms = work->vm;
  if (___COLLECTION(vms).worker_count > 1)
    ___FETCH_AND_CLEAR_WORD(&___COLLECTION(vms).frame_gate);
#endif
}

typedef struct ___copy_reservation_struct
  {
    ___WORD *begin;
    ___WORD *header;
    ___WORD *past;
    ___SIZE_TS words;
  } ___copy_reservation;

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold, noreturn)) void gc_copy_fatal_cold(const char *msg)
#else
___HIDDEN void gc_copy_fatal_cold(const char *msg)
#endif
{
  char *msgs[2];
  msgs[0] = ___CAST(char*, msg);
  msgs[1] = NULL;
  ___fatal_error(msgs);
#if defined(__GNUC__) && !defined(CBMC)
  __builtin_unreachable();
#endif
}

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) ___WORD *reserve_copy_refill_slow
   (___collector_worker *work, ___WORD *alloc, ___SIZE_TS required)
#else
___HIDDEN ___WORD *reserve_copy_refill_slow
   (___collector_worker *work, ___WORD *alloc, ___SIZE_TS required)
#endif
{
  if (required > (___MSECTION_SIZE>>1)-3)
    fatal_heap_overflow(); /* no section can satisfy this request */
  while ((required>(___MSECTION_SIZE>>1)-___MSECTION_FUDGE-3 && !work->arena.large) ||
         alloc > work->arena.limit || work->arena.limit-alloc < required)
    {
      work->arena.cursor = alloc;
      end_heap_chunk(work);
      refill_worker_arena(work);
      alloc = work->arena.cursor;
    }
  return alloc;
}

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) void commit_copy_census_exceeded_cold(void)
#else
___HIDDEN void commit_copy_census_exceeded_cold(void)
#endif
{
  rc_contract_error("Unique copy charge exceeds the frozen census");
}

static inline void prepare_copy_request
  (___collector_worker *work, ___msection *section, ___WORD *source,
   ___SIZE_TS source_words, ___SIZE_TS body_words, int align8, int frame)
{
  ___gc_copy_request *r = &work->copy_request;
  ___UWORD first = ___CAST(___UWORD,source);
  ___UWORD base = ___CAST(___UWORD,section->base + section->gc_src_offset);
  ___SIZE_TS half = ___MSECTION_SIZE>>1;
  ___SIZE_TS destination;
  ___SIZE_TS epoch = work->round_epoch_ ? work->round_epoch_ : ___COLLECTION(work->vm).epoch;
  if (__builtin_expect(body_words < 0 || body_words > half-4, 0))
    gc_copy_fatal_cold("GC copy body exceeds physical section");
  destination = body_words+1;
#if ___WS == 4
  if (align8) destination++;
#else
  (void)align8;
#endif
  /* copy_request belongs exclusively to this worker during collection. */
  if (__builtin_expect(r->state != 0 || source_words <= 0 ||
      body_words < 0 || source_words > half || first < base ||
      first-base > (half-source_words)*___WS ||
      (first-base)%___WS != 0 || destination > source_words+(frame ? 0 : 1), 0))
    gc_copy_fatal_cold("GC copy request lacks bounded source interval");
  r->source_section = section;
  r->source_begin = source;
  r->source_words = source_words;
  r->destination_words = destination;
  r->epoch = epoch;
  r->frame = frame;
  r->state = 1;
}

#ifdef ___GC_COPY_CONTROL
#define ___GC_COPY_CONTROL_ACTIVE 1
#else
#define ___GC_COPY_CONTROL(work,body,head) ((void)0)
#endif
#ifndef ___GC_ROOT_CONTROL
#define ___GC_ROOT_CONTROL(work) ((void)0)
#endif

static inline ___WORD load_copy_source_header_fast
   (int single_worker, ___WORD *body)
{
  if (single_worker)
    return body[-1];
  return ___WORD_LOAD_ACQUIRE(&body[-1]);
}

static inline ___WORD load_copy_source_header
   (___collector_worker *work, ___WORD *body)
{
  return load_copy_source_header_fast(___COLLECTION(work->vm).worker_count <= 1, body);
}

/* Obtain an actual contiguous destination interval before writing a header
 * or attempting forwarding. The interval is private until commit. A known
 * forwarding contender exits before reservation. A changed header while
 * holding source authority is unknown and retains the grant. */
static inline ___copy_reservation reserve_copy
   (___collector_worker *work, ___WORD *alloc, ___SIZE_TS words, int align8)
{
  ___copy_reservation grant;
  ___SIZE_TS required;
  ___SIZE_TS epoch = work->round_epoch_ ? work->round_epoch_ : ___COLLECTION(work->vm).epoch;
  if (__builtin_expect(work->copy_begin_ != 0 || words > (___MSECTION_SIZE>>1)-4, 0))
    gc_copy_fatal_cold("GC invalid contiguous copy reservation");
  required = words+1;
#if ___WS == 4
  if (align8) required++;
#else
  (void)align8;
#endif
  if (__builtin_expect(work->copy_request.state != 1 ||
      work->copy_request.epoch != epoch ||
      work->copy_request.destination_words != required, 0))
    gc_copy_fatal_cold("GC arena request lacks current source custody");
  if (__builtin_expect(
         required > (___MSECTION_SIZE>>1)-3 ||
         (required>(___MSECTION_SIZE>>1)-___MSECTION_FUDGE-3 && !work->arena.large) ||
         alloc > work->arena.limit || work->arena.limit-alloc < required, 0))
    alloc = reserve_copy_refill_slow(work, alloc, required);
  grant.begin = alloc;
  grant.header = alloc;
  grant.past = alloc+required;
  grant.words = words;
  if (__builtin_expect(work->arena.cursor != grant.begin ||
      !___gc_arena_reserve(&work->arena,required), 0))
    gc_copy_fatal_cold("GC arena lost private copy interval");
#if ___WS == 4
  if (align8 && (___CAST(___WORD,alloc) & 7) == 0)
    grant.header++;
#endif
  work->copy_begin_ = grant.begin;
  work->copy_past_ = grant.past;
  work->copy_reserved_words_ += required;
  work->copy_request.state = 2;
  return grant;
}

static inline void commit_copy_ex
   (___collector_worker *work, const ___copy_reservation *grant, int track_source_words)
{
  ___SIZE_TS census_dest =
    work->round_epoch_ ? work->round_census_dest_words_ : ___COLLECTION(work->vm).census.destination_words;
  if (__builtin_expect(work->copy_begin_ != grant->begin || work->copy_past_ != grant->past, 0))
    gc_copy_fatal_cold("GC commit lost private reservation");
  /* Alignment objects become visible only after forwarding succeeds. */
  if (__builtin_expect(grant->header != grant->begin, 0))
    {
      int single_w = work->round_epoch_ ? work->round_single_worker_ : (___COLLECTION(work->vm).worker_count <= 1);
      *grant->begin = ___MAKE_HD_WORDS(0,___sVECTOR);
      record_mature_obj_start(work->arena.section, grant->begin);
      publish_arena_object_scan_ex(
        work->arena.section, single_w, grant->begin);
    }
  work->copy_padding_words_ += (grant->past-grant->begin)-(grant->words+1);
  if (__builtin_expect(!___gc_arena_commit(&work->arena,grant->begin,grant->past), 0))
    gc_copy_fatal_cold("GC commit does not own arena interval");
  work->copy_begin_ = 0;
  work->copy_past_ = 0;
  if (track_source_words)
    work->copied_source_words += work->copy_request.source_words;
  if (__builtin_expect(work->copy_reserved_words_ > census_dest, 0))
    commit_copy_census_exceeded_cold();
  work->copy_request.state = 0;
}

static inline void commit_copy
   (___collector_worker *work, const ___copy_reservation *grant)
{
  commit_copy_ex(work, grant, 1);
}

static inline void finish_tail
   (___collector_worker *work)
{
  if (work->tail_cell_ != 0)
    {
      work->tail_completed_++;
      work->tail_cell_ = 0;
    }
}

/* Populate worker-private round-invariant mark/scan cache once per round so
 * hot mark_array and chunk scanning paths avoid repeated VM/collection chases. */
static inline void init_worker_round_cache(___collector_worker *work)
{
  ___virtual_machine_state vm = work->vm;
  ___gc_round *gc_round = &___COLLECTION(vm);
  int is_minor = gc_round->is_minor;
  int major_marking =
    (is_minor &&
     ___WORD_LOAD_RELAXED(&vm->mem.major_phase_) == ___GC_MAJOR_MARKING);
  ___UWORD m_span = is_minor ? vm->mem.mature_addr_span_ : 0;
  work->round_single_worker_ = (gc_round->worker_count <= 1);
  work->round_worker_count_ = gc_round->worker_count;
  work->round_is_minor_ = is_minor;
  work->round_major_marking_ = major_marking;
  work->round_epoch_ = gc_round->epoch;
  work->round_m_lo_ = is_minor ? vm->mem.mature_addr_lo_ : 0;
  work->round_m_span_ = m_span;
  work->round_fast_m_span_ = (is_minor && !major_marking) ? m_span : 0;
  work->round_census_dest_words_ = gc_round->census.destination_words;
}

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) void mark_still_obj_slow
   (___collector_worker *work, ___processor_state ___ps, ___WORD *body, ___WORD head)
#else
___HIDDEN void mark_still_obj_slow
   (___collector_worker *work, ___processor_state ___ps, ___WORD *body, ___WORD head)
#endif
{
  const int is_minor = work->round_is_minor_;
  const int major_marking = work->round_major_marking_;
  const int single_worker = work->round_single_worker_;
#ifndef ___USE_HANDLES
  {
    ___WORD sdirty = ___WORD_LOAD_RELAXED(&body[___STILL_DIRTY - ___STILL_BODY]);
    if (is_minor && (sdirty & ___STILL_FLAG_YOUNG) == 0)
      {
        if (___EXPECT_FALSE(major_marking && !traverse_weak_refs) &&
            (sdirty & ___STILL_MAJOR_MARK_BIT(work->vm->mem.major_epoch_)) == 0)
          major_shade_mature_still_ps(work->vm, ___ps, body - ___STILL_BODY, head);
        return;
      }
  }
#else
  if (is_minor)
    return;
#endif
  if (!still_subtype_has_pointers(___HD_SUBTYPE(head)))
    {
      if (single_worker)
        {
          if (body[___STILL_MARK - ___STILL_BODY] == -1)
            body[___STILL_MARK - ___STILL_BODY] = 0;
        }
      else
        {
#ifdef ___SINGLE_THREADED_VMS
          if (body[___STILL_MARK - ___STILL_BODY] == -1)
            body[___STILL_MARK - ___STILL_BODY] = 0;
#else
          if (___WORD_LOAD_RELAXED(&body[___STILL_MARK - ___STILL_BODY]) == -1)
            ___COMPARE_AND_SWAP_WORD(&body[___STILL_MARK - ___STILL_BODY], -1, 0);
#endif
        }
    }
  else if (single_worker)
    {
      if (body[___STILL_MARK - ___STILL_BODY] == -1)
        {
          body[___STILL_MARK - ___STILL_BODY]
            = ___CAST(___WORD,still_objs_to_scan);
          still_objs_to_scan
            = ___CAST(___WORD,body - ___STILL_BODY);
        }
    }
  else
    {
#ifdef ___SINGLE_THREADED_VMS
      if (body[___STILL_MARK - ___STILL_BODY] == -1)
        {
          body[___STILL_MARK - ___STILL_BODY]
            = ___CAST(___WORD,still_objs_to_scan);
          still_objs_to_scan
            = ___CAST(___WORD,body - ___STILL_BODY);
        }
#else
      if (___WORD_LOAD_RELAXED(&body[___STILL_MARK - ___STILL_BODY]) == -1 &&
          ___COMPARE_AND_SWAP_WORD(&body[___STILL_MARK - ___STILL_BODY],
                                   -1,
                                   ___CAST(___WORD,still_objs_to_scan))
          == -1)
        {
          still_objs_to_scan
            = ___CAST(___WORD,body - ___STILL_BODY);
        }
#endif
    }
}

#ifndef ___SINGLE_THREADED_VMS
#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) ___WORD wait_forw_in_progress_slow(___WORD *body)
#else
___HIDDEN ___WORD wait_forw_in_progress_slow(___WORD *body)
#endif
{
  ___WORD head;
  int fspins = 0;
  do
    {
      if (fspins < 64) { ___CPU_RELAX(); fspins++; }
      else { ___THREAD_YIELD(); fspins = 0; }
      head = ___WORD_LOAD_ACQUIRE(&body[-1]);
    }
  while (head == ___TAG(0, ___FORW));
  return head;
}
#endif

#ifdef ___SINGLE_THREADED_VMS
#define ___WORD_FETCH_OR_RELEASE_OR_PLAIN(out, cell, bits) \
  do { \
    (out) = ___CAST(___UWORD, *(cell)); \
    *(cell) = ___CAST(___WORD, (out) | (bits)); \
  } while (0)
#else
#define ___WORD_FETCH_OR_RELEASE_OR_PLAIN(out, cell, bits) \
  do { \
    (out) = ___CAST(___UWORD, ___WORD_FETCH_OR_RELEASE((cell), ___CAST(___WORD, (bits)))); \
  } while (0)
#endif

#if (___WS == 8) && !defined(___GC_COPY_CONTROL_ACTIVE) && !defined(ENABLE_CONSISTENCY_CHECKS)
#define ___GC_FUSED_ARENA_COPY 1
typedef struct ___gc_arena_fast_state_struct
  {
    ___WORD *sec_base;   /* non-null iff arena is settled for fused fast copy */
    ___WORD *limit;
    ___WORD *chunk_limit;
    uint64_t meta;       /* packed [15:0]=last_card [31:16]=priv_lo [62:32]=dest_off [63]=single_worker */
  } ___gc_arena_fast_state;

static inline ___SIZE_TS compute_private_scan_word_lo
   (___WORD *chunk_start, ___WORD *dest_base)
{
  const ___SIZE_TS spw = ___WORD_WIDTH / 2;
  ___PTRDIFF_T first_pos = chunk_start - dest_base;
  if (first_pos <= 0)
    return 0;
  return (___CAST(___SIZE_TS, first_pos - 1) / spw) + 1;
}

static inline ___gc_arena_fast_state load_arena_fast_state
   (___collector_worker *work)
{
  ___gc_arena_fast_state fs;
  ___msection *sec = work->arena.section;
  const int sw = work->round_single_worker_;
  fs.limit = work->arena.limit;
  fs.chunk_limit = work->alloc_heap_chunk_limit_;
  if (__builtin_expect(
        sec != 0 && !work->arena.handed_off && work->arena.pending == 0 &&
        work->copy_request.state == 0 && work->copy_begin_ == 0 &&
        ((___MSECTION_SIZE >> 1) / (___WORD_WIDTH / 2)) < 0xFFFFu &&
        ___CAST(uint64_t, sec->gc_dest_offset) <= UINT64_C(0x7FFFFFFF), 1))
    {
      ___WORD *base = sec->base;
      ___SIZE_TS doff = sec->gc_dest_offset;
      ___SIZE_TS priv_lo =
        compute_private_scan_word_lo(work->alloc_heap_chunk_start_, base + doff);
      fs.sec_base = base;
      fs.meta = ___conc_afs_meta_pack(
        ~0u, ___CAST(uint64_t, priv_lo), ___CAST(uint64_t, doff), sw);
    }
  else
    {
      fs.sec_base = 0;
      fs.meta = ___conc_afs_meta_pack(
        ~0u, ___CAST(uint64_t, ___MSECTION_SIZE), UINT64_C(0), sw);
    }
  return fs;
}

typedef struct {
  ___WORD *alloc;
  ___WORD *cell;
  ___SIZE_TS tail_count;
  ___gc_arena_fast_state afs;
  ___SIZE_TS census_rem;
  ___UWORD source_sbase;
  ___UWORD census_lo;
  ___UWORD census_lo_prev;
} gc_mark_slow_copy_ctx;

static inline void gc_mark_budget_flush
   (___collector_worker *work,
    ___SIZE_TS census_rem)
{
  ___SIZE_TS init_rem = ___CAST(___SIZE_TS, ___conc_mark_budget_init(
    ___CAST(uint64_t, work->round_census_dest_words_),
    ___CAST(uint64_t, work->copy_reserved_words_)));
  ___SIZE_TS used = ___CAST(___SIZE_TS, ___conc_mark_budget_used(
    ___CAST(uint64_t, init_rem),
    ___CAST(uint64_t, census_rem)));
  if (used != 0)
    {
      work->copied_words += used;
      work->copied_source_words += used;
      work->copy_reserved_words_ += used;
    }
}

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) void gc_mark_budget_exceeded_cold
#else
___HIDDEN void gc_mark_budget_exceeded_cold
#endif
   (___collector_worker *work,
    ___WORD *alloc,
    ___SIZE_TS census_rem,
    ___SIZE_TS required)
{
  ___SIZE_TS init_rem = ___CAST(___SIZE_TS, ___conc_mark_budget_init(
    ___CAST(uint64_t, work->round_census_dest_words_),
    ___CAST(uint64_t, work->copy_reserved_words_)));
  ___SIZE_TS used = ___CAST(___SIZE_TS, ___conc_mark_budget_used(
    ___CAST(uint64_t, init_rem),
    ___CAST(uint64_t, census_rem)));
  work->arena.cursor = alloc;
  work->copy_reserved_words_ += used + required;
  commit_copy_census_exceeded_cold();
}

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) void copy_movable_slow
#else
___HIDDEN void copy_movable_slow
#endif
   (___collector_worker *work,
    ___msection *source_section,
    ___WORD obj,
    ___WORD *body,
    ___WORD head,
    gc_mark_slow_copy_ctx *ctx)
{
  ___processor_state ___ps = work->carrier;
  const int single_worker = work->round_single_worker_;
  ___WORD *cell = ctx->cell;
  ___WORD *alloc = ctx->alloc;
  ___WORD *header = body - 1;
  ___SIZE_TS words = ___HD_WORDS(head);
  ___SIZE_TS required = words + 1;
  int subtype = ___HD_SUBTYPE(head);
  ___WORD *copy_header;
  ___copy_reservation grant;

  if (source_section == 0)
    {
      if (ctx->source_sbase != ctx->census_lo)
        {
          source_section = require_fromspace_copy_source (work, cell, body);
          if (work->census_section_ && work->census_epoch_ == work->round_epoch_)
            {
              ___UWORD nbase = ___CAST(___UWORD, work->census_base_ + work->census_offset_);
              if (___conc_mark_census_mru_shift_needed(
                    ___CAST(uint64_t, ctx->census_lo),
                    ___CAST(uint64_t, nbase)))
                {
                  ctx->census_lo_prev = ctx->census_lo;
                  ctx->census_lo = nbase;
                }
            }
        }
      else
        source_section = work->census_section_;
    }
  gc_mark_budget_flush(work, ctx->census_rem);
  work->arena.cursor = alloc;
  prepare_copy_request(work, source_section, header, required,
                       words, subtype >= ___sS64VECTOR, 0);
  grant = reserve_copy(work, alloc, words, subtype >= ___sS64VECTOR);
  alloc = grant.header;
  copy_header = alloc;
  *alloc++ = head;
  if (single_worker)
    body[-1] = ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW);
  else
    {
#ifdef ___SINGLE_THREADED_VMS
      body[-1] = ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW);
#else
      ___WORD_STORE_RELEASE(&body[-1], ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW));
#endif
    }
  work->copied_words += required;
  work->copied_source_words += required;
  *cell = ___TAG(alloc - ___REFERENCE_TO_BODY, ___TYP(obj));
  REST_OBS_REPAIR(___ps, cell, obj, *cell, work->arena.epoch);
  if (words > 0 && subtype <= ___sBOXVALUES)
    {
      ctx->cell = alloc;
      ctx->tail_count++;
    }
  else
    ctx->cell = 0;
  if (words <= 4)
    {
      if (words >= 1) alloc[0] = body[0];
      if (words >= 2) alloc[1] = body[1];
      if (words >= 3) alloc[2] = body[2];
      if (words >= 4) alloc[3] = body[3];
      alloc += words;
    }
  else
    {
      while (words > 0)
        {
          *alloc++ = *body++;
          words--;
        }
    }
  record_mature_obj_start(work->arena.section, copy_header);
  publish_arena_object_scan_ex(work->arena.section, single_worker, copy_header);
  if (__builtin_expect(alloc != grant.past, 0))
    {
      *alloc = ___MAKE_HD_WORDS(0, ___sVECTOR);
      record_mature_obj_start(work->arena.section, alloc);
      publish_arena_object_scan_ex(work->arena.section, single_worker, alloc++);
    }
  commit_copy_ex(work, &grant, 0);
  if (__builtin_expect(alloc >= alloc_heap_chunk_limit, 0))
    {
      work->arena.cursor = alloc;
      end_heap_chunk(work);
      start_heap_chunk(work);
      alloc = work->arena.cursor;
    }
  ctx->afs = load_arena_fast_state(work);
  ctx->census_rem = ___CAST(___SIZE_TS, ___conc_mark_budget_init(
    ___CAST(uint64_t, work->round_census_dest_words_),
    ___CAST(uint64_t, work->copy_reserved_words_)));
  ctx->alloc = alloc;
}

#if defined(__GNUC__) && !defined(__clang__) && !defined(CBMC)
static __attribute__((noinline, optimize("no-tree-vectorize"))) void gc_copy_quads_prefetch_large
#elif defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline)) void gc_copy_quads_prefetch_large
#else
static void gc_copy_quads_prefetch_large
#endif
   (___WORD * ___CONC_RESTRICT dst,
    const ___WORD * ___CONC_RESTRICT src,
    ___SIZE_TS quads)
{
  while (quads > 0)
    {
      ___WORD w0, w1, w2, w3;
      if (___conc_gc_copy_prefetch_valid(___CAST(uint64_t, quads), 4u))
        __builtin_prefetch(src + 16, 0, 3);
      w0 = src[0];
      w1 = src[1];
      w2 = src[2];
      w3 = src[3];
      dst[0] = w0;
      dst[1] = w1;
      dst[2] = w2;
      dst[3] = w3;
      src += 4;
      dst += 4;
      quads--;
    }
}

typedef struct {
  ___WORD *alloc;
  ___WORD *chunk_limit;
} gc_rollover_pair;

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) gc_rollover_pair gc_mark_rollover_chunk_cold
#else
static gc_rollover_pair gc_mark_rollover_chunk_cold
#endif
   (___collector_worker *work,
    ___WORD *alloc)
{
  gc_rollover_pair res;
  work->arena.cursor = alloc;
  end_heap_chunk(work);
  start_heap_chunk(work);
  res.alloc = work->arena.cursor;
  res.chunk_limit = work->alloc_heap_chunk_limit_;
  return res;
}

/* Inline monotonic card-start offset update: replaces an 8-instruction
 * out-of-line `.text.unlikely` call that fired every 512 bytes of copied data
 * with caller-saved register spills around the call site. */
static inline void gc_record_card_start_inline
   (___WORD *sec_base,
    ___SIZE_TS coff,
    unsigned int card)
{
  unsigned char *cstarts = ___CAST(unsigned char*,
    ___CAST(char*, sec_base + ___MSECTION_SIZE +
                   ___msection_scan_words(___MSECTION_SIZE)) +
    SECTION_CARD_BYTES + SECTION_CLAIM_TAIL_BYTES);
  unsigned int in_card = ___conc_gc_card_in_card_off(
    ___CAST(uint64_t, coff), ___CAST(uint64_t, ___GC_CARD_WORDS - 1));
  unsigned int cur = ___CAST(unsigned int, cstarts[card]);
  unsigned int nxt = ___conc_gc_card_min_start(cur, in_card);
  if (nxt != cur)
    cstarts[card] = ___CAST(unsigned char, nxt);
}
#endif

#if defined(__ATOMIC_ACQUIRE)
#define ___GC_SEC_IS_DEST_ACQ(sec) __atomic_load_n(&(sec)->gc_is_dest, __ATOMIC_ACQUIRE)
#else
#define ___GC_SEC_IS_DEST_ACQ(sec) ((sec)->gc_is_dest)
#endif

typedef struct {
  ___msection *sec;
  ___UWORD sbase;
} gc_mark_source_miss_res;

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) gc_mark_source_miss_res gc_mark_resolve_source_miss_cold
#else
static gc_mark_source_miss_res gc_mark_resolve_source_miss_cold
#endif
   (___collector_worker *work,
    ___processor_state ___ps,
    ___WORD *cell,
    ___WORD *body,
    ___WORD head)
{
  gc_mark_source_miss_res res;
  ___WORD *header = body - 1;
  ___UWORD addr = ___CAST(___UWORD, header);
  const ___SIZE_TS half_bytes = (___MSECTION_SIZE >> 1) * ___WS;
  const int is_minor = work->round_is_minor_;
  const int major_marking = work->round_major_marking_;
  const ___SIZE_TS epoch = work->round_epoch_;
  const ___UWORD m_lo = work->round_m_lo_;
  const ___UWORD m_span = work->round_m_span_;
  res.sec = 0;
  res.sbase = 0;
  if (is_minor && m_span != 0 && addr - m_lo < m_span)
    {
      ___msection *msec = mature_radix_lookup_bloom_ro(work->vm, addr);
      if (msec != 0 && !msec->gc_evacuating)
        {
          if (___EXPECT_FALSE(major_marking && !traverse_weak_refs) &&
              !major_mature_already_black_ro(
                 msec,
                 ___CAST(___UWORD, msec->base + msec->active_offset),
                 addr, work->vm->mem.major_epoch_))
            major_shade_mature_movable_ps(work->vm, ___ps, msec, header, head);
          return res;
        }
    }
  {
    ___msection *sec = ___gc_find_msection_cached(work, the_msections, header);
    if (__builtin_expect(sec != 0, 1))
      {
        int is_mat_skip =
          (is_minor && sec->region_age == ___GC_REGION_MATURE && !sec->gc_evacuating) ? 1 : 0;
        ___SIZE_TS s_off = sec->gc_src_offset;
        ___UWORD sbase = ___CAST(___UWORD, sec->base + s_off);
        int in_src = (!is_mat_skip && (addr - sbase < half_bytes)) ? 1 : 0;
        int in_dest = (!is_mat_skip && !in_src &&
                       ___GC_SEC_IS_DEST_ACQ(sec) &&
                       (addr - ___CAST(___UWORD, sec->base + sec->gc_dest_offset) < half_bytes))
                        ? 1 : 0;
        unsigned int act = ___conc_mark_resolve_miss_action(is_mat_skip, in_src, in_dest);
        if (act == 1u)
          {
            if (___EXPECT_FALSE(major_marking && !traverse_weak_refs) &&
                !major_mature_already_black_ro(
                   sec,
                   ___CAST(___UWORD, sec->base + sec->active_offset),
                   addr, work->vm->mem.major_epoch_))
              major_shade_mature_movable_ps(work->vm, ___ps, sec, header, head);
            return res;
          }
        if (act == 0u)
          {
            work->census_section_ = sec;
            work->census_base_ = sec->base;
            work->census_offset_ = s_off;
            work->census_epoch_ = epoch;
            res.sec = sec;
            res.sbase = sbase;
            return res;
          }
        if (act == 2u)
          {
            work->destination_revisits++;
            return res;
          }
      }
  }
  res.sec = require_fromspace_copy_source(work, cell, body);
  res.sbase = ___CAST(___UWORD, res.sec->base + res.sec->gc_src_offset);
  return res;
}

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) void init_worker_round_cache_cold(___collector_worker *work)
#else
___HIDDEN void init_worker_round_cache_cold(___collector_worker *work)
#endif
{
  init_worker_round_cache(work);
}

#ifdef ENABLE_CONSISTENCY_CHECKS

#define mark_array(work,start,n) mark_array_debug (work,start,n,__LINE__)

___HIDDEN void mark_array_debug
   ___P((___collector_worker *work,
         ___WORD *start,
         ___WORD n,
         int line),
        (work,
         start,
         n,
         line)
___collector_worker *work;
___WORD *start;
___WORD n;
int line;)

#else

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) ___UWORD mark_resolve_mature_miss_cold
#else
___HIDDEN ___UWORD mark_resolve_mature_miss_cold
#endif
   (___collector_worker *work,
    ___UWORD hdr_addr)
{
  const ___SIZE_TS ep = work->round_epoch_;
  const int epoch_match = (work->mature_skip_epoch_ == ep) ? 1 : 0;
  const ___UWORD sec_m1 = epoch_match ? work->mature_skip_bases_[1] : 0;
  const ___UWORD sec_m2 = epoch_match ? work->mature_skip_bases_[2] : 0;
  const ___UWORD sec_m3 = epoch_match ? work->mature_skip_bases_[3] : 0;
  const ___UWORD half_bytes = (___MSECTION_SIZE >> 1) * ___WS;
  unsigned int act = ___conc_mark_mskip_sec_action(
    epoch_match,
    ___CAST(uint64_t, hdr_addr),
    ___CAST(uint64_t, sec_m1),
    ___CAST(uint64_t, half_bytes));
  ___UWORD resolved = 0;
  if (act == 1u)
    {
      resolved = sec_m1;
    }
  else if (act == 2u)
    {
      resolved = ___CAST(___UWORD,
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
    }
  if (resolved != 0)
    {
      ___UWORD prev_m0 = epoch_match ? work->mature_skip_bases_[0] : 0;
      if (resolved != prev_m0)
        {
          work->mature_skip_bases_[3] = ___CAST(___UWORD,
            ___conc_scan_mskip_ext_next_m3(
              epoch_match,
              ___CAST(uint64_t, sec_m1),
              ___CAST(uint64_t, sec_m2),
              ___CAST(uint64_t, sec_m3),
              ___CAST(uint64_t, resolved)));
          work->mature_skip_bases_[2] = ___CAST(___UWORD,
            ___conc_scan_mskip_ext_next_m2(
              epoch_match,
              ___CAST(uint64_t, sec_m1),
              ___CAST(uint64_t, sec_m2),
              ___CAST(uint64_t, resolved)));
          work->mature_skip_bases_[1] = prev_m0;
          work->mature_skip_bases_[0] = resolved;
          work->mature_skip_epoch_ = ep;
        }
    }
  return resolved;
}

#if defined(__GNUC__) && !defined(__clang__) && !defined(CBMC)
static __attribute__((noinline, optimize("no-tree-vectorize"))) void mark_array_slow
#elif defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline)) void mark_array_slow
#else
___HIDDEN void mark_array_slow
#endif
   (___collector_worker *work,
    ___WORD *start,
    ___WORD n)

#endif
{
  if(work!=0 && work->census!=0) { census_array(work,start,n);return; }
  if(work==0) {
    ___WORD i;
    for(i=0;i<n;i++) if(___MEM_ALLOCATED(start[i])) {
      ___WORD head=___HEADER(start[i]);
      if(___HD_TYP(head)!=___PERM) {
        char *messages[]={"Moving root scan requires an active collector worker",0};
        ___fatal_error(messages);
      }
    }
    return; /* no relocation or source-retirement receipt is manufactured */
  }
  if (__builtin_expect(work->round_epoch_ == 0, 0))
    init_worker_round_cache_cold(work);
  ___WORD *alloc = work->arena.cursor;
  const ___SIZE_TS half_bytes = (___MSECTION_SIZE>>1) * ___WS;
  const ___SIZE_TS init_epoch = work->round_epoch_;
  const ___UWORD fast_m_span = work->round_fast_m_span_;
  ___UWORD census_lo =
    (work->census_section_ && work->census_epoch_ == init_epoch)
      ? ___CAST(___UWORD, work->census_base_ + work->census_offset_)
      : 0;
  ___UWORD census_lo_prev = 0;
  ___UWORD mskip_lo =
    (fast_m_span != 0 && work->mature_skip_epoch_ == init_epoch)
      ? work->mature_skip_bases_[0]
      : 0;
  ___SIZE_TS tail_count = 0;
#ifdef ___GC_FUSED_ARENA_COPY
  ___gc_arena_fast_state afs = load_arena_fast_state(work);
  ___SIZE_TS census_rem = ___CAST(___SIZE_TS, ___conc_mark_budget_init(
    ___CAST(uint64_t, work->round_census_dest_words_),
    ___CAST(uint64_t, work->copy_reserved_words_)));
#define ___GC_MARK_SINGLE_WORKER ___conc_afs_meta_single_worker(afs.meta)
#else
  const int single_worker = work->round_single_worker_;
  ___SIZE_TS local_copied_words = 0;
#define ___GC_MARK_SINGLE_WORKER single_worker
#endif

#ifdef ENABLE_CONSISTENCY_CHECKS
  mark_array_call_line = line;
#endif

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
      ___WORD *cell = start++;
#if defined(__GNUC__) || defined(__clang__)
      if (n >= 2)
        {
          ___WORD pf_obj =
            (n >= 12) ? start[11]
            : (n >= 8) ? start[7]
            : (n >= 4) ? start[3]
            : start[1];
          if (___MEM_ALLOCATED(pf_obj))
            {
              ___UWORD pf_hdr = ___CAST(___UWORD, ___BODY0(pf_obj) - 1);
              unsigned int pf_kind = ___conc_mark_dual_prefetch_kind_mru2(
                ___CAST(uint64_t, pf_hdr),
                ___CAST(uint64_t, mskip_lo),
                ___CAST(uint64_t, census_lo),
                ___CAST(uint64_t, census_lo_prev),
                ___CAST(uint64_t, half_bytes));
              if (pf_kind == 2u)
                __builtin_prefetch(___CAST(void*, pf_hdr), 1, 3);
              else if (pf_kind == 1u)
                __builtin_prefetch(___CAST(const void*, pf_hdr), 0, 3);
            }
        }
#endif

#ifdef ___GC_FUSED_ARENA_COPY
#define ___GC_MARK_COPY_MOVABLE \
                { \
                  ___SIZE_TS words = ___HD_WORDS(head); \
                  const ___SIZE_TS half_words = (___MSECTION_SIZE >> 1); \
                  ___SIZE_TS required = words + 1; \
                  ___WORD *copy_header; \
                  subtype = ___HD_SUBTYPE(head); \
                  if (!___GC_MARK_SINGLE_WORKER) \
                    { \
                      ___GC_CAS_CLAIM_OR_RETRY \
                    } \
                  if (__builtin_expect( \
                        afs.sec_base != 0 && \
                        words <= (half_words - ___MSECTION_FUDGE - 4) && \
                        alloc <= afs.limit && \
                        ___CAST(___SIZE_TS, afs.limit - alloc) >= required, 1)) \
                    { \
                      ___UWORD sdiff = addr - source_sbase; \
                      if (__builtin_expect( \
                            sdiff > ___CAST(___UWORD, half_words - required) * ___WS || \
                            (sdiff & (___WS - 1)) != 0, 0)) \
                        gc_copy_fatal_cold("GC copy request lacks bounded source interval"); \
                      copy_header = alloc; \
                      *alloc++ = head; \
                      if (___GC_MARK_SINGLE_WORKER) \
                        body[-1] = ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW); \
                      else \
                        { ___GC_STORE_FINAL_FORW } \
                      *cell = ___TAG(alloc - ___REFERENCE_TO_BODY, ___TYP(obj)); \
                      REST_OBS_REPAIR(work->carrier,cell,obj,*cell,work->arena.epoch); \
                      if (___conc_gc_tail_mark_eligible( \
                            ___CAST(uint64_t, words), \
                            ___CAST(unsigned int, subtype), \
                            ___CAST(unsigned int, ___sBOXVALUES))) \
                        { \
                          ___WORD tc_obj = body[0]; \
                          int tc_mem = ___MEM_ALLOCATED(tc_obj) ? 1 : 0; \
                          uint64_t tc_hdr = tc_mem \
                            ? ___CAST(uint64_t, ___CAST(___UWORD, ___BODY0(tc_obj) - 1)) \
                            : UINT64_C(0); \
                          unsigned int tc_kind = ___conc_mark_tail_child_prefetch_kind_mru2( \
                            1, tc_mem, tc_hdr, \
                            ___CAST(uint64_t, mskip_lo), \
                            ___CAST(uint64_t, census_lo), \
                            ___CAST(uint64_t, census_lo_prev), \
                            ___CAST(uint64_t, half_bytes)); \
                          if (tc_kind == 2u) \
                            __builtin_prefetch(___CAST(void*, ___CAST(___UWORD, tc_hdr)), 1, 3); \
                          else if (tc_kind == 1u) \
                            __builtin_prefetch(___CAST(const void*, ___CAST(___UWORD, tc_hdr)), 0, 3); \
                          cell = alloc; \
                          tail_count++; \
                        } \
                      else \
                        cell = 0; \
                      { \
                        unsigned int small_cls = ___conc_gc_copy_small_class(___CAST(uint64_t, words)); \
                        if (small_cls <= 4u) \
                          { \
                            if (small_cls >= 1u) alloc[0] = body[0]; \
                            if (small_cls >= 2u) alloc[1] = body[1]; \
                            if (small_cls >= 3u) alloc[2] = body[2]; \
                            if (small_cls == 4u) alloc[3] = body[3]; \
                            alloc += small_cls; \
                          } \
                        else \
                          { \
                            ___SIZE_TS quads = ___CAST(___SIZE_TS, \
                              ___conc_gc_copy_quads(___CAST(uint64_t, words))); \
                            unsigned int tail = ___conc_gc_copy_tail(___CAST(uint64_t, words)); \
                            ___WORD * ___CONC_RESTRICT dst = alloc; \
                            const ___WORD * ___CONC_RESTRICT src = body; \
                            if (__builtin_expect( \
                                  ___conc_gc_copy_prefetch_valid(___CAST(uint64_t, quads), 4u), 0)) \
                              { \
                                gc_copy_quads_prefetch_large(dst, src, quads); \
                                src += quads * 4; \
                                dst += quads * 4; \
                              } \
                            else \
                              { \
                                while (quads-- > 0) \
                                  { \
                                    ___WORD w0 = src[0]; \
                                    ___WORD w1 = src[1]; \
                                    ___WORD w2 = src[2]; \
                                    ___WORD w3 = src[3]; \
                                    dst[0] = w0; \
                                    dst[1] = w1; \
                                    dst[2] = w2; \
                                    dst[3] = w3; \
                                    src += 4; \
                                    dst += 4; \
                                  } \
                              } \
                            if (tail >= 1u) dst[0] = src[0]; \
                            if (tail >= 2u) dst[1] = src[1]; \
                            if (tail >= 3u) dst[2] = src[2]; \
                            alloc = dst + tail; \
                          } \
                      } \
                      { \
                        uint64_t arena_pf_off = ___conc_gc_arena_store_prefetch_offset( \
                          ___CAST(uint64_t, ___CAST(___UWORD, copy_header)), \
                          ___CAST(uint64_t, ___CAST(___UWORD, alloc)), \
                          ___CAST(uint64_t, ___CAST(___UWORD, afs.limit)), \
                          UINT64_C(256), \
                          UINT64_C(512), \
                          7u); \
                        if (__builtin_expect(arena_pf_off != UINT64_C(0), 0)) \
                          __builtin_prefetch( \
                            ___CAST(void*, ___CAST(char*, alloc) + arena_pf_off), 1, 3); \
                      } \
                      { \
                        ___SIZE_TS coff = copy_header - afs.sec_base; \
                        unsigned int card = ___CAST(unsigned int, coff >> ___GC_CARD_SHIFT_WORDS); \
                        if (__builtin_expect(card != ___conc_afs_meta_last_card(afs.meta), 0)) \
                          { \
                            afs.meta = ___conc_afs_meta_set_last_card(afs.meta, card); \
                            gc_record_card_start_inline(afs.sec_base, coff, card); \
                          } \
                        { \
                          ___PTRDIFF_T spos = ___CAST(___PTRDIFF_T, coff) - \
                            ___CAST(___PTRDIFF_T, ___conc_afs_meta_dest_off(afs.meta)); \
                          if (__builtin_expect(spos < 0 || spos >= half_words, 0)) \
                            gc_copy_fatal_cold("GC scan identity outside destination"); \
                          { \
                            ___SIZE_TS sword = ___CAST(___SIZE_TS, spos) / (___WORD_WIDTH / 2); \
                            int sshift = 2 * (int)(spos & ((___WORD_WIDTH / 2) - 1)); \
                            ___UWORD smask = ___CAST(___UWORD, 3) << sshift; \
                            ___WORD *scell = afs.sec_base + ___MSECTION_SIZE + sword; \
                            if (__builtin_expect( \
                                  ___conc_scan_word_is_private( \
                                    ___GC_MARK_SINGLE_WORKER, \
                                    ___CAST(uint64_t, sword), \
                                    ___conc_afs_meta_priv_lo(afs.meta)), 1)) \
                              { \
                                ___UWORD sold = ___CAST(___UWORD, *scell); \
                                if (__builtin_expect((sold & smask) != 0, 0)) \
                                  gc_copy_fatal_cold("GC object initialized more than once"); \
                                *scell = ___CAST(___WORD, sold | (___CAST(___UWORD, GC_SCAN_READY) << sshift)); \
                              } \
                            else \
                              { \
                                ___UWORD sold; \
                                ___WORD_FETCH_OR_RELEASE_OR_PLAIN(sold, scell, ___CAST(___UWORD, GC_SCAN_READY) << sshift); \
                                if (__builtin_expect((sold & smask) != 0, 0)) \
                                  gc_copy_fatal_cold("GC object initialized more than once"); \
                              } \
                          } \
                        } \
                      } \
                      if (__builtin_expect( \
                            !___conc_mark_budget_fits( \
                              ___CAST(uint64_t, census_rem), \
                              ___CAST(uint64_t, required)), 0)) \
                        gc_mark_budget_exceeded_cold(work, alloc, census_rem, required); \
                      census_rem -= required; \
                      if (__builtin_expect(alloc >= afs.chunk_limit, 0)) \
                        { \
                          gc_rollover_pair rp = gc_mark_rollover_chunk_cold(work, alloc); \
                          alloc = rp.alloc; \
                          afs.chunk_limit = rp.chunk_limit; \
                          afs.meta = ___conc_afs_meta_set_priv_lo( \
                            afs.meta, \
                            ___CAST(uint64_t, compute_private_scan_word_lo( \
                              work->alloc_heap_chunk_start_, \
                              afs.sec_base + ___conc_afs_meta_dest_off(afs.meta)))); \
                        } \
                    } \
                  else \
                    { \
                      gc_mark_slow_copy_ctx _sctx; \
                      _sctx.alloc = alloc; \
                      _sctx.cell = cell; \
                      _sctx.tail_count = tail_count; \
                      _sctx.afs = afs; \
                      _sctx.census_rem = census_rem; \
                      _sctx.source_sbase = source_sbase; \
                      _sctx.census_lo = census_lo; \
                      _sctx.census_lo_prev = census_lo_prev; \
                      copy_movable_slow(work, source_section, obj, body, head, &_sctx); \
                      alloc = _sctx.alloc; \
                      cell = _sctx.cell; \
                      tail_count = _sctx.tail_count; \
                      afs = _sctx.afs; \
                      census_rem = _sctx.census_rem; \
                      census_lo = _sctx.census_lo; \
                      census_lo_prev = _sctx.census_lo_prev; \
                    } \
                  if (cell != 0) goto again; \
                }
#else
#define ___GC_MARK_COPY_MOVABLE \
                { \
                  ___SIZE_TS words = ___HD_WORDS(head); \
                  ___WORD *copy_header; \
                  ___copy_reservation grant; \
                  if (source_section == 0) \
                    { \
                      if (source_sbase != census_lo) \
                        { \
                          source_section = require_fromspace_copy_source (work, cell, body); \
                          if (work->census_section_ && work->census_epoch_ == work->round_epoch_) \
                            { \
                              ___UWORD nbase = ___CAST(___UWORD, work->census_base_ + work->census_offset_); \
                              if (nbase != census_lo) \
                                { \
                                  census_lo_prev = census_lo; \
                                  census_lo = nbase; \
                                } \
                            } \
                        } \
                      else \
                        source_section = work->census_section_; \
                    } \
                  subtype = ___HD_SUBTYPE(head); \
                  if (single_worker) \
                    { \
                      prepare_copy_request(work,source_section,header,words+1, \
                                           words,subtype >= ___sS64VECTOR,0); \
                      grant = reserve_copy \
                        (work,alloc,words,subtype >= ___sS64VECTOR); \
                      alloc = grant.header; \
                      ___GC_COPY_CONTROL(work,body,head); \
                      copy_header = alloc; \
                      *alloc++ = head; \
                      body[-1] = ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW); \
                    } \
                  else \
                    { \
                      ___GC_CAS_CLAIM_OR_RETRY \
                      prepare_copy_request(work,source_section,header,words+1, \
                                           words,subtype >= ___sS64VECTOR,0); \
                      grant = reserve_copy \
                        (work,alloc,words,subtype >= ___sS64VECTOR); \
                      alloc = grant.header; \
                      ___GC_COPY_CONTROL(work,body,head); \
                      copy_header = alloc; \
                      *alloc++ = head; \
                      ___GC_STORE_FINAL_FORW \
                    } \
                  local_copied_words += words+1; \
                  *cell = ___TAG(alloc - ___REFERENCE_TO_BODY, ___TYP(obj)); \
                  REST_OBS_REPAIR(work->carrier,cell,obj,*cell,work->arena.epoch); \
                  if (words > 0 && subtype <= ___sBOXVALUES) \
                    { \
                      cell = alloc; \
                      tail_count++; \
                    } \
                  else \
                    cell = 0; \
                  if (words <= 4) \
                    { \
                      if (words >= 1) alloc[0] = body[0]; \
                      if (words >= 2) alloc[1] = body[1]; \
                      if (words >= 3) alloc[2] = body[2]; \
                      if (words >= 4) alloc[3] = body[3]; \
                      alloc += words; \
                    } \
                  else \
                    { \
                      while (words > 0) \
                        { \
                          *alloc++ = *body++; \
                          words--; \
                        } \
                    } \
                  record_mature_obj_start(work->arena.section, copy_header); \
                  publish_arena_object_scan_ex (work->arena.section, single_worker, copy_header); \
                  if (__builtin_expect(alloc != grant.past, 0)) \
                    { \
                      *alloc = ___MAKE_HD_WORDS(0,___sVECTOR); \
                      record_mature_obj_start(work->arena.section, alloc); \
                      publish_arena_object_scan_ex(work->arena.section, single_worker, alloc++); \
                    } \
                  commit_copy_ex(work,&grant,0); \
                  if (__builtin_expect(alloc >= alloc_heap_chunk_limit, 0)) \
                    { \
                      work->arena.cursor = alloc; \
                      end_heap_chunk (work); \
                      start_heap_chunk (work); \
                      alloc = work->arena.cursor; \
                    } \
                  if (cell != 0) goto again; \
                }
#endif

#define ___GC_MARK_ONE_CELL_BODY \
    again: /* looping back here is possible when tail marking */ \
      { \
        ___WORD obj = *cell; \
 \
        if (___MEM_ALLOCATED(obj)) \
          { \
            ___WORD *body; \
            ___WORD head; \
            int head_typ; \
            int subtype; \
 \
            if (0) {} /* keep C89 statement anchor */ \
            body = ___BODY0(obj); \
            ___GC_MARK_VALIDATE_OLD_OBJ \
            ___GC_MARK_MATURE_SKIP_FAST \
            head = load_copy_source_header_fast(___GC_MARK_SINGLE_WORKER, body); \
            head_typ = ___HD_TYP(head); \
 \
            if (head_typ == ___MOVABLE0) \
              { \
                ___WORD *header = body - 1; \
                ___UWORD addr = ___CAST(___UWORD, header); \
                ___msection *source_section = 0; \
                ___UWORD source_sbase = 0; \
 \
                unsigned int ymru = ___conc_mark_young_mru2_hit( \
                  ___CAST(uint64_t, addr), \
                  ___CAST(uint64_t, census_lo), \
                  ___CAST(uint64_t, census_lo_prev), \
                  ___CAST(uint64_t, half_bytes)); \
                if (__builtin_expect(ymru == 1u, 1)) \
                  { \
                    source_sbase = census_lo; \
                  } \
                else if (ymru == 2u) \
                  { \
                    source_sbase = census_lo_prev; \
                  } \
                else \
                  { \
                    gc_mark_source_miss_res mr = \
                      gc_mark_resolve_source_miss_cold(work, work->carrier, cell, body, head); \
                    if (mr.sec == 0) \
                      continue; \
                    source_section = mr.sec; \
                    source_sbase = mr.sbase; \
                    if (work->census_section_ && work->census_epoch_ == work->round_epoch_) \
                      { \
                        ___UWORD nbase = ___CAST(___UWORD, work->census_base_ + work->census_offset_); \
                        if (nbase != census_lo) \
                          { \
                            census_lo_prev = census_lo; \
                            census_lo = nbase; \
                          } \
                      } \
                  } \
 \
                ___GC_MARK_COPY_MOVABLE \
              } \
            else if (head_typ == ___STILL) \
              { \
                mark_still_obj_slow(work, work->carrier, body, head); \
              } \
            else if (___TESTTYPE(head_typ, ___FORW)) \
              { \
                ___GC_WAIT_FORW_IN_PROGRESS \
                *cell = ___TAG(___UNTAG_AS(head, ___FORW), ___TYP(obj)); \
                REST_OBS_REPAIR(work->carrier,cell,obj,*cell,work->arena.epoch); \
              } \
            ___GC_MARK_CONSISTENCY_ELSE \
          } \
      }

#define ___GC_FWD_IN_PROGRESS ___TAG(0, ___FORW)

#ifdef ENABLE_CONSISTENCY_CHECKS
#define ___GC_MARK_VALIDATE_OLD_OBJ \
  if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1) \
    validate_old_obj (work, obj);
#define ___GC_MARK_MATURE_SKIP_FAST
#define ___GC_MARK_CONSISTENCY_ELSE \
  else if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1 && \
           head_typ != ___PERM) \
    bug (work, obj, 0, "was not ___PERM, ___STILL, ___MOVABLE0 or ___FORW");
#else
#define ___GC_MARK_VALIDATE_OLD_OBJ
#define ___GC_MARK_MATURE_SKIP_FAST \
  if (__builtin_expect(fast_m_span != 0, 1)) \
    { \
      ___UWORD hdr_addr = ___CAST(___UWORD, body - 1); \
      if (mskip_lo != 0 && hdr_addr - mskip_lo < half_bytes) \
        continue; \
      if (___conc_mark_mature_radix_needed( \
            ___CAST(uint64_t, hdr_addr), \
            ___CAST(uint64_t, census_lo), \
            ___CAST(uint64_t, census_lo_prev), \
            ___CAST(uint64_t, half_bytes), \
            ___CAST(uint64_t, ___WORD_LOAD_RELAXED(&work->round_m_lo_)), \
            ___CAST(uint64_t, fast_m_span))) \
        { \
          ___UWORD _resolved = mark_resolve_mature_miss_cold(work, hdr_addr); \
          if (_resolved != 0) \
            { \
              mskip_lo = _resolved; \
              continue; \
            } \
        } \
    }
#define ___GC_MARK_CONSISTENCY_ELSE
#endif

#ifdef ___SINGLE_THREADED_VMS
#define ___GC_CAS_CLAIM_OR_RETRY
#define ___GC_STORE_FINAL_FORW body[-1] = ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW);
#define ___GC_WAIT_FORW_IN_PROGRESS
#else
#define ___GC_CAS_CLAIM_OR_RETRY \
  { \
    ___WORD prev_hd = \
      ___COMPARE_AND_SWAP_WORD(&body[-1], head, ___GC_FWD_IN_PROGRESS); \
    if (__builtin_expect(prev_hd != head, 0)) \
      goto again; \
  }
#define ___GC_STORE_FINAL_FORW \
  ___WORD_STORE_RELEASE(&body[-1], ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW));
#define ___GC_WAIT_FORW_IN_PROGRESS \
  if (__builtin_expect(head == ___GC_FWD_IN_PROGRESS, 0)) \
    head = wait_forw_in_progress_slow(body);
#endif

      ___GC_MARK_ONE_CELL_BODY
    }

  if (tail_count != 0)
    {
      work->tail_started_ += tail_count;
      work->tail_completed_ += tail_count;
    }
#ifdef ___GC_FUSED_ARENA_COPY
  gc_mark_budget_flush(work, census_rem);
#else
  if (local_copied_words != 0)
    {
      work->copied_words += local_copied_words;
      work->copied_source_words += local_copied_words;
    }
#endif
  work->arena.cursor = alloc;
}

#ifndef ENABLE_CONSISTENCY_CHECKS
#if defined(__GNUC__) || defined(__clang__)
/* Outlined cold-start header priming helper called at most once per batch
 * when `n >= 8`, passing only `(work, cells, prime_n)` before hot-loop state
 * residency is loaded inside `mark_cells_slow`, keeping live registers across
 * the call at 3 and eliminating prologue instruction bloat and stack spills. */
static __attribute__((noinline, cold)) void mark_cells_prime_headers
   (___collector_worker *work,
    ___WORD **cells,
    int64_t prime_n)
{
  const ___SIZE_TS half_bytes = (___MSECTION_SIZE >> 1) * ___WS;
  const ___SIZE_TS epoch = work->round_epoch_;
  const ___UWORD fast_m_span = work->round_fast_m_span_;
  const ___UWORD census_lo =
    (work->census_section_ && work->census_epoch_ == epoch)
      ? ___CAST(___UWORD, work->census_base_ + work->census_offset_)
      : 0;
  const ___UWORD mskip_lo =
    (fast_m_span != 0 && work->mature_skip_epoch_ == epoch)
      ? work->mature_skip_bases_[0]
      : 0;
  int64_t pi;
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC unroll 1
#endif
  for (pi = 0; pi < prime_n; pi++)
    {
      ___WORD pf_obj = *cells[pi];
      if (___MEM_ALLOCATED(pf_obj))
        {
          ___UWORD pf_hdr = ___CAST(___UWORD, ___BODY0(pf_obj) - 1);
          unsigned int pf_kind = ___conc_mark_dual_prefetch_kind(
            ___CAST(uint64_t, pf_hdr),
            ___CAST(uint64_t, mskip_lo),
            ___CAST(uint64_t, census_lo),
            ___CAST(uint64_t, half_bytes));
          if (pf_kind == 2u)
            __builtin_prefetch(___CAST(void*, pf_hdr), 1, 3);
          else if (pf_kind == 1u)
            __builtin_prefetch(___CAST(const void*, pf_hdr), 0, 3);
        }
    }
}
#endif

/* Batched indirect-slot sibling of mark_array_slow: drains pre-filtered
 * copy-needed slot addresses collected across multiple objects in a sealed
 * complete chunk under a single prologue/epilogue and cursor residency window,
 * executing the identical three-state forwarding core. */
#if defined(__GNUC__) && !defined(__clang__) && !defined(CBMC)
static __attribute__((noinline, noclone, optimize("no-tree-vectorize"))) void mark_cells_slow
#elif defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline)) void mark_cells_slow
#else
___HIDDEN void mark_cells_slow
#endif
   (___collector_worker *work,
    ___WORD **cells,
    ___WORD n)
{
  if (__builtin_expect(work->round_epoch_ == 0, 0))
    init_worker_round_cache_cold(work);
#if defined(__GNUC__) || defined(__clang__)
  {
    int64_t prime_n = ___conc_mark_cells_prime_window(
      ___CAST(int64_t, n), INT64_C(8), INT64_C(4));
    if (__builtin_expect(prime_n > 0, 0))
      mark_cells_prime_headers(work, cells, prime_n);
  }
#endif
  ___WORD *alloc = work->arena.cursor;
  const ___SIZE_TS half_bytes = (___MSECTION_SIZE >> 1) * ___WS;
  const ___SIZE_TS init_epoch = work->round_epoch_;
  const ___UWORD fast_m_span = work->round_fast_m_span_;
  ___UWORD census_lo =
    (work->census_section_ && work->census_epoch_ == init_epoch)
      ? ___CAST(___UWORD, work->census_base_ + work->census_offset_)
      : 0;
  ___UWORD census_lo_prev = 0;
  ___UWORD mskip_lo =
    (fast_m_span != 0 && work->mature_skip_epoch_ == init_epoch)
      ? work->mature_skip_bases_[0]
      : 0;
  ___SIZE_TS tail_count = 0;
#ifdef ___GC_FUSED_ARENA_COPY
  ___gc_arena_fast_state afs = load_arena_fast_state(work);
  ___SIZE_TS census_rem = ___CAST(___SIZE_TS, ___conc_mark_budget_init(
    ___CAST(uint64_t, work->round_census_dest_words_),
    ___CAST(uint64_t, work->copy_reserved_words_)));
#else
  const int single_worker = work->round_single_worker_;
  ___SIZE_TS local_copied_words = 0;
#endif

  while (n-- > 0)
    {
      ___WORD *cell = *cells++;
#if defined(__GNUC__) || defined(__clang__)
      if (___conc_gc_prefetch_stage_valid(___CAST(int64_t, n), 12))
        __builtin_prefetch(cells[11], 0, 3);
      if (___conc_gc_prefetch_stage_valid(___CAST(int64_t, n), 8))
        {
          ___WORD pf_obj = *cells[7];
          if (___MEM_ALLOCATED(pf_obj))
            {
              ___UWORD pf_hdr = ___CAST(___UWORD, ___BODY0(pf_obj) - 1);
              unsigned int pf_kind = ___conc_mark_dual_prefetch_kind_mru2(
                ___CAST(uint64_t, pf_hdr),
                ___CAST(uint64_t, mskip_lo),
                ___CAST(uint64_t, census_lo),
                ___CAST(uint64_t, census_lo_prev),
                ___CAST(uint64_t, half_bytes));
              if (pf_kind == 2u)
                __builtin_prefetch(___CAST(void*, pf_hdr), 1, 3);
              else if (pf_kind == 1u)
                __builtin_prefetch(___CAST(const void*, pf_hdr), 0, 3);
            }
        }
#endif
      ___GC_MARK_ONE_CELL_BODY
    }

  if (tail_count != 0)
    {
      work->tail_started_ += tail_count;
      work->tail_completed_ += tail_count;
    }
#ifdef ___GC_FUSED_ARENA_COPY
  gc_mark_budget_flush(work, census_rem);
#else
  if (local_copied_words != 0)
    {
      work->copied_words += local_copied_words;
      work->copied_source_words += local_copied_words;
    }
#endif
  work->arena.cursor = alloc;
}
#endif

#undef ___GC_MARK_SINGLE_WORKER
#undef ___GC_WAIT_FORW_IN_PROGRESS
#undef ___GC_STORE_FINAL_FORW
#undef ___GC_CAS_CLAIM_OR_RETRY
#undef ___GC_SEC_IS_DEST_ACQ
#undef ___GC_MARK_CONSISTENCY_ELSE
#undef ___GC_MARK_MATURE_SKIP_FAST
#undef ___GC_MARK_VALIDATE_OLD_OBJ
#undef ___GC_MARK_COPY_MOVABLE
#undef ___GC_MARK_ONE_CELL_BODY
#ifdef ___GC_FUSED_ARENA_COPY
#undef ___GC_FUSED_ARENA_COPY
#endif

#ifndef ENABLE_CONSISTENCY_CHECKS
/* Inline zero-prologue pre-filter: trims leading and trailing immediates,
 * cached non-evacuating mature pointers, permanent objects, and finalized
 * forwarding pointers before invoking the large-frame mark_array_slow path. */
static inline void mark_array
   (___collector_worker *work,
    ___WORD *start,
    ___WORD n)
{
  if (__builtin_expect(n <= 0, 0))
    return;
  if (__builtin_expect(work != 0 && work->census == 0, 1))
    {
      const ___UWORD fast_m_span = work->round_fast_m_span_;
      const ___SIZE_TS round_ep = work->round_epoch_;
      const ___UWORD mskip_lo =
        (fast_m_span != 0 && work->mature_skip_epoch_ == round_ep)
          ? work->mature_skip_bases_[0]
          : 0;
      const ___SIZE_TS half_bytes = (___MSECTION_SIZE >> 1) * ___WS;
#if !defined(___USE_HANDLES) && !defined(___GAMBIT_REST_OBSERVATION)
      const int single_worker = work->round_single_worker_;
#endif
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
#endif
      while (n > 0)
        {
          ___WORD obj = *start;
          if (!___MEM_ALLOCATED(obj))
            {
              start++;
              n--;
              continue;
            }
          if (mskip_lo != 0 &&
              ___CAST(___UWORD, ___BODY0(obj) - 1) - mskip_lo < half_bytes)
            {
              start++;
              n--;
              continue;
            }
#if !defined(___USE_HANDLES) && !defined(___GAMBIT_REST_OBSERVATION)
          if (round_ep != 0)
            {
              ___WORD head = load_copy_source_header_fast(single_worker, ___BODY0(obj));
              int head_typ = ___HD_TYP(head);
              if (head_typ == ___PERM)
                {
                  start++;
                  n--;
                  continue;
                }
              if (___TESTTYPE(head_typ, ___FORW) && head != ___GC_FWD_IN_PROGRESS)
                {
                  *start = ___TAG(___UNTAG_AS(head, ___FORW), ___TYP(obj));
                  start++;
                  n--;
                  continue;
                }
            }
#endif
          break;
        }
      if (n == 0)
        return;
#if !defined(___NAN_BOXING) && (!defined(___FLONUM_SELF_TAGGING_TAGS) || ___FLONUM_SELF_TAGGING_TAGS <= 2)
      while (n >= 4 && ___conc_scan_quad_all_imm(
                         ___CAST(uint64_t, ___CAST(___UWORD, start[n - 4])),
                         ___CAST(uint64_t, ___CAST(___UWORD, start[n - 3])),
                         ___CAST(uint64_t, ___CAST(___UWORD, start[n - 2])),
                         ___CAST(uint64_t, ___CAST(___UWORD, start[n - 1]))))
        {
          n -= 4;
        }
      if (n == 0)
        return;
#endif
      while (n > 1)
        {
          ___WORD obj = start[n - 1];
          if (!___MEM_ALLOCATED(obj))
            {
              n--;
              continue;
            }
          if (mskip_lo != 0 &&
              ___CAST(___UWORD, ___BODY0(obj) - 1) - mskip_lo < half_bytes)
            {
              n--;
              continue;
            }
          break;
        }
    }
  mark_array_slow(work, start, n);
}
#endif


/* End internal memory fragment. */
