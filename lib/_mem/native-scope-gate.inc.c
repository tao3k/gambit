/*---------------------------------------------------------------------------*/

/*
 * NativeScopeGate lock-free custody state machine and RC publication helpers
 * for parked FFI and native scope handoffs.
 *
 * Bit layout of packed 64-bit gate word:
 *   bits [0..7]   : live   (active role permit mask, roles 0..7)
 *   bits [8..15]  : used   (monotonically spent role mask within generation)
 *   bit  [16]     : closed (1 => gate rejects new role acquisitions)
 *   bits [17..31] : actor  (15-bit owning actor identifier)
 *   bits [32..63] : generation (32-bit monotonic generation tag)
 */

#define ___NSG_LIVE_MASK        ___CAST(___U64, 0xFFULL)
#define ___NSG_USED_SHIFT       8
#define ___NSG_USED_MASK        (___CAST(___U64, 0xFFULL) << ___NSG_USED_SHIFT)
#define ___NSG_CLOSED_BIT       (___CAST(___U64, 1ULL) << 16)
#define ___NSG_ACTOR_SHIFT      17
#define ___NSG_ACTOR_MASK       (___CAST(___U64, 0x7FFFULL) << ___NSG_ACTOR_SHIFT)
#define ___NSG_GEN_SHIFT        32
#define ___NSG_OWNER_ROLES      ___CAST(___U64, (1ULL << 0) | (1ULL << 4))
#define ___NSG_MAX_GENERATION   ___CAST(___U32, 0xFFFFFFFFUL)

typedef struct ___native_scope_gate_struct {
  ___VOLATILE ___U64 state;
} ___native_scope_gate;

typedef struct ___native_scope_tag_struct {
  ___U32 generation;
  ___U16 actor;
} ___native_scope_tag;


static inline ___U64 nsg_pack
   ___P((___U32 generation,
         ___U16 actor,
         ___BOOL closed,
         ___U8 used,
         ___U8 live),
        (generation,
         actor,
         closed,
         used,
         live)
___U32 generation;
___U16 actor;
___BOOL closed;
___U8 used;
___U8 live;)
{
  return (___CAST(___U64, generation) << ___NSG_GEN_SHIFT) |
         ((___CAST(___U64, actor) & 0x7FFFULL) << ___NSG_ACTOR_SHIFT) |
         (closed ? ___NSG_CLOSED_BIT : 0ULL) |
         (___CAST(___U64, used) << ___NSG_USED_SHIFT) |
         ___CAST(___U64, live);
}


static inline ___U32 nsg_generation (___U64 word)
{
  return ___CAST(___U32, word >> ___NSG_GEN_SHIFT);
}


static inline ___U16 nsg_actor (___U64 word)
{
  return ___CAST(___U16, (word & ___NSG_ACTOR_MASK) >> ___NSG_ACTOR_SHIFT);
}


/* Initialize gate with generation=1 and owner control (0) + data (4) permits. */
___HIDDEN void gc_native_scope_gate_init
   ___P((___native_scope_gate *gate,
         ___U16 actor),
        (gate,
         actor)
___native_scope_gate *gate;
___U16 actor;)
{
  ___U64 initial = nsg_pack (1, actor, 0,
                             ___CAST(___U8, ___NSG_OWNER_ROLES),
                             ___CAST(___U8, ___NSG_OWNER_ROLES));
  ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, &gate->state),
                        ___CAST(___WORD, initial));
}


/* Acquire role permit r in [0..7] iff gate is open and role r is unused. */
___HIDDEN ___BOOL gc_native_scope_gate_acquire
   ___P((___native_scope_gate *gate,
         unsigned int role,
         ___native_scope_tag *tag_out),
        (gate,
         role,
         tag_out)
___native_scope_gate *gate;
unsigned int role;
___native_scope_tag *tag_out;)
{
  ___U64 live_bit;
  ___U64 used_bit;
  ___VOLATILE ___WORD *sp;

  if (role >= 8)
    return 0;

  live_bit = ___CAST(___U64, 1ULL) << role;
  used_bit = live_bit << ___NSG_USED_SHIFT;
  sp = ___CAST(___VOLATILE ___WORD*, &gate->state);

  for (;;)
    {
      ___U64 cur = ___CAST(___U64, ___WORD_LOAD_ACQUIRE(sp));
      ___U64 next;

      if ((cur & ___NSG_CLOSED_BIT) != 0 || (cur & used_bit) != 0)
        return 0;

      next = cur | live_bit | used_bit;
      if (___COMPARE_AND_SWAP_WORD(sp, ___CAST(___WORD, cur), ___CAST(___WORD, next))
          == ___CAST(___WORD, cur))
        {
          if (tag_out != 0)
            {
              tag_out->generation = nsg_generation (cur);
              tag_out->actor = nsg_actor (cur);
            }
          return 1;
        }
    }
}


/* Idempotent tag-guarded release: clears live bit while preserving used bit. */
___HIDDEN ___BOOL gc_native_scope_gate_release
   ___P((___native_scope_gate *gate,
         ___native_scope_tag tag,
         unsigned int role),
        (gate,
         tag,
         role)
___native_scope_gate *gate;
___native_scope_tag tag;
unsigned int role;)
{
  ___U64 live_bit;
  ___VOLATILE ___WORD *sp;

  if (role >= 8)
    return 0;

  live_bit = ___CAST(___U64, 1ULL) << role;
  sp = ___CAST(___VOLATILE ___WORD*, &gate->state);

  for (;;)
    {
      ___U64 cur = ___CAST(___U64, ___WORD_LOAD_ACQUIRE(sp));
      ___U64 next;

      if (nsg_generation (cur) != tag.generation ||
          nsg_actor (cur) != tag.actor)
        return 0; /* Stale tag is a strict no-op. */

      if ((cur & live_bit) == 0)
        return 1; /* Already released (idempotent). */

      next = cur & ~live_bit;
      if (___COMPARE_AND_SWAP_WORD(sp, ___CAST(___WORD, cur), ___CAST(___WORD, next))
          == ___CAST(___WORD, cur))
        return 1;
    }
}


/* Close gate to reject all subsequent acquisitions in this generation. */
___HIDDEN void gc_native_scope_gate_close
   ___P((___native_scope_gate *gate),
        (gate)
___native_scope_gate *gate;)
{
  ___VOLATILE ___WORD *sp = ___CAST(___VOLATILE ___WORD*, &gate->state);
  (void)___WORD_FETCH_OR_RELEASE(sp, ___CAST(___WORD, ___NSG_CLOSED_BIT));
}


/* True iff gate is closed and every live role permit has been released. */
___HIDDEN ___BOOL gc_native_scope_gate_ready
   ___P((const ___native_scope_gate *gate),
        (gate)
const ___native_scope_gate *gate;)
{
  ___U64 cur = ___CAST(___U64,
                       ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &gate->state)));
  return ((cur & ___NSG_CLOSED_BIT) != 0) && ((cur & ___NSG_LIVE_MASK) == 0);
}


/* Advance a ready gate to (generation + 1, next_actor) if below bound. */
___HIDDEN ___BOOL gc_native_scope_gate_advance
   ___P((___native_scope_gate *gate,
         ___U16 next_actor,
         ___U32 max_generation),
        (gate,
         next_actor,
         max_generation)
___native_scope_gate *gate;
___U16 next_actor;
___U32 max_generation;)
{
  ___VOLATILE ___WORD *sp = ___CAST(___VOLATILE ___WORD*, &gate->state);

  for (;;)
    {
      ___U64 cur = ___CAST(___U64, ___WORD_LOAD_ACQUIRE(sp));
      ___U32 gen = nsg_generation (cur);
      ___U64 next;

      if ((cur & ___NSG_CLOSED_BIT) == 0 ||
          (cur & ___NSG_LIVE_MASK) != 0 ||
          gen >= max_generation)
        return 0;

      next = nsg_pack (gen + 1, next_actor, 0,
                       ___CAST(___U8, ___NSG_OWNER_ROLES),
                       ___CAST(___U8, ___NSG_OWNER_ROLES));
      if (___COMPARE_AND_SWAP_WORD(sp, ___CAST(___WORD, cur), ___CAST(___WORD, next))
          == ___CAST(___WORD, cur))
        return 1;
    }
}


/* SATB-safe, release-ordered RC publication helper for native FFI roots. */
___HIDDEN void rc_freeze_publication
   ___P((___processor_state ___ps,
         void *rc_ptr,
         ___SCMOBJ val),
        (___ps,
         rc_ptr,
         val)
___processor_state ___ps;
void *rc_ptr;
___SCMOBJ val;)
{
  ___rc_header *h;
  ___SCMOBJ old_val;

  if (rc_ptr == 0)
    return;

  h = ___CAST(___rc_header*, rc_ptr) - 1;
  if (___ps != 0 && ___ps->mem.satb_active_ != 0)
    {
      old_val = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &h->data));
      if (___MEM_ALLOCATED(old_val))
        ___gc_satb_barrier_val (___ps, old_val);
    }

  ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, &h->data), val);
}

/*---------------------------------------------------------------------------*/
