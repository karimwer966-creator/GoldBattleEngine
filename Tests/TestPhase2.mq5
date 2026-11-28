#property script_show_inputs
#include "../Core/Types.mqh"
#include "../DataStructures/RingBuffer.mqh"
#include "../DataStructures/EventStore.mqh"
#include "../DataStructures/ZoneIndex.mqh"
#include "../DataStructures/SlidingWindow.mqh"
#include "../Analysis/VolatilityAnalyzer.mqh"
#include "../Intelligence/MarketStateMachine.mqh"
#include "TestFramework.mqh"

// ---------------- EventStore ----------------
void TestEventStore()
{
   Print("-- EventStore");
   const string F  = "GBE_test_store.bin";
   const string F2 = "GBE_test_bad.bin";
   FileDelete(F); FileDelete(F2);

   const datetime t0 = D'2025.01.06 00:00';
   CEventStore s;
   CHECK(!s.IsOpen());
   MarketEvent e, r;
   e.Reset();
   CHECK(!s.Append(e));                         // غير مفتوح

   CHECK(s.Open(F));
   CHECK(s.Count() == 0);

   for(int i = 0; i < 100; i++)                 // 3 أحداث لكل timestamp
   {
      e.Reset();
      e.id = (ulong)(i + 1);
      e.time = t0 + (i / 3) * 300;
      e.price = 2000.0 + i;
      e.type = GBE_EVT_NEW_BAR;
      e.source = GBE_SRC_TEST;
      CHECK(s.Append(e));
   }
   CHECK(s.Count() == 100);

   e.Reset(); e.time = t0 - 1;                  // زمن متراجع مرفوض
   CHECK(!s.Append(e));
   CHECK(s.Count() == 100);

   s.Flush();
   CHECK(s.Read(0, r)  && r.id == 1   && r.price == 2000.0);
   CHECK(s.Read(99, r) && r.id == 100 && r.price == 2099.0);
   CHECK(!s.Read(100, r));
   CHECK(!s.Read(-1, r));

   CHECK(s.LowerBound(t0 - 1)           == 0);
   CHECK(s.LowerBound(t0)               == 0);
   CHECK(s.LowerBound(t0 + 300)         == 3);
   CHECK(s.LowerBound(t0 + 301)         == 6);
   CHECK(s.LowerBound(t0 + 33 * 300)    == 99);
   CHECK(s.LowerBound(t0 + 100000)      == 100);

   s.Close();
   CHECK(!s.IsOpen());

   // إعادة الفتح: العدد والزمن الأخير يُستعادان
   CHECK(s.Open(F));
   CHECK(s.Count() == 100);
   CHECK(s.Read(50, r) && r.id == 51);
   e.Reset(); e.id = 101; e.time = t0 + 33 * 300 - 1;
   CHECK(!s.Append(e));                         // أقدم من آخر حدث مخزّن
   e.time = t0 + 34 * 300;
   CHECK(s.Append(e));
   CHECK(s.Count() == 101);
   s.Close();

   // ملف تالف/مقطوع يُرفض
   int h = FileOpen(F2, FILE_WRITE | FILE_BIN);
   CHECK(h != INVALID_HANDLE);
   if(h != INVALID_HANDLE) { FileWriteInteger(h, 12345, INT_VALUE); FileClose(h); }
   CHECK(!s.Open(F2));
   CHECK(!s.IsOpen());

   FileDelete(F); FileDelete(F2);
}

// ---------------- ZoneIndex ----------------
int BruteCount(PriceZone &zs[], const int n, const double p, ulong &idsum)
{
   int c = 0; idsum = 0;
   for(int i = 0; i < n; i++)
      if(zs[i].low <= p && p <= zs[i].high) { c++; idsum += zs[i].id; }
   return c;
}

void TestZoneIndex()
{
   Print("-- ZoneIndex");
   MathSrand(4242);
   CZoneIndex zi;
   CHECK(!zi.Init(0));
   CHECK(zi.Init(256));

   PriceZone z, mirror[];
   ArrayResize(mirror, 256);
   int n = 0;
   for(int i = 0; i < 200; i++)
   {
      z.id = (ulong)(i + 1);
      z.low = 1900.0 + (MathRand() % 20000) / 100.0;
      z.high = z.low + (MathRand() % 3000) / 100.0;     // عرض 0..30 (تداخل كثير)
      z.strength = 1.0; z.side = GBE_SIDE_BUY; z.created = 0;
      CHECK(zi.Add(z));
      mirror[n++] = z;
   }
   CHECK(zi.Count() == 200);

   PriceZone bad; bad.id = 999; bad.low = 10.0; bad.high = 5.0; bad.strength = 0; bad.side = GBE_SIDE_NONE; bad.created = 0;
   CHECK(!zi.Add(bad));

   // الترتيب حسب low
   bool sorted = true; PriceZone a, b;
   for(int i = 1; i < zi.Count(); i++) { zi.At(i - 1, a); zi.At(i, b); if(a.low > b.low) sorted = false; }
   CHECK(sorted);

   PriceZone out[]; ArrayResize(out, 256);
   bool ok = true;
   for(int q = 0; q < 2000 && ok; q++)
   {
      const double p = 1890.0 + (MathRand() % 22000) / 100.0;
      ulong bsum, gsum = 0;
      const int bc = BruteCount(mirror, n, p, bsum);
      const int gc = zi.Query(p, out);
      for(int k = 0; k < gc; k++) gsum += out[k].id;
      if(bc != gc || bsum != gsum) ok = false;
   }
   CHECK(ok);

   // حذف نصف المناطق ثم إعادة التحقق
   for(int id = 1; id <= 200; id += 2) CHECK(zi.RemoveById((ulong)id));
   CHECK(!zi.RemoveById(1));
   CHECK(zi.Count() == 100);
   int m = 0;
   for(int i = 0; i < n; i++) if((mirror[i].id % 2) == 0) mirror[m++] = mirror[i];
   ok = true;
   for(int q = 0; q < 2000 && ok; q++)
   {
      const double p = 1890.0 + (MathRand() % 22000) / 100.0;
      ulong bsum, gsum = 0;
      const int bc = BruteCount(mirror, m, p, bsum);
      const int gc = zi.Query(p, out);
      for(int k = 0; k < gc; k++) gsum += out[k].id;
      if(bc != gc || bsum != gsum) ok = false;
   }
   CHECK(ok);

   // السعة
   CZoneIndex small; small.Init(2);
   z.id = 1; z.low = 1; z.high = 2;
   CHECK(small.Add(z)); CHECK(small.Add(z)); CHECK(!small.Add(z));
}

// ---------------- SlidingWindow ----------------
void TestSlidingWindow()
{
   Print("-- SlidingWindow");
   MathSrand(99);
   const int windows[] = {1, 5, 7, 64};
   for(int w = 0; w < ArraySize(windows); w++)
   {
      const int W = windows[w];
      CSlidingWindow sw; CHECK(sw.Init(W));
      const int N = 5000;
      double vals[]; ArrayResize(vals, N);
      bool ok = true;
      for(int i = 0; i < N; i++)
      {
         vals[i] = 2000.0 + (MathRand() % 100000) / 100.0;
         sw.Push(vals[i]);
         double bs = 0.0;
         const int st = MathMax(0, i - W + 1);
         for(int j = st; j <= i; j++) bs += vals[j];
         const int cnt = i - st + 1;
         if(sw.Count() != cnt || MathAbs(sw.Sum() - bs) > 1e-6 || MathAbs(sw.Mean() - bs / cnt) > 1e-9)
         { ok = false; break; }
      }
      CHECK(ok);
      CHECK(sw.IsFull() == (W <= N));
   }

   // نسبة النجاح
   CSlidingWindow rate; rate.Init(4);
   rate.Push(1); rate.Push(0); rate.Push(1); rate.Push(1);
   CHECK_NEAR(rate.Mean(), 0.75, 1e-12);
   rate.Push(0);                                 // خرج أول 1
   CHECK_NEAR(rate.Mean(), 0.5, 1e-12);

   CSlidingWindow e; CHECK(!e.Init(0));
   CSlidingWindow empty; empty.Init(3);
   CHECK_NEAR(empty.Mean(), 0.0, 1e-12);
}

// ---------------- ATR ----------------
void TestATR()
{
   Print("-- IncrementalATR");
   CIncrementalATR atr;
   CHECK(!atr.Init(0));
   CHECK(atr.Init(2));
   atr.Update(10, 8, 9);   CHECK(!atr.IsReady());          // TR=2
   atr.Update(11, 9, 10);  CHECK(atr.IsReady());           // TR=2 -> ATR=2
   CHECK_NEAR(atr.Value(), 2.0, 1e-12);
   atr.Update(13, 10, 12);                                  // TR=3 -> (2*1+3)/2
   CHECK_NEAR(atr.Value(), 2.5, 1e-12);
   atr.Update(12, 11, 11.5);                                // prevClose=12: TR=max(1,0,1)=1
   CHECK_NEAR(atr.Value(), 1.75, 1e-12);

   // فجوة سعرية: TR يعتمد على الإغلاق السابق
   CIncrementalATR g; g.Init(1);
   g.Update(10, 9, 9.5);
   g.Update(20, 19, 19.5);                                  // TR = max(1, 10.5, 9.5) = 10.5
   CHECK_NEAR(g.Value(), 10.5, 1e-12);
}

// ---------------- StateMachine ----------------
bool Feed(CMarketStateMachine &sm, const ENUM_GBE_EVENT_TYPE t, const ENUM_GBE_SIDE s,
          const double str, const datetime tm)
{
   MarketEvent e; e.Reset();
   e.type = t; e.side = s; e.strength = str; e.time = tm;
   return sm.Process(e);
}

void TestStateMachine()
{
   Print("-- StateMachine");
   CMarketStateMachine sm;
   CHECK(!sm.Init(0, 5));
   CHECK(sm.Init(32, 3));
   CHECK(sm.LoadDefaultRules());
   CHECK(sm.State() == STATE_BALANCE);

   CHECK(!Feed(sm, GBE_EVT_ATTACK, GBE_SIDE_BUY, 0.2, 1));      // دون العتبة
   CHECK(sm.State() == STATE_BALANCE);
   CHECK(!Feed(sm, GBE_EVT_NEW_BAR, GBE_SIDE_NONE, 1.0, 2));    // لا قاعدة لهذا النوع
   CHECK(Feed(sm, GBE_EVT_ATTACK, GBE_SIDE_BUY, 0.5, 3));
   CHECK(sm.State() == STATE_TESTING && sm.Previous() == STATE_BALANCE && sm.Since() == 3);

   CHECK(Feed(sm, GBE_EVT_DEFENSE, GBE_SIDE_SELL, 0.5, 4));
   CHECK(sm.State() == STATE_REJECTION);
   CHECK(Feed(sm, GBE_EVT_ATTACK, GBE_SIDE_BUY, 0.5, 5));
   CHECK(sm.State() == STATE_TESTING);

   CHECK(Feed(sm, GBE_EVT_BREAK, GBE_SIDE_BUY, 0.6, 6));
   CHECK(sm.State() == STATE_BULLISH_IMBALANCE);

   CHECK(!Feed(sm, GBE_EVT_ATTACK, GBE_SIDE_BUY, 0.9, 7));      // تجديد، لا تغيير
   CHECK(sm.State() == STATE_BULLISH_IMBALANCE);
   CHECK(Feed(sm, GBE_EVT_ATTACK, GBE_SIDE_SELL, 0.4, 8));
   CHECK(sm.State() == STATE_RETRACEMENT);

   CHECK(Feed(sm, GBE_EVT_BREAK, GBE_SIDE_SELL, 0.7, 9));
   CHECK(sm.State() == STATE_BEARISH_IMBALANCE);
   CHECK(!Feed(sm, GBE_EVT_BREAK, GBE_SIDE_BUY, 0.2, 10));      // كسر ضعيف مرفوض
   CHECK(sm.State() == STATE_BEARISH_IMBALANCE);
   CHECK(Feed(sm, GBE_EVT_BREAK, GBE_SIDE_BUY, 0.5, 11));
   CHECK(sm.State() == STATE_BULLISH_IMBALANCE);

   // المهلة (3 شموع) والتجديد
   sm.Reset(); CHECK(sm.State() == STATE_BALANCE);
   CHECK(!sm.OnBarClose());                                     // BALANCE لا ينتهي
   CHECK(Feed(sm, GBE_EVT_ATTACK, GBE_SIDE_BUY, 0.5, 20));      // TESTING
   CHECK(!sm.OnBarClose()); CHECK(!sm.OnBarClose());
   CHECK(sm.DwellBars() == 2);
   CHECK(!Feed(sm, GBE_EVT_ATTACK, GBE_SIDE_BUY, 0.1, 21));     // تجديد: dwell=0
   CHECK(sm.DwellBars() == 0);
   CHECK(!sm.OnBarClose()); CHECK(!sm.OnBarClose());
   CHECK(sm.OnBarClose(30));                                    // الثالثة
   CHECK(sm.State() == STATE_BALANCE && sm.Previous() == STATE_TESTING);

   // السعة
   CMarketStateMachine tiny; tiny.Init(2, 5);
   CHECK(tiny.AddRule(STATE_BALANCE, GBE_EVT_ATTACK, GBE_SIDE_NONE, 0, STATE_TESTING));
   CHECK(tiny.AddRule(STATE_TESTING, GBE_EVT_BREAK,  GBE_SIDE_NONE, 0, STATE_BALANCE));
   CHECK(!tiny.AddRule(STATE_TESTING, GBE_EVT_BREAK, GBE_SIDE_NONE, 0, STATE_BALANCE));
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   TestEventStore();
   TestZoneIndex();
   TestSlidingWindow();
   TestATR();
   TestStateMachine();
   GBE_Summary();
}