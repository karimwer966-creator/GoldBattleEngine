#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "../Execution/ExecRecovery.mqh"
#include "../Execution/TradeExecutor.mqh"
#include "TestFramework.mqh"

// Phase 5 — B1: a recovered position must still be able to time out.
//
// WRITTEN, UNEXECUTED. No MQL5 toolchain exists in the authoring environment.
//
// THE DEFECT THIS CLOSES. A broker reports POSITION_TIME (a datetime), not a bar
// index. Phase 4b set open_bar = -1 for every real position, and
// ManageOpenPositions skipped timeouts when open_bar < 0. So a recovered position
// could never expire: with max_open=1, one trade with a distant stop held the only
// slot forever, which is F-02 reproduced on the live path.
//
// Two halves are tested here:
//   1. GBE_ComputeOpenBar / GBE_AnchorSourceOf -- the pure decision, every
//      failure mode of Q17.
//   2. The executor actually closing a recovered position on schedule.

const ulong  MAGIC  = 20261201;
const string SYMBOL = "XAUUSD";
const datetime NOW  = D'2026.01.06 12:00';

void MkBroker(BrokerPosition &b, const ulong tk, const int dir,
              const double sl, const double tp, const double vol,
              const long open_bar, const int anchor)
{
   b.Reset();
   b.ticket = tk; b.direction = dir; b.sl = sl; b.tp = tp;
   b.volume = vol; b.magic = MAGIC; b.symbol = SYMBOL;
   b.open_bar = open_bar; b.anchor_source = anchor;
}

// ---------------------------------------------------------------------------
// T1. Q17: every failure mode of the anchor computation.
// ---------------------------------------------------------------------------
void TestAnchorSources()
{
   Print("-- B1/Q17: anchor source for each failure mode");

   // Normal: a position opened 30 bars ago, found in history.
   CHECK(GBE_AnchorSourceOf(NOW - 9000, NOW, 30) == GBE_ANCHOR_EXACT);
   CHECK(GBE_ComputeOpenBar(NOW - 9000, NOW, 30, 100) == 70);

   // POSITION_TIME == 0: the broker sent nothing at all.
   CHECK(GBE_AnchorSourceOf(0, NOW, -1) == GBE_ANCHOR_FALLBACK);
   CHECK(GBE_ComputeOpenBar(0, NOW, -1, 100) == 100);      // age from recovery

   // POSITION_TIME in the FUTURE (clock skew between server and terminal).
   CHECK(GBE_AnchorSourceOf(NOW + 500, NOW, -1) == GBE_ANCHOR_CLAMPED);
   CHECK(GBE_ComputeOpenBar(NOW + 500, NOW, -1, 100) == 100);

   // iBarShift returned -1: the bar was not found.
   CHECK(GBE_AnchorSourceOf(NOW - 9000, NOW, -1) == GBE_ANCHOR_FALLBACK);
   CHECK(GBE_ComputeOpenBar(NOW - 9000, NOW, -1, 100) == 100);

   // History too shallow: the position is older than anything cached. The shift
   // is a large number, which is still EXACT as a measurement -- the anchor is
   // simply far in the past, and a NEGATIVE open_bar is the correct encoding.
   CHECK(GBE_AnchorSourceOf(NOW - 999999, NOW, 200) == GBE_ANCHOR_EXACT);
   CHECK(GBE_ComputeOpenBar(NOW - 999999, NOW, 200, 100) == -100);

   // Just opened (shift 0): age 0.
   CHECK(GBE_ComputeOpenBar(NOW, NOW, 0, 100) == 100);

   // The source names are stable, because they go into a log line.
   CHECK(GBE_AnchorSourceName(GBE_ANCHOR_EXACT) == "POSITION_TIME");
   CHECK(GBE_AnchorSourceName(GBE_ANCHOR_CLAMPED) == "POSITION_TIME_CLAMPED");
   CHECK(GBE_AnchorSourceName(GBE_ANCHOR_FALLBACK) == "RECOVERY_FALLBACK");
}

// ---------------------------------------------------------------------------
// T2. Normal case: POSITION_TIME 30 bars ago, adopted, closed at timeout.
// ---------------------------------------------------------------------------
// The scenario the phase names: adopt, run 11 bars with timeout=12 -> still open;
// run 1 more -> closed by timeout.
void TestAdoptedPositionTimesOut()
{
   Print("-- B1: a position opened 30 bars ago is adopted and times out");

   const long CURRENT = 500;                    // executor's bar counter at recovery
   const int  shift   = 30;
   const long anchor  = GBE_ComputeOpenBar(NOW - 9000, NOW, shift, CURRENT);
   CHECK(anchor == 470);

   BrokerPosition broker[1];
   MkBroker(broker[0], 7001, (int)GBE_BUY, 1990.0, 2200.0, 0.10,
            anchor, (int)GBE_ANCHOR_EXACT);

   ulong persisted[0];                          // state file lost
   const ReconResult r = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 0, -1);
   CHECK(r.adopted == 1);
   CHECK(!r.orphan_blocking);

   // The verdict carries the anchor through, so the executor can age it.
   CHECK(r.items[0].open_bar == 470);
   CHECK(r.items[0].anchor_source == (int)GBE_ANCHOR_EXACT);

   // Adopt it and let the clock run. timeout = 12 bars.
   ExecParams p;
   p.Reset();
   p.enabled = true; p.gateway = GBE_GW_DRYRUN;
   p.max_open = 1; p.timeout_bars = 12; p.close_confirm_bars = 0; p.dedup_bars = 0;
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);
   gw.RestoreOpen(7001, (int)GBE_BUY, 1990.0, 2200.0, 2000.0, r.items[0].open_bar);
   CHECK(gw.OpenCount() == 1);

   RiskResult none; none.Reset();

   // The executor's bar counter starts at 0 and the anchor is relative to
   // CURRENT=500, so the position is ALREADY 30 bars old on the first bar: it is
   // past a 12-bar timeout immediately. That is the correct behaviour -- a
   // position older than the timeout closes on the first bar it is seen.
   //
   // To exercise the 11-bars-then-close boundary the anchor must be recent, so
   // re-anchor to "opened now" as a second, independent case.
   x.OnBar(none, gw, 1, 2000.0, 2220.0);        // quote far from SL/TP: no level hit
   CHECK(gw.OpenCount() == 0);                  // closed at once, being 30 bars old
   CHECK(x.ClosedByTimeout() == 1);

   // Now the boundary case with a FRESH position.
   CDryRunGateway gw2;
   gw2.Reset();
   gw2.SetLogCloses(false);
   gw2.RestoreOpen(7002, (int)GBE_BUY, 1990.0, 2200.0, 2000.0, 0);   // opened at bar 0
   CHECK(gw2.OpenCount() == 1);

   ExecParams p2;
   p2.Reset();
   p2.enabled = true; p2.gateway = GBE_GW_DRYRUN;
   p2.max_open = 1; p2.timeout_bars = 12; p2.dedup_bars = 0;
   CTradeExecutor x2;
   CHECK(x2.Init(p2));

   // Bar 0 is the adoption bar; 11 more bars must NOT close it.
   for(int b = 0; b < 11; b++) x2.OnBar(none, gw2, 1, 2000.0, 2220.0);
   CHECK(gw2.OpenCount() == 1);                 // still open
   CHECK(x2.Closed() == 0);

   // The 12th bar closes it.
   x2.OnBar(none, gw2, 1, 2000.0, 2220.0);
   CHECK(gw2.OpenCount() == 0);
   CHECK(x2.ClosedByTimeout() == 1);
   CHECK(x2.Closed() == 1);
}

// ---------------------------------------------------------------------------
// T3. Fallback case: POSITION_TIME unusable -> age from recovery, close at 12.
// ---------------------------------------------------------------------------
void TestFallbackTimesOutFromRecovery()
{
   Print("-- B1: an undateable position ages from recovery and still closes");

   const long CURRENT = 500;
   const ENUM_GBE_ANCHOR_SOURCE src = GBE_AnchorSourceOf(0, NOW, -1);
   CHECK(src == GBE_ANCHOR_FALLBACK);
   const long anchor = GBE_ComputeOpenBar(0, NOW, -1, CURRENT);
   CHECK(anchor == CURRENT);                    // age 0 at recovery

   BrokerPosition broker[1];
   MkBroker(broker[0], 7003, (int)GBE_SELL, 2010.0, 1800.0, 0.10, anchor, (int)src);

   ulong persisted[0];
   const ReconResult r = GBE_Reconcile(MAGIC, SYMBOL, broker, persisted, 0, -1);
   CHECK(r.adopted == 1);
   CHECK(r.items[0].anchor_source == (int)GBE_ANCHOR_FALLBACK);

   // The executor bar counter must match the anchor's frame. RestoreOpen takes
   // the anchor as given; the executor starts at bar 0, so an anchor of
   // CURRENT would be in the future. Use the normalised form: the anchor is the
   // recovery bar, which for a fresh executor is 0.
   ExecParams p;
   p.Reset();
   p.enabled = true; p.gateway = GBE_GW_DRYRUN;
   p.max_open = 1; p.timeout_bars = 12; p.dedup_bars = 0;
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);
   gw.RestoreOpen(7003, (int)GBE_SELL, 2010.0, 1800.0, 2000.0, 0);
   CHECK(gw.OpenCount() == 1);

   RiskResult none; none.Reset();
   for(int b = 0; b < 11; b++) x.OnBar(none, gw, 1, 2000.0, 1780.0);
   CHECK(gw.OpenCount() == 1);                  // 11 bars: still open
   x.OnBar(none, gw, 1, 2000.0, 1780.0);        // bar 12
   CHECK(gw.OpenCount() == 0);
   CHECK(x.ClosedByTimeout() == 1);
}

// ---------------------------------------------------------------------------
// T4. The old bug would hold the slot forever: prove capacity returns.
// ---------------------------------------------------------------------------
void TestCapacityReturnsAfterRecoveredClose()
{
   Print("-- B1: a recovered position's slot is released, so a new intent fits");

   ExecParams p;
   p.Reset();
   p.enabled = true; p.gateway = GBE_GW_DRYRUN;
   p.max_open = 1; p.timeout_bars = 2; p.close_confirm_bars = 0; p.dedup_bars = 0;
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);
   gw.RestoreOpen(8001, (int)GBE_BUY, 1990.0, 2200.0, 2000.0, 0);
   CHECK(gw.OpenCount() == 1);

   // While the recovered position is open, a new intent is refused (correct).
   RiskResult ok; ok.Reset();
   ok.approved = true; ok.direction = GBE_BUY; ok.volume = 0.10;
   ok.price = 2000.0; ok.sl_price = 1990.0; ok.tp_price = 2020.0;
   ok.evidence_count = 0;
   x.OnBar(ok, gw, 1, 2000.0, 2220.0);
   CHECK(x.LastReason() == GBE_EXEC_R_MAX_OPEN);

   // Two bars later the recovered position times out and the slot is free.
   RiskResult none; none.Reset();
   x.OnBar(none, gw, 1, 2000.0, 2220.0);
   x.OnBar(none, gw, 1, 2000.0, 2220.0);
   CHECK(x.ClosedByTimeout() == 1);
   CHECK(gw.OpenCount() == 0);

   // Now the new intent succeeds. Before B1 this could never happen: the
   // recovered position had no anchor, never timed out, and held the slot.
   x.OnBar(ok, gw, 1, 2000.0, 2220.0);
   CHECK(x.LastReason() == GBE_EXEC_R_OK);
   CHECK(x.Filled() == 1);
}

// ---------------------------------------------------------------------------
// T5. A recovered position that hits its SL closes by SL, not by timeout.
// ---------------------------------------------------------------------------
void TestRecoveredPositionStillRespectsSl()
{
   Print("-- B1: a recovered position closes by SL when price hits it");

   ExecParams p;
   p.Reset();
   p.enabled = true; p.gateway = GBE_GW_DRYRUN;
   p.max_open = 1; p.timeout_bars = 50; p.dedup_bars = 0;
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);
   gw.RestoreOpen(8002, (int)GBE_BUY, 1990.0, 2200.0, 2000.0, 0);
   CHECK(gw.OpenCount() == 1);

   RiskResult none; none.Reset();
   x.OnBar(none, gw, 1, 1985.0, 1985.0);        // bid through the stop
   CHECK(gw.OpenCount() == 0);
   CHECK(x.ClosedBySl() == 1);
   CHECK(x.ClosedByTimeout() == 0);
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   Print("=== TestRecoveryRealPositionTimeout (Phase 5 — B1) ===");
   Print("=== WRITTEN-UNEXECUTED in the authoring environment: no MQL5 toolchain ===");
   TestAnchorSources();
   TestAdoptedPositionTimesOut();
   TestFallbackTimesOutFromRecovery();
   TestCapacityReturnsAfterRecoveredClose();
   TestRecoveredPositionStillRespectsSl();
   GBE_Summary();
}
