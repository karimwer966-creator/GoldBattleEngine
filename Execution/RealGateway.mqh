//+------------------------------------------------------------------+
//| RealGateway.mqh                                                  |
//| GoldBattleEngine - Stage F: the platform gateway, LOCKED.        |
//|                                                                  |
//| The code is complete and compiles, but it cannot send anything   |
//| until three independent things are true:                         |
//|   1. the release lock is ON  (InpExecReleaseLock)                |
//|   2. the owner switch is ON  (InpExecAllowRealSend)              |
//|   3. the account passes every platform check below              |
//| In this candidate the lock is OFF, so every submission is        |
//| refused with REAL_SEND_LOCKED and no order exists anywhere.      |
//|                                                                  |
//| There is no retry here on purpose: a retried order with an       |
//| unknown server outcome is how accounts get double-filled.        |
//+------------------------------------------------------------------+
#ifndef GBE_REAL_GATEWAY_MQH
#define GBE_REAL_GATEWAY_MQH

#include "Gateway.mqh"

class CRealGateway : public CGBE_Gateway
{
private:
   bool   m_release_lock;
   bool   m_allow_real;
   bool   m_demo_only;
   string m_symbol;
   ulong  m_magic;
   int    m_last_block;

   // Every gate, in one place, pure reads only.
   int GateReason() const
   {
      if(!m_release_lock)                            return GBE_EXEC_R_REAL_SEND_LOCKED;
      if(!m_allow_real)                              return GBE_EXEC_R_REAL_SEND_LOCKED;
      if(m_symbol == "")                             return GBE_EXEC_R_NOT_CONFIGURED;
      if(m_magic == 0)                               return GBE_EXEC_R_NOT_CONFIGURED;
      if(!(bool)TerminalInfoInteger(TERMINAL_CONNECTED))  return GBE_EXEC_R_TRADE_NOT_ALLOWED;
      if(!(bool)MQLInfoInteger(MQL_TRADE_ALLOWED))        return GBE_EXEC_R_TRADE_NOT_ALLOWED;
      if(!(bool)AccountInfoInteger(ACCOUNT_TRADE_ALLOWED)) return GBE_EXEC_R_TRADE_NOT_ALLOWED;
      if(!(bool)AccountInfoInteger(ACCOUNT_TRADE_EXPERT))  return GBE_EXEC_R_TRADE_NOT_ALLOWED;
      if(m_demo_only &&
         (ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE) != ACCOUNT_TRADE_MODE_DEMO)
         return GBE_EXEC_R_NOT_DEMO;
      const long sm = SymbolInfoInteger(m_symbol, SYMBOL_TRADE_MODE);
      if(sm == (long)SYMBOL_TRADE_MODE_DISABLED || sm == (long)SYMBOL_TRADE_MODE_CLOSEONLY)
         return GBE_EXEC_R_SYMBOL_TRADE_DISABLED;
      return GBE_EXEC_R_OK;
   }

public:
   CRealGateway()
   {
      m_release_lock = false;
      m_allow_real   = false;
      m_demo_only    = true;
      m_symbol       = "";
      m_magic        = 0;
      m_last_block   = GBE_EXEC_R_REAL_SEND_LOCKED;
   }

   void Config(const bool release_lock, const bool allow_real, const bool demo_only,
               const string symbol, const ulong magic)
   {
      m_release_lock = release_lock;
      m_allow_real   = allow_real;
      m_demo_only    = demo_only;
      m_symbol       = symbol;
      m_magic        = magic;
   }

   virtual int    Kind() const { return GBE_GW_REAL; }
   virtual string Name() const { return m_release_lock ? "real(released)" : "real(locked)"; }
   int    LastBlockReason() const { return m_last_block; }
   bool   Locked() const { return !m_release_lock; }

   // Positions of the whole account: the strictest reading of the cap.
   virtual int OpenCount() const { return (int)PositionsTotal(); }

   virtual bool Send(const OrderIntent &in, GatewayAck &ack)
   {
      ack.Reset();
      const int why = GateReason();
      m_last_block = why;
      if(why != GBE_EXEC_R_OK)
      {
         ack.reason = why;
         return false;
      }

      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);
      ZeroMemory(res);
      req.action       = TRADE_ACTION_DEAL;
      req.symbol       = m_symbol;
      req.volume       = in.volume;
      req.type         = (in.direction == GBE_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      req.price        = in.price;
      req.sl           = in.sl_price;
      req.tp           = in.tp_price;
      req.deviation    = 0;                 // no invented slippage tolerance
      req.magic        = m_magic;
      req.type_filling = ORDER_FILLING_IOC;
      req.comment      = "GBE";

      if(!OrderSend(req, res))
      {
         ack.reason = GBE_EXEC_R_GATEWAY_REFUSED;
         ack.code   = (int)res.retcode;
         return false;
      }

      ack.code       = (int)res.retcode;
      ack.ticket     = res.order;
      ack.fill_price = res.price;
      ack.ok = (res.retcode == TRADE_RETCODE_DONE ||
                res.retcode == TRADE_RETCODE_PLACED ||
                res.retcode == TRADE_RETCODE_DONE_PARTIAL);
      if(!ack.ok)
      {
         ack.reason = GBE_EXEC_R_GATEWAY_REFUSED;
         return false;
      }
      return true;
   }
};

#endif
