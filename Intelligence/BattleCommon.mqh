#ifndef GBE_BATTLECOMMON_MQH
#define GBE_BATTLECOMMON_MQH

#include "../Core/Types.mqh"

#define GBE_NTF               5       // D1, H4, H1, M15, M5 (من الأكبر للأصغر)
#define GBE_LEVEL_RESISTANCE  1       // أعلى النافذة
#define GBE_LEVEL_SUPPORT    -1       // أدنى النافذة
#define GBE_EPS               1e-9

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