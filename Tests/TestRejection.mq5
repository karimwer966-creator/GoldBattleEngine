#property copyright "GoldBattleEngine"
#property version   "1.00"

#include "TestFramework.mqh"
#include "../Core/Types.mqh"
#include "../Intelligence/BattleTracker.mqh"

const datetime T0 = D'2026.01.01 00:00';

MqlRates Mk(const datetime t, const double o, const double h, const double l, const double c)
{
   MqlRates r;
   ZeroMemory(r);
   r.time = t; r.open = o; r.high = h; r.low = l; r.close = c;
   return r;
}

bool MakeTracker(CBattleTracker &tr, const int cap, const int expire)
{
   BattleParams p;
   p.Reset();
   p.attack_k = 0.5; p.tail_ratio = 0.5; p.break_closes = 2; p.expire_bars = expire;
   return tr.Init(p, cap);
}

bool BattleAt(CBattleTracker &tr, const double price, Battle &b)
{
   for(int i = 0; i < tr.Capacity(); i++)
      if(tr.At(i, b) && MathAbs(b.price - price) < 1e-9) return true;
   return false;
}

bool Near(const double a, const double b) { return MathAbs(a - b) < 1e-9; }

// ---------------------------------------------------------------
void TestResistanceCycle()
{
   Print("-- Rejection: resistance break then failed break, twice");
   CBattleTracker tr;
   CEventIdGenerator ids;
   MarketEvent out[32];
   CHECK(MakeTracker(tr, 8, 24));

   BattleLevel lv[1];
   lv[0].tf = PERIOD_H1; lv[0].kind = GBE_LEVEL_RESISTANCE; lv[0].price = 100.0;

   datetime t = T0;
   int n;
   int rejections = 0;

   // 1: Attack (إغلاق 0.8 خلف المستوى)
   n = tr.OnBar(Mk(t, 99.0, 100.9, 98.9, 100.8), 1.0, lv, 1, ids, out);
   CHECK(n == 1);
   CHECK(out[0].type == GBE_EVT_ATTACK);
   t += 300;

   // 2: Attack + Break
   n = tr.OnBar(Mk(t, 100.8, 101.2, 100.6, 101.0), 1.0, lv, 1, ids, out);
   CHECK(n == 2);
   CHECK(out[0].type == GBE_EVT_ATTACK);
   CHECK(out[1].type == GBE_EVT_BREAK);
   CHECK(out[1].side == GBE_SIDE_BUY);
   t += 300;

   // 3: استمرار بعد الكسر: لا أحداث
   n = tr.OnBar(Mk(t, 101.0, 101.5, 100.9, 101.3), 1.0, lv, 1, ids, out);
   CHECK(n == 0);
   t += 300;

   // 4: أول إغلاق داخلي: Rejection (بلا Defense: الذيل قصير)
   n = tr.OnBar(Mk(t, 101.0, 101.1, 99.2, 99.5), 1.0, lv, 1, ids, out);
   CHECK(n == 1);
   CHECK(out[0].type == GBE_EVT_REJECTION);
   CHECK(out[0].side == GBE_SIDE_SELL);
   CHECK(Near(out[0].strength, 0.5));
   CHECK(out[0].time == t);
   CHECK(out[0].tf == PERIOD_H1);
   CHECK(Near(out[0].price, 100.0));
   CHECK(out[0].source == GBE_SRC_BATTLE);
   CHECK(out[0].id > 0);
   if(n == 1 && out[0].type == GBE_EVT_REJECTION) rejections++;

   Battle b;
   CHECK(BattleAt(tr, 100.0, b));
   CHECK(!b.broken);
   CHECK(b.failed_breaks == 1);
   CHECK(b.closes_beyond == 0);
   t += 300;

   // 5: بقاء السعر داخلًا: لا Rejection مكرر
   n = tr.OnBar(Mk(t, 99.5, 99.8, 99.0, 99.4), 1.0, lv, 1, ids, out);
   CHECK(n == 0);
   t += 300;

   // 6-7: دورة كسر ثانية
   n = tr.OnBar(Mk(t, 99.4, 100.9, 99.3, 100.8), 1.0, lv, 1, ids, out);
   CHECK(n == 1);
   CHECK(out[0].type == GBE_EVT_ATTACK);
   t += 300;
   n = tr.OnBar(Mk(t, 100.8, 101.0, 100.7, 100.9), 1.0, lv, 1, ids, out);
   CHECK(n == 2);
   CHECK(out[1].type == GBE_EVT_BREAK);
   t += 300;

   // 8: Rejection ثانٍ
   n = tr.OnBar(Mk(t, 100.9, 101.0, 99.4, 99.7), 1.0, lv, 1, ids, out);
   CHECK(n == 1);
   CHECK(out[0].type == GBE_EVT_REJECTION);
   CHECK(Near(out[0].strength, 0.3));
   if(n == 1 && out[0].type == GBE_EVT_REJECTION) rejections++;

   CHECK(BattleAt(tr, 100.0, b));
   CHECK(b.failed_breaks == 2);
   CHECK(rejections == b.failed_breaks);          // عدد الأحداث = failed_breaks
   CHECK(tr.Evicted() == 0);
   CHECK(tr.Overflow() == 0);
}

void TestSupportCycle()
{
   Print("-- Rejection: support break then failed break");
   CBattleTracker tr;
   CEventIdGenerator ids;
   MarketEvent out[32];
   CHECK(MakeTracker(tr, 8, 24));

   BattleLevel lv[1];
   lv[0].tf = PERIOD_H4; lv[0].kind = GBE_LEVEL_SUPPORT; lv[0].price = 100.0;

   datetime t = T0;
   int n;

   n = tr.OnBar(Mk(t, 101.0, 101.1, 99.1, 99.2), 1.0, lv, 1, ids, out);
   CHECK(n == 1);
   CHECK(out[0].type == GBE_EVT_ATTACK);
   CHECK(out[0].side == GBE_SIDE_SELL);
   t += 300;

   n = tr.OnBar(Mk(t, 99.2, 99.4, 98.8, 99.0), 1.0, lv, 1, ids, out);
   CHECK(n == 2);
   CHECK(out[1].type == GBE_EVT_BREAK);
   CHECK(out[1].side == GBE_SIDE_SELL);
   t += 300;

   n = tr.OnBar(Mk(t, 99.0, 100.8, 98.9, 100.5), 1.0, lv, 1, ids, out);
   CHECK(n == 1);
   CHECK(out[0].type == GBE_EVT_REJECTION);
   CHECK(out[0].side == GBE_SIDE_BUY);            // المشترون يدافعون عن الدعم
   CHECK(Near(out[0].strength, 0.5));
   CHECK(out[0].tf == PERIOD_H4);

   Battle b;
   CHECK(BattleAt(tr, 100.0, b));
   CHECK(!b.broken);
   CHECK(b.failed_breaks == 1);
}

void TestNoBreakNoRejection()
{
   Print("-- Rejection: not emitted without a break");
   CBattleTracker tr;
   CEventIdGenerator ids;
   MarketEvent out[32];
   CHECK(MakeTracker(tr, 8, 24));

   BattleLevel lv[1];
   lv[0].tf = PERIOD_H1; lv[0].kind = GBE_LEVEL_RESISTANCE; lv[0].price = 100.0;

   datetime t = T0;
   int n;

   n = tr.OnBar(Mk(t, 99.0, 100.9, 98.9, 100.8), 1.0, lv, 1, ids, out);   // Attack: إغلاق واحد فقط
   CHECK(n == 1);
   CHECK(out[0].type == GBE_EVT_ATTACK);
   t += 300;

   n = tr.OnBar(Mk(t, 100.5, 100.6, 99.0, 99.5), 1.0, lv, 1, ids, out);   // عودة قبل الكسر
   CHECK(n == 0);

   Battle b;
   CHECK(BattleAt(tr, 100.0, b));
   CHECK(b.failed_breaks == 0);
   CHECK(b.closes_beyond == 0);
   CHECK(!b.broken);
}

void TestDefenseAndRejectionSameBar()
{
   Print("-- Rejection: Defense + Rejection on the same bar");
   CBattleTracker tr;
   CEventIdGenerator ids;
   MarketEvent out[32];
   CHECK(MakeTracker(tr, 8, 24));

   BattleLevel lv[1];
   lv[0].tf = PERIOD_H1; lv[0].kind = GBE_LEVEL_RESISTANCE; lv[0].price = 100.0;

   datetime t = T0;
   int n;
   n = tr.OnBar(Mk(t, 99.0, 100.9, 98.9, 100.8), 1.0, lv, 1, ids, out);
   t += 300;
   n = tr.OnBar(Mk(t, 100.8, 101.2, 100.6, 101.0), 1.0, lv, 1, ids, out);
   CHECK(n == 2);
   t += 300;

   // ذيل علوي طويل يخترق ثم إغلاق داخلي
   n = tr.OnBar(Mk(t, 99.8, 102.0, 99.4, 99.6), 1.0, lv, 1, ids, out);
   CHECK(n == 2);
   CHECK(out[0].type == GBE_EVT_DEFENSE);
   CHECK(out[0].side == GBE_SIDE_SELL);
   CHECK(Near(out[0].strength, 2.2));
   CHECK(out[1].type == GBE_EVT_REJECTION);
   CHECK(out[1].side == GBE_SIDE_SELL);
   CHECK(Near(out[1].strength, 0.4));
   CHECK(out[1].id > out[0].id);

   Battle b;
   CHECK(BattleAt(tr, 100.0, b));
   CHECK(b.attacks == 2);
   CHECK(b.defenses == 1);
   CHECK(b.failed_breaks == 1);
}

// ---------------------------------------------------------------
// عشوائي حتمي (LCG). مستويان مقاومة ومستويان دعم، ATR ثابت = 1.
ulong g_seed = 1;

double Rnd01()
{
   g_seed = (g_seed * 1103515245 + 12345) & 0x7FFFFFFF;
   return (double)g_seed / 2147483648.0;
}

int LevelIndex(const double price, const double &prices[])
{
   for(int i = 0; i < ArraySize(prices); i++)
      if(MathAbs(prices[i] - price) < 1e-9) return i;
   return -1;
}

// يعيد ok=false عند أي انتهاك للثوابت. chk = بصمة تسلسل الأحداث للمقارنة بين تشغيلين.
void Simulate(const int bars, int &na, int &nd, int &nb, int &nr, bool &ok, ulong &chk)
{
   g_seed = 12345;
   na = 0; nd = 0; nb = 0; nr = 0; ok = true; chk = 0;

   CBattleTracker tr;
   CEventIdGenerator ids;
   MarketEvent out[32];
   if(!MakeTracker(tr, 8, 100000)) { ok = false; return; }   // لا انتهاء ولا إخلاء

   BattleLevel lv[4];
   lv[0].tf = PERIOD_H4; lv[0].kind = GBE_LEVEL_RESISTANCE; lv[0].price = 103.0;
   lv[1].tf = PERIOD_H4; lv[1].kind = GBE_LEVEL_SUPPORT;    lv[1].price = 97.0;
   lv[2].tf = PERIOD_H1; lv[2].kind = GBE_LEVEL_RESISTANCE; lv[2].price = 101.0;
   lv[3].tf = PERIOD_H1; lv[3].kind = GBE_LEVEL_SUPPORT;    lv[3].price = 99.0;
   double prices[4] = {103.0, 97.0, 101.0, 99.0};
   bool   broken_ref[4] = {false, false, false, false};

   ulong last_id = 0;
   double p = 100.0;
   datetime t = T0;

   for(int i = 0; i < bars; i++)
   {
      const double o = p;
      p = p + (100.0 - p) * 0.05 + (Rnd01() - 0.5) * 2.4;
      const double c = p;
      const double h = MathMax(o, c) + Rnd01() * 0.6;
      const double l = MathMin(o, c) - Rnd01() * 0.6;

      const int n = tr.OnBar(Mk(t, o, h, l, c), 1.0, lv, 4, ids, out);
      for(int j = 0; j < n; j++)
      {
         if(out[j].id <= last_id) ok = false;
         last_id = out[j].id;
         if(out[j].time != t) ok = false;

         const int k = LevelIndex(out[j].price, prices);
         if(k < 0) { ok = false; continue; }

         switch(out[j].type)
         {
            case GBE_EVT_ATTACK:    na++; break;
            case GBE_EVT_DEFENSE:   nd++; break;
            case GBE_EVT_BREAK:
               nb++;
               if(broken_ref[k]) ok = false;      // Break مكرر بلا Rejection بينهما
               broken_ref[k] = true;
               break;
            case GBE_EVT_REJECTION:
               nr++;
               if(!broken_ref[k]) ok = false;     // Rejection بلا Break سابق
               broken_ref[k] = false;
               break;
            default: ok = false; break;
         }
         chk = (chk * 1099511628211) ^ (ulong)((int)out[j].type * 7 + (int)out[j].side + 3);
      }
      t += 300;
   }

   // مطابقة الحالة الداخلية للمرجع، وعدد Rejection = مجموع failed_breaks
   long sum_failed = 0;
   Battle b;
   for(int k = 0; k < 4; k++)
   {
      if(BattleAt(tr, prices[k], b))
      {
         sum_failed += b.failed_breaks;
         if(b.broken != broken_ref[k]) ok = false;
      }
      else if(broken_ref[k]) ok = false;
   }
   if(sum_failed != nr) ok = false;
   if(tr.Evicted() != 0 || tr.Overflow() != 0) ok = false;
}

void TestRandomWalk()
{
   Print("-- Rejection: invariants on a deterministic random walk");
   int na1, nd1, nb1, nr1, na2, nd2, nb2, nr2;
   bool ok1, ok2;
   ulong c1, c2;

   Simulate(6000, na1, nd1, nb1, nr1, ok1, c1);
   Simulate(6000, na2, nd2, nb2, nr2, ok2, c2);

   PrintFormat("   bars=6000 | attacks=%d defenses=%d breaks=%d rejections=%d", na1, nd1, nb1, nr1);

   CHECK(ok1);                       // alternation + ids + time + مطابقة الحالة
   CHECK(ok2);
   CHECK(nb1 > 0);                   // السيناريو مارس الكسر فعلًا
   CHECK(nr1 > 0);                   // وممارسة الكسر الفاشل
   CHECK(nr1 <= nb1);                // كل Rejection مسبوق بـ Break
   CHECK(nb1 - nr1 <= 4);            // الفرق = المستويات المكسورة حاليًا فقط (4 مستويات)
   CHECK(na1 == na2 && nd1 == nd2 && nb1 == nb2 && nr1 == nr2);   // حتمية
   CHECK(c1 == c2);
}

void OnStart()
{
   Print("==== TestRejection ====");
   TestResistanceCycle();
   TestSupportCycle();
   TestNoBreakNoRejection();
   TestDefenseAndRejectionSameBar();
   TestRandomWalk();
   GBE_Summary();
}