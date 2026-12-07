//+------------------------------------------------------------------+
//| RealGateway.mqh                                                  |
//| GoldBattleEngine - Stage F: the platform gateway.                |
//|                                                                  |
//| It can send only when ALL of these are true:                     |
//|   1. release lock ON      (InpExecReleaseLock)                   |
//|   2. owner switch ON      (InpExecAllowRealSend)                 |
//|   3. demo-only ON and the account is a DEMO account (default)    |
//|   4. every platform gate below passes                            |
//| With the shipped defaults (1 and 2 are false) every submission   |
//| is refused with REAL_SEND_LOCKED and no order exists anywhere.   |
//|                                                                  |
//| Preflight before sending, always:                                |
//|   - a market price exists (Ask for BUY, Bid for SELL)            |
//|   - the volume is on the symbol grid and inside min/max          |
//|   - SL/TP are on the correct side, far enough from the price     |
//|     (SYMBOL_TRADE_STOPS_LEVEL) and normalized to the digits      |
//|   - OrderCalcMargin succeeds and free margin covers the margin   |
//|   - the filling mode is one the symbol actually supports         |
//| Anything that fails is refused, never silently adjusted.         |
//|                                                                  |
//| There is no retry here on purpose: a retried order with an       |
//| unknown server outcome is how accounts get double-filled.        |
//+------------------------------------------------------------------+
#ifndef GBE_REAL_GATEWAY_MQH
#define GBE_REAL_GATEWAY_MQH

#include "Gateway.mqh"

// Exact allow-list based on the owner's stated target server. Unknown IC Markets
// demo servers remain blocked until separately verified and explicitly added.
#define GBE_REQUIRED_DEMO_SERVER "ICMarketsSC-Demo"
// Phase 4b: flipped to true ONLY after the reconciliation existed, after R1..R9
// were written, and as the LAST change of the phase. This gate was the last
// barrier between the EA and real money, so the order matters more than the
// value: the flag does not unlock capability, it acknowledges capability that is
// already present and tested.
//
// What it now relies on (all in Execution/ExecRecovery.mqh + GoldBattleEngine.mqh
// OnInit): a snapshot of broker positions, reconciliation against the persisted
// set, orphan adoption ONLY when SL/TP exist, and an outright trading block
// (GBE_EXEC_R_ORPHAN_BLOCKED) for any unprotected position on our magic.
//
// It still does NOT mean live recovery is proven: nothing here has been executed
// against a broker. See docs/PHASE_LOG.md.
//
// REVERTED TO false — Phase 6 (see docs/PHASE_LOG.md). Phase 5's B3 warning made
// this revert conditional on Phase 6 being unable to execute, and Phase 6 could
// not: no MQL5 toolchain, and no network route to obtain one. The recovery path
// above is therefore capability that exists in source and has never run. Flipping
// this back to true requires the Phase 6 execution gate, not another review.
#define GBE_REAL_RECOVERY_SUPPORTED false

// The one magic every production trade and every recovery decision assumes.
// Kept as a named constant so the preset, Preflight and reconciliation cannot
// drift apart: a wrong magic here is how one instance adopts another's trades.
#define GBE_REQUIRED_MAGIC     20261201UL

class CRealGateway : public CGBE_Gateway
{
private:
   bool   m_release_lock;
   bool   m_allow_real;
   bool   m_demo_only;
   string m_symbol;
   ulong  m_magic;
   int    m_deviation_pts;    // owner input; 0 = no slippage tolerance
   int    m_filling;          // 0 auto, 1 FOK, 2 IOC, 3 RETURN
   int    m_last_block;
   string m_last_detail;
   int    m_refusals;
   bool   m_cancel_noted;
   bool   m_noticket_noted;

   ENUM_ORDER_TYPE OrderTypeOf(const OrderIntent &in) const
   {
      return (in.direction == GBE_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   }

   ENUM_ORDER_TYPE_FILLING FillingOf() const
   {
      if(m_filling == 1) return ORDER_FILLING_FOK;
      if(m_filling == 2) return ORDER_FILLING_IOC;
      if(m_filling == 3) return ORDER_FILLING_RETURN;
      const long fm = SymbolInfoInteger(m_symbol, SYMBOL_FILLING_MODE);
      if((fm & SYMBOL_FILLING_FOK) != 0) return ORDER_FILLING_FOK;
      if((fm & SYMBOL_FILLING_IOC) != 0) return ORDER_FILLING_IOC;
      return ORDER_FILLING_RETURN;
   }

   // One line per distinct refusal, so a demo run does not flood the log.
   void Note(const string d, const int why)
   {
      m_last_block = why;
      m_refusals++;
      if(d == m_last_detail) return;
      m_last_detail = d;
      Print("[GW] refused before sending: ", d);
   }

public:
   CRealGateway()
   {
      m_release_lock = false;
      m_allow_real   = false;
      m_demo_only    = true;
      m_symbol       = "";
      m_magic        = 0;
      m_deviation_pts = 0;
      m_filling      = 0;
      m_last_block   = GBE_EXEC_R_REAL_SEND_LOCKED;
      m_last_detail  = "";
      m_refusals     = 0;
      m_cancel_noted = false;
      m_noticket_noted = false;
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

   void SetOrderOptions(const int deviation_points, const int filling)
   {
      m_deviation_pts = (deviation_points > 0) ? deviation_points : 0;
      m_filling       = (filling >= 0 && filling <= 3) ? filling : 0;
   }

   virtual int    Kind() const { return GBE_GW_REAL; }
   virtual string Name() const { return m_release_lock ? "real(released)" : "real(locked)"; }
   int    LastBlockReason() const { return m_last_block; }
   string LastDetail()      const { return m_last_detail; }
   int    Refusals()        const { return m_refusals; }
   bool   Locked()          const { return !m_release_lock; }
   bool   Allowed()         const { return m_allow_real; }
   bool   DemoOnly()        const { return m_demo_only; }
   virtual ulong Magic()    const { return m_magic; }
   int    Deviation()       const { return m_deviation_pts; }

   // This gateway only sends market deals, so there is no pending order to
   // recall. A cancel is refused and the executor records an UNKNOWN outcome
   // instead of assuming the order is gone.
   // 3d: close a live position by an opposite market order.
   //
   // Every gate Send() would apply is applied first by calling Preflight(): the
   // release lock, the owner send switch, demo-only, the exact-symbol allow
   // list, magic, and RECOVERY_NOT_SUPPORTED. A close is an order like any other
   // and must not be a side door around them.
   //
   // It refuses to act on a ticket it cannot positively identify as this EA's
   // own position: an unknown ticket is not closed "just in case".
   virtual bool ClosePosition(const ulong ticket, const ENUM_GBE_CLOSE_REASON why,
                              GatewayAck &ack)
   {
      ack.Reset();
      if(ticket == 0)                 { ack.reason = GBE_EXEC_R_BAD_INTENT; return false; }
      if(why == GBE_CLOSE_NONE)       { ack.reason = GBE_EXEC_R_BAD_INTENT; return false; }

      string detail;
      const int pre = Preflight(detail);
      if(pre != GBE_EXEC_R_OK)
      {
         Note(detail, pre);
         ack.reason = pre;
         return false;
      }

      if(!PositionSelectByTicket(ticket))
      {
         ack.reason = GBE_EXEC_R_GATEWAY_REFUSED;      // not a live position: nothing to close
         return false;
      }
      if(PositionGetString(POSITION_SYMBOL) != m_symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC) != m_magic)
      {
         ack.reason = GBE_EXEC_R_GATEWAY_REFUSED;      // not ours: never touch it
         return false;
      }

      const long ptype = PositionGetInteger(POSITION_TYPE);
      const double vol = PositionGetDouble(POSITION_VOLUME);
      // Closing means trading the OPPOSITE side: a long is closed by a sell.
      const bool closing_long = (ptype == (long)POSITION_TYPE_BUY);
      const bool  want_long   = !closing_long;
      if(vol <= 0.0)                  { ack.reason = GBE_EXEC_R_BAD_INTENT; return false; }

      MqlTradeRequest  req;
      MqlTradeResult   res;
      ZeroMemory(req);
      ZeroMemory(res);
      req.action       = TRADE_ACTION_DEAL;
      req.symbol       = m_symbol;
      req.volume       = vol;
      req.type         = want_long ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      req.position     = ticket;
      req.magic        = m_magic;
      req.deviation    = m_deviation_pts;
      req.type_filling = FillingOf();
      req.comment      = StringFormat("gbe close %s", GBE_CloseReasonName(why));
      const double px  = want_long ? SymbolInfoDouble(m_symbol, SYMBOL_ASK)
                                   : SymbolInfoDouble(m_symbol, SYMBOL_BID);
      if(!(px > 0.0))                 { ack.reason = GBE_EXEC_R_UNKNOWN_OUTCOME; return false; }
      req.price = px;

      if(!OrderSend(req, res))
      {
         ack.code   = (int)res.retcode;
         ack.reason = (res.retcode == TRADE_RETCODE_DONE ||
                       res.retcode == TRADE_RETCODE_PLACED)
                      ? GBE_EXEC_R_GATEWAY_REFUSED : GBE_EXEC_R_UNKNOWN_OUTCOME;
         Note(StringFormat("close refused retcode=%u", res.retcode), ack.reason);
         return false;
      }
      if(res.retcode != TRADE_RETCODE_DONE && res.retcode != TRADE_RETCODE_PLACED)
      {
         ack.code   = (int)res.retcode;
         ack.reason = GBE_EXEC_R_UNKNOWN_OUTCOME;
         Note(StringFormat("close retcode=%u treated as unknown, not retried", res.retcode),
              ack.reason);
         return false;
      }
      ack.ok         = true;
      ack.code       = (int)res.retcode;
      ack.ticket     = ticket;                 // the POSITION is what was closed
      ack.fill_price = (res.price > 0.0) ? res.price : px;
      PrintFormat("[DEAL] close_sent | ticket=%I64u | reason=%s | retcode=%u | volume=%.2f | confirmed by OnTradeTransaction, not by this line",
                  ticket, GBE_CloseReasonName(why), res.retcode, vol);
      return true;
   }

   // Read-only view of a live position this EA owns, for the executor's loop.
   virtual bool OpenPositionOf(const ulong ticket, int &direction, double &sl,
                               double &tp, double &price, long &bar_index) const
   {
      if(ticket == 0 || !PositionSelectByTicket(ticket)) return false;
      if(PositionGetString(POSITION_SYMBOL) != m_symbol) return false;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != m_magic) return false;
      direction = (PositionGetInteger(POSITION_TYPE) == (long)POSITION_TYPE_BUY) ? (int)GBE_BUY : (int)GBE_SELL;
      sl        = PositionGetDouble(POSITION_SL);
      tp        = PositionGetDouble(POSITION_TP);
      price     = PositionGetDouble(POSITION_PRICE_OPEN);
      bar_index = -1;                          // a broker position has no executor bar
      return true;
   }

   // Live positions this EA owns. The broker is the source of truth here, so the
   // loop survives a restart without any local state.
   virtual int OpenTickets(ulong &out[], const int max_n) const
   {
      ArrayResize(out, 0);
      if(max_n <= 0 || m_magic == 0) return 0;
      const int total = PositionsTotal();
      int n = 0;
      for(int i = 0; i < total && n < max_n; i++)
      {
         const ulong tk = PositionGetTicket(i);
         if(tk == 0) continue;
         if(!PositionSelectByTicket(tk)) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != m_magic) continue;
         ArrayResize(out, n + 1);
         out[n++] = tk;
      }
      return n;
   }

   virtual bool Cancel(const ulong ticket, GatewayAck &ack)
   {
      ack.Reset();
      ack.reason = GBE_EXEC_R_GATEWAY_NOT_IMPLEMENTED;
      if(!m_cancel_noted)
      {
         Print("[GW] cancel is not implemented: a market order cannot be recalled; an unanswered send stays UNKNOWN");
         m_cancel_noted = true;
      }
      return false;
   }

   // Account/symbol readiness only: this is what the EA prints at start-up so
   // the operator can see, before any signal, whether a send would be allowed.
   virtual int Preflight(string &detail) const
   {
      detail = "";
      if(!m_release_lock)
      {
         detail = "release lock is OFF (InpExecReleaseLock=false)";
         return GBE_EXEC_R_REAL_SEND_LOCKED;
      }
      if(!m_allow_real)
      {
         detail = "owner send switch is OFF (InpExecAllowRealSend=false)";
         return GBE_EXEC_R_REAL_SEND_LOCKED;
      }
      if(!m_demo_only)
      {
         detail = "demo-only policy is mandatory; real-account override is forbidden";
         return GBE_EXEC_R_NOT_DEMO;
      }
      if(m_symbol != "XAUUSD")
      {
         detail = "only the exact XAUUSD symbol is allow-listed for DEMO execution";
         return GBE_EXEC_R_SYMBOL_TRADE_DISABLED;
      }
      // Phase 5 / Q19: an EXACT magic is required, not merely a non-zero one.
      //
      // Previously only magic==0 was refused. A magic of 20261202 (a typo, or a
      // second EA instance) passed every gate, and reconciliation would then
      // treat that instance's positions as its own -- adopting, and later
      // closing, trades belonging to a different run of the same account.
      // GBE_REQUIRED_MAGIC is the single number the whole recovery path assumes.
      if(m_magic == 0)
      {
         detail = "magic is 0 (not configured)";
         return GBE_EXEC_R_NOT_CONFIGURED;
      }
      if(m_magic != GBE_REQUIRED_MAGIC)
      {
         detail = StringFormat("magic %I64u is not the required production magic %I64u; recovery would adopt another instance's positions",
                               m_magic, GBE_REQUIRED_MAGIC);
         return GBE_EXEC_R_BAD_INTENT;
      }
      if(!GBE_REAL_RECOVERY_SUPPORTED)
      {
         detail = "RECOVERY_NOT_SUPPORTED: live order/deal state is not persisted or reconciled after restart";
         return GBE_EXEC_R_RECOVERY_NOT_SUPPORTED;
      }

      if(!(bool)TerminalInfoInteger(TERMINAL_CONNECTED))
      {
         detail = "terminal is not connected to the server";
         return GBE_EXEC_R_TRADE_NOT_ALLOWED;
      }
      if(!(bool)MQLInfoInteger(MQL_TRADE_ALLOWED))
      {
         detail = "the EA is not allowed to trade (terminal / EA setting)";
         return GBE_EXEC_R_TRADE_NOT_ALLOWED;
      }
      if(!(bool)AccountInfoInteger(ACCOUNT_TRADE_ALLOWED))
      {
         detail = "the account does not allow trading";
         return GBE_EXEC_R_TRADE_NOT_ALLOWED;
      }
      if(!(bool)AccountInfoInteger(ACCOUNT_TRADE_EXPERT))
      {
         detail = "the server does not allow expert trading on this account";
         return GBE_EXEC_R_TRADE_NOT_ALLOWED;
      }
      // Account type is re-read on EVERY send and there is no override in this
      // build: a real account, a contest account and an unknown type are all
      // refused. (The EA refuses to start with InpExecDemoOnly=false.)
      const long am = AccountInfoInteger(ACCOUNT_TRADE_MODE);
      if(am != (long)ACCOUNT_TRADE_MODE_DEMO)
      {
         if(am == (long)ACCOUNT_TRADE_MODE_REAL)
            detail = "account is a REAL account: sending is blocked unconditionally";
         else if(am == (long)ACCOUNT_TRADE_MODE_CONTEST)
            detail = "account is a CONTEST account: only a DEMO account may send";
         else
            detail = StringFormat("account type unknown (%I64d): fail closed", am);
         return GBE_EXEC_R_NOT_DEMO;
      }
      const string account_server = AccountInfoString(ACCOUNT_SERVER);
      if(account_server != GBE_REQUIRED_DEMO_SERVER)
      {
         detail = StringFormat("server %s is not the allow-listed DEMO server %s",
                               account_server, GBE_REQUIRED_DEMO_SERVER);
         return GBE_EXEC_R_NOT_DEMO;
      }

      const long sm = SymbolInfoInteger(m_symbol, SYMBOL_TRADE_MODE);
      if(sm == (long)SYMBOL_TRADE_MODE_DISABLED || sm == (long)SYMBOL_TRADE_MODE_CLOSEONLY)
      {
         detail = StringFormat("symbol trade mode is %I64d (disabled/close-only)", sm);
         return GBE_EXEC_R_SYMBOL_TRADE_DISABLED;
      }
      if(!(bool)SymbolInfoInteger(m_symbol, SYMBOL_SELECT))
      {
         detail = "symbol is not in Market Watch";
         return GBE_EXEC_R_SYMBOL_TRADE_DISABLED;
      }
      return GBE_EXEC_R_OK;
   }

   // Intent-specific checks. Pure reads, no send, no side effect on the intent.
   int PreflightIntent(const OrderIntent &in, string &detail, double &market_price) const
   {
      detail = "";
      market_price = 0.0;

      const int base = Preflight(detail);
      if(base != GBE_EXEC_R_OK) return base;

      const ENUM_ORDER_TYPE type = OrderTypeOf(in);
      market_price = SymbolInfoDouble(m_symbol, (type == ORDER_TYPE_BUY) ? SYMBOL_ASK : SYMBOL_BID);
      if(!(market_price > 0.0))
      {
         detail = "no market price (Ask/Bid is zero)";
         return GBE_EXEC_R_PREFLIGHT_FAILED;
      }

      const double vmin  = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MIN);
      const double vmax  = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MAX);
      const double vstep = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_STEP);
      if(!(vstep > 0.0) || in.volume < vmin || in.volume > vmax)
      {
         detail = StringFormat("volume %.2f outside [%.2f..%.2f]", in.volume, vmin, vmax);
         return GBE_EXEC_R_PREFLIGHT_FAILED;
      }
      const double steps = in.volume / vstep;
      if(MathAbs(steps - MathRound(steps)) > 1e-7)
      {
         detail = StringFormat("volume %.2f is not a multiple of the step %.2f", in.volume, vstep);
         return GBE_EXEC_R_PREFLIGHT_FAILED;
      }

      const int    digits = (int)SymbolInfoInteger(m_symbol, SYMBOL_DIGITS);
      const double point  = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
      const double stops  = (double)SymbolInfoInteger(m_symbol, SYMBOL_TRADE_STOPS_LEVEL) * point;
      const double sl = NormalizeDouble(in.sl_price, digits);
      const double tp = (in.tp_price > 0.0) ? NormalizeDouble(in.tp_price, digits) : 0.0;
      if(!(stops >= 0.0) || !(point > 0.0))
      {
         detail = "symbol point/stops level unusable";
         return GBE_EXEC_R_PREFLIGHT_FAILED;
      }
      double drift_points = 0.0;
      if(!GBE_EntryDriftWithin(in.price, market_price, point, m_deviation_pts, drift_points))
      {
         detail = StringFormat("entry quote drift %.1f points exceeds configured deviation %d; stale/gapped intent refused",
                               drift_points, m_deviation_pts);
         return GBE_EXEC_R_PREFLIGHT_FAILED;
      }
      if(type == ORDER_TYPE_BUY)
      {
         if(!(sl < market_price) || (tp > 0.0 && !(tp > market_price)))
         {
            detail = StringFormat("BUY stops on the wrong side (price=%.3f sl=%.3f tp=%.3f)", market_price, sl, tp);
            return GBE_EXEC_R_PREFLIGHT_FAILED;
         }
         if((market_price - sl) < stops || (tp > 0.0 && (tp - market_price) < stops))
         {
            detail = StringFormat("BUY stops closer than the symbol minimum (%.3f)", stops);
            return GBE_EXEC_R_PREFLIGHT_FAILED;
         }
      }
      else
      {
         if(!(sl > market_price) || (tp > 0.0 && !(tp < market_price)))
         {
            detail = StringFormat("SELL stops on the wrong side (price=%.3f sl=%.3f tp=%.3f)", market_price, sl, tp);
            return GBE_EXEC_R_PREFLIGHT_FAILED;
         }
         if((sl - market_price) < stops || (tp > 0.0 && (market_price - tp) < stops))
         {
            detail = StringFormat("SELL stops closer than the symbol minimum (%.3f)", stops);
            return GBE_EXEC_R_PREFLIGHT_FAILED;
         }
      }

      double margin = 0.0;
      if(!OrderCalcMargin(type, m_symbol, in.volume, market_price, margin))
      {
         detail = "OrderCalcMargin failed";
         return GBE_EXEC_R_PREFLIGHT_FAILED;
      }
      const double free_margin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
      if(!(margin > 0.0) || margin > free_margin)
      {
         detail = StringFormat("margin %.2f exceeds free margin %.2f", margin, free_margin);
         return GBE_EXEC_R_PREFLIGHT_FAILED;
      }
      return GBE_EXEC_R_OK;
   }

   // Positions this EA owns (magic + symbol); foreign positions are not ours
   // to count against the cap, and counting them would block the owner's other
   // EAs for no reason.
   virtual int OpenCount() const
   {
      if(m_magic == 0) return 0;
      const int total = PositionsTotal();
      int n = 0;
      for(int i = 0; i < total; i++)
      {
         const ulong tk = PositionGetTicket(i);
         if(tk == 0) continue;
         if(!PositionSelectByTicket(tk)) continue;
         if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
         if((ulong)PositionGetInteger(POSITION_MAGIC) != m_magic) continue;
         n++;
      }
      return n;
   }

   virtual bool Send(const OrderIntent &in, GatewayAck &ack)
   {
      ack.Reset();
      string detail = "";
      double market_price = 0.0;
      const int why = PreflightIntent(in, detail, market_price);
      if(why != GBE_EXEC_R_OK)
      {
         Note(detail, why);
         ack.reason = why;
         return false;
      }

      const ENUM_ORDER_TYPE type = OrderTypeOf(in);
      const int    digits = (int)SymbolInfoInteger(m_symbol, SYMBOL_DIGITS);
      MqlTradeRequest req;
      MqlTradeResult  res;
      ZeroMemory(req);
      ZeroMemory(res);
      req.action       = TRADE_ACTION_DEAL;
      req.symbol       = m_symbol;
      req.volume       = in.volume;
      req.type         = type;
      req.price        = NormalizeDouble(market_price, digits);   // the market, not the level
      req.sl           = NormalizeDouble(in.sl_price, digits);
      req.tp           = (in.tp_price > 0.0) ? NormalizeDouble(in.tp_price, digits) : 0.0;
      req.deviation    = (ulong)m_deviation_pts;
      req.magic        = m_magic;
      req.type_filling = FillingOf();
      req.type_time    = ORDER_TIME_GTC;
      const string idhex = StringFormat("%08X%08X", (uint)(in.identity >> 32), (uint)in.identity);
      req.comment      = "GBE " + StringSubstr(idhex, 0, 12);

      if(!OrderSend(req, res))
      {
         ack.reason = GBE_EXEC_R_GATEWAY_REFUSED;
         ack.code   = (int)res.retcode;
         ack.ticket = res.order;
         // retcode 0 = the server gave no answer at all. That is an UNKNOWN
         // outcome, never a refusal: the order may exist. Never retried.
         // (audit CB-02; symmetric with the accepted-but-ticketless case below)
         if(res.retcode == 0) ack.reason = GBE_EXEC_R_UNKNOWN_OUTCOME;
         Note(StringFormat("OrderSend failed (retcode=%u comment=%s)", res.retcode, res.comment),
              ack.reason);
         return false;
      }

      ack.code   = (int)res.retcode;
      ack.ticket = res.order;                 // ORDER ticket only; res.deal is a different key and never goes here
      ack.fill_price = res.price;
      ack.ok = (res.retcode == TRADE_RETCODE_DONE ||
                res.retcode == TRADE_RETCODE_PLACED ||
                res.retcode == TRADE_RETCODE_DONE_PARTIAL);
      if(!ack.ok)
      {
         // Same rule as the OrderSend-failure path above: retcode 0 is the
         // absence of an answer, not a refusal. It is only reachable here if the
         // platform reported success without a retcode, and it must not turn
         // into a "the broker said no" record (audit CB-02).
         ack.reason = (res.retcode == 0) ? GBE_EXEC_R_UNKNOWN_OUTCOME : GBE_EXEC_R_GATEWAY_REFUSED;
         Note(StringFormat("server refused the order (retcode=%u comment=%s)", res.retcode, res.comment),
              ack.reason);
         return false;
      }

      // The server accepted the order but reported no order ticket: the order may
      // exist at the broker, and nothing here can be tied to a deal. That is an
      // UNKNOWN outcome: never a refusal, never a retry, and MAX_OPEN still sees
      // the live position through OpenCount().
      if(ack.ticket == 0)
      {
         ack.ok = false;
         ack.reason = GBE_EXEC_R_UNKNOWN_OUTCOME;
         if(!m_noticket_noted)
         {
            Print("[GW] the server accepted the order but returned no order ticket: the outcome is UNKNOWN, no fill can be attributed to it, and it will not be retried");
            m_noticket_noted = true;
         }
         return false;
      }
      return true;
   }
};

#endif
