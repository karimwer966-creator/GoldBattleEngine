#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Core/Performance.mqh"
#include "../DataStructures/RingBuffer.mqh"
#include "../DataStructures/PriceDeque.mqh"

input int InpWindow     = 200;
input int InpIterations = 1000000;

void OnStart()
{
   CStopwatch sw;
   double sink = 0.0;

   // 1) RingBuffer<double>.Push
   CRingBuffer<double> rb; rb.Init(512);
   sw.Start();
   for(int i = 0; i < InpIterations; i++) { double v = i; rb.Push(v); }
   GBE_PrintBench("RingBuffer<double>.Push", InpIterations, sw.ElapsedUs());

   // 2) RingBuffer<MarketEvent>.Push
   CRingBuffer<MarketEvent> eb; eb.Init(512);
   MarketEvent e; e.Reset();
   sw.Start();
   for(int i = 0; i < InpIterations; i++) { e.id = i; eb.Push(e); }
   GBE_PrintBench("RingBuffer<MarketEvent>.Push", InpIterations, sw.ElapsedUs());

   // 3) RingBuffer.GetLatest
   MarketEvent out;
   sw.Start();
   for(int i = 0; i < InpIterations; i++) { eb.GetLatest(i & 255, out); sink += (double)out.id; }
   GBE_PrintBench("RingBuffer<MarketEvent>.GetLatest", InpIterations, sw.ElapsedUs());

   // بيانات عشوائية مشتركة بين Deque والمسح الساذج
   const int N = 200000;
   double highs[]; ArrayResize(highs, N);
   MathSrand(777);
   double x = 2000.0;
   for(int i = 0; i < N; i++) { x += (MathRand() % 2001 - 1000) / 100.0; highs[i] = x; }

   // 4) Monotonic Deque
   CMonotonicDeque dq; dq.Init(InpWindow, true);
   double dsum = 0.0, v;
   sw.Start();
   for(int i = 0; i < N; i++) { dq.Push(highs[i]); dq.Value(v); dsum += v; }
   GBE_PrintBench(StringFormat("MonotonicDeque.Push+Max (W=%d)", InpWindow), N, sw.ElapsedUs());

   // 5) Naive O(W)
   double nsum = 0.0;
   sw.Start();
   for(int i = 0; i < N; i++)
   {
      double m = highs[i];
      const int s = MathMax(0, i - InpWindow + 1);
      for(int j = s; j <= i; j++) if(highs[j] > m) m = highs[j];
      nsum += m;
   }
   GBE_PrintBench(StringFormat("Naive scan Max (W=%d)", InpWindow), N, sw.ElapsedUs());

   PrintFormat("Correctness (deque == naive): %s | sink=%.1f", (dsum == nsum) ? "OK" : "MISMATCH", sink);
}