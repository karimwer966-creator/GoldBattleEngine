#ifndef GBE_DATAMANAGER_MQH
#define GBE_DATAMANAGER_MQH

#include "../DataStructures/RingBuffer.mqh"

// شموع مغلقة فقط لإطار زمني واحد. shift 0 = آخر شمعة مغلقة.
class CMarketData
{
private:
   string                m_symbol;
   ENUM_TIMEFRAMES       m_tf;
   CRingBuffer<MqlRates> m_bars;
   MqlRates              m_tmp[];          // يُعاد استخدامه (لا يُنشأ كل tick)
   datetime              m_last_closed;
   bool                  m_ready;

   bool Load()
   {
      MqlRates rates[];
      const int cap = m_bars.Capacity();
      const int got = CopyRates(m_symbol, m_tf, 1, cap, rates);   // من الشمعة 1 = مغلقة فقط
      if(got <= 0) return false;                                  // التاريخ غير جاهز بعد
      m_bars.Clear();
      for(int i = 0; i < got; i++) m_bars.Push(rates[i]);         // الأقدم أولاً
      m_last_closed = rates[got - 1].time;
      m_ready = true;
      return true;
   }

public:
   CMarketData() : m_symbol(""), m_tf(PERIOD_CURRENT), m_last_closed(0), m_ready(false) {}

   bool Init(const string symbol, const ENUM_TIMEFRAMES tf, const int capacity)
   {
      m_symbol = symbol; m_tf = tf; m_ready = false; m_last_closed = 0;
      if(!SymbolSelect(symbol, true)) return false;
      return m_bars.Init(capacity);
   }

   bool            IsReady() const { return m_ready; }
   int             Count()   const { return m_bars.Count(); }
   datetime        LastClosedTime() const { return m_last_closed; }
   ENUM_TIMEFRAMES Timeframe() const { return m_tf; }

   // يُرجع عدد الشموع المغلقة الجديدة (0 في معظم الـ ticks).
   int Update()
   {
      if(!m_ready) { Load(); return 0; }

      const datetime last_closed = iTime(m_symbol, m_tf, 1);
      if(last_closed == 0 || last_closed <= m_last_closed) return 0;

      // يغطي أيضاً الشموع الفائتة بعد انقطاع الاتصال
      const int got = CopyRates(m_symbol, m_tf, m_last_closed + 1, last_closed, m_tmp);
      if(got <= 0) return 0;                                      // إعادة المحاولة لاحقاً

      for(int i = 0; i < got; i++) m_bars.Push(m_tmp[i]);
      m_last_closed = m_tmp[got - 1].time;
      return got;
   }

   bool Bar(const int shift, MqlRates &r) const { return m_bars.GetLatest(shift, r); }
};

#define GBE_TF_COUNT 5

// نقطة الوصول الوحيدة لبيانات D1/H4/H1/M15/M5
class CDataManager
{
private:
   CMarketData     *m_tf[GBE_TF_COUNT];
   ENUM_TIMEFRAMES  m_tfs[GBE_TF_COUNT];
   int              m_new[GBE_TF_COUNT];
   string           m_symbol;
   datetime         m_gate;     // وقت آخر شمعة M5 مغلقة تمت معالجتها بالكامل

   int Index(const ENUM_TIMEFRAMES tf) const
   {
      for(int i = 0; i < GBE_TF_COUNT; i++) if(m_tfs[i] == tf) return i;
      return -1;
   }

public:
   CDataManager() : m_symbol(""), m_gate(0)
   {
      m_tfs[0] = PERIOD_M5;  m_tfs[1] = PERIOD_M15; m_tfs[2] = PERIOD_H1;
      m_tfs[3] = PERIOD_H4;  m_tfs[4] = PERIOD_D1;
      for(int i = 0; i < GBE_TF_COUNT; i++) { m_tf[i] = NULL; m_new[i] = 0; }
   }
   ~CDataManager()
   {
      for(int i = 0; i < GBE_TF_COUNT; i++) if(m_tf[i] != NULL) { delete m_tf[i]; m_tf[i] = NULL; }
   }

   // التخصيص هنا مرة واحدة (ليس في مسار الـ tick). التحميل كسول إذا لم يكن التاريخ جاهزاً.
   bool Init(const string symbol, const int m5_bars = 10000, const int htf_bars = 1000)
   {
      m_symbol = symbol; m_gate = 0;
      for(int i = 0; i < GBE_TF_COUNT; i++)
      {
         if(m_tf[i] != NULL) delete m_tf[i];
         m_tf[i] = new CMarketData();
         if(!m_tf[i].Init(symbol, m_tfs[i], (i == 0) ? m5_bars : htf_bars)) return false;
      }
      return true;
   }

   // يُرجع عدد شموع M5 المغلقة الجديدة. لكل إطار: NewBars(tf)
   // بوابة: إغلاق أي إطار أعلى يتزامن مع إغلاق شمعة M5، فيكفي فحص iTime لـ M5 واحدة في كل tick.
   int Update()
   {
      const datetime t = iTime(m_symbol, PERIOD_M5, 1);
      if(m_gate != 0 && t == m_gate)               // لا شمعة M5 جديدة => لا إطار جديد
      {
         for(int i = 0; i < GBE_TF_COUNT; i++) m_new[i] = 0;
         return 0;
      }
      for(int i = 0; i < GBE_TF_COUNT; i++)
         m_new[i] = (m_tf[i] != NULL) ? m_tf[i].Update() : 0;

      // لا نغلق البوابة إلا إذا كانت كل الأطر جاهزة وM5 استُهلكت فعلاً (وإلا تستمر المحاولة)
      if(AllReady() && m_tf[0].LastClosedTime() == t) m_gate = t;
      return m_new[0];
   }

   int NewBars(const ENUM_TIMEFRAMES tf) const { const int i = Index(tf); return (i < 0) ? 0 : m_new[i]; }

   CMarketData *Frame(const ENUM_TIMEFRAMES tf)
   {
      const int i = Index(tf);
      return (i < 0) ? NULL : m_tf[i];
   }

   bool AllReady() const
   {
      for(int i = 0; i < GBE_TF_COUNT; i++)
         if(m_tf[i] == NULL || !m_tf[i].IsReady()) return false;
      return true;
   }
};

#endif