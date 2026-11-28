#ifndef GBE_SLIDINGWINDOW_MQH
#define GBE_SLIDINGWINDOW_MQH

#include "RingBuffer.mqh"

// مجموع/متوسط آخر N قيمة. Push = O(1) amortized.
// الجمع والطرح المتكرر يراكم خطأ فاصلة عائمة، لذلك يُعاد الجمع الدقيق كل N دفعة.
// مناسب أيضاً لنسبة النجاح: ادفع 1.0 للنجاح و0.0 للفشل، و Mean() = النسبة.
class CSlidingWindow
{
private:
   CRingBuffer<double> m_buf;
   double              m_sum;
   int                 m_since;

   void Resum()
   {
      double s = 0.0, x = 0.0;
      for(int i = 0; i < m_buf.Count(); i++) { m_buf.Get(i, x); s += x; }
      m_sum = s; m_since = 0;
   }

public:
   CSlidingWindow() : m_sum(0.0), m_since(0) {}

   bool Init(const int window)
   {
      if(!m_buf.Init(window)) return false;
      m_sum = 0.0; m_since = 0;
      return true;
   }

   void Reset() { m_buf.Clear(); m_sum = 0.0; m_since = 0; }

   void Push(const double v)
   {
      double old = 0.0;
      if(m_buf.PushEvict(v, old)) m_sum += v - old;
      else                        m_sum += v;
      if(++m_since >= m_buf.Capacity()) Resum();
   }

   int    Count()  const { return m_buf.Count(); }
   bool   IsFull() const { return m_buf.IsFull(); }
   double Sum()    const { return m_sum; }
   double Mean()   const { return (m_buf.Count() > 0) ? m_sum / m_buf.Count() : 0.0; }
};

#endif