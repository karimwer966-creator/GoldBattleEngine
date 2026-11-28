#ifndef GBE_BATTLEDETECTORS_MQH
#define GBE_BATTLEDETECTORS_MQH

#include "BattleCommon.mqh"

// Attack: إغلاق خلف المستوى بمقدار k*ATR على الأقل.
class CAttackDetector
{
private:
   double m_k;
public:
   CAttackDetector() : m_k(-1.0) {}
   bool Init(const double k) { if(k < 0.0) return false; m_k = k; return true; }

   bool Detect(const MqlRates &c, const double atr, const BattleLevel &lv,
               double &strength, ENUM_GBE_SIDE &side) const
   {
      if(m_k < 0.0 || atr <= 0.0) return false;
      const double range = c.high - c.low;
      if(range <= 0.0) return false;
      double beyond;
      if(lv.kind > 0) { beyond = c.close - lv.price; side = GBE_SIDE_BUY;  }
      else            { beyond = lv.price - c.close; side = GBE_SIDE_SELL; }
      if(beyond <= 0.0) return false;
      if(beyond + GBE_EPS < m_k * atr) return false;
      strength = range / atr;
      return true;
   }
};

// Defense: ذيل يخترق المستوى والإغلاق يعود داخله بذيل طويل.
class CDefenseDetector
{
private:
   double m_ratio;
public:
   CDefenseDetector() : m_ratio(0.0) {}
   bool Init(const double ratio) { if(ratio <= 0.0 || ratio > 1.0) return false; m_ratio = ratio; return true; }

   bool Detect(const MqlRates &c, const double atr, const BattleLevel &lv,
               double &strength, ENUM_GBE_SIDE &side) const
   {
      if(m_ratio <= 0.0 || atr <= 0.0) return false;
      const double range = c.high - c.low;
      if(range <= 0.0) return false;
      double tail;
      if(lv.kind > 0)
      {
         if(!(c.high > lv.price && c.close <= lv.price)) return false;
         tail = c.high - MathMax(c.open, c.close);
         side = GBE_SIDE_SELL;                  // البائعون يدافعون عن المقاومة
      }
      else
      {
         if(!(c.low < lv.price && c.close >= lv.price)) return false;
         tail = MathMin(c.open, c.close) - c.low;
         side = GBE_SIDE_BUY;                   // المشترون يدافعون عن الدعم
      }
      if(tail + GBE_EPS < m_ratio * range) return false;
      strength = tail / atr;
      return true;
   }
};

#endif