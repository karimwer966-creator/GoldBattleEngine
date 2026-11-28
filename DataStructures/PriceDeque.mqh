#ifndef GBE_PRICEDEQUE_MQH
#define GBE_PRICEDEQUE_MQH

// Monotonic Deque: أعلى/أدنى قيمة ضمن نافذة منزلقة بحجم W.
// Push = O(1) amortized. السعة = W (لا يتجاوزها أبداً).
class CMonotonicDeque
{
private:
   long   m_seq[];
   double m_val[];
   int    m_cap;
   int    m_head;
   int    m_count;
   int    m_window;
   bool   m_is_max;
   long   m_next_seq;

   int Idx(const int i) const
   {
      int p = m_head + i;
      if(p >= m_cap) p -= m_cap;
      return p;
   }

public:
   CMonotonicDeque() : m_cap(0), m_head(0), m_count(0), m_window(0),
                       m_is_max(true), m_next_seq(0) {}

   bool Init(const int window, const bool is_max)
   {
      if(window <= 0) return false;
      if(ArrayResize(m_seq, window) != window) return false;
      if(ArrayResize(m_val, window) != window) return false;
      m_cap = window; m_window = window; m_is_max = is_max;
      Reset();
      return true;
   }

   void Reset() { m_head = 0; m_count = 0; m_next_seq = 0; }

   void Push(const double v)
   {
      if(m_cap <= 0) return;
      const long seq = m_next_seq++;

      // 1) إخراج العناصر المنتهية من مقدمة النافذة
      while(m_count > 0 && m_seq[m_head] <= seq - m_window)
      {
         m_head++; if(m_head >= m_cap) m_head = 0;
         m_count--;
      }
      // 2) إخراج العناصر الأضعف من الخلف (تحافظ على الرتابة)
      while(m_count > 0)
      {
         const double b = m_val[Idx(m_count - 1)];
         if(m_is_max ? (b <= v) : (b >= v)) m_count--;
         else break;
      }
      // 3) إضافة الجديد
      const int p = Idx(m_count);
      m_seq[p] = seq; m_val[p] = v;
      m_count++;
   }

   bool Value(double &out) const
   {
      if(m_count == 0) return false;
      out = m_val[m_head];
      return true;
   }

   bool IsReady() const { return m_next_seq >= m_window; }   // النافذة امتلأت
   int  Window()  const { return m_window; }
   int  Size()    const { return m_count; }                   // للاختبار
};

// أعلى High وأدنى Low خلال آخر W شموع
class CPriceWindow
{
private:
   CMonotonicDeque m_hi;
   CMonotonicDeque m_lo;
public:
   bool Init(const int window)
   {
      return m_hi.Init(window, true) && m_lo.Init(window, false);
   }
   void Reset()                                   { m_hi.Reset(); m_lo.Reset(); }
   void Push(const double high, const double low) { m_hi.Push(high); m_lo.Push(low); }
   bool IsReady() const                           { return m_hi.IsReady(); }
   bool Highest(double &v) const                  { return m_hi.Value(v); }
   bool Lowest(double &v)  const                  { return m_lo.Value(v); }
   bool Range(double &r) const
   {
      double h, l;
      if(!m_hi.Value(h) || !m_lo.Value(l)) return false;
      r = h - l;
      return true;
   }
};

#endif