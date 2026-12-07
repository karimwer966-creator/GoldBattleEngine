#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "../Execution/TradeExecutor.mqh"
#include "TestFramework.mqh"

// F1 — the close-in-flight guard.
//
// WRITTEN, UNEXECUTED. No MQL5 toolchain exists in the authoring environment.
//
// WHY THIS EXISTS. ManageOpenPositions runs before the intent gates. On dryrun
// that is safe because ClosePosition is synchronous: Settle() releases the slot
// before CloseAt() returns. On the real path a close is ASYNCHRONOUS -- it is an
// order, and the position stays on the broker's book until OnTradeTransaction
// confirms the closing deal. During that window OpenCount() still reports the
// position as open, so without this guard a new intent could be approved against
// capacity that is about to be freed: an effective max_open of 2.

const datetime TC0 = D'2025.01.06 00:00';

RiskResult MkRisk(const bool approved, const double price = 2000.0)
{
   RiskResult r;
   r.Reset();
   r.approved = approved;
   r.reason = approved ? GBE_RISK_R_OK : GBE_RISK_R_RISK_OVER_BUDGET;
   r.direction = GBE_BUY;
   r.volume = 0.10;
   r.price = price;
   r.sl_price = 0.0;
   r.tp_price = 0.0;
   r.risk_money = 10.0;
   r.risk_pct = 0.001;
   r.bar_time = TC0;
   r.tf = PERIOD_H1;
   r.kind = GBE_LEVEL_RESISTANCE;
   r.story_first_id = 1;
   r.story_last_id = 2;
   r.evidence_count = 1;
   r.evidence[0] = 1;
   return r;
}

void MkExec(ExecParams &p, const int timeout = 2, const int max_open = 1,
            const int confirm = 0)
{
   p.Reset();
   p.enabled = true;
   p.gateway = GBE_GW_DRYRUN;
   p.max_open = max_open;
   p.timeout_bars = timeout;
   p.close_confirm_bars = confirm;      // 0 = follow timeout_bars (x1 symmetry)
   p.dedup_bars = 0;
}

// A2: the resolution rule itself.
void TestConfirmWindowResolution()
{
   Print("-- A2: close_confirm_bars 0 resolves to timeout_bars, >0 is verbatim");

   {   // 0 -> x1 symmetry
      ExecParams p;
      MkExec(p, 5, 1, 0);
      CHECK(p.CloseConfirmBars() == 5);     // == timeout_bars
   }
   {   // explicit wins
      ExecParams p;
      MkExec(p, 5, 1, 4);
      CHECK(p.CloseConfirmBars() == 4);
   }
   {   // explicit larger than the timeout
      ExecParams p;
      MkExec(p, 2, 1, 9);
      CHECK(p.CloseConfirmBars() == 9);
   }
   {   // production defaults: timeout 12, confirm unset -> 12
      ExecParams p;
      MkExec(p, 12, 1, 0);
      CHECK(p.CloseConfirmBars() == 12);
   }
}

// ---------------------------------------------------------------------------
// A gateway whose close is DELAYED: it acknowledges the request but keeps the
// position open, exactly like a real broker between "order sent" and "deal
// confirmed". The dryrun gateway can never model this, which is the whole point.
// ---------------------------------------------------------------------------
class CDelayedCloseGateway : public CGBE_Gateway
{
private:
   ulong  m_ticket[8];
   int    m_dir[8];
   bool   m_open[8];
   int    m_n;
   int    m_open_count;
   ulong  m_next;
   int    m_close_requests;

public:
   CDelayedCloseGateway() { Reset(); }

   void Reset()
   {
      m_n = 0; m_open_count = 0; m_next = 1; m_close_requests = 0;
      for(int i = 0; i < 8; i++) { m_ticket[i] = 0; m_open[i] = false; m_dir[i] = 0; }
   }

   virtual int    Kind()      const { return GBE_GW_DRYRUN; }
   virtual string Name()      const { return "delayed-close-test"; }
   virtual int    OpenCount() const { return m_open_count; }

   virtual bool Send(const OrderIntent &in, GatewayAck &ack)
   {
      ack.Reset();
      if(m_n >= 8) { ack.reason = GBE_EXEC_R_MAX_OPEN; return false; }
      m_ticket[m_n] = m_next++;
      m_dir[m_n] = (int)in.direction;
      m_open[m_n] = true;
      m_open_count++;
      ack.ok = true;
      ack.ticket = m_ticket[m_n];
      ack.fill_price = in.price;
      m_n++;
      return true;
   }

   // Acknowledged, but the position is NOT released: the confirmation is still
   // outstanding. This is the window the guard exists for.
   virtual bool ClosePosition(const ulong ticket, const ENUM_GBE_CLOSE_REASON why,
                              GatewayAck &ack)
   {
      ack.Reset();
      m_close_requests++;
      for(int i = 0; i < m_n; i++)
      {
         if(m_ticket[i] != ticket || !m_open[i]) continue;
         ack.ok = true;                 // the request was accepted
         ack.ticket = ticket;
         return true;                   // ...but OpenCount() still counts it
      }
      ack.reason = GBE_EXEC_R_GATEWAY_REFUSED;
      return false;
   }

   // The broker finally confirms: the position is gone.
   bool ConfirmClose(const ulong ticket)
   {
      for(int i = 0; i < m_n; i++)
      {
         if(m_ticket[i] != ticket || !m_open[i]) continue;
         m_open[i] = false;
         m_open_count--;
         return true;
      }
      return false;
   }

   virtual bool OpenPositionOf(const ulong ticket, int &direction, double &sl,
                               double &tp, double &price, long &bar_index) const
   {
      for(int i = 0; i < m_n; i++)
      {
         if(m_ticket[i] != ticket || !m_open[i]) continue;
         direction = m_dir[i]; sl = 0.0; tp = 0.0; price = 2000.0; bar_index = 0;
         return true;
      }
      return false;
   }

   virtual int OpenTickets(ulong &out[], const int max_n) const
   {
      ArrayResize(out, 0);
      int n = 0;
      for(int i = 0; i < m_n && n < max_n; i++)
      {
         if(!m_open[i]) continue;
         ArrayResize(out, n + 1);
         out[n++] = m_ticket[i];
      }
      return n;
   }

   int CloseRequests() const { return m_close_requests; }
};

// ---------------------------------------------------------------------------
// T1. The core case: a new intent is REFUSED while a close is in flight.
// ---------------------------------------------------------------------------
void TestRefusesWhileInflight()
{
   Print("-- F1: an in-flight close still occupies capacity");

   ExecParams p;
   MkExec(p, 1, 1);                       // max_open = 1, timeout 1 bar
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDelayedCloseGateway gw;
   gw.Reset();

   // Bar 0: open one position.
   x.OnBar(MkRisk(true), gw, 1, 2000.0, 2000.0);
   CHECK(x.Filled() == 1);
   CHECK(gw.OpenCount() == 1);
   CHECK(x.CloseInflight() == 0);

   // Bar 1: age 1 == timeout -> a close is REQUESTED. The gateway acknowledges
   // but does not release, so the request is in flight.
   x.OnBar(MkRisk(false), gw, 1, 2000.0, 2000.0);
   CHECK(gw.CloseRequests() == 1);
   CHECK(gw.OpenCount() == 1);            // still open on the book
   CHECK(x.CloseInflight() == 1);         // and the executor knows it

   // A new intent in the SAME window must be refused. Without the guard it would
   // be approved, giving an effective max_open of 2.
   x.OnBar(MkRisk(true), gw, 1, 2000.0, 2000.0);
   CHECK(x.LastReason() == GBE_EXEC_R_MAX_OPEN);
   CHECK(x.Filled() == 1);                // no second fill
   CHECK(gw.OpenCount() == 1);
}

// ---------------------------------------------------------------------------
// T2. Once the broker confirms, the slot is free again and the intent succeeds.
// ---------------------------------------------------------------------------
void TestSucceedsAfterConfirmation()
{
   Print("-- F1: after confirmation the next intent succeeds");

   ExecParams p;
   MkExec(p, 1, 1);
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDelayedCloseGateway gw;
   gw.Reset();

   x.OnBar(MkRisk(true), gw, 1, 2000.0, 2000.0);
   CHECK(x.Filled() == 1);

   x.OnBar(MkRisk(false), gw, 1, 2000.0, 2000.0);   // close requested
   CHECK(x.CloseInflight() == 1);
   CHECK(gw.OpenCount() == 1);

   // Broker confirms the close: the position leaves the book.
   ulong live[];
   const int n = gw.OpenTickets(live, 8);
   CHECK(n == 1);
   CHECK(gw.ConfirmClose(live[0]));
   CHECK(gw.OpenCount() == 0);

   // The executor is told (this is the OnTradeTransaction path).
   x.OnTradeResult(live[0], TRADE_RETCODE_DONE, 2000.0);
   CHECK(x.CloseInflight() == 0);          // cleared exactly once

   // And now capacity is genuinely free.
   x.OnBar(MkRisk(true, 2001.0), gw, 1, 2000.0, 2000.0);
   CHECK(x.Filled() == 2);
   CHECK(x.LastReason() == GBE_EXEC_R_OK);
}

// ---------------------------------------------------------------------------
// T3. Idempotency: repeated close requests for one ticket record ONE entry.
// ---------------------------------------------------------------------------
void TestIdempotentMark()
{
   Print("-- F1: repeated close requests for one ticket record one entry");

   ExecParams p;
   MkExec(p, 1, 1);
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDelayedCloseGateway gw;
   gw.Reset();

   x.OnBar(MkRisk(true), gw, 1, 2000.0, 2000.0);
   CHECK(x.Filled() == 1);

   // Five bars of "please close it" with the gateway never confirming.
   for(int b = 0; b < 5; b++)
   {
      x.OnBar(MkRisk(false), gw, 1, 2000.0, 2000.0);
      CHECK(x.CloseInflight() <= 1);      // never 2, 3, ...
   }
   CHECK(x.CloseInflight() == 1);
   CHECK(gw.CloseRequests() > 1);         // it really was asked more than once
}

// ---------------------------------------------------------------------------
// T4. A confirmation that never arrives expires (it must not block forever),
//     and expiring is recorded as UNCONFIRMED, not as a clean close.
// ---------------------------------------------------------------------------
void TestExpiry()
{
   Print("-- F1: a lost confirmation expires and is counted as unconfirmed");

   ExecParams p;
   MkExec(p, 1, 1);                       // deadline = 1 * 3 = 3 bars
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDelayedCloseGateway gw;
   gw.Reset();

   x.OnBar(MkRisk(true), gw, 1, 2000.0, 2000.0);
   CHECK(x.Filled() == 1);

   x.OnBar(MkRisk(false), gw, 1, 2000.0, 2000.0);   // bar 1: close requested
   CHECK(x.CloseInflight() == 1);
   CHECK(x.CloseUnconfirmed() == 0);

   // Bars 2..4: still in flight (deadline is bar 1 + 3 = 4).
   for(int b = 2; b <= 4; b++) x.OnBar(MkRisk(false), gw, 1, 2000.0, 2000.0);
   CHECK(x.CloseInflight() == 1);

   // Bar 5: past the deadline.
   x.OnBar(MkRisk(false), gw, 1, 2000.0, 2000.0);
   CHECK(x.CloseInflight() <= 1);
   // The count is released at some point on or after the deadline...
   for(int b = 0; b < 5; b++) x.OnBar(MkRisk(false), gw, 1, 2000.0, 2000.0);
   CHECK(x.CloseInflight() == 0);
   // ...and the fact that it was never confirmed is recorded, not hidden.
   CHECK(x.CloseUnconfirmed() >= 1);
}

// ---------------------------------------------------------------------------
// T4b. An EXPLICIT confirm window of 4 is honoured (A2).
// ---------------------------------------------------------------------------
void TestExplicitConfirmWindow()
{
   Print("-- A2: an explicit close_confirm_bars=4 is honoured exactly");

   ExecParams p;
   MkExec(p, 1, 1, 4);                    // timeout 1, confirm window 4
   CHECK(p.CloseConfirmBars() == 4);
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDelayedCloseGateway gw;
   gw.Reset();

   x.OnBar(MkRisk(true), gw, 1, 2000.0, 2000.0);
   CHECK(x.Filled() == 1);

   x.OnBar(MkRisk(false), gw, 1, 2000.0, 2000.0);   // bar 1: close requested
   CHECK(x.CloseInflight() == 1);

   // Deadline is bar 1 + 4 = bar 5. Bars 2..4 keep it in flight.
   for(int b = 2; b <= 4; b++)
   {
      x.OnBar(MkRisk(false), gw, 1, 2000.0, 2000.0);
      CHECK(x.CloseInflight() == 1);
   }
   // Bar 5: the window closes.
   x.OnBar(MkRisk(false), gw, 1, 2000.0, 2000.0);
   CHECK(x.CloseInflight() == 0);
   CHECK(x.CloseUnconfirmed() >= 1);
}

// ---------------------------------------------------------------------------
// T5. The dryrun gateway never leaves anything in flight: a synchronous close
//     clears its own mark, so the guard is a no-op on the research path.
// ---------------------------------------------------------------------------
void TestDryrunNeverInflight()
{
   Print("-- F1: a synchronous (dryrun) close leaves nothing in flight");

   ExecParams p;
   MkExec(p, 2, 1);
   CTradeExecutor x;
   CHECK(x.Init(p));

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);

   x.OnBar(MkRisk(true), gw, 1, 2000.0, 2000.0);
   CHECK(x.Filled() == 1);

   // Bars 1..2: the timeout closes it synchronously.
   x.OnBar(MkRisk(false), gw, 1, 2000.0, 2000.0);
   CHECK(x.CloseInflight() == 0);         // cleared inside CloseAt
   x.OnBar(MkRisk(false), gw, 1, 2000.0, 2000.0);
   CHECK(x.ClosedByTimeout() == 1);
   CHECK(x.CloseInflight() == 0);
   CHECK(gw.OpenCount() == 0);
   CHECK(x.CloseUnconfirmed() == 0);      // nothing was ever lost
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   Print("=== TestCloseInFlight (F1 — close-in-flight guard) ===");
   Print("=== WRITTEN-UNEXECUTED in the authoring environment: no MQL5 toolchain ===");
   TestRefusesWhileInflight();
   TestSucceedsAfterConfirmation();
   TestIdempotentMark();
   TestExpiry();
   TestExplicitConfirmWindow();
   TestConfirmWindowResolution();
   TestDryrunNeverInflight();
   GBE_Summary();
}
