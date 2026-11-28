#ifndef GBE_LEVELBOOK_MQH
#define GBE_LEVELBOOK_MQH

#include "../DataStructures/PriceDeque.mqh"
#include "BattleCommon.mqh"

// نافذة مستويات لكل إطار. Push مقيّد بالزمن: لا تدخل شمعة إطار قبل أن تُغلق عند T.
class CLevelBook
{
private:
   ENUM_TIMEFRAMES m_tf[GBE_NTF];
   CPriceWindow    m_win[GBE_NTF];
   int             m_w[GBE_NTF];
   datetime        m_last[GBE_NTF];
public:
   CLevelBook()
   {
      m_tf[0] = PERIOD_D1;  m_tf[1] = PERIOD_H4;  m_tf[2] = PERIOD_H1;
      m_tf[3] = PERIOD_M15; m_tf[4] = PERIOD_M5;
      for(int k = 0; k < GBE_NTF; k++) { m_w[k] = 0; m_last[k] = 0; }
   }

   // windows[k] = 0: الإطار غير مستخدم. يجب تفعيل إطار واحد على الأقل.
   bool Init(const int &windows[])
   {
      if(ArraySize(windows) != GBE_NTF) return false;
      int on = 0;
      for(int k = 0; k < GBE_NTF; k++)
      {
         if(windows[k] < 0) return false;
         m_w[k] = windows[k];
         m_last[k] = 0;
         if(windows[k] > 0)
         {
            if(!m_win[k].Init(windows[k])) return false;
            on++;
         }
      }
      return on > 0;
   }

   bool            Enabled(const int k)  const { return k >= 0 && k < GBE_NTF && m_w[k] > 0; }
   ENUM_TIMEFRAMES Tf(const int k)       const { return m_tf[k]; }
   datetime        LastTime(const int k) const { return m_last[k]; }

   // true: عولجت الشمعة (دخلت أو كانت قديمة). false: لم تُغلق بعد عند T.
   bool Push(const int k, const MqlRates &r, const datetime T)
   {
      if(r.time + PeriodSeconds(m_tf[k]) > T) return false;
      if(r.time > m_last[k])
      {
         m_win[k].Push(r.high, r.low);
         m_last[k] = r.time;
      }
      return true;
   }

   // يملأ out بمستويين لكل إطار جاهز (مقاومة ثم دعم)، من الأكبر للأصغر.
   int Collect(BattleLevel &out[])
   {
      int n = 0;
      double h = 0.0, l = 0.0;
      for(int k = 0; k < GBE_NTF; k++)
      {
         if(m_w[k] <= 0 || !m_win[k].IsReady()) continue;
         if(!m_win[k].Highest(h) || !m_win[k].Lowest(l)) continue;
         if(n + 2 > ArraySize(out)) break;
         out[n].tf = m_tf[k]; out[n].kind = GBE_LEVEL_RESISTANCE; out[n].price = h; n++;
         out[n].tf = m_tf[k]; out[n].kind = GBE_LEVEL_SUPPORT;    out[n].price = l; n++;
      }
      return n;
   }
};

#endif