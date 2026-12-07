//+------------------------------------------------------------------+
//| Gateway.mqh                                                      |
//| GoldBattleEngine - Stage E (execution layer): order gateways.     |
//|                                                                  |
//| Three gateways exist:                                            |
//|   CDryRunGateway - in-memory only: records the intent, issues a   |
//|                    sequential ticket, fills at the intent price.  |
//|   CLiveGateway   - declared, deliberately not implemented: it     |
//|                    refuses every submission and says so once.     |
//|   CRealGateway   - the platform gateway (RealGateway.mqh), behind |
//|                    a release lock + an owner switch + demo-only   |
//|                    defaults. The ONLY OrderSend in the repo.      |
//+------------------------------------------------------------------+
#ifndef GBE_GATEWAY_MQH
#define GBE_GATEWAY_MQH

#include "ExecTypes.mqh"

// Base class: every virtual method fails closed, so an unknown gateway can
// never place anything. MQL5 has no pure-virtual syntax, and this is why.
class CGBE_Gateway
{
public:
   virtual bool Send(const OrderIntent &in, GatewayAck &ack)
   {
      ack.Reset();
      ack.reason = GBE_EXEC_R_GATEWAY_NOT_IMPLEMENTED;
      return false;
   }

   virtual bool Cancel(const ulong ticket, GatewayAck &ack)
   {
      ack.Reset();
      ack.reason = GBE_EXEC_R_GATEWAY_NOT_IMPLEMENTED;
      return false;
   }

   virtual bool Modify(const ulong ticket, const double sl, const double tp, GatewayAck &ack)
   {
      ack.Reset();
      ack.reason = GBE_EXEC_R_GATEWAY_NOT_IMPLEMENTED;
      return false;
   }

   // Terminate an open position by a named reason. Fails closed here so an
   // unknown gateway can never pretend to have closed anything; the simulated
   // gateway implements it, the real one does not yet (Objective 3).
   virtual bool ClosePosition(const ulong ticket, const ENUM_GBE_CLOSE_REASON why,
                              GatewayAck &ack)
   {
      ack.Reset();
      ack.reason = GBE_EXEC_R_GATEWAY_NOT_IMPLEMENTED;
      return false;
   }

   // Platform readiness, no intent involved. The dry gateways have nothing to
   // check; the real gateway answers with the first gate that would block.
   virtual int    Preflight(string &detail) const { detail = ""; return GBE_EXEC_R_OK; }

   virtual int    OpenCount() const { return 0; }
   virtual int    Kind()      const { return GBE_GW_NONE; }
   virtual string Name()      const { return "none"; }
   // Magic the gateway stamps on its orders (0 = it has none). The active order
   // registry records it; it never decides anything by itself.
   virtual ulong  Magic()     const { return 0; }

   // Tickets this gateway holds open, and where one stands. Both must live on the
   // BASE class: the executor and the EA hold a CGBE_Gateway*, so a method that
   // exists only on the concrete class is invisible through that pointer -- the
   // original cause of "undeclared identifier 'OpenTickets'" and 'OpenPositionOf'.
   // Defaults fail closed: an unknown gateway owns nothing and can manage nothing.
   virtual int OpenTickets(ulong &out[], const int max_n) const
   {
      ArrayResize(out, 0);
      return 0;
   }

   virtual bool OpenPositionOf(const ulong ticket, int &direction, double &sl,
                               double &tp, double &price, long &bar_index) const
   {
      return false;                                   // fail closed: nothing to manage
   }
};

// In-memory gateway. No terminal, no file, no clock: tickets are 1,2,3...
// It exists so the whole chain can be tested end to end without a broker.
//
// F-02: the simulated position now has a real lifecycle. Capacity is held while
// a slot is GBE_SIM_OPEN and released exactly once on the transition to
// GBE_SIM_CLOSED or GBE_SIM_CANCELLED. Every release path goes through Settle(),
// which refuses to release twice -- a double close cannot leak capacity down.
class CDryRunGateway : public CGBE_Gateway
{
private:
   ulong              m_ticket[GBE_EXEC_JOURNAL_CAP];
   double             m_price[GBE_EXEC_JOURNAL_CAP];
   double             m_sl[GBE_EXEC_JOURNAL_CAP];
   double             m_tp[GBE_EXEC_JOURNAL_CAP];
   int                m_dir[GBE_EXEC_JOURNAL_CAP];   // ENUM_GBE_DECISION: SL/TP sides depend on it
   long               m_bar[GBE_EXEC_JOURNAL_CAP];   // bar the simulated position opened on
   ENUM_GBE_SIM_STATE m_state[GBE_EXEC_JOURNAL_CAP];
   int                m_n;              // slots ever used (<= capacity)
   int                m_open_count;
   ulong              m_next_ticket;
   bool               m_reject_next;    // test hook
   int                m_reject_reason;
   bool               m_fill_enabled;   // test hook: false -> acknowledged, not filled
   bool               m_log_closes;     // test hook: emit [DEAL] lines (off in unit tests)
   SimCloseTally      m_tally;

   int SlotOf(const ulong ticket) const
   {
      for(int i = 0; i < m_n; i++)
         if(m_ticket[i] == ticket && m_ticket[i] != 0) return i;
      return -1;
   }

   // The ONLY place capacity is released. Returns false when the slot is not
   // OPEN, so a repeated close/cancel cannot decrement m_open_count twice.
   bool Settle(const int idx, const ENUM_GBE_CLOSE_REASON why)
   {
      if(idx < 0 || idx >= GBE_EXEC_JOURNAL_CAP) return false;
      if(m_state[idx] != GBE_SIM_OPEN) return false;      // already settled
      m_state[idx] = (why == GBE_CLOSE_CANCEL) ? GBE_SIM_CANCELLED : GBE_SIM_CLOSED;
      m_open_count--;
      m_tally.Count(why);
      if(m_log_closes)
         // P2/C1: field 2 is a mandatory discriminator token, never a number.
         // The broker shape starts `order=<n> | deal=<n>`; this one starts
         // `sim_close | order=<n>`. A parser that splits on " | " and looks up
         // the FIRST token of each field therefore reads "sim_close" here and
         // "order"/"deal" there, so the two can never be mistaken for each
         // other even though both carry the [DEAL] prefix. See docs/DEAL_FORMAT.md.
         PrintFormat("[DEAL] sim_close | order=%I64u | ticket=%I64u | reason=%s | price=%.5f | volume=simulated | open_after=%d | simulated close is a local simulation, NOT a broker fill",
                     m_ticket[idx], m_ticket[idx], GBE_CloseReasonName(why), m_price[idx], m_open_count);
      return true;
   }

   int PickFreeSlot()
   {
      if(m_n < GBE_EXEC_JOURNAL_CAP) return m_n;          // never-used slot
      for(int i = 0; i < GBE_EXEC_JOURNAL_CAP; i++)
         if(m_state[i] != GBE_SIM_OPEN) return i;         // reusable: settled
      return -1;                                          // all still open
   }

public:
   CDryRunGateway() { Reset(); }

   void Reset()
   {
      m_n = 0;
      m_open_count = 0;
      m_next_ticket = 1;
      m_reject_next = false;
      m_reject_reason = GBE_EXEC_R_GATEWAY_REFUSED;
      m_fill_enabled = true;
      m_log_closes = true;
      m_tally.Reset();
      for(int i = 0; i < GBE_EXEC_JOURNAL_CAP; i++)
      {
         m_ticket[i] = 0;
         m_price[i] = 0.0;
         m_sl[i] = 0.0;
         m_tp[i] = 0.0;
         m_dir[i] = 0;
         m_bar[i] = -1;
         m_state[i] = GBE_SIM_CANCELLED;   // never-used slots hold no capacity
      }
   }

   // Test hooks only; the EA never calls these.
   void SetRejectNext(const int reason) { m_reject_next = true; m_reject_reason = reason; }
   void SetFillEnabled(const bool on)   { m_fill_enabled = on; }
   void SetLogCloses(const bool on)     { m_log_closes = on; }

   virtual int    Kind()      const { return GBE_GW_DRYRUN; }
   virtual string Name()      const { return "dryrun"; }
   virtual int    OpenCount() const { return m_open_count; }

   // --- inspection, for tests and for the acceptance gates ---
   bool  SimState(const ulong ticket, ENUM_GBE_SIM_STATE &st) const
   {
      const int i = SlotOf(ticket);
      if(i < 0 || m_state[i] != GBE_SIM_OPEN) return false;
      st = m_state[i];
      return true;
   }
   bool  IsOpen(const ulong ticket) const
   {
      const int i = SlotOf(ticket);
      return (i >= 0 && m_state[i] == GBE_SIM_OPEN);
   }
   bool  IsSettled(const ulong ticket) const
   {
      const int i = SlotOf(ticket);
      return (i >= 0 && m_state[i] != GBE_SIM_OPEN);
   }
   ulong NextTicket() const { return m_next_ticket; }
   long  OpenedSim()  const { return m_tally.opened; }
   long  ClosedSim()  const { return m_tally.closed; }
   long  CancelledSim() const { return m_tally.cancelled; }
   bool  Balanced()   const { return m_tally.Balanced(); }
   long  ClosedBy(const ENUM_GBE_CLOSE_REASON r) const
   {
      if(r < 0 || r > 6) return 0;
      return m_tally.by_reason[r];
   }

   virtual bool Send(const OrderIntent &in, GatewayAck &ack)
   {
      ack.Reset();
      if(m_reject_next)
      {
         m_reject_next = false;
         ack.code = 1;
         ack.reason = m_reject_reason;
         return false;
      }
      if(m_next_ticket == 0)                 // ulong wrapped: never reuse a ticket
      {
         ack.reason = GBE_EXEC_R_ID_EXHAUSTED;
         return false;
      }
      const int idx = PickFreeSlot();
      if(idx < 0)                            // every slot still OPEN: refuse, never forget one
      {
         ack.reason = GBE_EXEC_R_MAX_OPEN;
         return false;
      }
      if(idx == m_n) m_n++;                  // first use of this slot

      m_ticket[idx] = m_next_ticket++;
      m_price[idx]  = in.price;
      m_sl[idx]     = in.sl_price;
      m_tp[idx]     = in.tp_price;
      m_dir[idx]    = (int)in.direction;
      m_bar[idx]    = in.bar_index;
      m_state[idx]  = GBE_SIM_OPEN;
      m_open_count++;
      m_tally.opened++;
      ack.ok = true;
      ack.ticket = m_ticket[idx];
      ack.fill_price = m_fill_enabled ? in.price : 0.0;
      return true;
   }

   // Cancel: terminates a still-OPEN simulated order. Called twice on the same
   // ticket it refuses, so capacity is released exactly once.
   virtual bool Cancel(const ulong ticket, GatewayAck &ack)
   {
      ack.Reset();
      const int i = SlotOf(ticket);
      if(i < 0)                              { ack.reason = GBE_EXEC_R_GATEWAY_REFUSED; return false; }
      if(!Settle(i, GBE_CLOSE_CANCEL))       { ack.reason = GBE_EXEC_R_GATEWAY_REFUSED; return false; }
      ack.ok = true;
      ack.ticket = ticket;
      return true;
   }

   // F-02 / Objective 3: terminate a simulated position by SL, TP, timeout,
   // manual close or recovery. This is the transition that did not exist.
   bool CloseSimulated(const ulong ticket, const ENUM_GBE_CLOSE_REASON why,
                       GatewayAck &ack)
   {
      ack.Reset();
      const int i = SlotOf(ticket);
      if(i < 0)                              { ack.reason = GBE_EXEC_R_GATEWAY_REFUSED; return false; }
      if(why == GBE_CLOSE_NONE || why == GBE_CLOSE_CANCEL)
                                             { ack.reason = GBE_EXEC_R_BAD_INTENT; return false; }
      if(!Settle(i, why))                    { ack.reason = GBE_EXEC_R_GATEWAY_REFUSED; return false; }
      ack.ok = true;
      ack.ticket = ticket;
      return true;
   }

   // Same entry point the executor uses against any gateway.
   //
   // 3c: the non-OPEN guard is what makes a broker close confirmation safe to
   // route here. If 3a/3b already closed this ticket (or Cancel() did), the
   // state is no longer OPEN and Settle() returns false without decrementing,
   // so a later OnTradeTransaction cannot double-release the same capacity.
   // CloseSimulated() therefore never needs a separate "already closed" check.
   virtual bool ClosePosition(const ulong ticket, const ENUM_GBE_CLOSE_REASON why,
                              GatewayAck &ack)
   {
      return CloseSimulated(ticket, why, ack);
   }

   // Where the position stands, for the executor's close loop. Returns false if
   // the ticket is unknown to this gateway (closed, cancelled, or never ours),
   // so a caller cannot act on a position it cannot see.
   // 3a/3b: everything the executor's close loop needs about a live simulated
   // position, in one call, so it never reaches into the gateway's arrays.
   virtual bool OpenPositionOf(const ulong ticket, int &direction, double &sl,
                               double &tp, double &price, long &bar_index) const
   {
      const int i = SlotOf(ticket);
      if(i < 0 || m_state[i] != GBE_SIM_OPEN) return false;
      direction = m_dir[i];
      sl        = m_sl[i];
      tp        = m_tp[i];
      price     = m_price[i];
      bar_index = m_bar[i];
      return true;
   }

   // 4d: dryrun reconciliation. The persisted file IS the truth here, because
   // there is no broker to ask. Capacity is NOT restored from a saved counter --
   // that is what would drift. Instead every slot is re-adopted as OPEN and
   // m_open_count is recomputed by counting them, so the counter cannot disagree
   // with the slots that justify it.
   void RestoreOpen(const ulong ticket, const int direction, const double sl,
                    const double tp, const double price, const long open_bar)
   {
      if(ticket == 0) return;
      const int existing = SlotOf(ticket);
      if(existing >= 0 && m_state[existing] == GBE_SIM_OPEN) return;   // already live
      int idx = (existing >= 0) ? existing : PickFreeSlot();
      if(idx < 0) return;                                              // full: refuse, do not forget
      if(idx == m_n) m_n++;
      m_ticket[idx] = ticket;
      m_price[idx]  = price;
      m_sl[idx]     = sl;
      m_tp[idx]     = tp;
      m_dir[idx]    = direction;
      m_bar[idx]    = open_bar;
      m_state[idx]  = GBE_SIM_OPEN;
      // Next ticket must stay ahead of any adopted ticket, or a new Send() could
      // collide with a restored one.
      if(ticket >= m_next_ticket) m_next_ticket = ticket + 1;
      RecountOpen();
   }

   // The counter is derived, never incremented by hand during a restore.
   void RecountOpen()
   {
      int n = 0;
      for(int i = 0; i < m_n; i++) if(m_state[i] == GBE_SIM_OPEN) n++;
      m_open_count = n;
   }

   // Tickets this gateway currently holds open, for the close loop to iterate.
   // Virtual: callers hold a CGBE_Gateway*, and without this the base class has no
   // such method at all ("undeclared identifier 'OpenTickets'").
   virtual int OpenTickets(ulong &out[], const int max_n) const
   {
      if(max_n <= 0) return 0;
      ArrayResize(out, 0);
      int n = 0;
      for(int i = 0; i < m_n && n < max_n; i++)
      {
         if(m_state[i] != GBE_SIM_OPEN) continue;
         ArrayResize(out, n + 1);
         out[n++] = m_ticket[i];
      }
      return n;
   }

   double PriceOf(const ulong ticket) const
   {
      const int i = SlotOf(ticket);
      return (i < 0) ? 0.0 : m_price[i];
   }
   double SlOf(const ulong ticket) const
   {
      const int i = SlotOf(ticket);
      return (i < 0) ? 0.0 : m_sl[i];
   }
   double TpOf(const ulong ticket) const
   {
      const int i = SlotOf(ticket);
      return (i < 0) ? 0.0 : m_tp[i];
   }
};

// Declared but not implemented on purpose. It never sends anything.
class CLiveGateway : public CGBE_Gateway
{
private:
   bool m_warned;

public:
   CLiveGateway() { m_warned = false; }

   virtual int    Kind() const { return GBE_GW_LIVE; }
   virtual string Name() const { return "live(not implemented)"; }

   virtual bool Send(const OrderIntent &in, GatewayAck &ack)
   {
      ack.Reset();
      ack.reason = GBE_EXEC_R_GATEWAY_NOT_IMPLEMENTED;
      if(!m_warned)
      {
         Print("[EXEC] live gateway is not implemented: no order was sent, and none will be (broker orders need a separate authorization)");
         m_warned = true;
      }
      return false;
   }
};

#endif
