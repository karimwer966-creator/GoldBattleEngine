#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "../Execution/TradeExecutor.mqh"
#include "TestFramework.mqh"

// F3 — the timeout boundary at the PRODUCTION default (12 bars).
//
// WRITTEN, UNEXECUTED. No MQL5 toolchain exists in the authoring environment.
//
// Phase 3 exercised timeout=2, which is a test value, not the shipped default.
// InpExecTimeoutBars is now 12, so the boundary that actually matters in
// production had never been tested. This file is that test, standalone, because
// it is the one number a reader will want to point at.
//
// The two off-by-one errors it rules out:
//   age >   timeout   -> closes on bar 13 (one bar too late; position over-held)
//   age >= timeout-1  -> closes on bar 11 (one bar too early; truncated trade)

const datetime TB0 = D'2025.01.06 00:00';

RiskResult MkRisk(const bool approved)
{
   RiskResult r;
   r.Reset();
   r.approved = approved;
   r.reason = approved ? GBE_RISK_R_OK : GBE_RISK_R_NO_REQUEST;
   r.direction = GBE_BUY;
   r.volume = 0.10;
   r.price = 2000.0;
   r.sl_price = 0.0;            // no stop: the timeout is the only exit
   r.tp_price = 0.0;
   r.risk_money = 10.0;
   r.risk_pct = 0.001;
   r.bar_time = TB0;
   r.tf = PERIOD_H1;
   r.kind = GBE_LEVEL_RESISTANCE;
   r.story_first_id = 1;
   r.story_last_id = 2;
   r.evidence_count = 1;
   r.evidence[0] = 1;
   return r;
}

void MkExec(ExecParams &p, const int timeout, const int max_open = 1)
{
   p.Reset();
   p.enabled = true;
   p.gateway = GBE_GW_DRYRUN;
   p.max_open = max_open;
   p.timeout_bars = timeout;
   p.dedup_bars = 0;
}

// A quote that is between any plausible levels: nothing hits, so the only thing
// that can close the position is the timeout.
const double QUIET = 2000.0;

// ---------------------------------------------------------------------------
// T1. timeout = 12: bars 1..11 stay open, bar 12 closes.
// ---------------------------------------------------------------------------
void TestBoundaryAt12()
{
   Print("-- F3: timeout_bars=12 holds through bar 11 and closes on bar 12");

   ExecParams p;
   MkExec(p, 12, 1);
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   // Bar 0: the position is opened.
   x.OnBar(MkRisk(true), gw, 1, QUIET, QUIET);
   CHECK(x.Filled() == 1);
   CHECK(gw.OpenCount() == 1);
   CHECK(x.Closed() == 0);

   // Bars 1..11 (eleven bars): age 1..11, all strictly inside the window.
   for(int b = 1; b <= 11; b++)
   {
      x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
      if(gw.OpenCount() != 1 || x.Closed() != 0)
         PrintFormat("  FAIL detail: closed early at bar %d (age %d, timeout 12) | open=%d closed=%I64d",
                     b, b, gw.OpenCount(), x.Closed());
      CHECK(gw.OpenCount() == 1);         // MUST still be open
      CHECK(x.Closed() == 0);
      CHECK(x.ClosedByTimeout() == 0);
   }

   // Bar 12: age == 12 == timeout. Exactly one close, by timeout.
   x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
   CHECK(x.Closed() == 1);
   CHECK(x.ClosedByTimeout() == 1);
   CHECK(x.ClosedBySl() == 0);
   CHECK(x.ClosedByTp() == 0);
   CHECK(gw.OpenCount() == 0);
   CHECK(x.NoDanglingPositions(gw));

   // Bars 13..24: nothing further happens, and nothing is double-counted.
   for(int b = 13; b <= 24; b++) x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
   CHECK(x.Closed() == 1);
   CHECK(x.ClosedByTimeout() == 1);
   CHECK(gw.OpenCount() == 0);

   PrintFormat("   F3: filled=%I64d closed=%I64d timeout=%I64d open=%d  (boundary bar = 12)",
               x.Filled(), x.Closed(), x.ClosedByTimeout(), gw.OpenCount());
}

// ---------------------------------------------------------------------------
// T2. The boundary is exactly at the configured value, for several values.
// ---------------------------------------------------------------------------
// This generalises T1 so a regression that shifts the boundary by one bar is
// caught for any timeout, not just 12.
void TestBoundaryIsExact()
{
   Print("-- F3: the close bar equals timeout_bars for 1, 2, 5 and 12");

   const int cases[4] = { 1, 2, 5, 12 };
   for(int k = 0; k < 4; k++)
   {
      const int T = cases[k];
      ExecParams p;
      MkExec(p, T, 1);
      CTradeExecutor x;
      CHECK(x.Init(p));
      CDryRunGateway gw;
      gw.Reset();
      gw.SetLogCloses(false);

      x.OnBar(MkRisk(true), gw, 1, QUIET, QUIET);
      CHECK(x.Filled() == 1);

      // Bars 1..T-1: still open.
      for(int b = 1; b < T; b++)
      {
         x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
         CHECK(gw.OpenCount() == 1);
         CHECK(x.Closed() == 0);
      }
      // Bar T: closed.
      x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
      CHECK(x.Closed() == 1);
      CHECK(gw.OpenCount() == 0);
   }
}

// ---------------------------------------------------------------------------
// T3. timeout = 12 with max_open = 1 still does not latch across 27 cycles.
// ---------------------------------------------------------------------------
void TestNoLatchAt12()
{
   Print("-- F3/G3: 27 cycles at timeout=12, max_open=1, zero MAX_OPEN refusals");

   ExecParams p;
   MkExec(p, 12, 1);
   CTradeExecutor x;
   CHECK(x.Init(p));
   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   long max_open_refusals = 0;
   const int CYCLES = 27;
   for(int i = 0; i < CYCLES; i++)
   {
      x.OnBar(MkRisk(true), gw, 1, QUIET, QUIET);
      if(x.LastReason() == GBE_EXEC_R_MAX_OPEN) max_open_refusals++;
      // 12 idle bars to age the trade out at the production default.
      for(int b = 0; b < 12; b++) x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
   }
   CHECK(max_open_refusals == 0);
   CHECK(x.Filled() == CYCLES);
   CHECK(x.ClosedByTimeout() == CYCLES);
   CHECK(gw.OpenCount() == 0);

   PrintFormat("   G3@12: cycles=%d filled=%I64d max_open_refusals=%I64d closed=%I64d open=%d",
               CYCLES, x.Filled(), max_open_refusals, x.Closed(), gw.OpenCount());
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   Print("=== TestTimeoutBoundaryAt12 (F3 — production default boundary) ===");
   Print("=== WRITTEN-UNEXECUTED in the authoring environment: no MQL5 toolchain ===");
   TestBoundaryAt12();
   TestBoundaryIsExact();
   TestNoLatchAt12();
   GBE_Summary();
}
