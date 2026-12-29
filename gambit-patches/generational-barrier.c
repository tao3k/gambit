/* Exercise the scheduler tag filter across stop-the-world mode changes.
 * Evacuation tracking is normally dormant in the single-processor build. */
#include "gambit.h"
#undef NDEBUG
#include <assert.h>
#include "_mem/hint-tables.inc.c"

static ___virtual_machine_state_struct vm;
static ___msection mature;

static void check_tags (___processor_state ps, int enabled)
{
  int tag;
  for (tag = 0; tag <= ___HTMASK; tag++)
    {
      ___WORD header = (123 << ___HTB) | tag;
      int skip = enabled && (tag == ___MOVABLE1 || tag == ___PERM);
      assert (___GC_CAN_SKIP_HEADER (ps, header) == skip);
    }
}

int main (void)
{
  ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(0, &vm);
  int satb, smp;
  assert (___VMSTATE_FROM_PSTATE(ps) == &vm);
  check_tags (ps, 0);
  mature.gc_gen = 1;
  mature.gc_role = 2;
  vm.mem.evac_cand_hints_[0] = &mature;
  vm.mem.evac_cand_hint_count_ = 1;

  for (satb = 0; satb <= 1; satb++)
    for (smp = 0; smp <= 1; smp++)
      {
        int enabled = !satb && !smp;
        ps->mem.satb_active_ = satb;
        ps->mem.smp_active_ = smp;
        ___GC_SYNC_WB_FLAGS (ps);
        check_tags (ps, enabled);

        gc_arm_evac_tracked_cohort_vmstate (&vm);
        assert (mature.evac_tracked);
        assert (___GC_ATOMIC_LOAD_ACQUIRE(&vm.mem.evac_tracked_state_) == 1);
        check_tags (ps, 0);
        ___GC_ATOMIC_STORE_RELEASE(&vm.mem.evac_tracked_state_, 2);
        ___GC_SYNC_WB_FLAGS (ps);
        check_tags (ps, 0);

        gc_reset_evac_tracked_vmstate (&vm);
        assert (!mature.evac_tracked);
        assert (___GC_ATOMIC_LOAD_ACQUIRE(&vm.mem.evac_tracked_state_) == 0);
        check_tags (ps, enabled);
      }
  return 0;
}
