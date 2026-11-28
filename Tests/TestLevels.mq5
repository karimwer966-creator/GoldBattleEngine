#property script_show_inputs
#property version "1.00"

#include "../Core/Types.mqh"
#include "../Core/Performance.mqh"
#include "../Core/DataManager.mqh"
#include "../DataStructures/EventStore.mqh"
#include "../Analysis/VolatilityAnalyzer.mqh"
#include "../Intelligence/LevelBook.mqh"
#include "../Intelligence/LevelSync.mqh"
#include "../Intelligence/BattleTracker.mqh"
#include "TestFramework.mqh"

input int InpTM5Bars  = 10000;   // عمق M5 (كما في الـ EA)
input int InpTHtfBars = 1000;    // عمق الأطر الأعلى (كما في الـ EA)
input int InpTStep    = 5;       // فحص كل N شمعة (آخر 50 شمعة تُفحص كلها)

CDataManager g_dm;

// ---------------- تحميل البيانات ----------------
bool LoadData()
{
   if(!g_dm.Init(_Symbol, InpTM5Bars, InpTHtfBars)) return false;
   for(int i = 0; i < 40; i++)
   {
      g_dm.Update();
      if(g_dm.AllReady()) return true;
      Sleep(250);
   }
   return false;
}

// ---------------- الحساب المباشر (brute force) ----------------
// peek=false: الشموع المُغلقة عند T أو قبله فقط.
// peek=true : يُدخل الشمعة الجارية (وهو الخطأ الذي نريد كشفه) لاختبار حساسية الفحص.
bool Brute(CMarketData *f, const ENUM_TIMEFRAMES tf, const int W, const datetime T,
           const bool peek, double &hi, double &lo)
{
   hi = 0.0; lo = 0.0;
   if(f == NULL || W <= 0) return false;
   const int n  = f.Count();
   const int ps = PeriodSeconds(tf);
   MqlRates r;
   int s0 = -1;
   for(int s = 0; s < n; s++)                    // 0 = الأحدث
   {
      if(!f.Bar(s, r)) return false;
      const datetime close_t = peek ? r.time : (datetime)(r.time + ps);
      if(close_t <= T) { s0 = s; break; }
   }
   if(s0 < 0 || s0 + W > n) return false;
   for(int j = s0; j < s0 + W; j++)
   {
      if(!f.Bar(j, r)) return false;
      if(j == s0) { hi = r.high; lo = r.low; }
      else { hi = MathMax(hi, r.high); lo = MathMin(lo, r.low); }
   }
   return true;
}

void SetLv(BattleLevel &l, const ENUM_TIMEFRAMES tf, const int kind, const double price)
{
   l.tf = tf; l.kind = kind; l.price = price;
}

// ---------------- LevelBook + GBE_SyncLevels مقابل الحساب المباشر ----------------
void TestLevelSync(const int &w[], const string name)
{
   PrintFormat("-- LevelSync vs brute force (%s)", name);
   CLevelBook book;
   CHECK(book.Init(w));
   CMarketData *m5 = g_dm.Frame(PERIOD_M5);
   CHECK(m5 != NULL);
   if(m5 == NULL) return;

   const int n = m5.Count();
   BattleLevel got[GBE_NTF * 2];
   BattleLevel ex[GBE_NTF * 2];
   long ready_cnt[GBE_NTF];
   ArrayInitialize(ready_cnt, 0);

   long checks = 0, peek_diff = 0;
   bool ok = true, inv = true;
   int  bad_prints = 0;
   MqlRates r;

   for(int s = n - 1; s >= 0; s--)
   {
      if(!m5.Bar(s, r)) { ok = false; break; }
      GBE_SyncLevels(book, g_dm, r.time);        // يُستدعى لكل شمعة كما في الـ EA

      const int idx = n - 1 - s;
      if((idx % InpTStep) != 0 && s >= 50) continue;
      checks++;

      const int nl = book.Collect(got);
      int ne = 0;
      bool peek_differs = false;
      for(int k = 0; k < GBE_NTF; k++)
      {
         if(!book.Enabled(k)) continue;
         const ENUM_TIMEFRAMES tf = book.Tf(k);
         CMarketData *f = g_dm.Frame(tf);
         double hi = 0.0, lo = 0.0, ph = 0.0, pl = 0.0;
         const bool rd = Brute(f, tf, w[k], r.time, false, hi, lo);
         const bool pr = Brute(f, tf, w[k], r.time, true,  ph, pl);
         if(pr != rd || (rd && (ph != hi || pl != lo))) peek_differs = true;
         if(rd)
         {
            SetLv(ex[ne], tf, GBE_LEVEL_RESISTANCE, hi); ne++;
            SetLv(ex[ne], tf, GBE_LEVEL_SUPPORT,    lo); ne++;
            ready_cnt[k]++;
         }
         // ثابت: آخر شمعة مدخلة أُغلقت عند T أو قبله
         if(book.LastTime(k) > 0 && book.LastTime(k) + PeriodSeconds(tf) > r.time) inv = false;
      }
      if(peek_differs) peek_diff++;

      bool same = (nl == ne);
      for(int i = 0; same && i < ne; i++)
         if(got[i].tf != ex[i].tf || got[i].kind != ex[i].kind || got[i].price != ex[i].price) same = false;
      if(!same)
      {
         ok = false;
         if(bad_prints < 3)
         {
            bad_prints++;
            PrintFormat("  MISMATCH at M5 %s | book levels=%d | brute levels=%d",
                        TimeToString(r.time, TIME_DATE | TIME_MINUTES), nl, ne);
         }
      }
   }

   CHECK(ok);                       // نفس المستويات تماماً عند كل نقطة مفحوصة
   CHECK(inv);                      // لا شمعة مدخلة قبل إغلاقها عند T
   CHECK(checks > 100);
   CHECK(peek_diff > 0);            // فحص الحساسية: النسخة المتلصصة تختلف فعلاً
   for(int k = 0; k < GBE_NTF; k++)
      if(book.Enabled(k)) CHECK(ready_cnt[k] > 0);   // كل إطار مفعّل صار جاهزاً مرة على الأقل

   PrintFormat("   checks=%I64d | peek differs in %I64d | ready checks: D1=%I64d H4=%I64d H1=%I64d M15=%I64d M5=%I64d",
               checks, peek_diff, ready_cnt[0], ready_cnt[1], ready_cnt[2], ready_cnt[3], ready_cnt[4]);
}

// ---------------- خط المعالجة (كما في الـ EA) لإنتاج أحداث حقيقية ----------------
void AddEv(MarketEvent &log[], int &cnt, MarketEvent &e)
{
   if(cnt >= ArraySize(log)) ArrayResize(log, cnt * 2 + 1024);
   log[cnt] = e;
   cnt++;
}

// أرقام تقنية للتحقق من المنطق فقط، وليست معايرة.
int RunPipeline(const int &w[], MarketEvent &log[])
{
   CLevelBook book; CBattleTracker bt; CIncrementalATR atr; CEventIdGenerator ids;
   BattleParams p;
   p.attack_k = 0.5; p.tail_ratio = 0.5; p.break_closes = 2; p.expire_bars = 24;
   if(!book.Init(w) || !atr.Init(14) || !bt.Init(p, 64)) return -1;
   CMarketData *m5 = g_dm.Frame(PERIOD_M5);
   if(m5 == NULL) return -1;

   BattleLevel lv[GBE_NTF * 2];
   MarketEvent out[32];
   int cnt = 0;
   ArrayResize(log, 4096);
   MqlRates r;
   for(int s = m5.Count() - 1; s >= 0; s--)
   {
      if(!m5.Bar(s, r)) continue;
      MarketEvent e;
      e.Reset();
      e.id = ids.Next(); e.time = r.time; e.tf = PERIOD_M5;
      e.price = r.close; e.type = GBE_EVT_NEW_BAR; e.source = GBE_SRC_MARKET_DATA;
      AddEv(log, cnt, e);
      if(atr.IsReady())
      {
         GBE_SyncLevels(book, g_dm, r.time);
         const int nl = book.Collect(lv);
         const int ne = bt.OnBar(r, atr.Value(), lv, nl, ids, out);
         for(int j = 0; j < ne; j++) AddEv(log, cnt, out[j]);
      }
      atr.Update(r.high, r.low, r.close);
   }
   return cnt;
}

bool EvEq(const MarketEvent &a, const MarketEvent &b)
{
   return a.id == b.id && a.time == b.time && a.tf == b.tf && a.price == b.price
       && a.strength == b.strength && a.type == b.type && a.side == b.side && a.source == b.source;
}

void TestPipelineAndStore(const int &w[])
{
   Print("-- Pipeline determinism + EventStore round trip (real data)");
   MarketEvent log1[], log2[];
   const int c1 = RunPipeline(w, log1);
   const int c2 = RunPipeline(w, log2);
   CHECK(c1 > 0);
   CHECK(c1 == c2);

   bool det = (c1 == c2);
   for(int i = 0; det && i < c1; i++) if(!EvEq(log1[i], log2[i])) det = false;
   CHECK(det);                                   // نفس المدخلات = نفس الأحداث

   long na = 0, nd = 0, nb = 0, nn = 0;
   bool order = true;
   for(int i = 0; i < c1; i++)
   {
      if(log1[i].type == GBE_EVT_ATTACK)  na++;
      if(log1[i].type == GBE_EVT_DEFENSE) nd++;
      if(log1[i].type == GBE_EVT_BREAK)   nb++;
      if(log1[i].type == GBE_EVT_NEW_BAR) nn++;
      if(i > 0 && (log1[i].id <= log1[i - 1].id || log1[i].time < log1[i - 1].time)) order = false;
   }
   CHECK(order);                                 // المعرّفات تزداد والزمن لا يتراجع
   CHECK((na + nd + nb) > 0);
   PrintFormat("   events=%d | new_bar=%I64d attack=%I64d defense=%I64d break=%I64d", c1, nn, na, nd, nb);

   // كتابة ثم إغلاق ثم إعادة فتح ثم قراءة كل سجل
   const string F = "GBE_test_levels.bin";
   FileDelete(F);
   CEventStore st;
   CHECK(st.Open(F));
   bool wok = true;
   for(int i = 0; i < c1; i++) if(!st.Append(log1[i])) { wok = false; break; }
   CHECK(wok);
   CHECK((int)st.Count() == c1);
   st.Flush();
   st.Close();

   CHECK(st.Open(F));
   CHECK((int)st.Count() == c1);
   MarketEvent rd;
   bool rok = true;
   for(int i = 0; i < c1; i++) if(!st.Read(i, rd) || !EvEq(rd, log1[i])) { rok = false; break; }
   CHECK(rok);                                   // كل حقل في كل سجل = ما أُرسل

   // LowerBound: أول فهرس زمنه >= t
   bool lok = true;
   for(int q = 0; q < 200 && c1 > 1; q++)
   {
      const int i = (int)((long)q * (c1 - 1) / 199);
      int j = i;
      while(j > 0 && log1[j - 1].time == log1[i].time) j--;
      if((int)st.LowerBound(log1[i].time) != j) { lok = false; break; }
   }
   CHECK(lok);
   CHECK((int)st.LowerBound(log1[c1 - 1].time + 1) == c1);
   st.Close();
   FileDelete(F);
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   if(!LoadData())
   {
      Print("TestLevels: تعذّر تحميل البيانات. شغّل السكربت على رسم XAUUSD وانتظر اكتمال التاريخ.");
      return;
   }
   PrintFormat("   data: M5=%d | M15=%d | H1=%d | H4=%d | D1=%d",
               g_dm.Frame(PERIOD_M5).Count(),  g_dm.Frame(PERIOD_M15).Count(),
               g_dm.Frame(PERIOD_H1).Count(),  g_dm.Frame(PERIOD_H4).Count(),
               g_dm.Frame(PERIOD_D1).Count());

   int w1[GBE_NTF] = {5, 10, 24, 48, 0};     // نفس إعداد الـ EA الافتراضي
   int w2[GBE_NTF] = {3, 7, 13, 31, 20};     // يفعّل M5 أيضاً: الشمعة لا تدخل نافذة مستوياتها
   TestLevelSync(w1, "EA defaults");
   TestLevelSync(w2, "all frames incl. M5");
   TestPipelineAndStore(w1);
   GBE_Summary();
}