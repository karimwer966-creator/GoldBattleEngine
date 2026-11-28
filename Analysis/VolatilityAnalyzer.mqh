#ifndef GBE_VOLATILITY_MQH
#define GBE_VOLATILITY_MQH

// ATR بتمهيد Wilder. Update = O(1)، بلا مصفوفات، بلا إعادة حساب للتاريخ.
// أول `period` شموع تُستخدم لحساب المتوسط الأولي، ثم يبدأ التمهيد.
class CIncrementalATR
{
private:
   int    m_period;
   int    m_seeded;
   double m_seed_sum;
   double m_atr;
   double m_prev_close;
   bool   m_has_prev;
   bool   m_ready;

public:
   CIncrementalATR() : m_period(0), m_seeded(0), m_seed_sum(0.0), m_atr(0.0),
                       m_prev_close(0.0), m_has_prev(false), m_ready(false) {}

   bool Init(const int period)
   {
      if(period <= 0) return false;
      m_period = period;
      Reset();
      return true;
   }

   void Reset()
   {
      m_seeded = 0; m_seed_sum = 0.0; m_atr = 0.0;
      m_prev_close = 0.0; m_has_prev = false; m_ready = false;
   }

   void Update(const double high, const double low, const double close)
   {
      if(m_period <= 0) return;
      double tr = high - low;
      if(m_has_prev)
         tr = MathMax(tr, MathMax(MathAbs(high - m_prev_close), MathAbs(low - m_prev_close)));
      m_prev_close = close; m_has_prev = true;

      if(!m_ready)
      {
         m_seed_sum += tr; m_seeded++;
         if(m_seeded >= m_period) { m_atr = m_seed_sum / m_period; m_ready = true; }
      }
      else
         m_atr = (m_atr * (m_period - 1) + tr) / m_period;
   }

   bool   IsReady() const { return m_ready; }
   double Value()   const { return m_atr; }
};

#endif