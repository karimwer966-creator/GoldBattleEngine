//+------------------------------------------------------------------+
//| TestAnalysisStructure.mq5                                        |
//| Batch 1: AnalysisTypes, AnalysisConfig+fingerprint, swings/BOS   |
//|                                                                  |
//| Pure-module tests. No terminal state is read, so this script     |
//| gives the same result on any machine -- which is the whole point |
//| of keeping detection as pure functions.                          |
//+------------------------------------------------------------------+
#property copyright "GoldBattleEngine"
#property version   "1.00"

#include "TestFramework.mqh"
#include "../Analysis/AnalysisConfig.mqh"
#include "../Analysis/SwingStructure.mqh"

// ---------------------------------------------------------------------------
// Helpers. Bars are built in SERIES order: index 0 is newest. The builders take
// values oldest-first and reverse them, because reading a hand-written series
// backwards is the easiest way to write a test that passes for the wrong reason.
// ---------------------------------------------------------------------------
void MkSeries(MqlRates &r[], const double &o[], const double &h[],
              const double &l[], const double &c[])
{
   const int n = ArraySize(c);
   ArrayResize(r, n);
   for(int i = 0; i < n; i++)
   {
      const int src = n - 1 - i;         // reverse: index 0 = newest
      r[i].open        = o[src];
      r[i].high        = h[src];
      r[i].low         = l[src];
      r[i].close       = c[src];
      r[i].tick_volume = 0;
      r[i].time        = 0;
      r[i].spread      = 0;
      r[i].real_volume = 0;
   }
}

// A flat series at price p with one spike, oldest-first.
void FlatWithPeak(MqlRates &r[], const int n, const double p, const int peak_at,
                  const double peak_high)
{
   double o[], h[], l[], c[];
   ArrayResize(o, n); ArrayResize(h, n); ArrayResize(l, n); ArrayResize(c, n);
   for(int i = 0; i < n; i++)
   {
      o[i] = p; h[i] = p + 1.0; l[i] = p - 1.0; c[i] = p;
   }
   h[peak_at] = peak_high;
   MkSeries(r, o, h, l, c);
}

// ---------------------------------------------------------------------------
// 1. Swing high detection
// ---------------------------------------------------------------------------
void TestSwingHigh()
{
   Print("-- Analysis: swing high is strict, not >= ");

   // 9 bars, flat at 2000, one clear peak in the middle (index 4 oldest-first).
   MqlRates r[];
   FlatWithPeak(r, 9, 2000.0, 4, 2010.0);
   const int n = ArraySize(r);

   // Series order: oldest-first index 4 becomes series index 9-1-4 = 4.
   CHECK(GBE_IsSwingHigh(r, n, 4, 2));      // the peak with k=2 each side
   CHECK(!GBE_IsSwingHigh(r, n, 3, 2));     // neighbour of the peak
   CHECK(!GBE_IsSwingHigh(r, n, 5, 2));

   // k=0 is not a valid window: refuse rather than answer.
   CHECK(!GBE_IsSwingHigh(r, n, 4, 0));
   // Out of range indices.
   CHECK(!GBE_IsSwingHigh(r, n, -1, 2));
   CHECK(!GBE_IsSwingHigh(r, n, n, 2));
}

void TestSwingHighTies()
{
   Print("-- Analysis: equal highs are NOT swings (strict inequality)");

   // Two bars tie for the maximum. With >= both would be swings; with > neither.
   const int n = 9;
   double o[], h[], l[], c[];
   ArrayResize(o, n); ArrayResize(h, n); ArrayResize(l, n); ArrayResize(c, n);
   for(int i = 0; i < n; i++) { o[i] = 2000; h[i] = 2001; l[i] = 1999; c[i] = 2000; }
   h[3] = 2010.0;
   h[5] = 2010.0;                    // tie with index 3
   MqlRates r[];
   MkSeries(r, o, h, l, c);

   // Neither member of the tie is a swing: each is beaten-or-tied by the other.
   CHECK(!GBE_IsSwingHigh(r, ArraySize(r), 5, 2));
   CHECK(!GBE_IsSwingHigh(r, ArraySize(r), 3, 2));
}

void TestSwingLow()
{
   Print("-- Analysis: swing low is strict too");

   MqlRates r[];
   FlatWithPeak(r, 9, 2000.0, 4, 2010.0);      // reuse the shape, test the low path
   const int n = ArraySize(r);

   // Every bar has low = p-1 = 1999 except none below, so a "low" at any index
   // ties with its neighbours and must NOT be a swing.
   CHECK(!GBE_IsSwingLow(r, n, 4, 2));

   // Now build a clear trough.
   double o[], h[], l[], c[];
   const int m = 9;
   ArrayResize(o, m); ArrayResize(h, m); ArrayResize(l, m); ArrayResize(c, m);
   for(int i = 0; i < m; i++) { o[i] = 2000; h[i] = 2001; l[i] = 1999; c[i] = 2000; }
   l[4] = 1990.0;
   MqlRates t[];
   MkSeries(t, o, h, l, c);
   CHECK(GBE_IsSwingLow(t, ArraySize(t), 4, 2));
   CHECK(!GBE_IsSwingLow(t, ArraySize(t), 3, 2));
}

// ---------------------------------------------------------------------------
// 2. No repaint: the newest k bars can never be returned
// ---------------------------------------------------------------------------
void TestNoRepaint()
{
   Print("-- Analysis: confirmed swings exclude the newest k bars");

   MqlRates r[];
   FlatWithPeak(r, 15, 2000.0, 7, 2015.0);
   const int n = ArraySize(r);

   for(int k = 1; k <= 4; k++)
   {
      int highs[], lows[];
      GBE_CollectSwings(r, n, k, highs, lows);

      bool any_too_new = false;
      for(int i = 0; i < ArraySize(highs); i++)
         if(highs[i] < k) any_too_new = true;
      for(int i = 0; i < ArraySize(lows); i++)
         if(lows[i] < k) any_too_new = true;

      CHECK(!any_too_new);          // nothing in [0, k-1]
   }
}

void TestCollectSwings()
{
   Print("-- Analysis: CollectSwings finds exactly the constructed peak");

   MqlRates r[];
   FlatWithPeak(r, 15, 2000.0, 7, 2015.0);     // oldest-first peak at 7
   const int n = ArraySize(r);

   int highs[], lows[];
   const int nh = GBE_CollectSwings(r, n, 2, highs, lows);

   CHECK(nh == 1);
   CHECK(ArraySize(highs) == 1);
   if(ArraySize(highs) == 1)
   {
      // oldest-first 7 => series index 15-1-7 = 7
      CHECK(highs[0] == 7);
   }

   // Degenerate inputs must return empty, not crash or invent.
   CHECK(GBE_CollectSwings(r, 0, 2, highs, lows) == 0);
   CHECK(GBE_CollectSwings(r, n, 0, highs, lows) == 0);
}

// ---------------------------------------------------------------------------
// 3. BOS / CHoCH classification
// ---------------------------------------------------------------------------
void TestClassifyBreak()
{
   Print("-- Analysis: BOS with trend, CHoCH against it");

   const double sh = 2010.0, sl = 1990.0;

   // Close below both swings: no break at all.
   CHECK(GBE_ClassifyBreak(2000.0, sh, sl, GBE_TREND_UP)   == GBE_SE_NONE);

   // Above the swing high, trend up => continuation.
   CHECK(GBE_ClassifyBreak(2011.0, sh, sl, GBE_TREND_UP)   == GBE_SE_BOS);
   // Above the swing high, trend down => character change.
   CHECK(GBE_ClassifyBreak(2011.0, sh, sl, GBE_TREND_DOWN) == GBE_SE_CHOCH);

   // Below the swing low, trend down => continuation.
   CHECK(GBE_ClassifyBreak(1989.0, sh, sl, GBE_TREND_DOWN) == GBE_SE_BOS);
   // Below the swing low, trend up => character change.
   CHECK(GBE_ClassifyBreak(1989.0, sh, sl, GBE_TREND_UP)   == GBE_SE_CHOCH);

   // No trend: a break cannot be classified as either.
   CHECK(GBE_ClassifyBreak(2011.0, sh, sl, GBE_TREND_NONE) == GBE_SE_NONE);
}

void TestClassifyBreakBoundaries()
{
   Print("-- Analysis: a close EQUAL to the level is not a break");

   const double sh = 2010.0, sl = 1990.0;
   CHECK(GBE_ClassifyBreak(2010.0, sh, sl, GBE_TREND_UP)   == GBE_SE_NONE);
   CHECK(GBE_ClassifyBreak(1990.0, sh, sl, GBE_TREND_DOWN) == GBE_SE_NONE);

   // Missing levels: pass 0 for "not available" and expect no classification.
   CHECK(GBE_ClassifyBreak(2011.0, 0.0, sl, GBE_TREND_UP)  == GBE_SE_NONE);
   CHECK(GBE_ClassifyBreak(1989.0, sh, 0.0, GBE_TREND_DOWN) == GBE_SE_NONE);
   // A non-positive close is refused rather than compared.
   CHECK(GBE_ClassifyBreak(0.0, sh, sl, GBE_TREND_UP)      == GBE_SE_NONE);
}

// ---------------------------------------------------------------------------
// 4. Trend from swings
// ---------------------------------------------------------------------------
void TestTrendFromSwings()
{
   Print("-- Analysis: trend needs higher highs AND higher lows");

   // Ascending series: oldest-first 0..9, price rising with each bar.
   const int n = 10;
   double o[], h[], l[], c[];
   ArrayResize(o, n); ArrayResize(h, n); ArrayResize(l, n); ArrayResize(c, n);
   for(int i = 0; i < n; i++)
   {
      o[i] = 2000 + i; h[i] = 2001 + i; l[i] = 1999 + i; c[i] = 2000 + i;
   }
   MqlRates r[];
   MkSeries(r, o, h, l, c);

   // Two swing highs and two lows declared by hand, newest first.
   int highs[], lows[];
   ArrayResize(highs, 2); ArrayResize(lows, 2);
   highs[0] = 1; highs[1] = 5;      // series index 1 is newer than 5
   lows[0]  = 2; lows[1]  = 6;
   CHECK(GBE_TrendFromSwings(highs, lows, r, n) == GBE_TREND_UP);

   // Fewer than two of either => no trend, not a guess.
   int one[];
   ArrayResize(one, 1); one[0] = 1;
   CHECK(GBE_TrendFromSwings(one, lows, r, n) == GBE_TREND_NONE);
   CHECK(GBE_TrendFromSwings(highs, one, r, n) == GBE_TREND_NONE);

   // Mixed: higher high but lower low => NONE (expanding range, not a trend).
   int lows_mixed[];
   ArrayResize(lows_mixed, 2);
   lows_mixed[0] = 6; lows_mixed[1] = 2;   // newest low is LOWER
   CHECK(GBE_TrendFromSwings(highs, lows_mixed, r, n) == GBE_TREND_NONE);
}

// ---------------------------------------------------------------------------
// 5. Zone struct invariants
// ---------------------------------------------------------------------------
void TestAnalysisZone()
{
   Print("-- Analysis: AnalysisZone validity and containment");

   AnalysisZone z;
   z.Reset();
   CHECK(z.state == GBE_ZS_FRESH);
   CHECK(z.swept_by == -1);
   CHECK(z.created_bar == -1);
   CHECK(!z.Valid());                     // reset zone is not usable

   z.low = 1995.0; z.high = 2005.0; z.created_bar = 10;
   CHECK(z.Valid());
   CHECK_NEAR(z.Width(), 10.0, 1e-9);
   CHECK(z.Contains(2000.0));
   CHECK(z.Contains(1995.0));             // inclusive edge
   CHECK(z.Contains(2005.0));             // inclusive edge
   CHECK(!z.Contains(2005.001));

   // Inverted band must be rejected, not silently accepted.
   z.low = 2010.0; z.high = 2000.0;
   CHECK(!z.Valid());
   // Degenerate band (zero width) is not usable either.
   z.low = 2000.0; z.high = 2000.0;
   CHECK(!z.Valid());
}

// ---------------------------------------------------------------------------
// 6. Config validation
// ---------------------------------------------------------------------------
void TestAnalysisConfig()
{
   Print("-- Analysis: config defaults are valid; broken values are refused");

   AnalysisConfig c;
   c.Defaults();
   CHECK(c.Valid());
   CHECK(c.tf_mode == GBE_ATF_M15);        // M15 default per the approved plan
   CHECK(c.swing_k == 2);
   CHECK(c.max_age_bars == 500);
   CHECK(c.impulse_atr_ref == 1.5);
   CHECK_NEAR(c.weights.Sum(), 1.0, 1e-9);

   // Each single-field break must be caught.
   AnalysisConfig b = c; b.swing_k = 0;                 CHECK(!b.Valid());
   b = c; b.max_age_bars = 0;                           CHECK(!b.Valid());
   b = c; b.fvg_fill_tol = 1.5;                         CHECK(!b.Valid());
   b = c; b.fvg_fill_tol = -0.1;                        CHECK(!b.Valid());
   b = c; b.impulse_atr_ref = 0.0;                      CHECK(!b.Valid());
   b = c; b.ob_mitigation_atr = -1.0;                   CHECK(!b.Valid());
   b = c; b.session_len_min = 0;                        CHECK(!b.Valid());
   b = c; b.asia_start_min = 1440;                      CHECK(!b.Valid());
   b = c; b.max_objects = 0;                            CHECK(!b.Valid());

   // Weights that do not sum to 1.0 are a configuration error.
   b = c; b.weights.impulse = 0.50;                     CHECK(!b.Valid());
   // ...and a negative weight is refused even if the sum happens to be 1.0.
   b = c; b.weights.impulse = 0.50; b.weights.htf = -0.10; CHECK(!b.Valid());

   // Weight tolerance: a rounding-level difference must still pass.
   b = c; b.weights.impulse = 0.4005;                   CHECK(b.Valid());

   // Offset sentinel is allowed; a nonsense offset is not.
   b = c; b.server_offset_override = GBE_ANALYSIS_OFFSET_UNSET; CHECK(b.Valid());
   b = c; b.server_offset_override = 9000;                      CHECK(!b.Valid());
}

// ---------------------------------------------------------------------------
// 7. Fingerprint: separate, stable, and sensitive to every field
// ---------------------------------------------------------------------------
void TestAnalysisFingerprint()
{
   Print("-- Analysis: fingerprint is stable and field-sensitive");

   AnalysisConfig a;
   a.Defaults();
   AnalysisConfig b = a;
   CHECK(GBE_AnalysisFingerprint(a) == GBE_AnalysisFingerprint(b));   // deterministic

   // A change in any field that affects emitted zones must change the hash.
   b = a; b.swing_k = 3;
   CHECK(GBE_AnalysisFingerprint(a) != GBE_AnalysisFingerprint(b));

   b = a; b.ob_mitigation_atr = 0.50;          // added during review
   CHECK(GBE_AnalysisFingerprint(a) != GBE_AnalysisFingerprint(b));

   b = a; b.max_zones = 1000;                  // added during review
   CHECK(GBE_AnalysisFingerprint(a) != GBE_AnalysisFingerprint(b));

   b = a; b.weights.sweep = 0.10; b.weights.freshness = 0.25;
   CHECK(GBE_AnalysisFingerprint(a) != GBE_AnalysisFingerprint(b));

   b = a; b.server_offset_override = 180;
   CHECK(GBE_AnalysisFingerprint(a) != GBE_AnalysisFingerprint(b));

   b = a; b.tf_mode = GBE_ATF_M5;
   CHECK(GBE_AnalysisFingerprint(a) != GBE_AnalysisFingerprint(b));

   // The analysis fingerprint must not collide with the engine one for defaults.
   // They are independent hashes over different fields; equality would mean one
   // accidentally aliased the other. The windows array is passed explicitly:
   // GBE_ConfigFingerprint takes a reference parameter, so NULL is not a legal
   // argument here and would not compile.
   int win[];
   ArrayResize(win, 3);
   win[0] = 20; win[1] = 50; win[2] = 200;
   const ulong eng = GBE_ConfigFingerprint("XAUUSD", 10000, 1000, 14, win, 1.0, 0.5, 2, 50, 32);
   CHECK(GBE_AnalysisFingerprint(a) != eng);
}

// ---------------------------------------------------------------------------
// 8. Naming contracts
// ---------------------------------------------------------------------------
void TestNames()
{
   Print("-- Analysis: enum names are total (no silent UNKNOWN)");

   CHECK(GBE_ZoneKindName(GBE_ZONE_FVG_BULL) == "FVG_BULL");
   CHECK(GBE_ZoneKindName(GBE_ZONE_OB_BEAR)  == "OB_BEAR");
   CHECK(GBE_ZoneKindName(GBE_ZONE_NONE)     == "NONE");

   CHECK(GBE_ZoneStateName(GBE_ZS_FRESH)       == "FRESH");
   CHECK(GBE_ZoneStateName(GBE_ZS_INVALIDATED) == "INVALIDATED");
   CHECK(GBE_ZoneStateName(GBE_ZS_EXPIRED)     == "EXPIRED");

   CHECK(GBE_StructureEventName(GBE_SE_BOS)   == "BOS");
   CHECK(GBE_StructureEventName(GBE_SE_CHOCH) == "CHOCH");

   CHECK(GBE_SessionName(GBE_SESS_LONDON) == "LONDON");

   // Enum VALUES are part of the CSV contract: pin them.
   CHECK((int)GBE_ZONE_FVG_BULL == 1);
   CHECK((int)GBE_ZONE_SESSION_LOW == 12);
   CHECK((int)GBE_ZS_EXPIRED == 5);
}

void OnStart()
{
   Print("==== TestAnalysisStructure ====");
   TestSwingHigh();
   TestSwingHighTies();
   TestSwingLow();
   TestNoRepaint();
   TestCollectSwings();
   TestClassifyBreak();
   TestClassifyBreakBoundaries();
   TestTrendFromSwings();
   TestAnalysisZone();
   TestAnalysisConfig();
   TestAnalysisFingerprint();
   TestNames();
   GBE_Summary();
}
