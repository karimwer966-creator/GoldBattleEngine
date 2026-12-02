#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Intelligence/StoryEngine.mqh"
#include "../Intelligence/ControlAnalyzer.mqh"
#include "../Intelligence/DecisionEngine.mqh"
#include "TestFramework.mqh"

// All numbers below are test data. They verify the Decision mechanism only.
// No value here is a trading threshold, a recommendation or a calibrated number.

const datetime TD0 = D'2025.01.06 00:00';
ulong g_dec_id = 1;

MarketEvent MkDecEvent(const ENUM_GBE_EVENT_TYPE type, const ENUM_TIMEFRAMES tf,
                       const ENUM_GBE_SIDE side, const double price, const datetime t)
{
   MarketEvent e;
   e.Reset();
   e.id = g_dec_id++;
   e.time = t;
   e.tf = tf;
   e.price = price;
   e.type = type;
   e.side = side;
   e.strength = (side == GBE_SIDE_NONE) ? 0.0 : 1.0;
   e.source = GBE_SRC_BATTLE;
   return e;
}

MarketEvent DAtk(const datetime t, const ENUM_TIMEFRAMES tf = PERIOD_H1, const double price = 100.0)
{ return MkDecEvent(GBE_EVT_ATTACK, tf, GBE_SIDE_BUY, price, t); }
MarketEvent DBrk(const datetime t, const ENUM_TIMEFRAMES tf = PERIOD_H1, const double price = 100.0)
{ return MkDecEvent(GBE_EVT_BREAK, tf, GBE_SIDE_BUY, price, t); }

bool MkStoryEng(CStoryEngine &s, const int cap = 8)
{
   StoryParams p;
   p.capacity = cap;
   return s.Init(p);
}

bool MkDecEng(CDecisionEngine &d, const bool enabled, const ENUM_GBE_DEC_POLICY broken,
              const ENUM_GBE_DEC_POLICY unbroken, const bool require_control = false,
              const int min_events = 1, const int max_cand = 1, const int cooldown = 0,
              const ENUM_GBE_DEC_ALLOWED_DIR allowed = GBE_DEC_ALLOW_BOTH,
              const bool coherence = false)
{
   DecisionParams p;
   p.Reset();
   p.enabled = enabled;
   p.broken_policy = broken;
   p.unbroken_policy = unbroken;
   p.require_control = require_control;
   p.min_story_events = min_events;
   p.max_candidates = max_cand;
   p.cooldown_bars = cooldown;
   p.allowed = allowed;                 // v2 (default BOTH = v1)
   p.require_coherence = coherence;     // v2 (default false = v1)
   return d.Init(p);
}

// Generic event builder: the story kind is derived from (type, side):
//   ATTACK/BREAK   + side BUY  -> RESISTANCE      ATTACK/BREAK   + side SELL -> SUPPORT
//   DEFENSE/REJECT + side BUY  -> SUPPORT         DEFENSE/REJECT + side SELL -> RESISTANCE
MarketEvent MEv(const ENUM_GBE_EVENT_TYPE type, const ENUM_GBE_SIDE side, const datetime t,
                const ENUM_TIMEFRAMES tf = PERIOD_H1, const double price = 100.0)
{
   return MkDecEvent(type, tf, side, price, t);
}

ControlResult MkCtrl(const ENUM_GBE_CONTROL c, const double score)
{
   ControlResult r;
   r.Reset();
   r.control = c;
   r.score = score;
   return r;
}

// ---------------- 1. inert by default ----------------
void TestDecisionInert()
{
   Print("-- Decision: inert defaults, params");

   CStoryEngine s;
   CHECK(MkStoryEng(s));
   MarketEvent e = DAtk(TD0 + 300);
   CHECK(s.OnEvent(e));
   ControlResult c = MkCtrl(GBE_CONTROL_BUYERS, 0.5);

   CDecisionEngine d;
   DecisionParams p;
   p.Reset();
   CHECK(!d.Init(p));                                  // min_events 0 -> invalid
   p.min_story_events = 1;
   p.max_candidates = 1;
   CHECK(d.Init(p));                                   // enabled=false, both NO_SIGNAL

   d.OnBar(TD0 + 300, s, c);
   DecisionResult r = d.Result();
   CHECK(!r.has_setup);
   CHECK(r.decision == GBE_WATCH);
   CHECK(r.reason == GBE_DEC_R_DISABLED);
   CHECK(d.Setups() == 0 && d.Buys() == 0 && d.Sells() == 0 && d.Bars() == 1);

   CDecisionEngine d2;
   CHECK(MkDecEng(d2, true, GBE_DEC_NO_SIGNAL, GBE_DEC_NO_SIGNAL));
   d2.OnBar(TD0 + 300, s, c);
   r = d2.Result();
   CHECK(!r.has_setup && r.reason == GBE_DEC_R_NO_POLICY);
   CHECK(d2.Setups() == 0);
   CHECK(d2.ReasonCount(GBE_DEC_R_NO_POLICY) == 1);

   // Enabled with a policy but no story at all.
   CStoryEngine empty;
   CHECK(MkStoryEng(empty));
   CDecisionEngine d3;
   CHECK(MkDecEng(d3, true, GBE_DEC_BUY, GBE_DEC_SELL));
   d3.OnBar(TD0 + 300, empty, c);
   r = d3.Result();
   CHECK(!r.has_setup && r.reason == GBE_DEC_R_NO_STORY);
   CHECK(d3.ReasonCount(GBE_DEC_R_NO_STORY) == 1);

   // Invalid parameter combinations are refused.
   CDecisionEngine bad;
   CHECK(!MkDecEng(bad, true, GBE_DEC_BUY, GBE_DEC_SELL, false, 0, 1, 0));   // min_events 0
   CHECK(!MkDecEng(bad, true, GBE_DEC_BUY, GBE_DEC_SELL, false, 1, -1, 0));  // max_candidates < 0
   CHECK(!MkDecEng(bad, true, GBE_DEC_BUY, GBE_DEC_SELL, false, 1, 1, -1));  // cooldown < 0
}

// ---------------- 2. policy mapping, no fallback ----------------
void TestDecisionPolicyMapping()
{
   Print("-- Decision: direction comes only from the policy input");

   // Broken story + broken_policy = BUY -> BUY
   {
      CStoryEngine s;
      CHECK(MkStoryEng(s));
      MarketEvent e = DAtk(TD0 + 300);
      CHECK(s.OnEvent(e));
      e = DBrk(TD0 + 600);
      CHECK(s.OnEvent(e));
      ControlResult c = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);

      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_SELL));
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(r.has_setup);
      CHECK(r.decision == GBE_BUY);
      CHECK(r.reason == GBE_DEC_R_POLICY_BROKEN);
      CHECK(r.story_broken);
      CHECK(r.story_events == 2 && r.story_breaks == 1);
      CHECK(r.tf == PERIOD_H1 && r.kind == GBE_LEVEL_RESISTANCE);
      CHECK_NEAR(r.price, 100.0, 1e-12);
      CHECK(r.bar_time == TD0 + 600);
      CHECK(d.Setups() == 1 && d.Buys() == 1 && d.Sells() == 0);
   }
   // Unbroken story + unbroken_policy = SELL -> SELL
   {
      CStoryEngine s;
      CHECK(MkStoryEng(s));
      MarketEvent e = DAtk(TD0 + 300, PERIOD_M15, 101.0);
      CHECK(s.OnEvent(e));
      ControlResult c = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);

      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_SELL));
      d.OnBar(TD0 + 300, s, c);
      DecisionResult r = d.Result();
      CHECK(r.has_setup && r.decision == GBE_SELL);
      CHECK(r.reason == GBE_DEC_R_POLICY_UNBROKEN);
      CHECK(!r.story_broken);
      CHECK(d.Sells() == 1);
   }
   // NO_SIGNAL for the matching state: no fallback to the other policy.
   {
      CStoryEngine s;
      CHECK(MkStoryEng(s));
      MarketEvent e = DAtk(TD0 + 300);
      CHECK(s.OnEvent(e));
      e = DBrk(TD0 + 600);
      CHECK(s.OnEvent(e));
      ControlResult c = MkCtrl(GBE_CONTROL_BUYERS, 0.5);

      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_NO_SIGNAL, GBE_DEC_SELL));   // broken -> nothing
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(!r.has_setup && r.decision == GBE_WATCH);
      CHECK(r.reason == GBE_DEC_R_POLICY_BROKEN);
      CHECK(d.Setups() == 0);
      CHECK(d.ReasonCount(GBE_DEC_R_POLICY_BROKEN) == 1);
      CHECK(d.ReasonCount(GBE_DEC_R_POLICY_UNBROKEN) == 0);
   }
}

// ---------------- 3. ranking is total and slot-order free ----------------
void TestDecisionRanking()
{
   Print("-- Decision: ranking by last_time, tf, kind, price");

   // Build the same four stories in two different insertion orders.
   // A: H1  res 100 @+300   B: M15 res 101 @+600
   // C: M15 sup 99  @+600   D: H4  res 102 @+600
   for(int order = 0; order < 2; order++)
   {
      CStoryEngine s;
      CHECK(MkStoryEng(s, 8));
      MarketEvent a = DAtk(TD0 + 300, PERIOD_H1,  100.0);
      MarketEvent b = DAtk(TD0 + 600, PERIOD_M15, 101.0);
      MarketEvent c = MkDecEvent(GBE_EVT_ATTACK, PERIOD_M15, GBE_SIDE_SELL, 99.0, TD0 + 600);
      MarketEvent dd = DAtk(TD0 + 600, PERIOD_H4, 102.0);
      if(order == 0)
      {
         CHECK(s.OnEvent(a));
         CHECK(s.OnEvent(b));
         CHECK(s.OnEvent(c));
         CHECK(s.OnEvent(dd));
      }
      else
      {
         CHECK(s.OnEvent(dd));
         CHECK(s.OnEvent(c));
         CHECK(s.OnEvent(b));
         CHECK(s.OnEvent(a));
      }
      ControlResult cr = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_SELL));
      d.OnBar(TD0 + 600, s, cr);
      DecisionResult r = d.Result();
      CHECK(r.has_setup);
      // newest last_time (600) -> lowest tf index (H4) -> D wins
      CHECK(r.tf == PERIOD_H4);
      CHECK(r.kind == GBE_LEVEL_RESISTANCE);
      CHECK_NEAR(r.price, 102.0, 1e-12);
      CHECK(r.story_events == 1);
   }

   // Same time and same tf: resistance before support.
   {
      CStoryEngine s;
      CHECK(MkStoryEng(s, 8));
      MarketEvent sup = MkDecEvent(GBE_EVT_ATTACK, PERIOD_M15, GBE_SIDE_SELL, 99.0, TD0 + 600);
      MarketEvent res = DAtk(TD0 + 600, PERIOD_M15, 101.0);
      CHECK(s.OnEvent(sup));
      CHECK(s.OnEvent(res));
      ControlResult c = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_SELL));
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(r.has_setup && r.kind == GBE_LEVEL_RESISTANCE);
      CHECK_NEAR(r.price, 101.0, 1e-12);
   }
   // Same time, tf and kind: the lower price wins.
   {
      CStoryEngine s;
      CHECK(MkStoryEng(s, 8));
      MarketEvent hi = DAtk(TD0 + 600, PERIOD_H1, 105.0);
      MarketEvent lo = DAtk(TD0 + 600, PERIOD_H1, 101.0);
      CHECK(s.OnEvent(hi));
      CHECK(s.OnEvent(lo));
      ControlResult c = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_SELL));
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(r.has_setup);
      CHECK_NEAR(r.price, 101.0, 1e-12);
   }
}

// ---------------- 4. filters, each with its own reason ----------------
void TestDecisionFilters()
{
   Print("-- Decision: min events, control veto, cooldown, mute");

   // min_story_events
   {
      CStoryEngine s;
      CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(DAtk(TD0 + 300)));
      CHECK(s.OnEvent(DAtk(TD0 + 600)));
      ControlResult c = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);

      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_SELL, false, 3));
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(!r.has_setup && r.reason == GBE_DEC_R_STORY_TOO_YOUNG);

      CDecisionEngine d2;
      CHECK(MkDecEng(d2, true, GBE_DEC_BUY, GBE_DEC_SELL, false, 2));
      d2.OnBar(TD0 + 600, s, c);
      DecisionResult r2 = d2.Result();
      CHECK(r2.has_setup);
   }
   // Control veto: agree, disagree, contested
   {
      CStoryEngine s;
      CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(DAtk(TD0 + 300)));
      CHECK(s.OnEvent(DBrk(TD0 + 600)));
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_SELL, true));   // require_control

      ControlResult dis = MkCtrl(GBE_CONTROL_SELLERS, -0.5);
      d.OnBar(TD0 + 600, s, dis);
      DecisionResult r = d.Result();
      CHECK(!r.has_setup && r.reason == GBE_DEC_R_CONTROL_CONFLICT);
      CHECK(r.control == GBE_CONTROL_SELLERS);            // copied, not used as a threshold
      CHECK_NEAR(r.control_score, -0.5, 1e-12);

      ControlResult con = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);
      d.OnBar(TD0 + 600, s, con);
      DecisionResult rc2 = d.Result();
      CHECK(!rc2.has_setup && rc2.reason == GBE_DEC_R_CONTROL_CONFLICT);

      ControlResult agr = MkCtrl(GBE_CONTROL_BUYERS, 0.5);
      d.OnBar(TD0 + 600, s, agr);
      DecisionResult ra2 = d.Result();
      CHECK(ra2.has_setup && ra2.decision == GBE_BUY);
      CHECK(d.Setups() == 1);
   }
   // Cooldown: 3 bars between setups
   {
      CStoryEngine s;
      CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(DAtk(TD0 + 300)));
      CHECK(s.OnEvent(DBrk(TD0 + 600)));
      ControlResult c = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_SELL, false, 1, 1, 3));

      d.OnBar(TD0 + 600, s, c);            // bar 0: setup
      DecisionResult r0 = d.Result();
      CHECK(r0.has_setup);
      CHECK(s.OnEvent(DAtk(TD0 + 900, PERIOD_H1, 101.0))); // a distinct active setup
      d.OnBar(TD0 + 900, s, c);            // bar 1: inside cooldown
      DecisionResult r = d.Result();
      CHECK(!r.has_setup && r.reason == GBE_DEC_R_COOLDOWN);
      d.OnBar(TD0 + 1200, s, c);           // bar 2: inside cooldown
      DecisionResult r2 = d.Result();
      CHECK(!r2.has_setup && r2.reason == GBE_DEC_R_COOLDOWN);
      d.OnBar(TD0 + 1500, s, c);           // bar 3: allowed again
      DecisionResult r3 = d.Result();
      CHECK(r3.has_setup);
      CHECK(d.Setups() == 2);
      CHECK(d.ReasonCount(GBE_DEC_R_COOLDOWN) == 2);
   }
   // Mute: max_candidates = 0 is valid and reports nothing
   {
      CStoryEngine s;
      CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(DAtk(TD0 + 300)));
      CHECK(s.OnEvent(DBrk(TD0 + 600)));
      ControlResult c = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_SELL, false, 1, 0));   // mute
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(!r.has_setup && r.reason == GBE_DEC_R_CAPACITY);
      CHECK(d.Setups() == 0);
   }
}

// ---------------- 5. stable setup identity and repeated M5 bars ----------------
void TestDecisionSetupIdentity()
{
   Print("-- Decision: one emission per active story state; explicit story identity");
   CStoryEngine s;
   CHECK(MkStoryEng(s));
   CHECK(s.OnEvent(DAtk(TD0 + 300)));
   StoryBattle story_before;
   story_before.Reset();
   CHECK(s.At(0, story_before));

   ControlResult c = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);
   CDecisionEngine d;
   CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_SELL, false, 1, 1, 0));
   d.OnBar(TD0 + 600, s, c);
   DecisionResult first = d.Result();
   CHECK(first.has_setup && first.decision == GBE_SELL);
   CHECK(first.story_first_id == story_before.first_id);
   CHECK(first.story_last_id == story_before.last_id);

   d.OnBar(TD0 + 900, s, c); // identical active story, next M5 bar
   DecisionResult repeated = d.Result();
   CHECK(!repeated.has_setup && repeated.reason == GBE_DEC_R_DUPLICATE_SETUP);
   CHECK(d.Setups() == 1 && d.Sells() == 1);

   CHECK(s.OnEvent(DBrk(TD0 + 1200))); // a different state of the same story may emit once
   d.OnBar(TD0 + 1200, s, c);
   DecisionResult broken = d.Result();
   CHECK(broken.has_setup && broken.decision == GBE_BUY && broken.story_broken);
   d.OnBar(TD0 + 1500, s, c);
   CHECK(!d.Result().has_setup && d.Result().reason == GBE_DEC_R_DUPLICATE_SETUP);
   CHECK(d.Setups() == 2);
}

// ---------------- 6. evidence ----------------
void TestDecisionEvidence()
{
   Print("-- Decision: cited evidence ids");

   CStoryEngine s;
   CHECK(MkStoryEng(s));
   CHECK(s.OnEvent(DAtk(TD0 + 300)));          // story ids 1..
   CHECK(s.OnEvent(DAtk(TD0 + 600)));
   CHECK(s.OnEvent(DBrk(TD0 + 900)));
   StoryBattle sb;
   sb.Reset();
   CHECK(s.At(0, sb));
   CHECK(sb.first_id > 0 && sb.last_id > sb.first_id);

   ControlResult c = MkCtrl(GBE_CONTROL_BUYERS, 0.25);
   c.event_count = 3;
   c.ids_count = 3;
   c.ids[0] = 9001; c.ids[1] = 9002; c.ids[2] = 9003;

   CDecisionEngine d;
   CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_SELL));
   d.OnBar(TD0 + 900, s, c);
   DecisionResult r = d.Result();
   CHECK(r.has_setup);
   CHECK(r.evidence_count == 5);                       // 2 story ids + 3 control ids
   CHECK(r.evidence[0] == sb.first_id);                // ascending order
   for(int i = 1; i < r.evidence_count; i++)
      CHECK(r.evidence[i] > r.evidence[i - 1]);
   CHECK(r.evidence[r.evidence_count - 1] == 9003);

   // Duplicates are dropped.
   ControlResult c2 = MkCtrl(GBE_CONTROL_BUYERS, 0.25);
   c2.ids_count = 2;
   c2.ids[0] = sb.last_id;
   c2.ids[1] = sb.first_id;
   CDecisionEngine d2;
   CHECK(MkDecEng(d2, true, GBE_DEC_BUY, GBE_DEC_SELL));
   d2.OnBar(TD0 + 900, s, c2);
   DecisionResult r2 = d2.Result();
   CHECK(r2.evidence_count == 2);                      // both already cited by the story

   // Control with no ids: only the story's two ids.
   ControlResult c3 = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);
   CDecisionEngine d3;
   CHECK(MkDecEng(d3, true, GBE_DEC_BUY, GBE_DEC_SELL));
   d3.OnBar(TD0 + 900, s, c3);
   DecisionResult r3 = d3.Result();
   CHECK(r3.evidence_count == 2);

   // Cap at GBE_DEC_EVIDENCE with a full Control window.
   ControlResult c4 = MkCtrl(GBE_CONTROL_BUYERS, 0.25);
   c4.ids_count = GBE_CONTROL_MAX_IDS;
   for(int k = 0; k < GBE_CONTROL_MAX_IDS; k++) c4.ids[k] = 5000 + k;
   CDecisionEngine d4;
   CHECK(MkDecEng(d4, true, GBE_DEC_BUY, GBE_DEC_SELL));
   d4.OnBar(TD0 + 900, s, c4);
   DecisionResult r4 = d4.Result();
   CHECK(r4.evidence_count == GBE_DEC_EVIDENCE);
   CHECK(r4.evidence[0] == sb.first_id);                // the story's own ids survive
   CHECK(r4.evidence[1] == sb.last_id);
}

// ---------------- 6. determinism and invariants ----------------
void TestDecisionDeterminism()
{
   Print("-- Decision: same sequence twice -> same decisions");

   CStoryEngine s1, s2;
   CHECK(MkStoryEng(s1, 8));
   CHECK(MkStoryEng(s2, 8));
   CDecisionEngine d1, d2;
   CHECK(MkDecEng(d1, true, GBE_DEC_BUY, GBE_DEC_SELL));
   CHECK(MkDecEng(d2, true, GBE_DEC_BUY, GBE_DEC_SELL));

   const int bars = 2000;
   double prices[3];
   prices[0] = 100.0; prices[1] = 100.5; prices[2] = 101.0;

   for(int i = 0; i < bars; i++)
   {
      const datetime t = TD0 + i * 300;
      const double px = prices[i % 3];
      MarketEvent e = DAtk(t, PERIOD_H1, px);
      CHECK(s1.OnEvent(e));
      CHECK(s2.OnEvent(e));
      if((i % 4) == 3)                       // every fourth bar the level breaks
      {
         MarketEvent b = DBrk(t, PERIOD_H1, px);
         CHECK(s1.OnEvent(b));
         CHECK(s2.OnEvent(b));
      }
      ControlResult c = MkCtrl(((i / 50) % 3 == 0) ? GBE_CONTROL_BUYERS : GBE_CONTROL_CONTESTED, 0.3);
      d1.OnBar(t, s1, c);
      d2.OnBar(t, s2, c);
   }

   CHECK(d1.Setups() > 0);                   // the walk exercised the setup path
   CHECK(d1.Setups() == d2.Setups());
   CHECK(d1.Fp() == d2.Fp());
   CHECK(d1.Setups() == d2.Setups() && d1.Buys() == d2.Buys() && d1.Sells() == d2.Sells());
   CHECK(d1.Bars() == bars && d2.Bars() == bars);
   CHECK(d1.Setups() == d1.Buys() + d1.Sells());

   // Reset returns the layer to its fresh basis.
   const ulong before = d1.Fp();
   d1.Reset();
   CHECK(d1.Bars() == 0 && d1.Setups() == 0 && d1.Buys() == 0 && d1.Sells() == 0);
   CHECK(d1.ReasonCount(GBE_DEC_R_POLICY_BROKEN) == 0);
   CDecisionEngine fresh;
   CHECK(MkDecEng(fresh, true, GBE_DEC_BUY, GBE_DEC_SELL));
   CHECK(d1.Fp() == fresh.Fp());
   CHECK(d1.Fp() != before);

   PrintFormat("   walk: bars=%I64d setups=%I64d buy=%I64d sell=%I64d | cooldown=%I64d too_young=%I64d no_story=%I64d",
               d2.Bars(), d2.Setups(), d2.Buys(), d2.Sells(),
               d2.ReasonCount(GBE_DEC_R_COOLDOWN), d2.ReasonCount(GBE_DEC_R_STORY_TOO_YOUNG),
               d2.ReasonCount(GBE_DEC_R_NO_STORY));
}

// ---------------- 7. v2: structural coherence ----------------
void TestDecisionCoherence()
{
   Print("-- Decision v2: a policy may not contradict the level's geometry");

   // (a) resistance broken + policy BUY + coherence ON -> BUY (coherent)
   {
      CStoryEngine s; CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(MEv(GBE_EVT_ATTACK, GBE_SIDE_BUY, TD0 + 300)));   // RESISTANCE
      CHECK(s.OnEvent(MEv(GBE_EVT_BREAK,  GBE_SIDE_BUY, TD0 + 600)));   // broken
      ControlResult c = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_BUY, false, 1, 1, 0, GBE_DEC_ALLOW_BOTH, true));
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(r.has_setup && r.decision == GBE_BUY);
      CHECK(r.reason == GBE_DEC_R_POLICY_BROKEN);
      CHECK(r.kind == GBE_LEVEL_RESISTANCE && r.story_broken);
      CHECK(r.structural_dir == 1);                                    // bullish geometry
      CHECK(d.Buys() == 1);
   }
   // (b) support held (attack SELL + defence BUY) + policy BUY + coherence ON -> BUY
   {
      CStoryEngine s; CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(MEv(GBE_EVT_ATTACK,  GBE_SIDE_SELL, TD0 + 300)));  // SUPPORT
      CHECK(s.OnEvent(MEv(GBE_EVT_DEFENSE, GBE_SIDE_BUY,  TD0 + 600)));  // held
      ControlResult c = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_BUY, false, 1, 1, 0, GBE_DEC_ALLOW_BOTH, true));
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(r.has_setup && r.decision == GBE_BUY);
      CHECK(r.reason == GBE_DEC_R_POLICY_UNBROKEN);
      CHECK(r.kind == GBE_LEVEL_SUPPORT && !r.story_broken);
      CHECK(r.story_defenses == 1);
      CHECK(r.structural_dir == 1);                                    // bullish geometry
   }
   // (c) support BROKEN + policy BUY + coherence ON -> INCOHERENT (no candidate)
   {
      CStoryEngine s; CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(MEv(GBE_EVT_ATTACK, GBE_SIDE_SELL, TD0 + 300)));  // SUPPORT
      CHECK(s.OnEvent(MEv(GBE_EVT_BREAK,  GBE_SIDE_SELL, TD0 + 600)));  // broken
      ControlResult c = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_BUY, false, 1, 1, 0, GBE_DEC_ALLOW_BOTH, true));
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(!r.has_setup && r.decision == GBE_WATCH);
      CHECK(r.reason == GBE_DEC_R_INCOHERENT);
      CHECK(r.structural_dir == -1);                                   // bearish geometry
      CHECK(d.Setups() == 0 && d.Buys() == 0 && d.Sells() == 0);
      CHECK(d.ReasonCount(GBE_DEC_R_INCOHERENT) == 1);
   }
   // (d) resistance HELD + policy BUY + coherence ON -> INCOHERENT
   {
      CStoryEngine s; CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(MEv(GBE_EVT_ATTACK,  GBE_SIDE_BUY,  TD0 + 300)));  // RESISTANCE
      CHECK(s.OnEvent(MEv(GBE_EVT_DEFENSE, GBE_SIDE_SELL, TD0 + 600)));  // held
      ControlResult c = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_BUY, false, 1, 1, 0, GBE_DEC_ALLOW_BOTH, true));
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(!r.has_setup && r.reason == GBE_DEC_R_INCOHERENT);
      CHECK(r.kind == GBE_LEVEL_RESISTANCE && !r.story_broken && r.structural_dir == -1);
   }
   // (e) coherence OFF = v1: the same support break becomes BUY again (the defect
   //     the gate exists to prevent, reproduced on purpose as a control case)
   {
      CStoryEngine s; CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(MEv(GBE_EVT_ATTACK, GBE_SIDE_SELL, TD0 + 300)));
      CHECK(s.OnEvent(MEv(GBE_EVT_BREAK,  GBE_SIDE_SELL, TD0 + 600)));
      ControlResult c = MkCtrl(GBE_CONTROL_CONTESTED, 0.0);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_BUY, false, 1, 1, 0, GBE_DEC_ALLOW_BOTH, false));
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(r.has_setup && r.decision == GBE_BUY);        // v1 behaviour, by explicit request
      CHECK(r.structural_dir == -1);                      // the contradiction is still reported
   }
}

// ---------------- 8. v2: allowed-direction filter ----------------
void TestDecisionAllowedDirection()
{
   Print("-- Decision v2: a disallowed direction never reaches Risk");

   // BUY_ONLY + SELL policies: the candidate is coherent but blocked, with its own reason
   {
      CStoryEngine s; CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(MEv(GBE_EVT_ATTACK, GBE_SIDE_SELL, TD0 + 300)));  // SUPPORT
      CHECK(s.OnEvent(MEv(GBE_EVT_BREAK,  GBE_SIDE_SELL, TD0 + 600)));  // broken -> bearish
      ControlResult c = MkCtrl(GBE_CONTROL_SELLERS, -0.5);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_SELL, GBE_DEC_SELL, false, 1, 1, 0, GBE_DEC_ALLOW_BUY_ONLY, true));
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(!r.has_setup && r.decision == GBE_WATCH);
      CHECK(r.reason == GBE_DEC_R_DIRECTION_BLOCKED);
      CHECK(d.Sells() == 0 && d.Setups() == 0);
      CHECK(d.ReasonCount(GBE_DEC_R_DIRECTION_BLOCKED) == 1);
   }
   // The same story with BOTH allowed -> SELL (the filter is what changed)
   {
      CStoryEngine s; CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(MEv(GBE_EVT_ATTACK, GBE_SIDE_SELL, TD0 + 300)));
      CHECK(s.OnEvent(MEv(GBE_EVT_BREAK,  GBE_SIDE_SELL, TD0 + 600)));
      ControlResult c = MkCtrl(GBE_CONTROL_SELLERS, -0.5);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_SELL, GBE_DEC_SELL, false, 1, 1, 0, GBE_DEC_ALLOW_BOTH, true));
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(r.has_setup && r.decision == GBE_SELL);
      CHECK(r.reason == GBE_DEC_R_POLICY_BROKEN);
      CHECK(d.Sells() == 1);
   }
   // SELL_ONLY blocks a BUY candidate
   {
      CStoryEngine s; CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(MEv(GBE_EVT_ATTACK, GBE_SIDE_BUY, TD0 + 300)));
      CHECK(s.OnEvent(MEv(GBE_EVT_BREAK,  GBE_SIDE_BUY, TD0 + 600)));
      ControlResult c = MkCtrl(GBE_CONTROL_BUYERS, 0.5);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_BUY, false, 1, 1, 0, GBE_DEC_ALLOW_SELL_ONLY, true));
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(!r.has_setup && r.reason == GBE_DEC_R_DIRECTION_BLOCKED);
      CHECK(d.Buys() == 0);
   }
   // BUY_ONLY lets the confirmed BUY through
   {
      CStoryEngine s; CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(MEv(GBE_EVT_ATTACK, GBE_SIDE_BUY, TD0 + 300)));
      CHECK(s.OnEvent(MEv(GBE_EVT_BREAK,  GBE_SIDE_BUY, TD0 + 600)));
      ControlResult c = MkCtrl(GBE_CONTROL_BUYERS, 0.5);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_BUY, false, 1, 1, 0, GBE_DEC_ALLOW_BUY_ONLY, true));
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(r.has_setup && r.decision == GBE_BUY);
      CHECK(r.reason == GBE_DEC_R_POLICY_BROKEN);
   }
}

// ---------------- 9. v2: the BUY-only family matrix ----------------
void TestDecisionBuyOnlyMatrix()
{
   Print("-- Decision v2: only the two bullish shapes survive BUY_ONLY + coherence");

   // shape 1: resistance broken
   {
      CStoryEngine s; CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(MEv(GBE_EVT_ATTACK, GBE_SIDE_BUY, TD0 + 300)));
      CHECK(s.OnEvent(MEv(GBE_EVT_BREAK,  GBE_SIDE_BUY, TD0 + 600)));
      ControlResult c = MkCtrl(GBE_CONTROL_BUYERS, 0.5);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_BUY, false, 1, 1, 0, GBE_DEC_ALLOW_BUY_ONLY, true));
      d.OnBar(TD0 + 600, s, c);
      CHECK(d.Result().decision == GBE_BUY && d.Result().has_setup);
   }
   // shape 2: support held
   {
      CStoryEngine s; CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(MEv(GBE_EVT_ATTACK,  GBE_SIDE_SELL, TD0 + 300)));
      CHECK(s.OnEvent(MEv(GBE_EVT_REJECTION, GBE_SIDE_BUY, TD0 + 600)));
      ControlResult c = MkCtrl(GBE_CONTROL_BUYERS, 0.5);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_BUY, false, 1, 1, 0, GBE_DEC_ALLOW_BUY_ONLY, true));
      d.OnBar(TD0 + 600, s, c);
      DecisionResult r = d.Result();
      CHECK(r.has_setup && r.decision == GBE_BUY);
      CHECK(r.kind == GBE_LEVEL_SUPPORT && !r.story_broken);
      CHECK(r.story_rejections == 1);
   }
   // shape 3: support broken -> blocked (never a BUY)
   {
      CStoryEngine s; CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(MEv(GBE_EVT_ATTACK, GBE_SIDE_SELL, TD0 + 300)));
      CHECK(s.OnEvent(MEv(GBE_EVT_BREAK,  GBE_SIDE_SELL, TD0 + 600)));
      ControlResult c = MkCtrl(GBE_CONTROL_SELLERS, -0.5);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_BUY, false, 1, 1, 0, GBE_DEC_ALLOW_BUY_ONLY, true));
      d.OnBar(TD0 + 600, s, c);
      CHECK(!d.Result().has_setup && d.Result().reason == GBE_DEC_R_INCOHERENT);
      CHECK(d.Buys() == 0);
   }
   // shape 4: resistance held -> blocked (never a BUY)
   {
      CStoryEngine s; CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(MEv(GBE_EVT_ATTACK,  GBE_SIDE_BUY,  TD0 + 300)));
      CHECK(s.OnEvent(MEv(GBE_EVT_DEFENSE, GBE_SIDE_SELL, TD0 + 600)));
      ControlResult c = MkCtrl(GBE_CONTROL_SELLERS, -0.5);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_BUY, false, 1, 1, 0, GBE_DEC_ALLOW_BUY_ONLY, true));
      d.OnBar(TD0 + 600, s, c);
      CHECK(!d.Result().has_setup && d.Result().reason == GBE_DEC_R_INCOHERENT);
      CHECK(d.Buys() == 0);
   }
   // control veto still applies to the surviving BUY when the owner asks for it
   {
      CStoryEngine s; CHECK(MkStoryEng(s));
      CHECK(s.OnEvent(MEv(GBE_EVT_ATTACK, GBE_SIDE_BUY, TD0 + 300)));
      CHECK(s.OnEvent(MEv(GBE_EVT_BREAK,  GBE_SIDE_BUY, TD0 + 600)));
      ControlResult c = MkCtrl(GBE_CONTROL_SELLERS, -0.5);
      CDecisionEngine d;
      CHECK(MkDecEng(d, true, GBE_DEC_BUY, GBE_DEC_BUY, true, 1, 1, 0, GBE_DEC_ALLOW_BUY_ONLY, true));
      d.OnBar(TD0 + 600, s, c);
      CHECK(!d.Result().has_setup && d.Result().reason == GBE_DEC_R_CONTROL_CONFLICT);
   }
}

void OnStart()
{
   g_tests_run = 0;
   g_tests_failed = 0;
   TestDecisionInert();
   TestDecisionPolicyMapping();
   TestDecisionRanking();
   TestDecisionFilters();
   TestDecisionSetupIdentity();
   TestDecisionEvidence();
   TestDecisionDeterminism();
   TestDecisionCoherence();
   TestDecisionAllowedDirection();
   TestDecisionBuyOnlyMatrix();
   GBE_Summary();
}
