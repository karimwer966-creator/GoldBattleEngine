#ifndef GBE_BATTLECOMMON_MQH
#define GBE_BATTLECOMMON_MQH

#include "../Core/Types.mqh"

#define GBE_NTF               5       // D1, H4, H1, M15, M5 (من الأكبر للأصغر)
#define GBE_LEVEL_RESISTANCE  1       // أعلى النافذة
#define GBE_LEVEL_SUPPORT    -1       // أدنى النافذة
#define GBE_EPS               1e-9

// CB-05: index of a timeframe in GBE_NTF order (D1..M5), -1 when it is not one
// of the five. Used to look up a level's own ATR.
//
// Deliberately NOT a struct: CBattleTracker owns the table as members
// (SetAtr/ClearAtr), because MQL5 cannot pass a pointer to a struct and this is
// shared by several call sites.
int GBE_TfIndex(const ENUM_TIMEFRAMES tf)
{
   switch(tf)
   {
      case PERIOD_D1:  return 0;
      case PERIOD_H4:  return 1;
      case PERIOD_H1:  return 2;
      case PERIOD_M15: return 3;
      case PERIOD_M5:  return 4;
      default:         return -1;
   }
}

// CB-05: choose the row range to feed a timeframe's ATR from, given a frame of
// bars in CMarketData order (index 0 = NEWEST closed bar) and the historical M5
// bar T currently being replayed.
//
// Output contract: on a hit, rows [first .. first+n-1] are exactly the bars that
// are (a) closed at T -- time + tf_sec <= T -- and (b) newer than `last`, and
// they run OLDEST-FIRST contiguous from `first`.
//
// Why this is a separate pure function: the first version of this loop fed a
// STILL-FORMING bar into the ATR and then moved the watermark onto it, i.e. it
// leaked a bar from ahead of T into a volatility input (see
// docs/STATUS_PER_TF_ATR_AND_EXEC.md). The frame is loaded at the LATEST time,
// so during warm-up the newest rows are in T's future -- skipping them is not
// optional. Keeping the selection pure means the real loop is unit-testable
// without a terminal or a CMarketData.
//
// Returns false when nothing should be consumed this call.
bool GBE_SelectClosedRows(const datetime &times[], const int n, const datetime tf_sec,
                          const datetime T, const datetime last,
                          int &first, int &count)
{
   first = -1;
   count = 0;
   if(n <= 0) return false;
   for(int s = 0; s < n; s++)
   {
      // Still forming at T (or, during warm-up, not yet reached): skip, but do
      // NOT let it into the applied range.
      if(times[s] + tf_sec > T) continue;
      if(times[s] <= last) break;              // reached the already-consumed run
      if(first < 0) first = s;
      count++;
   }
   return count > 0;
}

struct BattleLevel
{
   ENUM_TIMEFRAMES tf;
   int             kind;     // GBE_LEVEL_RESISTANCE / GBE_LEVEL_SUPPORT
   double          price;
};

// كل العتبات يضعها المستخدم. Reset() يجعلها غير صالحة عمداً.
struct BattleParams
{
   double attack_k;        // مضاعف ATR للاختراق (>= 0)
   double tail_ratio;      // نسبة الذيل إلى مدى الشمعة (0, 1]
   int    break_closes;    // عدد الإغلاقات المتتالية للكسر (>= 1)
   int    expire_bars;     // شموع الخمول قبل انتهاء المعركة (>= 1)

   void Reset() { attack_k = 0.0; tail_ratio = 0.0; break_closes = 0; expire_bars = 0; }
   bool Valid() const
   {
      return attack_k >= 0.0 && tail_ratio > 0.0 && tail_ratio <= 1.0
          && break_closes >= 1 && expire_bars >= 1;
   }
};

#endif