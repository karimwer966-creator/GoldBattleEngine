#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Risk/RiskManager.mqh"
#include "../Risk/RiskAdapter.mqh"
#include "TestFramework.mqh"

// All numbers below are test data (a synthetic specification and account).
// None of them is a trading threshold, a recommendation or a calibrated value.

const datetime TR0 = D'2025.01.06 00:00';

// point 0.01 / tick 0.01 / tick value 1.0 / volume 0.10 / stop 100 points
//   => distance 1.00, ticks 100, risk 10.00 on equity 10 000 (0.10 %)
void MkSpec(SymbolSpec &s, const double point = 0.01, const double tick_size = 0.01,
            const double tick_value = 1.0, const double vmin = 0.01,
            const double vmax = 100.0, const double vstep = 0.01,
            const int stops = 0)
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
   s.spread_points = 20.0;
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
   a.open_risk_money = (pos > 0) ? (double)pos * 10.0 : 0.0; // synthetic known stop risk per fixture position
   a.open_risk_unknown = 0;
   a.daily_loss_money = 0.0;
   a.daily_loss_valid = true;
   a.server_time = TR0;
}

void MkReq(RiskRequest &q, const bool cand = true, const ENUM_GBE_DECISION dir = GBE_BUY,
           const double price = 2000.0, const ENUM_TIMEFRAMES tf = PERIOD_H1,
           const int kind = GBE_LEVEL_RESISTANCE, const datetime t = 0)   // 0 = TR0
{
   q.Reset();
   q.has_candidate = cand;
   q.direction = dir;
   q.tf = tf;
   q.kind = kind;
   q.price = price;
   q.level_price = price;
   q.bar_time = (t == 0) ? TR0 : t;
   q.story_first_id = 101;
   q.story_last_id = 109;
   q.evidence_count = 2;
   q.evidence[0] = 101;
   q.evidence[1] = 109;
}

void MkParams(RiskParams &p, const bool enabled = true, const double vol = 0.10,
              const int sl = 100, const int tp = 0, const double budget = 50.0,
              const int maxpos = 2, const double margin_pct = 0.0,
              const int dup = 0, const int cooldown = 0)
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
}

// One bar in a fresh manager: the common case in the tests below.
RiskResult Eval(const RiskParams &p, const RiskRequest &q, const SymbolSpec &s, const AccountSnapshot &a)
{
   RiskResult out;
   out.Reset();
   CRiskManager m;
   if(!m.Init(p)) return out;      // invalid parameters: nothing is evaluated
   m.Evaluate(q, s, a);
   return m.Result();
}

// Reason code of one bar, without touching the returned struct in place:
// MQL5 is happier with a value than with a chain on a temporary.
int Reason(const RiskParams &p, const RiskRequest &q, const SymbolSpec &s, const AccountSnapshot &a)
{
   CRiskManager m;
   if(!m.Init(p)) return -1;       // invalid parameters: never a valid reason
   m.Evaluate(q, s, a);
   RiskResult r = m.Result();
   return r.reason;
}

bool LastApproved(CRiskManager &m)
{
   RiskResult r = m.Result();
   return r.approved;
}

int LastReason(CRiskManager &m)
{
   RiskResult r = m.Result();
   return r.reason;
}

// ---------------- 1. inert by default, parameter validation ----------------
void TestRiskInert()
{
   Print("-- Risk: disabled layer is inert, impossible params refused");

   RiskParams p;
   MkParams(p, false);                       // enabled = false
   SymbolSpec s;
   MkSpec(s);
   AccountSnapshot a;
   MkAcct(a);
   RiskRequest q;
   MkReq(q);

   CRiskManager m;
   CHECK(m.Init(p));
   m.Evaluate(q, s, a);
   RiskResult r = m.Result();
   CHECK(!r.approved);
   CHECK(r.reason == GBE_RISK_R_DISABLED);
   CHECK(m.Bars() == 1 && m.Approved() == 0 && m.Rejected() == 1);
   CHECK(m.ReasonCount(GBE_RISK_R_DISABLED) == 1);

   // A refusal leaves no numbers behind.
   CHECK_NEAR(r.volume, 0.0, 1e-12);
   CHECK_NEAR(r.sl_price, 0.0, 1e-12);
   CHECK_NEAR(r.risk_money, 0.0, 1e-12);

   // Zero everywhere is a valid *configuration* (it means "not set").
   RiskParams zero;
   zero.Reset();
   CRiskManager mz;
   CHECK(mz.Init(zero));
   mz.Evaluate(q, s, a);
   RiskResult rz = mz.Result();
   CHECK(!rz.approved && rz.reason == GBE_RISK_R_DISABLED);   // disabled comes first

   // Impossible values are refused by Init itself.
   CRiskManager b;
   RiskParams bad;
   MkParams(bad); bad.volume_lots = -1.0;      CHECK(!b.Init(bad));
   MkParams(bad); bad.sl_points = -5;          CHECK(!b.Init(bad));
   MkParams(bad); bad.tp_points = -5;          CHECK(!b.Init(bad));
   MkParams(bad); bad.max_risk_money = -1.0;   CHECK(!b.Init(bad));
   MkParams(bad); bad.max_positions = -1;      CHECK(!b.Init(bad));
   MkParams(bad); bad.max_margin_pct = 1.5;    CHECK(!b.Init(bad));
   MkParams(bad); bad.max_margin_pct = -0.1;   CHECK(!b.Init(bad));
   MkParams(bad); bad.max_daily_loss_money = -1.0; CHECK(!b.Init(bad));
   MkParams(bad); bad.entry_slippage_buffer_points = -1; CHECK(!b.Init(bad));
   MkParams(bad); bad.dup_window_bars = -1;    CHECK(!b.Init(bad));
   MkParams(bad); bad.cooldown_bars = -1;      CHECK(!b.Init(bad));
   MkParams(bad); bad.max_margin_pct = 1.0;    CHECK(b.Init(bad));   // 1.0 is the inclusive bound
}

// ---------------- 2. nothing configured => explicit refusal ----------------
void TestRiskNotConfigured()
{
   Print("-- Risk: missing owner numbers are refused, never defaulted");

   SymbolSpec s;
   MkSpec(s);
   AccountSnapshot a;
   MkAcct(a);
   RiskRequest q;
   MkReq(q);
   RiskParams p;

   MkParams(p); p.volume_lots = 0.0;        CHECK(Reason(p, q, s, a) == GBE_RISK_R_NOT_CONFIGURED);
   MkParams(p); p.max_risk_money = 0.0;     CHECK(Reason(p, q, s, a) == GBE_RISK_R_NOT_CONFIGURED);
   MkParams(p); p.max_positions = 0;        CHECK(Reason(p, q, s, a) == GBE_RISK_R_NOT_CONFIGURED);
   MkParams(p); p.sl_points = 0;            CHECK(Reason(p, q, s, a) == GBE_RISK_R_NO_STOP);

   // No candidate at all, and a non-directional one.
   RiskRequest none;
   MkReq(none, false);
   MkParams(p);
   CHECK(Reason(p, none, s, a) == GBE_RISK_R_NO_REQUEST);
   RiskRequest watch;
   MkReq(watch, true, GBE_WATCH);
   CHECK(Reason(p, watch, s, a) == GBE_RISK_R_NO_REQUEST);

   RiskRequest bad_price;
   MkReq(bad_price);
   bad_price.price = 0.0;
   CHECK(Reason(p, bad_price, s, a) == GBE_RISK_R_BAD_PRICE);
   MkReq(bad_price);
   bad_price.level_price = 0.0;
   CHECK(Reason(p, bad_price, s, a) == GBE_RISK_R_BAD_PRICE);

   // The configured baseline is approved (so the reasons above are the only blockers).
   RiskResult ok = Eval(p, q, s, a);
   CHECK(ok.approved);
   CHECK(ok.reason == GBE_RISK_R_OK);
}

// ---------------- 3. specification and account must be usable ----------------
void TestRiskSpec()
{
   Print("-- Risk: bad specification / bad account are refused");

   RiskParams p;
   MkParams(p);
   RiskRequest q;
   MkReq(q);
   AccountSnapshot a;
   MkAcct(a);

   SymbolSpec s;
   MkSpec(s); s.valid = false;        CHECK(Reason(p, q, s, a) == GBE_RISK_R_BAD_SPEC);
   MkSpec(s); s.tick_value = 0.0;     CHECK(Reason(p, q, s, a) == GBE_RISK_R_BAD_SPEC);
   MkSpec(s); s.tick_size = 0.0;      CHECK(Reason(p, q, s, a) == GBE_RISK_R_BAD_SPEC);
   MkSpec(s); s.point = 0.0;          CHECK(Reason(p, q, s, a) == GBE_RISK_R_BAD_SPEC);
   MkSpec(s); s.volume_min = 0.0;     CHECK(Reason(p, q, s, a) == GBE_RISK_R_BAD_SPEC);
   MkSpec(s); s.volume_step = 0.0;    CHECK(Reason(p, q, s, a) == GBE_RISK_R_BAD_SPEC);
   MkSpec(s); s.volume_max = 0.001;   CHECK(Reason(p, q, s, a) == GBE_RISK_R_BAD_SPEC);

   MkSpec(s);
   AccountSnapshot z;
   MkAcct(z, 0.0);                    CHECK(Reason(p, q, s, z) == GBE_RISK_R_ACCOUNT_INVALID);
   MkAcct(z, -5.0);                   CHECK(Reason(p, q, s, z) == GBE_RISK_R_ACCOUNT_INVALID);
}

// ---------------- 4. volume validity (refuse, never clamp) ----------------
void TestRiskVolume()
{
   Print("-- Risk: volume must be inside the broker grid and on its step");

   SymbolSpec s;
   MkSpec(s);                       // min 0.01, max 100, step 0.01
   AccountSnapshot a;
   MkAcct(a);
   RiskRequest q;
   MkReq(q);
   RiskParams p;

   MkParams(p); p.volume_lots = 0.005;      CHECK(Reason(p, q, s, a) == GBE_RISK_R_VOLUME_BELOW_MIN);
   MkParams(p); p.volume_lots = 200.0;      CHECK(Reason(p, q, s, a) == GBE_RISK_R_VOLUME_ABOVE_MAX);
   MkParams(p); p.volume_lots = 0.015;      CHECK(Reason(p, q, s, a) == GBE_RISK_R_VOLUME_NOT_STEP);

   MkParams(p); p.volume_lots = 0.01;       // exactly the minimum
   RiskResult rmin = Eval(p, q, s, a);
   CHECK(rmin.approved);
   CHECK_NEAR(rmin.volume, 0.01, 1e-12);

   MkParams(p); p.volume_lots = 0.10;
   RiskResult rok = Eval(p, q, s, a);
   CHECK(rok.approved);
   CHECK_NEAR(rok.volume, 0.10, 1e-12);

   MkParams(p); p.volume_lots = 5.0; p.max_risk_money = 20000.0;   // 5 lots x 100 ticks x 1.0 = 500
   RiskResult rbig = Eval(p, q, s, a);
   CHECK(rbig.approved);
   CHECK_NEAR(rbig.risk_money, 500.0, 1e-9);

   // A different grid (step 0.1) accepts 0.3 and refuses 0.25.
   SymbolSpec s2;
   MkSpec(s2, 0.01, 0.01, 1.0, 0.1, 100.0, 0.1);
   MkParams(p); p.volume_lots = 0.3;
   CHECK((Reason(p, q, s2, a) == GBE_RISK_R_OK));
   MkParams(p); p.volume_lots = 0.25;
   CHECK(Reason(p, q, s2, a) == GBE_RISK_R_VOLUME_NOT_STEP);
}

// ---------------- 5. stop distance and price arithmetic ----------------
void TestRiskStops()
{
   Print("-- Risk: broker stops level, stop/target prices");

   AccountSnapshot a;
   MkAcct(a);
   RiskRequest q;
   MkReq(q, true, GBE_BUY);        // price 2000.0
   RiskParams p;
   MkParams(p);                    // sl 100 points, tp 0

   SymbolSpec s;
   MkSpec(s, 0.01, 0.01, 1.0, 0.01, 100.0, 0.01, 30);
   CHECK((Reason(p, q, s, a) == GBE_RISK_R_OK));                          // 100 > 30

   MkSpec(s, 0.01, 0.01, 1.0, 0.01, 100.0, 0.01, 100);
   CHECK((Reason(p, q, s, a) == GBE_RISK_R_OK));                          // equal is allowed

   MkSpec(s, 0.01, 0.01, 1.0, 0.01, 100.0, 0.01, 101);
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_STOP_TOO_CLOSE);

   MkSpec(s);                                                  // no stops level
   RiskResult buy = Eval(p, q, s, a);
   CHECK(buy.approved);
   CHECK_NEAR(buy.sl_price, 1999.0, 1e-9);                     // 2000 - 100*0.01
   CHECK_NEAR(buy.tp_price, 0.0, 1e-12);                       // tp_points = 0 -> no target

   RiskRequest qs;
   MkReq(qs, true, GBE_SELL);
   RiskResult sell = Eval(p, qs, s, a);
   CHECK(sell.approved);
   CHECK_NEAR(sell.sl_price, 2001.0, 1e-9);

   MkParams(p, true, 0.10, 100, 50);
   RiskResult buytp = Eval(p, q, s, a);
   CHECK(buytp.approved);
   CHECK_NEAR(buytp.tp_price, 2000.5, 1e-9);
   RiskResult selltp = Eval(p, qs, s, a);
   CHECK_NEAR(selltp.tp_price, 1999.5, 1e-9);
}

// ---------------- 6. executable quote price and adverse drift buffer ----------------
void TestRiskExecutablePriceAndSlippage()
{
   Print("-- Risk: Ask/Bid entry price is distinct from the source level; adverse drift is budgeted");
   SymbolSpec s;
   MkSpec(s);
   AccountSnapshot a;
   MkAcct(a);
   RiskRequest q;
   MkReq(q, true, GBE_BUY, 2000.20);
   q.level_price = 1999.95;
   RiskParams p;
   MkParams(p, true, 0.10, 100, 200, 12.0);
   p.entry_slippage_buffer_points = 20;
   p.min_rr = 1.5; // worst case = (200-20)/(100+20)

   RiskResult buy = Eval(p, q, s, a);
   CHECK(buy.approved);
   CHECK_NEAR(buy.price, 2000.20, 1e-12);
   CHECK_NEAR(buy.level_price, 1999.95, 1e-12);
   CHECK_NEAR(buy.sl_price, 1999.20, 1e-9);
   CHECK_NEAR(buy.tp_price, 2002.20, 1e-9);
   CHECK_NEAR(buy.risk_money, 12.0, 1e-9); // 100 SL + 20 point adverse-entry buffer

   p.max_risk_money = 11.99;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_RISK_OVER_BUDGET);
   p.max_risk_money = 12.0;
   p.min_rr = 1.51;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_MIN_RR);
   p.tp_points = 20;
   p.min_rr = 0.1;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_MIN_RR); // full buffer consumes the target

   MkReq(q, true, GBE_SELL, 2000.00);
   q.level_price = 2000.15;
   p.tp_points = 200;
   p.min_rr = 1.5;
   RiskResult sell = Eval(p, q, s, a);
   CHECK(sell.approved);
   CHECK_NEAR(sell.price, 2000.00, 1e-12); // SELL execution reference is Bid
   CHECK_NEAR(sell.sl_price, 2001.00, 1e-9);
   CHECK_NEAR(sell.tp_price, 1998.00, 1e-9);
   CHECK_NEAR(sell.risk_money, 12.0, 1e-9); // same adverse reserve is included for SELL
}

// ---------------- 7. the money maths and its exact budget boundary ----------------
void TestRiskMoney()
{
   Print("-- Risk: nominal risk = ticks x tick value x volume, exact budget compare");

   SymbolSpec s;
   MkSpec(s);
   AccountSnapshot a;
   MkAcct(a);                      // equity 10 000
   RiskRequest q;
   MkReq(q);
   RiskParams p;

   MkParams(p);                    // 0.10 lot, 100 points, budget 50
   RiskResult r = Eval(p, q, s, a);
   CHECK(r.approved);
   CHECK_NEAR(r.risk_money, 10.0, 1e-9);
   CHECK_NEAR(r.risk_pct, 0.001, 1e-12);

   // A tick grid that is not the point grid: 100 points = 20 ticks of 0.05.
   SymbolSpec t;
   MkSpec(t, 0.01, 0.05, 2.0, 0.01, 100.0, 0.01, 0);
   RiskResult rt = Eval(p, q, t, a);
   CHECK(rt.approved);
   CHECK_NEAR(rt.risk_money, 4.0, 1e-9);        // 20 ticks x 2.0 x 0.10

   // Exact boundary: 10.00 against a 10.00 budget is approved (no epsilon, L-15).
   MkParams(p, true, 0.10, 100, 0, 10.0);
   CHECK((Reason(p, q, s, a) == GBE_RISK_R_OK));

   MkParams(p, true, 0.10, 100, 0, 9.99);
   RiskResult over = Eval(p, q, s, a);
   CHECK(!over.approved);
   CHECK(over.reason == GBE_RISK_R_RISK_OVER_BUDGET);
   CHECK_NEAR(over.risk_money, 0.0, 1e-12);     // a refusal reports no numbers

   // Budget is per trade: two identical approvals are both measured from scratch.
   MkParams(p, true, 0.10, 100, 0, 10.0);
   CRiskManager m;
   CHECK(m.Init(p));
   m.Evaluate(q, s, a);
   m.Evaluate(q, s, a);
   CHECK(m.Approved() == 2);
}

// ---------------- 7. position cap ----------------
void TestRiskGates()
{
   Print("-- Risk: position cap");

   SymbolSpec s;
   MkSpec(s);
   RiskRequest q;
   MkReq(q);
   RiskParams p;
   MkParams(p);                    // max_positions 2

   AccountSnapshot a0;
   MkAcct(a0, 10000.0, 0);
   CHECK((Reason(p, q, s, a0) == GBE_RISK_R_OK));

   AccountSnapshot a1;
   MkAcct(a1, 10000.0, 1);
   CHECK((Reason(p, q, s, a1) == GBE_RISK_R_OK));

   AccountSnapshot a2;
   MkAcct(a2, 10000.0, 2);
   RiskResult full = Eval(p, q, s, a2);
   CHECK(!full.approved);
   CHECK(full.reason == GBE_RISK_R_MAX_POSITIONS);

   AccountSnapshot a9;
   MkAcct(a9, 10000.0, 9);
   CHECK(Reason(p, q, s, a9) == GBE_RISK_R_MAX_POSITIONS);
}

// ---------------- 8. optional margin guard ----------------
void TestRiskMargin()
{
   Print("-- Risk: margin guard is off by default and fails closed when on");

   SymbolSpec s;
   MkSpec(s);
   RiskRequest q;
   MkReq(q);
   RiskParams p;

   AccountSnapshot unknown;
   MkAcct(unknown, 10000.0, 0, 0.0);

   MkParams(p);                                 // margin check off
   CHECK((Reason(p, q, s, unknown) == GBE_RISK_R_OK));

   MkParams(p, true, 0.10, 100, 0, 50.0, 2, 0.5);
   RiskResult mu = Eval(p, q, s, unknown);
   CHECK(!mu.approved);
   CHECK(mu.reason == GBE_RISK_R_MARGIN_UNKNOWN);

   AccountSnapshot ok;
   MkAcct(ok, 10000.0, 0, 4000.0);              // below 10 000 x 0.5
   CHECK((Reason(p, q, s, ok) == GBE_RISK_R_OK));

   AccountSnapshot edge;
   MkAcct(edge, 10000.0, 0, 5000.0);            // exactly the limit -> allowed
   RiskResult re = Eval(p, q, s, edge);
   CHECK(re.approved);
   CHECK_NEAR(re.margin_required, 5000.0, 1e-9);

   AccountSnapshot heavy;
   MkAcct(heavy, 10000.0, 0, 5001.0);
   RiskResult rh = Eval(p, q, s, heavy);
   CHECK(!rh.approved);
   CHECK(rh.reason == GBE_RISK_R_MARGIN_OVER);
}

// ---------------- 9. duplicate level window ----------------
void TestRiskDuplicate()
{
   Print("-- Risk: duplicate level window");

   SymbolSpec s;
   MkSpec(s);
   AccountSnapshot a;
   MkAcct(a);
   RiskRequest q;
   MkReq(q);
   RiskParams p;
   MkParams(p, true, 0.10, 100, 0, 50.0, 2, 0.0, 5);   // dup window = 5 bars

   CRiskManager m;
   CHECK(m.Init(p));
   m.Evaluate(q, s, a);                        // bar 0: approved and registered
   CHECK(LastApproved(m));
   for(int i = 1; i < 5; i++)
   {
      m.Evaluate(q, s, a);                     // bars 1..4: same level
      CHECK(LastReason(m) == GBE_RISK_R_DUPLICATE_LEVEL);
   }
   m.Evaluate(q, s, a);                        // bar 5: window passed
   CHECK(LastApproved(m));

   // A different price is a different level.
   CRiskManager m2;
   CHECK(m2.Init(p));
   m2.Evaluate(q, s, a);
   CHECK(LastApproved(m2));
   RiskRequest other;
   MkReq(other, true, GBE_BUY, 2010.0);
   m2.Evaluate(other, s, a);
   CHECK(LastApproved(m2));

   // Window 0 = filter off.
   RiskParams off;
   MkParams(off, true, 0.10, 100, 0, 50.0, 2, 0.0, 0);
   CRiskManager m3;
   CHECK(m3.Init(off));
   m3.Evaluate(q, s, a);
   m3.Evaluate(q, s, a);
   CHECK(m3.Approved() == 2);
}

// ---------------- 10. cooldown ----------------//
void TestRiskCooldown()
{
   Print("-- Risk: cooldown between approvals");

   SymbolSpec s;
   MkSpec(s);
   AccountSnapshot a;
   MkAcct(a);
   RiskRequest q;
   MkReq(q);
   RiskParams p;
   MkParams(p, true, 0.10, 100, 0, 50.0, 2, 0.0, 0, 3);   // cooldown 3 bars

   CRiskManager m;
   CHECK(m.Init(p));
   m.Evaluate(q, s, a);                        // bar 0
   CHECK(LastApproved(m));
   m.Evaluate(q, s, a);                        // bar 1
   CHECK(LastReason(m) == GBE_RISK_R_COOLDOWN);
   m.Evaluate(q, s, a);                        // bar 2
   CHECK(LastReason(m) == GBE_RISK_R_COOLDOWN);
   m.Evaluate(q, s, a);                        // bar 3
   CHECK(LastApproved(m));
   CHECK(m.Approved() == 2);
   CHECK(m.ReasonCount(GBE_RISK_R_COOLDOWN) == 2);
   CHECK(m.LastOkBar() == 3);
}

// ---------------- 11. provenance: the decision that asked is the one reported ----
void TestRiskProvenance()
{
   Print("-- Risk: the request's identity and evidence are carried through");

   SymbolSpec s;
   MkSpec(s);
   AccountSnapshot a;
   MkAcct(a);
   RiskParams p;
   MkParams(p);

   RiskRequest q;
   MkReq(q, true, GBE_SELL, 1990.0, PERIOD_M15, GBE_LEVEL_SUPPORT, TR0 + 900);
   q.story_first_id = 501;
   q.story_last_id = 507;
   q.evidence_count = 5;
   q.evidence[0] = 500;
   q.evidence[1] = 501;
   q.evidence[2] = 503;
   q.evidence[3] = 507;
   q.evidence[4] = 900;

   RiskResult r = Eval(p, q, s, a);
   CHECK(r.approved);
   CHECK(r.direction == GBE_SELL);
   CHECK(r.tf == PERIOD_M15);
   CHECK(r.kind == GBE_LEVEL_SUPPORT);
   CHECK_NEAR(r.price, 1990.0, 1e-12);
   CHECK(r.bar_time == TR0 + 900);
   CHECK(r.story_first_id == 501 && r.story_last_id == 507);
   CHECK(r.evidence_count == 5);
   CHECK(r.evidence[0] == 500 && r.evidence[2] == 503 && r.evidence[4] == 900);
   CHECK(r.evidence[3] == 507);

   // A refusal keeps the identity too (so the log can name what was refused).
   RiskParams off;
   MkParams(off, false);
   RiskResult d = Eval(off, q, s, a);
   CHECK(!d.approved);
   CHECK(d.bar_time == TR0 + 900);
   CHECK_NEAR(d.price, 1990.0, 1e-12);
   CHECK(d.evidence_count == 5);
}

// ---------------- 12. determinism and invariants ----------------
void TestRiskDeterminism()
{
   Print("-- Risk: same inputs twice -> same numbers and same fp");

   SymbolSpec s;
   MkSpec(s);
   AccountSnapshot a;
   MkAcct(a);

   RiskParams p;
   MkParams(p, true, 0.10, 100, 0, 50.0, 2, 0.0, 0, 0);

   CRiskManager d1, d2;
   CHECK(d1.Init(p));
   CHECK(d2.Init(p));

   const int bars = 300;
   for(int i = 0; i < bars; i++)
   {
      const double px = 2000.0 + (double)(i % 5);
      const ENUM_GBE_DECISION dir = ((i % 2) == 0) ? GBE_BUY : GBE_SELL;
      RiskRequest q;
      MkReq(q, true, dir, px, PERIOD_H1, GBE_LEVEL_RESISTANCE, TR0 + i * 300);
      d1.Evaluate(q, s, a);
      d2.Evaluate(q, s, a);
   }

   CHECK(d1.Bars() == bars && d2.Bars() == bars);
   CHECK(d1.Approved() > 0);
   CHECK(d1.Approved() == d2.Approved());
   CHECK(d1.Fp() == d2.Fp());
   CHECK(d1.Approved() + d1.Rejected() == d1.Bars());
   CHECK(d1.ReasonCount(GBE_RISK_R_OK) == d1.Approved());

   // Reset returns to the fresh basis of the same configuration.
   const ulong before = d1.Fp();
   d1.Reset();
   CHECK(d1.Bars() == 0 && d1.Approved() == 0 && d1.Rejected() == 0);
   CRiskManager fresh;
   CHECK(fresh.Init(p));
   CHECK(d1.Fp() == fresh.Fp());
   CHECK(d1.Fp() != before);

   // A different configuration has a different basis.
   RiskParams other;
   MkParams(other, true, 0.10, 100, 0, 51.0, 2, 0.0, 0, 0);
   CRiskManager o;
   CHECK(o.Init(other));
   CHECK(o.Fp() != fresh.Fp());

   PrintFormat("   walk: bars=%I64d approved=%I64d rejected=%I64d | ok=%I64d dup=%I64d budget=%I64d",
               d2.Bars(), d2.Approved(), d2.Rejected(),
               d2.ReasonCount(GBE_RISK_R_OK), d2.ReasonCount(GBE_RISK_R_DUPLICATE_LEVEL),
               d2.ReasonCount(GBE_RISK_R_RISK_OVER_BUDGET));
}

// ---------------- 13. volume normalisation is a pure function ----------------
void TestRiskNormalize()
{
   Print("-- Risk: volume normalisation (grid + step), refuse never clamp");

   SymbolSpec s;
   MkSpec(s);                                  // min 0.01, max 100, step 0.01
   double out = 0.0;
   CHECK(CRiskManager::NormalizeVolume(0.10, s, out));   CHECK_NEAR(out, 0.10, 1e-12);
   CHECK(CRiskManager::NormalizeVolume(0.01, s, out));   CHECK_NEAR(out, 0.01, 1e-12);
   CHECK(CRiskManager::NormalizeVolume(100.0, s, out));  CHECK_NEAR(out, 100.0, 1e-9);
   CHECK(!CRiskManager::NormalizeVolume(0.005, s, out));
   CHECK(!CRiskManager::NormalizeVolume(200.0, s, out));
   CHECK(!CRiskManager::NormalizeVolume(0.015, s, out));
   CHECK(!CRiskManager::NormalizeVolume(0.0, s, out));

   SymbolSpec bad;
   MkSpec(bad);
   bad.tick_size = 0.0;
   CHECK(!CRiskManager::NormalizeVolume(0.10, bad, out));

   SymbolSpec s2;
   MkSpec(s2, 0.01, 0.01, 1.0, 0.1, 100.0, 0.1);
   CHECK(CRiskManager::NormalizeVolume(0.3, s2, out));   CHECK_NEAR(out, 0.3, 1e-12);
   CHECK(!CRiskManager::NormalizeVolume(0.25, s2, out));
}

// ---------------- 14. live spread gate ----------------
void TestRiskSpread()
{
   Print("-- Risk: configured spread gate rejects unknown or excessive quotes");
   SymbolSpec s;
   MkSpec(s);
   RiskRequest q;
   MkReq(q);
   RiskParams p;
   AccountSnapshot a;
   MkParams(p);
   MkAcct(a);

   p.max_spread_points = 21.0;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_OK);            // exactly within configured ceiling
   p.max_spread_points = 19.0;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_SPREAD_OVER);  // current synthetic spread is 20
   s.spread_points = -1.0;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_SPREAD_UNKNOWN);

   // Explicitly disabled for offline legacy/unit fixtures.
   p.max_spread_points = 0.0;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_OK);
}

// ---------------- 15. minimum reward/risk ----------------
void TestRiskMinRR()
{
   Print("-- Risk: configured minimum reward/risk requires a target and exact ratio");
   SymbolSpec s;
   MkSpec(s);
   RiskRequest q;
   MkReq(q);
   RiskParams p;
   AccountSnapshot a;
   MkParams(p, true, 0.10, 100, 200);
   MkAcct(a);

   p.min_rr = 2.0;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_OK);            // boundary
   p.min_rr = 2.01;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_MIN_RR);
   p.min_rr = 1.0;
   p.tp_points = 0;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_MIN_RR);        // target required when gate is on
   p.min_rr = 0.0;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_OK);            // explicit disable for offline tests
}

// ---------------- 16. daily loss protection ----------------
void TestRiskDailyLoss()
{
   Print("-- Risk: daily loss cap blocks at the limit and fails closed without a snapshot");
   SymbolSpec s;
   MkSpec(s);
   RiskRequest q;
   MkReq(q);
   RiskParams p;
   AccountSnapshot a;
   MkParams(p);
   MkAcct(a);

   p.max_daily_loss_money = 100.0;
   a.daily_loss_money = 99.99;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_OK);
   a.daily_loss_money = 100.0;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_DAILY_LOSS_LIMIT);
   a.daily_loss_valid = false;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_DAILY_LOSS_UNKNOWN);

   p.max_daily_loss_money = 0.0;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_OK);       // disabled only for offline fixtures
}

// ---------------- 17. optional cumulative exposure budget ----------------
void TestRiskExposure()
{
   Print("-- Risk: cumulative exposure gate is optional and fails closed");

   SymbolSpec s;
   MkSpec(s);
   RiskRequest q;
   MkReq(q);
   RiskParams p;
   AccountSnapshot a;

   MkParams(p);
   p.max_open_risk_money = 100.0;               // gate on (risk of one trade here = 10)
   MkAcct(a);
   a.open_risk_money = -1.0;                    // missing adapter value is UNKNOWN
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_EXPOSURE_UNKNOWN);

   a.open_risk_money = 0.0;
   a.open_risk_unknown = 0;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_OK);

   a.open_risk_money = 90.0;                    // 90 + 10 = 100: exact boundary allowed
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_OK);

   a.open_risk_money = 90.01;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_EXPOSURE_OVER);

   a.open_risk_money = 0.0;
   a.open_risk_unknown = 1;
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_EXPOSURE_UNKNOWN);

   // Unknown or inconsistent existing exposure fails closed even when the optional cap is off.
   MkParams(p);
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_EXPOSURE_UNKNOWN);
   a.open_risk_unknown = 0;
   a.open_positions = 1;
   a.open_risk_money = 0.0; // positive owned-position count cannot be paired with zero risk
   CHECK(Reason(p, q, s, a) == GBE_RISK_R_EXPOSURE_UNKNOWN);
}

void TestRiskAdapterPositionMath()
{
   Print("-- Risk adapter helpers: ownership, stops, daily cash classification and snapshot stability");
   SymbolSpec s;
   MkSpec(s);
   double money = -1.0;

   CHECK(CRiskAdapter::OwnsPosition("XAUUSD", 77, "XAUUSD", 77));
   CHECK(!CRiskAdapter::OwnsPosition("XAUUSD", 78, "XAUUSD", 77));
   CHECK(!CRiskAdapter::OwnsPosition("EURUSD", 77, "XAUUSD", 77));

   CHECK(CRiskAdapter::CalcPositionRisk(POSITION_TYPE_BUY, 0.10, 2000.0, 1999.0, s, money));
   CHECK_NEAR(money, 10.0, 1e-10);
   CHECK(CRiskAdapter::CalcPositionRisk(POSITION_TYPE_SELL, 0.10, 2000.0, 2001.0, s, money));
   CHECK_NEAR(money, 10.0, 1e-10);

   CHECK(!CRiskAdapter::CalcPositionRisk(POSITION_TYPE_BUY, 0.10, 2000.0, 0.0, s, money));
   CHECK(!CRiskAdapter::CalcPositionRisk(POSITION_TYPE_BUY, 0.10, 2000.0, 2001.0, s, money));
   CHECK(!CRiskAdapter::CalcPositionRisk(POSITION_TYPE_SELL, 0.10, 2000.0, 1999.0, s, money));
   CHECK(!CRiskAdapter::CalcPositionRisk(POSITION_TYPE_BUY, 0.0, 2000.0, 1999.0, s, money));

   SymbolSpec invalid = s;
   invalid.tick_size = 0.0;
   CHECK(!CRiskAdapter::CalcPositionRisk(POSITION_TYPE_BUY, 0.10, 2000.0, 1999.0, invalid, money));

   double contribution = 999.0;
   CHECK(CRiskAdapter::DailyDealContribution(DEAL_TYPE_BUY, -4.5, contribution));
   CHECK_NEAR(contribution, -4.5, 1e-12);
   CHECK(CRiskAdapter::DailyDealContribution(DEAL_TYPE_SELL, 8.0, contribution));
   CHECK_NEAR(contribution, 8.0, 1e-12);
   CHECK(CRiskAdapter::DailyDealContribution(DEAL_TYPE_BALANCE, 500.0, contribution));
   CHECK_NEAR(contribution, 0.0, 1e-12); // positive deposit cannot mask a loss
   CHECK(CRiskAdapter::DailyDealContribution(DEAL_TYPE_BALANCE, -25.0, contribution));
   CHECK_NEAR(contribution, -25.0, 1e-12); // negative withdrawal/charge is conservative loss
   CHECK(CRiskAdapter::DailyDealContribution(DEAL_TYPE_COMMISSION, -1.2, contribution));
   CHECK_NEAR(contribution, -1.2, 1e-12);

   CHECK(CRiskAdapter::AccountValuesStable(1000.0, 900.0, 700.0,
                                            1000.004, 900.0, 699.996));
   CHECK(!CRiskAdapter::AccountValuesStable(1000.0, 900.0, 700.0,
                                             1000.01, 900.0, 700.0));
}

void OnStart()
{
   g_tests_run = 0;
   g_tests_failed = 0;
   TestRiskInert();
   TestRiskNotConfigured();
   TestRiskSpec();
   TestRiskVolume();
   TestRiskStops();
   TestRiskExecutablePriceAndSlippage();
   TestRiskMoney();
   TestRiskGates();
   TestRiskMargin();
   TestRiskDuplicate();
   TestRiskCooldown();
   TestRiskProvenance();
   TestRiskDeterminism();
   TestRiskNormalize();
   TestRiskSpread();
   TestRiskMinRR();
   TestRiskDailyLoss();
   TestRiskExposure();
   TestRiskAdapterPositionMath();
   GBE_Summary();
}
