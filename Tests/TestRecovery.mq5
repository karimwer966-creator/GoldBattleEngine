#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "../Execution/ExecRecovery.mqh"
#include "../Execution/TradeExecutor.mqh"
#include "TestFramework.mqh"

// Phase 4b — recovery: R1..R8.
//
// WRITTEN, UNEXECUTED. No MQL5 toolchain exists in the authoring environment.
//
// GBE_Reconcile is PURE, so these cases build a broker snapshot as data and
// assert the verdicts. That is a real test of the decision logic; it is not a
// test of the terminal plumbing around it.

const ulong  MAGIC  = 20261201;
const string SYMBOL = "XAUUSD";

void MkBroker(BrokerPosition &b, const ulong tk, const int dir,
              const double sl, const double tp, const double vol,
              const ulong magic = 0, const string sym = "", const long open_bar = -1)
{
   b.Reset();
   b.ticket = tk;
   b.direction = dir;
   b.sl = sl;
   b.tp = tp;
   b.volume = vol;
   b.magic = (magic == 0) ? MAGIC : magic;
   b.symbol = (sym == "") ? SYMBOL : sym;
   b.open_bar = open_bar;
}

int CountVerdict(const ReconResult &r, const int verdict)
{
   int n = 0;
   for(int i = 0; i < ArraySize(r.items); i++)
      if(r.items[i].verdict == verdict) n++;
   return n;
}

// ---------------------------------------------------------------------------
// R1. One open position, file agrees: keep it, then close it by timeout.
// ---------------------------------------------------------------------------
void TestR1KeepAndResume()
{
   Print("-- R1: one open position, kept, timeout still closes it");

   BrokerPosition broker[1];
   MkBroker(broker[0], 500, (int)GBE_BUY, 1990.0, 2020.0, 0.10, MAGIC, SYMBOL, 100);

   ulong persisted[1] = { 500 };

   const ReconResult r = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 1, 90);
   CHECK(r.kept == 1);
   CHECK(r.adopted == 0);
   CHECK(r.orphans == 0);
   CHECK(r.ghosts == 0);
   CHECK(!r.orphan_blocking);
   CHECK(GBE_ReconOpenCount(r) == 1);
   CHECK(r.floor_bar == 100);              // broker's open_bar beats file floor 90

   // Now drive the executor: adopt on a mock gateway, then let the timeout close.
   ExecParams p;
   p.Reset();
   p.enabled = true; p.gateway = GBE_GW_DRYRUN;
   p.max_open = 1; p.timeout_bars = 2; p.close_confirm_bars = 0; p.dedup_bars = 0;
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);
   gw.RestoreOpen(500, (int)GBE_BUY, 1990.0, 2020.0, 2000.0, 100);
   CHECK(gw.OpenCount() == 1);

   // Bar = 100. Two bars later the timeout fires.
   RiskResult none; none.Reset();
   for(long b = 100; b <= 102; b++)
      x.OnBar(none, gw, 1, 2000.0, 2000.0);

   CHECK(gw.OpenCount() == 0);             // G1
   CHECK(x.ClosedByTimeout() == 1);
   CHECK(x.Closed() == 1);                 // exactly one close
   CHECK(gw.Balanced());
}

// ---------------------------------------------------------------------------
// R2. Zero positions, valid file: nothing adopted, nothing blocked.
// ---------------------------------------------------------------------------
void TestR2NoPositions()
{
   Print("-- R2: empty file and empty broker: nothing to do");

   BrokerPosition broker[0];
   ulong persisted[0];

   const ReconResult r = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 0, 777);
   CHECK(r.kept == 0 && r.adopted == 0 && r.orphans == 0 && r.ghosts == 0);
   CHECK(!r.orphan_blocking);
   CHECK(GBE_ReconOpenCount(r) == 0);
   CHECK(ArraySize(r.items) == 0);
   CHECK(r.floor_bar == 777);              // the file floor is preserved
}

// ---------------------------------------------------------------------------
// R3. Corrupt/absent file but a protected broker position: ADOPT.
// ---------------------------------------------------------------------------
void TestR3AdoptOrphan()
{
   Print("-- R3: file lost, broker position has SL/TP -> adopted, protection kept");

   BrokerPosition broker[1];
   MkBroker(broker[0], 900, (int)GBE_SELL, 2010.0, 1980.0, 0.10, MAGIC, SYMBOL, 55);

   ulong persisted[0];                     // nothing loaded (corrupt file)

   const ReconResult r = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 0, -1);
   CHECK(r.adopted == 1);
   CHECK(r.kept == 0);
   CHECK(r.orphans == 0);
   CHECK(!r.orphan_blocking);              // a protected orphan is safe to run
   CHECK(GBE_ReconOpenCount(r) == 1);

   // SL/TP came from the BROKER, not from anywhere else.
   CHECK(r.items[0].sl == 2010.0);
   CHECK(r.items[0].tp == 1980.0);
   CHECK(r.items[0].direction == (int)GBE_SELL);
}

// ---------------------------------------------------------------------------
// R4. Broker position with NO protection: not adopted, and ALL intents blocked.
// ---------------------------------------------------------------------------
void TestR4OrphanNoProtection()
{
   Print("-- R4: orphan without SL/TP is not adopted and blocks every intent");

   BrokerPosition broker[1];
   MkBroker(broker[0], 901, (int)GBE_BUY, 0.0, 0.0, 0.10, MAGIC, SYMBOL, 60);

   ulong persisted[0];

   const ReconResult r = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 0, -1);
   CHECK(r.adopted == 0);                  // NOT adopted
   CHECK(r.orphans == 1);
   CHECK(r.orphan_blocking);               // blocking is ON
   CHECK(GBE_ReconOpenCount(r) == 0);      // contributes no capacity

   // The executor refuses everything while blocking.
   ExecParams p;
   p.Reset();
   p.enabled = true; p.gateway = GBE_GW_DRYRUN;
   p.max_open = 5; p.timeout_bars = 5; p.dedup_bars = 0;
   CTradeExecutor x;
   CHECK(x.Init(p));
   CHECK(!x.OrphanBlocking());

   x.SetOrphanBlocking(true);
   CHECK(x.OrphanBlocking());

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   RiskResult ok;
   ok.Reset();
   ok.approved = true;
   ok.direction = GBE_BUY;
   ok.volume = 0.10;
   ok.price = 2000.0;
   ok.sl_price = 1990.0;
   ok.tp_price = 2020.0;
   ok.evidence_count = 0;

   for(int i = 0; i < 10; i++)
   {
      x.OnBar(ok, gw, 1, 2000.0, 2000.0);
      CHECK(x.LastReason() == GBE_EXEC_R_ORPHAN_BLOCKED);
   }
   CHECK(x.Filled() == 0);
   CHECK(gw.OpenCount() == 0);

   // Q16: the rule is (c) -- refuse until it is gone, never retry adoption.
   for(int i = 0; i < 10; i++)
   {
      x.OnBar(ok, gw, 1, 2000.0, 2000.0);
      CHECK(x.LastReason() == GBE_EXEC_R_ORPHAN_BLOCKED);
   }
   CHECK(x.Filled() == 0);

   // And it lifts only when told it is gone.
   x.SetOrphanBlocking(false);
   x.OnBar(ok, gw, 1, 2000.0, 2000.0);
   CHECK(x.LastReason() == GBE_EXEC_R_OK);
   CHECK(x.Filled() == 1);
}

// ---------------------------------------------------------------------------
// R5. File says a ticket exists, broker does not have it: GHOST, no close line.
// ---------------------------------------------------------------------------
void TestR5GhostDropped()
{
   Print("-- R5: a ticket in the file that the broker does not have is dropped");

   BrokerPosition broker[0];               // broker has nothing
   ulong persisted[2] = { 700, 701 };

   const ReconResult r = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 2, 123);
   CHECK(r.ghosts == 2);
   CHECK(r.kept == 0 && r.adopted == 0);
   CHECK(GBE_ReconOpenCount(r) == 0);      // nothing left open
   CHECK(CountVerdict(r, GBE_RECON_GHOST) == 2);
   // A ghost is dropped, never closed: there is no close verdict anywhere.
   CHECK(CountVerdict(r, GBE_RECON_ADOPT) == 0);
}

// ---------------------------------------------------------------------------
// R6. Idempotency: the same inputs always give the same answer.
// ---------------------------------------------------------------------------
void TestR6Idempotent()
{
   Print("-- R6: reconciliation is idempotent");

   BrokerPosition broker[3];
   MkBroker(broker[0], 10, (int)GBE_BUY,  1990.0, 2020.0, 0.10, MAGIC, SYMBOL, 40);
   MkBroker(broker[1], 11, (int)GBE_SELL, 2010.0, 1980.0, 0.10, MAGIC, SYMBOL, 45);
   MkBroker(broker[2], 12, (int)GBE_BUY,  0.0,    0.0,    0.10, MAGIC, SYMBOL, 50);

   ulong persisted[2] = { 10, 99 };        // 10 kept, 99 ghost

   const ReconResult a = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 2, 30);
   const ReconResult b = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 2, 30);

   CHECK(a.kept == b.kept);
   CHECK(a.adopted == b.adopted);
   CHECK(a.orphans == b.orphans);
   CHECK(a.ghosts == b.ghosts);
   CHECK(a.foreign == b.foreign);
   CHECK(a.orphan_blocking == b.orphan_blocking);
   CHECK(a.floor_bar == b.floor_bar);
   CHECK(GBE_ReconOpenCount(a) == GBE_ReconOpenCount(b));
   CHECK(ArraySize(a.items) == ArraySize(b.items));
   for(int i = 0; i < ArraySize(a.items); i++)
   {
      CHECK(a.items[i].ticket == b.items[i].ticket);
      CHECK(a.items[i].verdict == b.items[i].verdict);
   }

   // The shape of this particular case, asserted once.
   CHECK(a.kept == 1);            // 10
   CHECK(a.ghosts == 1);          // 99
   CHECK(a.orphans == 1);         // 12, no protection
   CHECK(a.orphan_blocking);
}

// ---------------------------------------------------------------------------
// R7. Foreign magic / wrong symbol: warned only, never adopted, never blocking.
// ---------------------------------------------------------------------------
void TestR7Foreign()
{
   Print("-- R7: a foreign-magic position is ignored, and does not block trading");

   BrokerPosition broker[2];
   MkBroker(broker[0], 800, (int)GBE_BUY,  1990.0, 2020.0, 0.10, 99999999UL, SYMBOL);
   MkBroker(broker[1], 801, (int)GBE_BUY,  1990.0, 2020.0, 0.10, MAGIC, "EURUSD");

   ulong persisted[0];

   const ReconResult r = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 0, -1);
   CHECK(r.foreign == 2);
   CHECK(r.adopted == 0);
   CHECK(r.kept == 0);
   CHECK(r.orphans == 0);
   CHECK(!r.orphan_blocking);              // a foreign position is not our problem
   CHECK(GBE_ReconOpenCount(r) == 0);      // and does not consume our capacity
   CHECK(CountVerdict(r, GBE_RECON_FOREIGN) == 2);
}

// ---------------------------------------------------------------------------
// R8 — DELETED (B2, Option A).
// ---------------------------------------------------------------------------
// R8 asserted stale_inflight_kept / stale_inflight_closed. Neither could ever
// fire: m_close_in_flight is not persisted, so every restart presented an empty
// in-flight set. The test passed because it CONSTRUCTED the unreachable state by
// hand, which is a coverage illusion -- it proved the classification worked on
// input production can never produce.
//
// B2 resolution: the code path is deleted, not persisted. A close lives at most
// close_confirm_bars (= timeout_bars) bars; a position that outlives a restart is
// covered by KEEP/ADOPT (the broker still has it) or GHOST (it does not).
//
// What replaces it is the assertion that the unreachable state is now
// UNREPRESENTABLE: there is no in-flight parameter to pass.
void TestR8StaleInflightRemoved()
{
   Print("-- R8 (B2): the stale-in-flight path is gone, not merely untested");

   BrokerPosition broker[1];
   MkBroker(broker[0], 60, (int)GBE_BUY, 1990.0, 2020.0, 0.10, MAGIC, SYMBOL, 20);

   ulong persisted[1] = { 60 };

   // The signature no longer has an in-flight set. A ticket that WAS in flight
   // at the previous shutdown is now simply KEEP (broker has it) ...
   const ReconResult r = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 1, 10);
   CHECK(r.kept == 1);
   CHECK(r.ghosts == 0);
   CHECK(GBE_ReconOpenCount(r) == 1);

   // ... and a ticket that is gone is GHOST (broker does not have it).
   BrokerPosition none[0];
   const ReconResult g = GBE_Reconcile(MAGIC, SYMBOL, none, persisted, 1, 10);
   CHECK(g.kept == 0);
   CHECK(g.ghosts == 1);
   CHECK(GBE_ReconOpenCount(g) == 0);
}

// ---------------------------------------------------------------------------
// R9 (Q14). A stale FILE floor must not make a newer broker position "foreign".
// ---------------------------------------------------------------------------
void TestR9StaleFloorAdopts()
{
   Print("-- R9: a stale file floor does not cause a newer position to be dropped");

   // File says last_bar = 2026.01.01 (a bar index); the broker has a position
   // opened later. The file is merely out of date -- it must NOT be used as an
   // authority on existence, only as a lower bound for the floor.
   BrokerPosition broker[1];
   MkBroker(broker[0], 950, (int)GBE_BUY, 1990.0, 2020.0, 0.10, MAGIC, SYMBOL, 5000);

   ulong persisted[0];
   const long file_floor = 1000;           // older than the position

   const ReconResult r = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 0, file_floor);
   CHECK(r.adopted == 1);                  // (b) trust the broker, adopt
   CHECK(r.ghosts == 0);
   CHECK(!r.orphan_blocking);
   CHECK(r.floor_bar == 5000);             // the floor ADVANCED past the file
   CHECK(r.floor_bar > file_floor);
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   Print("=== TestRecovery (Phase 4b — broker-truth reconciliation, R1..R9) ===");
   Print("=== WRITTEN-UNEXECUTED in the authoring environment: no MQL5 toolchain ===");
   TestR1KeepAndResume();
   TestR2NoPositions();
   TestR3AdoptOrphan();
   TestR4OrphanNoProtection();
   TestR5GhostDropped();
   TestR6Idempotent();
   TestR7Foreign();
   TestR8StaleInflight();
   TestR9StaleFloorAdopts();
   GBE_Summary();
}
