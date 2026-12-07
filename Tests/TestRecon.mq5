#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "../Execution/TradeExecutor.mqh"
#include "../Execution/ExecLedger.mqh"
#include "../Execution/ExecState.mqh"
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

// A request the risk layer did not approve: the executor must not send.
RiskResult MkNotApproved(const datetime t)
{
   RiskResult r;
   r.Reset();
   r.approved = false;
   r.reason = GBE_RISK_R_NO_REQUEST;
   r.bar_time = t;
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

   // CB-08: retcode 0 means "the notification carried no answer". It must never
   // be read as a refusal, and it must be a final, never-retried state.
   CHECK(GBE_ExecStateFromRetcode(0) == GBE_TXN_UNKNOWN);
   CHECK(GBE_ExecStateFromRetcode(0) != GBE_TXN_REJECTED);
   CHECK(GBE_ExecStateIsFinal(GBE_ExecStateFromRetcode(0)));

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
   ulong  m_next;        // v5: a live reservation owns its ticket, so two
                         // accepted sends must never share one
   bool   m_cancel_ok;

public:
   CAckStub() { m_code = 0; m_ok = false; m_price = 0.0; m_next = 4242; m_cancel_ok = false; }
   void Config(const uint code, const bool ok, const double price)
   { m_code = code; m_ok = ok; m_price = price; }
   void ConfigCancel(const bool ok) { m_cancel_ok = ok; }

   virtual int    Kind() const { return GBE_GW_DRYRUN; }
   virtual string Name() const { return "ackstub"; }

   virtual bool Send(const OrderIntent &in, GatewayAck &ack)
   {
      ack.Reset();
      ack.code   = (int)m_code;
      ack.ok     = m_ok;
      // An accepted order gets a fresh ticket (a broker never reuses one). A
      // refusal keeps the fixed 4242 so that the "a refusal that came with a
      // ticket keeps it" rule stays covered.
      ack.ticket = m_ok ? m_next++ : 4242;
      ack.fill_price = m_price;
      if(!m_ok) ack.reason = GBE_EXEC_R_GATEWAY_REFUSED;
      return m_ok;
   }

   // Only the R5 sequence confirms a cancel; the default matches the base
   // gateway (not implemented), so every other test keeps its behaviour.
   virtual bool Cancel(const ulong ticket, GatewayAck &ack)
   {
      ack.Reset();
      ack.reason = m_cancel_ok ? GBE_EXEC_R_OK : GBE_EXEC_R_GATEWAY_NOT_IMPLEMENTED;
      return m_cancel_ok;
   }
};

// R3 only: a broker that (impossibly) hands one ticket to two orders. Real
// tickets are unique; this stub exists to prove the executor refuses to bind
// one ticket to two live reservations.
class CFixedTicketStub : public CGBE_Gateway
{
private:
   uint   m_code;
   bool   m_ok;
   double m_price;
   ulong  m_ticket;

public:
   CFixedTicketStub() { m_code = 0; m_ok = true; m_price = 0.0; m_ticket = 0; }
   void Config(const uint code, const bool ok, const double price, const ulong ticket)
   { m_code = code; m_ok = ok; m_price = price; m_ticket = ticket; }

   virtual int    Kind() const { return GBE_GW_DRYRUN; }
   virtual string Name() const { return "fixedticketstub"; }

   virtual bool Send(const OrderIntent &in, GatewayAck &ack)
   {
      ack.Reset();
      ack.code       = (int)m_code;
      ack.ok         = m_ok;
      ack.ticket     = m_ticket;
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

   // The stored floor is accepted only for a valid bar and exact, nonzero
   // fingerprints. A matching checksum still does not restore broker state.
   CHECK(CExecStateStore::MatchesConfig(0, 0xA1, 0xA1));
   CHECK(CExecStateStore::MatchesConfig(42, 0xA1, 0xA1));
   CHECK(!CExecStateStore::MatchesConfig(-1, 0xA1, 0xA1));
   CHECK(!CExecStateStore::MatchesConfig(42, 0, 0));
   CHECK(!CExecStateStore::MatchesConfig(42, 0xA1, 0xB2));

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

   // CB-01: the value the EA PERSISTS on deinit must be the absolute bar, not
   // the session-local counter. Bars() restarts at 0 every session, so saving
   // "Bars() - 1" here would write 0 after a single bar and the next session
   // would seed a floor BELOW bars it has already processed.
   CHECK(x.BarAbs() == 6);
   CHECK(x.BarAbs() == first.bar_index);   // what is saved == what the ledger used
   CHECK(x.Bars() - 1 == 0);               // the old save expression, for contrast
   CHECK(x.Bars() - 1 != x.BarAbs());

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
   CHECK(y.BarAbs() == 8);                 // two OnBar calls: 7 then 8, never regressing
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

   rg.Config(true, true, false, "XAUUSD", 12345);           // demo-only cannot be overridden
   CHECK(rg.Preflight(d) == GBE_EXEC_R_NOT_DEMO);

   rg.Config(true, true, true, "XAUUSD_suffix", 12345);     // suffix/non-XAUUSD symbols refused
   CHECK(rg.Preflight(d) == GBE_EXEC_R_SYMBOL_TRADE_DISABLED);

   rg.Config(true, true, true, "XAUUSD", 0);                 // magic 0 is a config error
   CHECK(rg.Preflight(d) == GBE_EXEC_R_NOT_CONFIGURED);

   // Phase 6: the magic gate now demands the EXACT production magic, so the old
   // stand-in 12345 stops at BAD_INTENT and can no longer reach the recovery gate.
   // That assertion had to be rewritten, not merely edited: it was asserting a
   // verdict from a configuration the gateway no longer accepts at all.
   rg.Config(true, true, true, "XAUUSD", 12345);
   CHECK(rg.Preflight(d) == GBE_EXEC_R_BAD_INTENT);            // Q19: not the required magic
   rg.Config(true, true, true, "XAUUSD", GBE_REQUIRED_MAGIC);
   CHECK(rg.Preflight(d) == GBE_EXEC_R_RECOVERY_NOT_SUPPORTED); // no broker-state restart recovery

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

   CRealGateway recovery_blocked;
   recovery_blocked.Config(true, true, true, "XAUUSD", GBE_REQUIRED_MAGIC);
   CHECK(!recovery_blocked.Send(in, ack));
   CHECK(ack.reason == GBE_EXEC_R_RECOVERY_NOT_SUPPORTED);

   // And Send() must refuse a wrong magic before it ever reaches the terminal:
   // this is the Q19 path that used to pass every gate and adopt foreign trades.
   CRealGateway wrong_magic;
   wrong_magic.Config(true, true, true, "XAUUSD", 12345);
   CHECK(!wrong_magic.Send(in, ack));
   CHECK(ack.reason == GBE_EXEC_R_BAD_INTENT);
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
   CHECK(!x.OnTradeResult(tk, 0, 0.0));
   CHECK(x.JournalAt(0, t));
   CHECK(t.state == GBE_TXN_ACCEPTED);
   CHECK(x.Rejected() == 0);
   CHECK(x.Unknown() == 0);
   CHECK(x.Filled() == 0);

   // The deal arrives: that IS the fill, even with no retcode at all.
   CHECK(x.OnDealFill(tk, (ulong)5001, 2000.25, 0.10) == GBE_DEAL_APPLIED);
   CHECK(x.JournalAt(0, t));
   CHECK(t.state == GBE_TXN_FILLED);
   CHECK_NEAR(t.fill_price, 2000.25, 1e-9);
   CHECK(x.Filled() == 1);
   CHECK(x.FilledDemo() == 1);
   CHECK(x.FilledMock() == 0);

   // The same deal twice is still one fill: the deal ticket is the key.
   CHECK(x.OnDealFill(tk, (ulong)5001, 2000.25, 0.10) == GBE_DEAL_DUPLICATE);
   CHECK(x.Filled() == 1);

   // A deal for a ticket we never opened is ignored.
   CHECK(x.OnDealFill((ulong)999999, (ulong)5002, 1.0, 1.0) == GBE_DEAL_NONE);
   CHECK(x.Filled() == 1);

   // A smaller deal is a partial fill, and a later refusal cannot undo it.
   x.OnBar(MkApproved(TC0 + 300, 2010.0), gw, 1);
   Transaction t1;
   CHECK(x.JournalAt(0, t1));
   const ulong tk1 = t1.ticket;
   CHECK(x.OnDealFill(tk1, (ulong)5003, 2010.5, 0.04) == GBE_DEAL_APPLIED);   // the intent was 0.10
   CHECK(x.JournalAt(0, t1));
   CHECK(t1.state == GBE_TXN_PARTIAL);
   CHECK_NEAR(t1.filled_volume, 0.04, 1e-12);
   CHECK(x.Partial() == 1);
   x.OnTradeResult(tk1, TRADE_RETCODE_REJECT, 0.0);
   CHECK(x.JournalAt(0, t1));
   CHECK(t1.state == GBE_TXN_PARTIAL);

   // The rest of the deal arrives: the intent is complete, counted once.
   CHECK(x.OnDealFill(tk1, (ulong)5004, 2010.6, 0.06) == GBE_DEAL_APPLIED);   // 0.04 + 0.06 = 0.10
   CHECK(x.JournalAt(0, t1));
   CHECK(t1.state == GBE_TXN_FILLED);
   CHECK_NEAR(t1.filled_volume, 0.10, 1e-12);
   CHECK(x.Partial() == 0);
   CHECK(x.Filled() == 2);

   // A duplicate of the last deal changes nothing.
   CHECK(x.OnDealFill(tk1, (ulong)5004, 2010.6, 0.06) == GBE_DEAL_DUPLICATE);
   CHECK(x.Filled() == 2);
}

// ---------------- 12. deal accounting: key, volume, late facts --------------
// A stub that issues distinct order tickets and never confirms a cancel, so a
// transaction can be driven into a real UNKNOWN outcome without a broker.
class CSeqStub : public CGBE_Gateway
{
private:
   ulong m_next;
   uint  m_code;
   bool  m_ok;

public:
   CSeqStub() { m_next = 1000; m_code = 0; m_ok = true; }
   void Config(const uint code, const bool ok) { m_code = code; m_ok = ok; }

   virtual int    Kind() const { return GBE_GW_DRYRUN; }
   virtual string Name() const { return "seqstub"; }

   virtual bool Send(const OrderIntent &in, GatewayAck &ack)
   {
      ack.Reset();
      ack.code = (int)m_code;
      ack.ok   = m_ok;
      if(!m_ok) { ack.reason = GBE_EXEC_R_GATEWAY_REFUSED; return false; }
      ack.ticket = m_next++;
      return true;
   }
};

long ReasonSum(CTradeExecutor &x)
{
   long s = 0;
   for(int r = 0; r < GBE_EXEC_MAX_REASONS; r++) s += x.ReasonCount(r);
   return s;
}

void TestDealAccounting()
{
   Print("-- Recon: deals are keyed, clamped and reconciled exactly once");

   // ---- duplicate partial / distinct partials ----------------------------
   ExecParams p;
   MkParamsC(p);
   CDryRunGateway gw;
   gw.SetFillEnabled(false);
   CTradeExecutor x;
   CHECK(x.Init(p));
   x.OnBar(MkApproved(TC0), gw, 1);
   Transaction t;
   CHECK(x.JournalAt(0, t));
   const ulong tk = t.ticket;
   CHECK(t.state == GBE_TXN_ACCEPTED);

   CHECK(x.OnDealFill(tk, (ulong)6001, 2000.50, 0.04) == GBE_DEAL_APPLIED);
   CHECK(x.JournalAt(0, t));
   CHECK(t.state == GBE_TXN_PARTIAL);
   CHECK_NEAR(t.filled_volume, 0.04, 1e-12);
   CHECK(x.Partial() == 1);

   // The same partial notification again is a duplicate, not more volume.
   CHECK(x.OnDealFill(tk, (ulong)6001, 2000.50, 0.04) == GBE_DEAL_DUPLICATE);
   CHECK(x.JournalAt(0, t));
   CHECK_NEAR(t.filled_volume, 0.04, 1e-12);
   CHECK(t.state == GBE_TXN_PARTIAL);
   CHECK(x.Partial() == 1 && x.Filled() == 0);
   CHECK(x.DealDuplicate() == 1);

   // Two DISTINCT partial fills accumulate: 0.04 + 0.03 + 0.03 = 0.10.
   CHECK(x.OnDealFill(tk, (ulong)6002, 2000.52, 0.03) == GBE_DEAL_APPLIED);
   CHECK(x.JournalAt(0, t));
   CHECK(t.state == GBE_TXN_PARTIAL);
   CHECK_NEAR(t.filled_volume, 0.07, 1e-12);
   CHECK(x.OnDealFill(tk, (ulong)6003, 2000.54, 0.03) == GBE_DEAL_APPLIED);
   CHECK(x.JournalAt(0, t));
   CHECK(t.state == GBE_TXN_FILLED);
   CHECK_NEAR(t.filled_volume, 0.10, 1e-12);
   CHECK(x.Partial() == 0 && x.Filled() == 1);
   CHECK(x.DealApplied() == 3);
   CHECK(ReasonSum(x) == x.Bars());

   // ---- overfill: the excess is recorded, never added to filled_volume ---
   CTradeExecutor y;
   CHECK(y.Init(p));
   CDryRunGateway gw2;
   gw2.SetFillEnabled(false);
   y.OnBar(MkApproved(TC0, 2005.0), gw2, 1);
   Transaction u;
   CHECK(y.JournalAt(0, u));
   const ulong tk2 = u.ticket;
   CHECK(y.OnDealFill(tk2, (ulong)6101, 2005.0, 0.06) == GBE_DEAL_APPLIED);
   CHECK(y.JournalAt(0, u));
   CHECK(u.state == GBE_TXN_PARTIAL);
   CHECK_NEAR(u.filled_volume, 0.06, 1e-12);

   // The broker reports 0.06 again on a NEW deal ticket: 0.04 fills, 0.02 is excess.
   CHECK(y.OnDealFill(tk2, (ulong)6102, 2005.1, 0.06) == GBE_DEAL_APPLIED);
   CHECK(y.JournalAt(0, u));
   CHECK(u.state == GBE_TXN_FILLED);
   CHECK_NEAR(u.filled_volume, 0.10, 1e-12);        // clamped, never 0.12
   CHECK_NEAR(u.overfill_volume, 0.02, 1e-12);      // recorded apart
   CHECK(y.Partial() == 0 && y.Filled() == 1);
   CHECK(y.Overfilled() == 1);
   CHECK_NEAR(y.OverfillVolume(), 0.02, 1e-12);

   // Duplicate after FILLED: nothing moves.
   CHECK(y.OnDealFill(tk2, (ulong)6102, 2005.1, 0.06) == GBE_DEAL_DUPLICATE);
   CHECK(y.JournalAt(0, u));
   CHECK_NEAR(u.filled_volume, 0.10, 1e-12);
   CHECK_NEAR(u.overfill_volume, 0.02, 1e-12);
   CHECK(y.Filled() == 1 && y.Overfilled() == 1);

   // A NEW deal after FILLED is still excess, and the transaction is not re-counted.
   CHECK(y.OnDealFill(tk2, (ulong)6103, 2005.2, 0.05) == GBE_DEAL_APPLIED);
   CHECK(y.JournalAt(0, u));
   CHECK(u.state == GBE_TXN_FILLED);
   CHECK_NEAR(u.filled_volume, 0.10, 1e-12);
   CHECK_NEAR(u.overfill_volume, 0.07, 1e-12);
   CHECK(y.Filled() == 1);
   CHECK(y.Overfilled() == 1);                      // one transaction, counted once

   // ---- exit deals and foreign deals change nothing ----------------------
   const long filled_before = y.Filled();
   CHECK(y.OnDealFill((ulong)999999, (ulong)6200, 2001.0, 0.10) == GBE_DEAL_NONE);   // unrelated
   CHECK(y.OnDealFill((ulong)0, (ulong)6201, 2001.0, 0.10) == GBE_DEAL_NONE);               // no order ticket
   CHECK(y.Filled() == filled_before);
   CHECK(y.JournalAt(0, u));
   CHECK(u.state == GBE_TXN_FILLED);
   CHECK_NEAR(u.filled_volume, 0.10, 1e-12);
   CHECK(y.DealUnmatched() == 1);
   CHECK(y.DealNoOrder() == 1);

   // An exit order is a DIFFERENT order ticket: it can never fill our entry.
   CTradeExecutor z;
   CHECK(z.Init(p));
   CDryRunGateway gw3;
   gw3.SetFillEnabled(false);
   z.OnBar(MkApproved(TC0, 2006.0), gw3, 1);
   Transaction v;
   CHECK(z.JournalAt(0, v));
   const ulong tk3 = v.ticket;
   CHECK(z.OnDealFill(tk3 + 1000, (ulong)6300, 2006.0, 0.10) == GBE_DEAL_NONE);      // the exit deal
   CHECK(z.JournalAt(0, v));
   CHECK(v.state == GBE_TXN_ACCEPTED);
   CHECK(z.Filled() == 0 && z.Partial() == 0);
   CHECK(z.DealUnmatched() == 1);

   // ---- a deal without a usable volume is not a fill ---------------------
   CHECK(z.OnDealFill(tk3, (ulong)6301, 2006.0, 0.0) == GBE_DEAL_REFUSED);
   CHECK(z.JournalAt(0, v));
   CHECK(v.state == GBE_TXN_ACCEPTED);              // unchanged: fail closed
   CHECK(z.Filled() == 0 && z.Partial() == 0);
   CHECK(z.DealNoVolume() == 1);
   CHECK(z.OnDealFill(tk3, (ulong)6301, 2006.0, 0.0) == GBE_DEAL_DUPLICATE);
   CHECK(z.DealNoVolume() == 1);

   // ---- a late deal after a timeout is reconciled exactly once -----------
   ExecParams pt;
   MkParamsC(pt, 8, 2, 0);                          // timeout = 2 bars
   CTradeExecutor w;
   CHECK(w.Init(pt));
   CSeqStub seq;                                    // distinct tickets, cancel never confirmed
   w.OnBar(MkApproved(TC0, 2010.0), seq, 1);         // bar 0: ticket 1000
   w.OnBar(MkApproved(TC0 + 300, 2011.0), seq, 1);   // bar 1: ticket 1001
   w.OnBar(MkApproved(TC0 + 600, 2012.0), seq, 1);   // bar 2: bar 0 ages out
   CHECK(w.Unknown() == 1);
   CHECK(w.Expired() == 0);
   Transaction late;
   CHECK(w.JournalAt(2, late));
   CHECK(late.state == GBE_TXN_UNKNOWN);
   CHECK(late.reason == GBE_EXEC_R_UNKNOWN_OUTCOME);
   const ulong tk_late = late.ticket;
   CHECK(tk_late == 1000);
   CHECK(w.ReasonCount(GBE_EXEC_R_UNKNOWN_OUTCOME) == 1);

   // The deal that was lost arrives: one fill, one bucket, no double count.
   CHECK(w.OnDealFill(tk_late, (ulong)7001, 2010.5, 0.10) == GBE_DEAL_APPLIED);
   CHECK(w.JournalAt(2, late));
   CHECK(late.state == GBE_TXN_FILLED);
   CHECK(late.reason == GBE_EXEC_R_OK);
   CHECK(w.Unknown() == 0);
   CHECK(w.Filled() == 1);
   CHECK(w.FilledDemo() == 1);
   CHECK(w.ReasonCount(GBE_EXEC_R_UNKNOWN_OUTCOME) == 0);
   CHECK(w.ReasonCount(GBE_EXEC_R_OK) == 3);        // the bar moved, it was not added
   CHECK(ReasonSum(w) == w.Bars());

   // The same deal again is a duplicate: still one fill.
   CHECK(w.OnDealFill(tk_late, (ulong)7001, 2010.5, 0.10) == GBE_DEAL_DUPLICATE);
   CHECK(w.Unknown() == 0 && w.Filled() == 1);

   // A late PARTIAL after UNKNOWN moves the bar into the partial bucket.
   CTradeExecutor q;
   CHECK(q.Init(pt));
   CSeqStub seq2;
   q.OnBar(MkApproved(TC0, 2020.0), seq2, 1);
   q.OnBar(MkApproved(TC0 + 300, 2021.0), seq2, 1);
   q.OnBar(MkApproved(TC0 + 600, 2022.0), seq2, 1);
   CHECK(q.Unknown() == 1);
   Transaction q0;
   CHECK(q.JournalAt(2, q0));
   CHECK(q0.state == GBE_TXN_UNKNOWN);
   CHECK(q.OnDealFill(q0.ticket, (ulong)7101, 2020.5, 0.04) == GBE_DEAL_APPLIED);
   CHECK(q.JournalAt(2, q0));
   CHECK(q0.state == GBE_TXN_PARTIAL);
   CHECK(q.Unknown() == 0);
   CHECK(q.Partial() == 1);
   CHECK(q.ReasonCount(GBE_EXEC_R_UNKNOWN_OUTCOME) == 0);
   CHECK(ReasonSum(q) == q.Bars());

   // The remainder completes it: PARTIAL -> FILLED moves both buckets.
   CHECK(q.OnDealFill(q0.ticket, (ulong)7102, 2020.6, 0.06) == GBE_DEAL_APPLIED);
   CHECK(q.JournalAt(2, q0));
   CHECK(q0.state == GBE_TXN_FILLED);
   CHECK(q.Partial() == 0);
   CHECK(q.Filled() == 1);
   CHECK(ReasonSum(q) == q.Bars());

   // ---- the deal memory is bounded: a full cache refuses, never guesses ---
   ExecParams pc;
   MkParamsC(pc);
   CTradeExecutor c;
   CHECK(c.Init(pc));
   CDryRunGateway gc;
   gc.SetFillEnabled(false);
   c.OnBar(MkApproved(TC0, 2030.0), gc, 1);
   Transaction tc;
   CHECK(c.JournalAt(0, tc));
   const ulong tk_cap = tc.ticket;
   for(int i = 0; i < GBE_EXEC_DEAL_CAP; i++)
      CHECK(c.OnDealFill(tk_cap, (ulong)(8000 + i), 2030.0, 0.004) == GBE_DEAL_APPLIED);
   CHECK(c.JournalAt(0, tc));
   CHECK(tc.state == GBE_TXN_PARTIAL);
   CHECK(tc.deal_n == GBE_EXEC_DEAL_CAP);
   CHECK(!tc.deal_overflow);
   CHECK_NEAR(tc.filled_volume, 0.064, 1e-9);
   CHECK(c.Partial() == 1);

   // One more DISTINCT deal cannot be keyed: refused, volume frozen, intent flagged.
   CHECK(c.OnDealFill(tk_cap, (ulong)8999, 2030.0, 0.004) == GBE_DEAL_REFUSED);
   CHECK(c.JournalAt(0, tc));
   CHECK(tc.deal_overflow);
   CHECK_NEAR(tc.filled_volume, 0.064, 1e-9);
   CHECK(c.DealRefused() == 1);
   CHECK(c.Partial() == 1);

   // A repeat of a deal we already hold is still a duplicate, not a refusal.
   CHECK(c.OnDealFill(tk_cap, (ulong)(8000 + GBE_EXEC_DEAL_CAP - 1), 2030.0, 0.004) == GBE_DEAL_DUPLICATE);
   CHECK(c.JournalAt(0, tc));
   CHECK_NEAR(tc.filled_volume, 0.064, 1e-9);
   CHECK(c.DealDuplicate() == 1);
   CHECK(c.DealRefused() == 1);

   // ---- a refusal is final: a deal does not revive a rejected intent -----
   CAckStub bad;
   bad.Config(TRADE_RETCODE_REJECT, false, 0.0);
   CTradeExecutor r;
   CHECK(r.Init(p));
   r.OnBar(MkApproved(TC0, 2040.0), bad, 1);
   Transaction tr;
   CHECK(r.JournalAt(0, tr));
   CHECK(tr.state == GBE_TXN_REJECTED);
   CHECK(tr.ticket == 4242);
   CHECK(r.OnDealFill(tr.ticket, (ulong)8100, 2040.0, 0.10) == GBE_DEAL_REFUSED);
   CHECK(r.JournalAt(0, tr));
   CHECK(tr.state == GBE_TXN_REJECTED);
   CHECK(r.Rejected() == 1 && r.Filled() == 0);
   CHECK(ReasonSum(r) == r.Bars());

   // ---- an intent filled by a retcode, then confirmed by a deal ----------
   ExecParams pa;
   MkParamsC(pa);
   CAckStub done;
   done.Config(TRADE_RETCODE_DONE, true, 2000.0);
   CTradeExecutor a;
   CHECK(a.Init(pa));
   a.OnBar(MkApproved(TC0, 2000.0), done, 1);
   Transaction ta;
   CHECK(a.JournalAt(0, ta));
   CHECK(ta.state == GBE_TXN_FILLED);
   CHECK(a.Filled() == 1 && a.FilledMock() == 1 && a.FilledDemo() == 0);
   CHECK(a.OnDealFill(ta.ticket, (ulong)8200, 2000.5, 0.10) == GBE_DEAL_APPLIED);
   CHECK(a.JournalAt(0, ta));
   CHECK(ta.state == GBE_TXN_FILLED);
   CHECK_NEAR(ta.filled_volume, 0.10, 1e-12);
   CHECK(a.Filled() == 1);                          // not counted twice
   CHECK(a.FilledDemo() == 0);                      // the classification did not flip
   CHECK(a.Overfilled() == 0);

   PrintFormat("   deals: applied=%I64d dup=%I64d refused=%I64d unmatched=%I64d no_order=%I64d no_vol=%I64d overfilled=%I64d excess=%.2f",
               x.DealApplied(), x.DealDuplicate(), c.DealRefused(), y.DealUnmatched(),
               y.DealNoOrder(), z.DealNoVolume(), y.Overfilled(), y.OverfillVolume());
}

// ---------------- R2. two accepted submissions, two tickets ----------------
// Guards the fixture itself: a mock that hands the same ticket to every order
// hides the very rule v5 added, and would silently turn later sends into
// UNKNOWN outcomes.
void TestTicketUniqueness()
{
   Print("-- Recon R2: two accepted submissions get distinct tickets, both filled");

   ExecParams p;
   MkParamsC(p);
   CAckStub gw;
   gw.Config(TRADE_RETCODE_DONE, true, 2000.0);
   CTradeExecutor x;
   CHECK(x.Init(p));

   x.OnBar(MkApproved(TC0, 2000.0), gw, 1);
   x.OnBar(MkApproved(TC0 + 300, 2001.0), gw, 1);

   CHECK(x.Filled() == 2);
   CHECK(x.FilledMock() == 2 && x.FilledDemo() == 0);
   CHECK(x.Partial() == 0 && x.Unknown() == 0 && x.Rejected() == 0);

   Transaction t0, t1;
   CHECK(x.JournalAt(0, t0));            // newest = the second submission
   CHECK(x.JournalAt(1, t1));            // older  = the first submission
   CHECK(t0.state == GBE_TXN_FILLED && t1.state == GBE_TXN_FILLED);
   CHECK(t0.ticket != 0 && t1.ticket != 0);
   CHECK(t0.ticket != t1.ticket);        // never one ticket for two orders
   CHECK(t0.ticket == t1.ticket + 1);    // and the fixture hands them out in order
}

// ---------------- R3. a duplicated live ticket is refused, not bound --------
// The rule is exercised on purpose here: today it is only exercised by accident
// when a fixture reuses a ticket, which is how four assertions went red.
void TestDuplicateTicketSafety()
{
   Print("-- Recon R3: a duplicated live ticket becomes UNKNOWN, the original survives");

   ExecParams p;
   MkParamsC(p);
   CFixedTicketStub gw;
   gw.Config(TRADE_RETCODE_DONE_PARTIAL, true, 2000.0, (ulong)7777);
   CTradeExecutor x;
   CHECK(x.Init(p));

   x.OnBar(MkApproved(TC0, 2000.0), gw, 1);
   CHECK(x.Partial() == 1 && x.Filled() == 0);
   CHECK(x.RegistryOpen() == 1 && x.RegistryReleased() == 0);

   // The same ticket for a second order: it is never bound to a second record.
   x.OnBar(MkApproved(TC0 + 300, 2001.0), gw, 1);
   CHECK(x.Partial() == 1);              // the original bucket is untouched
   CHECK(x.Filled() == 0);
   CHECK(x.Unknown() == 1);              // the duplicate is counted once
   CHECK(x.Rejected() == 0);
   CHECK(x.RegistryOpen() == 2);         // both reservations are still held
   CHECK(x.RegistryReleased() == 0);     // nothing was released

   Transaction t;
   CHECK(x.JournalAt(0, t));
   CHECK(t.state == GBE_TXN_UNKNOWN);
   CHECK(t.ticket == 0);                 // an ambiguous ticket is never stored

   // The original still answers to its own ticket: its deals still apply.
   CHECK(x.OnDealFill((ulong)7777, (ulong)9101, 2000.5, 0.05) == GBE_DEAL_APPLIED);
   CHECK(x.Partial() == 1 && x.Unknown() == 1);
   CHECK(x.OnDealFill((ulong)7777, (ulong)9102, 2000.6, 0.05) == GBE_DEAL_APPLIED);
   CHECK(x.Filled() == 1);
   CHECK(x.Partial() == 0);
   CHECK(x.Unknown() == 1);              // a stuck duplicate is not laundered
   CHECK(x.RegistryOpen() == 1);         // only the unresolved UNKNOWN remains
}

// ---------------- R4. an UNKNOWN stays open, bar after bar -----------------
void TestUnknownStaysOpen()
{
   Print("-- Recon R4: an UNKNOWN reservation stays open across bars");

   ExecParams p;
   MkParamsC(p);
   CAckStub gw;
   gw.Config(TRADE_RETCODE_REQUOTE, false, 0.0);   // no clean answer
   CTradeExecutor x;
   CHECK(x.Init(p));

   x.OnBar(MkApproved(TC0, 2000.0), gw, 1);
   CHECK(x.Unknown() == 1 && x.Rejected() == 0);
   CHECK(x.RegistryOpen() == 1);
   CHECK(x.RegistryReleased() == 0);

   // Four more bars with nothing approved: no new intent, no release.
   for(int k = 1; k <= 4; k++)
      x.OnBar(MkNotApproved(TC0 + 300 * k), gw, 1);

   CHECK(x.Unknown() == 1);              // never re-counted
   CHECK(x.Intents() == 1);              // and never retried
   CHECK(x.RegistryOpen() == 1);         // still held
   CHECK(x.RegistryReleased() == 0);     // never released
}

// ---------------- R5. counters conserve across a mixed sequence ------------
void TestCounterConservation()
{
   Print("-- Recon R5: counter conservation across FILLED/PARTIAL/REJECTED/UNKNOWN/EXPIRED");

   ExecParams p;
   MkParamsC(p, 8, 2, 0);                // a 2-bar timeout so the SENT can expire
   CAckStub gw;
   gw.ConfigCancel(true);                // this gateway confirms a cancel
   CTradeExecutor x;
   CHECK(x.Init(p));

   gw.Config(TRADE_RETCODE_DONE, true, 2000.0);           // -> FILLED
   x.OnBar(MkApproved(TC0, 2000.0), gw, 1);
   gw.Config(TRADE_RETCODE_DONE_PARTIAL, true, 2001.0);   // -> PARTIAL
   x.OnBar(MkApproved(TC0 + 300, 2001.0), gw, 1);
   gw.Config(TRADE_RETCODE_REJECT, false, 0.0);           // -> REJECTED
   x.OnBar(MkApproved(TC0 + 600, 2002.0), gw, 1);
   gw.Config(TRADE_RETCODE_REQUOTE, false, 0.0);          // -> UNKNOWN
   x.OnBar(MkApproved(TC0 + 900, 2003.0), gw, 1);
   gw.Config(TRADE_RETCODE_PLACED, true, 0.0);            // -> SENT, ages out later
   x.OnBar(MkApproved(TC0 + 1200, 2004.0), gw, 1);

   CHECK(x.Intents() == 5);
   CHECK(x.Filled() == 1);
   CHECK(x.Partial() == 1);
   CHECK(x.Rejected() == 1);
   CHECK(x.Unknown() == 1);
   CHECK(x.Expired() == 0);              // SENT is not an outcome yet

   // Two more bars, nothing approved: the PLACED order ages out and its
   // confirmed cancel becomes EXPIRED.
   x.OnBar(MkNotApproved(TC0 + 1500), gw, 1);
   x.OnBar(MkNotApproved(TC0 + 1800), gw, 1);

   CHECK(x.Expired() == 1);
   CHECK(x.Filled() == 1 && x.Partial() == 1 && x.Rejected() == 1 && x.Unknown() == 1);
   CHECK(x.Intents() == 5);              // nothing was re-sent
   // Conservation: every intent sits in exactly one outcome bucket.
   CHECK(x.Filled() + x.Partial() + x.Rejected() + x.Unknown() + x.Expired() == x.Intents());
}

// ---------------- CB-02: a send that yields no retcode is UNKNOWN, not a refusal ----
// WHO DECIDES: only the gateway knows whether the request ever left the terminal.
// A gateway that never sent (MAX_OPEN, ID_EXHAUSTED, a preflight refusal) reports
// a specific reason and no retcode, and that must stay a REJECTED refusal. A
// gateway that DID send and got no answer reports UNKNOWN_OUTCOME, and that must
// become an UNKNOWN transaction. CRealGateway now makes that distinction itself;
// these tests pin both arms of the executor's contract so a future gateway cannot
// collapse them back into one.
class CNoAnswerGateway : public CGBE_Gateway
{
public:
   virtual int    Kind() const { return GBE_GW_DRYRUN; }
   virtual string Name() const { return "noanswer"; }
   virtual bool   Send(const OrderIntent &in, GatewayAck &ack)
   {
      ack.Reset();
      ack.ok     = false;
      ack.code   = 0;                             // the server gave no answer
      ack.reason = GBE_EXEC_R_UNKNOWN_OUTCOME;    // what CRealGateway reports (CB-02)
      return false;
   }
};

// A gateway that refuses BEFORE sending: a genuine refusal, no retcode.
class CNeverSentGateway : public CGBE_Gateway
{
public:
   virtual int    Kind() const { return GBE_GW_DRYRUN; }
   virtual string Name() const { return "neversent"; }
   virtual bool   Send(const OrderIntent &in, GatewayAck &ack)
   {
      ack.Reset();
      ack.ok     = false;
      ack.code   = 0;
      ack.reason = GBE_EXEC_R_MAX_OPEN;           // provably never left the terminal
      return false;
   }
};

void TestNoRetcodeIsUnknown()
{
   Print("-- Recon: CB-02 no answer after sending is UNKNOWN; never-sent stays REJECTED");

   // --- arm 1: sent, no answer -> UNKNOWN, counted as unknown, never retried ---
   ExecParams p;
   MkParamsC(p, 8, 4, 0);
   CTradeExecutor x;
   CHECK(x.Init(p));

   CNoAnswerGateway gw;
   x.OnBar(MkApproved(TC0, 2000.0), gw, 1);

   CHECK(x.LastReason() == GBE_EXEC_R_UNKNOWN_OUTCOME);
   CHECK(x.Unknown() == 1);
   CHECK(x.Rejected() == 0);
   CHECK(x.Filled() == 0);

   // An unknown outcome is never retried: the same identity is refused.
   x.OnBar(MkApproved(TC0, 2000.0), gw, 1);
   CHECK(x.LastReason() == GBE_EXEC_R_IDENTITY_REPLAY);
   CHECK(x.Unknown() == 1);

   // And it is never released by age: the slot must stay open, because the order
   // may exist. MAX_OPEN then protects the account instead.
   x.OnBar(MkApproved(TC0 + 300, 2001.0), gw, 1);
   x.OnBar(MkApproved(TC0 + 600, 2002.0), gw, 1);
   x.OnBar(MkApproved(TC0 + 900, 2003.0), gw, 1);
   x.OnBar(MkApproved(TC0 + 1200, 2004.0), gw, 1);
   x.OnBar(MkApproved(TC0 + 1500, 2005.0), gw, 1);
   CHECK(x.Expired() == 0);                      // nothing was cancelled or aged out

   // --- arm 2: refused before sending -> REJECTED, NOT unknown ---
   CTradeExecutor y;
   CHECK(y.Init(p));
   CNeverSentGateway ns;
   y.OnBar(MkApproved(TC0, 2000.0), ns, 1);
   CHECK(y.LastReason() == GBE_EXEC_R_MAX_OPEN);
   CHECK(y.Rejected() == 1);                     // a real refusal
   CHECK(y.Unknown() == 0);                      // not an unknown outcome
   CHECK(y.Filled() == 0);
   // A refusal never blocks a retry of the same identity (different price here,
   // but the point is that nothing is left dangling).
   y.OnBar(MkApproved(TC0 + 300, 2001.0), ns, 1);
   CHECK(y.Rejected() == 2);
}

// ---------------- CB-09: "never sent" is not "timed out" ----------------
// Builds the branch through the registry, because no public executor flow can
// produce it today: OnBar always resolves a reservation in the same call, so a
// ticketless non-final reservation is DEFENSIVE state (a future async send path
// would produce it). The test does not pretend to drive ExpireOld; it pins the
// vocabulary and the pre-existing refusal behaviour, and it documents the
// unreachable branch honestly instead of claiming coverage for it.
void TestNeverSentIsNotTimeout()
{
   Print("-- Recon: CB-09 NEVER_SENT is a distinct reason, not TIMEOUT");

   // Distinct code, inside the reason table, and above every pre-existing value
   // (the enum is append-only and printed by name, so a collision would silently
   // relabel historical records).
   CHECK(GBE_EXEC_R_NEVER_SENT != GBE_EXEC_R_TIMEOUT);
   CHECK(GBE_EXEC_R_NEVER_SENT != GBE_EXEC_R_UNKNOWN_OUTCOME);
   CHECK(GBE_EXEC_R_NEVER_SENT == 22);
   CHECK(GBE_EXEC_R_NEVER_SENT < GBE_EXEC_MAX_REASONS);
   CHECK(GBE_EXEC_R_RECOVERY_NOT_SUPPORTED == 21);      // nothing below it moved

   // The state the branch exists for IS representable in the registry: a live
   // reservation with no ticket, in a non-final state.
   CActiveOrderRegistry rg;
   rg.Reset();
   const int slot = rg.Reserve((ulong)0xABCD, 0x11, 0x22, GBE_BUY, 0.10, GBE_GW_DRYRUN, 3, TC0);
   CHECK(slot >= 0);
   ActiveOrder e;
   CHECK(rg.Get(slot, e));
   CHECK(e.ticket == 0);                               // nothing reached the broker
   CHECK(e.state == GBE_TXN_PENDING);
   CHECK(!rg.Releasable(slot));                        // unresolved: must keep the slot

   // Regression: a preflight refusal stays a refusal, is counted, and is never
   // relabelled as an expiry.
   ExecParams p;
   MkParamsC(p, 8, 1, 0);                    // timeout = 1 bar
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDryRunGateway gw;
   gw.SetRejectNext(GBE_EXEC_R_PREFLIGHT_FAILED);
   x.OnBar(MkApproved(TC0, 2000.0), gw, 1);
   CHECK(x.LastReason() == GBE_EXEC_R_PREFLIGHT_FAILED);
   CHECK(x.Rejected() == 1);
   CHECK(x.ReasonCount(GBE_EXEC_R_NEVER_SENT) == 0);
   CHECK(x.ReasonCount(GBE_EXEC_R_TIMEOUT) == 0);

   // Terminal refusal is released on the next bar without inventing an expiry.
   x.OnBar(MkApproved(TC0 + 300, 2001.0), gw, 1);
   CHECK(x.ReasonCount(GBE_EXEC_R_NEVER_SENT) == 0);
   CHECK(x.ReasonCount(GBE_EXEC_R_TIMEOUT) == 0);
   CHECK(x.Expired() == 0);
   // LIMITATION (must stay visible): releasing the EXPIRED reason by ageing a
   // ticket-bearing order is NOT covered here, because CDryRunGateway opens
   // every order FILLED, so nothing ever lingers long enough to expire. That
   // path needs a gateway stub that acknowledges without filling.
}

// ---------------- CB-11: the reason table is a closed, bounded vocabulary ----
// m_reason[] is indexed by ENUM_GBE_EXEC_REASON in three places. Two of them
// already guard the index; EndBar() did not, so a foreign or negative code would
// have written outside the table. These assertions pin the table's shape so a
// future append cannot silently break the counting or the log vocabulary.
void TestReasonTable()
{
   Print("-- Recon: CB-11 reason vocabulary is contiguous and bounded");

   // Every value the enum defines must be unique and inside the table. Built by
   // hand because MQL5 has no enum reflection: if a code is added, this test is
   // meant to be edited alongside it.
   const int all[] = {
      GBE_EXEC_R_OK, GBE_EXEC_R_DISABLED, GBE_EXEC_R_NO_APPROVAL,
      GBE_EXEC_R_NOT_CONFIGURED, GBE_EXEC_R_BAD_INTENT, GBE_EXEC_R_GATEWAY_REFUSED,
      GBE_EXEC_R_GATEWAY_NOT_IMPLEMENTED, GBE_EXEC_R_GATEWAY_MISMATCH,
      GBE_EXEC_R_MAX_OPEN, GBE_EXEC_R_DUPLICATE_INTENT, GBE_EXEC_R_ID_EXHAUSTED,
      GBE_EXEC_R_TIMEOUT, GBE_EXEC_R_KILL_SWITCH, GBE_EXEC_R_REAL_SEND_LOCKED,
      GBE_EXEC_R_TRADE_NOT_ALLOWED, GBE_EXEC_R_NOT_DEMO,
      GBE_EXEC_R_SYMBOL_TRADE_DISABLED, GBE_EXEC_R_UNKNOWN_OUTCOME,
      GBE_EXEC_R_IDENTITY_REPLAY, GBE_EXEC_R_PREFLIGHT_FAILED,
      GBE_EXEC_R_REGISTRY_FULL, GBE_EXEC_R_RECOVERY_NOT_SUPPORTED,
      GBE_EXEC_R_NEVER_SENT
   };
   const int n = ArraySize(all);
   CHECK(n == GBE_EXEC_MAX_REASONS);          // no code without a table slot

   int bad_range = 0, dupes = 0;
   for(int i = 0; i < n; i++)
   {
      if(all[i] < 0 || all[i] >= GBE_EXEC_MAX_REASONS) bad_range++;
      for(int j = i + 1; j < n; j++) if(all[i] == all[j]) dupes++;
   }
   CHECK(bad_range == 0);
   CHECK(dupes == 0);

   // Every slot is reachable: the codes must cover 0..MAX-1 exactly once.
   bool seen[];
   ArrayResize(seen, GBE_EXEC_MAX_REASONS);
   ArrayInitialize(seen, false);
   for(int i = 0; i < n; i++)
      if(all[i] >= 0 && all[i] < GBE_EXEC_MAX_REASONS) seen[all[i]] = true;
   int holes = 0;
   for(int i = 0; i < GBE_EXEC_MAX_REASONS; i++) if(!seen[i]) holes++;
   CHECK(holes == 0);

   // ReasonCount must refuse anything outside the table instead of reading it.
   ExecParams p;
   MkParamsC(p);
   CTradeExecutor x;
   CHECK(x.Init(p));
   CHECK(x.ReasonCount(-1) == 0);
   CHECK(x.ReasonCount(GBE_EXEC_MAX_REASONS) == 0);
   CHECK(x.ReasonCount(GBE_EXEC_MAX_REASONS + 1000) == 0);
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
   TestDealAccounting();
   TestKillSwitch();
   TestTradeResults();
   TestRestartFloor();
   TestIdentity();
   TestRingWrap();
   TestNoLeak();
   TestTicketUniqueness();        // R2
   TestDuplicateTicketSafety();   // R3
   TestUnknownStaysOpen();        // R4
   TestCounterConservation();     // R5
   TestNoRetcodeIsUnknown();      // CB-02
   TestNeverSentIsNotTimeout();   // CB-09
   TestReasonTable();             // CB-11
   GBE_Summary();
}
