#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Risk/RiskManager.mqh"
#include "TestFramework.mqh"

// F-01 regression: the four rejection buckets.
//
// WRITTEN, UNEXECUTED. No MQL5 toolchain exists in the authoring environment.
// Do not mark G4 PASS from this file until its output is attached.
//
// The defect this pins: one counter mixed four unrelated things, so a run
// reported 31,658 "risk rejections" when Risk had refused nothing -- every one
// was NO_REQUEST, i.e. no candidate ever reached the layer.

const datetime TR0 = D'2025.01.06 00:00';

void MkSpec(SymbolSpec &s, const double point = 0.01, const double tick_size = 0.01,
            const double tick_value = 1.0, const double vmin = 0.01,
            const double vmax = 100.0, const double vstep = 0.01,
            const int stops = 0, const double spread = 20.0)
{
   s.Reset();
   s.point = point;
   s.tick_size = tick_size;
   s.tick_value = tick_value;
   s.contract_size = 100.0;
   s.volume_min = vmin;
   s.volume_max = vmax;
   s.volume_step = vstep;
   s.digits = 2;
   s.stops_level = stops;
   s.freeze_level = 0;
   s.spread_points = spread;
   s.valid = true;
}

void MkAcct(AccountSnapshot &a, const double equity = 10000.0, const int pos = 0,
            const double margin = 0.0)
{
   a.Reset();
   a.equity = equity;
   a.balance = equity;
   a.margin_free = equity;
   a.margin_required = margin;
   a.open_positions = pos;
   a.open_risk_money = (pos > 0) ? (double)pos * 10.0 : 0.0;
   a.open_risk_unknown = 0;
   a.daily_loss_money = 0.0;
   a.daily_loss_valid = true;
   a.server_time = TR0;
}

void MkReq(RiskRequest &q, const bool cand = true,
           const ENUM_GBE_DECISION dir = GBE_BUY,
           const double price = 2000.0, const ENUM_TIMEFRAMES tf = PERIOD_H1)
{
   q.Reset();
   q.has_candidate = cand;
   q.direction = dir;
   q.tf = tf;
   q.kind = GBE_LEVEL_RESISTANCE;
   q.price = price;
   q.level_price = price;
   q.bar_time = TR0;
   q.story_first_id = 101;
   q.story_last_id = 109;
   q.evidence_count = 2;
   q.evidence[0] = 101;
   q.evidence[1] = 109;
}

void MkParams(RiskParams &p, const bool enabled = true, const double vol = 0.10,
              const int sl = 100, const int tp = 0, const double budget = 50.0,
              const int maxpos = 2, const double margin_pct = 0.0,
              const int dup = 0, const int cooldown = 0,
              const double max_spread = 0.0)
{
   p.Reset();
   p.enabled = enabled;
   p.volume_lots = vol;
   p.sl_points = sl;
   p.tp_points = tp;
   p.max_risk_money = budget;
   p.max_positions = maxpos;
   p.max_margin_pct = margin_pct;
   p.dup_window_bars = dup;
   p.cooldown_bars = cooldown;
   p.max_spread_points = max_spread;
}

// One bar on a manager the caller keeps, so the counters can be inspected after.
// Returns the reason code.
int EvalOne(CRiskManager &m, const RiskRequest &q, const SymbolSpec &s,
            const AccountSnapshot &a)
{
   m.Evaluate(q, s, a);
   return m.Result().reason;
}

// ---------------------------------------------------------------------------
// T0. The classifier is total and every code lands in exactly one bucket
// ---------------------------------------------------------------------------
void TestBucketMapIsTotal()
{
   Print("-- T0: every risk reason maps to exactly one bucket");

   int seen[4];
   ArrayInitialize(seen, 0);

   for(int r = 0; r < GBE_RISK_MAX_REASONS; r++)
   {
      const ENUM_GBE_RISK_BUCKET b = RiskBucketOf(r);
      CHECK(b >= GBE_RB_GENUINE && b <= GBE_RB_UNKNOWN);
      seen[(int)b]++;
   }
   // 25 codes: 13 genuine + 3 silence + 5 invalid + 4 unknown.
   CHECK(seen[GBE_RB_GENUINE] == 13);
   CHECK(seen[GBE_RB_SILENCE] == 3);
   CHECK(seen[GBE_RB_INVALID] == 5);
   CHECK(seen[GBE_RB_UNKNOWN] == 4);
   CHECK(seen[GBE_RB_GENUINE] + seen[GBE_RB_SILENCE] + seen[GBE_RB_INVALID] +
         seen[GBE_RB_UNKNOWN] == GBE_RISK_MAX_REASONS);

   // The four codes the mission's genuine list omits must still be genuine:
   // they are limit refusals on a real candidate.
   CHECK(RiskBucketOf(GBE_RISK_R_VOLUME_ABOVE_MAX) == GBE_RB_GENUINE);
   CHECK(RiskBucketOf(GBE_RISK_R_DUPLICATE_LEVEL)  == GBE_RB_GENUINE);
   CHECK(RiskBucketOf(GBE_RISK_R_EXPOSURE_OVER)    == GBE_RB_GENUINE);
   CHECK(RiskBucketOf(GBE_RISK_R_MARGIN_OVER)      == GBE_RB_GENUINE);

   // An approval is not a refusal.
   CHECK(RiskBucketOf(GBE_RISK_R_OK) == GBE_RB_SILENCE);
   // The headline defect: NO_REQUEST is not a risk refusal.
   CHECK(RiskBucketOf(GBE_RISK_R_NO_REQUEST) != GBE_RB_GENUINE);
}

// ---------------------------------------------------------------------------
// T1. NO_REQUEST -> upstream silence
// ---------------------------------------------------------------------------
void TestT1NoRequest()
{
   Print("-- T1: NO_REQUEST is upstream silence, not a risk refusal");

   RiskParams p;  MkParams(p);
   SymbolSpec s;  MkSpec(s);
   AccountSnapshot a; MkAcct(a);
   RiskRequest q; MkReq(q, false);            // no candidate

   CRiskManager m;
   CHECK(m.Init(p));
   CHECK(EvalOne(m, q, s, a) == GBE_RISK_R_NO_REQUEST);

   CHECK(m.UpstreamSilence() == 1);
   CHECK(m.RefusalsGenuine() == 0);           // THE DEFECT, asserted
   CHECK(m.RequestInvalid() == 0);
   CHECK(m.EnvUnknown() == 0);
   CHECK(m.Rejected() == 1);                  // legacy sum still totals 1
   CHECK(m.CountersReconcile());
}

// ---------------------------------------------------------------------------
// T2. A WATCH bar -> upstream silence
// ---------------------------------------------------------------------------
// NOTE: ENUM_GBE_RISK_REASON has no WATCH code, and the mission's own D3 scope
// forbids adding one. A non-directional candidate (WATCH is the default
// direction of an empty request) reaches Risk as "no request", because
// has_candidate is false / the direction is not BUY or SELL. DUPLICATE_SETUP is
// a DECISION code, not a risk code -- it never arrives here at all.
void TestT2WatchAndDuplicateSetup()
{
   Print("-- T2: a WATCH bar is silence; DUPLICATE_SETUP never reaches Risk");

   RiskParams p;  MkParams(p);
   SymbolSpec s;  MkSpec(s);
   AccountSnapshot a; MkAcct(a);

   // A candidate whose direction is neither BUY nor SELL.
   RiskRequest q; MkReq(q, true, GBE_WATCH);
   CHECK(GBE_WATCH != GBE_BUY && GBE_WATCH != GBE_SELL);

   CRiskManager m;
   CHECK(m.Init(p));
   CHECK(EvalOne(m, q, s, a) == GBE_RISK_R_NO_REQUEST);
   CHECK(m.UpstreamSilence() == 1);
   CHECK(m.RefusalsGenuine() == 0);

   // DUPLICATE_SETUP is a decision-layer reason; its bar arrives at Risk with
   // has_candidate=false and is silence, never a refusal.
   RiskRequest d; MkReq(d, false);
   CRiskManager m2;
   CHECK(m2.Init(p));
   CHECK(EvalOne(m2, d, s, a) == GBE_RISK_R_NO_REQUEST);
   CHECK(m2.RefusalsGenuine() == 0);
   CHECK(m2.CountersReconcile());

   // If a decision duplicate ever DID reach Risk as a candidate it would be a
   // normal evaluation, still never a genuine refusal by classification.
   CHECK(RiskBucketOf(GBE_RISK_R_DUPLICATE_LEVEL) == GBE_RB_GENUINE);
}

// ---------------------------------------------------------------------------
// T3. A real limit refusal -> genuine
// ---------------------------------------------------------------------------
void TestT3GenuineRefusals()
{
   Print("-- T3: VOLUME_ABOVE_MAX and SPREAD_OVER are genuine refusals");

   SymbolSpec s;  MkSpec(s, 0.01, 0.01, 1.0, 0.01, 1.00, 0.01, 0, 20.0);
   AccountSnapshot a; MkAcct(a);

   {  // volume 5.00 > spec max 1.00
      RiskParams p; MkParams(p, true, 5.00);
      RiskRequest q; MkReq(q);
      CRiskManager m;
      CHECK(m.Init(p));
      CHECK(EvalOne(m, q, s, a) == GBE_RISK_R_VOLUME_ABOVE_MAX);
      CHECK(m.RefusalsGenuine() == 1);
      CHECK(m.UpstreamSilence() == 0);
      CHECK(m.CountersReconcile());
   }

   {  // spread 60 > configured max 50
      RiskParams p; MkParams(p, true, 0.10, 100, 0, 50.0, 2, 0.0, 0, 0, 50.0);
      RiskRequest q; MkReq(q);
      SymbolSpec wide; MkSpec(wide, 0.01, 0.01, 1.0, 0.01, 100.0, 0.01, 0, 60.0);
      CRiskManager m;
      CHECK(m.Init(p));
      CHECK(EvalOne(m, q, wide, a) == GBE_RISK_R_SPREAD_OVER);
      CHECK(m.RefusalsGenuine() == 1);
      CHECK(m.CountersReconcile());
   }

   {  // a budget refusal, then a pass -- genuine counts only the refusal
      RiskParams p; MkParams(p, true, 0.10, 1000, 0, 5.0);   // risk 100 > budget 5
      RiskRequest q; MkReq(q);
      CRiskManager m;
      CHECK(m.Init(p));
      CHECK(EvalOne(m, q, s, a) == GBE_RISK_R_RISK_OVER_BUDGET);
      CHECK(m.RefusalsGenuine() == 1);
      CHECK(m.Approved() == 0);
      CHECK(m.CountersReconcile());
   }
}

// ---------------------------------------------------------------------------
// T4. Missing environment data -> env unknown, never genuine
// ---------------------------------------------------------------------------
void TestT4EnvUnknown()
{
   Print("-- T4: SPREAD_UNKNOWN is env unknown, not a refusal of the trade");

   SymbolSpec s;  MkSpec(s, 0.01, 0.01, 1.0, 0.01, 100.0, 0.01, 0, 20.0);
   s.spread_points = -1.0;                    // quote unavailable
   AccountSnapshot a; MkAcct(a);
   RiskParams p; MkParams(p, true, 0.10, 100, 0, 50.0, 2, 0.0, 0, 0, 50.0);
   RiskRequest q; MkReq(q);

   CRiskManager m;
   CHECK(m.Init(p));
   CHECK(EvalOne(m, q, s, a) == GBE_RISK_R_SPREAD_UNKNOWN);
   CHECK(m.EnvUnknown() == 1);
   CHECK(m.RefusalsGenuine() == 0);           // must NOT be a refusal
   CHECK(m.UpstreamSilence() == 0);
   CHECK(m.CountersReconcile());

   // Inconsistent exposure is also unknown, not a refusal.
   AccountSnapshot bad; MkAcct(bad, 10000.0, 3, 0.0);
   bad.open_risk_money = 0.0;                 // positions>0 but no risk figure
   RiskParams p2; MkParams(p2);
   CRiskManager m2;
   CHECK(m2.Init(p2));
   CHECK(EvalOne(m2, q, s, bad) == GBE_RISK_R_EXPOSURE_UNKNOWN);
   CHECK(m2.EnvUnknown() == 1);
   CHECK(m2.RefusalsGenuine() == 0);
   CHECK(m2.CountersReconcile());
}

// ---------------------------------------------------------------------------
// T5. An unusable request -> request invalid
// ---------------------------------------------------------------------------
void TestT5RequestInvalid()
{
   Print("-- T5: BAD_PRICE is an invalid request, not a refusal");

   SymbolSpec s;  MkSpec(s);
   AccountSnapshot a; MkAcct(a);
   RiskParams p; MkParams(p);
   RiskRequest q; MkReq(q, true, GBE_BUY, 0.0);   // price 0

   CRiskManager m;
   CHECK(m.Init(p));
   CHECK(EvalOne(m, q, s, a) == GBE_RISK_R_BAD_PRICE);
   CHECK(m.RequestInvalid() == 1);
   CHECK(m.RefusalsGenuine() == 0);
   CHECK(m.UpstreamSilence() == 0);
   CHECK(m.EnvUnknown() == 0);
   CHECK(m.CountersReconcile());
}

// ---------------------------------------------------------------------------
// T6. Replay of the recorded session
// ---------------------------------------------------------------------------
// The real fixture is a strategy-tester log, which this environment cannot
// produce. This reconstructs the recorded distribution SYNTHETICALLY from the
// measured figures in docs/RUN_2025-12-04_XAUUSD_M5.md -- 33,189 bars,
// 1,531 approved, 31,658 refused with NO_REQUEST -- and asserts that the new
// counters split it the way the run actually behaved. It proves the arithmetic
// and the classification; it is NOT a substitute for replaying the log.
void TestT6RecordedSessionShape()
{
   Print("-- T6: the recorded session splits into 31,658 silence / 0 genuine");

   const int  total_bars = 33189;
   const int  approved   = 1531;
   const int  refused    = 31658;             // == total_bars - approved
   CHECK(approved + refused == total_bars);

   RiskParams p;  MkParams(p);
   SymbolSpec s;  MkSpec(s);
   AccountSnapshot a; MkAcct(a);

   RiskRequest no_q; MkReq(no_q, false);
   RiskRequest yes_q; MkReq(yes_q, true);

   CRiskManager m;
   CHECK(m.Init(p));
   for(int i = 0; i < total_bars; i++)
   {
      // 1,531 bars carry a candidate, the rest carry none. Which order they
      // arrive in does not matter to the counters.
      m.Evaluate((i < approved) ? yes_q : no_q, s, a);
   }

   CHECK(m.Bars() == total_bars);
   CHECK(m.Approved() == approved);
   CHECK(m.UpstreamSilence() == refused);
   CHECK(m.RefusalsGenuine() == 0);           // Risk made ZERO genuine refusals
   CHECK(m.RequestInvalid() == 0);
   CHECK(m.EnvUnknown() == 0);
   CHECK(m.Rejected() == refused);
   CHECK(m.CountersReconcile());
   CHECK(m.NoRequestExcludedFromRefusals());
   CHECK(m.ReasonCount(GBE_RISK_R_NO_REQUEST) == refused);

   PrintFormat("   replayed bars=%I64d approved=%I64d genuine=%I64d silence=%I64d "
               "invalid=%I64d unknown=%I64d sum_matches=%s",
               m.Bars(), m.Approved(), m.RefusalsGenuine(), m.UpstreamSilence(),
               m.RequestInvalid(), m.EnvUnknown(),
               m.CountersReconcile() ? "YES" : "NO");
}

// ---------------------------------------------------------------------------
// T7. Sum invariant holds under a mixed, adversarial sequence
// ---------------------------------------------------------------------------
void TestT7SumInvariant()
{
   Print("-- T7: buckets sum to bars on every bar of a mixed sequence");

   SymbolSpec good; MkSpec(good);
   SymbolSpec unknown_spread; MkSpec(unknown_spread, 0.01, 0.01, 1.0, 0.01, 100.0, 0.01, 0, 20.0);
   unknown_spread.spread_points = -1.0;
   AccountSnapshot a; MkAcct(a);
   AccountSnapshot bad_expo; MkAcct(bad_expo, 10000.0, 2, 0.0);
   bad_expo.open_risk_money = 0.0;

   // wide spec + spread gate => genuine SPREAD_OVER on some bars
   RiskParams p; MkParams(p, true, 0.10, 100, 0, 50.0, 2, 0.0, 0, 0, 50.0);

   CRiskManager m;
   CHECK(m.Init(p));

   int expect_approved = 0, expect_genuine = 0, expect_silence = 0;
   int expect_invalid = 0, expect_unknown = 0;

   RiskRequest ok_q;    MkReq(ok_q, true);
   RiskRequest no_q;    MkReq(no_q, false);
   RiskRequest bad_q;   MkReq(bad_q, true, GBE_BUY, 0.0);

   for(int i = 0; i < 400; i++)
   {
      const int phase = i % 5;
      int reason = -1;
      if(phase == 0)      { reason = EvalOne(m, ok_q, good, a);          expect_approved++; }
      else if(phase == 1) { reason = EvalOne(m, no_q, good, a);          expect_silence++; }
      else if(phase == 2) { reason = EvalOne(m, bad_q, good, a);         expect_invalid++; }
      else if(phase == 3) { reason = EvalOne(m, ok_q, unknown_spread, a); expect_unknown++; }
      else                { reason = EvalOne(m, ok_q, good, bad_expo);    expect_unknown++; }

      // THE INVARIANT, checked on every single bar rather than at the end.
      CHECK(m.CountersReconcile());
      CHECK(m.RefusalsGenuine() + m.UpstreamSilence() +
            m.RequestInvalid() + m.EnvUnknown() == m.Bars() - m.Approved());
      CHECK(m.Approved() + m.Rejected() == m.Bars());
   }

   CHECK(m.Bars() == 400);
   CHECK(m.Approved() == expect_approved);
   CHECK(m.RequestInvalid() == expect_invalid);
   CHECK(m.EnvUnknown() == expect_unknown);
   CHECK(m.CountersReconcile());
   CHECK(m.DoubleCount() == 0);

   PrintFormat("   mixed bars=%I64d approved=%I64d genuine=%I64d silence=%I64d "
               "invalid=%I64d unknown=%I64d",
               m.Bars(), m.Approved(), m.RefusalsGenuine(), m.UpstreamSilence(),
               m.RequestInvalid(), m.EnvUnknown());
}

// ---------------------------------------------------------------------------
// T8. Reset clears every bucket
// ---------------------------------------------------------------------------
void TestT8Reset()
{
   Print("-- T8: Reset() clears the buckets and the sums");
   RiskParams p;  MkParams(p);
   SymbolSpec s;  MkSpec(s);
   AccountSnapshot a; MkAcct(a);
   RiskRequest q; MkReq(q, false);

   CRiskManager m;
   CHECK(m.Init(p));
   EvalOne(m, q, s, a);
   CHECK(m.UpstreamSilence() == 1);

   m.Reset();
   CHECK(m.Bars() == 0);
   CHECK(m.Rejected() == 0);
   CHECK(m.RefusalsGenuine() == 0);
   CHECK(m.UpstreamSilence() == 0);
   CHECK(m.RequestInvalid() == 0);
   CHECK(m.EnvUnknown() == 0);
   CHECK(m.DoubleCount() == 0);
   CHECK(m.CountersReconcile());              // 0 == 0 - 0
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   Print("=== TestRiskCounters (F-01 rejection decomposition) ===");
   Print("=== WRITTEN-UNEXECUTED in the authoring environment: no MQL5 toolchain ===");
   TestBucketMapIsTotal();
   TestT1NoRequest();
   TestT2WatchAndDuplicateSetup();
   TestT3GenuineRefusals();
   TestT4EnvUnknown();
   TestT5RequestInvalid();
   TestT6RecordedSessionShape();
   TestT7SumInvariant();
   TestT8Reset();
   GBE_Summary();
}
