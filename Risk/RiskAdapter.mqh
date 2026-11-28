//+------------------------------------------------------------------+
//| RiskAdapter.mqh                                                  |
//| GoldBattleEngine - Stage D (risk layer): the ONLY file that      |
//| talks to the terminal.                                           |
//|                                                                  |
//| Everything here is a read (symbol specification, account          |
//| snapshot, position count) plus one optional calculation call      |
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
   // caller asks for it explicitly.
   bool LoadAccount(AccountSnapshot &acct) const
   {
      acct.Reset();
      acct.equity        = AccountInfoDouble(ACCOUNT_EQUITY);
      acct.balance       = AccountInfoDouble(ACCOUNT_BALANCE);
      acct.margin_free   = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
      acct.open_positions = PositionsTotal();
      acct.server_time   = TimeCurrent();
      return (acct.equity > 0.0);
   }

   // Optional margin calculation (only used when InpRiskMaxMarginPct > 0).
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
