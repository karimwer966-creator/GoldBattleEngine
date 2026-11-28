#ifndef GBE_RINGBUFFER_MQH
#define GBE_RINGBUFFER_MQH

// Ring Buffer ثابت السعة. التخصيص مرة واحدة في Init فقط.
// Push = O(1) بلا تحريك عناصر. الفهرسة: 0 = الأقدم.
template<typename T>
class CRingBuffer
{
private:
   T   m_data[];
   int m_capacity;
   int m_head;     // موضع الأقدم
   int m_count;

   int Physical(const int logical) const
   {
      int p = m_head + logical;
      if(p >= m_capacity) p -= m_capacity;
      return p;
   }

public:
   CRingBuffer() : m_capacity(0), m_head(0), m_count(0) {}

   bool Init(const int capacity)
   {
      if(capacity <= 0) return false;
      if(ArrayResize(m_data, capacity) != capacity) return false;
      m_capacity = capacity; m_head = 0; m_count = 0;
      return true;
   }

   void Clear()            { m_head = 0; m_count = 0; }
   int  Count()    const   { return m_count; }
   int  Capacity() const   { return m_capacity; }
   bool IsFull()   const   { return m_capacity > 0 && m_count == m_capacity; }
   bool IsEmpty()  const   { return m_count == 0; }

   // false فقط إذا لم تتم التهيئة. عند الامتلاء يُستبدل الأقدم.
   bool Push(const T &item)
   {
      if(m_capacity <= 0) return false;
      if(m_count == m_capacity)
      {
         m_data[m_head] = item;
         m_head = Physical(1);
      }
      else
      {
         m_data[Physical(m_count)] = item;
         m_count++;
      }
      return true;
   }

   // نفس Push لكن يُرجع العنصر المطرود. true إذا طُرد عنصر فعلاً.
   bool PushEvict(const T &item, T &evicted)
   {
      if(m_capacity <= 0) return false;
      if(m_count == m_capacity)
      {
         evicted = m_data[m_head];
         m_data[m_head] = item;
         m_head = Physical(1);
         return true;
      }
      m_data[Physical(m_count)] = item;
      m_count++;
      return false;
   }

   // index 0 = الأقدم
   bool Get(const int index, T &out) const
   {
      if(index < 0 || index >= m_count) return false;
      out = m_data[Physical(index)];
      return true;
   }

   // shift 0 = الأحدث
   bool GetLatest(const int shift, T &out) const
   {
      if(shift < 0 || shift >= m_count) return false;
      out = m_data[Physical(m_count - 1 - shift)];
      return true;
   }
};

#endif