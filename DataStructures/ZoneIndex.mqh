#ifndef GBE_ZONEINDEX_MQH
#define GBE_ZONEINDEX_MQH

#include "../Core/Types.mqh"

struct PriceZone
{
   ulong          id;
   double         low;
   double         high;
   double         strength;
   ENUM_GBE_SIDE  side;
   datetime       created;
};

// Query: O(log n + k). Add/Remove: O(n) بسبب الإزاحة (مقبول لـ n <= بضع مئات).
class CZoneIndex
{
private:
   PriceZone m_z[];
   int       m_cap;
   int       m_count;
   double    m_max_width;   // لا يُنقَص عند الحذف (محافظ لكنه يبقي البحث صحيحاً)

   // أول فهرس low >= price
   int LowerBoundLow(const double price) const
   {
      int lo = 0, hi = m_count;
      while(lo < hi)
      {
         const int mid = lo + (hi - lo) / 2;
         if(m_z[mid].low < price) lo = mid + 1; else hi = mid;
      }
      return lo;
   }

public:
   CZoneIndex() : m_cap(0), m_count(0), m_max_width(0.0) {}

   bool Init(const int capacity)
   {
      if(capacity <= 0) return false;
      if(ArrayResize(m_z, capacity) != capacity) return false;
      m_cap = capacity; m_count = 0; m_max_width = 0.0;
      return true;
   }

   void Clear()       { m_count = 0; m_max_width = 0.0; }
   int  Count() const { return m_count; }

   bool At(const int i, PriceZone &out) const
   {
      if(i < 0 || i >= m_count) return false;
      out = m_z[i];
      return true;
   }

   bool Add(const PriceZone &z)
   {
      if(m_cap <= 0 || m_count >= m_cap) return false;
      if(z.low > z.high) return false;
      const int pos = LowerBoundLow(z.low);
      for(int i = m_count; i > pos; i--) m_z[i] = m_z[i - 1];
      m_z[pos] = z;
      m_count++;
      const double w = z.high - z.low;
      if(w > m_max_width) m_max_width = w;
      return true;
   }

   bool RemoveAt(const int index)
   {
      if(index < 0 || index >= m_count) return false;
      for(int i = index; i < m_count - 1; i++) m_z[i] = m_z[i + 1];
      m_count--;
      return true;
   }

   bool RemoveById(const ulong id)
   {
      for(int i = 0; i < m_count; i++)
         if(m_z[i].id == id) return RemoveAt(i);
      return false;
   }

   // المناطق التي تحتوي السعر. تُملأ out حتى ArraySize(out) (حجّمها مسبقاً).
   // يُرجع عدد ما وُجد (محدود بحجم out).
   int Query(const double price, PriceZone &out[]) const
   {
      const int max_out = ArraySize(out);
      int n = 0;
      for(int i = LowerBoundLow(price - m_max_width); i < m_count && m_z[i].low <= price; i++)
      {
         if(m_z[i].high >= price)
         {
            if(n < max_out) out[n] = m_z[i];
            n++;
            if(n >= max_out) break;
         }
      }
      return n;
   }
};

#endif