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
class CDryRunGateway : public CGBE_Gateway
{
private:
   ulong  m_ticket[GBE_EXEC_JOURNAL_CAP];
   double m_price[GBE_EXEC_JOURNAL_CAP];
   bool   m_open[GBE_EXEC_JOURNAL_CAP];
   int    m_n;              // slots ever used (<= capacity)
   int    m_open_count;
   ulong  m_next_ticket;
   bool   m_reject_next;    // test hook
   int    m_reject_reason;
   bool   m_fill_enabled;   // test hook: false -> acknowledged, not filled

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
      for(int i = 0; i < GBE_EXEC_JOURNAL_CAP; i++)
      {
         m_ticket[i] = 0;
         m_price[i] = 0.0;
         m_open[i] = false;
      }
   }

   // Test hooks only; the EA never calls these.
   void SetRejectNext(const int reason) { m_reject_next = true; m_reject_reason = reason; }
   void SetFillEnabled(const bool on)   { m_fill_enabled = on; }

   virtual int    Kind()      const { return GBE_GW_DRYRUN; }
   virtual string Name()      const { return "dryrun"; }
   virtual int    OpenCount() const { return m_open_count; }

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
      int idx = -1;
      if(m_n < GBE_EXEC_JOURNAL_CAP)
      {
         idx = m_n;
         m_n++;
      }
      else
      {
         for(int i = 0; i < GBE_EXEC_JOURNAL_CAP; i++)
            if(!m_open[i]) { idx = i; break; }
         if(idx < 0)                          // all 64 still open: refuse, do not forget one
         {
            ack.reason = GBE_EXEC_R_MAX_OPEN;
            return false;
         }
      }
      m_ticket[idx] = m_next_ticket++;
      m_price[idx] = in.price;
      m_open[idx] = true;
      m_open_count++;
      ack.ok = true;
      ack.ticket = m_ticket[idx];
      ack.fill_price = m_fill_enabled ? in.price : 0.0;
      return true;
   }

   virtual bool Cancel(const ulong ticket, GatewayAck &ack)
   {
      ack.Reset();
      for(int i = 0; i < m_n; i++)
      {
         if(m_ticket[i] != ticket) continue;
         if(!m_open[i]) { ack.reason = GBE_EXEC_R_GATEWAY_REFUSED; return false; }
         m_open[i] = false;
         m_open_count--;
         ack.ok = true;
         ack.ticket = ticket;
         return true;
      }
      ack.reason = GBE_EXEC_R_GATEWAY_REFUSED;
      return false;
   }

   double PriceOf(const ulong ticket) const
   {
      for(int i = 0; i < m_n; i++) if(m_ticket[i] == ticket) return m_price[i];
      return 0.0;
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
