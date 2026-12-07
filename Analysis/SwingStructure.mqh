//+------------------------------------------------------------------+
//| SwingStructure.mqh                                               |
//| GoldBattleEngine - Analysis layer: swings, BOS, CHoCH            |
//|                                                                  |
//| PURE MODULE. No ObjectCreate, no Print, no iTime, no globals.     |
//| Everything is a function of its arguments, so it is testable      |
//| without a terminal -- the same discipline as GBE_ComputeOpenBar.  |
//|                                                                  |
//| Bar arrays are in MQL5 series order: index 0 is the NEWEST bar.   |
//| Every loop below is written for that order. Pass them the other   |
//| way round and the swing detector will happily invert.             |
//+------------------------------------------------------------------+
#ifndef GBE_SWING_STRUCTURE_MQH
#define GBE_SWING_STRUCTURE_MQH

#include "AnalysisTypes.mqh"

// ---------------------------------------------------------------------------
// A bar is a swing high if its high is STRICTLY greater than every high within
// `k` bars on each side.
//
// Strict inequality is a decision, not an accident: with `>=` a flat run of
// equal highs produces a swing at every bar in the run, and on XAUUSD that is
// most of the tape. Requiring strict greater gives one swing per plateau at
// best, and none if two bars tie for the maximum.
//
// The window is clipped at the array edges rather than wrapping: a bar near
// index 0 or n-1 is compared only against the neighbours that exist. That is
// why a swing can only be CONFIRMED k bars after it forms -- see
// GBE_CollectSwings.
// ---------------------------------------------------------------------------
bool GBE_IsSwingHigh(const MqlRates &r[], const int n, const int i, const int k)
{
   if(i < 0 || i >= n || k < 1) return false;
   const double v = r[i].high;
   const int lo = (i - k < 0)  ? 0     : i - k;
   const int hi = (i + k > n - 1) ? n - 1 : i + k;
   for(int j = lo; j <= hi; j++)
   {
      if(j == i) continue;
      if(r[j].high >= v) return false;      // a neighbour ties or beats it
   }
   return true;
}

bool GBE_IsSwingLow(const MqlRates &r[], const int n, const int i, const int k)
{
   if(i < 0 || i >= n || k < 1) return false;
   const double v = r[i].low;
   const int lo = (i - k < 0)  ? 0     : i - k;
   const int hi = (i + k > n - 1) ? n - 1 : i + k;
   for(int j = lo; j <= hi; j++)
   {
      if(j == i) continue;
      if(r[j].low <= v) return false;
   }
   return true;
}

// ---------------------------------------------------------------------------
// Collect CONFIRMED swings only.
//
// A swing at index i needs k bars to its right, i.e. bars with a SMALLER index
// in series order. In series order index 0 is newest, so "to the right" means
// i-k >= 0. Indices in [0, k-1] can therefore never be confirmed, which is
// exactly the anti-repaint rule: the newest k bars are never reported.
//
// Output arrays are resized and filled in ascending index order (newest first).
// Returns the number of confirmed swing highs.
// ---------------------------------------------------------------------------
int GBE_CollectSwings(const MqlRates &r[], const int n, const int k,
                      int &highs[], int &lows[])
{
   ArrayResize(highs, 0);
   ArrayResize(lows, 0);
   if(n <= 0 || k < 1) return 0;

   int nh = 0, nl = 0;
   // Start at k (needs k bars newer than it) and stop at n-1-k (needs k bars
   // older). Anything outside that range cannot be confirmed.
   for(int i = k; i + k <= n - 1; i++)
   {
      if(GBE_IsSwingHigh(r, n, i, k))
      {
         ArrayResize(highs, nh + 1);
         highs[nh++] = i;
      }
      if(GBE_IsSwingLow(r, n, i, k))
      {
         ArrayResize(lows, nl + 1);
         lows[nl++] = i;
      }
   }
   return nh;
}

// ---------------------------------------------------------------------------
// Classify a close against the last confirmed swing levels.
//
// BOS   = the close breaks the swing in the direction the trend is already
//         going. The market continues; structure is intact.
// CHoCH = the close breaks the OPPOSING swing. Character has changed.
//
// Strict comparisons: a close exactly equal to the level is NONE. An equality
// is not a break, and treating it as one would fire a BOS on every touch of a
// round number on gold.
//
// `last_swing_high` / `last_swing_low` must be the most recent CONFIRMED
// levels. Pass a value <= 0 for "not available": with no swing high there can
// be no bullish break, and the function returns NONE rather than guessing.
// ---------------------------------------------------------------------------
ENUM_GBE_STRUCTURE_EVENT GBE_ClassifyBreak(const double close,
                                           const double last_swing_high,
                                           const double last_swing_low,
                                           const ENUM_GBE_TREND trend)
{
   if(close <= 0.0) return GBE_SE_NONE;

   const bool has_high = (last_swing_high > 0.0);
   const bool has_low  = (last_swing_low  > 0.0);

   if(has_high && close > last_swing_high)
   {
      // Broke upward. With an up trend that is continuation; with a down trend
      // it is a change of character.
      if(trend == GBE_TREND_UP)   return GBE_SE_BOS;
      if(trend == GBE_TREND_DOWN) return GBE_SE_CHOCH;
      return GBE_SE_NONE;                    // no trend => no classification
   }
   if(has_low && close < last_swing_low)
   {
      if(trend == GBE_TREND_DOWN) return GBE_SE_BOS;
      if(trend == GBE_TREND_UP)   return GBE_SE_CHOCH;
      return GBE_SE_NONE;
   }
   return GBE_SE_NONE;
}

// ---------------------------------------------------------------------------
// Which trend is the structure currently in, judged from the last two confirmed
// swing highs and the last two confirmed swing lows.
//
// Higher highs AND higher lows => UP. Lower highs AND lower lows => DOWN.
// Anything else (one making a higher high while the other makes a lower low) is
// NONE: that is a contracting or expanding range, and calling it a trend is how
// a structure detector starts inventing direction out of noise.
// ---------------------------------------------------------------------------
ENUM_GBE_TREND GBE_TrendFromSwings(const int &highs[], const int &lows[],
                                   const MqlRates &r[], const int n)
{
   const int nh = ArraySize(highs);
   const int nl = ArraySize(lows);
   if(nh < 2 || nl < 2) return GBE_TREND_NONE;

   // Arrays are ascending index = newest first, so highs[0] is the newest.
   const int h0 = highs[0], h1 = highs[1];
   const int l0 = lows[0],  l1 = lows[1];
   if(h0 < 0 || h0 >= n || h1 < 0 || h1 >= n) return GBE_TREND_NONE;
   if(l0 < 0 || l0 >= n || l1 < 0 || l1 >= n) return GBE_TREND_NONE;

   const bool hh = (r[h0].high > r[h1].high);     // newer high is higher
   const bool hl = (r[l0].low  > r[l1].low);      // newer low is higher
   const bool lh = (r[h0].high < r[h1].high);
   const bool ll = (r[l0].low  < r[l1].low);

   if(hh && hl) return GBE_TREND_UP;
   if(lh && ll) return GBE_TREND_DOWN;
   return GBE_TREND_NONE;
}

#endif
