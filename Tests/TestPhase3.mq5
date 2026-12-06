#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Intelligence/BattleDetectors.mqh"
#include "../Intelligence/LevelBook.mqh"
#include "../Intelligence/BattleTracker.mqh"
#include "TestFramework.mqh"

const datetime T0 = D'2025.01.06 00:00';

// أرقام الاختبار بيانات للتحقق من المنطق فقط، وليست توصية تداولية.

MqlRates MkBar(const datetime t, const double o, const double h, const double l, const double c)
{
   MqlRates r; ZeroMemory(r);
   r.time = t; r.open = o; r.high = h; r.low = l; r.close = c;
   return r;
}

BattleLevel MkLevel(const ENUM_TIMEFRAMES tf, const int kind, const double price)
{
   BattleLevel l; l.tf = tf; l.kind = kind; l.price = price;
   return l;
}

BattleParams MkParams()
{
   BattleParams p;
   p.attack_k = 0.5; p.tail_ratio = 0.5; p.break_closes = 2; p.expire_bars = 3;
   return p;
}

bool FindActive(CBattleTracker &t, Battle &b)
{
   for(int i = 0; i < t.Capacity(); i++) if(t.At(i, b)) return true;
   return false;
}

// ---------------- Params ----------------
void TestParams()
{
   Print("-- BattleParams");
   BattleParams p; p.Reset();
   CHECK(!p.Valid());
   p = MkParams();
   CHECK(p.Valid());
   p.tail_ratio = 1.5;  CHECK(!p.Valid());
   p = MkParams(); p.break_closes = 0; CHECK(!p.Valid());
   p = MkParams(); p.attack_k = -0.1;  CHECK(!p.Valid());
   CBattleTracker t; BattleParams z; z.Reset();
   CHECK(!t.Init(z, 8));
   p = MkParams();
   CHECK(!t.Init(p, 0));
   CHECK(t.Init(p, 8));
}

// ---------------- AttackDetector ----------------
void TestAttack()
{
   Print("-- AttackDetector");
   CAttackDetector d; double st = 0.0; ENUM_GBE_SIDE sd = GBE_SIDE_NONE;
   CHECK(!d.Init(-1.0));
   CHECK(d.Init(0.5));                                   // ATR=2: العتبة 1.0
   BattleLevel res = MkLevel(PERIOD_H1, GBE_LEVEL_RESISTANCE, 100.0);
   BattleLevel sup = MkLevel(PERIOD_H1, GBE_LEVEL_SUPPORT,    100.0);
   MqlRates c;
   c = MkBar(T0, 99.5, 101.25, 99.25, 101.0);
   CHECK(d.Detect(c, 2.0, res, st, sd));
   CHECK(sd == GBE_SIDE_BUY);
   CHECK_NEAR(st, 1.0, 1e-12);
   c = MkBar(T0, 99.5, 100.75, 99.25, 100.5);            // 0.5 < 1.0
   CHECK(!d.Detect(c, 2.0, res, st, sd));
   c = MkBar(T0, 99.5, 100.5, 99.25, 100.0);             // على المستوى تماماً
   CHECK(!d.Detect(c, 2.0, res, st, sd));
   c = MkBar(T0, 100.5, 100.75, 98.75, 99.0);            // دعم: 1.0 تحته
   CHECK(d.Detect(c, 2.0, sup, st, sd));
   CHECK(sd == GBE_SIDE_SELL);
   c = MkBar(T0, 100.5, 100.75, 98.75, 99.5);            // 0.5 فقط
   CHECK(!d.Detect(c, 2.0, sup, st, sd));
   c = MkBar(T0, 99.5, 101.25, 99.25, 101.0);
   CHECK(!d.Detect(c, 0.0, res, st, sd));                // ATR غير صالح
   c = MkBar(T0, 101.0, 101.0, 101.0, 101.0);            // مدى صفر
   CHECK(!d.Detect(c, 2.0, res, st, sd));
}

// ---------------- DefenseDetector ----------------
void TestDefense()
{
   Print("-- DefenseDetector");
   CDefenseDetector d; double st = 0.0; ENUM_GBE_SIDE sd = GBE_SIDE_NONE;
   CHECK(!d.Init(0.0));
   CHECK(!d.Init(1.5));
   CHECK(d.Init(0.5));
   BattleLevel res = MkLevel(PERIOD_H1, GBE_LEVEL_RESISTANCE, 100.0);
   BattleLevel sup = MkLevel(PERIOD_H1, GBE_LEVEL_SUPPORT,    100.0);
   MqlRates c;
   c = MkBar(T0, 99.0, 101.0, 98.5, 99.5);               // ذيل 1.5 من مدى 2.5
   CHECK(d.Detect(c, 2.0, res, st, sd));
   CHECK(sd == GBE_SIDE_SELL);
   CHECK_NEAR(st, 0.75, 1e-12);
   c = MkBar(T0, 99.5, 100.25, 98.0, 99.0);              // ذيل قصير (0.333)
   CHECK(!d.Detect(c, 2.0, res, st, sd));
   c = MkBar(T0, 99.0, 101.0, 98.5, 100.5);              // أُغلقت خلف المستوى
   CHECK(!d.Detect(c, 2.0, res, st, sd));
   c = MkBar(T0, 99.0, 100.0, 98.5, 99.5);               // لم يخترق (high == level)
   CHECK(!d.Detect(c, 2.0, res, st, sd));
   c = MkBar(T0, 101.0, 101.5, 99.0, 100.5);             // دعم: ذيل سفلي 1.5
   CHECK(d.Detect(c, 2.0, sup, st, sd));
   CHECK(sd == GBE_SIDE_BUY);
   CHECK_NEAR(st, 0.75, 1e-12);
   c = MkBar(T0, 101.0, 101.5, 99.0, 99.5);              // أُغلقت تحت الدعم
   CHECK(!d.Detect(c, 2.0, sup, st, sd));
}

// ---------------- LevelBook ----------------
void TestLevelBook()
{
   Print("-- LevelBook");
   CLevelBook lb; int w[GBE_NTF];
   for(int k = 0; k < GBE_NTF; k++) w[k] = 0;
   CHECK(!lb.Init(w));                                   // لا إطار مفعّل
   w[0] = -1;
   CHECK(!lb.Init(w));
   int bad[3]; bad[0] = 1; bad[1] = 1; bad[2] = 1;
   CHECK(!lb.Init(bad));
   w[0] = 0; w[2] = 2; w[4] = 3;
   CHECK(lb.Init(w));
   CHECK(lb.Enabled(2) && lb.Enabled(4) && !lb.Enabled(0));
   CHECK(lb.Tf(0) == PERIOD_D1 && lb.Tf(4) == PERIOD_M5);

   BattleLevel lv[10];
   CHECK(lb.Collect(lv) == 0);

   MqlRates b0 = MkBar(T0,        8, 10, 5, 9);
   MqlRates b1 = MkBar(T0 + 3600, 9, 12, 6, 10);
   MqlRates b2 = MkBar(T0 + 7200, 9,  9, 7, 8);

   CHECK(!lb.Push(2, b0, T0 + 3599));                    // لم تُغلق بعد
   CHECK(lb.LastTime(2) == 0);
   CHECK(lb.Push(2, b0, T0 + 3600));
   CHECK(lb.LastTime(2) == T0);
   CHECK(lb.Collect(lv) == 0);                           // 1 من 2: غير جاهزة
   CHECK(lb.Push(2, b1, T0 + 7200));
   int n = lb.Collect(lv);
   CHECK(n == 2);
   CHECK(lv[0].tf == PERIOD_H1 && lv[0].kind == GBE_LEVEL_RESISTANCE);
   CHECK_NEAR(lv[0].price, 12.0, 1e-12);
   CHECK(lv[1].kind == GBE_LEVEL_SUPPORT);
   CHECK_NEAR(lv[1].price, 5.0, 1e-12);

   CHECK(lb.Push(2, b2, T0 + 10800));
   n = lb.Collect(lv);
   CHECK(n == 2);
   CHECK_NEAR(lv[0].price, 12.0, 1e-12);
   CHECK_NEAR(lv[1].price, 6.0, 1e-12);                  // خرجت b0 (low=5)

   CHECK(lb.Push(2, b0, T0 + 10800));                    // قديمة: تُتجاهل
   n = lb.Collect(lv);
   CHECK_NEAR(lv[0].price, 12.0, 1e-12);
   CHECK_NEAR(lv[1].price, 6.0, 1e-12);

   // M5: الشمعة نفسها لا تدخل نافذة مستوياتها
   CHECK(!lb.Push(4, b0, T0));
   CHECK(lb.Push(4, b0, T0 + 300));
}

// ---------------- BattleTracker ----------------
void TestTrackerAttackBreak()
{
   Print("-- BattleTracker: attack / break / re-arm");
   CBattleTracker t; CEventIdGenerator ids; MarketEvent out[8]; BattleLevel lv[2];
   BattleParams p = MkParams();
   CHECK(t.Init(p, 8));
   lv[0] = MkLevel(PERIOD_H1, GBE_LEVEL_RESISTANCE, 100.0);
   MqlRates c; Battle b; int n;

   c = MkBar(T0 + 300, 99.5, 101.25, 99.25, 101.0);
   n = t.OnBar(c, 2.0, lv, 1, ids, out);
   CHECK(n == 1);
   CHECK(out[0].type == GBE_EVT_ATTACK && out[0].side == GBE_SIDE_BUY);
   CHECK(out[0].tf == PERIOD_H1 && out[0].source == GBE_SRC_BATTLE && out[0].id == 1);
   CHECK_NEAR(out[0].price, 100.0, 1e-12);
   CHECK_NEAR(out[0].strength, 1.0, 1e-12);
   CHECK(out[0].time == T0 + 300);
   CHECK(t.ActiveCount() == 1);

   c = MkBar(T0 + 600, 101.0, 101.75, 100.75, 101.5);    // Attack + إغلاق ثانٍ = Break
   n = t.OnBar(c, 2.0, lv, 1, ids, out);
   CHECK(n == 2);
   CHECK(out[0].type == GBE_EVT_ATTACK);
   CHECK(out[1].type == GBE_EVT_BREAK && out[1].side == GBE_SIDE_BUY);
   CHECK_NEAR(out[1].strength, 0.75, 1e-12);
   CHECK(out[1].id == 3);

   c = MkBar(T0 + 900, 101.5, 102.25, 101.25, 102.0);    // استمرار: لا أحداث
   n = t.OnBar(c, 2.0, lv, 1, ids, out);
   CHECK(n == 0);

   c = MkBar(T0 + 1200, 99.75, 100.0, 99.25, 99.5);      // عودة للداخل: كسر فاشل = Rejection
   n = t.OnBar(c, 2.0, lv, 1, ids, out);
   CHECK(n == 1);
   CHECK(out[0].type == GBE_EVT_REJECTION && out[0].side == GBE_SIDE_SELL);
   CHECK(out[0].tf == PERIOD_H1 && out[0].source == GBE_SRC_BATTLE && out[0].id == 4);
   CHECK_NEAR(out[0].price, 100.0, 1e-12);
   CHECK_NEAR(out[0].strength, 0.25, 1e-12);             // |99.5-100| / 2.0
   CHECK(out[0].time == T0 + 1200);
   CHECK(FindActive(t, b));
   CHECK(!b.broken && b.failed_breaks == 1 && b.closes_beyond == 0 && b.attacks == 2);

   c = MkBar(T0 + 1500, 99.75, 101.25, 99.5, 101.0);
   n = t.OnBar(c, 2.0, lv, 1, ids, out);
   CHECK(n == 1 && out[0].type == GBE_EVT_ATTACK);
   c = MkBar(T0 + 1800, 101.0, 101.75, 100.75, 101.5);
   n = t.OnBar(c, 2.0, lv, 1, ids, out);
   CHECK(n == 2 && out[1].type == GBE_EVT_BREAK);        // كسر ثانٍ بعد إعادة التسليح
}

void TestTrackerDefenseThenBreak()
{
   Print("-- BattleTracker: defense then break");
   CBattleTracker t; CEventIdGenerator ids; MarketEvent out[8]; BattleLevel lv[2];
   BattleParams p = MkParams();
   CHECK(t.Init(p, 8));
   lv[0] = MkLevel(PERIOD_H1, GBE_LEVEL_RESISTANCE, 100.0);
   MqlRates c; int n;

   c = MkBar(T0 + 300, 99.0, 101.0, 98.5, 99.5);
   n = t.OnBar(c, 2.0, lv, 1, ids, out);
   CHECK(n == 1 && out[0].type == GBE_EVT_DEFENSE && out[0].side == GBE_SIDE_SELL);
   CHECK_NEAR(out[0].strength, 0.75, 1e-12);

   c = MkBar(T0 + 600, 99.75, 100.75, 99.5, 100.5);      // إغلاق خلف المستوى بلا Attack
   n = t.OnBar(c, 2.0, lv, 1, ids, out);
   CHECK(n == 0);

   c = MkBar(T0 + 900, 100.5, 101.25, 100.25, 101.0);    // Attack + الإغلاق الثاني
   n = t.OnBar(c, 2.0, lv, 1, ids, out);
   CHECK(n == 2 && out[0].type == GBE_EVT_ATTACK && out[1].type == GBE_EVT_BREAK);
}

void TestTrackerDefenseResets()
{
   Print("-- BattleTracker: defense resets the close count");
   CBattleTracker t; CEventIdGenerator ids; MarketEvent out[8]; BattleLevel lv[2];
   BattleParams p = MkParams();
   CHECK(t.Init(p, 8));
   lv[0] = MkLevel(PERIOD_H1, GBE_LEVEL_RESISTANCE, 100.0);
   MqlRates c; int n; int breaks = 0;

   c = MkBar(T0 + 300, 99.5, 101.25, 99.25, 101.0);
   n = t.OnBar(c, 2.0, lv, 1, ids, out);
   CHECK(n == 1 && out[0].type == GBE_EVT_ATTACK);

   c = MkBar(T0 + 600, 100.0, 102.0, 99.0, 99.5);
   n = t.OnBar(c, 2.0, lv, 1, ids, out);
   CHECK(n == 1 && out[0].type == GBE_EVT_DEFENSE);

   c = MkBar(T0 + 900, 99.5, 101.25, 99.25, 101.0);
   n = t.OnBar(c, 2.0, lv, 1, ids, out);
   for(int i = 0; i < n; i++) if(out[i].type == GBE_EVT_BREAK) breaks++;
   CHECK(n == 1 && breaks == 0);
}

// الانتهاء بالخمول يصدر حدث BATTLE_EXPIRED (v1.17)
void TestTrackerExpiry()
{
   Print("-- BattleTracker: expiry emits BATTLE_EXPIRED");
   CBattleTracker t; CEventIdGenerator ids; MarketEvent out[8]; BattleLevel lv[2];
   BattleParams p = MkParams();                          // expire_bars = 3
   CHECK(t.Init(p, 8));
   lv[0] = MkLevel(PERIOD_H1, GBE_LEVEL_RESISTANCE, 100.0);
   MqlRates c;
   c = MkBar(T0 + 300, 99.5, 101.25, 99.25, 101.0);
   t.OnBar(c, 2.0, lv, 1, ids, out);                     // Attack: id 1
   CHECK(t.ActiveCount() == 1);
   CHECK(t.Created() == 1);
   CHECK(t.Expired() == 0 && t.Evicted() == 0);

   for(int i = 1; i <= 3; i++)
   {
      c = MkBar(T0 + 300 + i * 300, 99.0, 99.5, 98.5, 99.0);
      const int n = t.OnBar(c, 2.0, lv, 1, ids, out);
      CHECK(n == (i < 3 ? 0 : 1));
      CHECK(t.ActiveCount() == (i < 3 ? 1 : 0));
      if(i == 3 && n == 1)
      {
         CHECK(out[0].type == GBE_EVT_BATTLE_EXPIRED);
         CHECK(out[0].side == GBE_SIDE_NONE);
         CHECK_NEAR(out[0].strength, 0.0, 1e-12);
         CHECK(out[0].tf == PERIOD_H1);
         CHECK_NEAR(out[0].price, 100.0, 1e-12);
         CHECK(out[0].time == T0 + 300 + 3 * 300);
         CHECK(out[0].source == GBE_SRC_BATTLE);
         CHECK(out[0].id == 2);
      }
   }
   CHECK(t.Expired() == 1);
   CHECK(t.Evicted() == 0);
   CHECK(t.Created() == 1);
   CHECK(t.Created() == t.Expired() + t.Evicted() + t.ActiveCount());

   // بعد الانتهاء: هجوم جديد على المستوى نفسه = معركة جديدة (بلا حدث نهاية الآن)
   c = MkBar(T0 + 1500, 99.5, 101.25, 99.25, 101.0);
   const int n2 = t.OnBar(c, 2.0, lv, 1, ids, out);
   CHECK(n2 == 1 && out[0].type == GBE_EVT_ATTACK && out[0].id == 3);
   CHECK(t.Created() == 2);
   CHECK(t.ActiveCount() == 1);
   CHECK(t.Created() == t.Expired() + t.Evicted() + t.ActiveCount());

   t.Reset();
   CHECK(t.Created() == 0 && t.Expired() == 0 && t.Evicted() == 0 && t.ActiveCount() == 0);
}

// ترتيب الأحداث داخل الشمعة: أحداث المستويات ثم EXPIRED
void TestTrackerEndOrder()
{
   Print("-- BattleTracker: EXPIRED comes after the bar's level events");
   CBattleTracker t; CEventIdGenerator ids; MarketEvent out[8]; BattleLevel lv[2];
   BattleParams p = MkParams();                          // expire_bars = 3
   CHECK(t.Init(p, 8));
   lv[0] = MkLevel(PERIOD_H1,  GBE_LEVEL_RESISTANCE, 100.0);
   lv[1] = MkLevel(PERIOD_M15, GBE_LEVEL_SUPPORT,     90.0);
   MqlRates c; int n;

   c = MkBar(T0 + 300, 99.5, 101.25, 99.25, 101.0);      // Attack على 100 (id 1)
   n = t.OnBar(c, 2.0, lv, 2, ids, out);
   CHECK(n == 1 && out[0].type == GBE_EVT_ATTACK);

   c = MkBar(T0 + 600, 99.0, 99.5, 98.5, 99.0);
   n = t.OnBar(c, 2.0, lv, 2, ids, out);
   CHECK(n == 0);
   c = MkBar(T0 + 900, 99.0, 99.5, 98.5, 99.0);
   n = t.OnBar(c, 2.0, lv, 2, ids, out);
   CHECK(n == 0);

   // Defense على دعم 90 (ذيل 1.5 من مدى 2.5)، والمعركة على 100 تبلغ idle=3
   c = MkBar(T0 + 1200, 91.0, 91.5, 89.0, 90.5);
   n = t.OnBar(c, 2.0, lv, 2, ids, out);
   CHECK(n == 2);
   CHECK(out[0].type == GBE_EVT_DEFENSE && out[0].side == GBE_SIDE_BUY);
   CHECK(out[0].tf == PERIOD_M15);
   CHECK_NEAR(out[0].price, 90.0, 1e-12);
   CHECK(out[0].id == 2);
   CHECK(out[1].type == GBE_EVT_BATTLE_EXPIRED);
   CHECK(out[1].tf == PERIOD_H1);
   CHECK_NEAR(out[1].price, 100.0, 1e-12);
   CHECK(out[1].time == T0 + 1200);
   CHECK(out[1].id == 3);
   CHECK(t.Created() == 2 && t.Expired() == 1 && t.Evicted() == 0 && t.ActiveCount() == 1);
}

void TestTrackerSupportMirror()
{
   Print("-- BattleTracker: support (SELL side)");
   CBattleTracker t; CEventIdGenerator ids; MarketEvent out[8]; BattleLevel lv[2];
   BattleParams p = MkParams();
   CHECK(t.Init(p, 8));
   lv[0] = MkLevel(PERIOD_M15, GBE_LEVEL_SUPPORT, 100.0);
   MqlRates c; int n;

   c = MkBar(T0 + 300, 100.5, 100.75, 98.75, 99.0);
   n = t.OnBar(c, 2.0, lv, 1, ids, out);
   CHECK(n == 1 && out[0].type == GBE_EVT_ATTACK && out[0].side == GBE_SIDE_SELL);
   CHECK(out[0].tf == PERIOD_M15);

   c = MkBar(T0 + 600, 99.0, 99.25, 98.0, 98.5);
   n = t.OnBar(c, 2.0, lv, 1, ids, out);
   CHECK(n == 2 && out[1].type == GBE_EVT_BREAK && out[1].side == GBE_SIDE_SELL);
   CHECK_NEAR(out[1].strength, 0.75, 1e-12);
}

void TestTrackerTopDownOrder()
{
   Print("-- BattleTracker: top-down order, ATR=0, capacity (EVICTED), overflow");
   CBattleTracker t; CEventIdGenerator ids; MarketEvent out[8]; BattleLevel lv[3];
   BattleParams p = MkParams();
   CHECK(t.Init(p, 8));
   lv[0] = MkLevel(PERIOD_D1, GBE_LEVEL_RESISTANCE, 100.0);
   lv[1] = MkLevel(PERIOD_H1, GBE_LEVEL_RESISTANCE, 99.0);
   MqlRates c = MkBar(T0 + 300, 100.5, 101.25, 100.25, 101.0);
   int n = t.OnBar(c, 2.0, lv, 2, ids, out);
   CHECK(n == 2);
   CHECK(out[0].tf == PERIOD_D1 && out[1].tf == PERIOD_H1);
   CHECK(out[0].id == 1 && out[1].id == 2);
   CHECK(t.ActiveCount() == 2);
   CHECK(t.OnBar(c, 0.0, lv, 2, ids, out) == 0);         // ATR غير صالح

   // السعة: 3 مستويات في معركة واحدة وسعة 2. المعركة الثالثة تطرد الأولى (idle متساوٍ: أول خانة)
   CBattleTracker small; CEventIdGenerator ids2;
   CHECK(small.Init(p, 2));
   lv[0] = MkLevel(PERIOD_H1, GBE_LEVEL_RESISTANCE, 100.0);
   lv[1] = MkLevel(PERIOD_H1, GBE_LEVEL_RESISTANCE, 110.0);
   lv[2] = MkLevel(PERIOD_H1, GBE_LEVEL_RESISTANCE, 120.0);
   c = MkBar(T0 + 300, 100.0, 121.0, 98.0, 99.0);        // يدافع عن الثلاثة
   n = small.OnBar(c, 2.0, lv, 3, ids2, out);
   CHECK(n == 4);                                        // Defense, Defense, EVICTED, Defense
   CHECK(out[0].type == GBE_EVT_DEFENSE && out[1].type == GBE_EVT_DEFENSE);
   CHECK(out[2].type == GBE_EVT_BATTLE_EVICTED);
   CHECK_NEAR(out[2].price, 100.0, 1e-12);
   CHECK(out[2].tf == PERIOD_H1);
   CHECK(out[2].side == GBE_SIDE_NONE);
   CHECK_NEAR(out[2].strength, 0.0, 1e-12);
   CHECK(out[2].time == T0 + 300);
   CHECK(out[2].source == GBE_SRC_BATTLE);
   CHECK(out[2].id == 3);
   CHECK(out[3].type == GBE_EVT_DEFENSE);
   CHECK_NEAR(out[3].price, 120.0, 1e-12);
   CHECK(out[3].id == 4);
   CHECK(small.ActiveCount() == 2);
   CHECK(small.Evicted() == 1);
   CHECK(small.Expired() == 0);
   CHECK(small.Created() == 3);
   CHECK(small.Created() == small.Expired() + small.Evicted() + small.ActiveCount());

   // امتلاء مصفوفة الأحداث
   CBattleTracker tracker2; CEventIdGenerator ids3; MarketEvent one[1];
   CHECK(tracker2.Init(p, 8));
   n = tracker2.OnBar(c, 2.0, lv, 3, ids3, one);
   CHECK(n == 1);
   CHECK(tracker2.Overflow() == 2);
}

// ---------------- ثابت النهاية على مسار عشوائي حتمي ----------------
ulong g_seed3 = 1;
double Rnd3()
{
   g_seed3 = (g_seed3 * 1103515245 + 12345) & 0x7FFFFFFF;
   return (double)g_seed3 / 2147483648.0;
}

// سعة المعارك 2 وexpire=20 مع مستويات تنزاح كل 50 شمعة:
// الانزياح يترك معارك بلا لمس (تنتهي)، والسعة الصغيرة تفرض الإخلاء.
void SimulateEnds(const int bars, long &created, long &expired, long &evicted, int &active,
                  long &ev_exp, long &ev_evi, long &ev_ad, bool &ok, ulong &chk)
{
   g_seed3 = 4242;
   created = 0; expired = 0; evicted = 0; active = 0;
   ev_exp = 0; ev_evi = 0; ev_ad = 0; ok = true; chk = 0;

   CBattleTracker tr; CEventIdGenerator ids; MarketEvent out[32]; BattleLevel lv[4];
   BattleParams p;
   p.attack_k = 0.5; p.tail_ratio = 0.5; p.break_closes = 2; p.expire_bars = 20;
   if(!tr.Init(p, 2)) { ok = false; return; }

   ulong last_id = 0;
   double price = 100.0;
   datetime t = T0;
   for(int i = 0; i < bars; i++)
   {
      const double base = 100.0 + (double)((i / 50) % 5) - 2.0;
      lv[0] = MkLevel(PERIOD_H4, GBE_LEVEL_RESISTANCE, base + 3.0);
      lv[1] = MkLevel(PERIOD_H4, GBE_LEVEL_SUPPORT,    base - 3.0);
      lv[2] = MkLevel(PERIOD_H1, GBE_LEVEL_RESISTANCE, base + 1.0);
      lv[3] = MkLevel(PERIOD_H1, GBE_LEVEL_SUPPORT,    base - 1.0);

      const double o = price;
      price = price + (100.0 - price) * 0.05 + (Rnd3() - 0.5) * 2.4;
      const double c = price;
      const double h = MathMax(o, c) + Rnd3() * 0.6;
      const double l = MathMin(o, c) - Rnd3() * 0.6;

      const int n = tr.OnBar(MkBar(t, o, h, l, c), 1.0, lv, 4, ids, out);
      bool seen_expired = false;
      for(int j = 0; j < n; j++)
      {
         if(out[j].id <= last_id) ok = false;
         last_id = out[j].id;
         if(out[j].time != t) ok = false;
         if(out[j].source != GBE_SRC_BATTLE) ok = false;
         if(out[j].tf != PERIOD_H4 && out[j].tf != PERIOD_H1) ok = false;
         if(seen_expired && out[j].type != GBE_EVT_BATTLE_EXPIRED) ok = false;   // EXPIRED في آخر الشمعة

         switch(out[j].type)
         {
            case GBE_EVT_ATTACK:
            case GBE_EVT_DEFENSE:
               ev_ad++; break;
            case GBE_EVT_BREAK:
            case GBE_EVT_REJECTION:
               break;
            case GBE_EVT_BATTLE_EXPIRED:
               ev_exp++; seen_expired = true;
               if(out[j].side != GBE_SIDE_NONE || out[j].strength != 0.0) ok = false;
               break;
            case GBE_EVT_BATTLE_EVICTED:
               ev_evi++;
               if(out[j].side != GBE_SIDE_NONE || out[j].strength != 0.0) ok = false;
               break;
            default: ok = false; break;
         }
         chk = (chk * 1099511628211) ^ (ulong)((int)out[j].type * 7 + (int)out[j].side + 3);
         chk = (chk * 1099511628211) ^ (ulong)MathRound(out[j].price * 1000.0);
      }
      t += 300;
   }

   created = tr.Created(); expired = tr.Expired(); evicted = tr.Evicted(); active = tr.ActiveCount();
   if(created != expired + evicted + active) ok = false;
   if(tr.Overflow() != 0) ok = false;
   if(ev_exp != expired) ok = false;                     // كل انتهاء صدر حدثه
   if(ev_evi != evicted) ok = false;                     // وكل إخلاء كذلك
   if(created > ev_ad) ok = false;                       // كل معركة بدأت بحدث Attack/Defense
}

void TestTrackerEndInvariant()
{
   Print("-- BattleTracker: END events, created == expired + evicted + active (deterministic walk)");
   long cr1, ex1, ev1, ee1, ei1, ad1, cr2, ex2, ev2, ee2, ei2, ad2;
   int  ac1, ac2;
   bool ok1, ok2;
   ulong c1, c2;
   SimulateEnds(6000, cr1, ex1, ev1, ac1, ee1, ei1, ad1, ok1, c1);
   SimulateEnds(6000, cr2, ex2, ev2, ac2, ee2, ei2, ad2, ok2, c2);
   PrintFormat("   bars=6000 | created=%I64d expired=%I64d evicted=%I64d active=%d | END events: expired=%I64d evicted=%I64d | attack+defense=%I64d",
               cr1, ex1, ev1, ac1, ee1, ei1, ad1);
   CHECK(ok1);
   CHECK(ok2);
   CHECK(cr1 == ex1 + ev1 + ac1);
   CHECK(ee1 == ex1);
   CHECK(ei1 == ev1);
   CHECK(ex1 > 0);                   // السيناريو مارس الانتهاء فعلاً
   CHECK(ev1 > 0);                   // ومارس الإخلاء فعلاً
   CHECK(cr1 == cr2 && ex1 == ex2 && ev1 == ev2 && ac1 == ac2);   // حتمية
   CHECK(c1 == c2);
}

// ---------------- LevelBook + Tracker ----------------
void TestIntegration()
{
   Print("-- LevelBook -> BattleTracker");
   CLevelBook lb; int w[GBE_NTF];
   for(int k = 0; k < GBE_NTF; k++) w[k] = 0;
   w[2] = 2;
   CHECK(lb.Init(w));
   MqlRates h0 = MkBar(T0,        8, 10, 5, 9);
   MqlRates h1 = MkBar(T0 + 3600, 9, 12, 6, 10);
   CHECK(lb.Push(2, h0, T0 + 7200));
   CHECK(lb.Push(2, h1, T0 + 7200));
   BattleLevel lv[10];
   const int nl = lb.Collect(lv);
   CHECK(nl == 2);                                       // مقاومة 12 ودعم 5

   CBattleTracker t; CEventIdGenerator ids; MarketEvent out[8];
   BattleParams p = MkParams(); p.attack_k = 0.5;
   CHECK(t.Init(p, 8));
   MqlRates c = MkBar(T0 + 7200, 12.0, 13.25, 11.75, 13.0);   // يغلق 1.0 فوق المقاومة
   const int n = t.OnBar(c, 1.0, lv, nl, ids, out);
   CHECK(n == 1);
   CHECK(out[0].type == GBE_EVT_ATTACK && out[0].tf == PERIOD_H1);
   CHECK_NEAR(out[0].price, 12.0, 1e-12);
}

// ---------------- CB-05: normalise a level by its OWN timeframe's ATR ----
// The ATR is used TWICE by the detectors: it is the threshold (attack_k * ATR)
// and the divisor that turns a range into a strength. Passing one M5 ATR to a D1
// level therefore mis-scaled BOTH, so a D1 level was compared against M5
// volatility. These tests pin the corrected semantics, including the part that
// is easy to get wrong: a higher-timeframe ATR can SUPPRESS an event, so this is
// a detection change and not a cosmetic re-weighting (hence the fingerprint).
void TestPerTimeframeStrength()
{
   Print("-- CB-05: per-timeframe ATR normalisation");
   BattleParams p = MkParams();          // attack_k = 0.5, break_closes = 2
   BattleLevel lv[1];
   lv[0] = MkLevel(PERIOD_H1, GBE_LEVEL_RESISTANCE, 100.0);   // beyond = 1.0
   MqlRates c = MkBar(T0, 99.5, 101.5, 99.0, 101.0);          // range = 2.5

   // --- index mapping must match the GBE_NTF order CLevelBook uses ---
   CHECK(GBE_TfIndex(PERIOD_D1)  == 0);
   CHECK(GBE_TfIndex(PERIOD_H4)  == 1);
   CHECK(GBE_TfIndex(PERIOD_H1)  == 2);
   CHECK(GBE_TfIndex(PERIOD_M15) == 3);
   CHECK(GBE_TfIndex(PERIOD_M5)  == 4);
   CHECK(GBE_TfIndex(PERIOD_CURRENT) == -1);

   // --- baseline: one ATR for every level (the v1.20 behaviour) ---
   CBattleTracker t; CEventIdGenerator ids; MarketEvent out[8];
   CHECK(t.Init(p, 8));                       // single-arg = legacy mode
   CHECK(t.OnBar(c, 2.0, lv, 1, ids, out) == 1);
   CHECK(out[0].type == GBE_EVT_ATTACK);
   CHECK_NEAR(out[0].strength, 1.25, 1e-12);  // range 2.5 / ATR 2.0

   // --- per-tf mode with NO table filled: must equal the legacy result ---
   CBattleTracker u; CEventIdGenerator ids2; MarketEvent o2[8];
   CHECK(u.Init(p, 8, true));
   CHECK(u.OnBar(c, 2.0, lv, 1, ids2, o2) == 1);
   CHECK_NEAR(o2[0].strength, 1.25, 1e-12);   // nothing known -> M5 fallback

   // --- a LOWER H1 ATR: same bar still attacks, scored stronger ---
   CBattleTracker v; CEventIdGenerator ids3; MarketEvent o3[8];
   CHECK(v.Init(p, 8, true));
   v.SetAtr(2, 1.0);                          // slot 2 = H1
   CHECK(v.AtrReady(2));
   CHECK(v.OnBar(c, 2.0, lv, 1, ids3, o3) == 1);
   CHECK(o3[0].type == GBE_EVT_ATTACK);
   CHECK_NEAR(o3[0].strength, 2.5, 1e-12);    // range 2.5 / ATR 1.0
   CHECK(o3[0].strength > out[0].strength);

   // --- a HIGHER H1 ATR: the threshold rises and the attack is SUPPRESSED ---
   // (beyond 1.0 < attack_k * 5.0 = 2.5). The single-ATR path got exactly this
   // wrong for D1/H4 levels.
   CBattleTracker w; CEventIdGenerator ids4; MarketEvent o4[8];
   CHECK(w.Init(p, 8, true));
   w.SetAtr(2, 5.0);
   CHECK(w.OnBar(c, 2.0, lv, 1, ids4, o4) == 0);   // no event at all

   // --- the SAME table is ignored in legacy mode: mode, not data, decides ---
   CBattleTracker y; CEventIdGenerator ids5; MarketEvent o5[8];
   CHECK(y.Init(p, 8));                       // legacy mode
   y.SetAtr(2, 5.0);                          // must have no effect
   CHECK(y.OnBar(c, 2.0, lv, 1, ids5, o5) == 1);
   CHECK_NEAR(o5[0].strength, 1.25, 1e-12);

   // --- an M5 level reads slot 4, so the H1 entry cannot leak onto it ---
   CBattleTracker z; CEventIdGenerator ids6; MarketEvent o6[8];
   CHECK(z.Init(p, 8, true));
   z.SetAtr(2, 1.0);                          // H1 only
   BattleLevel m5lv[1];
   m5lv[0] = MkLevel(PERIOD_M5, GBE_LEVEL_RESISTANCE, 100.0);
   CHECK(z.OnBar(c, 2.0, m5lv, 1, ids6, o6) == 1);
   CHECK_NEAR(o6[0].strength, 1.25, 1e-12);   // slot 4 unset -> M5 fallback

   // --- zero and negative never become authoritative (no divide by zero) ---
   CBattleTracker q; CEventIdGenerator ids7; MarketEvent o7[8];
   CHECK(q.Init(p, 8, true));
   q.SetAtr(2, 0.0);
   CHECK(!q.AtrReady(2));
   q.SetAtr(2, -1.0);
   CHECK(!q.AtrReady(2));
   q.SetAtr(-1, 1.0);                         // out of range: ignored, no crash
   q.SetAtr(GBE_NTF, 1.0);
   CHECK(q.OnBar(c, 2.0, lv, 1, ids7, o7) == 1);
   CHECK_NEAR(o7[0].strength, 1.25, 1e-12);

   // --- ClearAtr() drops the table; mode survives Reset() ---
   CBattleTracker r2; CEventIdGenerator ids8; MarketEvent o8[8];
   CHECK(r2.Init(p, 8, true));
   r2.SetAtr(2, 1.0);
   r2.ClearAtr();
   CHECK(!r2.AtrReady(2));
   r2.Reset();
   CHECK(r2.OnBar(c, 2.0, lv, 1, ids8, o8) == 1);
   CHECK_NEAR(o8[0].strength, 1.25, 1e-12);   // still exact mode, but table empty
}

// ---------------- CB-05: closed-row selection for the per-tf ATR ----------------
// This exercises the SAME function the EA calls (GBE_SelectClosedRows), so a
// regression here is a regression in production code, not in a replica.
//
// The frame is newest-first and is loaded at the LATEST time, so during warm-up
// the newest rows are in the future of the M5 bar T being replayed. Feeding one
// of those into an ATR is look-ahead. That is exactly what the first version of
// this loop did (docs/STATUS_PER_TF_ATR_AND_EXEC.md).
void TestClosedRowSelection()
{
   Print("-- CB-05: closed-row selection never crosses T");

   const datetime H1 = 3600;
   const datetime LAST = 0;

   // Frame: index 0 = 10:00 (forming at T), then 09:00, 08:00, 07:00.
   datetime times[5];
   times[0] = D'2025.01.06 10:00';
   times[1] = D'2025.01.06 09:00';
   times[2] = D'2025.01.06 08:00';
   times[3] = D'2025.01.06 07:00';
   times[4] = D'2025.01.06 06:00';

   int first = -1, count = 0;

   // T = 10:30: the 10:00 bar is still forming. Everything from 09:00 down is
   // closed, so the run starts at index 1 and covers the rest of the frame.
   // The forming bar must NOT be in it.
   CHECK(GBE_SelectClosedRows(times, 5, H1, D'2025.01.06 10:30', LAST, first, count));
   CHECK(first == 1);
   CHECK(count == 4);                        // 09:00, 08:00, 07:00, 06:00
   CHECK(first + count - 1 == 4);
   CHECK(times[first] != D'2025.01.06 10:00');   // the forming bar is excluded

   // T = 11:00: 10:00 has closed, so it joins the run -> all 5 rows from index 0.
   CHECK(GBE_SelectClosedRows(times, 5, H1, D'2025.01.06 11:00', LAST, first, count));
   CHECK(first == 0);
   CHECK(count == 5);

   // Watermark at 09:00: only the 10:00 bar is new (index 0), everything older
   // is already consumed.
   CHECK(GBE_SelectClosedRows(times, 5, H1, D'2025.01.06 11:00', times[1], first, count));
   CHECK(first == 0);
   CHECK(count == 1);

   // Watermark already at the newest closed bar: nothing to do.
   CHECK(!GBE_SelectClosedRows(times, 5, H1, D'2025.01.06 11:00', times[0], first, count));
   CHECK(count == 0);

   // T = 10:00 exactly: the 10:00 row is still forming, every older row closed.
   CHECK(GBE_SelectClosedRows(times, 5, H1, D'2025.01.06 10:00', LAST, first, count));
   CHECK(first == 1);
   CHECK(count == 4);                        // never index 0 (the forming row)

   // Nothing closed at all: T before the oldest row. Clean "nothing", no crash.
   CHECK(!GBE_SelectClosedRows(times, 5, H1, D'2025.01.06 05:00', LAST, first, count));
   CHECK(count == 0);

   // Unusable input: no rows at all must be a clean "nothing", not a crash.
   CHECK(!GBE_SelectClosedRows(times, 0, H1, D'2025.01.06 12:00', LAST, first, count));
   CHECK(count == 0);

   // ---- ground truth over a long warm-up walk, all five timeframes ----
   // Reference: every row that is closed at T and newer than the watermark,
   // applied oldest-first. Compared against what the selector returns.
   ENUM_TIMEFRAMES tfs[5];   // not const: MQL5 cannot assign into a const array
   tfs[0] = PERIOD_D1; tfs[1] = PERIOD_H4; tfs[2] = PERIOD_H1;
   tfs[3] = PERIOD_M15; tfs[4] = PERIOD_M5;
   const datetime base = D'2025.01.01 00:00';
   const int ROWS = 40;
   int mismatches = 0;

   for(int k = 0; k < 5; k++)
   {
      const datetime step = (datetime)PeriodSeconds(tfs[k]);
      datetime frame[ROWS];
      for(int i = 0; i < ROWS; i++) frame[i] = base + (datetime)((ROWS - 1 - i) * step);  // newest first
      const datetime now = base + (datetime)((ROWS - 1) * step);

      datetime watermark = 0;
      for(int m = 0; m < 600; m++)
      {
         const datetime T = base + (datetime)(m * 300);      // walk M5 closes
         int f2 = -1, c2 = 0;
         const bool hit = GBE_SelectClosedRows(frame, ROWS, step, T, watermark, f2, c2);

         // ground truth: oldest-first list of qualifying rows
         int want = 0;
         for(int i = ROWS - 1; i >= 0; i--)
            if(frame[i] + step <= T && frame[i] > watermark) want++;

         if(hit != (want > 0) || (hit && c2 != want)) mismatches++;
         if(hit)
         {
            // contiguity + ordering: the run must be exactly the newest `c2`
            if(f2 + c2 - 1 >= ROWS) mismatches++;
            if(frame[f2 + c2 - 1] + step > T) mismatches++;   // no future row applied
            watermark = frame[f2];                            // newest of the run
         }
      }
   }
   CHECK(mismatches == 0);
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   TestParams();
   TestAttack();
   TestDefense();
   TestLevelBook();
   TestTrackerAttackBreak();
   TestTrackerDefenseThenBreak();
   TestTrackerDefenseResets();
   TestTrackerExpiry();
   TestTrackerEndOrder();
   TestTrackerSupportMirror();
   TestTrackerTopDownOrder();
   TestTrackerEndInvariant();
   TestIntegration();
   TestPerTimeframeStrength();   // CB-05
   TestClosedRowSelection();     // CB-05 look-ahead guard
   GBE_Summary();
}