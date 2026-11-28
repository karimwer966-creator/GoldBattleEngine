//+------------------------------------------------------------------+
//| ExecTypes.mqh                                                    |
//| GoldBattleEngine - Stage E (execution layer): data contract.     |
//|                                                                  |
//| POD only (no string, no dynamic array). The executor copies the  |
//| numbers out of RiskResult verbatim: it never computes a volume,  |
//| a stop or a target, and it never re-evaluates risk.              |
//+------------------------------------------------------------------+
#ifndef GBE_EXEC_TYPES_MQH
#define GBE_EXEC_TYPES_MQH

#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"    // RiskResult is the only input (struct only, no engine)

#define GBE_EXEC_LOGIC_VERSION 1
#define GBE_EXEC_MAX_EVIDENCE  8
#define GBE_EXEC_JOURNAL_CAP   64     // fixed journal capacity
#define GBE_EXEC_MAX_REASONS   12

// Append-only: printed in the log and asserted in tests.
enum ENUM_GBE_TXN_STATE
{
   GBE_TXN_NONE     = 0,
   GBE_TXN_PENDING  = 1,   // handed to a gateway, no answer yet
   GBE_TXN_SENT     = 2,   // accepted by the gateway, not filled yet
   GBE_TXN_ACCEPTED = 3,   // acknowledged without a fill price
   GBE_TXN_FILLED   = 4,
   GBE_TXN_REJECTED = 5,
   GBE_TXN_EXPIRED  = 6    // aged out of PENDING/SENT/ACCEPTED; never retried
};

enum ENUM_GBE_GATEWAY_KIND
{
   GBE_GW_NONE   = 0,      // not configured -> every submission is refused
   GBE_GW_DRYRUN = 1,      // in-memory gateway: no broker, no terminal
   GBE_GW_LIVE   = 2       // declared, deliberately NOT implemented
};

// Append-only.
enum ENUM_GBE_EXEC_REASON
{
   GBE_EXEC_R_OK                    = 0,
   GBE_EXEC_R_DISABLED              = 1,
   GBE_EXEC_R_NO_APPROVAL           = 2,
   GBE_EXEC_R_NOT_CONFIGURED        = 3,
   GBE_EXEC_R_BAD_INTENT            = 4,
   GBE_EXEC_R_GATEWAY_REFUSED       = 5,
   GBE_EXEC_R_GATEWAY_NOT_IMPLEMENTED = 6,
   GBE_EXEC_R_GATEWAY_MISMATCH      = 7,   // configured kind != gateway in hand
   GBE_EXEC_R_MAX_OPEN              = 8,
   GBE_EXEC_R_DUPLICATE_INTENT      = 9,
   GBE_EXEC_R_ID_EXHAUSTED          = 10,
   GBE_EXEC_R_TIMEOUT               = 11
};

// What we ask a gateway for. No magic number, no order type, no slippage:
// those are gateway decisions, and the only gateway shipped here is in-memory.
struct OrderIntent
{
   ulong             symbol_hash;   // fingerprint of _Symbol, provenance only
   ENUM_GBE_DECISION direction;     // GBE_BUY / GBE_SELL
   double            volume;
   double            price;
   double            sl_price;
   double            tp_price;      // 0 = no target
   datetime          bar_time;
   ENUM_TIMEFRAMES   tf;
   int               kind;
   ulong             story_first_id;
   ulong             story_last_id;
   int               evidence_count;
   ulong             evidence[GBE_EXEC_MAX_EVIDENCE];

   void Reset()
   {
      symbol_hash = 0;
      direction = GBE_WATCH;
      volume = 0.0;
      price = 0.0;
      sl_price = 0.0;
      tp_price = 0.0;
      bar_time = 0;
      tf = PERIOD_CURRENT;
      kind = 0;
      story_first_id = 0;
      story_last_id = 0;
      evidence_count = 0;
      ArrayInitialize(evidence, 0);
   }
};

// A gateway answer. ok=false always carries a reason.
struct GatewayAck
{
   bool   ok;
   int    code;             // gateway's own code (0 = fine)
   ulong  ticket;           // 0 when the gateway has none
   double fill_price;       // 0 = acknowledged but not filled
   int    reason;           // ENUM_GBE_EXEC_REASON on failure

   void Reset()
   {
      ok = false;
      code = 0;
      ticket = 0;
      fill_price = 0.0;
      reason = GBE_EXEC_R_OK;
   }
};

// One submitted attempt, kept in a fixed journal.
struct Transaction
{
   ulong            id;            // executor sequence, 1..N
   OrderIntent      intent;
   ENUM_GBE_TXN_STATE state;
   int              reason;        // ENUM_GBE_EXEC_REASON
   ulong            ticket;
   double           fill_price;
   datetime         bar_time;
   long             bar_index;

   void Reset()
   {
      id = 0;
      intent.Reset();
      state = GBE_TXN_NONE;
      reason = GBE_EXEC_R_OK;
      ticket = 0;
      fill_price = 0.0;
      bar_time = 0;
      bar_index = -1;
   }
};

// Every limit is the owner's; zero means "not set" and is refused.
struct ExecParams
{
   bool   enabled;
   int    gateway;        // ENUM_GBE_GATEWAY_KIND, must match the object handed in
   int    max_open;       // > 0 required
   int    timeout_bars;   // > 0 required
   int    dedup_bars;     // 0 = no duplicate filter

   void Reset()
   {
      enabled = false;
      gateway = GBE_GW_NONE;
      max_open = 0;
      timeout_bars = 0;
      dedup_bars = 0;
   }

   bool Valid() const
   {
      if(gateway < GBE_GW_NONE || gateway > GBE_GW_LIVE) return false;
      if(!(max_open >= 0))    return false;
      if(!(timeout_bars >= 0)) return false;
      if(!(dedup_bars >= 0))  return false;
      return true;
   }
};

#endif
