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

// F-02: the SIMULATED position lifecycle. Before this existed, m_open[] in
// CDryRunGateway was set by Send() and cleared only by Cancel(), so nothing but
// an explicit cancel could ever free capacity and max_open=1 latched the gateway
// shut after the first fill (1,531 approvals -> 1 intent, MAX_OPEN=1530).
//
// Applies to the simulated gateway only. CRealGateway::OpenCount() is derived
// from live broker positions, so the real path never had this defect and this
// state machine must not be mistaken for broker truth.
enum ENUM_GBE_SIM_STATE
{
   GBE_SIM_OPEN    = 0,   // sent, holding capacity
   GBE_SIM_CLOSED  = 1,   // terminated by one of the close reasons
   GBE_SIM_CANCELLED = 2  // terminated by Cancel(): never was a position
};

// How a simulated position ended. Every one of these releases capacity exactly
// once and emits one [DEAL] close line.
enum ENUM_GBE_CLOSE_REASON
{
   GBE_CLOSE_NONE     = 0,
   GBE_CLOSE_SL       = 1,
   GBE_CLOSE_TP       = 2,
   GBE_CLOSE_TIMEOUT  = 3,
   GBE_CLOSE_MANUAL   = 4,
   GBE_CLOSE_RECOVERY = 5,
   GBE_CLOSE_CANCEL   = 6    // Cancel() on a still-open simulated order
};

string GBE_CloseReasonName(const ENUM_GBE_CLOSE_REASON r)
{
   switch(r)
   {
      case GBE_CLOSE_SL:       return "CLOSED_BY_SL";
      case GBE_CLOSE_TP:       return "CLOSED_BY_TP";
      case GBE_CLOSE_TIMEOUT:  return "CLOSED_BY_TIMEOUT";
      case GBE_CLOSE_MANUAL:   return "CLOSED_BY_MANUAL";
      case GBE_CLOSE_RECOVERY: return "CLOSED_BY_RECOVERY";
      case GBE_CLOSE_CANCEL:   return "CANCELLED";
   }
   return "NONE";
}

// Running account of every simulated close, so the acceptance gate "every
// opened trade has a matching [DEAL] close" can be asserted instead of eyeballed.
struct SimCloseTally
{
   long by_reason[7];   // indexed by ENUM_GBE_CLOSE_REASON
   long closed;
   long cancelled;
   long opened;

   void Reset()
   {
      ArrayInitialize(by_reason, 0);
      closed = 0; cancelled = 0; opened = 0;
   }
   void Count(const ENUM_GBE_CLOSE_REASON r)
   {
      if(r < 0 || r > 6) return;
      by_reason[r]++;
      if(r == GBE_CLOSE_CANCEL) cancelled++; else closed++;
   }
   // G2: every opened simulated trade reached exactly one terminal state.
   bool Balanced() const { return opened == closed + cancelled; }
};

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
         PrintFormat("[DEAL] order=%I64u | %s | price=%.5f | volume=simulated | open_after=%d | simulated position is a local simulation, NOT a broker fill",
                     m_ticket[idx], GBE_CloseReasonName(why), m_price[idx], m_open_count);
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

   // Same entry point the executor will use against any gateway.
   virtual bool ClosePosition(const ulong ticket, const ENUM_GBE_CLOSE_REASON why,
                              GatewayAck &ack)
   {
      return CloseSimulated(ticket, why, ack);
   }

   // Probe used by tests to drive SL/TP closure deterministically without a
   // clock or a price feed: is this simulated position beyond one of its levels?
   // SL and TP sit on OPPOSITE sides depending on direction: for a BUY the stop
   // is below and the target above; for a SELL the stop is above and the target
   // below. Testing "below => SL" unconditionally would invert both legs on a
   // SELL, so direction is stored at Send() and used here.
   // A BUY is exited at the bid, a SELL at the ask (the price you can actually
   // get); the other side is accepted too so a gap through the level still
   // registers rather than being missed.
   ENUM_GBE_CLOSE_REASON LevelHit(const ulong ticket, const double bid,
                                  const double ask) const
   {
      const int i = SlotOf(ticket);
      if(i < 0 || m_state[i] != GBE_SIM_OPEN) return GBE_CLOSE_NONE;

      const bool is_buy = (m_dir[i] == (int)GBE_BUY);
      const double exit_px = is_buy ? bid : ask;
      if(exit_px <= 0.0) return GBE_CLOSE_NONE;          // no usable quote: claim nothing

      if(m_sl[i] > 0.0)
      {
         if(is_buy  && exit_px <= m_sl[i]) return GBE_CLOSE_SL;
         if(!is_buy && exit_px >= m_sl[i]) return GBE_CLOSE_SL;
      }
      if(m_tp[i] > 0.0)
      {
         if(is_buy  && exit_px >= m_tp[i]) return GBE_CLOSE_TP;
         if(!is_buy && exit_px <= m_tp[i]) return GBE_CLOSE_TP;
      }
      return GBE_CLOSE_NONE;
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
