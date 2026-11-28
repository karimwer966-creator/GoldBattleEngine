#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/ControlAnalyzer.mqh"
#include "TestFramework.mqh"
const datetime T0 = D'2025.01.06 00:00';
// أرقام الاختبار للتحقق من المنطق فقط، وليست توصية تداولية.
MarketEvent MkEvt(const datetime t, const ENUM_GBE_EVENT_TYPE type, const ENUM_GBE_SIDE side, const ENUM_TIMEFRAMES tf, const double strength, const ulong id)
{
   MarketEvent e; e.Reset();
   e.id = id; e.time = t; e.tf = tf; e.price = 100.0; e.strength = strength;
   e.type = type; e.side = side; e.source = GBE_SRC_TEST;
   return e;
}
ControlParams MkParams()
{
   ControlParams p; p.Reset();
   p.window_bars = 100;
   p.w_attack = 1.0; p.w_defense = 1.0; p.w_break = 1.0; p.w_rejection = 1.0;
   p.w_d1 = 1.0; p.w_h4 = 1.0; p.w_h1 = 1.0; p.w_m15 = 1.0; p.w_m5 = 1.0;
   p.contested_threshold = 0.10; p.hysteresis = 0.05;
   return p;
}
bool TfAllZero(const ControlResult &r)
{
   for(int k = 0; k < GBE_CONTROL_NTF; k++)
      if(r.count_tf[k] != 0 || r.score_tf[k] != 0.0) return false;
   return true;
}
void TestParams()
{
   Print("-- ControlParams");
   ControlParams p; p.Reset();
   CHECK(!p.Valid());
   p = MkParams();
   CHECK(p.Valid());
   p.window_bars = 0;              CHECK(!p.Valid());
   p = MkParams(); p.w_attack = -0.1;    CHECK(!p.Valid());
   p = MkParams(); p.w_d1 = -1.0;        CHECK(!p.Valid());
   p = MkParams(); p.contested_threshold = -0.01; CHECK(!p.Valid());
   p = MkParams(); p.hysteresis = -0.01;          CHECK(!p.Valid());
   CControlAnalyzer a; ControlParams bad; bad.Reset();
   CHECK(!a.Init(bad));
   CHECK(a.Init(MkParams()));
}
void TestSingleEvent()
{
   Print("-- Control: single events");
   ControlParams p = MkParams();
   CControlAnalyzer a; CHECK(a.Init(p));
   MarketEvent e = MkEvt(T0, GBE_EVT_ATTACK, GBE_SIDE_BUY, PERIOD_M5, 1.0, 7);
   CHECK(a.OnEvent(e, T0));
   a.OnBar(T0);
   const ControlResult r = a.Result();
   CHECK_NEAR(r.score, 1.0, 1e-12);
   CHECK(r.control == GBE_CONTROL_BUYERS);
   CHECK(r.event_count == 1 && r.ids_count == 1 && r.ids[0] == 7);
   CHECK(r.first_id == 7 && r.last_id == 7);
   CHECK(r.window_start == T0);
   CHECK(r.count_tf[4] == 1 && r.count_tf[0] == 0 && r.count_tf[1] == 0 && r.count_tf[2] == 0 && r.count_tf[3] == 0);
   CHECK_NEAR(r.score_tf[4], 1.0, 1e-12);
   CControlAnalyzer b; CHECK(b.Init(p));
   MarketEvent e2 = MkEvt(T0, GBE_EVT_BREAK, GBE_SIDE_SELL, PERIOD_H1, 2.0, 9);
   CHECK(b.OnEvent(e2, T0));
   b.OnBar(T0);
   const ControlResult r2 = b.Result();
   CHECK(r2.control == GBE_CONTROL_SELLERS);
   CHECK_NEAR(r2.score, -1.0, 1e-12);
   CHECK(r2.count_tf[2] == 1 && r2.count_tf[4] == 0);
   CHECK_NEAR(r2.score_tf[2], -1.0, 1e-12);
}
void TestOpposedAndEmpty()
{
   Print("-- Control: opposed events, empty window");
   ControlParams p = MkParams();
   CControlAnalyzer a; CHECK(a.Init(p));
   CHECK(a.OnEvent(MkEvt(T0, GBE_EVT_ATTACK, GBE_SIDE_BUY,  PERIOD_M5, 1.0, 1), T0));
   CHECK(a.OnEvent(MkEvt(T0, GBE_EVT_ATTACK, GBE_SIDE_SELL, PERIOD_M5, 1.0, 2), T0));
   a.OnBar(T0);
   const ControlResult r = a.Result();
   CHECK_NEAR(r.score, 0.0, 1e-12);
   CHECK(r.control == GBE_CONTROL_CONTESTED);
   CHECK(r.event_count == 2 && r.ids_count == 2);
   CHECK(r.first_id == 1 && r.last_id == 2);
   CHECK(r.count_tf[4] == 2);
   CHECK_NEAR(r.score_tf[4], 0.0, 1e-12);
   CControlAnalyzer e0; CHECK(e0.Init(p));
   e0.OnBar(T0);
   const ControlResult r0 = e0.Result();
   CHECK_NEAR(r0.score, 0.0, 1e-12);
   CHECK(r0.control == GBE_CONTROL_CONTESTED);
   CHECK(r0.event_count == 0 && r0.ids_count == 0 && r0.window_start == 0);
   CHECK(r0.first_id == 0 && r0.last_id == 0);
   CHECK(TfAllZero(r0));
}
void TestEviction()
{
   Print("-- Control: window eviction (bar count)");
   ControlParams p = MkParams();
   p.window_bars = 2;
   CControlAnalyzer a; CHECK(a.Init(p));
   const datetime t1 = T0 + 300;
   const datetime t2 = T0 + 600;
   // bar 1
   CHECK(a.OnEvent(MkEvt(T0, GBE_EVT_ATTACK, GBE_SIDE_BUY,  PERIOD_M5, 4.0, 1), T0));
   a.OnBar(T0);
   // bar 2
   CHECK(a.OnEvent(MkEvt(t1, GBE_EVT_ATTACK, GBE_SIDE_SELL, PERIOD_M5, 1.0, 2), t1));
   a.OnBar(t1);
   const ControlResult r1 = a.Result();
   CHECK_NEAR(r1.score, 0.6, 1e-12);
   CHECK(r1.event_count == 2 && r1.window_start == T0);
   // bar 3: bar-1 event leaves the window
   CHECK(a.OnEvent(MkEvt(t2, GBE_EVT_ATTACK, GBE_SIDE_BUY,  PERIOD_M5, 1.0, 3), t2));
   a.OnBar(t2);
   const ControlResult r2 = a.Result();
   CHECK_NEAR(r2.score, 0.0, 1e-12);
   CHECK(r2.event_count == 2 && r2.window_start == t1);
   CHECK(r2.first_id == 2 && r2.last_id == 3);
   CHECK(a.Count() == 2);
   CHECK(a.Bars() == 3);
}
void TestGapWeekend()
{
   Print("-- Control: window counts bars, not seconds (weekend gap)");
   ControlParams p = MkParams();
   p.window_bars = 3;
   CControlAnalyzer a; CHECK(a.Init(p));
   const datetime tM  = T0 + 172800;   // 2 days later, next bar after the gap
   const datetime tM1 = tM + 300;
   const datetime tM2 = tM + 600;
   // bar 1 (before the gap)
   CHECK(a.OnEvent(MkEvt(T0, GBE_EVT_ATTACK, GBE_SIDE_BUY, PERIOD_M5, 3.0, 1), T0));
   a.OnBar(T0);
   CHECK(a.Result().control == GBE_CONTROL_BUYERS);
   // bar 2 (after the gap, no events): event must still be inside
   a.OnBar(tM);
   ControlResult r = a.Result();
   CHECK(r.event_count == 1);
   CHECK_NEAR(r.score, 1.0, 1e-12);
   CHECK(r.window_start == T0);
   // bar 3: opposing event
   CHECK(a.OnEvent(MkEvt(tM1, GBE_EVT_ATTACK, GBE_SIDE_SELL, PERIOD_M5, 1.0, 2), tM1));
   a.OnBar(tM1);
   r = a.Result();
   CHECK(r.event_count == 2);
   CHECK_NEAR(r.score, 0.5, 1e-12);
   CHECK(r.control == GBE_CONTROL_BUYERS);
   // bar 4: bar-1 event is now 3 bars old -> leaves
   a.OnBar(tM2);
   r = a.Result();
   CHECK(r.event_count == 1);
   CHECK_NEAR(r.score, -1.0, 1e-12);
   CHECK(r.window_start == tM1);
   CHECK(r.first_id == 2 && r.last_id == 2);
   CHECK(r.control == GBE_CONTROL_SELLERS);
   CHECK(a.Expired() == 0);
}
void TestLateEvent()
{
   Print("-- Control: event is stamped with the bar being closed");
   ControlParams p = MkParams();
   p.window_bars = 2;
   CControlAnalyzer b; CHECK(b.Init(p));
   const datetime t2 = T0 + 600;
   // event time is old, but it is fed for the current bar: accepted
   CHECK(b.OnEvent(MkEvt(T0, GBE_EVT_ATTACK, GBE_SIDE_BUY, PERIOD_M5, 1.0, 5), t2));
   b.OnBar(t2);
   const ControlResult r = b.Result();
   CHECK(r.event_count == 1);
   CHECK(r.window_start == T0);
   CHECK(b.Expired() == 0);
}
void TestWeights()
{
   Print("-- Control: type and timeframe weights");
   ControlParams p = MkParams(); p.w_break = 2.0;
   CControlAnalyzer a; CHECK(a.Init(p));
   a.OnEvent(MkEvt(T0, GBE_EVT_BREAK,  GBE_SIDE_BUY,  PERIOD_M5, 1.0, 1), T0);
   a.OnEvent(MkEvt(T0, GBE_EVT_ATTACK, GBE_SIDE_SELL, PERIOD_M5, 1.0, 2), T0);
   a.OnBar(T0);
   CHECK_NEAR(a.Result().score, 1.0 / 3.0, 1e-12);
   ControlParams p2 = MkParams(); p2.w_d1 = 4.0;
   CControlAnalyzer b; CHECK(b.Init(p2));
   b.OnEvent(MkEvt(T0, GBE_EVT_ATTACK, GBE_SIDE_BUY,  PERIOD_D1, 1.0, 1), T0);
   b.OnEvent(MkEvt(T0, GBE_EVT_ATTACK, GBE_SIDE_SELL, PERIOD_M5, 1.0, 2), T0);
   b.OnBar(T0);
   CHECK_NEAR(b.Result().score, 0.6, 1e-12);
   CControlAnalyzer c; CHECK(c.Init(p));
   CHECK(!c.OnEvent(MkEvt(T0, GBE_EVT_ATTACK, GBE_SIDE_BUY, PERIOD_M1, 1.0, 3), T0));
   CHECK(c.Skipped() == 1);
}
void TestIgnoredAndZero()
{
   Print("-- Control: non-battle events, zero strength");
   ControlParams p = MkParams();
   CControlAnalyzer a; CHECK(a.Init(p));
   CHECK(!a.OnEvent(MkEvt(T0, GBE_EVT_NEW_BAR, GBE_SIDE_NONE, PERIOD_M5, 1.0, 1), T0));
   CHECK(a.OnEvent(MkEvt(T0, GBE_EVT_ATTACK, GBE_SIDE_BUY, PERIOD_M5, 0.0, 2), T0));
   a.OnBar(T0);
   const ControlResult r = a.Result();
   CHECK_NEAR(r.score, 0.0, 1e-12);
   CHECK(r.control == GBE_CONTROL_CONTESTED);
   CHECK(r.event_count == 1);
   CHECK(a.Skipped() == 1);
   CHECK(r.count_tf[4] == 1);
   CHECK_NEAR(r.score_tf[4], 0.0, 1e-12);
}
void TestOverflow()
{
   Print("-- Control: capacity overflow");
   ControlParams p = MkParams(); p.window_bars = 100000;
   CControlAnalyzer a; CHECK(a.Init(p));
   for(int i = 1; i <= 1030; i++)
      a.OnEvent(MkEvt(T0, GBE_EVT_ATTACK, GBE_SIDE_BUY, PERIOD_M5, 1.0, (ulong)i), T0);
   a.OnBar(T0);
   const ControlResult r = a.Result();
   CHECK(r.event_count == GBE_CONTROL_CAPACITY);
   CHECK(a.Overflow() == 6);
   CHECK(r.ids_count == GBE_CONTROL_MAX_IDS);
   CHECK(r.ids[GBE_CONTROL_MAX_IDS - 1] == 1030);
   CHECK(r.ids[0] == 999);
   CHECK(r.count_tf[4] == GBE_CONTROL_CAPACITY && r.count_tf[0] == 0);
   CHECK_NEAR(r.score_tf[4], 1.0, 1e-9);
}
void TestHysteresis()
{
   Print("-- Control: hysteresis classification");
   ControlParams p = MkParams();
   CControlAnalyzer a; CHECK(a.Init(p));
   a.OnEvent(MkEvt(T0,       GBE_EVT_ATTACK, GBE_SIDE_BUY,  PERIOD_M5, 1.0, 1), T0);
   a.OnEvent(MkEvt(T0,       GBE_EVT_ATTACK, GBE_SIDE_SELL, PERIOD_M5, 0.8, 2), T0);
   a.OnBar(T0);
   CHECK(a.Result().control == GBE_CONTROL_CONTESTED);
   CHECK_NEAR(a.Result().score, 0.111111, 1e-5);
   a.OnEvent(MkEvt(T0 + 300, GBE_EVT_ATTACK, GBE_SIDE_BUY,  PERIOD_M5, 0.1, 3), T0 + 300);
   a.OnBar(T0 + 300);
   CHECK(a.Result().control == GBE_CONTROL_BUYERS);
   CHECK_NEAR(a.Result().score, 0.157895, 1e-5);
   a.OnEvent(MkEvt(T0 + 600, GBE_EVT_ATTACK, GBE_SIDE_SELL, PERIOD_M5, 0.35, 4), T0 + 600);
   a.OnBar(T0 + 600);
   CHECK(a.Result().control == GBE_CONTROL_CONTESTED);
   CHECK_NEAR(a.Result().score, -0.022222, 1e-5);
   a.OnEvent(MkEvt(T0 + 900, GBE_EVT_ATTACK, GBE_SIDE_SELL, PERIOD_M5, 0.35, 5), T0 + 900);
   a.OnBar(T0 + 900);
   CHECK(a.Result().control == GBE_CONTROL_SELLERS);
   CHECK_NEAR(a.Result().score, -0.153846, 1e-5);
}
void TestIds()
{
   Print("-- Control: ids carried by output");
   ControlParams p = MkParams();
   CControlAnalyzer a; CHECK(a.Init(p));
   ulong want[5] = {11, 12, 13, 14, 15};
   for(int i = 0; i < 5; i++)
      a.OnEvent(MkEvt(T0 + i * 300, GBE_EVT_ATTACK, (i % 2 == 0 ? GBE_SIDE_BUY : GBE_SIDE_SELL), PERIOD_M5, 1.0, want[i]), T0 + i * 300);
   a.OnBar(T0 + 1200);
   const ControlResult r = a.Result();
   CHECK(r.ids_count == 5);
   CHECK(r.ids[0] == 11 && r.ids[4] == 15);
   CHECK(r.first_id == 11 && r.last_id == 15);
   bool ordered = true;
   for(int i = 1; i < 5; i++) if(r.ids[i - 1] > r.ids[i]) ordered = false;
   CHECK(ordered);
}
void TestIdsBeyondLimit()
{
   Print("-- Control: more events than carried ids (first_id/last_id)");
   ControlParams p = MkParams();
   CControlAnalyzer a; CHECK(a.Init(p));
   for(int i = 0; i < 40; i++)
      a.OnEvent(MkEvt(T0, GBE_EVT_ATTACK, (i % 2 == 0 ? GBE_SIDE_BUY : GBE_SIDE_SELL), PERIOD_M5, 1.0, (ulong)(101 + i)), T0);
   a.OnBar(T0);
   const ControlResult r = a.Result();
   CHECK(r.event_count == 40);
   CHECK(r.ids_count == GBE_CONTROL_MAX_IDS);
   CHECK(r.ids[0] == 109);
   CHECK(r.ids[GBE_CONTROL_MAX_IDS - 1] == 140);
   CHECK(r.first_id == 101);
   CHECK(r.last_id == 140);
}
void TestPerTimeframe()
{
   Print("-- Control: per-timeframe score and count (hand-computed)");
   // D1: BUY 3.0 and SELL 1.0 -> (3-1)/4 = 0.5 ; H1: BUY 1.0 -> 1.0 ; M5: SELL 2.0 -> -1.0
   // aggregate: (3-1-2+1)/(3+1+2+1) = 1/7
   ControlParams p = MkParams();
   CControlAnalyzer a; CHECK(a.Init(p));
   a.OnEvent(MkEvt(T0, GBE_EVT_ATTACK,  GBE_SIDE_BUY,  PERIOD_D1, 3.0, 1), T0);
   a.OnEvent(MkEvt(T0, GBE_EVT_DEFENSE, GBE_SIDE_SELL, PERIOD_D1, 1.0, 2), T0);
   a.OnEvent(MkEvt(T0, GBE_EVT_BREAK,   GBE_SIDE_SELL, PERIOD_M5, 2.0, 3), T0);
   a.OnEvent(MkEvt(T0, GBE_EVT_ATTACK,  GBE_SIDE_BUY,  PERIOD_H1, 1.0, 4), T0);
   a.OnBar(T0);
   const ControlResult r = a.Result();
   CHECK(r.count_tf[0] == 2 && r.count_tf[1] == 0 && r.count_tf[2] == 1 && r.count_tf[3] == 0 && r.count_tf[4] == 1);
   CHECK_NEAR(r.score_tf[0], 0.5, 1e-12);
   CHECK_NEAR(r.score_tf[1], 0.0, 1e-12);
   CHECK_NEAR(r.score_tf[2], 1.0, 1e-12);
   CHECK_NEAR(r.score_tf[3], 0.0, 1e-12);
   CHECK_NEAR(r.score_tf[4], -1.0, 1e-12);
   CHECK_NEAR(r.score, 1.0 / 7.0, 1e-12);
   CHECK(r.control == GBE_CONTROL_CONTESTED);
   CHECK(r.count_tf[0] + r.count_tf[1] + r.count_tf[2] + r.count_tf[3] + r.count_tf[4] == r.event_count);
   // w_d1 = 2: score_tf unchanged (tf weight cancels), aggregate changes:
   // D1 contributions 6 and -2, M5 -2, H1 +1 -> sum 3, abs 11 -> 3/11
   ControlParams p2 = MkParams(); p2.w_d1 = 2.0;
   CControlAnalyzer b; CHECK(b.Init(p2));
   b.OnEvent(MkEvt(T0, GBE_EVT_ATTACK,  GBE_SIDE_BUY,  PERIOD_D1, 3.0, 1), T0);
   b.OnEvent(MkEvt(T0, GBE_EVT_DEFENSE, GBE_SIDE_SELL, PERIOD_D1, 1.0, 2), T0);
   b.OnEvent(MkEvt(T0, GBE_EVT_BREAK,   GBE_SIDE_SELL, PERIOD_M5, 2.0, 3), T0);
   b.OnEvent(MkEvt(T0, GBE_EVT_ATTACK,  GBE_SIDE_BUY,  PERIOD_H1, 1.0, 4), T0);
   b.OnBar(T0);
   CHECK_NEAR(b.Result().score_tf[0], 0.5, 1e-12);
   CHECK_NEAR(b.Result().score, 3.0 / 11.0, 1e-12);
   // w_defense = 3: type weight does NOT cancel: D1 contributions 3 and -3 -> score_tf[D1] = 0
   // sum 3-3-2+1 = -1, abs 9 -> -1/9
   ControlParams p3 = MkParams(); p3.w_defense = 3.0;
   CControlAnalyzer c; CHECK(c.Init(p3));
   c.OnEvent(MkEvt(T0, GBE_EVT_ATTACK,  GBE_SIDE_BUY,  PERIOD_D1, 3.0, 1), T0);
   c.OnEvent(MkEvt(T0, GBE_EVT_DEFENSE, GBE_SIDE_SELL, PERIOD_D1, 1.0, 2), T0);
   c.OnEvent(MkEvt(T0, GBE_EVT_BREAK,   GBE_SIDE_SELL, PERIOD_M5, 2.0, 3), T0);
   c.OnEvent(MkEvt(T0, GBE_EVT_ATTACK,  GBE_SIDE_BUY,  PERIOD_H1, 1.0, 4), T0);
   c.OnBar(T0);
   CHECK_NEAR(c.Result().score_tf[0], 0.0, 1e-12);
   CHECK_NEAR(c.Result().score, -1.0 / 9.0, 1e-12);
}
void TestPerTfEviction()
{
   Print("-- Control: per-timeframe values after eviction");
   ControlParams p = MkParams();
   p.window_bars = 2;
   CControlAnalyzer a; CHECK(a.Init(p));
   // bar 1: D1 BUY
   a.OnEvent(MkEvt(T0, GBE_EVT_ATTACK, GBE_SIDE_BUY, PERIOD_D1, 2.0, 1), T0);
   a.OnBar(T0);
   // bar 2: M5 SELL
   a.OnEvent(MkEvt(T0 + 300, GBE_EVT_ATTACK, GBE_SIDE_SELL, PERIOD_M5, 1.0, 2), T0 + 300);
   a.OnBar(T0 + 300);
   ControlResult r = a.Result();
   CHECK(r.count_tf[0] == 1 && r.count_tf[4] == 1);
   CHECK_NEAR(r.score_tf[0], 1.0, 1e-12);
   CHECK_NEAR(r.score_tf[4], -1.0, 1e-12);
   // bar 3: no events; the bar-1 D1 event leaves, D1 becomes exactly empty
   a.OnBar(T0 + 600);
   r = a.Result();
   CHECK(r.count_tf[0] == 0);
   CHECK(r.score_tf[0] == 0.0);
   CHECK(r.count_tf[4] == 1);
   CHECK_NEAR(r.score_tf[4], -1.0, 1e-12);
   CHECK(r.event_count == 1);
}
void TestIncrementalVsRecompute()
{
   Print("-- Control: incremental == direct recompute (deterministic LCG stream)");
   ControlParams p = MkParams(); p.window_bars = 20;
   ENUM_GBE_EVENT_TYPE types[4] = {GBE_EVT_ATTACK, GBE_EVT_DEFENSE, GBE_EVT_BREAK, GBE_EVT_REJECTION};
   ENUM_TIMEFRAMES tfs[5] = {PERIOD_D1, PERIOD_H4, PERIOD_H1, PERIOD_M15, PERIOD_M5};
   MarketEvent events[300];
   long bars[300];
   long s = 97531;
   for(int i = 0; i < 300; i++)
     {
      s = s * 1103515245 + 12345;
      const int bits = (int)((s >> 16) & 0x7fffffff);
      MarketEvent e = MkEvt(T0 + i * 300,
                            types[bits % 4],
                            ((bits / 4) % 2 == 0) ? GBE_SIDE_BUY : GBE_SIDE_SELL,
                            tfs[(bits / 8) % 5],
                            0.05 + (bits % 1000) * 0.003,
                            (ulong)(i + 1));
      events[i] = e;
      bars[i] = (long)(i + 1);
     }
   CControlAnalyzer inc; CHECK(inc.Init(p));
   bool step_ok = true;
   bool tf_ok = true;
   for(int i = 0; i < 300; i++)
     {
      inc.OnEvent(events[i], events[i].time);
      inc.OnBar(events[i].time);
      const ControlResult ri = inc.Result();
      ControlResult rb;
      if(!CControlAnalyzer::Recompute(p, events, bars, (long)(i + 1), rb)) { step_ok = false; continue; }
      if(MathAbs(ri.score - rb.score) > 1e-9) step_ok = false;
      if(ri.event_count != rb.event_count) step_ok = false;
      if(ri.window_start != rb.window_start) step_ok = false;
      if(ri.first_id != rb.first_id || ri.last_id != rb.last_id) step_ok = false;
      int total = 0;
      for(int k = 0; k < GBE_CONTROL_NTF; k++)
        {
         if(MathAbs(ri.score_tf[k] - rb.score_tf[k]) > 1e-9) tf_ok = false;
         if(ri.count_tf[k] != rb.count_tf[k]) tf_ok = false;
         total += ri.count_tf[k];
        }
      if(total != ri.event_count) tf_ok = false;
     }
   CHECK(step_ok);
   CHECK(tf_ok);
   const ControlResult r_inc = inc.Result();
   ControlResult r_br;
   CHECK(CControlAnalyzer::Recompute(p, events, bars, 300, r_br));
   CHECK_NEAR(r_inc.score, r_br.score, 1e-9);
   CHECK(r_inc.control == r_br.control);
   CHECK(r_inc.event_count == r_br.event_count);
   CHECK(r_br.event_count == 20);
   bool same_ids = (r_inc.ids_count == r_br.ids_count);
   for(int i = 0; i < r_inc.ids_count && same_ids; i++)
      if(r_inc.ids[i] != r_br.ids[i]) same_ids = false;
   CHECK(same_ids);
   ControlResult r_br2;
   CHECK(CControlAnalyzer::Recompute(p, events, bars, 300, r_br2));
   CHECK(r_br2.score == r_br.score && r_br2.control == r_br.control);
}
void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   TestParams();
   TestSingleEvent();
   TestOpposedAndEmpty();
   TestEviction();
   TestGapWeekend();
   TestLateEvent();
   TestWeights();
   TestIgnoredAndZero();
   TestOverflow();
   TestHysteresis();
   TestIds();
   TestIdsBeyondLimit();
   TestPerTimeframe();
   TestPerTfEviction();
   TestIncrementalVsRecompute();
   GBE_Summary();
}