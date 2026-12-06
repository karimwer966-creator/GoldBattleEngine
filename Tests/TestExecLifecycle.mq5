#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "TestFramework.mqh"

// F-02 regression: the simulated position lifecycle.
//
// WRITTEN, UNEXECUTED. No MQL5 toolchain exists in the authoring environment.
// Do not mark G2/G3 PASS from this file until its output is attached.
//
// What this pins, in order:
//   1. the historical defect: capacity must be released by a CLOSE, not only by
//      Cancel(). Before the fix, the second Send() was refused.
//   2. capacity is released EXACTLY once (repeated close/cancel never underflows)
//   3. an unresolved (never closed) position keeps holding capacity
//   4. all five close reasons are reachable and tallied separately
//   5. opened == closed + cancelled  (acceptance gate G2, as an assertion)
//   6. determinism: identical inputs produce identical state

const datetime T0 = D'2025.01.06 00:00';

OrderIntent MkIntent(const double price, const double sl, const double tp,
                    const ENUM_GBE_DECISION dir = GBE_BUY)
{
   OrderIntent in;
   in.Reset();
   in.symbol_hash = 0x11;
   in.direction   = dir;
   in.volume      = 0.10;
   in.price       = price;
   in.sl_price    = sl;
   in.tp_price    = tp;
   in.bar_time    = T0;
   in.identity    = (ulong)(price * 1000.0);
   return in;
}

// ---------------------------------------------------------------------------
// 1. THE DEFECT THAT BLOCKED EVERY RESEARCH RUN
// ---------------------------------------------------------------------------
void TestSequentialSendsAfterClose()
{
   Print("-- F-02: capacity is released by a close, so sequential sends work");

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);            // no [DEAL] spam inside the test output

   GatewayAck a;
   CHECK(gw.OpenCount() == 0);

   // First simulated operation. Before the fix this was the ONLY one that
   // could ever succeed with max_open=1.
   CHECK(gw.Send(MkIntent(2000.0, 1990.0, 2020.0), a));
   const ulong t1 = a.ticket;
   CHECK(t1 != 0);
   CHECK(gw.OpenCount() == 1);
   CHECK(gw.IsOpen(t1));

   // With the position still open, a second send is refused by max_open -- that
   // behaviour must NOT change. Capacity is a real limit, not a latch.
   GatewayAck b;
   CHECK(!gw.Send(MkIntent(2001.0, 1991.0, 2021.0), b));
   CHECK(b.reason == GBE_EXEC_R_MAX_OPEN);
   CHECK(gw.OpenCount() == 1);

   // Close by take profit. THIS is the transition that did not exist.
   GatewayAck c;
   CHECK(gw.ClosePosition(t1, GBE_CLOSE_TP, c));
   CHECK(c.ok);
   CHECK(gw.OpenCount() == 0);
   CHECK(gw.IsSettled(t1));
   CHECK(!gw.IsOpen(t1));

   // Now capacity is free again: the second operation succeeds.
   GatewayAck d;
   CHECK(gw.Send(MkIntent(2002.0, 1992.0, 2022.0), d));
   CHECK(d.ticket != 0 && d.ticket != t1);      // ticket never reused
   CHECK(gw.OpenCount() == 1);

   // And the cycle repeats, which is the whole point: 1,530 MAX_OPEN refusals
   // in the baseline log become 1,530 real opportunities.
   for(int i = 0; i < 25; i++)
   {
      GatewayAck e, f;
      CHECK(gw.ClosePosition(d.ticket, GBE_CLOSE_TIMEOUT, e));
      CHECK(e.ok);
      CHECK(gw.Send(MkIntent(2003.0 + i, 1993.0, 2023.0), f));
      d = f;
      CHECK(gw.OpenCount() == 1);
   }
   CHECK(gw.OpenedSim() == 27);                 // 1 + 1 + 25
   CHECK(gw.Balanced());
}

// ---------------------------------------------------------------------------
// 2. RELEASE EXACTLY ONCE
// ---------------------------------------------------------------------------
void TestDoubleSettleDoesNotLeak()
{
   Print("-- F-02: a repeated close/cancel cannot release capacity twice");

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   GatewayAck a; CHECK(gw.Send(MkIntent(2000.0, 1990.0, 2020.0), a));
   const ulong t = a.ticket;
   CHECK(gw.OpenCount() == 1);

   GatewayAck c;
   CHECK(gw.ClosePosition(t, GBE_CLOSE_SL, c));
   CHECK(gw.OpenCount() == 0);

   // Second close: refused, and the counter must NOT go negative or wrap.
   GatewayAck c2;
   CHECK(!gw.ClosePosition(t, GBE_CLOSE_SL, c2));
   CHECK(!c2.ok);
   CHECK(gw.OpenCount() == 0);              // still 0, not -1

   // Cancel after a close: also refused.
   GatewayAck k;
   CHECK(!gw.Cancel(t, k));
   CHECK(gw.OpenCount() == 0);

   // Ten more attempts: no drift in any direction.
   for(int i = 0; i < 10; i++)
   {
      GatewayAck x;
      gw.ClosePosition(t, GBE_CLOSE_TP, x);
      gw.Cancel(t, x);
      CHECK(gw.OpenCount() == 0);
   }
   CHECK(gw.ClosedSim() == 1);              // exactly one close was recorded
   CHECK(gw.CancelledSim() == 0);
   CHECK(gw.Balanced());
}

// ---------------------------------------------------------------------------
// 3. UNRESOLVED POSITIONS KEEP HOLDING CAPACITY
// ---------------------------------------------------------------------------
void TestUnresolvedHoldsCapacity()
{
   Print("-- F-02: an unresolved position keeps holding its capacity");

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   GatewayAck a; CHECK(gw.Send(MkIntent(2000.0, 1990.0, 2020.0), a));
   CHECK(gw.OpenCount() == 1);

   // Never completed, never cancelled: after many idle "bars" it still holds.
   for(int i = 0; i < 100; i++) CHECK(gw.OpenCount() == 1);
   CHECK(!gw.IsSettled(a.ticket));
   CHECK(gw.ClosedSim() == 0);
   CHECK(!gw.Balanced());                   // opened=1, closed+cancelled=0
}

// ---------------------------------------------------------------------------
// 4. EVERY CLOSE REASON IS REACHABLE AND COUNTED SEPARATELY
// ---------------------------------------------------------------------------
void TestAllCloseReasons()
{
   Print("-- F-02: all five close reasons are reachable and tallied");

   const ENUM_GBE_CLOSE_REASON reasons[5] =
   {
      GBE_CLOSE_SL, GBE_CLOSE_TP, GBE_CLOSE_TIMEOUT,
      GBE_CLOSE_MANUAL, GBE_CLOSE_RECOVERY
   };

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   for(int i = 0; i < 5; i++)
   {
      GatewayAck a;
      CHECK(gw.Send(MkIntent(2000.0 + i, 1990.0, 2020.0), a));
      GatewayAck c;
      CHECK(gw.ClosePosition(a.ticket, reasons[i], c));
      CHECK(gw.ClosedBy(reasons[i]) == 1);
      CHECK(gw.OpenCount() == 0);
   }
   CHECK(gw.OpenedSim() == 5);
   CHECK(gw.ClosedSim() == 5);
   CHECK(gw.CancelledSim() == 0);
   CHECK(gw.Balanced());

   // CANCEL is not a close reason and must be rejected by ClosePosition.
   GatewayAck a2; CHECK(gw.Send(MkIntent(2010.0, 2000.0, 2030.0), a2));
   GatewayAck bad;
   CHECK(!gw.ClosePosition(a2.ticket, GBE_CLOSE_CANCEL, bad));
   CHECK(bad.reason == GBE_EXEC_R_BAD_INTENT);
   CHECK(!gw.ClosePosition(a2.ticket, GBE_CLOSE_NONE, bad));
   CHECK(bad.reason == GBE_EXEC_R_BAD_INTENT);
   CHECK(gw.OpenCount() == 1);              // still open, nothing leaked

   // The genuine cancel path still works and is counted separately.
   GatewayAck k;
   CHECK(gw.Cancel(a2.ticket, k));
   CHECK(gw.CancelledSim() == 1);
   CHECK(gw.OpenCount() == 0);
   CHECK(gw.Balanced());
}

// ---------------------------------------------------------------------------
// 5. SL/TP HIT DETECTION (deterministic, no clock, no feed)
// ---------------------------------------------------------------------------
void TestLevelHit()
{
   Print("-- F-02: SL/TP level detection is deterministic");

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   GatewayAck a;
   CHECK(gw.Send(MkIntent(2000.0, 1990.0, 2020.0), a));
   const ulong t = a.ticket;
   CHECK(gw.SlOf(t) == 1990.0);
   CHECK(gw.TpOf(t) == 2020.0);

   CHECK(gw.LevelHit(t, 2000.0, 2000.0) == GBE_CLOSE_NONE);   // inside
   CHECK(gw.LevelHit(t, 1995.0, 1995.0) == GBE_CLOSE_NONE);
   CHECK(gw.LevelHit(t, 1990.0, 1990.0) == GBE_CLOSE_SL);     // at stop
   CHECK(gw.LevelHit(t, 1985.0, 1985.0) == GBE_CLOSE_SL);     // through stop
   CHECK(gw.LevelHit(t, 2020.0, 2020.0) == GBE_CLOSE_TP);     // at target
   CHECK(gw.LevelHit(t, 2025.0, 2025.0) == GBE_CLOSE_TP);     // through target

   // A settled position can no longer be "hit".
   GatewayAck c; CHECK(gw.ClosePosition(t, GBE_CLOSE_SL, c));
   CHECK(gw.LevelHit(t, 2025.0, 2025.0) == GBE_CLOSE_NONE);
}

// A SELL has its stop ABOVE and its target BELOW. Testing "below => stop"
// unconditionally would invert both legs, so this case is asserted explicitly.
void TestLevelHitSellSide()
{
   Print("-- F-02: SL/TP sides are direction-aware (SELL)");

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   // SELL at 2000, stop 2010 (above), target 1980 (below).
   GatewayAck a;
   CHECK(gw.Send(MkIntent(2000.0, 2010.0, 1980.0, GBE_SELL), a));
   const ulong t = a.ticket;

   CHECK(gw.LevelHit(t, 2000.0, 2000.0) == GBE_CLOSE_NONE);
   CHECK(gw.LevelHit(t, 2010.0, 2010.0) == GBE_CLOSE_SL);   // price rose to the stop
   CHECK(gw.LevelHit(t, 2015.0, 2015.0) == GBE_CLOSE_SL);   // gapped through it
   CHECK(gw.LevelHit(t, 1980.0, 1980.0) == GBE_CLOSE_TP);   // price fell to the target
   CHECK(gw.LevelHit(t, 1975.0, 1975.0) == GBE_CLOSE_TP);

   // The BUY interpretation of the same levels must NOT be applied: at 1990 a
   // BUY-style check would call it "no hit", and at 2010 it would call SL.
   CHECK(gw.LevelHit(t, 1990.0, 1990.0) == GBE_CLOSE_NONE);

   // No usable quote: claim nothing rather than guess.
   CHECK(gw.LevelHit(t, 0.0, 0.0) == GBE_CLOSE_NONE);

   GatewayAck c; CHECK(gw.ClosePosition(t, GBE_CLOSE_TP, c));
   CHECK(gw.OpenCount() == 0);
}

// ---------------------------------------------------------------------------
// 6. DETERMINISM: identical input -> identical state
// ---------------------------------------------------------------------------
struct SimOutcome
{
   long opened, closed, cancelled;
   int  final_open;
   bool balanced;
};

SimOutcome RunScenario()
{
   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);
   const ENUM_GBE_CLOSE_REASON cyc[3] = { GBE_CLOSE_TP, GBE_CLOSE_SL, GBE_CLOSE_TIMEOUT };
   for(int i = 0; i < 30; i++)
   {
      GatewayAck a;
      if(!gw.Send(MkIntent(2000.0 + i * 0.5, 1990.0, 2020.0), a)) continue;
      GatewayAck c;
      gw.ClosePosition(a.ticket, cyc[i % 3], c);
   }
   SimOutcome o;
   o.opened    = gw.OpenedSim();
   o.closed    = gw.ClosedSim();
   o.cancelled = gw.CancelledSim();
   o.final_open = gw.OpenCount();
   o.balanced  = gw.Balanced();
   return o;
}

void TestDeterminism()
{
   Print("-- F-02: identical inputs produce identical simulated state");
   const SimOutcome a = RunScenario();
   const SimOutcome b = RunScenario();
   CHECK(a.opened    == b.opened);
   CHECK(a.closed    == b.closed);
   CHECK(a.cancelled == b.cancelled);
   CHECK(a.final_open == b.final_open);
   CHECK(a.balanced  == b.balanced);
   CHECK(a.opened == 30);
   CHECK(a.final_open == 0);
   CHECK(a.balanced);
}

// ---------------------------------------------------------------------------
// 7. RESET CLEARS THE ACCOUNTING (repeated init/shutdown)
// ---------------------------------------------------------------------------
void TestResetAccounting()
{
   Print("-- F-02: Reset() clears lifecycle accounting completely");
   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);
   GatewayAck a; CHECK(gw.Send(MkIntent(2000.0, 1990.0, 2020.0), a));
   GatewayAck c; CHECK(gw.ClosePosition(a.ticket, GBE_CLOSE_TP, c));
   CHECK(gw.OpenedSim() == 1);

   gw.Reset();
   CHECK(gw.OpenCount() == 0);
   CHECK(gw.OpenedSim() == 0);
   CHECK(gw.ClosedSim() == 0);
   CHECK(gw.CancelledSim() == 0);
   CHECK(gw.Balanced());                    // 0 == 0 + 0
   CHECK(gw.NextTicket() == 1);             // ticket sequence restarts

   // A ticket from the previous session is unknown after Reset, not "settled".
   CHECK(!gw.IsOpen(a.ticket));
   CHECK(!gw.IsSettled(a.ticket));
}

// ---------------------------------------------------------------------------
// 8. SLOT REUSE DOES NOT CORRUPT A LIVE POSITION
// ---------------------------------------------------------------------------
void TestSlotReuse()
{
   Print("-- F-02: settled slots are reused without touching live ones");

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   // Fill the whole journal capacity, keeping every slot open.
   const int cap = GBE_EXEC_JOURNAL_CAP;
   ulong tickets[];
   ArrayResize(tickets, cap);
   for(int i = 0; i < cap; i++)
   {
      GatewayAck a;
      CHECK(gw.Send(MkIntent(2000.0 + i, 1990.0, 2020.0), a));
      tickets[i] = a.ticket;
   }
   CHECK(gw.OpenCount() == cap);

   // Capacity exhausted: refuse rather than forget a live position.
   GatewayAck over;
   CHECK(!gw.Send(MkIntent(2100.0, 2090.0, 2120.0), over));
   CHECK(over.reason == GBE_EXEC_R_MAX_OPEN);
   CHECK(gw.OpenCount() == cap);

   // Free exactly one slot, then reuse it.
   GatewayAck c; CHECK(gw.ClosePosition(tickets[17], GBE_CLOSE_MANUAL, c));
   CHECK(gw.OpenCount() == cap - 1);
   GatewayAck n;
   CHECK(gw.Send(MkIntent(2200.0, 2190.0, 2220.0), n));
   CHECK(gw.OpenCount() == cap);

   // The reused slot's neighbours are untouched.
   CHECK(gw.IsOpen(tickets[16]));
   CHECK(gw.IsOpen(tickets[18]));
   CHECK(!gw.IsOpen(tickets[17]));
   CHECK(gw.IsSettled(tickets[17]));        // same ticket id, now settled
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   Print("=== TestExecLifecycle (F-02 simulated position lifecycle) ===");
   Print("=== WRITTEN-UNEXECUTED in the authoring environment: no MQL5 toolchain ===");
   TestSequentialSendsAfterClose();
   TestDoubleSettleDoesNotLeak();
   TestUnresolvedHoldsCapacity();
   TestAllCloseReasons();
   TestLevelHit();
   TestLevelHitSellSide();
   TestDeterminism();
   TestResetAccounting();
   TestSlotReuse();
   GBE_Summary();
}
