#property script_show_inputs
#include "../Core/Types.mqh"
#include "../DataStructures/RingBuffer.mqh"
#include "../DataStructures/PriceDeque.mqh"
#include "TestFramework.mqh"

void TestRingBuffer()
{
   Print("-- RingBuffer");
   CRingBuffer<double> rb;
   double v = 0.0, ev = 0.0;
   CHECK(!rb.Push(v));                 // غير مهيأ
   CHECK(!rb.Init(0));
   CHECK(rb.Init(4));
   CHECK(rb.IsEmpty());

   for(int i = 1; i <= 3; i++) { v = i; rb.Push(v); }
   CHECK(rb.Count() == 3);
   CHECK(rb.Get(0, v) && v == 1.0);
   CHECK(rb.GetLatest(0, v) && v == 3.0);
   CHECK(!rb.Get(3, v));
   CHECK(!rb.Get(-1, v));

   v = 4; CHECK(!rb.PushEvict(v, ev)); CHECK(rb.IsFull());
   v = 5; CHECK(rb.PushEvict(v, ev) && ev == 1.0);      // طُرد الأقدم
   v = 6; CHECK(rb.PushEvict(v, ev) && ev == 2.0);
   CHECK(rb.Count() == 4);
   CHECK(rb.Get(0, v) && v == 3.0);                      // الأقدم الآن 3
   CHECK(rb.GetLatest(0, v) && v == 6.0);
   CHECK(rb.GetLatest(3, v) && v == 3.0);

   // التفاف متكرر عدة دورات: الترتيب يبقى صحيحاً
   for(int i = 7; i <= 1000; i++) { v = i; rb.Push(v); }
   for(int k = 0; k < 4; k++) { CHECK(rb.Get(k, v) && v == 997.0 + k); }

   rb.Clear();
   CHECK(rb.Count() == 0 && !rb.GetLatest(0, v));
}

void TestRingBufferEvents()
{
   Print("-- RingBuffer<MarketEvent>");
   CRingBuffer<MarketEvent> rb;
   CEventIdGenerator ids;
   CHECK(rb.Init(8));
   MarketEvent e, old, out;
   int evicted = 0;
   for(int i = 0; i < 20; i++)
   {
      e.Reset(); e.id = ids.Next(); e.price = 2000.0 + i; e.source = GBE_SRC_TEST;
      if(rb.PushEvict(e, old)) { evicted++; CHECK(old.id == (ulong)evicted); }  // FIFO
   }
   CHECK(evicted == 12);
   CHECK(rb.Get(0, out) && out.id == 13);
   CHECK(rb.GetLatest(0, out) && out.id == 20);
}

void TestDequeAgainstBruteForce(const int window, const bool ties)
{
   const int N = 3000;
   double vals[]; ArrayResize(vals, N);
   CMonotonicDeque dmax, dmin;
   CHECK(dmax.Init(window, true));
   CHECK(dmin.Init(window, false));

   double x = 2000.0;
   bool ok = true;
   for(int i = 0; i < N; i++)
   {
      x += (MathRand() % 2001 - 1000) / 100.0;
      vals[i] = ties ? (double)(MathRand() % 10) : x;   // ties: قيم مكررة كثيرة
      dmax.Push(vals[i]); dmin.Push(vals[i]);

      double bmax = vals[i], bmin = vals[i];
      const int start = MathMax(0, i - window + 1);
      for(int j = start; j <= i; j++) { bmax = MathMax(bmax, vals[j]); bmin = MathMin(bmin, vals[j]); }

      double gmax, gmin;
      if(!dmax.Value(gmax) || !dmin.Value(gmin) || gmax != bmax || gmin != bmin) { ok = false; break; }
      if(dmax.Size() > window || dmin.Size() > window) { ok = false; break; }
   }
   CHECK(ok);
   CHECK(dmax.IsReady());
}

void TestDeque()
{
   Print("-- MonotonicDeque");
   MathSrand(12345);
   const int windows[] = {1, 2, 5, 50, 200};
   for(int w = 0; w < ArraySize(windows); w++)
   {
      TestDequeAgainstBruteForce(windows[w], false);
      TestDequeAgainstBruteForce(windows[w], true);
   }
   CMonotonicDeque d; double v;
   CHECK(!d.Init(0, true));
   CHECK(d.Init(3, true));
   CHECK(!d.Value(v));
}

void TestPriceWindow()
{
   Print("-- PriceWindow");
   CPriceWindow pw; double h, l, r;
   CHECK(pw.Init(3));
   pw.Push(10, 5);   CHECK(!pw.IsReady());
   pw.Push(12, 6);
   pw.Push(11, 4);   CHECK(pw.IsReady());
   CHECK(pw.Highest(h) && h == 12 && pw.Lowest(l) && l == 4 && pw.Range(r) && r == 8);
   pw.Push(9, 7);    // خرجت (10,5)
   CHECK(pw.Highest(h) && h == 12 && pw.Lowest(l) && l == 4);
   pw.Push(8, 7);    // خرجت (12,6)
   CHECK(pw.Highest(h) && h == 11 && pw.Lowest(l) && l == 4);
   pw.Push(8, 7);    // خرجت (11,4)
   CHECK(pw.Highest(h) && h == 9 && pw.Lowest(l) && l == 7);
}

void TestIds()
{
   Print("-- EventIdGenerator");
   CEventIdGenerator g;
   CHECK(g.Next() == 1); CHECK(g.Next() == 2);
   g.Reset(100); CHECK(g.Next() == 100);
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   TestRingBuffer();
   TestRingBufferEvents();
   TestDeque();
   TestPriceWindow();
   TestIds();
   GBE_Summary();
}