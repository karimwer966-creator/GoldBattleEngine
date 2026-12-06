//+------------------------------------------------------------------+
//| ExecTypes.mqh                                                    |
//| GoldBattleEngine - Stage E/F (execution layer): data contract.   |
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

#define GBE_EXEC_LOGIC_VERSION 6
#define GBE_EXEC_MAX_EVIDENCE  8
#define GBE_EXEC_JOURNAL_CAP   64     // fixed journal capacity (diagnostic ring)
#define GBE_EXEC_LEDGER_CAP    128    // fixed idempotency ledger (protection, not diagnostic)
#define GBE_EXEC_MAX_REASONS   23     // must stay above the highest GBE_EXEC_R_* value
#define GBE_EXEC_DEAL_CAP      16     // deal tickets remembered per intent (owned by the registry)

// Append-only: printed in the log and asserted in tests.
enum ENUM_GBE_TXN_STATE
{
   GBE_TXN_NONE     = 0,
   GBE_TXN_PENDING  = 1,   // handed to a gateway, no answer yet
   GBE_TXN_SENT     = 2,   // accepted by the gateway, not filled yet
   GBE_TXN_ACCEPTED = 3,   // acknowledged without a fill price
   GBE_TXN_FILLED   = 4,
   GBE_TXN_REJECTED = 5,
   GBE_TXN_EXPIRED  = 6,   // aged out of PENDING/SENT/ACCEPTED; never retried
   GBE_TXN_PARTIAL  = 7,   // broker reported a partial fill
   GBE_TXN_UNKNOWN  = 8    // server outcome unknown: refused, never retried
};

enum ENUM_GBE_GATEWAY_KIND
{
   GBE_GW_NONE   = 0,      // not configured -> every submission is refused
   GBE_GW_DRYRUN = 1,      // in-memory gateway: no broker, no terminal
   GBE_GW_LIVE   = 2,      // live gateway, permanently refusing stub
   GBE_GW_REAL   = 3       // real platform gateway, behind a release lock
};

// Append-only.
enum ENUM_GBE_EXEC_REASON
{
   GBE_EXEC_R_OK                      = 0,
   GBE_EXEC_R_DISABLED                = 1,
   GBE_EXEC_R_NO_APPROVAL             = 2,
   GBE_EXEC_R_NOT_CONFIGURED          = 3,
   GBE_EXEC_R_BAD_INTENT              = 4,
   GBE_EXEC_R_GATEWAY_REFUSED         = 5,
   GBE_EXEC_R_GATEWAY_NOT_IMPLEMENTED = 6,
   GBE_EXEC_R_GATEWAY_MISMATCH        = 7,
   GBE_EXEC_R_MAX_OPEN                = 8,
   GBE_EXEC_R_DUPLICATE_INTENT        = 9,
   GBE_EXEC_R_ID_EXHAUSTED            = 10,
   GBE_EXEC_R_TIMEOUT                 = 11,
   GBE_EXEC_R_KILL_SWITCH             = 12,   // owner stop, checked first
   GBE_EXEC_R_REAL_SEND_LOCKED        = 13,   // release lock is OFF
   GBE_EXEC_R_TRADE_NOT_ALLOWED       = 14,   // terminal/account forbids trading
   GBE_EXEC_R_NOT_DEMO                = 15,   // demo-only restriction
   GBE_EXEC_R_SYMBOL_TRADE_DISABLED   = 16,
   GBE_EXEC_R_UNKNOWN_OUTCOME         = 17,   // never retried
   GBE_EXEC_R_IDENTITY_REPLAY         = 18,   // bar/identity already processed (restart guard)
   GBE_EXEC_R_PREFLIGHT_FAILED        = 19,   // platform refused the order before sending (price/stops/volume/margin)
   GBE_EXEC_R_REGISTRY_FULL           = 20,   // no authority order slot left: refused BEFORE the gateway was called
   GBE_EXEC_R_RECOVERY_NOT_SUPPORTED  = 21,   // broker state cannot be authoritatively restored after restart
   GBE_EXEC_R_NEVER_SENT              = 22    // aged out while no order ticket ever existed: nothing to cancel, nothing at the broker
};

// Where one deal notification went. The EA counts a notification as "applied"
// only for GBE_DEAL_APPLIED, so a foreign or repeated deal cannot inflate it.
// Append-only.
enum ENUM_GBE_DEAL_RESULT
{
   GBE_DEAL_NONE      = 0,   // no journal transaction carries this order ticket
   GBE_DEAL_DUPLICATE = 1,   // this deal ticket was already applied: nothing changed
   GBE_DEAL_APPLIED   = 2,   // the deal moved volume, excess volume or the state
   GBE_DEAL_REFUSED   = 3    // matched, but nothing was applied (see the deal counters)
};

// What we ask a gateway for. No magic number, no order type, no slippage:
// those are gateway decisions.
struct OrderIntent
{
   ulong             identity;      // stable, reproducible decision identity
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
      identity = 0;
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
   int    code;             // gateway's own code (broker retcode when applicable)
   ulong  ticket;           // order/position ticket, 0 when none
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
   ulong              id;            // executor sequence, 1..N
   ulong              identity;      // copied from the intent
   OrderIntent        intent;
   ENUM_GBE_TXN_STATE state;
   int                reason;        // ENUM_GBE_EXEC_REASON
   ulong              ticket;
   double             fill_price;
   uint               retcode;       // broker retcode, 0 when not applicable
   datetime           bar_time;
   long               bar_index;
   int                gw_kind;       // ENUM_GBE_GATEWAY_KIND: mock vs demo-broker fills
   double             filled_volume; // cumulative volume reported by deals, never above intent.volume
   double             overfill_volume; // volume the broker reported BEYOND the intent (never added to filled_volume)
   // Mirror of the authoritative CActiveOrderRegistry entry (the deal-ticket
   // store itself lives there, so there is exactly one owner).
   int                deal_n;        // remembered deal tickets (<= GBE_EXEC_DEAL_CAP)
   bool               deal_overflow; // a deal could not be keyed: it was refused, not applied

   void Reset()
   {
      id = 0;
      identity = 0;
      intent.Reset();
      state = GBE_TXN_NONE;
      reason = GBE_EXEC_R_OK;
      ticket = 0;
      fill_price = 0.0;
      retcode = 0;
      bar_time = 0;
      bar_index = -1;
      gw_kind = GBE_GW_NONE;
      filled_volume = 0.0;
      overfill_volume = 0.0;
      deal_n = 0;
      deal_overflow = false;
   }
};

// Every limit is the owner's; zero means "not set" and is refused where the
// gate is required, ignored where the gate is optional (documented per field).
struct ExecParams
{
   bool   enabled;
   int    gateway;         // ENUM_GBE_GATEWAY_KIND, must match the object handed in
   int    max_open;        // required
   int    timeout_bars;    // required
   int    dedup_bars;      // 0 = no duplicate filter
   bool   kill_switch;     // true = refuse everything, first gate
   bool   allow_real_send; // owner switch for the real gateway
   bool   release_lock;    // hard release lock: OFF means the real gateway cannot send
   bool   demo_only;       // refuse the real gateway outside a demo account

   void Reset()
   {
      enabled = false;
      gateway = GBE_GW_NONE;
      max_open = 0;
      timeout_bars = 0;
      dedup_bars = 0;
      kill_switch = false;
      allow_real_send = false;
      release_lock = false;
      demo_only = true;
   }

   bool Valid() const
   {
      if(gateway < GBE_GW_NONE || gateway > GBE_GW_REAL) return false;
      if(!(max_open >= 0))    return false;
      if(!(timeout_bars >= 0)) return false;
      if(!(dedup_bars >= 0))  return false;
      return true;
   }
};

// Broker retcode -> transaction state. Pure, so the tests can drive it
// without a terminal. Unknown outcomes are UNKNOWN and are never retried.
//
// retcode 0 means "this notification carried no answer from the server". It is
// NOT a refusal: mapping it to REJECTED would let a missing answer look like a
// denial of service. It maps to UNKNOWN, which is never retried and never
// released by age (audit CB-08). Callers still guard explicitly, but the mapping
// itself must be safe on its own.
ENUM_GBE_TXN_STATE GBE_ExecStateFromRetcode(const uint retcode)
{
   if(retcode == 0)                           return GBE_TXN_UNKNOWN;
   if(retcode == TRADE_RETCODE_DONE)          return GBE_TXN_FILLED;
   if(retcode == TRADE_RETCODE_DONE_PARTIAL)  return GBE_TXN_PARTIAL;
   if(retcode == TRADE_RETCODE_PLACED)        return GBE_TXN_SENT;
   if(retcode == TRADE_RETCODE_REQUOTE ||
      retcode == TRADE_RETCODE_PRICE_CHANGED ||
      retcode == TRADE_RETCODE_PRICE_OFF ||
      retcode == TRADE_RETCODE_TIMEOUT ||
      retcode == TRADE_RETCODE_CONNECTION ||
      retcode == TRADE_RETCODE_SERVER_DISABLES_AT ||
      retcode == TRADE_RETCODE_CLIENT_DISABLES_AT)
      return GBE_TXN_UNKNOWN;
   return GBE_TXN_REJECTED;
}

// A rejected or unknown outcome is never resubmitted automatically.
bool GBE_ExecStateIsFinal(const ENUM_GBE_TXN_STATE st)
{
   return (st == GBE_TXN_FILLED || st == GBE_TXN_PARTIAL || st == GBE_TXN_REJECTED ||
           st == GBE_TXN_EXPIRED || st == GBE_TXN_UNKNOWN);
}

#endif
