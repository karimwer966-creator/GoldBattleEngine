//+------------------------------------------------------------------+
//| RiskAdapter.mqh                                                  |
//| GoldBattleEngine - Stage D (risk layer): the ONLY file that      |
//| talks to the terminal.                                           |
//|                                                                  |
//| Everything here is a read (symbol specification, account          |
//| snapshot, positions and deal history) plus optional calculations  |
//| (OrderCalcMargin). No order is sent, no chart object, no file.     |
//|                                                                  |
//| The manager never sees this class: the caller loads the three     |
//| structs and passes them in, which keeps the risk logic pure and   |
//| testable without a terminal.                                     |
//+------------------------------------------------------------------+
#ifndef GBE_RISK_ADAPTER_MQH
#define GBE_RISK_ADAPTER_MQH

#include "RiskTypes.mqh"

class CRiskAdapter
{
public:
   // Symbol specification. Returns false when the terminal gives an
   // unusable one (the manager then refuses with BAD_SPEC).
   bool LoadSpec(const string symbol, SymbolSpec &spec) const
   {
      spec.Reset();
      if(symbol == "") return false;

      spec.point         = SymbolInfoDouble(symbol, SYMBOL_POINT);
      spec.tick_size     = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
      spec.tick_value    = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
      spec.contract_size = SymbolInfoDouble(symbol, SYMBOL_TRADE_CONTRACT_SIZE);
      spec.volume_min    = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
      spec.volume_max    = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MAX);
      spec.volume_step   = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
      spec.digits        = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
      spec.stops_level   = (int)SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL);
      spec.freeze_level  = (int)SymbolInfoInteger(symbol, SYMBOL_TRADE_FREEZE_LEVEL);
      spec.spread_points = (double)SymbolInfoInteger(symbol, SYMBOL_SPREAD);

      spec.valid = (spec.point > 0.0 && spec.tick_size > 0.0 && spec.tick_value > 0.0
                    && spec.volume_min > 0.0 && spec.volume_step > 0.0);
      return spec.valid;
   }

   // Account snapshot. margin_required is left at 0 (unknown) until the
   // caller asks for it explicitly. The open risk is computed from each
   // position's own stop; a position without a usable stop is counted as
   // unknown, which makes the optional exposure gate refuse.
   bool LoadAccount(AccountSnapshot &acct) const
   {
      acct.Reset();
      acct.equity        = AccountInfoDouble(ACCOUNT_EQUITY);
      acct.balance       = AccountInfoDouble(ACCOUNT_BALANCE);
      acct.margin_free   = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
      acct.open_positions = PositionsTotal();
      acct.server_time   = TimeTradeServer();
      return (acct.equity > 0.0 && acct.balance >= 0.0 && acct.margin_free >= 0.0 &&
              MathIsValidNumber(acct.equity) && MathIsValidNumber(acct.balance) &&
              MathIsValidNumber(acct.margin_free) && acct.server_time > 0);
   }

   bool LoadDailyLoss(AccountSnapshot &acct) const
   {
      acct.daily_loss_money = 0.0;
      acct.daily_loss_valid = false;
      const datetime now = TimeTradeServer();
      if(now <= 0) return false;
      MqlDateTime day;
      if(!TimeToStruct(now, day)) return false;
      day.hour = 0; day.min = 0; day.sec = 0;
      const datetime day_start = StructToTime(day);
      if(day_start <= 0 || day_start > now || !HistorySelect(day_start, now)) return false;

      double day_net = 0.0;
      const int deals = HistoryDealsTotal();
      for(int i = 0; i < deals; i++)
      {
         const ulong ticket = HistoryDealGetTicket(i);
         if(ticket == 0) return false;
         const double cash = HistoryDealGetDouble(ticket, DEAL_PROFIT)
                             + HistoryDealGetDouble(ticket, DEAL_COMMISSION)
                             + HistoryDealGetDouble(ticket, DEAL_SWAP)
                             + HistoryDealGetDouble(ticket, DEAL_FEE);
         if(!MathIsValidNumber(cash)) return false;
         const ENUM_DEAL_TYPE type = (ENUM_DEAL_TYPE)HistoryDealGetInteger(ticket, DEAL_TYPE);
         if(type == DEAL_TYPE_BUY || type == DEAL_TYPE_SELL) day_net += cash;
         else if(cash < 0.0) day_net += cash;  // include fees, but never let deposits mask losses
      }
      if(!MathIsValidNumber(day_net) || !MathIsValidNumber(acct.balance) ||
         !MathIsValidNumber(acct.equity)) return false;

      // Daily net P/L = today's closed deal cash flows + current floating P/L
      // on positions opened today. For overnight positions, count losses but
      // ignore gains: prior unrealized gains must not mask today's losses.
      const int positions = PositionsTotal();
      for(int i = 0; i < positions; i++)
      {
         const ulong ticket = PositionGetTicket(i);
         if(ticket == 0 || !PositionSelectByTicket(ticket)) return false;
         const datetime opened = (datetime)PositionGetInteger(POSITION_TIME);
         const double floating = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
         if(opened <= 0 || !MathIsValidNumber(floating)) return false;
         if(opened >= day_start) day_net += floating;
         else if(floating < 0.0) day_net += floating;  // conservative overnight drawdown treatment
      }
      if(!MathIsValidNumber(day_net)) return false;
      acct.daily_loss_money = MathMax(0.0, -day_net);
      acct.daily_loss_valid = MathIsValidNumber(acct.daily_loss_money);
      return acct.daily_loss_valid;
   }

   bool LoadAccountWithRisk(AccountSnapshot &acct, const string symbol, const SymbolSpec &spec,
                            const bool require_daily_loss = false) const
   {
      if(!LoadAccount(acct)) return false;
      if(!spec.Ok())         return false;
      if(require_daily_loss) LoadDailyLoss(acct); // manager rejects with DAILY_LOSS_UNKNOWN if unavailable

      double total = 0.0;
      int    unknown = 0;
      const int n = PositionsTotal();
      for(int i = 0; i < n; i++)
      {
         const ulong ticket = PositionGetTicket(i);
         if(ticket == 0) { unknown++; continue; }
         if(!PositionSelectByTicket(ticket)) { unknown++; continue; }
         if(PositionGetString(POSITION_SYMBOL) != symbol) continue;

         const double vol  = PositionGetDouble(POSITION_VOLUME);
         const double open = PositionGetDouble(POSITION_PRICE_OPEN);
         const double sl   = PositionGetDouble(POSITION_SL);
         if(!(sl > 0.0) || !(vol > 0.0)) { unknown++; continue; }

         const double dist_pts = MathAbs(open - sl) / spec.point;
         const double ticks    = (dist_pts * spec.point) / spec.tick_size;
         total += ticks * spec.tick_value * vol;
      }
      acct.open_risk_money   = total;
      acct.open_risk_unknown = unknown;
      return true;
   }

   // Live quote for per-entry spread/margin validation. A missing, crossed, or
   // zero quote is not replaced with the last cached spread.
   bool CurrentQuote(const string symbol, const SymbolSpec &spec,
                     double &bid, double &ask, double &spread_points) const
   {
      bid = 0.0; ask = 0.0; spread_points = -1.0;
      if(symbol == "" || !spec.Ok()) return false;
      MqlTick tick;
      if(!SymbolInfoTick(symbol, tick)) return false;
      const datetime server_now = TimeTradeServer();
      if(tick.time <= 0 || server_now <= 0 || server_now < tick.time ||
         (server_now - tick.time) > 60) return false;  // stale quote: fail closed after 60 seconds
      if(!(tick.bid > 0.0) || !(tick.ask > 0.0) || tick.ask < tick.bid) return false;
      bid = tick.bid;
      ask = tick.ask;
      spread_points = (ask - bid) / spec.point;
      return (spread_points >= 0.0);
   }

   // Optional per-entry margin calculation (only used when InpRiskMaxMarginPct > 0).
   // Failure leaves out at 0.0 so the manager answers MARGIN_UNKNOWN.
   bool MarginRequired(const bool is_buy, const string symbol, const double volume,
                       const double price, double &out) const
   {
      out = 0.0;
      if(volume <= 0.0 || symbol == "") return false;
      double m = 0.0;
      const ENUM_ORDER_TYPE t = is_buy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      if(!OrderCalcMargin(t, symbol, volume, price, m)) return false;
      if(!(m > 0.0)) return false;
      out = m;
      return true;
   }

   int    OpenPositions()               const { return PositionsTotal(); }
   double SpreadPoints(const string sym) const { return (double)SymbolInfoInteger(sym, SYMBOL_SPREAD); }
};

#endif
