#ifndef GBE_PERFORMANCE_MQH
#define GBE_PERFORMANCE_MQH

class CStopwatch
{
private:
   ulong m_start;
public:
   CStopwatch() : m_start(0) {}
   void  Start()              { m_start = GetMicrosecondCount(); }
   ulong ElapsedUs() const    { return GetMicrosecondCount() - m_start; }
};

void GBE_PrintBench(const string name, const long iterations, const ulong total_us)
{
   const double ns_per_op = (iterations > 0) ? (double)total_us * 1000.0 / (double)iterations : 0.0;
   PrintFormat("[BENCH] %s | ops=%I64d | total=%I64u us | %.1f ns/op",
               name, iterations, total_us, ns_per_op);
}

// مجسّ تشغيلي: متوسط وأقصى زمن لمقطع داخل الـ EA.
// عند enabled=false يصبح Begin/End فارغين (للقياس بدون تكلفة الـ probe).
class CPerfProbe
{
private:
   string m_name;
   bool   m_on;
   ulong  m_t0, m_calls, m_total, m_max;
public:
   CPerfProbe() : m_name(""), m_on(true), m_t0(0), m_calls(0), m_total(0), m_max(0) {}
   void Init(const string name, const bool enabled = true)
   {
      m_name = name; m_on = enabled; m_calls = 0; m_total = 0; m_max = 0;
   }
   void Begin() { if(m_on) m_t0 = GetMicrosecondCount(); }
   void End()
   {
      if(!m_on) return;
      const ulong d = GetMicrosecondCount() - m_t0;
      m_calls++; m_total += d;
      if(d > m_max) m_max = d;
   }
   ulong  Calls() const { return m_calls; }
   double AvgUs() const { return (m_calls > 0) ? ((double)m_total / (double)m_calls) : 0.0; }
   ulong  Max()   const { return m_max; }

   void Report() const
   {
      if(m_calls == 0) return;
      PrintFormat("[PROBE] %s | calls=%I64u | avg=%.3f us | max=%I64u us",
                  m_name, m_calls, (double)m_total / (double)m_calls, m_max);
   }
};

#endif