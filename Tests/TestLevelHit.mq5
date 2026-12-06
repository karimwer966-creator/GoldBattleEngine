#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "TestFramework.mqh"

// P3/C2: GBE_LevelHit, the relocated SL/TP test.
//
// WRITTEN, UNEXECUTED. No MQL5 toolchain exists in the authoring environment.
//
// Why this is a free function and not a gateway method: the simulated gateway is
// not what decides when a real position closes, and a member method could read a
// STORED direction while the caller meant a different one. Here direction is a
// required argument, so BUY/SELL inversion is impossible to forget.

// ---------------------------------------------------------------------------
// The four cases the mission names, plus the ones that catch an inversion.
// ---------------------------------------------------------------------------
void TestFourQuoteCases()
{
   Print("-- LevelHit: BUY/SELL x SL/TP");

   // BUY: stop 1990 below, target 2010 above. A BUY exits at the BID.
   CHECK(GBE_LevelHit(GBE_BUY, 1990.0, 2010.0, 2000.0, 2000.0) == GBE_CLOSE_NONE);
   CHECK(GBE_LevelHit(GBE_BUY, 1990.0, 2010.0, 1990.0, 1990.0) == GBE_CLOSE_SL);
   CHECK(GBE_LevelHit(GBE_BUY, 1990.0, 2010.0, 2010.0, 2010.0) == GBE_CLOSE_TP);

   // SELL: stop 2010 above, target 1990 below. A SELL exits at the ASK.
   CHECK(GBE_LevelHit(GBE_SELL, 2010.0, 1990.0, 2000.0, 2000.0) == GBE_CLOSE_NONE);
   CHECK(GBE_LevelHit(GBE_SELL, 2010.0, 1990.0, 2010.0, 2010.0) == GBE_CLOSE_SL);
   CHECK(GBE_LevelHit(GBE_SELL, 2010.0, 1990.0, 1990.0, 1990.0) == GBE_CLOSE_TP);
}

// ---------------------------------------------------------------------------
// THE INVERSION GUARD. Feed each direction the OTHER direction's levels: a
// BUY given a SELL's layout must not report a stop hit where a SELL would,
// and vice versa. If the function ever lost its direction argument this is the
// test that fails.
// ---------------------------------------------------------------------------
void TestInversionGuard()
{
   Print("-- LevelHit: the two directions are not interchangeable");

   // SELL-style levels (stop above, target below) read as a BUY:
   // price 2010 is ABOVE the target 1990 -> BUY sees TP, not SL.
   CHECK(GBE_LevelHit(GBE_BUY, 2010.0, 1990.0, 2010.0, 2010.0) == GBE_CLOSE_TP);
   // ...and the same levels read as a SELL see SL at 2010.
   CHECK(GBE_LevelHit(GBE_SELL, 2010.0, 1990.0, 2010.0, 2010.0) == GBE_CLOSE_SL);

   // BUY-style levels (stop below, target above) read as a SELL:
   // price 1990 is BELOW the target 2010 -> SELL sees TP.
   CHECK(GBE_LevelHit(GBE_SELL, 1990.0, 2010.0, 1990.0, 1990.0) == GBE_CLOSE_TP);
   CHECK(GBE_LevelHit(GBE_BUY, 1990.0, 2010.0, 1990.0, 1990.0) == GBE_CLOSE_SL);

   // The two directions must never agree on the same quote for opposite levels.
   for(double px = 1980.0; px <= 2020.0; px += 1.0)
   {
      const ENUM_GBE_CLOSE_REASON buy  = GBE_LevelHit(GBE_BUY,  1990.0, 2010.0, px, px);
      const ENUM_GBE_CLOSE_REASON sell = GBE_LevelHit(GBE_SELL, 2010.0, 1990.0, px, px);
      // Symmetric layout: a BUY stop hit is the same price as a SELL target hit.
      if(buy == GBE_CLOSE_SL)  CHECK(sell == GBE_CLOSE_TP);
      if(buy == GBE_CLOSE_TP)  CHECK(sell == GBE_CLOSE_SL);
      if(buy == GBE_CLOSE_NONE) CHECK(sell == GBE_CLOSE_NONE);
   }
}

// ---------------------------------------------------------------------------
// Bid/ask asymmetry: a BUY is judged on the bid, a SELL on the ask, so a wide
// spread cannot make a BUY "hit" on the ask it could not actually sell at.
// ---------------------------------------------------------------------------
void TestBidAskSides()
{
   Print("-- LevelHit: BUY exits at bid, SELL exits at ask");

   // BUY, stop 1990. Ask has fallen to 1990 but the bid is still 1992:
   // a BUY cannot sell at the ask, so no stop hit yet.
   CHECK(GBE_LevelHit(GBE_BUY, 1990.0, 0.0, 1992.0, 1990.0) == GBE_CLOSE_NONE);
   // Bid reaches 1990: now the stop is hit.
   CHECK(GBE_LevelHit(GBE_BUY, 1990.0, 0.0, 1990.0, 1988.0) == GBE_CLOSE_SL);

   // SELL, stop 2010. Bid has risen to 2010 but the ask is still 2008:
   // a SELL must buy back at the ask, so no stop hit yet.
   CHECK(GBE_LevelHit(GBE_SELL, 2010.0, 0.0, 2010.0, 2008.0) == GBE_CLOSE_NONE);
   // Ask reaches 2010: now it is hit.
   CHECK(GBE_LevelHit(GBE_SELL, 2010.0, 0.0, 2012.0, 2010.0) == GBE_CLOSE_SL);
}

// ---------------------------------------------------------------------------
// Degenerate input must never invent a close.
// ---------------------------------------------------------------------------
void TestNoSpuriousClose()
{
   Print("-- LevelHit: unusable input returns NONE, never a close");

   // No quote.
   CHECK(GBE_LevelHit(GBE_BUY,  1990.0, 2010.0, 0.0, 0.0) == GBE_CLOSE_NONE);
   CHECK(GBE_LevelHit(GBE_SELL, 2010.0, 1990.0, 0.0, 0.0) == GBE_CLOSE_NONE);
   CHECK(GBE_LevelHit(GBE_BUY,  1990.0, 2010.0, -1.0, -1.0) == GBE_CLOSE_NONE);

   // No levels configured: nothing can be hit.
   CHECK(GBE_LevelHit(GBE_BUY,  0.0, 0.0, 2000.0, 2000.0) == GBE_CLOSE_NONE);
   CHECK(GBE_LevelHit(GBE_SELL, 0.0, 0.0, 2000.0, 2000.0) == GBE_CLOSE_NONE);

   // WATCH is not a tradable direction.
   CHECK(GBE_LevelHit(GBE_WATCH, 1990.0, 2010.0, 2000.0, 2000.0) == GBE_CLOSE_NONE);
   CHECK(GBE_LevelHit(GBE_WATCH, 0.0, 0.0, 0.0, 0.0) == GBE_CLOSE_NONE);

   // Only one leg configured: the stop still protects.
   CHECK(GBE_LevelHit(GBE_BUY, 1990.0, 0.0, 1989.0, 1989.0) == GBE_CLOSE_SL);
   CHECK(GBE_LevelHit(GBE_SELL, 0.0, 1990.0, 1989.0, 1989.0) == GBE_CLOSE_TP);

   // A NaN level is not a level.
   const double nan = MathLog(-1.0);
   CHECK(GBE_LevelHit(GBE_BUY, nan, nan, 2000.0, 2000.0) == GBE_CLOSE_NONE);
}

// ---------------------------------------------------------------------------
// Boundaries: the level is hit ON the level, not only past it.
// ---------------------------------------------------------------------------
void TestBoundaries()
{
   Print("-- LevelHit: the exact level counts as a hit");

   CHECK(GBE_LevelHit(GBE_BUY,  1990.0, 2010.0, 1990.0, 1990.0) == GBE_CLOSE_SL);
   CHECK(GBE_LevelHit(GBE_BUY,  1990.0, 2010.0, 1990.0000001, 1990.0000001) == GBE_CLOSE_NONE);
   CHECK(GBE_LevelHit(GBE_BUY,  1990.0, 2010.0, 2010.0, 2010.0) == GBE_CLOSE_TP);
   CHECK(GBE_LevelHit(GBE_BUY,  1990.0, 2010.0, 2009.9999999, 2009.9999999) == GBE_CLOSE_NONE);

   CHECK(GBE_LevelHit(GBE_SELL, 2010.0, 1990.0, 2010.0, 2010.0) == GBE_CLOSE_SL);
   CHECK(GBE_LevelHit(GBE_SELL, 2010.0, 1990.0, 1990.0, 1990.0) == GBE_CLOSE_TP);

   // A wide/dishonest quote where the ask is through the target but the bid is
   // through the stop. A BUY is judged on the BID only, so this is a stop hit --
   // the ask being above the target is irrelevant to a position you can only
   // sell at the bid. (An earlier version of this comment claimed the adverse
   // side won "because it is checked first"; that was wrong: the ask never
   // enters the BUY comparison at all.)
   CHECK(GBE_LevelHit(GBE_BUY, 1990.0, 2010.0, 1980.0, 2020.0) == GBE_CLOSE_SL);
   // Sanity on the same quote seen as a SELL: exits at the ASK 2020, which is
   // above the SELL stop 2010 -> stop as well.
   CHECK(GBE_LevelHit(GBE_SELL, 2010.0, 1990.0, 1980.0, 2020.0) == GBE_CLOSE_SL);
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   Print("=== TestLevelHit (P3/C2 relocated SL/TP test) ===");
   Print("=== WRITTEN-UNEXECUTED in the authoring environment: no MQL5 toolchain ===");
   TestFourQuoteCases();
   TestInversionGuard();
   TestBidAskSides();
   TestNoSpuriousClose();
   TestBoundaries();
   GBE_Summary();
}
