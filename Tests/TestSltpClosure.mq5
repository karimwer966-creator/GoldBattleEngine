#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "../Execution/TradeExecutor.mqh"
#include "TestFramework.mqh"

// Phase 3 / 3b — SL/TP closure driven by the executor.
//
// WRITTEN, UNEXECUTED. No MQL5 toolchain exists in the authoring environment.
//
// This is the first place the whole chain is exercised together:
//   approved risk -> Send -> FILLED -> next bar's quote -> GBE_LevelHit
//   -> gw.ClosePosition -> Settle -> [DEAL] sim_close -> m_open_count--

const datetime TS0 = D'2025.01.06 00:00';

RiskResult MkRisk(const ENUM_GBE_DECISION dir, const double price,
                  const double sl, const double tp)
{
   RiskResult r;
   r.Reset();
   r.approved = true;
   r.reason = GBE_RISK_R_OK;
   r.direction = dir;
   r.volume = 0.10;
   r.price = price;
   r.sl_price = sl;
   r.tp_price = tp;
   r.risk_money = 10.0;
   r.risk_pct = 0.001;
   r.bar_time = TS0;
   r.tf = PERIOD_H1;
   r.kind = GBE_LEVEL_RESISTANCE;
   r.story_first_id = 701;
   r.story_last_id = 709;
   r.evidence_count = 2;
   r.evidence[0] = 701;
   r.evidence[1] = 709;
   return r;
}

RiskResult NoTrade()
{
   RiskResult r;
   r.Reset();                 // approved = false
   return r;
}

void MkExec(ExecParams &p, const int timeout = 50, const int max_open = 1)
{
   p.Reset();
   p.enabled = true;
   p.gateway = GBE_GW_DRYRUN;
   p.max_open = max_open;
   p.timeout_bars = timeout;   // long, so SL/TP is what closes, not the clock
   p.dedup_bars = 0;
}

// Open one position on bar 0 with the given levels, then feed a quote on bar 1.
// Returns the number of positions still open afterwards.
int OpenThenQuote(CTradeExecutor &x, CDryRunGateway &gw, const ENUM_GBE_DECISION dir,
                  const double entry, const double sl, const double tp,
                  const double bid, const double ask)
{
   x.OnBar(MkRisk(dir, entry, sl, tp), gw, 1, bid, ask);   // bar 0: opens (no positions yet)
   x.OnBar(NoTrade(), gw, 1, bid, ask);                    // bar 1: the level is tested
   return gw.OpenCount();
}

// ---------------------------------------------------------------------------
// The four cases the mission names.
// ---------------------------------------------------------------------------
void TestBuyHitsSl()
{
   Print("-- SL/TP: BUY hitting SL");
   ExecParams p; MkExec(p);
   CTradeExecutor x; CHECK(x.Init(p));
   CDryRunGateway gw; gw.Reset(); gw.SetLogCloses(false);

   // BUY entry 2000, stop 1990 below, target 2020 above. Bid falls to 1990.
   const int open = OpenThenQuote(x, gw, GBE_BUY, 2000.0, 1990.0, 2020.0, 1990.0, 1990.0);
   CHECK(open == 0);
   CHECK(x.Closed() == 1);
   CHECK(x.ClosedBySl() == 1);
   CHECK(x.ClosedByTp() == 0);
   CHECK(x.ClosedByTimeout() == 0);
}

void TestBuyHitsTp()
{
   Print("-- SL/TP: BUY hitting TP");
   ExecParams p; MkExec(p);
   CTradeExecutor x; CHECK(x.Init(p));
   CDryRunGateway gw; gw.Reset(); gw.SetLogCloses(false);

   const int open = OpenThenQuote(x, gw, GBE_BUY, 2000.0, 1990.0, 2020.0, 2020.0, 2020.0);
   CHECK(open == 0);
   CHECK(x.ClosedByTp() == 1);
   CHECK(x.ClosedBySl() == 0);
}

void TestSellHitsSl()
{
   Print("-- SL/TP: SELL hitting SL (stop ABOVE)");
   ExecParams p; MkExec(p);
   CTradeExecutor x; CHECK(x.Init(p));
   CDryRunGateway gw; gw.Reset(); gw.SetLogCloses(false);

   // SELL entry 2000, stop 2010 above, target 1980 below. Ask rises to 2010.
   const int open = OpenThenQuote(x, gw, GBE_SELL, 2000.0, 2010.0, 1980.0, 2010.0, 2010.0);
   CHECK(open == 0);
   CHECK(x.ClosedBySl() == 1);
   CHECK(x.ClosedByTp() == 0);
}

void TestSellHitsTp()
{
   Print("-- SL/TP: SELL hitting TP (target BELOW)");
   ExecParams p; MkExec(p);
   CTradeExecutor x; CHECK(x.Init(p));
   CDryRunGateway gw; gw.Reset(); gw.SetLogCloses(false);

   const int open = OpenThenQuote(x, gw, GBE_SELL, 2000.0, 2010.0, 1980.0, 1980.0, 1980.0);
   CHECK(open == 0);
   CHECK(x.ClosedByTp() == 1);
   CHECK(x.ClosedBySl() == 0);
}

void TestNoHit()
{
   Print("-- SL/TP: a quote between the levels closes nothing");
   ExecParams p; MkExec(p);
   CTradeExecutor x; CHECK(x.Init(p));
   CDryRunGateway gw; gw.Reset(); gw.SetLogCloses(false);

   for(double px = 1992.0; px <= 2018.0; px += 1.0)
   {
      CDryRunGateway g2; g2.Reset(); g2.SetLogCloses(false);
      CTradeExecutor y; CHECK(y.Init(p));
      const int open = OpenThenQuote(y, g2, GBE_BUY, 2000.0, 1990.0, 2020.0, px, px);
      if(px > 1990.0 && px < 2020.0)
      {
         CHECK(open == 1);            // still open
         CHECK(y.Closed() == 0);
      }
   }
}

// ---------------------------------------------------------------------------
// The inversion guard, end to end: a SELL must not be closed by a BUY's rule.
// Same levels, same quote, opposite direction -> opposite verdict.
// ---------------------------------------------------------------------------
void TestDirectionMattersEndToEnd()
{
   Print("-- SL/TP: identical quote closes a BUY and a SELL differently");

   ExecParams p; MkExec(p);

   // BUY with stop 1990 / target 2010, quote 2010 -> TP.
   {
      CDryRunGateway gw; gw.Reset(); gw.SetLogCloses(false);
      CTradeExecutor x; CHECK(x.Init(p));
      OpenThenQuote(x, gw, GBE_BUY, 2000.0, 1990.0, 2010.0, 2010.0, 2010.0);
      CHECK(x.ClosedByTp() == 1);
      CHECK(x.ClosedBySl() == 0);
   }
   // SELL with the SAME numbers, same quote 2010 -> SL (2010 is above 2000).
   {
      CDryRunGateway gw; gw.Reset(); gw.SetLogCloses(false);
      CTradeExecutor x; CHECK(x.Init(p));
      OpenThenQuote(x, gw, GBE_SELL, 2000.0, 1990.0, 2010.0, 2010.0, 2010.0);
      CHECK(x.ClosedBySl() == 1);
      CHECK(x.ClosedByTp() == 0);
   }
}

// ---------------------------------------------------------------------------
// No quote -> no close. A missing price must never be read as a hit, and the
// bar-based timeout must still be able to act afterwards.
// ---------------------------------------------------------------------------
void TestNoQuoteClosesNothing()
{
   Print("-- SL/TP: 0/0 quote closes nothing, and the timeout still works");

   ExecParams p; MkExec(p, 3);
   CTradeExecutor x; CHECK(x.Init(p));
   CDryRunGateway gw; gw.Reset(); gw.SetLogCloses(false);

   x.OnBar(MkRisk(GBE_BUY, 2000.0, 1990.0, 2020.0), gw, 1, 0.0, 0.0);
   CHECK(x.Filled() == 1);
   CHECK(gw.OpenCount() == 1);

   // Well past the stop, but no quote: nothing closes.
   x.OnBar(NoTrade(), gw, 1, 0.0, 0.0);
   CHECK(gw.OpenCount() == 1);
   CHECK(x.Closed() == 0);

   // The timeout does not need a quote.
   x.OnBar(NoTrade(), gw, 1, 0.0, 0.0);
   x.OnBar(NoTrade(), gw, 1, 0.0, 0.0);
   CHECK(x.ClosedByTimeout() == 1);
   CHECK(gw.OpenCount() == 0);
}

// ---------------------------------------------------------------------------
// SL/TP is checked BEFORE the timeout on the same bar: a level hit is a
// stronger fact than elapsed time, and must not be reported as a timeout.
// ---------------------------------------------------------------------------
void TestLevelBeatsTimeout()
{
   Print("-- SL/TP: a level hit on the timeout bar reports SL/TP, not TIMEOUT");

   ExecParams p; MkExec(p, 1);          // times out at age 1
   CTradeExecutor x; CHECK(x.Init(p));
   CDryRunGateway gw; gw.Reset(); gw.SetLogCloses(false);

   x.OnBar(MkRisk(GBE_BUY, 2000.0, 1990.0, 2020.0), gw, 1, 1995.0, 1995.0);
   CHECK(x.Filled() == 1);

   // Age 1 == timeout, AND the quote is through the stop.
   x.OnBar(NoTrade(), gw, 1, 1980.0, 1980.0);
   CHECK(x.Closed() == 1);
   CHECK(x.ClosedBySl() == 1);          // the level won
   CHECK(x.ClosedByTimeout() == 0);
}

// ---------------------------------------------------------------------------
// Capacity is released by the SL/TP close, so a new intent fits immediately.
// ---------------------------------------------------------------------------
void TestCloseFreesCapacity()
{
   Print("-- SL/TP: a close releases capacity for the next intent");
   ExecParams p; MkExec(p, 50, 1);       // max_open = 1
   CTradeExecutor x; CHECK(x.Init(p));
   CDryRunGateway gw; gw.Reset(); gw.SetLogCloses(false);

   x.OnBar(MkRisk(GBE_BUY, 2000.0, 1990.0, 2020.0), gw, 1, 2000.0, 2000.0);
   CHECK(x.Filled() == 1);
   CHECK(gw.OpenCount() == 1);

   // A second intent now would be MAX_OPEN (capacity really is held)...
   x.OnBar(MkRisk(GBE_BUY, 2001.0, 1991.0, 2021.0), gw, 1, 2001.0, 2001.0);
   CHECK(gw.OpenCount() == 1);

   // ...but once the first is closed by its stop, capacity is free again.
   x.OnBar(NoTrade(), gw, 1, 1980.0, 1980.0);
   CHECK(x.ClosedBySl() == 1);
   CHECK(gw.OpenCount() == 0);

   x.OnBar(MkRisk(GBE_BUY, 2002.0, 1992.0, 2022.0), gw, 1, 2002.0, 2002.0);
   CHECK(x.Filled() == 2);
   CHECK(gw.OpenCount() == 1);
}

// ---------------------------------------------------------------------------
// G2: open and close 100 trades, then assert the tally balances.
// ---------------------------------------------------------------------------
void TestBalancedOver100Trades()
{
   Print("-- G2: 100 open/close cycles balance exactly");

   ExecParams p; MkExec(p, 50, 1);
   CTradeExecutor x; CHECK(x.Init(p));
   CDryRunGateway gw; gw.Reset(); gw.SetLogCloses(false);

   const int CYCLES = 100;
   for(int i = 0; i < CYCLES; i++)
   {
      x.OnBar(MkRisk(GBE_BUY, 2000.0 + i, 1990.0, 2020.0), gw, 1, 2000.0, 2000.0);
      // Alternate the exit so both close reasons are exercised.
      const double exit_px = (i % 2 == 0) ? 1990.0 : 2020.0;
      x.OnBar(NoTrade(), gw, 1, exit_px, exit_px);
   }

   CHECK(x.Filled() == CYCLES);
   CHECK(x.Closed() == CYCLES);
   CHECK(x.ClosedBySl() + x.ClosedByTp() + x.ClosedByTimeout() == x.Closed());
   CHECK(gw.OpenCount() == 0);
   CHECK(x.NoDanglingPositions(gw));
   CHECK(gw.Balanced());                  // SimCloseTally: opened == closed + cancelled

   PrintFormat("   G2: filled=%I64d closed=%I64d (sl=%I64d tp=%I64d to=%I64d) open=%d balanced=%s",
               x.Filled(), x.Closed(), x.ClosedBySl(), x.ClosedByTp(),
               x.ClosedByTimeout(), gw.OpenCount(), gw.Balanced() ? "YES" : "NO");
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   Print("=== TestSltpClosure (Phase 3b — SL/TP close path) ===");
   Print("=== WRITTEN-UNEXECUTED in the authoring environment: no MQL5 toolchain ===");
   TestBuyHitsSl();
   TestBuyHitsTp();
   TestSellHitsSl();
   TestSellHitsTp();
   TestNoHit();
   TestDirectionMattersEndToEnd();
   TestNoQuoteClosesNothing();
   TestLevelBeatsTimeout();
   TestCloseFreesCapacity();
   TestBalancedOver100Trades();
   GBE_Summary();
}
