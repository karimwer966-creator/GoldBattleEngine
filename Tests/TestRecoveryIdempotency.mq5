#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/ExecRecovery.mqh"
#include "TestFramework.mqh"

// Phase 4b — reconciliation idempotency, run three times on one tree.
//
// WRITTEN, UNEXECUTED. No MQL5 toolchain exists in the authoring environment.
//
// Reconciliation runs on EVERY start. If it were not idempotent, a crash loop
// would silently change the executor's view of the account each time it started:
// a position could be adopted twice, counted twice, or dropped on the second
// pass after being correctly adopted on the first. This asserts that running it
// repeatedly on the same inputs converges rather than drifts.

const ulong  MAGIC  = 20261201;
const string SYMBOL = "XAUUSD";

void MkBroker(BrokerPosition &b, const ulong tk, const int dir,
              const double sl, const double tp, const double vol,
              const ulong magic, const string sym, const long open_bar)
{
   b.Reset();
   b.ticket = tk; b.direction = dir; b.sl = sl; b.tp = tp;
   b.volume = vol; b.magic = magic; b.symbol = sym; b.open_bar = open_bar;
}

// A deliberately messy tree: every verdict class appears at least once.
void BuildTree(BrokerPosition &broker[], ulong &persisted[], ulong &inflight[])
{
   ArrayResize(broker, 5);
   MkBroker(broker[0], 100, (int)GBE_BUY,  1990.0, 2020.0, 0.10, MAGIC, SYMBOL, 10);  // KEEP
   MkBroker(broker[1], 101, (int)GBE_SELL, 2010.0, 1980.0, 0.10, MAGIC, SYMBOL, 20);  // KEEP+STALE
   MkBroker(broker[2], 102, (int)GBE_BUY,  1995.0, 2015.0, 0.10, MAGIC, SYMBOL, 30);  // ADOPT
   MkBroker(broker[3], 103, (int)GBE_BUY,  0.0,    0.0,    0.10, MAGIC, SYMBOL, 40);  // ORPHAN
   MkBroker(broker[4], 104, (int)GBE_BUY,  1990.0, 2020.0, 0.10, 999UL, SYMBOL, 50);  // FOREIGN

   ArrayResize(persisted, 3);
   persisted[0] = 100;
   persisted[1] = 101;
   persisted[2] = 900;                    // GHOST

   ArrayResize(inflight, 2);
   inflight[0] = 101;                     // still open -> STALE_KEPT
   inflight[1] = 901;                     // gone, not persisted -> STALE_CLOSED
}

bool SameResult(const ReconResult &a, const ReconResult &b)
{
   if(a.kept != b.kept) return false;
   if(a.adopted != b.adopted) return false;
   if(a.orphans != b.orphans) return false;
   if(a.ghosts != b.ghosts) return false;
   if(a.foreign != b.foreign) return false;
   if(a.stale_kept != b.stale_kept) return false;
   if(a.stale_closed != b.stale_closed) return false;
   if(a.orphan_blocking != b.orphan_blocking) return false;
   if(a.floor_bar != b.floor_bar) return false;
   if(GBE_ReconOpenCount(a) != GBE_ReconOpenCount(b)) return false;
   if(ArraySize(a.items) != ArraySize(b.items)) return false;
   for(int i = 0; i < ArraySize(a.items); i++)
   {
      if(a.items[i].ticket != b.items[i].ticket) return false;
      if(a.items[i].verdict != b.items[i].verdict) return false;
      if(a.items[i].direction != b.items[i].direction) return false;
      if(a.items[i].sl != b.items[i].sl) return false;
      if(a.items[i].tp != b.items[i].tp) return false;
   }
   return true;
}

// ---------------------------------------------------------------------------
// T1. Three consecutive runs on one tree are structurally identical.
// ---------------------------------------------------------------------------
void TestThreeRunsIdentical()
{
   Print("-- Idempotency: three runs on the same tree are identical");

   BrokerPosition broker[]; ulong persisted[]; ulong inflight[];
   BuildTree(broker, persisted, inflight);

   const ReconResult r1 = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 3, inflight, 2, 5);
   const ReconResult r2 = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 3, inflight, 2, 5);
   const ReconResult r3 = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 3, inflight, 2, 5);

   CHECK(SameResult(r1, r2));
   CHECK(SameResult(r2, r3));
   CHECK(SameResult(r1, r3));

   // The expected shape, asserted once so a silent change to the rules fails here.
   CHECK(r1.kept == 2);           // 100, 101
   CHECK(r1.adopted == 1);        // 102
   CHECK(r1.orphans == 1);        // 103
   CHECK(r1.ghosts == 1);         // 900
   CHECK(r1.foreign == 1);        // 104
   CHECK(r1.stale_kept == 1);     // 101
   CHECK(r1.stale_closed == 1);   // 901
   CHECK(r1.orphan_blocking);
   CHECK(GBE_ReconOpenCount(r1) == 3);   // kept 2 + adopted 1
   CHECK(r1.floor_bar == 50);            // newest broker open_bar
}

// ---------------------------------------------------------------------------
// T2. Feeding the RESULT back in is stable: an adopted orphan is a KEEP next
//     time, and a dropped ghost does not reappear.
// ---------------------------------------------------------------------------
// This is the property that matters across a crash loop: the state written after
// run 1 must produce the same open set on run 2.
void TestConvergesAfterFirstRun()
{
   Print("-- Idempotency: feeding the result back converges");

   BrokerPosition broker[]; ulong persisted[]; ulong inflight[];
   BuildTree(broker, persisted, inflight);

   const ReconResult r1 = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 3, inflight, 2, 5);
   CHECK(GBE_ReconOpenCount(r1) == 3);

   // What the next session's state file would contain: the tickets we decided to
   // treat as open. Ghosts are gone, orphans were never adopted.
   ulong next_persisted[3];
   next_persisted[0] = 100;
   next_persisted[1] = 101;
   next_persisted[2] = 102;

   ulong no_inflight[0];
   const ReconResult r2 = GBE_Reconcile(MAGIC, SYMBOL, broker, next_persisted, 3, no_inflight, 0, r1.floor_bar);

   // 100, 101 and 102 are now in BOTH sets, so all three are KEEP and 102 is no
   // longer an adoption. Asserting the exact buckets, not just the total: a
   // total-only check would pass even if the categories had swapped.
   CHECK(r2.kept == 3);                    // 100, 101, 102
   CHECK(r2.adopted == 0);                 // 102 was adopted last run, kept now
   CHECK(GBE_ReconOpenCount(r2) == 3);     // and the COUNT is stable
   CHECK(GBE_ReconOpenCount(r2) == 3);     // and the COUNT is stable
   CHECK(r2.ghosts == 0);                  // 900 is gone for good
   CHECK(r2.stale_kept == 0);
   CHECK(r2.stale_closed == 0);
   CHECK(r2.orphans == 1);                 // 103 is STILL unprotected on the broker
   CHECK(r2.orphan_blocking);              // so trading stays blocked until a human acts
}

// ---------------------------------------------------------------------------
// T3. Order of the input arrays does not change the verdict counts.
// ---------------------------------------------------------------------------
void TestOrderIndependent()
{
   Print("-- Idempotency: input order does not change the outcome");

   BrokerPosition forward[3];
   MkBroker(forward[0], 1, (int)GBE_BUY,  1990.0, 2020.0, 0.10, MAGIC, SYMBOL, 10);
   MkBroker(forward[1], 2, (int)GBE_BUY,  0.0,    0.0,    0.10, MAGIC, SYMBOL, 20);
   MkBroker(forward[2], 3, (int)GBE_SELL, 2010.0, 1980.0, 0.10, MAGIC, SYMBOL, 30);

   BrokerPosition reverse[3];
   reverse[0] = forward[2];
   reverse[1] = forward[1];
   reverse[2] = forward[0];

   ulong persisted[1] = { 1 };
   ulong inflight[0];

   const ReconResult a = GBE_Reconcile(MAGIC, SYMBOL, forward, persisted, 1, inflight, 0, 0);
   const ReconResult b = GBE_Reconcile(MAGIC, SYMBOL, reverse, persisted, 1, inflight, 0, 0);

   CHECK(a.kept == b.kept);
   CHECK(a.adopted == b.adopted);
   CHECK(a.orphans == b.orphans);
   CHECK(a.ghosts == b.ghosts);
   CHECK(a.orphan_blocking == b.orphan_blocking);
   CHECK(GBE_ReconOpenCount(a) == GBE_ReconOpenCount(b));
   CHECK(a.floor_bar == b.floor_bar);      // max() does not care about order
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   Print("=== TestRecoveryIdempotency (Phase 4b) ===");
   Print("=== WRITTEN-UNEXECUTED in the authoring environment: no MQL5 toolchain ===");
   TestThreeRunsIdentical();
   TestConvergesAfterFirstRun();
   TestOrderIndependent();
   GBE_Summary();
}
