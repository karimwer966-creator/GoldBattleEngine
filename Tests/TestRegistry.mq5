#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "../Execution/ActiveOrderRegistry.mqh"
#include "../Execution/TradeExecutor.mqh"
#include "../Execution/ExecLedger.mqh"
#include "TestFramework.mqh"

// D5 — Active Order Registry.
// Test data only: no terminal order, no account, no broker. Every "fill" below
// comes from a stub gateway, so nothing here proves broker behaviour.

const datetime TR0 = D'2025.02.03 00:00';

RiskResult Rk(const datetime t, const double price, const ENUM_GBE_DECISION dir = GBE_BUY,
              const double volume = 0.10)
{
   RiskResult r;
   r.Reset();
   r.approved = true;
   r.reason = GBE_RISK_R_OK;
   r.direction = dir;
   r.volume = volume;
   r.price = price;
   r.sl_price = (dir == GBE_BUY) ? (price - 1.0) : (price + 1.0);
   r.tp_price = 0.0;
   r.bar_time = t;
   r.tf = PERIOD_H1;
   r.kind = GBE_LEVEL_RESISTANCE;
   r.evidence_count = 0;
   return r;
}

void Params(ExecParams &p, const int max_open, const int timeout)
{
   p.Reset();
   p.enabled = true;
   p.gateway = GBE_GW_DRYRUN;
   p.max_open = max_open;
   p.timeout_bars = timeout;
   p.dedup_bars = 0;
   p.kill_switch = false;
}

ulong FirstTicketOf(CTradeExecutor &x)
{
   for(int i = 0; i < x.RegistryCapacity(); i++)
   {
      ActiveOrder e;
      if(x.RegistryAt(i, e) && e.bar_index == 0) return e.ticket;
   }
   return 0;
}

int SlotInState(CTradeExecutor &x, const ENUM_GBE_TXN_STATE st)
{
   for(int i = 0; i < x.RegistryCapacity(); i++)
   {
      ActiveOrder e;
      if(x.RegistryAt(i, e) && e.state == st) return i;
   }
   return -1;
}

// Gateway that acknowledges, never fills and never confirms a cancel: every
// reservation stays unresolved, which is what most registry tests need.
class CQuietStub : public CGBE_Gateway
{
private:
   ulong m_next;
   long  m_calls;

public:
   CQuietStub() { m_next = 5000; m_calls = 0; }
   long Calls() const { return m_calls; }

   virtual int    Kind() const { return GBE_GW_DRYRUN; }
   virtual string Name() const { return "quiet"; }

   virtual bool Send(const OrderIntent &in, GatewayAck &ack)
   {
      m_calls++;
      ack.Reset();
      ack.ok = true;
      ack.ticket = m_next++;
      return true;                     // acknowledged, no retcode, no fill price
   }
};

// Looks into the executor while it is being called: that is how "reservation
// before submission" is proven rather than assumed.
class CProbeStub : public CGBE_Gateway
{
private:
   CTradeExecutor *m_ex;
   ulong           m_next;
   long            m_calls;
   bool            m_saw_pending;
   int             m_count_at_send;

public:
   CProbeStub()
   {
      m_ex = NULL; m_next = 7000; m_calls = 0; m_saw_pending = false; m_count_at_send = -1;
   }
   void Attach(CTradeExecutor &x) { m_ex = &x; }
   long Calls() const { return m_calls; }
   bool SawPending() const { return m_saw_pending; }
   int  CountAtSend() const { return m_count_at_send; }

   virtual int    Kind() const { return GBE_GW_DRYRUN; }
   virtual string Name() const { return "probe"; }

   virtual bool Send(const OrderIntent &in, GatewayAck &ack)
   {
      m_calls++;
      ack.Reset();
      ack.ok = true;
      ack.ticket = m_next++;
      if(m_ex != NULL)
      {
         m_count_at_send = m_ex.RegistryCount();
         for(int i = 0; i < m_ex.RegistryCapacity(); i++)
         {
            ActiveOrder e;
            if(!m_ex.RegistryAt(i, e)) continue;
            if(e.state == GBE_TXN_PENDING && e.identity == in.identity) m_saw_pending = true;
         }
      }
      return true;
   }
};

// Hands out the SAME order ticket every time: the registry must never let two
// reservations share one broker identity.
class CFixedTicketStub : public CGBE_Gateway
{
public:
   virtual int    Kind() const { return GBE_GW_DRYRUN; }
   virtual string Name() const { return "fixedticket"; }
   virtual bool Send(const OrderIntent &in, GatewayAck &ack)
   {
      ack.Reset();
      ack.ok = true;
      ack.ticket = 42;
      return true;
   }
};

// ---------------- 1. registry core: reserve, lookup, no overwrite ----------
void TestRegistryCore()
{
   Print("-- Registry: reserve, exact lookup, duplicate identity, stale write");

   CActiveOrderRegistry reg;
   CHECK(reg.Count() == 0);
   CHECK(reg.Capacity() == GBE_EXEC_REGISTRY_CAP);
   CHECK(reg.Capacity() > GBE_EXEC_JOURNAL_CAP);       // the journal can never bound it
   CHECK(reg.HasRoom());

   const int a = reg.Reserve(0xAAAA, 0x11, 7, GBE_BUY, 0.10, GBE_GW_REAL, 10, TR0);
   const int b = reg.Reserve(0xBBBB, 0x11, 7, GBE_SELL, 0.20, GBE_GW_REAL, 11, TR0 + 300);
   CHECK(a >= 0 && b >= 0 && a != b);
   CHECK(reg.Count() == 2);
   CHECK(reg.Reserved() == 2);

   CHECK(reg.SetOutcome(a, 900, GBE_TXN_ACCEPTED, GBE_EXEC_R_OK, 0.0, 0, 1));
   CHECK(reg.SetOutcome(b, 901, GBE_TXN_ACCEPTED, GBE_EXEC_R_OK, 0.0, 1, 2));
   CHECK(reg.FindByTicket(900) == a);
   CHECK(reg.FindByTicket(901) == b);
   CHECK(reg.FindByTicket(902) == -1);
   CHECK(reg.FindByTicket(0) == -1);                   // a zero ticket never matches
   CHECK(reg.FindByIdentity(0xAAAA) == a);
   CHECK(reg.FindByIdentity(0xCCCC) == -1);

   CHECK(reg.TicketHeld(900, b));                      // another slot owns it
   CHECK(!reg.TicketHeld(900, a));                     // the owner itself does not
   CHECK(!reg.TicketHeld(902, a));

   CHECK(reg.Reserve(0xAAAA, 0x11, 7, GBE_BUY, 0.10, GBE_GW_REAL, 12, TR0) == -1);
   CHECK(reg.Duplicate() == 1);                        // counted, not silently ignored
   CHECK(reg.Count() == 2);                            // and it consumed nothing

   ActiveOrder e;
   CHECK(reg.Get(a, e));
   CHECK(reg.Release(a) == false);                     // ACCEPTED is not terminal
   e.state = GBE_TXN_ACCEPTED;
   CHECK(reg.Put(a, e));
   CHECK(reg.FindByTicket(900) == a);

   reg.Reset();
   CHECK(reg.Count() == 0 && reg.Reserved() == 0 && reg.Full() == 0);
}

// ---------------- 2. release rules ----------------
void TestRegistryReleaseRules()
{
   Print("-- Registry: only provable terminal states are released");

   CActiveOrderRegistry reg;
   const int s_pending  = reg.Reserve(1, 0, 0, GBE_BUY, 0.10, GBE_GW_REAL, 0, TR0);
   const int s_partial  = reg.Reserve(2, 0, 0, GBE_BUY, 0.10, GBE_GW_REAL, 1, TR0);
   const int s_unknown  = reg.Reserve(3, 0, 0, GBE_BUY, 0.10, GBE_GW_REAL, 2, TR0);
   const int s_rejected = reg.Reserve(4, 0, 0, GBE_BUY, 0.10, GBE_GW_REAL, 3, TR0);
   const int s_expired  = reg.Reserve(5, 0, 0, GBE_BUY, 0.10, GBE_GW_REAL, 4, TR0);
   const int s_filled   = reg.Reserve(6, 0, 0, GBE_BUY, 0.10, GBE_GW_REAL, 5, TR0);
   const int s_ovf      = reg.Reserve(7, 0, 0, GBE_BUY, 0.10, GBE_GW_REAL, 6, TR0);
   const int s_under    = reg.Reserve(8, 0, 0, GBE_BUY, 0.10, GBE_GW_REAL, 7, TR0);
   const int s_ack_only = reg.Reserve(9, 0, 0, GBE_BUY, 0.10, GBE_GW_REAL, 8, TR0);
   CHECK(s_pending >= 0 && s_under >= 0 && s_ack_only >= 0);
   CHECK(reg.Count() == 9);

   CHECK(!reg.Releasable(s_pending));                  // reserved, still live
   CHECK(reg.Release(s_pending) == false);

   ActiveOrder e;
   CHECK(reg.Get(s_partial, e)); e.state = GBE_TXN_PARTIAL; reg.Put(s_partial, e);
   CHECK(reg.Get(s_unknown, e)); e.state = GBE_TXN_UNKNOWN; reg.Put(s_unknown, e);
   CHECK(!reg.Releasable(s_partial));                  // a partial fill is unresolved
   CHECK(!reg.Releasable(s_unknown));                  // an unknown outcome is unresolved
   CHECK(reg.Release(s_partial) == false);
   CHECK(reg.Release(s_unknown) == false);
   CHECK(reg.Count() == 9);                            // asking never removes anything

   CHECK(reg.Get(s_rejected, e)); e.state = GBE_TXN_REJECTED; reg.Put(s_rejected, e);
   CHECK(reg.Get(s_expired, e));  e.state = GBE_TXN_EXPIRED;  reg.Put(s_expired, e);
   CHECK(reg.Releasable(s_rejected));
   CHECK(reg.Releasable(s_expired));

   CHECK(reg.Get(s_filled, e));
   e.state = GBE_TXN_FILLED; e.volume_from_deals = true; e.filled_volume = 0.10;
   reg.Put(s_filled, e);
   CHECK(reg.Releasable(s_filled));

   CHECK(reg.Get(s_ack_only, e));
   e.state = GBE_TXN_FILLED;                // OrderSend acknowledgement, no deal fact yet
   e.volume_from_deals = false;
   reg.Put(s_ack_only, e);
   CHECK(!reg.Releasable(s_ack_only));

   CHECK(reg.Get(s_ovf, e));
   e.state = GBE_TXN_FILLED; e.volume_from_deals = true; e.filled_volume = 0.10;
   e.deal_overflow = true;                             // a deal could not be keyed
   reg.Put(s_ovf, e);
   CHECK(!reg.Releasable(s_ovf));

   CHECK(reg.Get(s_under, e));
   e.state = GBE_TXN_FILLED; e.volume_from_deals = true; e.filled_volume = 0.04;
   reg.Put(s_under, e);
   CHECK(!reg.Releasable(s_under));                    // filled != requested

   CHECK(reg.ReleaseTerminal() == 3);                  // exactly REJECTED, EXPIRED, deal-confirmed FILLED
   CHECK(reg.Count() == 6);                            // unresolved entries and acknowledgement-only FILLED stay held
   CHECK(reg.Released() == 3);
   CHECK(reg.FindByIdentity(1) >= 0);                  // PENDING held
   CHECK(reg.FindByIdentity(2) >= 0);                  // PARTIAL held
   CHECK(reg.FindByIdentity(3) >= 0);                  // UNKNOWN held
   CHECK(reg.FindByIdentity(7) >= 0);                  // overflowed FILLED held
   CHECK(reg.FindByIdentity(8) >= 0);                  // under-filled FILLED held
   CHECK(reg.FindByIdentity(9) >= 0);                  // acknowledgement without deal fact held
}

// ---------------- 3. overflow: refuse, never overwrite ---------------------
void TestRegistryOverflow()
{
   Print("-- Registry: a full registry refuses and preserves every held record");

   CActiveOrderRegistry reg;
   for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
      CHECK(reg.Reserve((ulong)(1000 + i), 0, 0, GBE_BUY, 0.10, GBE_GW_REAL, i, TR0) >= 0);
   CHECK(reg.Count() == GBE_EXEC_REGISTRY_CAP);
   CHECK(!reg.HasRoom());
   CHECK(reg.Peak() == GBE_EXEC_REGISTRY_CAP);

   CHECK(reg.Reserve((ulong)999999, 0, 0, GBE_BUY, 0.10, GBE_GW_REAL, 999, TR0) == -1);
   CHECK(reg.Full() == 1);
   CHECK(reg.Count() == GBE_EXEC_REGISTRY_CAP);
   CHECK(reg.FindByIdentity(1000) >= 0);
   CHECK(reg.FindByIdentity((ulong)(1000 + GBE_EXEC_REGISTRY_CAP - 1)) >= 0);

   ActiveOrder e;
   CHECK(reg.Get(0, e));
   e.state = GBE_TXN_REJECTED;
   reg.Put(0, e);
   CHECK(reg.Release(0));                              // one terminal record leaves
   CHECK(reg.HasRoom());
   CHECK(reg.Reserve((ulong)999999, 0, 0, GBE_BUY, 0.10, GBE_GW_REAL, 999, TR0) >= 0);
   CHECK(reg.Count() == GBE_EXEC_REGISTRY_CAP);
}

// ---------------- 4. reservation before submission ----------------
void TestReserveBeforeSend()
{
   Print("-- Registry: the reservation exists before the gateway is called");

   ExecParams p;
   Params(p, 8, 5);
   CTradeExecutor x;
   CHECK(x.Init(p));
   CProbeStub probe;
   probe.Attach(x);

   x.OnBar(Rk(TR0, 2000.0), probe, 1);
   CHECK(probe.Calls() == 1);
   CHECK(probe.SawPending());                          // PENDING inside Send
   CHECK(probe.CountAtSend() == 1);
   CHECK(x.RegistryCount() == 1);
   CHECK(x.RegistryOpen() == 1);                       // ACCEPTED: still unresolved
   CHECK(x.LastReason() == GBE_EXEC_R_OK);
   CHECK(x.RegistryPeak() == 1);
}

// ---------------- 5. a repeated decision never reserves twice -------------
void TestDuplicateIntent()
{
   Print("-- Registry: a repeated decision cannot reserve a second time");

   ExecParams p;
   Params(p, 8, 5);
   CTradeExecutor x;
   CHECK(x.Init(p));
   CQuietStub gw;

   x.OnBar(Rk(TR0, 2000.0), gw, 1);
   CHECK(x.RegistryCount() == 1);
   CHECK(gw.Calls() == 1);

   x.OnBar(Rk(TR0, 2000.0), gw, 1);                    // same bar, same decision
   CHECK(x.LastReason() == GBE_EXEC_R_IDENTITY_REPLAY);
   CHECK(gw.Calls() == 1);                             // nothing was sent
   CHECK(x.RegistryCount() == 1);                      // nothing was reserved
}

// ---------------- 6. one ticket, one reservation ----------------
void TestDuplicateTicket()
{
   Print("-- Registry: one broker ticket can never belong to two reservations");

   ExecParams p;
   Params(p, 8, 5);
   CTradeExecutor x;
   CHECK(x.Init(p));
   CFixedTicketStub gw;

   x.OnBar(Rk(TR0, 2000.0), gw, 1);
   CHECK(x.LastReason() == GBE_EXEC_R_OK);
   CHECK(x.RegistrySlotOfTicket(42) >= 0);
   CHECK(x.Unknown() == 0);

   x.OnBar(Rk(TR0 + 300, 2001.0), gw, 1);              // same ticket again
   CHECK(x.LastReason() == GBE_EXEC_R_UNKNOWN_OUTCOME);
   CHECK(x.Unknown() == 1);                            // UNKNOWN, never a fill
   CHECK(x.Filled() == 0);
   CHECK(x.Intents() == 2);
   CHECK(x.RegistryCount() == 2);

   ActiveOrder e;
   int holders = 0;
   for(int i = 0; i < x.RegistryCapacity(); i++)
      if(x.RegistryAt(i, e) && e.ticket == 42) holders++;
   CHECK(holders == 1);                                // exactly one owner
}

// ---------------- 7. journal rotation cannot touch the registry -----------
void TestRotationIndependence()
{
   Print("-- Registry: journal rotation never destroys an unresolved order");

   ExecParams p;
   Params(p, 200, 1000);                               // long timeout: nothing resolves
   CTradeExecutor x;
   CHECK(x.Init(p));
   CQuietStub gw;

   const int bars = GBE_EXEC_JOURNAL_CAP + 6;
   for(int i = 0; i < bars; i++)
      x.OnBar(Rk(TR0 + i * 300, 2000.0 + (double)i), gw, 1);

   const ulong first_ticket = FirstTicketOf(x);
   CHECK(first_ticket != 0);
   CHECK(x.Overwritten() > 0);                         // the journal rotated
   CHECK(x.RegistryCount() == bars);                   // the registry did not
   CHECK(x.RegistryPeak() == bars);
   CHECK(x.Filled() == 0);

   // The journal no longer holds the first order...
   bool in_journal = false;
   for(int k = 0; k < GBE_EXEC_JOURNAL_CAP; k++)
   {
      Transaction t;
      if(!x.JournalAt(k, t)) break;
      if(t.ticket == first_ticket) in_journal = true;
   }
   CHECK(!in_journal);

   // ...yet the order is still exactly matchable and a deal still lands on it.
   CHECK(x.RegistrySlotOfTicket(first_ticket) >= 0);
   CHECK(x.OnDealFill(first_ticket, (ulong)6001, 2000.5, 0.10) == GBE_DEAL_APPLIED);
   ActiveOrder e;
   CHECK(x.RegistryEntry(first_ticket, e));
   CHECK(e.state == GBE_TXN_FILLED);
   CHECK_NEAR(e.filled_volume, 0.10, 1e-12);
   CHECK(x.Filled() == 1);
   CHECK(!x.RegistryEntry((ulong)123456, e));           // an unknown ticket has no record
}

// ---------------- 8. UNKNOWN is never removed by age ----------------
void TestUnknownIsHeld()
{
   Print("-- Registry: an UNKNOWN outcome keeps its record forever");

   ExecParams p;
   Params(p, 8, 1);                                    // timeout = 1 bar
   CTradeExecutor x;
   CHECK(x.Init(p));
   CQuietStub gw;                                      // a cancel is never confirmed

   x.OnBar(Rk(TR0, 2000.0), gw, 1);                    // bar 0 -> ACCEPTED
   x.OnBar(Rk(TR0 + 300, 2001.0), gw, 1);              // bar 1 -> bar 0 ages out
   CHECK(x.Unknown() == 1);
   CHECK(x.RegistryCount() == 2);                      // nothing was released
   CHECK(x.RegistryReleased() == 0);

   const int slot = SlotInState(x, GBE_TXN_UNKNOWN);
   CHECK(slot >= 0);
   CHECK(!x.RegistryReleasable(slot));

   ActiveOrder e;
   CHECK(x.RegistryAt(slot, e));
   const ulong tk = e.ticket;

   for(int i = 0; i < 20; i++)                         // many bars later
      x.OnBar(Rk(TR0 + 600 + i * 300, 2010.0 + (double)i), gw, 1);
   CHECK(x.RegistrySlotOfTicket(tk) >= 0);             // still held, still matchable
   CHECK(x.RegistryReleased() == 0);                   // no age-based eviction exists
}

// ---------------- 9. MAX_OPEN counts the registry, conservatively --------
void TestMaxOpenConservative()
{
   Print("-- Registry: MAX_OPEN is enforced from the registry, not the journal");

   ExecParams p;
   Params(p, 1, 1000);
   CTradeExecutor x;
   CHECK(x.Init(p));
   CQuietStub gw;                                      // its OpenCount() is always 0

   x.OnBar(Rk(TR0, 2000.0), gw, 1);
   CHECK(x.LastReason() == GBE_EXEC_R_OK);
   CHECK(x.RegistryOpen() == 1);

   x.OnBar(Rk(TR0 + 300, 2001.0), gw, 1);
   CHECK(x.LastReason() == GBE_EXEC_R_MAX_OPEN);       // the registry stopped it
   CHECK(gw.Calls() == 1);                             // the gateway was never called
   CHECK(x.RegistryCount() == 1);
}

// ---------------- 10. safe release of a terminal record ----------------
void TestSafeRelease()
{
   Print("-- Registry: a confirmed fill is released at the next bar, once");

   ExecParams p;
   Params(p, 8, 5);
   CTradeExecutor x;
   CHECK(x.Init(p));
   CDryRunGateway gw;                                  // fills at send: FILLED, no deals

   x.OnBar(Rk(TR0, 2000.0), gw, 1);
   CHECK(x.Filled() == 1);
   CHECK(x.RegistryCount() == 1);
   CHECK(x.RegistryOpen() == 0);                       // terminal, nothing open
   CHECK(x.RegistryReleased() == 0);                   // released on the NEXT bar, not inside it

   x.OnBar(Rk(TR0 + 300, 2001.0), gw, 1);
   CHECK(x.RegistryReleased() == 1);
   CHECK(x.RegistryCount() == 1);                      // only the new reservation
}

// ---------------- 11. deals: dedup, partials, late fill, overfill ---------
void TestDealAccountingInRegistry()
{
   Print("-- Registry: deal tickets dedup, accumulate, clamp and reconcile");

   ExecParams p;
   Params(p, 8, 5);
   CTradeExecutor x;
   CHECK(x.Init(p));
   CDryRunGateway gw;
   gw.SetFillEnabled(false);                           // acknowledged, not filled
   x.OnBar(Rk(TR0, 2000.0), gw, 1);
   Transaction t;
   CHECK(x.JournalAt(0, t));
   const ulong tk = t.ticket;

   CHECK(x.OnDealFill(tk, (ulong)7001, 2000.5, 0.04) == GBE_DEAL_APPLIED);
   ActiveOrder e;
   CHECK(x.RegistryEntry(tk, e));
   CHECK(e.state == GBE_TXN_PARTIAL);
   CHECK_NEAR(e.filled_volume, 0.04, 1e-12);
   CHECK(e.deal_n == 1);
   CHECK(x.Partial() == 1);

   // the same deal ticket again changes nothing (checked before any mutation)
   CHECK(x.OnDealFill(tk, (ulong)7001, 2000.5, 0.04) == GBE_DEAL_DUPLICATE);
   CHECK(x.RegistryEntry(tk, e));
   CHECK_NEAR(e.filled_volume, 0.04, 1e-12);
   CHECK(e.deal_n == 1);
   CHECK(x.Partial() == 1 && x.Filled() == 0);

   // a second, distinct deal completes the request
   CHECK(x.OnDealFill(tk, (ulong)7002, 2000.6, 0.06) == GBE_DEAL_APPLIED);
   CHECK(x.RegistryEntry(tk, e));
   CHECK(e.state == GBE_TXN_FILLED);
   CHECK_NEAR(e.filled_volume, 0.10, 1e-12);
   CHECK(e.deal_n == 2);
   CHECK(x.Partial() == 0 && x.Filled() == 1);
   CHECK(x.JournalAt(0, t));
   CHECK_NEAR(t.filled_volume, 0.10, 1e-12);           // the journal mirror followed

   // ---- overfill: the excess never enters filled_volume ----
   ExecParams p2;
   Params(p2, 8, 5);
   CTradeExecutor y;
   CHECK(y.Init(p2));
   CDryRunGateway gw2;
   gw2.SetFillEnabled(false);
   y.OnBar(Rk(TR0, 2005.0), gw2, 1);
   Transaction u;
   CHECK(y.JournalAt(0, u));
   CHECK(y.OnDealFill(u.ticket, (ulong)7101, 2005.0, 0.06) == GBE_DEAL_APPLIED);
   CHECK(y.OnDealFill(u.ticket, (ulong)7102, 2005.1, 0.06) == GBE_DEAL_APPLIED);
   ActiveOrder e2;
   CHECK(y.RegistryEntry(u.ticket, e2));
   CHECK(e2.state == GBE_TXN_FILLED);
   CHECK_NEAR(e2.filled_volume, 0.10, 1e-12);          // clamped
   CHECK_NEAR(e2.overfill_volume, 0.02, 1e-12);        // recorded apart
   CHECK(y.Overfilled() == 1);
   CHECK(y.RegistryReleasable(y.RegistrySlotOfTicket(u.ticket)));

   // ---- a late deal after UNKNOWN is reconciled exactly once ----
   ExecParams p3;
   Params(p3, 8, 1);
   CTradeExecutor z;
   CHECK(z.Init(p3));
   CQuietStub q;
   z.OnBar(Rk(TR0, 2010.0), q, 1);
   z.OnBar(Rk(TR0 + 300, 2011.0), q, 1);               // bar 0 ages out
   CHECK(z.Unknown() == 1);
   const int late_slot = SlotInState(z, GBE_TXN_UNKNOWN);
   CHECK(late_slot >= 0);
   ActiveOrder e3;
   CHECK(z.RegistryAt(late_slot, e3));
   CHECK(z.OnDealFill(e3.ticket, (ulong)7201, 2010.5, 0.10) == GBE_DEAL_APPLIED);
   CHECK(z.Unknown() == 0);                            // the bar moved buckets
   CHECK(z.Filled() == 1);
   CHECK(z.RegistryAt(late_slot, e3));
   CHECK(e3.state == GBE_TXN_FILLED);
   CHECK(z.RegistryReleasable(late_slot));
}

// ---------------- 12. foreign orders stay untouched ----------------
void TestForeignIsolation()
{
   Print("-- Registry: a foreign deal or ticket never touches our record");

   ExecParams p;
   Params(p, 8, 5);
   CTradeExecutor x;
   CHECK(x.Init(p));
   CDryRunGateway gw;
   gw.SetFillEnabled(false);
   x.OnBar(Rk(TR0, 2000.0), gw, 1);
   Transaction t;
   CHECK(x.JournalAt(0, t));
   const ulong tk = t.ticket;

   ActiveOrder before;
   CHECK(x.RegistryEntry(tk, before));

   CHECK(x.OnDealFill((ulong)999999, (ulong)7301, 2000.0, 0.10) == GBE_DEAL_NONE);
   CHECK(x.OnDealFill((ulong)0, (ulong)7302, 2000.0, 0.10) == GBE_DEAL_NONE);
   CHECK(x.OnTradeResult((ulong)999999, TRADE_RETCODE_DONE, 2000.0) == false);

   ActiveOrder after;
   CHECK(x.RegistryEntry(tk, after));
   CHECK(after.state == before.state);
   CHECK_NEAR(after.filled_volume, before.filled_volume, 1e-12);
   CHECK(after.deal_n == before.deal_n);
   CHECK(x.Filled() == 0 && x.Partial() == 0);
   CHECK(x.DealUnmatched() == 1);
   CHECK(x.DealNoOrder() == 1);
}

// ---------------- 13. a full registry refuses before the gateway ---------
void TestFullRegistryRefuses()
{
   Print("-- Registry: full => refused before sending, existing work continues");

   ExecParams p;
   Params(p, 200, 1000);
   CTradeExecutor x;
   CHECK(x.Init(p));
   CQuietStub gw;

   for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
      x.OnBar(Rk(TR0 + i * 300, 2000.0 + (double)i), gw, 1);
   CHECK(x.RegistryCount() == GBE_EXEC_REGISTRY_CAP);
   CHECK(x.LastReason() == GBE_EXEC_R_OK);

   const ulong first_ticket = FirstTicketOf(x);
   CHECK(first_ticket != 0);
   const long calls_before = gw.Calls();
   const long intents_before = x.Intents();

   x.OnBar(Rk(TR0 + GBE_EXEC_REGISTRY_CAP * 300, 2400.0), gw, 1);
   CHECK(x.LastReason() == GBE_EXEC_R_REGISTRY_FULL);
   CHECK(gw.Calls() == calls_before);                   // the gateway was never called
   CHECK(x.Intents() == intents_before);
   CHECK(x.RegistryFullRefusals() == 1);
   CHECK(x.RegistryCount() == GBE_EXEC_REGISTRY_CAP);

   // Existing transactions keep being processed while the registry is full.
   CHECK(x.OnDealFill(first_ticket, (ulong)7401, 2000.5, 0.10) == GBE_DEAL_APPLIED);
   CHECK(x.Filled() == 1);
   ActiveOrder e;
   CHECK(x.RegistryEntry(first_ticket, e));
   CHECK(e.state == GBE_TXN_FILLED);
}

// ---------------- 14. lookup and reservation cost ----------------
void TestRegistryPerf()
{
   Print("-- Registry: lookup / reservation cost (measured, not claimed)");

   CActiveOrderRegistry reg;
   for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
      reg.Reserve((ulong)(2000 + i), 0, 0, GBE_BUY, 0.10, GBE_GW_REAL, i, TR0);
   for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
      reg.SetOutcome(i, (ulong)(9000 + i), GBE_TXN_ACCEPTED, GBE_EXEC_R_OK, 0.0, i, (ulong)(i + 1));

   const int LOOKUPS = 20000;
   int hits = 0;
   const ulong t0 = GetMicrosecondCount();
   for(int i = 0; i < LOOKUPS; i++)
      if(reg.FindByTicket((ulong)(9000 + (i % GBE_EXEC_REGISTRY_CAP))) >= 0) hits++;
   const ulong look_us = GetMicrosecondCount() - t0;

   const int CYCLES = 20000;
   CActiveOrderRegistry r2;                           // fixed memory: no allocation inside
   const ulong t1 = GetMicrosecondCount();
   for(int i = 0; i < CYCLES; i++)
   {
      const int s = r2.Reserve((ulong)(i + 1), 0, 0, GBE_BUY, 0.10, GBE_GW_REAL, i, TR0);
      if(s >= 0)
      {
         ActiveOrder e;
         if(r2.Get(s, e))
         {
            e.state = GBE_TXN_REJECTED;
            r2.Put(s, e);
         }
         r2.Release(s);
      }
   }
   const ulong reserve_us = GetMicrosecondCount() - t1;

   CHECK(hits == LOOKUPS);
   CHECK(look_us < 10000000);                          // sanity bound only, not a target
   CHECK(reserve_us < 10000000);

   PrintFormat("[PERF] registry lookup: %d lookups in %I64u us (%.3f us/lookup, %d slots)",
               LOOKUPS, look_us, (double)look_us / (double)LOOKUPS, GBE_EXEC_REGISTRY_CAP);
   PrintFormat("[PERF] registry reserve: %d cycles in %I64u us (%.3f us/cycle)", CYCLES, reserve_us,
               (double)reserve_us / (double)CYCLES);
}

void OnStart()
{
   g_tests_run = 0;
   g_tests_failed = 0;
   TestRegistryCore();
   TestRegistryReleaseRules();
   TestRegistryOverflow();
   TestReserveBeforeSend();
   TestDuplicateIntent();
   TestDuplicateTicket();
   TestRotationIndependence();
   TestUnknownIsHeld();
   TestMaxOpenConservative();
   TestSafeRelease();
   TestDealAccountingInRegistry();
   TestForeignIsolation();
   TestFullRegistryRefuses();
   TestRegistryPerf();
   GBE_Summary();
}
