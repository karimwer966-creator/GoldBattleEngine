#ifndef GBE_BATTLECOMMON_MQH
#define GBE_BATTLECOMMON_MQH

#include "../Core/Types.mqh"

#define GBE_NTF               5       // D1, H4, H1, M15, M5 (من الأكبر للأصغر)
#define GBE_LEVEL_RESISTANCE  1       // أعلى النافذة
#define GBE_LEVEL_SUPPORT    -1       // أدنى النافذة
#define GBE_EPS               1e-9

// Per-timeframe ATR table handed to CBattleTracker::OnBar.
// strength is defined as "bar range / ATR of the timeframe the level belongs to".
// Passing a single M5 ATR for a D1 level inflated that level's strength by the
// M5/D1 volatility ratio, so cross-timeframe contributions were not comparable
// (audit CB-05). When a slot is not enabled (value <= 0) the tracker falls back
// to the single M5 ATR it is also given, which keeps every existing single-ATR
// caller byte-identical.
struct BattleAtrSet
{
   double atr[GBE_NTF];     // 0=D1 1=H4 2=H1 3=M15 4=M5 ; <=0 = unknown, use fallback
   bool   enabled[GBE_NTF]; // true = atr[k] is authoritative for that timeframe

   void Reset()
   {
      for(int k = 0; k < GBE_NTF; k++) { atr[k] = 0.0; enabled[k] = false; }
   }
   void Set(const int k, const double v)
   {
      if(k < 0 || k >= GBE_NTF) return;
      atr[k] = v; enabled[k] = (v > 0.0);
   }
   // Timeframe index in GBE_NTF order (D1..M5), -1 when not one of the five.
   static int Index(const ENUM_TIMEFRAMES tf)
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
};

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