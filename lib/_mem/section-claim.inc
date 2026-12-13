/* Allocator stack claim. One definition for publication and admission. */
#ifndef ___SECTION_CLAIM_INC
#define ___SECTION_CLAIM_INC

/* Private ownership per semispace. Keep the public msection prefix and
 * its scan bitmap unchanged. Old and destination claims can coexist until
 * the collector has drained every old-space reader. */
enum stack_claim_state { STACK_UNCLAIMED, STACK_ACTIVE, STACK_PARKED, STACK_REUSABLE };

typedef struct section_claim
{
  ___processor_state stack_owner;
  ___WORD *stack_floor;
  ___WORD *parked_top, *parked_break;
  ___WORD *raw_low, *raw_high, *raw_wrap_low;
  unsigned char *raw_marks;
  ___msection *reuse_next;
  ___msection *parked_next;
  ___SIZE_TS parked_words;
  enum stack_claim_state stack_state;
  unsigned raw_live_spans;
  unsigned heap_used;
  unsigned source_pins;
  unsigned raw_marks_zeroed;
} section_claim;

/* Two bits per word in each half. The map is initialized on first
 * publication. Clearing the claim makes stale map bytes unreachable. */
#define RAW_STACK_MAP_BYTES (((___MSECTION_SIZE>>1)+3)/4)
#define SECTION_CLAIM_TAIL_BYTES \
  ((2*sizeof(section_claim)+2*RAW_STACK_MAP_BYTES+___WS-1) & ~(___CAST(___SIZE_T,___WS)-1))
#define SECTION_CARD_COUNT ___msection_card_count(___MSECTION_SIZE)
#define SECTION_CARD_BYTES (___msection_card_words(___MSECTION_SIZE)*___WS)
#define SECTION_CARD_START_BYTES \
  ((SECTION_CARD_COUNT + ___WS - 1) & ~(___CAST(___SIZE_T,___WS) - 1))
/* Per-section concurrent Major mark bitmap: 1 bit per word in the active half. */
#define SECTION_MAJOR_MARK_WORDS \
  ((((___MSECTION_SIZE >> 1) + ___WORD_WIDTH - 1) / ___WORD_WIDTH))
#define SECTION_MAJOR_MARK_BYTES (SECTION_MAJOR_MARK_WORDS * ___WS)
/* Per-section 2-bit LXR deferred-RC side-table (512 lines -> 128 bytes on 64-bit). */
#define SECTION_LXR_DRC_BYTES \
  (((((8 * ___WORD_WIDTH) + 3) / 4) + ___WS - 1) & ~(___CAST(___SIZE_T, ___WS) - 1))
#define SECTION_BYTES \
  (___sizeof_msection(___MSECTION_SIZE)+SECTION_CLAIM_TAIL_BYTES+SECTION_CARD_BYTES+SECTION_CARD_START_BYTES+SECTION_MAJOR_MARK_BYTES+SECTION_LXR_DRC_BYTES)
#define ___GC_CARD_NO_OBJ_START 0xFFu

static inline section_claim *section_claim_at(___msection *section, ___SIZE_TS offset)
{
  return ((section_claim *)(section->base+___MSECTION_SIZE+
                          ___msection_scan_words(___MSECTION_SIZE)))+
    (offset != 0);
}

static inline ___VOLATILE ___WORD *section_card_bits(___msection *section)
{
  char *tail = ___CAST(char*, section->base+___MSECTION_SIZE+
                       ___msection_scan_words(___MSECTION_SIZE));
  return ___CAST(___VOLATILE ___WORD*, tail + SECTION_CLAIM_TAIL_BYTES);
}

static inline unsigned char *section_card_starts(___msection *section)
{
  char *tail = ___CAST(char*, section->base+___MSECTION_SIZE+
                       ___msection_scan_words(___MSECTION_SIZE));
  return ___CAST(unsigned char*, tail + SECTION_CARD_BYTES + SECTION_CLAIM_TAIL_BYTES);
}

static inline ___VOLATILE ___WORD *section_major_mark_bits(___msection *section)
{
  char *tail = ___CAST(char*, section->base+___MSECTION_SIZE+
                       ___msection_scan_words(___MSECTION_SIZE));
  return ___CAST(___VOLATILE ___WORD*,
                 tail + SECTION_CLAIM_TAIL_BYTES + SECTION_CARD_BYTES + SECTION_CARD_START_BYTES);
}

/* Read-only bitmap check for concurrent major marking: returns 1 iff hdr_addr
 * inside non-evacuating mature section `sec` (whose active half begins at
 * `sec_lo`) does not require shading (static cohort, wrong epoch, allocated
 * above the snapshot boundary as BLACK, or mark bit already 1).
 * Monotonic 0->1 mark transitions make relaxed loads data-race free: a stale 0
 * falls through to the atomic shade path, while a 1 guarantees BLACK. */
static inline int major_mature_already_black_ro
   (___msection *sec,
    ___UWORD sec_lo,
    ___UWORD hdr_addr,
    ___UWORD major_epoch)
{
  ___UWORD off;
  ___VOLATILE ___WORD *mbits;
  ___SIZE_TS w;
  ___UWORD bit;

  if (sec->major_static_gen != 0 || sec->major_mark_epoch != major_epoch)
    return 1;
  off = (hdr_addr - sec_lo) >> ___LWS;
  if (off >= ___CAST(___UWORD, sec->major_snapshot_words))
    return 1;
  mbits = section_major_mark_bits(sec);
  w = ___CAST(___SIZE_TS, off / ___WORD_WIDTH);
  bit = ___CAST(___UWORD, 1) << (off & (___WORD_WIDTH - 1));
  return (___CAST(___UWORD, ___WORD_LOAD_RELAXED(&mbits[w])) & bit) != 0;
}

static inline unsigned char *section_lxr_drc_bits(___msection *section)
{
  char *tail = ___CAST(char*, section->base+___MSECTION_SIZE+
                       ___msection_scan_words(___MSECTION_SIZE));
  return ___CAST(unsigned char*,
                 tail + SECTION_CLAIM_TAIL_BYTES + SECTION_CARD_BYTES +
                 SECTION_CARD_START_BYTES + SECTION_MAJOR_MARK_BYTES);
}

static inline void record_mature_obj_start(___msection *sec, ___WORD *hdr)
{
  unsigned char *starts = section_card_starts(sec);
  ___SIZE_TS off = hdr - sec->base;
  unsigned int card = ___CAST(unsigned int, off >> ___GC_CARD_SHIFT_WORDS);
  unsigned int in_card = ___CAST(unsigned int, off & (___GC_CARD_WORDS - 1));
  if (in_card < starts[card])
    starts[card] = ___CAST(unsigned char, in_card);
}

static inline ___msection *next_copy_plan_section(___msection *cur)
{
  while (cur != 0 && cur->gc_role != 0)
    cur = cur->next;
  return cur;
}

/* Exact O(1) 2-level mature msection radix directory (read-only during
 * mutator, minor-GC marking, and concurrent major-mark epochs; rebuilt
 * exclusively during STW inside rebuild_mature_snapshot()). Because
 * SECTION_BYTES >= ___MSECTION_SIZE * ___WS (1 MiB on 64-bit), at most two
 * disjoint msections can intersect any aligned bucket. */
#define ___MATURE_RADIX_L1_BUCKETS 256u
#define ___MATURE_RADIX_L2_BITS    10u
#define ___MATURE_RADIX_L2_SIZE    (1u << ___MATURE_RADIX_L2_BITS)

typedef struct ___mature_radix_slot_struct
  {
    ___msection *s0;
    ___msection *s1;
  } ___mature_radix_slot;

typedef struct ___mature_radix_l2_struct
  {
    ___UWORD hi_tag;
    int overflow;
    struct ___mature_radix_l2_struct *next;
    struct ___mature_radix_l2_struct *pool_next;
    ___mature_radix_slot slots[___MATURE_RADIX_L2_SIZE];
  } ___mature_radix_l2;

static inline ___UWORD mature_radix_bucket(___UWORD addr)
{
#if (___WS == 8) && (___MSECTION_SIZE == 131072)
  return addr >> 20;
#else
  return addr / (___CAST(___UWORD, ___MSECTION_SIZE) * ___WS);
#endif
}

static inline ___msection *mature_radix_lookup_ro
   (___virtual_machine_state vm,
    ___UWORD addr)
{
  int nm = vm->mem.nb_msections_mature_;
  ___UWORD half_bytes = ___CAST(___UWORD, ___MSECTION_SIZE >> 1) * ___WS;
  ___mature_radix_l2 **l1;

  if (nm <= 0)
    return 0;
  if (addr - vm->mem.mature_addr_lo_ >= vm->mem.mature_addr_span_)
    return 0;

  l1 = ___CAST(___mature_radix_l2**, vm->mem.mature_radix_l1_);
  if (__builtin_expect(l1 != 0, 1))
    {
      ___UWORD bucket = mature_radix_bucket(addr);
      ___UWORD hi = bucket >> ___MATURE_RADIX_L2_BITS;
      unsigned int lo = ___CAST(unsigned int, bucket & (___MATURE_RADIX_L2_SIZE - 1u));
      ___mature_radix_l2 *l2 = l1[hi & (___MATURE_RADIX_L1_BUCKETS - 1u)];
      while (l2 != 0)
        {
          if (__builtin_expect(l2->hi_tag == hi, 1))
            {
              ___msection *s0 = l2->slots[lo].s0;
              if (s0 != 0 &&
                  addr - ___CAST(___UWORD, s0->base + s0->active_offset) < half_bytes)
                return s0;
              ___msection *s1 = l2->slots[lo].s1;
              if (s1 != 0 &&
                  addr - ___CAST(___UWORD, s1->base + s1->active_offset) < half_bytes)
                return s1;
              if (__builtin_expect(!l2->overflow, 1))
                return 0;
              break;
            }
          l2 = l2->next;
        }
      if (l2 == 0)
        return 0;
    }

  {
    ___msection **arr = vm->mem.mature_sections_;
    int lo = 0;
    int hi = nm - 1;
    ___msection *sec;
    while (lo < hi)
      {
        int mid = lo + ((hi - lo + 1) >> 1);
        if (___CAST(___UWORD, arr[mid]->base) <= addr)
          lo = mid;
        else
          hi = mid - 1;
      }
    sec = arr[lo];
    if (addr - ___CAST(___UWORD, sec->base + sec->active_offset) < half_bytes)
      return sec;
  }
  return 0;
}

/* Single-source Bloom-gated read-only mature radix probe for young-heavy cold
 * filters (SATB, scan mature-miss act 1 & 2, and mark source-miss): rejects
 * cross-core young nursery addresses in one L1 load before 3-level radix
 * traversal while keeping mature-hit-dominant callers (`wb_find_mature_section`,
 * `major_find_mature_section_ro`, `census_array`) zero-overhead. */
static inline ___msection *mature_radix_lookup_bloom_ro
   (___virtual_machine_state vm,
    ___UWORD addr)
{
  if (vm->mem.nb_msections_mature_ <= 0)
    return 0;
  if (addr - vm->mem.mature_addr_lo_ >= vm->mem.mature_addr_span_)
    return 0;
  {
    int has_tbl = (vm->mem.mature_sections_ != 0 &&
                   vm->mem.mature_sections_cap_ > 0) ? 1 : 0;
    uint64_t bword = UINT64_C(0);
    uint64_t bmask = UINT64_C(0);
    if (__builtin_expect(has_tbl != 0, 1))
      {
        const uint64_t *mbloom = ___CAST(
          const uint64_t*,
          vm->mem.mature_sections_ + vm->mem.mature_sections_cap_);
        uint64_t mbh = ___conc_mature_bloom_hash(
          ___conc_mature_bloom_block(___CAST(uint64_t, addr)));
        bword = mbloom[___conc_mature_bloom_word_idx(mbh)];
        bmask = ___conc_mature_bloom_mask(mbh);
      }
    if (!___conc_mature_radix_bloom_gate(has_tbl, bword, bmask))
      return 0;
  }
  return mature_radix_lookup_ro(vm, addr);
}

#endif
