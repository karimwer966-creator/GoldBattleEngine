#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "../Execution/TradeExecutor.mqh"
#include "TestFramework.mqh"

// Test data only: this file drives the executor with fixed numbers and the
// in-memory gateway. No broker, no terminal, no account is involved.

const datetime TE0 = D'2025.01.06 00:00';

RiskResult MkRisk(const bool approved, const ENUM_GBE_DECISION dir = GBE_BUY,
                  const double vol = 0.10, const double price = 2000.0,
                  const double sl = 1999.0, const double tp = 2000.5,
                  const datetime t = 0)          // 0 = TE0 (a const global is not a valid default argument)
{
   RiskResult r;
   r.Reset();
   r.approved = approved;
   r.reason = approved ? GBE_RISK_R_OK : GBE_RISK_R_RISK_OVER_BUDGET;
   r.direction = dir;
   r.volume = vol;
   r.price = price;
   r.sl_price = sl;
   r.tp_price = tp;
   r.risk_money = 10.0;
   r.risk_pct = 0.001;
   r.bar_time = (t == 0) ? TE0 : t;
   r.tf = PERIOD_H1;
   r.kind = GBE_LEVEL_RESISTANCE;
   r.story_first_id = 701;
   r.story_last_id = 709;
   r.evidence_count = 2;
   r.evidence[0] = 701;
   r.evidence[1] = 709;
   return r;
}

void MkExec(ExecParams &p, const bool enabled = true, const int gw = GBE_GW_DRYRUN,
            const int max_open = 2, const int timeout = 5, const int dedup = 0)
{
   p.Reset();
   p.enabled = enabled;
   p.gateway = gw;
   p.max_open = max_open;
   p.timeout_bars = timeout;
   p.dedup_bars = dedup;
}

class CSendCounterGateway : public CGBE_Gateway
{
private:
   int m_sends;
public:
   CSendCounterGateway() { m_sends = 0; }
   virtual int Kind() const { return GBE_GW_DRYRUN; }
   virtual string Name() const { return "send-counter-test"; }
   virtual bool Send(const OrderIntent &in, GatewayAck &ack)
   {
      m_sends++;
      ack.Reset();
      ack.ok = true;
      ack.ticket = (ulong)m_sends;
      ack.fill_price = in.price;
      return true;
   }
   int Sends() const { return m_sends; }
};

int LastExecReason(CTradeExecutor &x)
{
   return x.LastReason();
}

bool LastIs(const CTradeExecutor &x, const ENUM_GBE_TXN_STATE st)
{
   Transaction t;
   if(!x.JournalAt(0, t)) return false;
   return (t.state == st);
}

// ---------------- 1. inert by default ----------------
void TestExecInert()
{
   Print("-- Exec: disabled layer, and no approval to execute");

   ExecParams p;
   MkExec(p, false);
   CTradeExecutor x;
   CHECK(x.Init(p));
   CDryRunGateway gw;
   RiskResult r = MkRisk(true);
   x.OnBar(r, gw, 1234);
   CHECK(LastExecReason(x) == GBE_EXEC_R_DISABLED);
   CHECK(x.Intents() == 0 && x.Filled() == 0);
   CHECK(gw.OpenCount() == 0);
   CHECK(!x.HasLast());

   MkExec(p, true);
   CHECK(x.Init(p));
   RiskResult no = MkRisk(false);
   CSendCounterGateway spy;
   x.OnBar(no, spy, 1234);
   CHECK(LastExecReason(x) == GBE_EXEC_R_NO_APPROVAL);
   CHECK(x.Intents() == 0);
   CHECK(spy.Sends() == 0); // rejected RiskResult cannot reach any gateway Send

   PrintFormat("   open=%d filled=%I64d gateway_sends=%d", gw.OpenCount(), x.Filled(), spy.Sends());
}

// ---------------- 2. parameters ----------------
void TestExecParams()
{
   Print("-- Exec: parameter validation");

   ExecParams p;
   CTradeExecutor x;
   MkExec(p); p.max_open = -1;      CHECK(!x.Init(p));
   MkExec(p); p.timeout_bars = -1;  CHECK(!x.Init(p));
   MkExec(p); p.dedup_bars = -1;    CHECK(!x.Init(p));
   MkExec(p); p.gateway = 99;       CHECK(!x.Init(p));
   MkExec(p); p.gateway = -1;       CHECK(!x.Init(p));

   MkExec(p); p.gateway = GBE_GW_NONE;  CHECK(x.Init(p));   // structurally valid, refused at run time
   MkExec(p); p.gateway = GBE_GW_LIVE;  CHECK(x.Init(p));
   MkExec(p);                            CHECK(x.Init(p));
}

// ---------------- 3. nothing configured ----------------
void TestExecNotConfigured()
{
   Print("-- Exec: missing limits are refused, not defaulted");

   CDryRunGateway gw;
   RiskResult r = MkRisk(true);
   ExecParams p;
   CTradeExecutor x;

   MkExec(p); p.max_open = 0;        CHECK(x.Init(p));
   x.OnBar(r, gw, 1);
   CHECK(LastExecReason(x) == GBE_EXEC_R_NOT_CONFIGURED);

   MkExec(p); p.timeout_bars = 0;    CHECK(x.Init(p));
   x.OnBar(r, gw, 1);
   CHECK(LastExecReason(x) == GBE_EXEC_R_NOT_CONFIGURED);

   MkExec(p); p.gateway = GBE_GW_NONE; CHECK(x.Init(p));
   x.OnBar(r, gw, 1);
   CHECK(LastExecReason(x) == GBE_EXEC_R_NOT_CONFIGURED);

   CHECK(gw.OpenCount() == 0);
}

// ---------------- 4. the gateway in hand must be the configured one ----------------
void TestExecMismatch()
{
   Print("-- Exec: configured gateway kind must match the object");

   CGBE_Gateway base;                 // Kind() = NONE
   CLiveGateway live;                 // Kind() = LIVE
   RiskResult r = MkRisk(true);

   ExecParams p;
   CTradeExecutor x;
   MkExec(p, true, GBE_GW_DRYRUN);    // configured dry-run...
   CHECK(x.Init(p));
   x.OnBar(r, live, 1);               // ...but handed the live one
   CHECK(LastExecReason(x) == GBE_EXEC_R_GATEWAY_MISMATCH);
   CHECK(x.Rejected() == 0 && x.Intents() == 0);

   MkExec(p, true, GBE_GW_DRYRUN);
   CHECK(x.Init(p));
   x.OnBar(r, base, 1);
   CHECK(LastExecReason(x) == GBE_EXEC_R_GATEWAY_MISMATCH);
}

// ---------------- 5. unusable intent ----------------
void TestExecBadIntent()
{
   Print("-- Exec: an unusable approved result is refused, never repaired");

   CDryRunGateway gw;
   ExecParams p;
   CTradeExecutor x;
   RiskResult r;

   MkExec(p); CHECK(x.Init(p));
   r = MkRisk(true); r.volume = 0.0;  x.OnBar(r, gw, 1);
   CHECK(LastExecReason(x) == GBE_EXEC_R_BAD_INTENT);

   MkExec(p); CHECK(x.Init(p));
   r = MkRisk(true); r.sl_price = 0.0;  x.OnBar(r, gw, 1);
   CHECK(LastExecReason(x) == GBE_EXEC_R_BAD_INTENT);

   MkExec(p); CHECK(x.Init(p));
   r = MkRisk(true); r.price = 0.0;     x.OnBar(r, gw, 1);
   CHECK(LastExecReason(x) == GBE_EXEC_R_BAD_INTENT);

   MkExec(p); CHECK(x.Init(p));
   r = MkRisk(true, GBE_WATCH);         x.OnBar(r, gw, 1);
   CHECK(LastExecReason(x) == GBE_EXEC_R_BAD_INTENT);

   CHECK(gw.OpenCount() == 0 && x.Intents() == 0);
}

// ---------------- 6. position cap from the gateway ----------------
void TestExecMaxOpen()
{
   Print("-- Exec: max_open is enforced from the gateway's own count");

   CDryRunGateway gw;
   ExecParams p;
   CTradeExecutor x;
   MkExec(p, true, GBE_GW_DRYRUN, 1, 5, 0);   // one open at most
   CHECK(x.Init(p));

   RiskResult r = MkRisk(true, GBE_BUY, 0.10, 2000.0, 1999.0, 0.0, TE0);
   x.OnBar(r, gw, 1);                             // bar 0
   CHECK(LastExecReason(x) == GBE_EXEC_R_OK);
   CHECK(LastIs(x, GBE_TXN_FILLED));
   CHECK(gw.OpenCount() == 1);

   RiskResult r2 = MkRisk(true, GBE_SELL, 0.10, 2010.0, 2011.0, 0.0, TE0 + 300);
   x.OnBar(r2, gw, 1);                            // bar 1
   CHECK(LastExecReason(x) == GBE_EXEC_R_MAX_OPEN);
   CHECK(x.Filled() == 1);

   // Cancel at the gateway frees the slot again.
   Transaction t;
   CHECK(x.JournalAt(0, t));
   GatewayAck ack;
   ack.Reset();
   CHECK(gw.Cancel(t.ticket, ack));
   RiskResult r3 = MkRisk(true, GBE_SELL, 0.10, 2010.0, 2011.0, 0.0, TE0 + 600);
   x.OnBar(r3, gw, 1);                            // bar 2
   CHECK(LastExecReason(x) == GBE_EXEC_R_OK);
   CHECK(x.Filled() == 2);
}

// ---------------- 7. duplicate intents ----------------
void TestExecDuplicate()
{
   Print("-- Exec: same level and direction inside the dedup window");

   CDryRunGateway gw;
   ExecParams p;
   CTradeExecutor x;
   MkExec(p, true, GBE_GW_DRYRUN, 10, 5, 3);   // dedup 3 bars
   CHECK(x.Init(p));
   for(int i = 0; i < 4; i++)
   {
      RiskResult r = MkRisk(true, GBE_BUY, 0.10, 2000.0, 1999.0, 2000.5, TE0 + i * 300);
      x.OnBar(r, gw, 1);
      if(i == 0)                          CHECK(LastExecReason(x) == GBE_EXEC_R_OK);
      else if(i < 3)                      CHECK(LastExecReason(x) == GBE_EXEC_R_DUPLICATE_INTENT);
      else                                CHECK(LastExecReason(x) == GBE_EXEC_R_OK);
   }
   CHECK(x.Filled() == 2);
   CHECK(x.ReasonCount(GBE_EXEC_R_DUPLICATE_INTENT) == 2);

   // Opposite direction on the same level is a different intent.
   RiskResult s = MkRisk(true, GBE_SELL, 0.10, 2000.0, 1999.0, 2000.5, TE0 + 4 * 300);
   x.OnBar(s, gw, 1);
   CHECK(LastExecReason(x) == GBE_EXEC_R_OK);
}

// ---------------- 8. gateway refusal ----------------
void TestExecGatewayRefusal()
{
   Print("-- Exec: a gateway refusal is recorded, not retried");

   CDryRunGateway gw;
   ExecParams p;
   CTradeExecutor x;
   MkExec(p, true, GBE_GW_DRYRUN, 4, 5, 0);
   CHECK(x.Init(p));
   RiskResult r = MkRisk(true, GBE_BUY, 0.10, 2000.0, 1999.0, 0.0, TE0);

   gw.SetRejectNext(GBE_EXEC_R_GATEWAY_REFUSED);
   x.OnBar(r, gw, 1);
   CHECK(LastExecReason(x) == GBE_EXEC_R_GATEWAY_REFUSED);
   CHECK(x.Rejected() == 1 && x.Intents() == 1 && x.Filled() == 0);
   CHECK(LastIs(x, GBE_TXN_REJECTED));
   CHECK(gw.OpenCount() == 0);

   // A refusal never blocks the next attempt.
   RiskResult r2 = MkRisk(true, GBE_BUY, 0.10, 2000.0, 1999.0, 0.0, TE0 + 300);
   x.OnBar(r2, gw, 1);
   CHECK(LastExecReason(x) == GBE_EXEC_R_OK);
   CHECK(x.Filled() == 1);
}

// ---------------- 9. the live gateway does not exist ----------------
void TestExecLiveNotImplemented()
{
   Print("-- Exec: live gateway refuses everything, by design");

   CLiveGateway live;
   ExecParams p;
   CTradeExecutor x;
   MkExec(p, true, GBE_GW_LIVE, 2, 5, 0);
   CHECK(x.Init(p));
   RiskResult r = MkRisk(true);
   x.OnBar(r, live, 1);
   CHECK(LastExecReason(x) == GBE_EXEC_R_GATEWAY_NOT_IMPLEMENTED);
   CHECK(x.Rejected() == 1 && x.Filled() == 0);
   CHECK(live.OpenCount() == 0);
}

// ---------------- 10. the dry run really fills ----------------
void TestExecDryRun()
{
   Print("-- Exec: dry-run gateway issues a ticket and fills at the intent price");

   CDryRunGateway gw;
   ExecParams p;
   CTradeExecutor x;
   MkExec(p, true, GBE_GW_DRYRUN, 2, 5, 0);
   CHECK(x.Init(p));

   RiskResult r = MkRisk(true, GBE_SELL, 0.37, 1990.25, 1991.25, 0.0);
   x.OnBar(r, gw, 777);
   CHECK(LastExecReason(x) == GBE_EXEC_R_OK);
   CHECK(x.Intents() == 1 && x.Filled() == 1);

   Transaction t;
   CHECK(x.JournalAt(0, t));
   CHECK(t.state == GBE_TXN_FILLED);
   CHECK(t.ticket == 1);                       // first ticket of a fresh gateway
   CHECK_NEAR(t.fill_price, 1990.25, 1e-9);
   CHECK(t.intent.direction == GBE_SELL);
   CHECK_NEAR(t.intent.volume, 0.37, 1e-12);   // copied, never recomputed
   CHECK_NEAR(t.intent.sl_price, 1991.25, 1e-9);
   CHECK_NEAR(t.intent.price, 1990.25, 1e-9);
   CHECK(t.intent.symbol_hash == 777);
   CHECK(t.intent.story_first_id == 701 && t.intent.story_last_id == 709);
   CHECK(t.intent.evidence_count == 2);
   CHECK(t.intent.evidence[0] == 701 && t.intent.evidence[1] == 709);
   CHECK(t.id == 1);
   CHECK(gw.OpenCount() == 1);
   CHECK_NEAR(gw.PriceOf(1), 1990.25, 1e-9);
}

// ---------------- 11. acknowledged but not filled, then expired ----------------
void TestExecTimeout()
{
   Print("-- Exec: an unfilled transaction ages out and is cancelled at the gateway");

   CDryRunGateway gw;
   gw.SetFillEnabled(false);                   // acknowledged without a fill price
   ExecParams p;
   CTradeExecutor x;
   MkExec(p, true, GBE_GW_DRYRUN, 5, 2, 0);     // timeout 2 bars
   CHECK(x.Init(p));
   x.OnBar(MkRisk(true, GBE_BUY, 0.10, 2000.0, 1999.0, 0.0, TE0), gw, 1);          // bar 0
   CHECK(LastExecReason(x) == GBE_EXEC_R_OK);
   CHECK(LastIs(x, GBE_TXN_ACCEPTED));
   CHECK(x.Filled() == 0 && x.Expired() == 0);

   x.OnBar(MkRisk(true, GBE_BUY, 0.10, 2001.0, 2000.0, 0.0, TE0 + 300), gw, 1);    // bar 1
   CHECK(LastIs(x, GBE_TXN_ACCEPTED));
   CHECK(x.Expired() == 0);

   x.OnBar(MkRisk(true, GBE_BUY, 0.10, 2002.0, 2001.0, 0.0, TE0 + 600), gw, 1);    // bar 2: bar 0 ages out
   CHECK(x.Expired() == 1);
   CHECK(x.ReasonCount(GBE_EXEC_R_TIMEOUT) == 1);

   Transaction old;
   CHECK(x.JournalAt(2, old));                 // the third oldest is the bar-0 transaction
   CHECK(old.state == GBE_TXN_EXPIRED);
   CHECK(old.reason == GBE_EXEC_R_TIMEOUT);

   PrintFormat("   expired=%I64d open=%d", x.Expired(), gw.OpenCount());
}

// ---------------- 12. journal ring ----------------
void TestExecJournal()
{
   Print("-- Exec: fixed journal keeps the last 64 and counts overwrites");

   CDryRunGateway gw;
   ExecParams p;
   CTradeExecutor x;
   MkExec(p, true, GBE_GW_DRYRUN, 500, 5, 0);
   CHECK(x.Init(p));

   const int bars = GBE_EXEC_JOURNAL_CAP + 6;
   for(int i = 0; i < bars; i++)
   {
      RiskResult r = MkRisk(true, GBE_BUY, 0.10, 2000.0 + (double)i, 1999.0, 0.0, TE0 + i * 300);
      x.OnBar(r, gw, 1);
      Transaction t;
      if(x.JournalAt(0, t) && t.state == GBE_TXN_FILLED)
      {
         GatewayAck ack;
         ack.Reset();
         gw.Cancel(t.ticket, ack);              // free the slot so the ring, not the cap, is tested
      }
   }
   CHECK(x.Filled() == bars);
   CHECK(x.Overwritten() == 6);

   Transaction newest;
   Transaction oldest;
   Transaction gone;
   CHECK(x.JournalAt(0, newest));
   CHECK(newest.id == (ulong)bars);
   CHECK(x.JournalAt(GBE_EXEC_JOURNAL_CAP - 1, oldest));
   CHECK(oldest.id == (ulong)(bars - GBE_EXEC_JOURNAL_CAP + 1));
   CHECK(!x.JournalAt(GBE_EXEC_JOURNAL_CAP, gone));

   PrintFormat("   journal: newest id=%I64u oldest kept id=%I64u overwritten=%I64d",
               newest.id, oldest.id, x.Overwritten());
}

// ---------------- 13. determinism ----------------
void TestExecDeterminism()
{
   Print("-- Exec: same sequence twice -> same journal counts and same fp");

   ExecParams p;
   MkExec(p, true, GBE_GW_DRYRUN, 3, 4, 0);

   CTradeExecutor a, b;
   CDryRunGateway ga, gb;
   CHECK(a.Init(p));
   CHECK(b.Init(p));

   const int bars = 120;
   for(int i = 0; i < bars; i++)
   {
      const double px = 2000.0 + (double)(i % 4);
      const ENUM_GBE_DECISION dir = ((i % 3) == 0) ? GBE_SELL : GBE_BUY;
      RiskResult r = MkRisk(true, dir, 0.20, px, px - 1.0, px + 1.0, TE0 + i * 300);
      a.OnBar(r, ga, 4242);
      b.OnBar(r, gb, 4242);
      // keep the gateways from filling up so both runs see the same state
      Transaction ta;
      if(a.JournalAt(0, ta) && ta.state == GBE_TXN_FILLED)
      {
         GatewayAck ka;
         ka.Reset();
         ga.Cancel(ta.ticket, ka);
      }
      Transaction tb;
      if(b.JournalAt(0, tb) && tb.state == GBE_TXN_FILLED)
      {
         GatewayAck kb;
         kb.Reset();
         gb.Cancel(tb.ticket, kb);
      }
   }

   CHECK(a.Bars() == bars && b.Bars() == bars);
   CHECK(a.Filled() == b.Filled());
   CHECK(a.Rejected() == b.Rejected());
   CHECK(a.Intents() == b.Intents());
   CHECK(a.Fp() == b.Fp());
   CHECK(a.ReasonCount(GBE_EXEC_R_OK) == a.Filled());

   const ulong before = a.Fp();
   a.Reset();
   CHECK(a.Bars() == 0 && a.Filled() == 0 && a.Intents() == 0);
   CTradeExecutor fresh;
   CHECK(fresh.Init(p));
   CHECK(a.Fp() == fresh.Fp());
   CHECK(a.Fp() != before);

   ExecParams other;
   MkExec(other, true, GBE_GW_DRYRUN, 4, 4, 0);
   CTradeExecutor o;
   CHECK(o.Init(other));
   CHECK(o.Fp() != fresh.Fp());

   PrintFormat("   walk: bars=%I64d intents=%I64d filled=%I64d rejected=%I64d",
               b.Bars(), b.Intents(), b.Filled(), b.Rejected());
}

void OnStart()
{
   g_tests_run = 0;
   g_tests_failed = 0;
   TestExecInert();
   TestExecParams();
   TestExecNotConfigured();
   TestExecMismatch();
   TestExecBadIntent();
   TestExecMaxOpen();
   TestExecDuplicate();
   TestExecGatewayRefusal();
   TestExecLiveNotImplemented();
   TestExecDryRun();
   TestExecTimeout();
   TestExecJournal();
   TestExecDeterminism();
   GBE_Summary();
}
