#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "../Execution/TradeExecutor.mqh"
#include "TestFramework.mqh"

// Phase 3 / 3a — the timeout close path, and F-03.
//
// WRITTEN, UNEXECUTED. No MQL5 toolchain exists in the authoring environment.
//
// The gap this pins: ExpireOld() only ages UNFILLED reservations
// (PENDING/SENT/ACCEPTED). A position that FILLED was never revisited, so with a
// mock gateway that fills at Send() every trade lived until Cancel() -- forever.
// InpExecTimeoutBars had no effect on a filled position at all.

const datetime TT0 = D'2025.01.06 00:00';

RiskResult MkRisk(const bool approved, const ENUM_GBE_DECISION dir = GBE_BUY,
                  const double vol = 0.10, const double price = 2000.0,
                  const double sl = 0.0, const double tp = 0.0,
                  const datetime t = 0)
{
   RiskResult r;
   r.Reset();
   r.approved = approved;
   r.reason = approved ? GBE_RISK_R_OK : GBE_RISK_R_RISK_OVER_BUDGET;
   r.direction = dir;
   r.volume = vol;
   r.price = price;
   r.sl_price = sl;          // 0 = no stop: the timeout is then the only exit
   r.tp_price = tp;
   r.risk_money = 10.0;
   r.risk_pct = 0.001;
   r.bar_time = (t == 0) ? TT0 : t;
   r.tf = PERIOD_H1;
   r.kind = GBE_LEVEL_RESISTANCE;
   r.story_first_id = 701;
   r.story_last_id = 709;
   r.evidence_count = 2;
   r.evidence[0] = 701;
   r.evidence[1] = 709;
   return r;
}

void MkExec(ExecParams &p, const int timeout, const int max_open = 2)
{
   p.Reset();
   p.enabled = true;
   p.gateway = GBE_GW_DRYRUN;
   p.max_open = max_open;
   p.timeout_bars = timeout;
   p.dedup_bars = 0;
}

// A quote that hits nothing: the timeout must be what closes the trade.
const double QUIET = 2000.0;

// ---------------------------------------------------------------------------
// T1. The timeout fires at bar N+1, not at bar N
// ---------------------------------------------------------------------------
// With timeout_bars = 3 and the position opened on bar 0:
//   bar 0 : open (age 0)      -> stays open
//   bar 1 : age 1 < 3         -> stays open
//   bar 2 : age 2 < 3         -> stays open
//   bar 3 : age 3 >= 3        -> CLOSED_BY_TIMEOUT
// The off-by-one matters: an implementation that used `>` would close at bar 4,
// and one that closed at age == timeout-1 would close at bar 2.
void TestTimeoutBoundary()
{
   Print("-- Timeout: closes at exactly age == timeout_bars, not before");

   ExecParams p;
   MkExec(p, 3);
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   // Bar 0: the intent is approved and fills immediately.
   x.OnBar(MkRisk(true), gw, 1, QUIET, QUIET);
   CHECK(x.Filled() == 1);
   CHECK(gw.OpenCount() == 1);
   CHECK(x.Closed() == 0);

   // Bars 1 and 2: still inside the timeout.
   for(int b = 1; b <= 2; b++)
   {
      x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
      CHECK(gw.OpenCount() == 1);
      CHECK(x.Closed() == 0);
      CHECK(x.ClosedByTimeout() == 0);
   }

   // Bar 3: age == timeout -> closed exactly once.
   x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
   CHECK(gw.OpenCount() == 0);
   CHECK(x.Closed() == 1);
   CHECK(x.ClosedByTimeout() == 1);
   CHECK(x.NoDanglingPositions(gw));

   // Bar 4 and beyond: nothing left to close, and no double count.
   for(int b = 4; b <= 8; b++) x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
   CHECK(x.Closed() == 1);                 // still exactly one
   CHECK(x.ClosedByTimeout() == 1);
   CHECK(gw.OpenCount() == 0);
}

// ---------------------------------------------------------------------------
// T2. THE BLOCKER: MAX_OPEN must not latch after the first trade
// ---------------------------------------------------------------------------
// 27 sequential approvals with max_open=1 and an active timeout. Every one must
// become an intent: zero MAX_OPEN refusals. This is the G3 acceptance case.
void TestMaxOpenNoLongerLatches()
{
   Print("-- G3: max_open=1 no longer latches the gateway (27 cycles)");

   ExecParams p;
   MkExec(p, 2, 1);                        // max_open = 1, timeout = 2 bars
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   long max_open_refusals = 0;
   const int CYCLES = 27;

   for(int i = 0; i < CYCLES; i++)
   {
      // Bar A: a fresh approved intent. Must be executed, not refused, because
      // the previous trade was closed by timeout two bars ago.
      x.OnBar(MkRisk(true, GBE_BUY, 0.10, 2000.0 + i), gw, 1, QUIET, QUIET);
      if(x.LastReason() == GBE_EXEC_R_MAX_OPEN) max_open_refusals++;

      // Bars B, C: no new intent, let the timeout age out the open trade.
      x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
      x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
   }

   CHECK(max_open_refusals == 0);          // G3
   CHECK(x.Filled() == CYCLES);            // every cycle produced a fill
   CHECK(x.ClosedByTimeout() == CYCLES);   // and every fill was closed
   CHECK(x.Closed() == CYCLES);
   CHECK(gw.OpenCount() == 0);             // G1
   CHECK(x.NoDanglingPositions(gw));

   PrintFormat("   G3: cycles=%d filled=%I64d max_open_refusals=%I64d closed=%I64d open=%d",
               CYCLES, x.Filled(), max_open_refusals, x.Closed(), gw.OpenCount());
}

// ---------------------------------------------------------------------------
// T3. Zero timeout closes nothing (the "unconfigured" case must stay inert)
// ---------------------------------------------------------------------------
void TestZeroTimeoutIsInert()
{
   Print("-- Timeout: timeout_bars=0 closes nothing");

   ExecParams p;
   MkExec(p, 0);                           // unconfigured
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   // With timeout 0 the NOT_CONFIGURED gate refuses to create anything at all.
   for(int b = 0; b < 20; b++) x.OnBar(MkRisk(true), gw, 1, QUIET, QUIET);
   CHECK(x.Filled() == 0);
   CHECK(x.Closed() == 0);
   CHECK(gw.OpenCount() == 0);
}

// ---------------------------------------------------------------------------
// T4. Close accounting is per-reason and reset-able
// ---------------------------------------------------------------------------
void TestCloseAccounting()
{
   Print("-- Timeout: closings are counted per reason and Reset clears them");

   ExecParams p;
   MkExec(p, 2, 2);
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   x.OnBar(MkRisk(true), gw, 1, QUIET, QUIET);
   CHECK(gw.OpenCount() == 1);
   x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
   x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);   // age 2 -> timeout
   CHECK(x.ClosedByTimeout() == 1);
   CHECK(x.ClosedBySl() == 0);
   CHECK(x.ClosedByTp() == 0);
   CHECK(x.CloseFailed() == 0);

   x.Reset();
   CHECK(x.Closed() == 0);
   CHECK(x.ClosedByTimeout() == 0);
   CHECK(x.CloseFailed() == 0);
}

// ---------------------------------------------------------------------------
// F3: the PRODUCTION default (12), not just the 2 used above.
// ---------------------------------------------------------------------------
// Opened on bar 0 with timeout_bars = 12. Bars 1..11 are age 1..11 < 12 and must
// NOT close. Bar 12 is age 12 >= 12 and must close exactly once.
//
// The two off-by-one errors this rules out:
//   age >   timeout  -> would close on bar 13 (one bar too late)
//   age >= timeout-1 -> would close on bar 11 (one bar too early)
void TestTimeoutBoundaryAt12()
{
   Print("-- F3: timeout_bars=12 (production default) closes at bar 12, not 11");

   ExecParams p;
   MkExec(p, 12, 1);                       // production default, max_open = 1
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   // Bar 0: open.
   x.OnBar(MkRisk(true), gw, 1, QUIET, QUIET);
   CHECK(x.Filled() == 1);
   CHECK(gw.OpenCount() == 1);
   CHECK(x.Closed() == 0);

   // Bars 1..11: age 1..11, all strictly inside the window.
   for(int b = 1; b <= 11; b++)
   {
      x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
      if(gw.OpenCount() != 1 || x.Closed() != 0)
         PrintFormat("  FAIL detail: closed early at bar %d (open=%d closed=%I64d)",
                     b, gw.OpenCount(), x.Closed());
      CHECK(gw.OpenCount() == 1);
      CHECK(x.Closed() == 0);
      CHECK(x.ClosedByTimeout() == 0);
   }

   // Bar 12: age 12 == timeout -> the one and only close.
   x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
   CHECK(x.Closed() == 1);
   CHECK(x.ClosedByTimeout() == 1);
   CHECK(gw.OpenCount() == 0);
   CHECK(x.NoDanglingPositions(gw));

   // Bars 13..20: nothing left, and no double count.
   for(int b = 13; b <= 20; b++) x.OnBar(MkRisk(false), gw, 1, QUIET, QUIET);
   CHECK(x.Closed() == 1);
   CHECK(x.ClosedByTimeout() == 1);
   CHECK(gw.OpenCount() == 0);

   PrintFormat("   F3: closed_by_timeout=%I64d at bar 12, open=%d, closed_total=%I64d",
               x.ClosedByTimeout(), gw.OpenCount(), x.Closed());
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   Print("=== TestTimeoutClosure (Phase 3a — timeout close path, F-03) ===");
   Print("=== WRITTEN-UNEXECUTED in the authoring environment: no MQL5 toolchain ===");
   TestTimeoutBoundary();
   TestMaxOpenNoLongerLatches();
   TestZeroTimeoutIsInert();
   TestCloseAccounting();
   TestTimeoutBoundaryAt12();
   GBE_Summary();
}
