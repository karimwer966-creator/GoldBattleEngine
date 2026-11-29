#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "../Execution/TradeExecutor.mqh"
#include "../Execution/ExecLedger.mqh"
#include "../Execution/RealGateway.mqh"
#include "TestFramework.mqh"

// Failure, ambiguity, restart and duplicate-protection behaviour of the executor.
// Test data only: no terminal, no account, no broker.

const datetime TC0 = D'2025.01.06 00:00';

RiskResult MkApproved(const datetime t, const double price = 2000.0, const ENUM_GBE_DECISION dir = GBE_BUY)
{
   RiskResult r;
   r.Reset();
   r.approved = true;
   r.reason = GBE_RISK_R_OK;
   r.direction = dir;
   r.volume = 0.10;
   r.price = price;
   r.sl_price = (dir == GBE_BUY) ? (price - 1.0) : (price + 1.0);
   r.tp_price = 0.0;
   r.risk_money = 10.0;
   r.risk_pct = 0.001;
   r.bar_time = t;
   r.tf = PERIOD_H1;
   r.kind = GBE_LEVEL_RESISTANCE;
   r.evidence_count = 0;
   return r;
}

void MkParamsC(ExecParams &p, const int max_open = 8, const int timeout = 5,
               const int dedup = 0, const bool kill = false)
{
   p.Reset();
   p.enabled = true;
   p.gateway = GBE_GW_DRYRUN;
   p.max_open = max_open;
   p.timeout_bars = timeout;
   p.dedup_bars = dedup;
   p.kill_switch = kill;
}

int LastReasonOf(CTradeExecutor &x)
{
   return x.LastReason();
}

// ---------------- 1. broker retcode mapping ----------------
void TestRetcodeMapping()
{
   Print("-- Recon: retcode -> state, no guessing");

   CHECK(GBE_ExecStateFromRetcode(TRADE_RETCODE_DONE) == GBE_TXN_FILLED);
   CHECK(GBE_ExecStateFromRetcode(TRADE_RETCODE_DONE_PARTIAL) == GBE_TXN_PARTIAL);
   CHECK(GBE_ExecStateFromRetcode(TRADE_RETCODE_PLACED) == GBE_TXN_SENT);
   CHECK(GBE_ExecStateFromRetcode(TRADE_RETCODE_REQUOTE) == GBE_TXN_UNKNOWN);
   CHECK(GBE_ExecStateFromRetcode(TRADE_RETCODE_PRICE_CHANGED) == GBE_TXN_UNKNOWN);
   CHECK(GBE_ExecStateFromRetcode(TRADE_RETCODE_TIMEOUT) == GBE_TXN_UNKNOWN);
   CHECK(GBE_ExecStateFromRetcode(TRADE_RETCODE_CONNECTION) == GBE_TXN_UNKNOWN);
   CHECK(GBE_ExecStateFromRetcode(TRADE_RETCODE_INVALID_VOLUME) == GBE_TXN_REJECTED);
   CHECK(GBE_ExecStateFromRetcode(TRADE_RETCODE_NO_MONEY) == GBE_TXN_REJECTED);

   CHECK(GBE_ExecStateIsFinal(GBE_TXN_FILLED));
   CHECK(GBE_ExecStateIsFinal(GBE_TXN_PARTIAL));
   CHECK(GBE_ExecStateIsFinal(GBE_TXN_REJECTED));
   CHECK(GBE_ExecStateIsFinal(GBE_TXN_UNKNOWN));
   CHECK(!GBE_ExecStateIsFinal(GBE_TXN_ACCEPTED));
   CHECK(!GBE_ExecStateIsFinal(GBE_TXN_PENDING));
}

// A tiny gateway that answers with a chosen retcode: the only way to exercise
// the "the broker decides the state" rule without a broker.
class CAckStub : public CGBE_Gateway
{
private:
   uint   m_code;
   bool   m_ok;
   double m_price;

public:
   CAckStub() { m_code = 0; m_ok = false; m_price = 0.0; }
   void Config(const uint code, const bool ok, const double price)
   { m_code = code; m_ok = ok; m_price = price; }

   virtual int    Kind() const { return GBE_GW_DRYRUN; }
   virtual string Name() const { return "ackstub"; }

   virtual bool Send(const OrderIntent &in, GatewayAck &ack)
   {
      ack.Reset();
      ack.code   = (int)m_code;
      ack.ok     = m_ok;
      ack.ticket = 4242;
      ack.fill_price = m_price;
      if(!m_ok) ack.reason = GBE_EXEC_R_GATEWAY_REFUSED;
      return m_ok;
   }
};

// ---------------- 1b. the recorded state follows the broker retcode ----------
void TestAckStates()
{
   Print("-- Recon: the broker retcode decides the recorded state");

   ExecParams p;
   MkParamsC(p);
   CAckStub gw;
   CTradeExecutor x;
   CHECK(x.Init(p));

   gw.Config(TRADE_RETCODE_DONE_PARTIAL, true, 2000.0);
   x.OnBar(MkApproved(TC0, 2000.0), gw, 1);
   CHECK(LastReasonOf(x) == GBE_EXEC_R_OK);
   CHECK(x.Partial() == 1);
   CHECK(x.Filled() == 0);

   gw.Config(TRADE_RETCODE_DONE, true, 2001.0);
   x.OnBar(MkApproved(TC0 + 300, 2001.0), gw, 1);
   CHECK(x.Filled() == 1);

   gw.Config(TRADE_RETCODE_PLACED, true, 0.0);
   x.OnBar(MkApproved(TC0 + 600, 2002.0), gw, 1);
   Transaction t;
   CHECK(x.JournalAt(0, t));
   CHECK(t.state == GBE_TXN_SENT);

   // A requote is not a clean refusal: UNKNOWN, counted as such, never retried.
   gw.Config(TRADE_RETCODE_REQUOTE, false, 0.0);
   x.OnBar(MkApproved(TC0 + 900, 2003.0), gw, 1);
   CHECK(LastReasonOf(x) == GBE_EXEC_R_UNKNOWN_OUTCOME);
   CHECK(x.Unknown() == 1);
   CHECK(x.JournalAt(0, t));
   CHECK(t.state == GBE_TXN_UNKNOWN);
   CHECK(x.LedgerCount() >= 4);            // the attempt is remembered, so it cannot repeat
}

// ---------------- 2. kill switch is the first gate ----------------
void TestKillSwitch()
{
   Print("-- Recon: kill switch refuses everything, before any other gate");

   CDryRunGateway gw;
   ExecParams p;
   CTradeExecutor x;
   MkParamsC(p, 8, 5, 0, true);              // kill switch ON
   CHECK(x.Init(p));

   RiskResult r = MkApproved(TC0);
   x.OnBar(r, gw, 1);
   CHECK(LastReasonOf(x) == GBE_EXEC_R_KILL_SWITCH);
   CHECK(x.Intents() == 0 && x.Filled() == 0);
   CHECK(gw.OpenCount() == 0);

   // Even a broken intent cannot bypass it.
   r.volume = 0.0;
   x.OnBar(r, gw, 1);
   CHECK(LastReasonOf(x) == GBE_EXEC_R_KILL_SWITCH);
}

// ---------------- 3. transaction answers: fill, partial, unknown, reject ----
void TestTradeResults()
{
   Print("-- Recon: broker answers update the transaction, never re-send it");

   CDryRunGateway gw;
   gw.SetFillEnabled(false);                 // acknowledged, no fill: stays ACCEPTED
   ExecParams p;
   CTradeExecutor x;
   MkParamsC(p);
   CHECK(x.Init(p));

   // bar 0: accepted (no fill)
   x.OnBar(MkApproved(TC0), gw, 1);
   CHECK(LastReasonOf(x) == GBE_EXEC_R_OK);
   Transaction t0;
   CHECK(x.JournalAt(0, t0));
   CHECK(t0.state == GBE_TXN_ACCEPTED);

   // broker says DONE -> filled, exactly once
   x.OnTradeResult(t0.ticket, TRADE_RETCODE_DONE, 2000.5);
   CHECK(x.Filled() == 1);
   CHECK(x.JournalAt(0, t0));
   CHECK(t0.state == GBE_TXN_FILLED);
   CHECK_NEAR(t0.fill_price, 2000.5, 1e-9);

   x.OnTradeResult(t0.ticket, TRADE_RETCODE_DONE, 2000.5);   // same answer again
   CHECK(x.Filled() == 1);                                   // no double count

   // A final state is not overwritten by a later refusal.
   x.OnTradeResult(t0.ticket, TRADE_RETCODE_REJECT, 0.0);
   CHECK(x.JournalAt(0, t0));
   CHECK(t0.state == GBE_TXN_FILLED);

   // bar 1: accepted again, then an unknown server outcome
   x.OnBar(MkApproved(TC0 + 300, 2010.0), gw, 1);
   Transaction t1;
   CHECK(x.JournalAt(0, t1));
   CHECK(t1.state == GBE_TXN_ACCEPTED);
   x.OnTradeResult(t1.ticket, TRADE_RETCODE_REQUOTE, 0.0);
   CHECK(x.Unknown() == 1);
   CHECK(x.JournalAt(0, t1));
   CHECK(t1.state == GBE_TXN_UNKNOWN);
   CHECK(t1.reason == GBE_EXEC_R_UNKNOWN_OUTCOME);

   // bar 2: accepted, then a partial fill
   x.OnBar(MkApproved(TC0 + 600, 2020.0), gw, 1);
   Transaction t2;
   CHECK(x.JournalAt(0, t2));
   x.OnTradeResult(t2.ticket, TRADE_RETCODE_DONE_PARTIAL, 2020.0);
   CHECK(x.Partial() == 1);
   CHECK(x.JournalAt(0, t2));
   CHECK(t2.state == GBE_TXN_PARTIAL);

   PrintFormat("   results: filled=%I64d partial=%I64d unknown=%I64d rejected=%I64d",
               x.Filled(), x.Partial(), x.Unknown(), x.Rejected());
}

// ---------------- 4. restart floor ----------------
void TestRestartFloor()
{
   Print("-- Recon: a resumed session cannot re-process an old bar");

   CDryRunGateway gw;
   ExecParams p;
   CTradeExecutor x;
   MkParamsC(p);
   CHECK(x.Init(p));

   // The previous session ended at bar 5 with this identity.
   const ulong id_old = 0x1122334455667788;
   x.SeedRestart(5, id_old);
   CHECK(x.FloorBar() == 5);
   CHECK(x.LedgerCount() == 1);

   // The floor is enforced by the ledger itself: nothing at or below it passes,
   // for the remembered identity or for any other one.
   CExecLedger guard;
   guard.Reset();
   guard.SeedRestart(5, id_old);
   CHECK(!guard.Allow(id_old, 5));
   CHECK(!guard.Allow((ulong)0x1234, 5));
   CHECK(!guard.Allow((ulong)0x1234, 2));
   CHECK(guard.Allow((ulong)0x1234, 6));

   // The resumed session continues the global bar count, so its first bar is
   // bar 6 of the run and can never sit below the floor.
   x.OnBar(MkApproved(TC0 + 6 * 300, 2006.0), gw, 1);
   CHECK(LastReasonOf(x) == GBE_EXEC_R_OK);
   Transaction first;
   CHECK(x.JournalAt(0, first));
   CHECK(first.bar_index == 6);
   CHECK(x.Filled() == 1);

   // A second engine seeded with the state of the session that just processed
   // bar 6 must refuse bar 6 and accept bar 7: that is the restart contract.
   CTradeExecutor y;
   CHECK(y.Init(p));
   Transaction last;
   CHECK(x.JournalAt(0, last));
   y.SeedRestart(6, last.identity);
   y.OnBar(MkApproved(TC0 + 6 * 300, 2006.0), gw, 1);
   CHECK(LastReasonOf(y) == GBE_EXEC_R_IDENTITY_REPLAY);
   CHECK(y.Intents() == 0);
   y.OnBar(MkApproved(TC0 + 7 * 300, 2007.0), gw, 1);
   CHECK(LastReasonOf(y) == GBE_EXEC_R_OK);
   CHECK(y.LedgerCount() == 2);
}

// ---------------- 5. identity is stable and reproducible ----------------
void TestIdentity()
{
   Print("-- Recon: the decision identity is stable and bar-dependent");

   CDryRunGateway gw;
   ExecParams p;
   CTradeExecutor x;
   MkParamsC(p, 8, 5, 0);
   CHECK(x.Init(p));

   x.OnBar(MkApproved(TC0, 2000.0, GBE_BUY), gw, 1);
   Transaction a;
   Transaction b;
   CHECK(x.JournalAt(0, a));
   CHECK(a.identity != 0);

   // Same decision in a second engine -> same identity.
   CTradeExecutor y;
   CHECK(y.Init(p));
   y.OnBar(MkApproved(TC0, 2000.0, GBE_BUY), gw, 1);
   CHECK(y.JournalAt(0, b));
   CHECK(b.identity == a.identity);

   // A different bar, price or direction -> different identity.
   CTradeExecutor z;
   CHECK(z.Init(p));
   z.OnBar(MkApproved(TC0 + 300, 2000.0, GBE_BUY), gw, 1);
   Transaction c;
   CHECK(z.JournalAt(0, c));
   CHECK(c.identity != a.identity);

   CTradeExecutor w;
   CHECK(w.Init(p));
   w.OnBar(MkApproved(TC0, 2000.0, GBE_SELL), gw, 1);
   Transaction d;
   CHECK(w.JournalAt(0, d));
   CHECK(d.identity != a.identity);
}

// ---------------- 6. duplicate protection across a journal wrap ----------------
void TestRingWrap()
{
   Print("-- Recon: the diagnostic ring wrapping must not re-open an old intent");

   CDryRunGateway gw;
   ExecParams p;
   CTradeExecutor x;
   MkParamsC(p, 5000, 3, 0);
   CHECK(x.Init(p));

   // 70 bars: more than the 64-slot journal, so the first entries are gone.
   for(int i = 0; i < 70; i++)
   {
      x.OnBar(MkApproved(TC0 + i * 300, 2000.0 + (double)i), gw, 1);
      Transaction t;
      if(x.JournalAt(0, t) && t.state == GBE_TXN_FILLED)
      {
         GatewayAck ack;
         ack.Reset();
         gw.Cancel(t.ticket, ack);
      }
   }
   CHECK(x.Filled() == 70);
   CHECK(x.Overwritten() > 0);

   // The very first decision is no longer visible in the ring...
   bool found_first = false;
   for(int k = 0; k < GBE_EXEC_JOURNAL_CAP; k++)
   {
      Transaction t;
      if(!x.JournalAt(k, t)) break;
      if(t.identity == 0) continue;
      if(t.intent.price == 2000.0) found_first = true;
   }
   CHECK(!found_first);                                  // evicted from the ring

   // ...and it still cannot be executed again: the ledger is the protection.
   CTradeExecutor y;
   CHECK(y.Init(p));
   // re-run the whole session in the SAME engine is not possible, so prove the
   // ledger directly: an identity that was already stored is refused.
   y.OnBar(MkApproved(TC0, 2000.0), gw, 1);
   CHECK(LastReasonOf(y) == GBE_EXEC_R_OK);
   Transaction once;
   CHECK(y.JournalAt(0, once));
   CHECK(once.identity != 0);

   // Same identity, later bar: refused by the ledger (not by the ring).
   CTradeExecutor q;
   CHECK(q.Init(p));
   q.SeedRestart(-1, once.identity);
   q.OnBar(MkApproved(TC0, 2000.0), gw, 1);
   CHECK(LastReasonOf(q) == GBE_EXEC_R_IDENTITY_REPLAY);
   CHECK(q.Intents() == 0);
}

// ---------------- 7. sum of the gates: nothing leaks ----------------
void TestNoLeak()
{
   Print("-- Recon: refused submissions never reach the gateway");

   CDryRunGateway gw;
   ExecParams p;
   CTradeExecutor x;
   MkParamsC(p, 1, 5, 0);
   CHECK(x.Init(p));

   RiskResult r = MkApproved(TC0);
   x.OnBar(r, gw, 1);
   CHECK(x.Filled() == 1);

   // second bar: max_open blocks it
   x.OnBar(MkApproved(TC0 + 300, 2010.0), gw, 1);
   CHECK(LastReasonOf(x) == GBE_EXEC_R_MAX_OPEN);

   // no approval at all
   RiskResult no;
   no.Reset();
   x.OnBar(no, gw, 1);
   CHECK(LastReasonOf(x) == GBE_EXEC_R_NO_APPROVAL);

   CHECK(gw.OpenCount() == 1);                 // only the first one ever reached it
   CHECK(x.Intents() == 1);
}

// ---------------- 8. the real gateway refuses with the shipped defaults ------
void TestRealGatewayGuards()
{
   Print("-- Recon: the real gateway cannot send, and the lock is checked first");

   CRealGateway rg;                       // defaults: lock OFF, allow OFF, magic 0
   CHECK(rg.Locked());
   CHECK(!rg.Allowed());
   CHECK(rg.Kind() == GBE_GW_REAL);

   string d = "";
   CHECK(rg.Preflight(d) == GBE_EXEC_R_REAL_SEND_LOCKED);   // no platform read yet
   CHECK(StringLen(d) > 0);

   rg.Config(true, false, true, "XAUUSD", 12345);            // lock open, owner switch off
   CHECK(rg.Preflight(d) == GBE_EXEC_R_REAL_SEND_LOCKED);

   rg.Config(true, true, true, "XAUUSD", 0);                 // magic 0 is a config error
   CHECK(rg.Preflight(d) == GBE_EXEC_R_NOT_CONFIGURED);

   // Send() with the lock closed must fail before touching the terminal.
   OrderIntent in;
   in.Reset();
   in.direction = GBE_BUY;
   in.volume = 0.10;
   in.price = 2000.0;
   in.sl_price = 1999.0;
   CRealGateway locked;                    // defaults again
   GatewayAck ack;
   CHECK(!locked.Send(in, ack));
   CHECK(ack.reason == GBE_EXEC_R_REAL_SEND_LOCKED);
}

// ---------------- 9. fills are classified, timeouts are honest --------------
void TestFillClassAndTimeout()
{
   Print("-- Recon: mock vs demo fills, and a timeout never assumes the cancel worked");

   ExecParams p;
   MkParamsC(p, 8, 2, 0);                  // timeout = 2 bars
   CTradeExecutor x;
   CHECK(x.Init(p));

   CAckStub gw;
   gw.Config(TRADE_RETCODE_PLACED, true, 0.0);       // accepted, no fill
   x.OnBar(MkApproved(TC0, 2000.0), gw, 1);
   Transaction t;
   CHECK(x.JournalAt(0, t));
   CHECK(t.state == GBE_TXN_SENT);
   CHECK(t.gw_kind == GBE_GW_DRYRUN);               // classification is recorded

   x.OnBar(MkApproved(TC0 + 300, 2001.0), gw, 1);
   x.OnBar(MkApproved(TC0 + 600, 2002.0), gw, 1);   // the first one ages out here
   CHECK(x.Expired() == 0);                         // cancel not confirmed -> not "expired"
   CHECK(x.Unknown() == 1);                         // it is an UNKNOWN outcome
   CHECK(x.Unknown() >= 1);

   // A gateway that does confirm the cancel produces EXPIRED instead.
   ExecParams p2;
   MkParamsC(p2, 8, 2, 0);
   CTradeExecutor y;
   CHECK(y.Init(p2));
   CDryRunGateway dry;
   dry.SetFillEnabled(false);                       // acknowledged, no fill, ticket issued
   y.OnBar(MkApproved(TC0, 2000.0), dry, 1);
   CHECK(y.JournalAt(0, t));
   CHECK(t.state == GBE_TXN_ACCEPTED);
   y.OnBar(MkApproved(TC0 + 300, 2001.0), dry, 1);
   y.OnBar(MkApproved(TC0 + 600, 2002.0), dry, 1);
   CHECK(y.Expired() == 1);
   CHECK(y.Unknown() == 0);

   // Filled-by-mock is counted separately from filled-by-broker.
   ExecParams p3;
   MkParamsC(p3);
   CTradeExecutor z;
   CHECK(z.Init(p3));
   CDryRunGateway g2;
   z.OnBar(MkApproved(TC0, 2000.0), g2, 1);
   CHECK(z.Filled() == 1);
   CHECK(z.FilledMock() == 1);
   CHECK(z.FilledDemo() == 0);
}

// ---------------- 11. a deal is a fact, an empty answer is not --------------
void TestDealsAndEmptyAnswers()
{
   Print("-- Recon: a deal is a fact, an empty answer changes nothing");

   ExecParams p;
   MkParamsC(p);
   CDryRunGateway gw;
   gw.SetFillEnabled(false);                 // acknowledged with a ticket, not filled
   CTradeExecutor x;
   CHECK(x.Init(p));

   x.OnBar(MkApproved(TC0), gw, 1);
   Transaction t;
   CHECK(x.JournalAt(0, t));
   CHECK(t.state == GBE_TXN_ACCEPTED);
   const ulong tk = t.ticket;

   // An ORDER_UPDATE style notification without a retcode is not an answer.
   x.OnTradeResult(tk, 0, 0.0);
   CHECK(x.JournalAt(0, t));
   CHECK(t.state == GBE_TXN_ACCEPTED);
   CHECK(x.Rejected() == 0);
   CHECK(x.Unknown() == 0);
   CHECK(x.Filled() == 0);

   // The deal arrives: that IS the fill, even with no retcode at all.
   x.OnDealFill(tk, 2000.25, 0.10);
   CHECK(x.JournalAt(0, t));
   CHECK(t.state == GBE_TXN_FILLED);
   CHECK_NEAR(t.fill_price, 2000.25, 1e-9);
   CHECK(x.Filled() == 1);
   CHECK(x.FilledDemo() == 1);
   CHECK(x.FilledMock() == 0);

   // The same deal twice is still one fill.
   x.OnDealFill(tk, 2000.25, 0.10);
   CHECK(x.Filled() == 1);

   // A deal for a ticket we never opened is ignored.
   x.OnDealFill((ulong)999999, 1.0, 1.0);
   CHECK(x.Filled() == 1);

   // A smaller deal is a partial fill, and a later refusal cannot undo it.
   x.OnBar(MkApproved(TC0 + 300, 2010.0), gw, 1);
   Transaction t1;
   CHECK(x.JournalAt(0, t1));
   const ulong tk1 = t1.ticket;
   x.OnDealFill(tk1, 2010.5, 0.04);          // the intent was 0.10
   CHECK(x.JournalAt(0, t1));
   CHECK(t1.state == GBE_TXN_PARTIAL);
   CHECK(x.Partial() == 1);
   x.OnTradeResult(tk1, TRADE_RETCODE_REJECT, 0.0);
   CHECK(x.JournalAt(0, t1));
   CHECK(t1.state == GBE_TXN_PARTIAL);

   // The rest of the deal arrives: the intent is complete, counted once.
   x.OnDealFill(tk1, 2010.6, 0.06);          // 0.04 + 0.06 = 0.10
   CHECK(x.JournalAt(0, t1));
   CHECK(t1.state == GBE_TXN_FILLED);
   CHECK(x.Partial() == 0);
   CHECK(x.Filled() == 2);

   // A duplicate of the last deal changes nothing.
   x.OnDealFill(tk1, 2010.6, 0.06);
   CHECK(x.Filled() == 2);
}

void OnStart()
{
   g_tests_run = 0;
   g_tests_failed = 0;
   TestRetcodeMapping();
   TestAckStates();
   TestRealGatewayGuards();
   TestFillClassAndTimeout();
   TestDealsAndEmptyAnswers();
   TestKillSwitch();
   TestTradeResults();
   TestRestartFloor();
   TestIdentity();
   TestRingWrap();
   TestNoLeak();
   GBE_Summary();
}
